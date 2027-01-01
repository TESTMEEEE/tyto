//! Root for library.
//! Handles all exports via this executable.

pub const Location = @import("Location.zig");
pub const Ast = @import("Ast.zig");
pub const Lexer = @import("Lexer.zig");
pub const Token = @import("Token.zig");
pub const Parser = @import("Parser.zig");
pub const Env = @import("Scope.zig").Env;
pub const StringTable = @import("StringTable.zig");
pub const BytecodeWriter = @import("BytecodeWriter.zig");
pub const Compiler = @import("Compiler.zig");

const std = @import("std");
comptime {
    std.testing.refAllDecls(@This());
}
