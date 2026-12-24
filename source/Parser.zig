//! Parser.
const std = @import("std");
const root = @import("root.zig");
const Token = @import("Token.zig");

const Parser = @This();

tokens: []const Token,
current: usize = 0,
ast: *root.Ast,
allocator: std.mem.Allocator,

pub const Error = error{
    UnexpectedToken,
    UnexpectedEndOfFile,
    InvalidAssignment,
    InvalidStatement,
} || std.mem.Allocator.Error;

pub fn init(
    allocator: std.mem.Allocator,
    tokens: []const Token,
    ast: *root.Ast,
) Parser {
    return .{
        .allocator = allocator,
        .tokens = tokens,
        .ast = ast,
    };
}

fn peek(self: *const Parser) Token {
    return self.tokens[@min(self.current, self.tokens.len - 1)];
}

fn previous(self: *const Parser) Token {
    return self.tokens[self.current - 1];
}

fn isAtEnd(self: *const Parser) bool {
    return self.peek().tag == .eof;
}

fn advance(self: *Parser) Token {
    const token = self.peek();
    if (token.tag != .eof) {
        self.current += 1;
    }
    return token;
}

fn check(self: *const Parser, tag: Token.Tag) bool {
    return self.peek().tag == tag;
}

fn checkAny(self: *const Parser, tags: []const Token.Tag) bool {
    const t = self.peek().tag;
    for (tags) |tag| {
        if (t == tag) return true;
    }
    return false;
}

fn match(self: *Parser, tag: Token.Tag) bool {
    if (!self.check(tag)) return false;
    _ = self.advance();
    return true;
}

fn matchAny(self: *Parser, tags: []const Token.Tag) ?Token {
    const t = self.peek().tag;
    for (tags) |tag| {
        if (t == tag) return self.advance();
    }
    return null;
}

fn expect(self: *Parser, tag: Token.Tag) Error!Token {
    if (!self.check(tag)) {
        if (self.isAtEnd()) return error.UnexpectedEndOfFile;
        return error.UnexpectedToken;
    }
    return self.advance();
}

fn lookahead(self: *const Parser, offset: usize) Token {
    const index = self.current + offset;
    return self.tokens[@min(index, self.tokens.len - 1)];
}

fn checkNext(self: *const Parser, tag: Token.Tag) bool {
    return self.lookahead(1).tag == tag;
}

fn locFrom(start: root.Location, end: root.Location) root.Location {
    return .{ .start = start.start, .end = end.end };
}

pub fn parse(self: *Parser) Error!root.Ast.NodeId {
    const start = self.peek().location;
    const statements = try self.parseStatements(&.{.eof});
    _ = try self.expect(.eof);
    const end_loc = if (self.current > 0) self.previous().location else start;
    const location = locFrom(start, end_loc);
    const program = try self.ast.addNode(location, .{
        .program = .{ .body = statements },
    });
    self.ast.setRoot(program);
    return program;
}

fn parseStatements(
    self: *Parser,
    terminators: []const Token.Tag,
) Error![]const root.Ast.NodeId {
    var statements: std.ArrayList(root.Ast.NodeId) = .empty;
    const allocator = self.ast.allocator();

    while (!self.isAtEnd()) {
        if (self.checkAny(terminators)) break;

        // Allow stray semicolons between statements.
        if (self.match(.semicolon)) continue;

        const before = self.current;
        const statement = try self.parseStatement();
        try statements.append(allocator, statement);

        // Optional semicolon separator.
        _ = self.match(.semicolon);

        if (self.current == before) return error.InvalidStatement;
    }

    return try self.ast.copyNodeIds(statements.items);
}

fn parseStatement(self: *Parser) Error!root.Ast.NodeId {
    const token = self.peek();
    return switch (token.tag) {
        .function => self.parseFunctionDeclaration(),
        .@"for" => self.parseForStatement(),
        .@"while" => self.parseWhileStatement(),
        .@"return" => self.parseReturnStatement(),
        .@"if" => self.parseIfStatement(),
        .local => self.parseLocalAssignment(),
        .print, .println => self.parsePrintStatement(),
        .assert => self.parseAssertStatement(),
        .call => self.parseFunctionCallStatement(),
        .identifier => blk: {
            if (self.checkNext(.assign)) {
                break :blk self.parseAssignment();
            }
            break :blk self.parseExpressionStatement();
        },
        else => self.parseExpressionStatement(),
    };
}

fn parseFunctionDeclaration(self: *Parser) Error!root.Ast.NodeId {
    const start = try self.expect(.function);
    const name = try self.parseIdentifier();
    _ = try self.expect(.lparen);
    const parameters = try self.parseParameters();
    _ = try self.expect(.rparen);
    const body = try self.parseStatements(&.{.end});
    const end = try self.expect(.end);
    _ = self.match(.function);

    return try self.ast.addNode(locFrom(start.location, end.location), .{
        .statement = .{
            .function_declaration = .{
                .name = name,
                .parameters = parameters,
                .body = body,
            },
        },
    });
}

fn parseParameters(self: *Parser) Error![]const root.Ast.NodeId {
    var parameters: std.ArrayList(root.Ast.NodeId) = .empty;
    const allocator = self.ast.allocator();

    if (self.check(.rparen)) return &.{};

    while (true) {
        const parameter = try self.parseIdentifier();
        try parameters.append(allocator, parameter);
        if (!self.match(.comma)) break;
    }

    return try self.ast.copyNodeIds(parameters.items);
}

fn parseIdentifier(self: *Parser) Error!root.Ast.NodeId {
    const token = try self.expect(.identifier);
    return try self.ast.addNode(token.location, .{
        .expression = .{
            .identifier = .{
                .name = token.lexeme,
            },
        },
    });
}

fn parseAssignment(self: *Parser) Error!root.Ast.NodeId {
    const identifier = try self.parseIdentifier();
    _ = try self.expect(.assign);
    const expression = try self.parseExpression();
    const start_loc = self.ast.get(identifier).location;
    const end_loc = self.ast.get(expression).location;
    return try self.ast.addNode(locFrom(start_loc, end_loc), .{
        .statement = .{
            .assign = .{
                .identifier = identifier,
                .expression = expression,
            },
        },
    });
}

fn parseLocalAssignment(self: *Parser) Error!root.Ast.NodeId {
    const start = try self.expect(.local);
    const identifier = try self.parseIdentifier();
    _ = try self.expect(.assign);
    const expression = try self.parseExpression();
    const end_loc = self.ast.get(expression).location;
    return try self.ast.addNode(locFrom(start.location, end_loc), .{
        .statement = .{
            .local_assign = .{
                .identifier = identifier,
                .expression = expression,
            },
        },
    });
}

fn parsePrintStatement(self: *Parser) Error!root.Ast.NodeId {
    const start = self.advance(); // print or println
    const expression = try self.parseExpression();
    const end_loc = self.ast.get(expression).location;
    const location = locFrom(start.location, end_loc);
    if (start.tag == .println) {
        return try self.ast.addNode(location, .{
            .statement = .{ .println = .{ .expression = expression } },
        });
    }
    return try self.ast.addNode(location, .{
        .statement = .{ .print = .{ .expression = expression } },
    });
}

fn parseAssertStatement(self: *Parser) Error!root.Ast.NodeId {
    const start = try self.expect(.assert);
    const expression = try self.parseExpression();
    const end_loc = self.ast.get(expression).location;
    return try self.ast.addNode(locFrom(start.location, end_loc), .{
        .statement = .{ .assert_statement = .{ .expression = expression } },
    });
}

fn parseReturnStatement(self: *Parser) Error!root.Ast.NodeId {
    const start = try self.expect(.@"return");
    const expression = try self.parseExpression();
    const end_loc = self.ast.get(expression).location;
    return try self.ast.addNode(locFrom(start.location, end_loc), .{
        .statement = .{ .return_statement = .{ .expression = expression } },
    });
}

fn parseWhileStatement(self: *Parser) Error!root.Ast.NodeId {
    const start = try self.expect(.@"while");
    const condition = try self.parseExpression();
    _ = try self.expect(.do);
    const body = try self.parseStatements(&.{.end});
    const end = try self.expect(.end);
    _ = self.match(.@"while");
    return try self.ast.addNode(locFrom(start.location, end.location), .{
        .statement = .{
            .while_statement = .{
                .condition = condition,
                .body = body,
            },
        },
    });
}

fn parseIfStatement(self: *Parser) Error!root.Ast.NodeId {
    const start = try self.expect(.@"if");
    const condition = try self.parseExpression();
    _ = try self.expect(.then);
    const then_branch = try self.parseStatements(&.{ .elseif, .@"else", .end });

    var elif_branches: std.ArrayList(root.Ast.ElseIfBranch) = .empty;
    const allocator = self.ast.allocator();
    while (self.match(.elseif)) {
        const elif_condition = try self.parseExpression();
        _ = try self.expect(.then);
        const elif_body = try self.parseStatements(&.{ .elseif, .@"else", .end });
        try elif_branches.append(allocator, .{
            .condition = elif_condition,
            .body = elif_body,
        });
    }

    var else_branch: ?[]const root.Ast.NodeId = null;
    if (self.match(.@"else")) {
        else_branch = try self.parseStatements(&.{.end});
    }

    const end = try self.expect(.end);
    _ = self.match(.@"if");

    return try self.ast.addNode(locFrom(start.location, end.location), .{
        .statement = .{
            .if_statement = .{
                .condition = condition,
                .then_branch = then_branch,
                .elif_branches = try self.ast.allocator().dupe(root.Ast.ElseIfBranch, elif_branches.items),
                .else_branch = else_branch,
            },
        },
    });
}

fn parseForStatement(self: *Parser) Error!root.Ast.NodeId {
    const start = try self.expect(.@"for");
    const assignment = try self.parseAssignment();
    _ = try self.expect(.comma);
    const condition = try self.parseExpression();
    var increment: ?root.Ast.NodeId = null;
    if (self.match(.comma)) {
        increment = try self.parseExpression();
    }
    _ = try self.expect(.do);
    const body = try self.parseStatements(&.{.end});
    const end = try self.expect(.end);
    _ = self.match(.@"for");

    return try self.ast.addNode(locFrom(start.location, end.location), .{
        .statement = .{
            .for_statement = .{
                .assignment = assignment,
                .condition = condition,
                .increment = increment,
                .body = body,
            },
        },
    });
}

fn parseFunctionCallStatement(self: *Parser) Error!root.Ast.NodeId {
    const start = try self.expect(.call);
    const name = try self.parseIdentifier();
    _ = try self.expect(.lparen);
    const arguments = try self.parseArguments();
    const end = try self.expect(.rparen);
    return try self.ast.addNode(locFrom(start.location, end.location), .{
        .statement = .{
            .function_call = .{
                .name = name,
                .arguments = arguments,
            },
        },
    });
}

fn parseArguments(self: *Parser) Error![]const root.Ast.NodeId {
    var args: std.ArrayList(root.Ast.NodeId) = .empty;
    const allocator = self.ast.allocator();
    if (self.check(.rparen)) return &.{};
    while (true) {
        const arg = try self.parseExpression();
        try args.append(allocator, arg);
        if (!self.match(.comma)) break;
    }
    return try self.ast.copyNodeIds(args.items);
}

fn parseExpressionStatement(self: *Parser) Error!root.Ast.NodeId {
    const expression = try self.parseExpression();
    const node = self.ast.get(expression);
    return try self.ast.addNode(node.location, .{
        .statement = .{
            .expression = .{
                .expression = expression,
            },
        },
    });
}

fn parseExpression(self: *Parser) Error!root.Ast.NodeId {
    return self.parseOr();
}

fn parseOr(self: *Parser) Error!root.Ast.NodeId {
    var left = try self.parseAnd();
    while (self.match(.@"or")) {
        const right = try self.parseAnd();
        left = try self.makeBinary(.logical_or, left, right);
    }
    return left;
}

fn parseAnd(self: *Parser) Error!root.Ast.NodeId {
    var left = try self.parseEq();
    while (self.match(.@"and")) {
        const right = try self.parseEq();
        left = try self.makeBinary(.logical_and, left, right);
    }
    return left;
}

fn parseEq(self: *Parser) Error!root.Ast.NodeId {
    var left = try self.parseCmp();
    while (true) {
        if (self.match(.eqeq)) {
            const right = try self.parseCmp();
            left = try self.makeBinary(.equal, left, right);
        } else if (self.match(.ne)) {
            const right = try self.parseCmp();
            left = try self.makeBinary(.not_equal, left, right);
        } else break;
    }
    return left;
}

fn parseCmp(self: *Parser) Error!root.Ast.NodeId {
    var left = try self.parseAdd();
    while (true) {
        if (self.match(.gt)) {
            const right = try self.parseAdd();
            left = try self.makeBinary(.greater, left, right);
        } else if (self.match(.ge)) {
            const right = try self.parseAdd();
            left = try self.makeBinary(.greater_equal, left, right);
        } else if (self.match(.lt)) {
            const right = try self.parseAdd();
            left = try self.makeBinary(.less, left, right);
        } else if (self.match(.le)) {
            const right = try self.parseAdd();
            left = try self.makeBinary(.less_equal, left, right);
        } else break;
    }
    return left;
}

fn parseAdd(self: *Parser) Error!root.Ast.NodeId {
    var left = try self.parseMul();
    while (true) {
        if (self.match(.plus)) {
            const right = try self.parseMul();
            left = try self.makeBinary(.add, left, right);
        } else if (self.match(.minus)) {
            const right = try self.parseMul();
            left = try self.makeBinary(.subtract, left, right);
        } else break;
    }
    return left;
}

fn parseMul(self: *Parser) Error!root.Ast.NodeId {
    var left = try self.parseMod();
    while (true) {
        if (self.match(.star)) {
            const right = try self.parseMod();
            left = try self.makeBinary(.multiply, left, right);
        } else if (self.match(.slash)) {
            const right = try self.parseMod();
            left = try self.makeBinary(.divide, left, right);
        } else break;
    }
    return left;
}

fn parseMod(self: *Parser) Error!root.Ast.NodeId {
    var left = try self.parseUnary();
    while (self.match(.mod)) {
        const right = try self.parseUnary();
        left = try self.makeBinary(.modulo, left, right);
    }
    return left;
}

fn parseUnary(self: *Parser) Error!root.Ast.NodeId {
    if (self.match(.tilde)) {
        const start = self.previous();
        const operand = try self.parseUnary();
        const end_loc = self.ast.get(operand).location;
        return try self.ast.addNode(locFrom(start.location, end_loc), .{
            .expression = .{ .unary = .{ .operator = .bitwise_not, .operand = operand } },
        });
    }
    if (self.match(.minus)) {
        const start = self.previous();
        const operand = try self.parseUnary();
        const end_loc = self.ast.get(operand).location;
        return try self.ast.addNode(locFrom(start.location, end_loc), .{
            .expression = .{ .unary = .{ .operator = .negative, .operand = operand } },
        });
    }
    if (self.match(.plus)) {
        const start = self.previous();
        const operand = try self.parseUnary();
        const end_loc = self.ast.get(operand).location;
        return try self.ast.addNode(locFrom(start.location, end_loc), .{
            .expression = .{ .unary = .{ .operator = .positive, .operand = operand } },
        });
    }
    return self.parseExponent();
}

fn parseExponent(self: *Parser) Error!root.Ast.NodeId {
    var left = try self.parsePrimary();
    if (self.match(.caret)) {
        // right-associative
        const right = try self.parseExponent();
        left = try self.makeBinary(.power, left, right);
    }
    return left;
}

fn parsePrimary(self: *Parser) Error!root.Ast.NodeId {
    const token = self.peek();
    return switch (token.tag) {
        .number => self.parseNumberLiteral(),
        .string => self.parseStringLiteral(),
        .true, .false => self.parseBooleanLiteral(),
        .identifier => self.parseIdentifier(),
        .call => self.parseFunctionCallExpression(),
        .lparen => self.parseGrouping(),
        else => {
            if (self.isAtEnd()) return error.UnexpectedEndOfFile;
            return error.UnexpectedToken;
        },
    };
}

fn parseNumberLiteral(self: *Parser) Error!root.Ast.NodeId {
    const token = try self.expect(.number);
    const value = std.fmt.parseFloat(f64, token.lexeme) catch 0;
    return try self.ast.addNode(token.location, .{
        .expression = .{ .number = .{ .value = value } },
    });
}

fn parseStringLiteral(self: *Parser) Error!root.Ast.NodeId {
    const token = try self.expect(.string);
    return try self.ast.addNode(token.location, .{
        .expression = .{ .string = .{ .value = token.lexeme } },
    });
}

fn parseBooleanLiteral(self: *Parser) Error!root.Ast.NodeId {
    const token = self.advance();
    const value = token.tag == .true;
    return try self.ast.addNode(token.location, .{
        .expression = .{ .boolean = .{ .value = value } },
    });
}

fn parseGrouping(self: *Parser) Error!root.Ast.NodeId {
    const start = try self.expect(.lparen);
    const expression = try self.parseExpression();
    const end = try self.expect(.rparen);
    return try self.ast.addNode(locFrom(start.location, end.location), .{
        .expression = .{ .grouping = .{ .expression = expression } },
    });
}

fn parseFunctionCallExpression(self: *Parser) Error!root.Ast.NodeId {
    const start = try self.expect(.call);
    const name = try self.parseIdentifier();
    _ = try self.expect(.lparen);
    const arguments = try self.parseArguments();
    const end = try self.expect(.rparen);
    return try self.ast.addNode(locFrom(start.location, end.location), .{
        .expression = .{
            .function_call = .{
                .name = name,
                .arguments = arguments,
            },
        },
    });
}

fn makeBinary(self: *Parser, operator: root.Ast.BinaryOperator, left: root.Ast.NodeId, right: root.Ast.NodeId) Error!root.Ast.NodeId {
    const left_loc = self.ast.get(left).location;
    const right_loc = self.ast.get(right).location;
    return try self.ast.addNode(locFrom(left_loc, right_loc), .{
        .expression = .{
            .binary = .{
                .operator = operator,
                .left = left,
                .right = right,
            },
        },
    });
}

fn testLoc(start: usize, end: usize) root.Location {
    return .{
        .start = .{ .line = 1, .column = @intCast(start) },
        .end = .{ .line = 1, .column = @intCast(end) },
    };
}

fn makeToken(tag: Token.Tag, lexeme: []const u8, start: usize, end: usize) Token {
    return .{
        .tag = tag,
        .lexeme = lexeme,
        .line = 1,
        .column = @intCast(start),
        .location = testLoc(start, end),
    };
}

fn parseFromTokens(tokens: []const Token) !struct { ast: root.Ast, root_id: root.Ast.NodeId } {
    var ast = root.Ast.init(std.testing.allocator);
    errdefer ast.deinit();
    var parser = Parser.init(std.testing.allocator, tokens, &ast);
    const root_id = try parser.parse();
    return .{ .ast = ast, .root_id = root_id };
}

test "parse assignment and expression precedence" {
    const tokens = [_]Token{
        makeToken(.identifier, "x", 0, 1),
        makeToken(.assign, ":=", 2, 4),
        makeToken(.number, "1", 5, 6),
        makeToken(.plus, "+", 7, 8),
        makeToken(.number, "2", 9, 10),
        makeToken(.star, "*", 11, 12),
        makeToken(.number, "3", 13, 14),
        makeToken(.eof, "", 14, 14),
    };

    var res = try parseFromTokens(&tokens);
    defer res.ast.deinit();

    const program = res.ast.get(res.root_id);
    try std.testing.expectEqual(
        @as(usize, 1),
        program.kind.program.body.len,
    );

    const stmt = res.ast.get(program.kind.program.body[0]);
    const assign = stmt.kind.statement.assign;
    const ident = res.ast.get(assign.identifier);
    try std.testing.expectEqualStrings(
        "x",
        ident.kind.expression.identifier.name,
    );

    const expr = res.ast.get(assign.expression);
    const add = expr.kind.expression.binary;
    try std.testing.expectEqual(root.Ast.BinaryOperator.add, add.operator);

    const left = res.ast.get(add.left);
    try std.testing.expectEqual(
        @as(f64, 1),
        left.kind.expression.number.value,
    );

    const right = res.ast.get(add.right);
    const mul = right.kind.expression.binary;
    try std.testing.expectEqual(
        root.Ast.BinaryOperator.multiply,
        mul.operator,
    );
    try std.testing.expectEqual(
        @as(f64, 2),
        res.ast.get(mul.left).kind.expression.number.value,
    );
    try std.testing.expectEqual(
        @as(f64, 3),
        res.ast.get(mul.right).kind.expression.number.value,
    );
}

test "parse function declaration and return" {
    const tokens = [_]Token{
        makeToken(.function, "function", 0, 8),
        makeToken(.identifier, "add", 9, 12),
        makeToken(.lparen, "(", 12, 13),
        makeToken(.identifier, "a", 13, 14),
        makeToken(.comma, ",", 14, 15),
        makeToken(.identifier, "b", 16, 17),
        makeToken(.rparen, ")", 17, 18),
        makeToken(.@"return", "return", 19, 25),
        makeToken(.identifier, "a", 26, 27),
        makeToken(.plus, "+", 28, 29),
        makeToken(.identifier, "b", 30, 31),
        makeToken(.end, "end", 32, 35),
        makeToken(.function, "function", 36, 44),
        makeToken(.eof, "", 44, 44),
    };

    var res = try parseFromTokens(&tokens);
    defer res.ast.deinit();

    const program = res.ast.get(res.root_id);
    try std.testing.expectEqual(@as(usize, 1), program.kind.program.body.len);

    const stmt = res.ast.get(
        program.kind.program.body[0],
    );
    const func = stmt.kind.statement.function_declaration;
    try std.testing.expectEqualStrings(
        "add",
        res.ast.get(func.name).kind.expression.identifier.name,
    );
    try std.testing.expectEqual(@as(usize, 2), func.parameters.len);
    try std.testing.expectEqualStrings(
        "a",
        res.ast.get(func.parameters[0]).kind.expression.identifier.name,
    );
    try std.testing.expectEqualStrings(
        "b",
        res.ast.get(func.parameters[1]).kind.expression.identifier.name,
    );
    try std.testing.expectEqual(@as(usize, 1), func.body.len);

    const ret_stmt = res.ast.get(func.body[0]);
    const ret_expr = res.ast.get(ret_stmt.kind.statement.return_statement.expression);
    try std.testing.expectEqual(
        root.Ast.BinaryOperator.add,
        ret_expr.kind.expression.binary.operator,
    );
}

test "parse if/elseif/else statement" {
    // if x > 0 then print x elseif x == 0 then println 0 else print -1 end if
    const tokens = [_]Token{
        makeToken(.@"if", "if", 0, 2),
        makeToken(.identifier, "x", 3, 4),
        makeToken(.gt, ">", 5, 6),
        makeToken(.number, "0", 7, 8),
        makeToken(.then, "then", 9, 13),
        makeToken(.print, "print", 14, 19),
        makeToken(.identifier, "x", 20, 21),
        makeToken(.elseif, "elseif", 22, 28),
        makeToken(.identifier, "x", 29, 30),
        makeToken(.eqeq, "==", 31, 33),
        makeToken(.number, "0", 34, 35),
        makeToken(.then, "then", 36, 40),
        makeToken(.println, "println", 41, 48),
        makeToken(.number, "0", 49, 50),
        makeToken(.@"else", "else", 51, 55),
        makeToken(.print, "print", 56, 61),
        makeToken(.minus, "-", 62, 63),
        makeToken(.number, "1", 63, 64),
        makeToken(.end, "end", 65, 68),
        makeToken(.@"if", "if", 69, 71),
        makeToken(.eof, "", 71, 71),
    };

    var res = try parseFromTokens(&tokens);
    defer res.ast.deinit();

    const program = res.ast.get(res.root_id);
    const stmt = res.ast.get(program.kind.program.body[0]);
    const ifs = stmt.kind.statement.if_statement;
    try std.testing.expectEqual(@as(usize, 1), ifs.then_branch.len);
    try std.testing.expectEqual(@as(usize, 1), ifs.elif_branches.len);
    try std.testing.expect(ifs.else_branch != null);
    try std.testing.expectEqual(@as(usize, 1), ifs.else_branch.?.len);

    const then_stmt = res.ast.get(ifs.then_branch[0]);
    try std.testing.expect(then_stmt.kind.statement == .print);

    const elif_stmt = res.ast.get(ifs.elif_branches[0].body[0]);
    try std.testing.expect(elif_stmt.kind.statement == .println);

    const else_stmt = res.ast.get(ifs.else_branch.?[0]);
    try std.testing.expect(else_stmt.kind.statement == .print);
}

test "parse for, while, call, assert, local" {
    // for i := 0, i < 10, i + 1 do print i end for
    // while true do local x := 1; call foo(x); assert x == 1 end while
    const tokens = [_]Token{
        makeToken(.@"for", "for", 0, 3),
        makeToken(.identifier, "i", 4, 5),
        makeToken(.assign, ":=", 6, 8),
        makeToken(.number, "0", 9, 10),
        makeToken(.comma, ",", 10, 11),
        makeToken(.identifier, "i", 12, 13),
        makeToken(.lt, "<", 14, 15),
        makeToken(.number, "10", 16, 18),
        makeToken(.comma, ",", 18, 19),
        makeToken(.identifier, "i", 20, 21),
        makeToken(.plus, "+", 22, 23),
        makeToken(.number, "1", 24, 25),
        makeToken(.do, "do", 26, 28),
        makeToken(.print, "print", 29, 34),
        makeToken(.identifier, "i", 35, 36),
        makeToken(.end, "end", 37, 40),
        makeToken(.@"for", "for", 41, 44),

        makeToken(.@"while", "while", 45, 50),
        makeToken(.true, "true", 51, 55),
        makeToken(.do, "do", 56, 58),
        makeToken(.local, "local", 59, 64),
        makeToken(.identifier, "x", 65, 66),
        makeToken(.assign, ":=", 67, 69),
        makeToken(.number, "1", 70, 71),
        makeToken(.semicolon, ";", 71, 72),
        makeToken(.call, "call", 73, 77),
        makeToken(.identifier, "foo", 78, 81),
        makeToken(.lparen, "(", 81, 82),
        makeToken(.identifier, "x", 82, 83),
        makeToken(.rparen, ")", 83, 84),
        makeToken(.semicolon, ";", 84, 85),
        makeToken(.assert, "assert", 86, 92),
        makeToken(.identifier, "x", 93, 94),
        makeToken(.eqeq, "==", 95, 97),
        makeToken(.number, "1", 98, 99),
        makeToken(.end, "end", 100, 103),
        makeToken(.@"while", "while", 104, 109),
        makeToken(.eof, "", 109, 109),
    };

    var res = try parseFromTokens(&tokens);
    defer res.ast.deinit();

    const program = res.ast.get(res.root_id);
    try std.testing.expectEqual(@as(usize, 2), program.kind.program.body.len);

    const for_stmt = res.ast.get(program.kind.program.body[0]).kind.statement.for_statement;
    try std.testing.expect(for_stmt.increment != null);
    try std.testing.expectEqual(@as(usize, 1), for_stmt.body.len);
    const for_assign = res.ast.get(for_stmt.assignment).kind.statement.assign;
    try std.testing.expectEqualStrings("i", res.ast.get(for_assign.identifier).kind.expression.identifier.name);

    const while_stmt = res.ast.get(program.kind.program.body[1]).kind.statement.while_statement;
    try std.testing.expectEqual(@as(usize, 3), while_stmt.body.len);
    try std.testing.expect(res.ast.get(while_stmt.body[0]).kind.statement == .local_assign);
    try std.testing.expect(res.ast.get(while_stmt.body[1]).kind.statement == .function_call);
    try std.testing.expect(res.ast.get(while_stmt.body[2]).kind.statement == .assert_statement);

    const call_stmt = res.ast.get(while_stmt.body[1]).kind.statement.function_call;
    try std.testing.expectEqualStrings("foo", res.ast.get(call_stmt.name).kind.expression.identifier.name);
    try std.testing.expectEqual(@as(usize, 1), call_stmt.arguments.len);
}

test "parse unary, power, grouping, and call expression" {
    // x := -(1 + 2) ^ 3 ^ 2
    // y := call foo(1, 2 + 3)
    const tokens = [_]Token{
        makeToken(.identifier, "x", 0, 1),
        makeToken(.assign, ":=", 2, 4),
        makeToken(.minus, "-", 5, 6),
        makeToken(.lparen, "(", 6, 7),
        makeToken(.number, "1", 7, 8),
        makeToken(.plus, "+", 9, 10),
        makeToken(.number, "2", 11, 12),
        makeToken(.rparen, ")", 12, 13),
        makeToken(.caret, "^", 14, 15),
        makeToken(.number, "3", 16, 17),
        makeToken(.caret, "^", 18, 19),
        makeToken(.number, "2", 20, 21),

        makeToken(.identifier, "y", 22, 23),
        makeToken(.assign, ":=", 24, 26),
        makeToken(.call, "call", 27, 31),
        makeToken(.identifier, "foo", 32, 35),
        makeToken(.lparen, "(", 35, 36),
        makeToken(.number, "1", 36, 37),
        makeToken(.comma, ",", 37, 38),
        makeToken(.number, "2", 39, 40),
        makeToken(.plus, "+", 41, 42),
        makeToken(.number, "3", 43, 44),
        makeToken(.rparen, ")", 44, 45),
        makeToken(.eof, "", 45, 45),
    };

    var res = try parseFromTokens(&tokens);
    defer res.ast.deinit();

    const program = res.ast.get(res.root_id);
    try std.testing.expectEqual(@as(usize, 2), program.kind.program.body.len);

    const x_assign = res.ast.get(program.kind.program.body[0]).kind.statement.assign;
    const x_expr = res.ast.get(x_assign.expression).kind.expression;
    // unary minus applies to the whole exponent expression: -( (1+2) ^ (3^2) )
    try std.testing.expect(x_expr == .unary);
    try std.testing.expectEqual(root.Ast.UnaryOperator.negative, x_expr.unary.operator);
    const pow = res.ast.get(x_expr.unary.operand).kind.expression.binary;
    try std.testing.expectEqual(root.Ast.BinaryOperator.power, pow.operator);
    // right-associative: 3 ^ 2 on right
    const right_pow = res.ast.get(pow.right).kind.expression.binary;
    try std.testing.expectEqual(root.Ast.BinaryOperator.power, right_pow.operator);
    try std.testing.expectEqual(@as(f64, 3), res.ast.get(right_pow.left).kind.expression.number.value);
    try std.testing.expectEqual(@as(f64, 2), res.ast.get(right_pow.right).kind.expression.number.value);
    // left side is grouping of (1+2)
    const grouped = res.ast.get(pow.left).kind.expression.grouping;
    const inner = res.ast.get(grouped.expression).kind.expression.binary;
    try std.testing.expectEqual(root.Ast.BinaryOperator.add, inner.operator);

    const y_assign = res.ast.get(program.kind.program.body[1]).kind.statement.assign;
    const call_expr = res.ast.get(y_assign.expression).kind.expression.function_call;
    try std.testing.expectEqualStrings("foo", res.ast.get(call_expr.name).kind.expression.identifier.name);
    try std.testing.expectEqual(@as(usize, 2), call_expr.arguments.len);
    const arg2 = res.ast.get(call_expr.arguments[1]).kind.expression.binary;
    try std.testing.expectEqual(root.Ast.BinaryOperator.add, arg2.operator);
}
