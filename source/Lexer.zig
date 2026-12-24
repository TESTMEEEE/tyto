//! Lexer for Tyto-lang.
const std = @import("std");
const root = @import("root.zig");
const Token = @import("Token.zig");

const Lexer = @This();

source: []const u8,
index: usize = 0,
line: u32 = 1,
column: u32 = 1,

pub const Error = error{
    InvalidCharacter,
    UnterminatedString,
};

pub fn init(source: []const u8) Lexer {
    return .{ .source = source };
}

pub fn lexAll(self: *Lexer, allocator: std.mem.Allocator) (Error || std.mem.Allocator.Error)![]Token {
    var tokens: std.ArrayList(Token) = .empty;
    errdefer tokens.deinit(allocator);

    while (true) {
        const token = try self.next();
        try tokens.append(allocator, token);
        if (token.tag == .eof) break;
    }

    return try tokens.toOwnedSlice(allocator);
}

pub fn next(self: *Lexer) Error!Token {
    self.skipWhitespaceAndComments();

    const start_index = self.index;
    const start_line = self.line;
    const start_column = self.column;

    if (self.isAtEnd()) {
        return self.makeToken(.eof, start_index, start_line, start_column);
    }

    const c = self.advance();
    return switch (c) {
        '(' => self.makeToken(.lparen, start_index, start_line, start_column),
        ')' => self.makeToken(.rparen, start_index, start_line, start_column),
        ',' => self.makeToken(.comma, start_index, start_line, start_column),
        ';' => self.makeToken(.semicolon, start_index, start_line, start_column),
        '+' => self.makeToken(.plus, start_index, start_line, start_column),
        '-' => self.makeToken(.minus, start_index, start_line, start_column),
        '*' => self.makeToken(.star, start_index, start_line, start_column),
        '/' => self.makeToken(.slash, start_index, start_line, start_column),
        '^' => self.makeToken(.caret, start_index, start_line, start_column),
        '%' => self.makeToken(.mod, start_index, start_line, start_column),
        '~' => self.makeToken(.tilde, start_index, start_line, start_column),
        ':' => {
            if (self.match('=')) return self.makeToken(.assign, start_index, start_line, start_column);
            return error.InvalidCharacter;
        },
        '=' => {
            if (self.match('=')) return self.makeToken(.eqeq, start_index, start_line, start_column);
            return error.InvalidCharacter;
        },
        '!' => {
            if (self.match('=')) return self.makeToken(.ne, start_index, start_line, start_column);
            return self.makeToken(.not, start_index, start_line, start_column);
        },
        '>' => {
            if (self.match('=')) return self.makeToken(.ge, start_index, start_line, start_column);
            return self.makeToken(.gt, start_index, start_line, start_column);
        },
        '<' => {
            if (self.match('=')) return self.makeToken(.le, start_index, start_line, start_column);
            return self.makeToken(.lt, start_index, start_line, start_column);
        },
        '"' => self.lexString(start_index, start_line, start_column),
        else => {
            if (isAlpha(c)) return self.lexIdentifier(start_index, start_line, start_column);
            if (isDigit(c)) return self.lexNumber(start_index, start_line, start_column);
            return error.InvalidCharacter;
        },
    };
}

fn lexIdentifier(self: *Lexer, start_index: usize, start_line: u32, start_column: u32) Token {
    while (!self.isAtEnd() and isAlphaNumeric(self.peek())) {
        _ = self.advance();
    }
    const lexeme = self.source[start_index..self.index];
    const tag = Token.keywords.get(lexeme) orelse .identifier;
    return self.makeToken(tag, start_index, start_line, start_column);
}

fn lexNumber(self: *Lexer, start_index: usize, start_line: u32, start_column: u32) Error!Token {
    while (!self.isAtEnd() and isDigit(self.peek())) {
        _ = self.advance();
    }

    if (!self.isAtEnd() and self.peek() == '.' and self.peekNextIsDigit()) {
        _ = self.advance(); // '.'
        while (!self.isAtEnd() and isDigit(self.peek())) {
            _ = self.advance();
        }
    }

    if (!self.isAtEnd() and (self.peek() == 'e' or self.peek() == 'E')) {
        _ = self.advance();
        if (self.isAtEnd() or !isDigit(self.peek())) return error.InvalidCharacter;
        while (!self.isAtEnd() and isDigit(self.peek())) {
            _ = self.advance();
        }
    }

    return self.makeToken(.number, start_index, start_line, start_column);
}

fn lexString(self: *Lexer, start_index: usize, start_line: u32, start_column: u32) Error!Token {
    while (!self.isAtEnd()) {
        const c = self.peek();
        if (c == '"') {
            _ = self.advance();
            return self.makeToken(.string, start_index, start_line, start_column);
        }
        if (c == '\n') {
            // Allow multiline? grammar doesn't specify; treat as newline in string.
            _ = self.advance();
            continue;
        }
        if (c == '\\') {
            _ = self.advance(); // backslash
            if (self.isAtEnd()) return error.UnterminatedString;
            _ = self.advance(); // escaped char
            continue;
        }
        if (c == '%' and self.peekNext() == '(') {
            _ = self.advance(); // '%'
            _ = self.advance(); // '('
            try self.lexInterpolation();
            continue;
        }
        _ = self.advance();
    }
    return error.UnterminatedString;
}

fn lexInterpolation(self: *Lexer) Error!void {
    // Consume until matching ')', allowing nested parentheses and strings.
    var depth: usize = 1;
    while (!self.isAtEnd() and depth > 0) {
        const c = self.peek();
        if (c == '"') {
            // consume nested string inside interpolation
            _ = self.advance();
            while (!self.isAtEnd()) {
                const sc = self.peek();
                if (sc == '"') {
                    _ = self.advance();
                    break;
                }
                if (sc == '\\') {
                    _ = self.advance();
                    if (self.isAtEnd()) return error.UnterminatedString;
                    _ = self.advance();
                    continue;
                }
                _ = self.advance();
            }
            continue;
        }
        if (c == '(') {
            depth += 1;
            _ = self.advance();
            continue;
        }
        if (c == ')') {
            depth -= 1;
            _ = self.advance();
            continue;
        }
        _ = self.advance();
    }
    if (depth != 0) return error.UnterminatedString;
}

fn skipWhitespaceAndComments(self: *Lexer) void {
    while (!self.isAtEnd()) {
        const c = self.peek();
        switch (c) {
            ' ', '\t', '\r' => {
                _ = self.advance();
            },
            '\n' => {
                _ = self.advance();
            },
            '/' => {
                if (self.peekNext() == '/') {
                    // line comment
                    while (!self.isAtEnd() and self.peek() != '\n') {
                        _ = self.advance();
                    }
                } else {
                    return;
                }
            },
            else => return,
        }
    }
}

fn makeToken(self: *const Lexer, tag: Token.Tag, start_index: usize, start_line: u32, start_column: u32) Token {
    const lexeme = self.source[start_index..self.index];
    return .{
        .tag = tag,
        .lexeme = lexeme,
        .line = @intCast(start_line),
        .column = @intCast(start_column),
        .location = .{
            .start = .{ .line = start_line, .column = start_column },
            .end = .{ .line = self.line, .column = self.column },
        },
    };
}

fn isAtEnd(self: *const Lexer) bool {
    return self.index >= self.source.len;
}

fn peek(self: *const Lexer) u8 {
    if (self.isAtEnd()) return 0;
    return self.source[self.index];
}

fn peekNext(self: *const Lexer) u8 {
    if (self.index + 1 >= self.source.len) return 0;
    return self.source[self.index + 1];
}

fn peekNextIsDigit(self: *const Lexer) bool {
    return isDigit(self.peekNext());
}

fn advance(self: *Lexer) u8 {
    const c = self.source[self.index];
    self.index += 1;
    if (c == '\n') {
        self.line += 1;
        self.column = 1;
    } else {
        self.column += 1;
    }
    return c;
}

fn match(self: *Lexer, expected: u8) bool {
    if (self.isAtEnd()) return false;
    if (self.source[self.index] != expected) return false;
    _ = self.advance();
    return true;
}

fn isDigit(c: u8) bool {
    return c >= '0' and c <= '9';
}

fn isAlpha(c: u8) bool {
    return (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or c == '_';
}

fn isAlphaNumeric(c: u8) bool {
    return isAlpha(c) or isDigit(c);
}

test "lexer tokenizes basic program" {
    var lexer = Lexer.init("local x := 1 + 2; // hi\nprint x");
    const tokens = try lexer.lexAll(std.testing.allocator);
    defer std.testing.allocator.free(tokens);

    try std.testing.expectEqual(Token.Tag.local, tokens[0].tag);
    try std.testing.expectEqual(Token.Tag.identifier, tokens[1].tag);
    try std.testing.expectEqualStrings("x", tokens[1].lexeme);
    try std.testing.expectEqual(Token.Tag.assign, tokens[2].tag);
    try std.testing.expectEqual(Token.Tag.number, tokens[3].tag);
    try std.testing.expectEqual(Token.Tag.plus, tokens[4].tag);
    try std.testing.expectEqual(Token.Tag.number, tokens[5].tag);
    try std.testing.expectEqual(Token.Tag.semicolon, tokens[6].tag);
    try std.testing.expectEqual(Token.Tag.print, tokens[7].tag);
    try std.testing.expectEqual(Token.Tag.identifier, tokens[8].tag);
    try std.testing.expectEqual(Token.Tag.eof, tokens[9].tag);
}
