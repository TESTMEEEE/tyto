//! Compiler

const std = @import("std");
const root = @import("root.zig");
const Compiler = @This();

allocator: std.mem.Allocator,
scopes: root.Env,
strings: root.StringTable,

/// WASM magic + version
const header = []u8{ 0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00 };

pub fn init(allocator: std.mem.Allocator) !Compiler {
    return .{
        .allocator = allocator,
        .scopes = .init(allocator),
        .strings = .init(allocator),
    };
}

pub fn deinit(self: *Compiler) void {
    self.scopes.deinit();
    self.strings.deinit();
}
