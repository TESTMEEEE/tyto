//! Compiler to Wasm Bytecode.
const std = @import("std");

const BytecodeWriter = @This();

allocator: std.mem.Allocator,
bytes: std.ArrayList(u8) = .empty,

pub fn init(allocator: std.mem.Allocator) BytecodeWriter {
    return .{ .allocator = allocator };
}

pub fn deinit(
    self: *BytecodeWriter,
) void {
    self.bytes.deinit(self.allocator);
    self.* = undefined;
}

pub fn toOwnedSlice(self: *BytecodeWriter) ![]u8 {
    return try self.bytes.toOwnedSlice(self.allocator);
}

pub fn writeByte(self: *BytecodeWriter, byte: u8) !void {
    try self.bytes.append(self.allocator, byte);
}

pub fn writeBytes(self: *BytecodeWriter, bytes: []const u8) !void {
    try self.bytes.appendSlice(self.allocator, bytes);
}

pub fn writeULEB(self: *BytecodeWriter, value: u32) !void {
    var v = value;
    while (true) {
        var byte: u8 = @truncate(v & 0x7f);
        v >>= 7;
        if (v != 0) {
            byte |= 0x80;
        }
        try self.writeByte(byte);
        if (v == 0) break;
    }
}

pub fn writeSLEB(self: *BytecodeWriter, value: i32) !void {
    var v = value;
    while (true) {
        var byte: u8 = @truncate(@as(u32, @bitCast(v)) & 0x7f);
        v >>= 7;
        const sign_bit = (byte & 0x40) != 0;
        const more = !((v == 0 and !sign_bit) or
            (v == -1 and sign_bit));
        if (more) {
            byte |= 0x80;
        }
        try self.writeByte(byte);
        if (!more) break;
    }
}

pub fn writeF64(self: *BytecodeWriter, value: f64) !void {
    const bits: u64 = @bitCast(value);
    var bytes: [8]u8 = undefined;
    std.mem.writeInt(u64, &bytes, bits, .little);
    try self.writeBytes(&bytes);
}

pub fn writeString(self: *BytecodeWriter, string: []const u8) !void {
    try self.writeULEB(@intCast(string.len));
    try self.writeBytes(string);
}

pub fn writeSection(
    self: *BytecodeWriter,
    section_id: u8,
    payload: []const u8,
) !void {
    try self.writeByte(section_id);
    try self.writeULEB(@intCast(payload.len));
    try self.writeBytes(payload);
}

pub const ValueType = enum(u8) {
    i32 = 0x7f,
    f64 = 0x7c,
    void = 0x40,
};

pub fn writeValueType(
    self: *BytecodeWriter,
    value_type: ValueType,
) !void {
    try self.writeByte(@backingInt(value_type));
}

pub const local = struct {
    /// Writes a vector of local declarations.
    /// Groups locals by type.
    pub fn declare(
        writer: *BytecodeWriter,
        types: []const ValueType,
    ) !void {
        var i32_count: u32 = 0;
        var f64_count: u32 = 0;
        for (types) |t| {
            switch (t) {
                .i32 => i32_count += 1,
                .f64 => f64_count += 1,
                .void => unreachable,
            }
        }
        const groups: u32 =
            @intFromBool(i32_count != 0) +
            @intFromBool(f64_count != 0);

        try writer.writeULEB(groups);

        if (i32_count != 0) {
            try writer.writeULEB(i32_count);
            try writer.writeValueType(.i32);
        }
        if (f64_count != 0) {
            try writer.writeULEB(f64_count);
            try writer.writeValueType(.f64);
        }
    }
    pub fn get(writer: *BytecodeWriter, index: u32) !void {
        try writer.writeByte(0x20);
        try writer.writeULEB(index);
    }
    pub fn set(writer: *BytecodeWriter, index: u32) !void {
        try writer.writeByte(0x21);
        try writer.writeULEB(index);
    }
    pub fn tee(writer: *BytecodeWriter, index: u32) !void {
        try writer.writeByte(0x22);
        try writer.writeULEB(index);
    }
};

pub const global = struct {
    pub fn get(writer: *BytecodeWriter, index: u32) !void {
        try writer.writeByte(0x23);
        try writer.writeULEB(index);
    }
    pub fn set(writer: *BytecodeWriter, index: u32) !void {
        try writer.writeByte(0x24);
        try writer.writeULEB(index);
    }
    pub fn setFromOffset(
        writer: *BytecodeWriter,
        offset: i32,
        index: u32,
    ) !void {
        try get(writer, index);
        try @"i32".@"const"(writer, offset);
        try @"i32".add(writer);
        try set(writer, index);
    }
};

pub const @"i32" = struct {
    pub fn @"const"(w: *BytecodeWriter, value: i32) !void {
        try w.writeByte(0x41);
        try w.writeSLEB(value);
    }
    pub fn eq(w: *BytecodeWriter) !void {
        try w.writeByte(0x46);
    }
    pub fn eqz(w: *BytecodeWriter) !void {
        try w.writeByte(0x45);
    }
    pub fn ne(w: *BytecodeWriter) !void {
        try w.writeByte(0x47);
    }
    pub fn gt_unsigned(w: *BytecodeWriter) !void {
        try w.writeByte(0x4b);
    }
    pub fn ge_signed(w: *BytecodeWriter) !void {
        try w.writeByte(0x4e);
    }
    pub fn ge_unsigned(w: *BytecodeWriter) !void {
        try w.writeByte(0x4f);
    }
    pub fn lt_signed(w: *BytecodeWriter) !void {
        try w.writeByte(0x48);
    }
    pub fn add(w: *BytecodeWriter) !void {
        try w.writeByte(0x6a);
    }
    pub fn sub(w: *BytecodeWriter) !void {
        try w.writeByte(0x6b);
    }
    pub fn mul(w: *BytecodeWriter) !void {
        try w.writeByte(0x6c);
    }
    pub fn @"and"(w: *BytecodeWriter) !void {
        try w.writeByte(0x71);
    }
    pub fn @"or"(w: *BytecodeWriter) !void {
        try w.writeByte(0x72);
    }
    pub fn shl(w: *BytecodeWriter) !void {
        try w.writeByte(0x74);
    }
    pub fn shr_unsigned(w: *BytecodeWriter) !void {
        try w.writeByte(0x76);
    }
    pub fn trunc_f64_signed(w: *BytecodeWriter) !void {
        try w.writeByte(0xaa);
    }
    pub fn load(w: *BytecodeWriter, offset: u32) !void {
        try w.writeByte(0x28);
        try w.writeByte(0x02);
        try w.writeULEB(offset);
    }
    pub fn store(w: *BytecodeWriter, offset: u32) !void {
        try w.writeByte(0x36);
        try w.writeByte(0x02);
        try w.writeULEB(offset);
    }
    pub fn load8_unsigned(w: *BytecodeWriter, offset: u32) !void {
        try w.writeByte(0x2d);
        try w.writeByte(0x00);
        try w.writeULEB(offset);
    }
    pub fn store8(w: *BytecodeWriter, offset: u32) !void {
        try w.writeByte(0x3a);
        try w.writeByte(0x00);
        try w.writeULEB(offset);
    }
};

pub const @"f64" = struct {
    pub fn @"const"(w: *BytecodeWriter, value: f64) !void {
        try w.writeByte(0x44);
        try w.writeF64(value);
    }
    pub fn eq(w: *BytecodeWriter) !void {
        try w.writeByte(0x61);
    }
    pub fn ne(w: *BytecodeWriter) !void {
        try w.writeByte(0x62);
    }
    pub fn lt(w: *BytecodeWriter) !void {
        try w.writeByte(0x63);
    }
    pub fn gt(w: *BytecodeWriter) !void {
        try w.writeByte(0x64);
    }
    pub fn le(w: *BytecodeWriter) !void {
        try w.writeByte(0x65);
    }
    pub fn ge(w: *BytecodeWriter) !void {
        try w.writeByte(0x66);
    }
    pub fn add(w: *BytecodeWriter) !void {
        try w.writeByte(0xa0);
    }
    pub fn sub(w: *BytecodeWriter) !void {
        try w.writeByte(0xa1);
    }
    pub fn mul(w: *BytecodeWriter) !void {
        try w.writeByte(0xa2);
    }
    pub fn div(w: *BytecodeWriter) !void {
        try w.writeByte(0xa3);
    }
    pub fn neg(w: *BytecodeWriter) !void {
        try w.writeByte(0x9a);
    }
    pub fn trunc(w: *BytecodeWriter) !void {
        try w.writeByte(0x9d);
    }
    pub fn convert_i32_unsigned(w: *BytecodeWriter) !void {
        try w.writeByte(0xb8);
    }
    pub fn convert_i32_signed(w: *BytecodeWriter) !void {
        try w.writeByte(0xb7);
    }
    pub fn load(w: *BytecodeWriter, offset: u32) !void {
        try w.writeByte(0x2b);
        try w.writeByte(0x03);
        try w.writeULEB(offset);
    }
    pub fn store(w: *BytecodeWriter, offset: u32) !void {
        try w.writeByte(0x39);
        try w.writeByte(0x03);
        try w.writeULEB(offset);
    }
};

pub const control = struct {
    pub fn end(w: *BytecodeWriter) !void {
        try w.writeByte(0x0b);
    }
};

pub const block = struct {
    pub fn start(w: *BytecodeWriter, result: ValueType) !void {
        try w.writeByte(0x02);
        try w.writeValueType(result);
    }
    pub fn end(w: *BytecodeWriter) !void {
        try control.end(w);
    }
};

pub const @"if" = struct {
    pub fn start(w: *BytecodeWriter, result: ValueType) !void {
        try w.writeByte(0x04);
        try w.writeValueType(result);
    }
    pub fn @"else"(w: *BytecodeWriter) !void {
        try w.writeByte(0x05);
    }
    pub fn end(w: *BytecodeWriter) !void {
        try control.end(w);
    }
};

pub const loop = struct {
    pub fn start(w: *BytecodeWriter, result: ValueType) !void {
        try w.writeByte(0x03);
        try w.writeValueType(result);
    }
    pub fn br(w: *BytecodeWriter, label: u32) !void {
        try w.writeByte(0x0c);
        try w.writeULEB(label);
    }
    pub fn br_if(w: *BytecodeWriter, label: u32) !void {
        try w.writeByte(0x0d);
        try w.writeULEB(label);
    }
    pub fn end(w: *BytecodeWriter) !void {
        try control.end(w);
    }
};

pub const function = struct {
    pub fn call(w: *BytecodeWriter, index: u32) !void {
        try w.writeByte(0x10);
        try w.writeULEB(index);
    }
    pub fn @"return"(w: *BytecodeWriter) !void {
        try w.writeByte(0x0f);
    }
    pub fn end(w: *BytecodeWriter) !void {
        try control.end(w);
    }
};

pub const memory = struct {
    pub fn size(w: *BytecodeWriter) !void {
        try w.writeBytes(&.{ 0x3f, 0x00 });
    }
    pub fn grow(w: *BytecodeWriter) !void {
        try w.writeBytes(&.{ 0x40, 0x00 });
    }
};

pub const effect = struct {
    pub fn drop(w: *BytecodeWriter) !void {
        try w.writeByte(0x1a);
    }
    pub fn @"unreachable"(w: *BytecodeWriter) !void {
        try w.writeByte(0x00);
    }
    pub fn nop(w: *BytecodeWriter) !void {
        try w.writeByte(0x01);
    }
};

pub const NativeOperator = enum {
    add,
    subtract,
    multiply,
    divide,
    equal,
    not_equal,
    less,
    greater,
    less_equal,
    greater_equal,
    modulo,
    power,
    logical_and,
    logical_or,
};

pub fn nativeBinaryOp(op: NativeOperator) ?u8 {
    return switch (op) {
        .add => 0xa0,
        .subtract => 0xa1,
        .multiply => 0xa2,
        .divide => 0xa3,
        .not_equal => 0x62,
        .less => 0x63,
        .greater => 0x64,
        .less_equal => 0x65,
        .greater_equal => 0x66,
        .modulo,
        .power,
        .logical_and,
        .logical_or,
        => null,
    };
}

test "[BytecodeWriter] example" {
    var writer = BytecodeWriter.init(std.testing.allocator);
    defer writer.deinit();
    // (local.get 0)
    try local.get(&writer, 0);
    // (f64.const 10.0)
    try @"f64".@"const"(&writer, 10.0);
    // (f64.add)
    try @"f64".add(&writer);
    // (local.set 1)
    try local.set(&writer, 1);
    // end function
    try function.end(&writer);
}
