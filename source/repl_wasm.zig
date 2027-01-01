const std = @import("std");
const tyto = @import("tyto");

const allocator = std.heap.wasm_allocator;

var last_wasm: []u8 = &.{};
var last_error: []u8 = &.{};

fn clearLast() void {
    if (last_wasm.len > 0) allocator.free(last_wasm);
    last_wasm = &.{};
    if (last_error.len > 0) allocator.free(last_error);
    last_error = &.{};
}

fn setError(msg: []const u8) void {
    if (last_error.len > 0) allocator.free(last_error);
    last_error = allocator.dupe(u8, msg) catch &.{};
}

export fn tyto_alloc(len: usize) ?[*]u8 {
    const buf = allocator.alloc(u8, len) catch return null;
    return buf.ptr;
}

export fn tyto_dealloc(ptr: [*]u8, len: usize) void {
    allocator.free(ptr[0..len]);
}

export fn tyto_compile(ptr: [*]const u8, len: usize) i32 {
    clearLast();
    const source = ptr[0..len];

    var ast = tyto.Ast.init(allocator);
    defer ast.deinit();

    var lexer = tyto.Lexer.init(source);
    const tokens = lexer.lexAll(allocator) catch {
        setError("Lex error");
        return -1;
    };
    defer allocator.free(tokens);

    var parser = tyto.Parser.init(allocator, tokens, &ast);
    _ = parser.parse() catch {
        setError("Parse error");
        return -1;
    };

    var compiler = tyto.Compiler.init(allocator, &ast) catch {
        setError("Compiler init error");
        return -1;
    };
    compiler.is_standalone = false;
    defer compiler.deinit();

    const result = compiler.compile() catch {
        setError("Compile error");
        return -1;
    };
    // we only need wasm bytes; free strings copy
    allocator.free(result.strings);
    last_wasm = result.bytes;
    return 0;
}

export fn tyto_result_ptr() ?[*]const u8 {
    if (last_wasm.len == 0) return null;
    return last_wasm.ptr;
}

export fn tyto_result_len() usize {
    return last_wasm.len;
}

export fn tyto_error_ptr() ?[*]const u8 {
    if (last_error.len == 0) return null;
    return last_error.ptr;
}

export fn tyto_error_len() usize {
    return last_error.len;
}
