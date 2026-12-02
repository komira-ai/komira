//! zig-version: 0.12.0
//! The declaration forms of the Zig 0.12.0 language reference, each at least
//! once: the corpus of scip_zig's test_grammar_corpus_from_zig_langref_forms,
//! which holds the definitions the indexer finds here to a list written by
//! hand. Every form is Zig 0.12.0 syntax, the release buildrules pins as its
//! default `zig`; the first line names it, and the test holds that line to
//! scip_zig's ZIG_LANGUAGE_VERSION.

const std = @import("std");
pub const builtin = @import("builtin");

/// The answer.
pub const answer: u32 = 42;
var counter: usize = 0;
pub var verbose = false;
threadlocal var tls_slot: u8 = 0;
pub extern "c" var environ: [*:null]?[*:0]u8;
export const exported_magic: u32 = 0xC0FFEE;

pub fn add(a: i32, b: i32) i32 {
    return a + b;
}

fn helper() void {}

pub inline fn twice(x: u32) u32 {
    return x * 2;
}

noinline fn cold() void {}

export fn exported_add(a: i32, b: i32) i32 {
    return a + b;
}

pub extern "c" fn abs(x: c_int) c_int;

extern fn external_thing() callconv(.C) void;

fn fallible() error{Oops}!void {
    return error.Oops;
}

pub const Point = struct {
    x: f32,
    y: f32 = 0,
    comptime dims: u8 = 2,

    pub const origin = Point{ .x = 0 };

    pub fn norm(self: Point) f32 {
        return @sqrt(self.x * self.x + self.y * self.y);
    }
};

const Pair = struct { u8, u16 };

pub const Color = enum(u8) {
    red,
    green = 2,
    blue,

    pub fn isRed(self: Color) bool {
        return self == .red;
    }
};

const Open = enum(u8) { a, b, _ };

pub const Value = union(enum) {
    int: i64,
    float: f64,
    none,
};

const Bare = union { a: u8, b: u16 };

const Packed = packed struct(u8) { low: u4, high: u4 };

const CPoint = extern struct { x: c_int, y: c_int };

pub const Handle = opaque {};

pub const FileError = error{
    /// The file is missing.
    NotFound,
    AccessDenied,
};

pub usingnamespace @import("std").math;

usingnamespace struct {
    pub fn mixed() void {}
};

pub fn List(comptime T: type) type {
    return struct {
        items: []T,

        const Self = @This();

        pub fn len(self: Self) usize {
            return self.items.len;
        }
    };
}

fn withLocal() void {
    const Node = struct { next: ?*@This() };
    var n: Node = .{ .next = null };
    _ = &n;
}

const @"quoted name" = 1;

const Config = struct {
    opts: struct { verbose: bool },
};

comptime {
    _ = add;
}

test "add works" {
    try std.testing.expect(add(1, 2) == 3);
}

test add {
    try std.testing.expect(add(2, 2) == 4);
}

test {
    _ = Point;
}
