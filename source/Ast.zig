//! Abstract Syntax Tree for tyto-lang.
const Location = @import("root.zig").Location;
const std = @import("std");

const Ast = @This();

arena: std.heap.ArenaAllocator,
nodes: std.ArrayList(Node) = .empty,
root: ?NodeId = null,

pub const NodeId = enum(u32) {
    _,
};

pub const Node = struct {
    location: Location,
    kind: Kind,

    pub const Kind = union(enum) {
        program: Program,
        error_node: ErrorNode,
        statement: Statement,
        expression: Expression,
    };
};

pub const Program = struct {
    body: []const NodeId,
};

pub const ErrorNode = struct {
    message: []const u8,
};

pub const Statement = union(enum) {
    expression: ExpressionStatement,
    print: PrintStatement,
    println: PrintlnStatement,
    assign: Assignment,
    local_assign: Assignment,
    if_statement: IfStatement,
    while_statement: WhileStatement,
    for_statement: ForStatement,
    function_declaration: FunctionDeclaration,
    function_call: FunctionCallStatement,
    return_statement: ReturnStatement,
    assert_statement: AssertStatement,
};

pub const ExpressionStatement = struct {
    expression: NodeId,
};

pub const PrintStatement = struct {
    expression: NodeId,
};

pub const PrintlnStatement = struct {
    expression: NodeId,
};

pub const Assignment = struct {
    identifier: NodeId,
    expression: NodeId,
};

pub const IfStatement = struct {
    condition: NodeId,
    then_branch: []const NodeId,
    elif_branches: []const ElseIfBranch = &.{},
    else_branch: ?[]const NodeId = null,
};

pub const ElseIfBranch = struct {
    condition: NodeId,
    body: []const NodeId,
};

pub const WhileStatement = struct {
    condition: NodeId,
    body: []const NodeId,
};

pub const ForStatement = struct {
    assignment: NodeId,
    condition: NodeId,
    increment: ?NodeId = null,
    body: []const NodeId,
};

pub const FunctionDeclaration = struct {
    name: NodeId,
    parameters: []const NodeId,
    body: []const NodeId,
};

pub const FunctionCallStatement = struct {
    name: NodeId,
    arguments: []const NodeId,
};

pub const ReturnStatement = struct {
    expression: NodeId,
};

pub const AssertStatement = struct {
    expression: NodeId,
};

pub const Expression = union(enum) {
    binary: BinaryExpression,
    unary: UnaryExpression,
    number: NumberLiteral,
    string: StringLiteral,
    boolean: BooleanLiteral,
    identifier: Identifier,
    function_call: FunctionCall,
    grouping: GroupingExpression,
};

pub const BinaryOperator = enum {
    add,
    subtract,
    multiply,
    divide,
    modulo,
    power,

    equal,
    not_equal,
    greater,
    greater_equal,
    less,
    less_equal,

    logical_and,
    logical_or,
};

pub const UnaryOperator = enum {
    positive,
    negative,
    bitwise_not,
};

pub const BinaryExpression = struct {
    operator: BinaryOperator,
    left: NodeId,
    right: NodeId,
};

pub const UnaryExpression = struct {
    operator: UnaryOperator,
    operand: NodeId,
};

pub const NumberLiteral = struct {
    value: f64,
};

pub const StringLiteral = struct {
    value: []const u8,
};

pub const BooleanLiteral = struct {
    value: bool,
};

pub const Identifier = struct {
    name: []const u8,
};

pub const FunctionCall = struct {
    name: NodeId,
    arguments: []const NodeId,
};

pub const GroupingExpression = struct {
    expression: NodeId,
};

pub fn init(alloc: std.mem.Allocator) Ast {
    return .{
        .arena = std.heap.ArenaAllocator.init(alloc),
    };
}

pub fn deinit(self: *Ast) void {
    self.arena.deinit();
    self.* = undefined;
}

pub fn allocator(self: *Ast) std.mem.Allocator {
    return self.arena.allocator();
}

pub fn addNode(
    self: *Ast,
    location: Location,
    kind: Node.Kind,
) !NodeId {
    const id: NodeId = @enumFromInt(@as(u32, @intCast(self.nodes.items.len)));

    try self.nodes.append(self.allocator(), .{
        .location = location,
        .kind = kind,
    });

    return id;
}

pub fn get(self: *const Ast, id: NodeId) *const Node {
    return &self.nodes.items[@intFromEnum(id)];
}

pub fn getMut(self: *Ast, id: NodeId) *Node {
    return &self.nodes.items[@intFromEnum(id)];
}

pub fn setRoot(self: *Ast, id: NodeId) void {
    self.root = id;
}

pub fn copyNodeIds(
    self: *Ast,
    ids: []const NodeId,
) ![]const NodeId {
    return try self.allocator().dupe(NodeId, ids);
}
