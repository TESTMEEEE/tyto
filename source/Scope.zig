//! Scope
const std = @import("std");

const Scope = @This();

variables: std.array_hash_map.String(Variable) = .empty,

pub const Variable = struct {
    name: []const u8,
    index: u32,
};

pub fn init(allocator: std.mem.Allocator) Scope {
    return .{ .variables = .init(allocator) };
}

pub fn deinit(self: *Scope) void {
    self.variables.deinit();
}

pub const Env = struct {
    allocator: std.mem.Allocator,
    scopes: std.ArrayList(Scope) = .empty,
    next_local_index: u32 = 0,

    pub fn init(allocator: std.mem.Allocator) !Env {
        var result = Env{ .allocator = allocator };
        try result.enterScope();
        return result;
    }
    pub fn deinit(self: *Env) void {
        for (self.scopes.items) |*scope|
            scope.deinit();
        self.scopes.deinit(self.allocator);
    }
    pub fn enterScope(self: *Env) !void {
        try self.scopes.append(self.allocator, Scope.init(self.allocator));
    }
    pub fn exitScope(self: *Env) void {
        if (self.scopes.items.len <= 1) return;
        var scope = self.scopes.pop().?;
        scope.deinit();
    }
    pub fn currentScope(self: *Env) *Scope {
        return &self.scopes.items[self.scopes.items.len - 1];
    }
    pub fn findScope(self: *Env, name: []const u8) ?*Scope {
        var i = self.scopes.items.len;
        while (i > 0) {
            i -= 1;
            const scope = &self.scopes.items[i];
            if (scope.variables.contains(name)) {
                return scope;
            }
        }
        return null;
    }
    pub fn get(self: *Env, name: []const u8) ?Variable {
        const scope = self.findScope(name) orelse return null;
        return scope.variables.get(name);
    }
    pub fn declare(self: *Env, name: []const u8, is_local: bool) error{
        VariableAlreadyDeclared,
    }!Variable {
        const scope = if (is_local) blk: {
            const current = self.currentScope();
            if (current.variables.contains(name)) {
                return error.VariableAlreadyDeclared;
            }
            break :blk current;
        } else {
            self.findScope(name) orelse self.currentScope();
        };

        const index = if (scope.variables.get(name)) |existing|
            existing.index
        else blk: {
            const next = self.next_local_index;
            self.next_local_index += 1;
            break :blk next;
        };

        const info = Variable{
            .name = name,
            .index = index,
        };

        try scope.variables.put(name, info);
        return info;
    }
    pub fn consumeScratchIndex(self: *Env) u32 {
        const index = self.next_local_index;
        self.next_local_index += 1;
        return index;
    }
    pub fn setLocalVariablesIndex(self: *Env, index: u32) void {
        self.next_local_index = index;
    }
    pub fn getLocalVariablesIndex(self: *const Env) u32 {
        return self.next_local_index;
    }
};
