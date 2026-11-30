//! Bytes in and out of HTML, URLs, JSON and slugs. Pure: no I/O. Every
//! function allocates with the allocator it is given (the tool passes an
//! arena).

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A growing byte string.
pub const Buf = struct {
    alloc: Allocator,
    list: std.ArrayList(u8) = .empty,

    pub fn init(alloc: Allocator) Buf {
        return .{ .alloc = alloc };
    }

    pub fn put(self: *Buf, s: []const u8) Allocator.Error!void {
        try self.list.appendSlice(self.alloc, s);
    }

    pub fn putByte(self: *Buf, c: u8) Allocator.Error!void {
        try self.list.append(self.alloc, c);
    }

    pub fn print(self: *Buf, comptime f: []const u8, args: anytype) Allocator.Error!void {
        try self.put(try std.fmt.allocPrint(self.alloc, f, args));
    }

    /// `s` with its HTML-significant bytes escaped.
    pub fn escaped(self: *Buf, s: []const u8) Allocator.Error!void {
        for (s) |c| switch (c) {
            '&' => try self.put("&amp;"),
            '<' => try self.put("&lt;"),
            '>' => try self.put("&gt;"),
            '"' => try self.put("&quot;"),
            '\'' => try self.put("&#39;"),
            else => try self.putByte(c),
        };
    }

    /// `s` as a JSON string, quotes included.
    pub fn json(self: *Buf, s: []const u8) Allocator.Error!void {
        try self.putByte('"');
        for (s) |c| switch (c) {
            '"' => try self.put("\\\""),
            '\\' => try self.put("\\\\"),
            '\n' => try self.put("\\n"),
            '\r' => try self.put("\\r"),
            '\t' => try self.put("\\t"),
            0...8, 11, 12, 14...31 => try self.print("\\u{x:0>4}", .{c}),
            else => try self.putByte(c),
        };
        try self.putByte('"');
    }

    pub fn text(self: *const Buf) []const u8 {
        return self.list.items;
    }
};

/// `s` with its HTML-significant bytes escaped.
pub fn escapeHtml(alloc: Allocator, s: []const u8) Allocator.Error![]const u8 {
    var b = Buf.init(alloc);
    try b.escaped(s);
    return b.text();
}

const ENTITIES = [_]struct { entity: []const u8, byte: u8 }{
    .{ .entity = "&amp;", .byte = '&' },
    .{ .entity = "&lt;", .byte = '<' },
    .{ .entity = "&gt;", .byte = '>' },
    .{ .entity = "&quot;", .byte = '"' },
    .{ .entity = "&#39;", .byte = '\'' },
};

/// The inverse of `escapeHtml`: the five entities it writes become their
/// bytes; any other `&` stays.
pub fn unescapeHtml(alloc: Allocator, s: []const u8) Allocator.Error![]const u8 {
    var b = Buf.init(alloc);
    var i: usize = 0;
    outer: while (i < s.len) {
        if (s[i] == '&') {
            for (ENTITIES) |e| {
                if (std.mem.startsWith(u8, s[i..], e.entity)) {
                    try b.putByte(e.byte);
                    i += e.entity.len;
                    continue :outer;
                }
            }
        }
        try b.putByte(s[i]);
        i += 1;
    }
    return b.text();
}

/// Lower-case letters and digits of `s`, each other run of bytes one `-`,
/// none at either end: a heading's anchor.
pub fn slugify(alloc: Allocator, s: []const u8) Allocator.Error![]const u8 {
    var b = Buf.init(alloc);
    var gap = false;
    for (s) |c| {
        if (std.ascii.isAlphanumeric(c)) {
            if (gap and b.text().len > 0) try b.putByte('-');
            gap = false;
            try b.putByte(std.ascii.toLower(c));
        } else gap = true;
    }
    return b.text();
}

/// `s` as a URL component: everything but letters, digits and `-._~` as `%XX`.
pub fn percentEncode(alloc: Allocator, s: []const u8) Allocator.Error![]const u8 {
    var b = Buf.init(alloc);
    for (s) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '-' or c == '.' or c == '_' or c == '~') {
            try b.putByte(c);
        } else try b.print("%{X:0>2}", .{c});
    }
    return b.text();
}

/// The refusals of a run, in the order they were found.
pub const Refusals = struct {
    alloc: Allocator,
    list: std.ArrayList([]const u8) = .empty,

    pub fn add(self: *Refusals, comptime f: []const u8, args: anytype) Allocator.Error!void {
        try self.list.append(self.alloc, try std.fmt.allocPrint(self.alloc, f, args));
    }

    /// A refusal already written, as `subset.Ctx.message` is.
    pub fn addText(self: *Refusals, message: []const u8) Allocator.Error!void {
        try self.list.append(self.alloc, message);
    }
};
