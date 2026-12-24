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

fn advance(self: *Parser) Token {
    const token = self.peek();

    if (token.kind != .eof) {
        self.current += 1;
    }

    return token;
}

fn check(self: *const Parser, kind: Token.Kind) bool {
    return self.peek().kind == kind;
}

fn match(self: *Parser, kind: Token.Kind) bool {
    if (!self.check(kind)) return false;

    _ = self.advance();
    return true;
}

fn expect(
    self: *Parser,
    kind: Token.Kind,
) Error!Token {
    if (!self.check(kind)) {
        return error.UnexpectedToken;
    }

    return self.advance();
}

fn lookahead(self: *const Parser, offset: usize) Token {
    const index = self.current + offset;
    return self.tokens[@min(index, self.tokens.len - 1)];
}

fn checkNext(self: *const Parser, kind: Token.Kind) bool {
    return self.lookahead(1).kind == kind;
}

fn parseStatement(self: *Parser) Error!root.Ast.NodeId {
    const token = self.peek();

    return switch (token.kind) {
        .kw_function => self.parseFunctionDeclaration(),
        .kw_for => self.parseForStatement(),
        .kw_while => self.parseWhileStatement(),
        .kw_return => self.parseReturnStatement(),
        .kw_if => self.parseIfStatement(),
        .kw_local => self.parseLocalAssignment(),
        .kw_print => self.parsePrintStatement(),
        .kw_assert => self.parseAssertStatement(),

        .identifier => {
            if (self.checkNext(.equal)) {
                return self.parseAssignment();
            }

            if (self.checkNext(.left_paren)) {
                return self.parseFunctionCallStatement();
            }

            return self.parseExpressionStatement();
        },

        else => self.parseExpressionStatement(),
    };
}

pub fn parse(self: *Parser) Error!root.Ast.NodeId {
    const start = self.peek().location;

    const statements = try self.parseStatements(&.{.eof});

    _ = try self.expect(.eof);

    const location = root.Location{
        .start = start.start,
        .end = self.previous().location.end,
    };

    const _root = try self.ast.addNode(location, .{
        .program = .{
            .body = statements,
        },
    });

    self.ast.setRoot(_root);
    return _root;
}

fn parseStatements(
    self: *Parser,
    terminators: []const Token.Kind,
) Error![]const root.Ast.NodeId {
    var statements: std.ArrayList(root.Ast.NodeId) = .empty;
    const allocator = self.ast.allocator();

    while (!self.check(.eof)) {
        var terminated = false;

        for (terminators) |kind| {
            if (self.check(kind)) {
                terminated = true;
                break;
            }
        }

        if (terminated) break;

        const before = self.current;
        const statement = try self.parseStatement();

        try statements.append(allocator, statement);

        // Prevent accidental infinite loops when a production
        // fails to consume a token.
        if (self.current == before) {
            return error.InvalidStatement;
        }
    }

    return try self.ast.copyNodeIds(statements.items);
}

fn parseFunctionDeclaration(self: *Parser) Error!root.Ast.NodeId {
    const start = try self.expect(.kw_function);

    const name = try self.parseIdentifier();

    _ = try self.expect(.left_paren);

    const parameters = try self.parseParameters();

    _ = try self.expect(.right_paren);

    const body = try self.parseStatements(&.{.kw_end});

    const end = try self.expect(.kw_end);

    // Optional trailing "function".
    _ = self.match(.kw_function);

    const location = root.Location{
        .start = start.location.start,
        .end = end.location.end,
    };

    return try self.ast.addNode(location, .{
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

    if (self.check(.right_paren)) {
        return &.{};
    }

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
    const start = self.peek();

    const identifier = try self.parseIdentifier();

    _ = try self.expect(.equal);

    const expression = try self.parseExpression();

    return try self.ast.addNode(
        .{
            .start = start.location.start,
            .end = self.previous().location.end,
        },
        .{
            .statement = .{
                .assign = .{
                    .identifier = identifier,
                    .expression = expression,
                },
            },
        },
    );
}

fn parseExpressionStatement(self: *Parser) Error!root.Ast.NodeId {
    const start = self.peek();

    const expression = try self.parseExpression();

    return try self.ast.addNode(
        .{
            .start = start.location.start,
            .end = self.previous().location.end,
        },
        .{
            .statement = .{
                .expression = .{
                    .expression = expression,
                },
            },
        },
    );
}
