//! Compiler
//! Ast -> WASM Bytecodes.
const std = @import("std");
const root = @import("root.zig");
const Ast = root.Ast;
const BytecodeWriter = root.BytecodeWriter;
const ValueType = BytecodeWriter.ValueType;
/// Tyto-compiler instance.
const Compiler = @This();
/// Compiler Errors
pub const Error = error{
    InvalidAst,
    UnsupportedNode,
    UndefinedVariable,
    UndefinedFunction,
    DuplicateFunction,
    WrongArgumentCount,
    OutOfMemory,
    Overflow,
};

allocator: std.mem.Allocator,
ast: *const Ast,
strings: root.StringTable,
scopes: root.Env,
/// see [defined_functions]
user_functions: std.ArrayList(FunctionDef) = .empty,
/// see [compileFunctionDecl] and [FunctionBody] for how we append here.
user_function_bodies: std.ArrayList(FunctionBody) = .empty,
/// is_standalone permits the inclusion of imported functions.
/// see [import_functions]
is_standalone: bool = false,

/// FunctionType holds types of parameters and return values.
const FunctionType = struct {
    params: []const ValueType,
    results: []const ValueType,
};

/// FunctionDef holds a name and a function type.
/// append to [Compiler.user_functions] for access in wasm.
const FunctionDef = struct {
    name: []const u8,
    type: FunctionType,
};

/// FunctionBody holds the bytes corresponding to function implementation.
/// appended to [Compiler.user_function_bodies] see [compileFunctionDecl]
/// for how to construct the body.
const FunctionBody = struct {
    name: []const u8,
    body: []u8,
};

/// ImportDef holds a FunctionDef as well as the module it belongs to.
const ImportDef = struct {
    module: []const u8,
    name: []const u8,
    type: FunctionType,
};

const import_functions = [_]ImportDef{
    .{
        .module = "env",
        .name = "print",
        .type = .{ .params = &.{.i32}, .results = &.{} },
    },
    .{ .module = "env", .name = "println", .type = .{
        .params = &.{.i32},
        .results = &.{},
    } },
    .{
        .module = "env",
        .name = "to_string",
        .type = .{ .params = &.{.i32}, .results = &.{.i32} },
    },
    .{ .module = "env", .name = "math_pow", .type = .{
        .params = &.{ .f64, .f64 },
        .results = &.{.f64},
    } },
};

const defined_functions = [_]FunctionDef{
    .{
        .name = "main",
        .type = .{ .params = &.{}, .results = &.{} },
    },
    .{
        .name = "mod",
        .type = .{ .params = &.{ .f64, .f64 }, .results = &.{.f64} },
    },
    .{
        .name = "is_truthy",
        .type = .{ .params = &.{.i32}, .results = &.{.i32} },
    },
    .{
        .name = "is_string",
        .type = .{ .params = &.{.i32}, .results = &.{.i32} },
    },
    .{
        .name = "is_bool",
        .type = .{ .params = &.{.i32}, .results = &.{.i32} },
    },
    .{
        .name = "to_number",
        .type = .{ .params = &.{.i32}, .results = &.{.i32} },
    },
    .{
        .name = "concat",
        .type = .{ .params = &.{ .i32, .i32 }, .results = &.{.i32} },
    },
    .{
        .name = "memory_copy",
        .type = .{ .params = &.{ .i32, .i32, .i32 }, .results = &.{} },
    },
    .{
        .name = "box_number",
        .type = .{ .params = &.{.f64}, .results = &.{.i32} },
    },
    .{
        .name = "unbox_number",
        .type = .{ .params = &.{.i32}, .results = &.{.f64} },
    },
    .{
        .name = "box_bool",
        .type = .{ .params = &.{.i32}, .results = &.{.i32} },
    },
    .{
        .name = "box_string",
        .type = .{ .params = &.{ .i32, .i32 }, .results = &.{.i32} },
    },
    .{
        .name = "box_nil",
        .type = .{ .params = &.{}, .results = &.{.i32} },
    },
    .{
        .name = "ensure_space",
        .type = .{ .params = &.{.i32}, .results = &.{} },
    },
};

/// funcIndex searches the global [import_functions]
/// , global [defined_functions]
/// , and the provided [user_functions] argument for the index of the function.
fn funcIndex(name: []const u8, user_functions: []const FunctionDef) Error!u32 {
    var index: u32 = 0;
    for (import_functions) |imp| {
        if (std.mem.eql(u8, imp.name, name)) return index;
        index += 1;
    }
    for (defined_functions) |def| {
        if (std.mem.eql(u8, def.name, name)) return index;
        index += 1;
    }
    for (user_functions) |def| {
        if (std.mem.eql(u8, def.name, name)) return index;
        index += 1;
    }
    return error.UndefinedFunction;
}

/// funcReturnCount looks through the global [import_functions]
/// , global [defined_functions]
/// , and the provided argument [user_functions] and searches for function
/// defination with [name] and returns the number of results the found-function
/// returns.
/// If no such function is found, returns error.UndefinedFunction.
fn funcReturnCount(name: []const u8, user_functions: []const FunctionDef) Error!usize {
    for (import_functions) |imp| {
        if (std.mem.eql(u8, imp.name, name)) return imp.type.results.len;
    }
    for (defined_functions) |def| {
        if (std.mem.eql(u8, def.name, name)) return def.type.results.len;
    }
    for (user_functions) |def| {
        if (std.mem.eql(u8, def.name, name)) return def.type.results.len;
    }
    return error.UndefinedFunction;
}

/// mainFunctionIndex returns the index of the main-entrypoint function.
/// The returned index is same in both standalone and non-standalone
/// modes because import functions occupy first slots.
fn mainFuncIndex(self: *const Compiler) Error!u32 {
    return funcIndex("main", self.user_functions.items);
}

pub fn init(allocator: std.mem.Allocator, ast: *const Ast) !Compiler {
    return .{
        .allocator = allocator,
        .ast = ast,
        .strings = .init(allocator),
        .scopes = try .init(allocator),
    };
}

pub fn deinit(self: *Compiler) void {
    self.strings.deinit();
    self.scopes.deinit();
    for (self.user_function_bodies.items) |b| self.allocator.free(b.body);
    self.user_function_bodies.deinit(self.allocator);
    for (self.user_functions.items) |f| {
        self.allocator.free(f.type.params);
        self.allocator.free(f.type.results);
    }
    self.user_functions.deinit(self.allocator);
    self.* = undefined;
}

/// CompileResult holds the result of the main [compile] function.
pub const CompileResult = struct {
    bytes: []u8,
    strings: []u8,
    pub fn deinit(self: *CompileResult, allocator: std.mem.Allocator) void {
        allocator.free(self.bytes);
        allocator.free(self.strings);
        self.* = undefined;
    }
};

/// compile compiles the internal ast to wasm bytecode.
/// ensure [Compiler.init] called before this function otherwise [error.InvalidAst]
pub fn compile(self: *Compiler) Error!CompileResult {
    const root_id = self.ast.root orelse return error.InvalidAst;
    const root_node = self.ast.get(root_id);
    if (root_node.kind != .program) return error.InvalidAst;
    const body = root_node.kind.program.body;
    // Collect user-defined function declarations
    // (predeclare for forward refs / indexing)
    for (body) |stmt_id| {
        const stmt = self.ast.get(stmt_id);
        if (stmt.kind == .statement and
            stmt.kind.statement == .function_declaration)
        {
            const fd = stmt.kind.statement.function_declaration;
            const name = self.identName(fd.name);
            for (self.user_functions.items) |u| {
                if (std.mem.eql(u8, u.name, name)) return error.DuplicateFunction;
            }
            const params = try self.allocator.alloc(ValueType, fd.parameters.len);
            @memset(params, .i32);
            const results = try self.allocator.alloc(ValueType, 1);
            results[0] = .i32;
            try self.user_functions.append(self.allocator, .{
                .name = name,
                .type = .{ .params = params, .results = results },
            });
        }
    }
    // Compile user function bodies
    for (body) |stmt_id| {
        const stmt = self.ast.get(stmt_id);
        if (stmt.kind == .statement and
            stmt.kind.statement == .function_declaration)
        {
            try self.compileFunctionDecl(stmt.kind.statement.function_declaration);
        }
    }
    // Compile main
    const main_body = try self.compileMainBody(body);
    defer self.allocator.free(main_body);
    return try self.emitModule(main_body);
}

fn identName(self: *const Compiler, node_id: Ast.NodeId) []const u8 {
    const node = self.ast.get(node_id);
    return node.kind.expression.identifier.name;
}

fn compileMainBody(self: *Compiler, statements: []const Ast.NodeId) Error![]u8 {
    self.scopes.setLocalVariablesIndex(0);
    // reset to single global scope
    while (self.scopes.scopes.items.len > 1) self.scopes.exitScope();
    if (self.scopes.scopes.items.len == 0) try self.scopes.enterScope();
    // clear global scope vars (reuse scope object)
    self.scopes.scopes.items[0].variables.clearRetainingCapacity();

    var w = BytecodeWriter.init(self.allocator);
    defer w.deinit();
    errdefer {}

    // reserve locals count placeholder by emitting statements into a temp writer
    var code = BytecodeWriter.init(self.allocator);
    defer code.deinit();

    for (statements) |stmt_id| {
        const stmt = self.ast.get(stmt_id);
        if (stmt.kind == .statement and
            stmt.kind.statement == .function_declaration) continue;
        try self.compileStatement(&code, stmt_id);
    }
    try BytecodeWriter.control.end(&code);

    // locals decl: all locals are i32 (boxed).
    // next_local_index includes params (none for main) + temps + locals.
    const local_count = self.scopes.getLocalVariablesIndex();
    const local_types = try self.allocI32Types(local_count);
    defer self.freeTypes(local_types);
    try BytecodeWriter.local.declare(&w, local_types);
    try w.writeBytes(code.bytes.items);
    return try w.toOwnedSlice();
}

fn allocI32Types(self: *Compiler, count: u32) Error![]const ValueType {
    const types = try self.allocator.alloc(ValueType, count);
    @memset(types, .i32);
    return types;
}

fn freeTypes(self: *Compiler, types: []const ValueType) void {
    self.allocator.free(@constCast(types));
}

fn compileFunctionDecl(self: *Compiler, fd: Ast.FunctionDeclaration) Error!void {
    // Save state
    const saved_next = self.scopes.getLocalVariablesIndex();
    const saved_scopes_len = self.scopes.scopes.items.len;
    // Build fresh scope env for function
    // Reset scopes to a single empty scope then add function scope.
    while (self.scopes.scopes.items.len > 1) self.scopes.exitScope();
    if (self.scopes.scopes.items.len == 0) try self.scopes.enterScope();
    self.scopes.scopes.items[0].variables.clearRetainingCapacity();
    // Use scope stack: base scope for params
    // , then body scope nested as needed by statements.
    self.scopes.setLocalVariablesIndex(0);

    // declare params
    for (fd.parameters) |param_id| {
        const name = self.identName(param_id);
        _ = self.scopes.declare(name, true) catch return error.UndefinedVariable;
    }

    var code = BytecodeWriter.init(self.allocator);
    defer code.deinit();

    for (fd.body) |stmt_id| {
        try self.compileStatement(&code, stmt_id);
    }
    // implicit return nil
    try self.emitCall(&code, "box_nil");
    try BytecodeWriter.function.@"return"(&code);
    try BytecodeWriter.control.end(&code);

    var w = BytecodeWriter.init(self.allocator);
    defer w.deinit();

    // locals = total next_local_index minus params (params are already in signature)
    const total_locals = self.scopes.getLocalVariablesIndex();
    const param_count: u32 = @intCast(fd.parameters.len);
    const local_only = if (total_locals > param_count)
        total_locals - param_count
    else
        0;
    const local_types = try self.allocI32Types(local_only);
    defer self.freeTypes(local_types);
    try BytecodeWriter.local.declare(&w, local_types);
    try w.writeBytes(code.bytes.items);

    const body_bytes = try w.toOwnedSlice();
    try self.user_function_bodies.append(self.allocator, .{
        .name = self.identName(fd.name),
        .body = body_bytes,
    });

    // restore scope state
    while (self.scopes.scopes.items.len > saved_scopes_len)
        self.scopes.exitScope();
    if (self.scopes.scopes.items.len == 0)
        try self.scopes.enterScope();
    self.scopes.scopes.items[0].variables.clearRetainingCapacity();
    self.scopes.setLocalVariablesIndex(saved_next);
}

fn emitCall(
    self: *Compiler,
    w: *BytecodeWriter,
    name: []const u8,
) Error!void {
    const idx = try funcIndex(name, self.user_functions.items);
    try BytecodeWriter.function.call(w, idx);
}

fn compileStatement(
    self: *Compiler,
    w: *BytecodeWriter,
    stmt_id: Ast.NodeId,
) Error!void {
    const node = self.ast.get(stmt_id);
    if (node.kind != .statement) return error.UnsupportedNode;
    switch (node.kind.statement) {
        .print => |s| {
            try self.compileExpression(w, s.expression);
            try self.emitCall(w, "print");
        },
        .println => |s| {
            try self.compileExpression(w, s.expression);
            try self.emitCall(w, "println");
        },
        .assign => |s| {
            const name = self.identName(s.identifier);
            try self.compileExpression(w, s.expression);
            const v = self.scopes.declare(name, false) catch
                return error.UndefinedVariable;
            try BytecodeWriter.local.set(w, v.index);
        },
        .local_assign => |s| {
            const name = self.identName(s.identifier);
            try self.compileExpression(w, s.expression);
            const v = self.scopes.declare(name, true) catch
                return error.UndefinedVariable;
            try BytecodeWriter.local.set(w, v.index);
        },
        .expression => |s| {
            // If it's a function call expression with a return, drop it.
            const expr_node = self.ast.get(s.expression);
            if (expr_node.kind == .expression and
                expr_node.kind.expression == .function_call)
            {
                const fc = expr_node.kind.expression.function_call;
                const name = self.identName(fc.name);
                try self.compileFunctionCallExpr(w, name, fc.arguments);
                const returns = try funcReturnCount(
                    name,
                    self.user_functions.items,
                );
                if (returns > 0) try BytecodeWriter.effect.drop(w);
            } else {
                try self.compileExpression(w, s.expression);
                try BytecodeWriter.effect.drop(w);
            }
        },
        .if_statement => |s| {
            try self.compileIf(w, s);
        },
        .while_statement => |s| {
            try self.compileWhile(w, s);
        },
        .for_statement => |s| {
            try self.compileFor(w, s);
        },
        .return_statement => |s| {
            try self.compileExpression(w, s.expression);
            try BytecodeWriter.function.@"return"(w);
        },
        .function_declaration => {
            // handled in pre-pass
        },
        .function_call => |s| {
            const name = self.identName(s.name);
            try self.compileFunctionCallExpr(w, name, s.arguments);
            const returns = try funcReturnCount(
                name,
                self.user_functions.items,
            );
            if (returns > 0) try BytecodeWriter.effect.drop(w);
        },
        .assert_statement => |s| {
            // trap if falsy.
            try self.compileExpression(w, s.expression);
            try self.emitCall(w, "is_truthy");
            try BytecodeWriter.i32.eqz(w);
            try BytecodeWriter.@"if".start(w, .void);
            try BytecodeWriter.effect.@"unreachable"(w);
            try BytecodeWriter.@"if".end(w);
        },
    }
}

fn compileIf(
    self: *Compiler,
    w: *BytecodeWriter,
    s: Ast.IfStatement,
) Error!void {
    try self.compileExpression(w, s.condition);
    try self.emitCall(w, "is_truthy");
    try BytecodeWriter.@"if".start(w, .void);

    try self.scopes.enterScope();
    for (s.then_branch) |stmt_id| try self.compileStatement(w, stmt_id);
    self.scopes.exitScope();

    if (s.elif_branches.len == 0 and s.else_branch == null) {
        try BytecodeWriter.@"if".end(w);
        return;
    }

    try BytecodeWriter.@"if".@"else"(w);

    if (s.elif_branches.len > 0) {
        try self.compileElifChain(w, s.elif_branches, 0, s.else_branch);
    } else if (s.else_branch) |else_body| {
        try self.scopes.enterScope();
        for (else_body) |stmt_id| try self.compileStatement(w, stmt_id);
        self.scopes.exitScope();
    }

    try BytecodeWriter.@"if".end(w);
}

fn compileElifChain(
    self: *Compiler,
    w: *BytecodeWriter,
    elifs: []const Ast.ElseIfBranch,
    index: usize,
    else_branch: ?[]const Ast.NodeId,
) Error!void {
    if (index >= elifs.len) {
        if (else_branch) |else_body| {
            try self.scopes.enterScope();
            for (else_body) |stmt_id| try self.compileStatement(w, stmt_id);
            self.scopes.exitScope();
        }
        return;
    }
    const elif = elifs[index];
    try self.compileExpression(w, elif.condition);
    try self.emitCall(w, "is_truthy");
    try BytecodeWriter.@"if".start(w, .void);

    try self.scopes.enterScope();
    for (elif.body) |stmt_id| try self.compileStatement(w, stmt_id);
    self.scopes.exitScope();

    if (index + 1 < elifs.len or else_branch != null) {
        try BytecodeWriter.@"if".@"else"(w);
        try self.compileElifChain(w, elifs, index + 1, else_branch);
    }
    try BytecodeWriter.@"if".end(w);
}

fn compileWhile(
    self: *Compiler,
    w: *BytecodeWriter,
    s: Ast.WhileStatement,
) Error!void {
    try self.scopes.enterScope();
    const counter_index = self.scopes.consumeScratchIndex();

    // counter = 0
    try BytecodeWriter.i32.@"const"(w, 0);
    try BytecodeWriter.local.set(w, counter_index);

    try BytecodeWriter.block.start(w, .void);
    try BytecodeWriter.loop.start(w, .void);

    // if counter >= 10000 trap
    try BytecodeWriter.local.get(w, counter_index);
    try BytecodeWriter.i32.@"const"(w, 10_000);
    try BytecodeWriter.i32.ge_unsigned(w);
    try BytecodeWriter.@"if".start(w, .void);
    try BytecodeWriter.effect.@"unreachable"(w);
    try BytecodeWriter.@"if".end(w);

    // counter++
    try BytecodeWriter.local.get(w, counter_index);
    try BytecodeWriter.i32.@"const"(w, 1);
    try BytecodeWriter.i32.add(w);
    try BytecodeWriter.local.set(w, counter_index);

    // condition
    try self.compileExpression(w, s.condition);
    try self.emitCall(w, "is_truthy");
    try BytecodeWriter.i32.eqz(w);
    try BytecodeWriter.loop.br_if(w, 1); // break to outer block

    // body in inner scope
    try self.scopes.enterScope();
    for (s.body) |stmt_id| try self.compileStatement(w, stmt_id);
    self.scopes.exitScope();

    try BytecodeWriter.loop.br(w, 0);
    try BytecodeWriter.loop.end(w);
    try BytecodeWriter.block.end(w);

    self.scopes.exitScope();
}

fn compileFor(
    self: *Compiler,
    w: *BytecodeWriter,
    s: Ast.ForStatement,
) Error!void {
    // for assignment, condition [, increment] do body end
    // init assignment,
    // then loop while (asc ? i<=cond : i>=cond)
    // depending on step sign.
    try self.scopes.enterScope();
    // init
    try self.compileStatement(w, s.assignment);
    // get loop var index
    // assignment must be assign/local_assign to identifier
    const assign_node = self.ast.get(s.assignment);
    const loop_var_name = switch (assign_node.kind.statement) {
        .assign => |a| self.identName(a.identifier),
        .local_assign => |a| self.identName(a.identifier),
        else => return error.UnsupportedNode,
    };
    const loop_var = self.scopes.get(loop_var_name) orelse
        return error.UndefinedVariable;

    const is_desc_index = self.scopes.consumeScratchIndex();
    const counter_index = self.scopes.consumeScratchIndex();
    const step_index = self.scopes.consumeScratchIndex();
    const limit_index = self.scopes.consumeScratchIndex();

    // step
    if (s.increment) |inc| {
        try self.compileExpression(w, inc);
    } else {
        try BytecodeWriter.f64.@"const"(w, 1.0);
        try self.emitCall(w, "box_number");
    }
    try BytecodeWriter.local.set(w, step_index);

    // limit
    try self.compileExpression(w, s.condition);
    try BytecodeWriter.local.set(w, limit_index);

    // is_descending = unbox(step) < 0
    try BytecodeWriter.local.get(w, step_index);
    try self.emitCall(w, "unbox_number");
    try BytecodeWriter.f64.@"const"(w, 0.0);
    try BytecodeWriter.f64.lt(w);
    try BytecodeWriter.local.set(w, is_desc_index);

    // counter = 0
    try BytecodeWriter.i32.@"const"(w, 0);
    try BytecodeWriter.local.set(w, counter_index);

    try BytecodeWriter.block.start(w, .void);
    try BytecodeWriter.loop.start(w, .void);

    // infinite loop guard
    try BytecodeWriter.local.get(w, counter_index);
    try BytecodeWriter.i32.@"const"(w, 10_000);
    try BytecodeWriter.i32.ge_unsigned(w);
    try BytecodeWriter.@"if".start(w, .void);
    try BytecodeWriter.effect.@"unreachable"(w);
    try BytecodeWriter.@"if".end(w);

    try BytecodeWriter.local.get(w, counter_index);
    try BytecodeWriter.i32.@"const"(w, 1);
    try BytecodeWriter.i32.add(w);
    try BytecodeWriter.local.set(w, counter_index);

    // break condition: descending ? (i < limit) : (i > limit)
    try BytecodeWriter.local.get(w, is_desc_index);
    try BytecodeWriter.@"if".start(w, .i32);
    try BytecodeWriter.local.get(w, loop_var.index);
    try self.emitCall(w, "unbox_number");
    try BytecodeWriter.local.get(w, limit_index);
    try self.emitCall(w, "unbox_number");
    try BytecodeWriter.f64.lt(w);
    try BytecodeWriter.@"if".@"else"(w);
    try BytecodeWriter.local.get(w, loop_var.index);
    try self.emitCall(w, "unbox_number");
    try BytecodeWriter.local.get(w, limit_index);
    try self.emitCall(w, "unbox_number");
    try BytecodeWriter.f64.gt(w);
    try BytecodeWriter.@"if".end(w);
    try BytecodeWriter.loop.br_if(w, 1);

    // body
    try self.scopes.enterScope();
    for (s.body) |stmt_id| try self.compileStatement(w, stmt_id);
    self.scopes.exitScope();

    // i = i + step
    try BytecodeWriter.local.get(w, loop_var.index);
    try self.emitCall(w, "unbox_number");
    try BytecodeWriter.local.get(w, step_index);
    try self.emitCall(w, "unbox_number");
    try BytecodeWriter.f64.add(w);
    try self.emitCall(w, "box_number");
    try BytecodeWriter.local.set(w, loop_var.index);

    try BytecodeWriter.loop.br(w, 0);
    try BytecodeWriter.loop.end(w);
    try BytecodeWriter.block.end(w);

    self.scopes.exitScope();
}

fn compileExpression(
    self: *Compiler,
    w: *BytecodeWriter,
    expr_id: Ast.NodeId,
) Error!void {
    const node = self.ast.get(expr_id);
    if (node.kind != .expression)
        return error.UnsupportedNode;
    switch (node.kind.expression) {
        .number => |n| {
            try BytecodeWriter.f64.@"const"(w, n.value);
            try self.emitCall(w, "box_number");
        },
        .boolean => |b| {
            try BytecodeWriter.i32.@"const"(w, if (b.value) 1 else 0);
            try self.emitCall(w, "box_bool");
        },
        .string => |s| {
            const raw = s.value;
            // strip surrounding quotes if present
            const inner = if (raw.len >= 2 and
                raw[0] == '"' and
                raw[raw.len - 1] == '"')
                raw[1 .. raw.len - 1]
            else
                raw;
            const offset = try self.strings.getOffset(inner);
            const len: i32 = @intCast(inner.len);
            try BytecodeWriter.i32.@"const"(w, @intCast(offset));
            try BytecodeWriter.i32.@"const"(w, len);
            try self.emitCall(w, "box_string");
        },
        .identifier => |id| {
            const v = self.scopes.get(id.name) orelse
                return error.UndefinedVariable;
            try BytecodeWriter.local.get(w, v.index);
        },
        .grouping => |g| {
            try self.compileExpression(w, g.expression);
        },
        .unary => |u| {
            try self.compileUnary(w, u);
        },
        .binary => |b| {
            try self.compileBinary(w, b);
        },
        .function_call => |fc| {
            const name = self.identName(fc.name);
            try self.compileFunctionCallExpr(w, name, fc.arguments);
        },
    }
}

fn compileUnary(
    self: *Compiler,
    w: *BytecodeWriter,
    u: Ast.UnaryExpression,
) Error!void {
    switch (u.operator) {
        .positive => {
            // no-op, just evaluate
            try self.compileExpression(w, u.operand);
        },
        .negative => {
            // -(expr) => box_number(-unbox_number(expr))
            // optimize literal
            const op_node = self.ast.get(u.operand);
            if (op_node.kind == .expression and
                op_node.kind.expression == .number)
            {
                try BytecodeWriter.f64.@"const"(
                    w,
                    -op_node.kind.expression.number.value,
                );
                try self.emitCall(w, "box_number");
                return;
            }
            try self.compileExpression(w, u.operand);
            try self.emitCall(w, "unbox_number");
            try BytecodeWriter.f64.neg(w);
            try self.emitCall(w, "box_number");
        },
        .bitwise_not => {
            try self.compileExpression(w, u.operand);
            try self.emitCall(w, "unbox_number");
            try BytecodeWriter.f64.@"const"(w, 0.0);
            try BytecodeWriter.f64.eq(w);
            try self.emitCall(w, "box_bool");
        },
    }
}

fn compileFunctionCallExpr(self: *Compiler, w: *BytecodeWriter, name: []const u8, args: []const Ast.NodeId) Error!void {
    // Handle known builtins by name.
    if (std.mem.eql(u8, name, "is_string")) {
        if (args.len != 1) return error.WrongArgumentCount;
        try self.compileExpression(w, args[0]);
        try self.emitCall(w, "is_string");
        try self.emitCall(w, "box_bool");
        return;
    }
    // user-defined or known function
    // find function def
    var found = false;
    var param_count: usize = 0;
    for (defined_functions) |def| {
        if (std.mem.eql(u8, def.name, name)) {
            found = true;
            param_count = def.type.params.len;
            break;
        }
    }
    if (!found) {
        for (import_functions) |imp| {
            if (std.mem.eql(u8, imp.name, name)) {
                found = true;
                param_count = imp.type.params.len;
                break;
            }
        }
    }
    if (!found) {
        for (self.user_functions.items) |u| {
            if (std.mem.eql(u8, u.name, name)) {
                found = true;
                param_count = u.type.params.len;
                break;
            }
        }
    }
    if (!found) return error.UndefinedFunction;
    if (args.len != param_count) return error.WrongArgumentCount;

    for (args) |arg| try self.compileExpression(w, arg);
    try self.emitCall(w, name);
}

fn compileBinary(
    self: *Compiler,
    w: *BytecodeWriter,
    b: Ast.BinaryExpression,
) Error!void {
    switch (b.operator) {
        .add => try self.compileAdd(w, b.left, b.right),
        .subtract, .multiply, .divide => try self.compileArithmetic(
            w,
            b.operator,
            b.left,
            b.right,
        ),
        .modulo => {
            try self.compileExpression(w, b.left);
            try self.emitCall(w, "unbox_number");
            try self.compileExpression(w, b.right);
            try self.emitCall(w, "unbox_number");
            try self.emitCall(w, "mod");
            try self.emitCall(w, "box_number");
        },
        .power => {
            try self.compileExpression(w, b.left);
            try self.emitCall(w, "unbox_number");
            try self.compileExpression(w, b.right);
            try self.emitCall(w, "unbox_number");
            try self.emitCall(w, "math_pow");
            try self.emitCall(w, "box_number");
        },
        .equal,
        .not_equal,
        .less,
        .greater,
        .less_equal,
        .greater_equal,
        => try self.compileComparison(
            w,
            b.operator,
            b.left,
            b.right,
        ),
        .logical_and => try self.compileAnd(w, b.left, b.right),
        .logical_or => try self.compileOr(w, b.left, b.right),
    }
}

fn compileAdd(
    self: *Compiler,
    w: *BytecodeWriter,
    left: Ast.NodeId,
    right: Ast.NodeId,
) Error!void {
    // Need to evaluate left/right once each. Use locals.
    const left_idx = self.scopes.consumeScratchIndex();
    const right_idx = self.scopes.consumeScratchIndex();

    try self.compileExpression(w, left);
    try BytecodeWriter.local.set(w, left_idx);
    try self.compileExpression(w, right);
    try BytecodeWriter.local.set(w, right_idx);

    try BytecodeWriter.local.get(w, left_idx);
    try self.emitCall(w, "is_string");
    try BytecodeWriter.local.get(w, right_idx);
    try self.emitCall(w, "is_string");
    try BytecodeWriter.i32.@"or"(w);
    try BytecodeWriter.@"if".start(w, .i32);

    try BytecodeWriter.local.get(w, left_idx);
    try BytecodeWriter.local.get(w, right_idx);
    try self.emitCall(w, "concat");

    try BytecodeWriter.@"if".@"else"(w);

    try BytecodeWriter.local.get(w, left_idx);
    try self.emitCall(w, "is_bool");
    try BytecodeWriter.local.get(w, right_idx);
    try self.emitCall(w, "is_bool");
    try BytecodeWriter.i32.@"or"(w);
    try BytecodeWriter.@"if".start(w, .i32);

    try BytecodeWriter.local.get(w, left_idx);
    try self.emitCall(w, "to_number");
    try self.emitCall(w, "unbox_number");
    try BytecodeWriter.local.get(w, right_idx);
    try self.emitCall(w, "to_number");
    try self.emitCall(w, "unbox_number");
    try BytecodeWriter.f64.add(w);
    try self.emitCall(w, "box_number");

    try BytecodeWriter.@"if".@"else"(w);

    try BytecodeWriter.local.get(w, left_idx);
    try self.emitCall(w, "unbox_number");
    try BytecodeWriter.local.get(w, right_idx);
    try self.emitCall(w, "unbox_number");
    try BytecodeWriter.f64.add(w);
    try self.emitCall(w, "box_number");

    try BytecodeWriter.@"if".end(w);
    try BytecodeWriter.@"if".end(w);
}

fn compileArithmetic(
    self: *Compiler,
    w: *BytecodeWriter,
    op: Ast.BinaryOperator,
    left: Ast.NodeId,
    right: Ast.NodeId,
) Error!void {
    try self.compileExpression(w, left);
    try self.emitCall(w, "unbox_number");
    try self.compileExpression(w, right);
    try self.emitCall(w, "unbox_number");
    switch (op) {
        .subtract => try BytecodeWriter.f64.sub(w),
        .multiply => try BytecodeWriter.f64.mul(w),
        .divide => try BytecodeWriter.f64.div(w),
        else => return error.UnsupportedNode,
    }
    try self.emitCall(w, "box_number");
}

fn compileComparison(
    self: *Compiler,
    w: *BytecodeWriter,
    op: Ast.BinaryOperator,
    left: Ast.NodeId,
    right: Ast.NodeId,
) Error!void {
    try self.compileExpression(w, left);
    try self.emitCall(w, "unbox_number");
    try self.compileExpression(w, right);
    try self.emitCall(w, "unbox_number");
    switch (op) {
        .equal => try BytecodeWriter.f64.eq(w),
        .not_equal => try BytecodeWriter.f64.ne(w),
        .less => try BytecodeWriter.f64.lt(w),
        .greater => try BytecodeWriter.f64.gt(w),
        .less_equal => try BytecodeWriter.f64.le(w),
        .greater_equal => try BytecodeWriter.f64.ge(w),
        else => return error.UnsupportedNode,
    }
    try self.emitCall(w, "box_bool");
}

fn compileAnd(
    self: *Compiler,
    w: *BytecodeWriter,
    left: Ast.NodeId,
    right: Ast.NodeId,
) Error!void {
    const scratch = self.scopes.consumeScratchIndex();
    try self.compileExpression(w, left);
    try BytecodeWriter.local.tee(w, scratch);
    try self.emitCall(w, "is_truthy");
    try BytecodeWriter.@"if".start(w, .i32);
    try self.compileExpression(w, right);
    try BytecodeWriter.@"if".@"else"(w);
    try BytecodeWriter.local.get(w, scratch);
    try BytecodeWriter.@"if".end(w);
}

fn compileOr(
    self: *Compiler,
    w: *BytecodeWriter,
    left: Ast.NodeId,
    right: Ast.NodeId,
) Error!void {
    const scratch = self.scopes.consumeScratchIndex();
    try self.compileExpression(w, left);
    try BytecodeWriter.local.tee(w, scratch);
    try self.emitCall(w, "is_truthy");
    try BytecodeWriter.@"if".start(w, .i32);
    try BytecodeWriter.local.get(w, scratch);
    try BytecodeWriter.@"if".@"else"(w);
    try self.compileExpression(w, right);
    try BytecodeWriter.@"if".end(w);
}

fn emitModule(
    self: *Compiler,
    main_body: []const u8,
) Error!CompileResult {
    var out = BytecodeWriter.init(self.allocator);
    defer out.deinit();
    // Header
    try out.writeBytes(&.{ 0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00 });
    // Collect types (dedup)
    var types: std.ArrayList(FunctionType) = .empty;
    defer types.deinit(self.allocator);
    var type_indices: std.ArrayList(u32) = .empty;
    defer type_indices.deinit(self.allocator);

    const total_funcs = import_functions.len +
        defined_functions.len +
        self.user_functions.items.len;
    try type_indices.ensureTotalCapacity(self.allocator, total_funcs);

    // helper to intern type
    const Intern = struct {
        fn eql(a: FunctionType, b: FunctionType) bool {
            if (a.params.len != b.params.len or
                a.results.len != b.results.len) return false;
            for (a.params, b.params) |pa, pb| if (pa != pb) return false;
            for (a.results, b.results) |ra, rb| if (ra != rb) return false;
            return true;
        }
        fn intern(
            types_list: *std.ArrayList(FunctionType),
            alloc: std.mem.Allocator,
            t: FunctionType,
        ) !u32 {
            for (types_list.items, 0..) |existing, i| {
                if (eql(existing, t)) return @intCast(i);
            }
            const idx: u32 = @intCast(types_list.items.len);
            try types_list.append(alloc, t);
            return idx;
        }
    };

    // imports
    for (import_functions) |imp| {
        const idx = try Intern.intern(&types, self.allocator, imp.type);
        try type_indices.append(self.allocator, idx);
    }
    // defined
    for (defined_functions) |def| {
        const idx = try Intern.intern(&types, self.allocator, def.type);
        try type_indices.append(self.allocator, idx);
    }
    // user
    for (self.user_functions.items) |u| {
        const idx = try Intern.intern(&types, self.allocator, u.type);
        try type_indices.append(self.allocator, idx);
    }

    // Type section
    {
        var sec = BytecodeWriter.init(self.allocator);
        defer sec.deinit();
        try sec.writeULEB(@intCast(types.items.len));
        for (types.items) |t| {
            try sec.writeByte(0x60);
            try sec.writeULEB(@intCast(t.params.len));
            for (t.params) |p| try sec.writeByte(@backingInt(p));
            try sec.writeULEB(@intCast(t.results.len));
            for (t.results) |r| try sec.writeByte(@backingInt(r));
        }
        try out.writeSection(1, sec.bytes.items);
    }

    // Import section
    if (!self.is_standalone) {
        var sec = BytecodeWriter.init(self.allocator);
        defer sec.deinit();
        try sec.writeULEB(@intCast(import_functions.len));
        for (import_functions, 0..) |imp, i| {
            try sec.writeString(imp.module);
            try sec.writeString(imp.name);
            try sec.writeByte(0x00); // func import
            try sec.writeULEB(type_indices.items[i]);
        }
        try out.writeSection(2, sec.bytes.items);
    }

    // Function section
    // ..(defined + user (+ imports as internal in standalone mode))
    {
        var sec = BytecodeWriter.init(self.allocator);
        defer sec.deinit();
        const internal_import_count: usize = if (self.is_standalone)
            import_functions.len
        else
            0;
        const count = internal_import_count +
            defined_functions.len +
            self.user_functions.items.len;
        try sec.writeULEB(@intCast(count));
        const start = if (self.is_standalone)
            0
        else
            import_functions.len;
        for (start..start + count) |i|
            try sec.writeULEB(type_indices.items[i]);
        try out.writeSection(3, sec.bytes.items);
    }

    // Memory section (1 memory, min 1 page)
    {
        var sec = BytecodeWriter.init(self.allocator);
        defer sec.deinit();
        try sec.writeULEB(1); // 1 memory
        try sec.writeByte(0x00); // limits: min only
        try sec.writeULEB(1); // min 1 page
        try out.writeSection(5, sec.bytes.items);
    }

    // Global section (1 mutable i32 heap ptr)
    {
        var sec = BytecodeWriter.init(self.allocator);
        defer sec.deinit();
        try sec.writeULEB(1);
        try sec.writeValueType(.i32);
        try sec.writeByte(0x01); // mutable
        const heap_start: i32 = @intCast(self.strings.getBytes().len);
        try BytecodeWriter.i32.@"const"(&sec, heap_start);
        try BytecodeWriter.control.end(&sec);
        try out.writeSection(6, sec.bytes.items);
    }

    // Export section (main, memory)
    {
        var sec = BytecodeWriter.init(self.allocator);
        defer sec.deinit();
        try sec.writeULEB(2);
        // main
        try sec.writeString("main");
        try sec.writeByte(0x00);
        try sec.writeULEB(try self.mainFuncIndex());
        // memory
        try sec.writeString("memory");
        try sec.writeByte(0x02);
        try sec.writeULEB(0);
        try out.writeSection(7, sec.bytes.items);
    }

    // Code section
    {
        var sec = BytecodeWriter.init(self.allocator);
        defer sec.deinit();
        const import_internal_count: usize = if (self.is_standalone)
            import_functions.len
        else
            0;
        try sec.writeULEB(
            @intCast(
                import_internal_count +
                    defined_functions.len +
                    self.user_functions.items.len,
            ),
        );

        if (self.is_standalone) {
            for (import_functions) |imp| {
                const body_bytes = try self.getDefinedBody(
                    imp.name,
                    main_body,
                );
                defer self.allocator.free(body_bytes);
                try sec.writeULEB(@intCast(body_bytes.len));
                try sec.writeBytes(body_bytes);
            }
        }

        for (defined_functions) |def| {
            const body_bytes = try self.getDefinedBody(def.name, main_body);
            defer self.allocator.free(body_bytes);
            try sec.writeULEB(@intCast(body_bytes.len));
            try sec.writeBytes(body_bytes);
        }
        for (self.user_functions.items) |u| {
            const body_bytes = self.getUserBody(u.name) orelse
                return error.UndefinedFunction;
            try sec.writeULEB(@intCast(body_bytes.len));
            try sec.writeBytes(body_bytes);
        }
        try out.writeSection(10, sec.bytes.items);
    }

    // Data section (string bytes)
    {
        const data = self.strings.getBytes();
        if (data.len > 0) {
            var sec = BytecodeWriter.init(self.allocator);
            defer sec.deinit();
            try sec.writeULEB(1); // 1 segment
            try sec.writeByte(0x00); // active, memory 0
            try BytecodeWriter.i32.@"const"(&sec, 0);
            try BytecodeWriter.control.end(&sec);
            try sec.writeULEB(@intCast(data.len));
            try sec.writeBytes(data);
            try out.writeSection(11, sec.bytes.items);
        }
    }

    const bytes = try out.toOwnedSlice();
    errdefer self.allocator.free(bytes);
    const strings_copy = try self.allocator.dupe(
        u8,
        self.strings.getBytes(),
    );
    return .{ .bytes = bytes, .strings = strings_copy };
}

fn getUserBody(self: *Compiler, name: []const u8) ?[]const u8 {
    for (self.user_function_bodies.items) |b| {
        if (std.mem.eql(u8, b.name, name)) return b.body;
    }
    return null;
}

fn getDefinedBody(
    self: *Compiler,
    name: []const u8,
    main_body: []const u8,
) Error![]u8 {
    if (std.mem.eql(u8, name, "main")) return try self.allocator.dupe(u8, main_body);
    if (std.mem.eql(u8, name, "mod")) return try self.bodyMod();
    if (std.mem.eql(u8, name, "is_truthy")) return try self.bodyIsTruthy();
    if (std.mem.eql(u8, name, "is_string")) return try self.bodyIsString();
    if (std.mem.eql(u8, name, "is_bool")) return try self.bodyIsBool();
    if (std.mem.eql(u8, name, "to_number")) return try self.bodyToNumber();
    if (std.mem.eql(u8, name, "concat")) return try self.bodyConcat();
    if (std.mem.eql(u8, name, "memory_copy")) return try self.bodyMemoryCopy();
    if (std.mem.eql(u8, name, "box_number")) return try self.bodyBoxNumber();
    if (std.mem.eql(u8, name, "unbox_number")) return try self.bodyUnboxNumber();
    if (std.mem.eql(u8, name, "box_bool")) return try self.bodyBoxBool();
    if (std.mem.eql(u8, name, "box_string")) return try self.bodyBoxString();
    if (std.mem.eql(u8, name, "box_nil")) return try self.bodyBoxNil();
    if (std.mem.eql(u8, name, "ensure_space")) return try self.bodyEnsureSpace();
    // stubs for env imports when compiled as internal
    if (std.mem.eql(u8, name, "print")) return try self.bodyStubVoid1();
    if (std.mem.eql(u8, name, "println")) return try self.bodyStubVoid1();
    if (std.mem.eql(u8, name, "to_string")) return try self.bodyStubIdentity();
    if (std.mem.eql(u8, name, "math_pow")) return try self.bodyMathPow();
    return error.UndefinedFunction;
}

fn bodyStubVoid1(self: *Compiler) Error![]u8 {
    var w = BytecodeWriter.init(self.allocator);
    defer w.deinit();
    try BytecodeWriter.local.declare(&w, &.{});
    try BytecodeWriter.control.end(&w);
    return try w.toOwnedSlice();
}

fn bodyStubIdentity(self: *Compiler) Error![]u8 {
    var w = BytecodeWriter.init(self.allocator);
    defer w.deinit();
    try BytecodeWriter.local.declare(&w, &.{});
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.control.end(&w);
    return try w.toOwnedSlice();
}

fn bodyMathPow(self: *Compiler) Error![]u8 {
    // Note(drew) Simple, return base (not correct for real pow).
    var w = BytecodeWriter.init(self.allocator);
    defer w.deinit();
    try BytecodeWriter.local.declare(&w, &.{});
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.control.end(&w);
    return try w.toOwnedSlice();
}

fn bodyMod(self: *Compiler) Error![]u8 {
    var w = BytecodeWriter.init(self.allocator);
    defer w.deinit();
    try BytecodeWriter.local.declare(&w, &.{});
    // a - b * trunc(a/b)
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.local.get(&w, 1);
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.local.get(&w, 1);
    try BytecodeWriter.f64.div(&w);
    try BytecodeWriter.f64.trunc(&w);
    try BytecodeWriter.f64.mul(&w);
    try BytecodeWriter.f64.sub(&w);
    try BytecodeWriter.control.end(&w);
    return try w.toOwnedSlice();
}

fn bodyIsString(self: *Compiler) Error![]u8 {
    var w = BytecodeWriter.init(self.allocator);
    defer w.deinit();
    try BytecodeWriter.local.declare(&w, &.{});
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.i32.load(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 2);
    try BytecodeWriter.i32.eq(&w);
    try BytecodeWriter.control.end(&w);
    return try w.toOwnedSlice();
}

fn bodyIsBool(self: *Compiler) Error![]u8 {
    var w = BytecodeWriter.init(self.allocator);
    defer w.deinit();
    try BytecodeWriter.local.declare(&w, &.{});
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.i32.load(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 3);
    try BytecodeWriter.i32.eq(&w);
    try BytecodeWriter.control.end(&w);
    return try w.toOwnedSlice();
}

fn bodyIsTruthy(self: *Compiler) Error![]u8 {
    var w = BytecodeWriter.init(self.allocator);
    defer w.deinit();
    try BytecodeWriter.local.declare(&w, &.{});

    // if tag == 1 (number)
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.i32.load(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 1);
    try BytecodeWriter.i32.eq(&w);
    try BytecodeWriter.@"if".start(&w, .i32);
    // number != 0
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 8);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.f64.load(&w, 0);
    try BytecodeWriter.f64.@"const"(&w, 0.0);
    try BytecodeWriter.f64.ne(&w);
    try BytecodeWriter.@"if".@"else"(&w);

    // else if tag == 3 (bool)
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.i32.load(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 3);
    try BytecodeWriter.i32.eq(&w);
    try BytecodeWriter.@"if".start(&w, .i32);
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 4);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.i32.load(&w, 0);
    try BytecodeWriter.@"if".@"else"(&w);

    // else if tag == 2 (string) length > 0
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.i32.load(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 2);
    try BytecodeWriter.i32.eq(&w);
    try BytecodeWriter.@"if".start(&w, .i32);
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 8);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.i32.load(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 0);
    try BytecodeWriter.i32.ne(&w);
    try BytecodeWriter.@"if".@"else"(&w);

    // nil/unknown
    try BytecodeWriter.i32.@"const"(&w, 0);
    try BytecodeWriter.@"if".end(&w);
    try BytecodeWriter.@"if".end(&w);
    try BytecodeWriter.@"if".end(&w);

    try BytecodeWriter.control.end(&w);
    return try w.toOwnedSlice();
}

fn bodyBoxNumber(self: *Compiler) Error![]u8 {
    // param: f64 value (local 0). local 1: temp ptr
    var w = BytecodeWriter.init(self.allocator);
    defer w.deinit();
    try BytecodeWriter.local.declare(&w, &.{.i32});

    // ensure space 16
    try BytecodeWriter.i32.@"const"(&w, 16);
    try self.emitCall(&w, "ensure_space");

    // temp_ptr = heap_ptr (global 0)
    try BytecodeWriter.global.get(&w, 0);
    try BytecodeWriter.local.set(&w, 1);

    // store tag 1
    try BytecodeWriter.local.get(&w, 1);
    try BytecodeWriter.i32.@"const"(&w, 1);
    try BytecodeWriter.i32.store(&w, 0);

    // store f64 at +8
    try BytecodeWriter.local.get(&w, 1);
    try BytecodeWriter.i32.@"const"(&w, 8);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.f64.store(&w, 0);

    // heap_ptr += 16
    try BytecodeWriter.global.get(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 16);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.global.set(&w, 0);

    // return temp_ptr
    try BytecodeWriter.local.get(&w, 1);
    try BytecodeWriter.control.end(&w);
    return try w.toOwnedSlice();
}

fn bodyUnboxNumber(self: *Compiler) Error![]u8 {
    var w = BytecodeWriter.init(self.allocator);
    defer w.deinit();
    try BytecodeWriter.local.declare(&w, &.{});
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 8);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.f64.load(&w, 0);
    try BytecodeWriter.control.end(&w);
    return try w.toOwnedSlice();
}

fn bodyBoxBool(self: *Compiler) Error![]u8 {
    // param i32 bool, local1 ptr
    var w = BytecodeWriter.init(self.allocator);
    defer w.deinit();
    try BytecodeWriter.local.declare(&w, &.{.i32});

    try BytecodeWriter.i32.@"const"(&w, 16);
    try self.emitCall(&w, "ensure_space");

    try BytecodeWriter.global.get(&w, 0);
    try BytecodeWriter.local.set(&w, 1);

    // tag 3
    try BytecodeWriter.local.get(&w, 1);
    try BytecodeWriter.i32.@"const"(&w, 3);
    try BytecodeWriter.i32.store(&w, 0);

    // value at +4
    try BytecodeWriter.local.get(&w, 1);
    try BytecodeWriter.i32.@"const"(&w, 4);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.i32.store(&w, 0);

    // heap_ptr += 16
    try BytecodeWriter.global.get(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 16);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.global.set(&w, 0);

    try BytecodeWriter.local.get(&w, 1);
    try BytecodeWriter.control.end(&w);
    return try w.toOwnedSlice();
}

fn bodyBoxString(self: *Compiler) Error![]u8 {
    // params: offset (0), len (1), local2 ptr
    var w = BytecodeWriter.init(self.allocator);
    defer w.deinit();
    try BytecodeWriter.local.declare(&w, &.{.i32});

    try BytecodeWriter.i32.@"const"(&w, 16);
    try self.emitCall(&w, "ensure_space");

    try BytecodeWriter.global.get(&w, 0);
    try BytecodeWriter.local.set(&w, 2);

    // tag 2
    try BytecodeWriter.local.get(&w, 2);
    try BytecodeWriter.i32.@"const"(&w, 2);
    try BytecodeWriter.i32.store(&w, 0);

    // offset at +4
    try BytecodeWriter.local.get(&w, 2);
    try BytecodeWriter.i32.@"const"(&w, 4);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.i32.store(&w, 0);

    // len at +8
    try BytecodeWriter.local.get(&w, 2);
    try BytecodeWriter.i32.@"const"(&w, 8);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.local.get(&w, 1);
    try BytecodeWriter.i32.store(&w, 0);

    // heap_ptr += 16
    try BytecodeWriter.global.get(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 16);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.global.set(&w, 0);

    try BytecodeWriter.local.get(&w, 2);
    try BytecodeWriter.control.end(&w);
    return try w.toOwnedSlice();
}

fn bodyBoxNil(self: *Compiler) Error![]u8 {
    var w = BytecodeWriter.init(self.allocator);
    defer w.deinit();
    try BytecodeWriter.local.declare(&w, &.{.i32});

    try BytecodeWriter.i32.@"const"(&w, 16);
    try self.emitCall(&w, "ensure_space");

    try BytecodeWriter.global.get(&w, 0);
    try BytecodeWriter.local.set(&w, 0);

    // tag 0
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 0);
    try BytecodeWriter.i32.store(&w, 0);

    // heap_ptr += 16
    try BytecodeWriter.global.get(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 16);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.global.set(&w, 0);

    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.control.end(&w);
    return try w.toOwnedSlice();
}

fn bodyEnsureSpace(self: *Compiler) Error![]u8 {
    // param: size_needed (0), local1 current_ptr
    var w = BytecodeWriter.init(self.allocator);
    defer w.deinit();
    try BytecodeWriter.local.declare(&w, &.{.i32});

    // currentPtr = global heap ptr
    try BytecodeWriter.global.get(&w, 0);
    try BytecodeWriter.local.set(&w, 1);

    // if (currentPtr + sizeNeeded) > memory.size * 65536
    try BytecodeWriter.local.get(&w, 1);
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.i32.add(&w);

    try BytecodeWriter.memory.size(&w);
    try BytecodeWriter.i32.@"const"(&w, 16);
    try BytecodeWriter.i32.shl(&w);

    try BytecodeWriter.i32.gt_unsigned(&w);
    try BytecodeWriter.@"if".start(&w, .void);

    // pages = ceil(sizeNeeded / 65536) = (sizeNeeded + 65535) >> 16
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 65535);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.i32.@"const"(&w, 16);
    try BytecodeWriter.i32.shr_unsigned(&w);
    try BytecodeWriter.memory.grow(&w);
    try BytecodeWriter.effect.drop(&w);

    try BytecodeWriter.@"if".end(&w);
    try BytecodeWriter.control.end(&w);
    return try w.toOwnedSlice();
}

fn bodyMemoryCopy(self: *Compiler) Error![]u8 {
    // params: from(0), to(1), len(2) ; locals: i(3), byte(4)
    var w = BytecodeWriter.init(self.allocator);
    defer w.deinit();
    try BytecodeWriter.local.declare(&w, &.{ .i32, .i32 });

    // i = 0
    try BytecodeWriter.i32.@"const"(&w, 0);
    try BytecodeWriter.local.set(&w, 3);

    try BytecodeWriter.block.start(&w, .void);
    try BytecodeWriter.loop.start(&w, .void);

    // if i >= len break
    try BytecodeWriter.local.get(&w, 3);
    try BytecodeWriter.local.get(&w, 2);
    try BytecodeWriter.i32.ge_signed(&w);
    try BytecodeWriter.loop.br_if(&w, 1);

    // byte = load8(from + i)
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.local.get(&w, 3);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.i32.load8_unsigned(&w, 0);
    try BytecodeWriter.local.set(&w, 4);

    // store8(to + i, byte)
    try BytecodeWriter.local.get(&w, 1);
    try BytecodeWriter.local.get(&w, 3);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.local.get(&w, 4);
    try BytecodeWriter.i32.store8(&w, 0);

    // i++
    try BytecodeWriter.local.get(&w, 3);
    try BytecodeWriter.i32.@"const"(&w, 1);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.local.set(&w, 3);

    try BytecodeWriter.loop.br(&w, 0);
    try BytecodeWriter.loop.end(&w);
    try BytecodeWriter.block.end(&w);

    try BytecodeWriter.control.end(&w);
    return try w.toOwnedSlice();
}

fn bodyToNumber(self: *Compiler) Error![]u8 {
    // param: boxed ptr (0)
    var w = BytecodeWriter.init(self.allocator);
    defer w.deinit();
    try BytecodeWriter.local.declare(&w, &.{});

    // tag == 1 number
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.i32.load(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 1);
    try BytecodeWriter.i32.eq(&w);
    try BytecodeWriter.@"if".start(&w, .f64);
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 8);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.f64.load(&w, 0);
    try BytecodeWriter.@"if".@"else"(&w);

    // tag == 3 bool
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.i32.load(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 3);
    try BytecodeWriter.i32.eq(&w);
    try BytecodeWriter.@"if".start(&w, .f64);
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 4);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.i32.load(&w, 0);
    try BytecodeWriter.f64.convert_i32_signed(&w);
    try BytecodeWriter.@"if".@"else"(&w);

    // tag == 2 string -> NaN
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.i32.load(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 2);
    try BytecodeWriter.i32.eq(&w);
    try BytecodeWriter.@"if".start(&w, .f64);
    try BytecodeWriter.f64.@"const"(&w, std.math.nan(f64));
    try BytecodeWriter.@"if".@"else"(&w);
    // nil -> 0
    try BytecodeWriter.f64.@"const"(&w, 0.0);
    try BytecodeWriter.@"if".end(&w);
    try BytecodeWriter.@"if".end(&w);
    try BytecodeWriter.@"if".end(&w);

    try self.emitCall(&w, "box_number");
    try BytecodeWriter.control.end(&w);
    return try w.toOwnedSlice();
}

fn bodyConcat(self: *Compiler) Error![]u8 {
    // params: left(0) right(1)
    // locals: 2 leftOff,3 leftLen,4 rightOff,5 rightLen,6 resultOff
    var w = BytecodeWriter.init(self.allocator);
    defer w.deinit();
    try BytecodeWriter.local.declare(&w, &.{ .i32, .i32, .i32, .i32, .i32 });

    try BytecodeWriter.i32.@"const"(&w, 16);
    try self.emitCall(&w, "ensure_space");

    // left = to_string(left)
    try BytecodeWriter.local.get(&w, 0);
    try self.emitCall(&w, "to_string");
    try BytecodeWriter.local.set(&w, 0);

    // right = to_string(right)
    try BytecodeWriter.local.get(&w, 1);
    try self.emitCall(&w, "to_string");
    try BytecodeWriter.local.set(&w, 1);

    // leftOff = left+4 load
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 4);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.i32.load(&w, 0);
    try BytecodeWriter.local.set(&w, 2);

    // leftLen = left+8 load
    try BytecodeWriter.local.get(&w, 0);
    try BytecodeWriter.i32.@"const"(&w, 8);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.i32.load(&w, 0);
    try BytecodeWriter.local.set(&w, 3);

    // rightOff
    try BytecodeWriter.local.get(&w, 1);
    try BytecodeWriter.i32.@"const"(&w, 4);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.i32.load(&w, 0);
    try BytecodeWriter.local.set(&w, 4);

    // rightLen
    try BytecodeWriter.local.get(&w, 1);
    try BytecodeWriter.i32.@"const"(&w, 8);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.i32.load(&w, 0);
    try BytecodeWriter.local.set(&w, 5);

    // resultOff = heap ptr
    try BytecodeWriter.global.get(&w, 0);
    try BytecodeWriter.local.set(&w, 6);

    // memory_copy(leftOff, resultOff, leftLen)
    try BytecodeWriter.local.get(&w, 2);
    try BytecodeWriter.local.get(&w, 6);
    try BytecodeWriter.local.get(&w, 3);
    try self.emitCall(&w, "memory_copy");

    // memory_copy(rightOff, resultOff + leftLen, rightLen)
    try BytecodeWriter.local.get(&w, 4);
    try BytecodeWriter.local.get(&w, 6);
    try BytecodeWriter.local.get(&w, 3);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.local.get(&w, 5);
    try self.emitCall(&w, "memory_copy");

    // heap_ptr += leftLen + rightLen
    try BytecodeWriter.global.get(&w, 0);
    try BytecodeWriter.local.get(&w, 3);
    try BytecodeWriter.local.get(&w, 5);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.i32.add(&w);
    try BytecodeWriter.global.set(&w, 0);

    // box_string(resultOff, leftLen + rightLen)
    try BytecodeWriter.local.get(&w, 6);
    try BytecodeWriter.local.get(&w, 3);
    try BytecodeWriter.local.get(&w, 5);
    try BytecodeWriter.i32.add(&w);
    try self.emitCall(&w, "box_string");

    try BytecodeWriter.control.end(&w);
    return try w.toOwnedSlice();
}

fn compileSourceToWasm(
    allocator: std.mem.Allocator,
    source: []const u8,
    standalone: bool,
) !CompileResult {
    var ast = Ast.init(allocator);
    defer ast.deinit();

    var lexer = root.Lexer.init(source);
    const tokens = try lexer.lexAll(allocator);
    defer allocator.free(tokens);

    var parser = root.Parser.init(allocator, tokens, &ast);
    _ = try parser.parse();

    var compiler = Compiler.init(allocator, &ast) catch unreachable;
    compiler.is_standalone = standalone;
    defer compiler.deinit();
    return try compiler.compile();
}

fn runWasm(
    allocator: std.mem.Allocator,
    bytes: []const u8,
    out_path: []const u8,
) !void {
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{
        .sub_path = out_path,
        .data = bytes,
        .flags = .{ .truncate = true },
    });

    const result = try std.process.run(allocator, std.testing.io, .{
        .argv = &.{
            "wasmtime",
            "run",
            "--invoke",
            "main",
            out_path,
        },
    });
    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);

    switch (result.term) {
        .exited => |code| {
            if (code != 0) {
                std.debug.print("wasmtime stderr: {s}\nstdout: {s}\n", .{
                    result.stderr,
                    result.stdout,
                });
            }
            try std.testing.expectEqual(@as(u8, 0), code);
        },
        else => {
            std.debug.print("wasmtime terminated abnormally: {any}\nstderr: {s}\n", .{
                result.term,
                result.stderr,
            });
            return error.TestUnexpectedResult;
        },
    }
}

test "compile simple program to wasm bytes and run with wasmtime" {
    const allocator = std.testing.allocator;
    const source =
        \\x := 1 + 2 * 3
        \\if x == 7 then
        \\  y := x + 1
        \\end
    ;

    var result = try compileSourceToWasm(allocator, source, true);
    defer result.deinit(allocator);

    try std.testing.expect(result.bytes.len > 8);
    try std.testing.expectEqualSlices(u8, "\x00asm", result.bytes[0..4]);

    try runWasm(allocator, result.bytes, "./test.wasm");
}

test "compile function, loop, and calls to wasm and run with wasmtime" {
    const allocator = std.testing.allocator;
    const source =
        \\function add(a, b)
        \\  return a + b
        \\end function
        \\
        \\for i := 0, 3, 1 do
        \\  x := call add(i, 1)
        \\end for
        \\
        \\i := 0
        \\while i < 3 do
        \\  i := i + 1
        \\end while
    ;

    var result = try compileSourceToWasm(allocator, source, true);
    defer result.deinit(allocator);

    try std.testing.expectEqualSlices(u8, "\x00asm", result.bytes[0..4]);
    try runWasm(allocator, result.bytes, "./test2.wasm");
}
