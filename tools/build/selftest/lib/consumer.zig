//! The configuration of a repository that uses komira as a git external
//! cell: tools/build/consumer.buckconfig, made into the `.buckconfig` of a
//! scratch repository that fetches komira from a local snapshot
//! (consumer_cell.zig). Pure text: the scenario reads and writes the files.
const std = @import("std");

/// What a `[external_cell_<cell>]` section pins: the repository and the commit.
pub const Pin = struct {
    origin: []const u8,
    commit: []const u8,
};

const ORIGIN = "git_origin = ";
const COMMIT = "commit_hash = ";

/// The pin of `[external_cell_<cell>]` in `buckconfig`, or null when the section,
/// or one of its two keys, is missing.
pub fn pin(a: std.mem.Allocator, buckconfig: []const u8, cell: []const u8) !?Pin {
    const header = try std.fmt.allocPrint(a, "[external_cell_{s}]", .{cell});
    var origin: ?[]const u8 = null;
    var commit: ?[]const u8 = null;
    var inside = false;
    var it = std.mem.splitScalar(u8, buckconfig, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (std.mem.startsWith(u8, line, "[")) {
            inside = std.mem.eql(u8, line, header);
            continue;
        }
        if (!inside) continue;
        if (std.mem.startsWith(u8, line, ORIGIN)) origin = line[ORIGIN.len..];
        if (std.mem.startsWith(u8, line, COMMIT)) commit = line[COMMIT.len..];
    }
    if (origin == null or commit == null) return null;
    return .{ .origin = origin.?, .commit = commit.? };
}

/// The lines of the template this edits, each exactly once: the komira cell
/// in `[cells]` and in `[external_cells]`, and the pin in
/// `[external_cell_komira]`.
const CELL = "  komira = komira-ext";
const EXTERNAL = "  komira = git";

/// `template` (tools/build/consumer.buckconfig) with komira fetched at
/// `komira`, and, when the template declares no buildrules cell, that cell
/// added at `buildrules` (komira's Mojo libraries built with `mojo_package`,
/// src/json the first, load their rules from it). Returns null, with `why`,
/// when a line it edits is not in the template exactly once.
pub fn config(a: std.mem.Allocator, template: []const u8, komira: Pin, buildrules: Pin, why: *[]const u8) !?[]const u8 {
    const add_buildrules = (try pin(a, template, "buildrules")) == null;
    var out = std.ArrayList(u8).empty;
    var section: []const u8 = "";
    var cells: usize = 0;
    var externals: usize = 0;
    var origins: usize = 0;
    var commits: usize = 0;
    var it = std.mem.splitScalar(u8, template, '\n');
    var first = true;
    while (it.next()) |line| {
        if (!first) try out.append(a, '\n');
        first = false;
        const bare = std.mem.trim(u8, line, " \t\r");
        if (std.mem.startsWith(u8, bare, "[")) section = bare;
        const in_komira = std.mem.eql(u8, section, "[external_cell_komira]");
        if (std.mem.eql(u8, section, "[cells]") and std.mem.eql(u8, line, CELL)) {
            cells += 1;
            try out.appendSlice(a, line);
            if (add_buildrules) try out.appendSlice(a, "\n  buildrules = buildrules-ext");
        } else if (std.mem.eql(u8, section, "[external_cells]") and std.mem.eql(u8, line, EXTERNAL)) {
            externals += 1;
            try out.appendSlice(a, line);
            if (add_buildrules) try out.appendSlice(a, "\n  buildrules = git");
        } else if (in_komira and std.mem.startsWith(u8, bare, ORIGIN)) {
            origins += 1;
            try out.print(a, "  {s}{s}", .{ ORIGIN, komira.origin });
        } else if (in_komira and std.mem.startsWith(u8, bare, COMMIT)) {
            commits += 1;
            try out.print(a, "  {s}{s}", .{ COMMIT, komira.commit });
        } else {
            try out.appendSlice(a, line);
        }
    }
    const counts = [_]struct { n: usize, what: []const u8 }{
        .{ .n = cells, .what = "`" ++ CELL ++ "` in [cells]" },
        .{ .n = externals, .what = "`" ++ EXTERNAL ++ "` in [external_cells]" },
        .{ .n = origins, .what = "`git_origin` in [external_cell_komira]" },
        .{ .n = commits, .what = "`commit_hash` in [external_cell_komira]" },
    };
    for (counts) |c| {
        if (c.n != 1) {
            why.* = try std.fmt.allocPrint(a, "the template has {d} lines {s}, not one: tools/build/consumer.buckconfig no longer has the lines this check edits", .{ c.n, c.what });
            return null;
        }
    }
    if (add_buildrules) {
        if (out.items.len > 0 and out.items[out.items.len - 1] != '\n') try out.append(a, '\n');
        try out.print(a, "\n[external_cell_buildrules]\n  {s}{s}\n  {s}{s}\n", .{ ORIGIN, buildrules.origin, COMMIT, buildrules.commit });
    }
    return try out.toOwnedSlice(a);
}
