const statusEl = document.getElementById('status');
const outputEl = document.getElementById('output');
const sourceEl = document.getElementById('source');
const runBtn = document.getElementById('run');
const clearBtn = document.getElementById('clear');
const exampleEl = document.getElementById('example');

const examples = {
  hello: `name := "Tyto"
println "hello from " + name
println 1 + 2 * 3
println true
println 10 / 4`,

  functions: `function add(a, b)
  return a + b
end function

function greet(name)
  println "hi, " + name
  return 0
end function

println call add(20, 22)
call greet("browser")`,

  loop: `sum := 0
for i := 1, 5, 1 do
  sum := sum + i
end for
println sum

n := 3
while n > 0 do
  println n
  n := n - 1
end while
println "done"`,

  if: `x := 7
if x < 5 then
  println "small"
elseif x == 7 then
  println "seven"
else
  println "other"
end if

flag := true
if flag and (1 < 2) then
  println "logic works"
end if`,

  scoping: `// global
x := 1

function setGlobal()
  x := 3
  return x
end function

function shadow()
  local x := 99
  return x
end function

println call shadow()
println x
call setGlobal()
println x`,
};

sourceEl.value = examples.hello;

function setStatus(msg, kind = '') {
  statusEl.textContent = msg;
  statusEl.className = 'status' + (kind ? ' ' + kind : '');
}

function appendOutput(text, cls = '') {
  const span = document.createElement('span');
  if (cls) span.className = cls;
  span.textContent = text;
  outputEl.appendChild(span);
  outputEl.scrollTop = outputEl.scrollHeight;
}

function clearOutput() {
  outputEl.textContent = '';
}

function formatError(err) {
  if (err instanceof WebAssembly.RuntimeError) return 'Runtime trap: ' + err.message;
  if (err && err.message) return err.message;
  return String(err);
}

// --- Compiler (tyto -> wasm bytes) ---
let compiler = null;

async function loadCompiler() {
  const resp = await fetch('./tyto_repl.wasm');
  if (!resp.ok) throw new Error('Failed to load tyto_repl.wasm (' + resp.status + ')');
  const bytes = await resp.arrayBuffer();
  const mod = await WebAssembly.compile(bytes);
  const instance = await WebAssembly.instantiate(mod, {});
  compiler = instance.exports;
}

function compileSource(source) {
  const enc = new TextEncoder();
  const srcBytes = enc.encode(source);
  const ptr = compiler.tyto_alloc(srcBytes.length);
  if (ptr === 0 && srcBytes.length > 0) throw new Error('Compiler out of memory');
  const mem = new Uint8Array(compiler.memory.buffer);
  mem.set(srcBytes, ptr);
  const rc = compiler.tyto_compile(ptr, srcBytes.length);
  compiler.tyto_dealloc(ptr, srcBytes.length);
  if (rc !== 0) {
    const ep = compiler.tyto_error_ptr();
    const el = compiler.tyto_error_len();
    let msg = 'Compile error';
    if (ep && el) {
      const errBytes = new Uint8Array(compiler.memory.buffer, ep, el);
      msg = new TextDecoder().decode(errBytes);
    }
    throw new Error(msg);
  }
  const rp = compiler.tyto_result_ptr();
  const rl = compiler.tyto_result_len();
  const out = new Uint8Array(compiler.memory.buffer, rp, rl).slice();
  return out;
}

// --- Program runtime ---
function decodeString(mem, ptr) {
  const view = new DataView(mem.buffer);
  const tag = view.getInt32(ptr, true);
  if (tag !== 2) return null;
  const off = view.getInt32(ptr + 4, true);
  const len = view.getInt32(ptr + 8, true);
  const bytes = new Uint8Array(mem.buffer, off, len);
  return new TextDecoder().decode(bytes);
}

function decodeValue(mem, ptr) {
  const view = new DataView(mem.buffer);
  const tag = view.getInt32(ptr, true);
  switch (tag) {
    case 1: { // number
      const n = view.getFloat64(ptr + 8, true);
      if (Object.is(n, -0)) return '0';
      if (Number.isInteger(n) && Math.abs(n) < 1e15) return String(n);
      // trim trailing zeros
      let s = String(n);
      return s;
    }
    case 2: // string
      return decodeString(mem, ptr) ?? '';
    case 3: // bool
      return view.getInt32(ptr + 4, true) !== 0 ? 'true' : 'false';
    case 0: // nil
      return 'nil';
    default:
      return '<unknown tag ' + tag + '>';
  }
}

function makeHostToString(state) {
  return (ptr) => {
    const mem = state.memory;
    const view = new DataView(mem.buffer);
    const tag = view.getInt32(ptr, true);
    // identity for strings
    if (tag === 2) return ptr;

    let text;
    if (tag === 1) {
      const n = view.getFloat64(ptr + 8, true);
      if (Object.is(n, -0)) text = '0';
      else if (Number.isInteger(n) && Math.abs(n) < 1e15) text = String(n);
      else text = String(n);
    } else if (tag === 3) {
      text = view.getInt32(ptr + 4, true) !== 0 ? 'true' : 'false';
    } else if (tag === 0) {
      text = 'nil';
    } else {
      text = '<unknown>';
    }

    const bytes = new TextEncoder().encode(text);
    // allocate in host scratch region
    const total = 4 + bytes.length + 1 + 16; // string bytes + nul + boxed struct (padded)
    if (state.hostBump + total > mem.buffer.byteLength) {
      // grow by needed pages
      const need = state.hostBump + total - mem.buffer.byteLength;
      const pages = Math.ceil(need / 65536);
      mem.grow(pages);
    }
    const dv = new DataView(mem.buffer);
    const strOff = state.hostBump;
    new Uint8Array(mem.buffer, strOff, bytes.length).set(bytes);
    dv.setUint8(strOff + bytes.length, 0);
    // align box ptr to 4 bytes
    let boxPtr = strOff + bytes.length + 1;
    boxPtr = (boxPtr + 3) & ~3;
    dv.setInt32(boxPtr, 2, true);           // tag string
    dv.setInt32(boxPtr + 4, strOff, true);  // offset
    dv.setInt32(boxPtr + 8, bytes.length, true); // len
    dv.setInt32(boxPtr + 12, 0, true);
    state.hostBump = boxPtr + 16;
    return boxPtr;
  };
}

async function runProgram(wasmBytes) {
  const state = { memory: null, hostBump: 0 };

  const imports = {
    env: {
      print(ptr) {
        const text = decodeValue(state.memory, ptr);
        appendOutput(text);
      },
      println(ptr) {
        const text = decodeValue(state.memory, ptr);
        appendOutput(text + '\n');
      },
      to_string(ptr) {
        return makeHostToString(state)(ptr);
      },
      math_pow(a, b) {
        return Math.pow(a, b);
      },
    },
  };

  const { instance } = await WebAssembly.instantiate(wasmBytes, imports);
  state.memory = instance.exports.memory;
  if (!state.memory) throw new Error('Compiled module did not export memory');

  // Reserve a host scratch page at the end of memory for to_string allocations.
  // Grow one extra page and point hostBump there.
  const base = state.memory.buffer.byteLength;
  state.memory.grow(1);
  state.hostBump = base;

  const main = instance.exports.main;
  if (typeof main !== 'function') throw new Error('Compiled module has no main export');
  main();
}

async function run() {
  clearOutput();
  const source = sourceEl.value;
  setStatus('Compiling…');
  runBtn.disabled = true;
  try {
    const t0 = performance.now();
    const wasmBytes = compileSource(source);
    const t1 = performance.now();
    await runProgram(wasmBytes);
    const t2 = performance.now();
    const ms = (t2 - t0).toFixed(1);
    const compileMs = (t1 - t0).toFixed(1);
    appendOutput(`\n[ok] compile ${compileMs} ms, total ${ms} ms\n`, 'dim');
    setStatus('Ready', 'ok');
  } catch (err) {
    console.error(err);
    appendOutput(String(formatError(err)) + '\n', 'err');
    setStatus('Error', 'err');
  } finally {
    runBtn.disabled = false;
  }
}

runBtn.addEventListener('click', run);
clearBtn.addEventListener('click', clearOutput);
exampleEl.addEventListener('change', () => {
  sourceEl.value = examples[exampleEl.value] || '';
  sourceEl.focus();
});

sourceEl.addEventListener('keydown', (e) => {
  if ((e.ctrlKey || e.metaKey) && e.key === 'Enter') {
    e.preventDefault();
    run();
  }
  // basic tab support
  if (e.key === 'Tab') {
    e.preventDefault();
    const start = sourceEl.selectionStart;
    const end = sourceEl.selectionEnd;
    sourceEl.value = sourceEl.value.substring(0, start) + '  ' + sourceEl.value.substring(end);
    sourceEl.selectionStart = sourceEl.selectionEnd = start + 2;
  }
});

(async function boot() {
  try {
    await loadCompiler();
    setStatus('Ready', 'ok');
    appendOutput('Tyto REPL ready. Press Run (or Ctrl+Enter).\n', 'dim');
  } catch (err) {
    console.error(err);
    setStatus('Failed to load compiler', 'err');
    appendOutput('Could not load compiler: ' + formatError(err) + '\n', 'err');
    appendOutput('Make sure tyto_repl.wasm is served next to this page (run `zig build web`).\n', 'dim');
  }
})();
