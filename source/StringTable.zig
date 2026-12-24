//! String Table.
const std = @import("std");
const StringTable = @This();

allocator: std.mem.Allocator,
offsets: std.array_hash_map.String(u32) = .empty,
bytes: std.ArrayList(u8) = .empty,

pub fn init(allocator: std.mem.Allocator) StringTable {
    return .{
        .allocator = allocator,
        .offsets = .init(allocator),
    };
}

pub fn deinit(self: *StringTable) void {
    self.offsets.deinit();
    self.bytes.deinit(self.allocator);
}

pub fn getOffset(
    self: *StringTable,
    str: []const u8,
) !u32 {
    if (self.offsets.get(str)) |offset| {
        return offset;
    }
    const offset: u32 = @intCast(self.bytes.items.len);
    try self.bytes.appendSlice(self.allocator, str);
    try self.bytes.append(self.allocator, 0);
    try self.offsets.put(str, offset);
    return offset;
}

pub fn getBytes(self: *const StringTable) []const u8 {
    return self.bytes.items;
}
