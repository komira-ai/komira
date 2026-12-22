//! no_include_marker_support_remains: no source of a tool that reads
//! Markdown pages handles the include marker of the retired model
//! (docs/design/documentation_tests.md, "Pages link their files"). A page
//! links the files its tests run, and nothing fills a fence from a file, so a
//! line of code that names the marker is support for a model that is gone.
//!
//! The scan reads the doc trees (every file of the package and of its
//! subpackages, at their paths in the cell) that BUCK gives this test in
//! KOMIRA_TEST_WORK: the packages of the tools that read pages or READMEs.
//! Code is a file named BUCK or ending in .zig, .bzl, .bxl, .mojo or .py;
//! prose (a README, a design note) may still describe the old model. Each
//! finding names `<path>:<line>`.
//!
//! The marker's text is spelt here in two halves, so this file holds no line
//! that the scan finds.

const std = @import("std");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

/// The texts a line of code that handles the marker holds: the marker as a
/// page writes it, and with no space after `<!--`.
const MARKER_TEXTS = [_][]const u8{
    "<!-" ++ "- include",
    "<!-" ++ "-include",
};

/// The extensions of code, and the one code file named without one.
const CODE_EXTS = [_][]const u8{ ".zig", ".bzl", ".bxl", ".mojo", ".py" };
const CODE_NAME = "BUCK";

/// The trees BUCK stages in KOMIRA_TEST_WORK (`data` of
/// `:no_include_marker_support_remains`), each the doc tree of one package.
const TREES = [_][]const u8{
    "docs_readmes",
    "llms",
    "markdown",
    "mojo",
    "node_tools",
    "readme_e2e",
    "readme_examples",
};

pub const Source = struct { path: []const u8, data: []const u8 };

fn isCode(path: []const u8) bool {
    if (std.mem.eql(u8, std.fs.path.basename(path), CODE_NAME)) return true;
    for (CODE_EXTS) |e| {
        if (std.mem.endsWith(u8, path, e)) return true;
    }
    return false;
}

/// One line per line of code of `sources` that holds a marker text:
/// `<path>:<line>: <the line, trimmed>`, in the order of `sources`.
pub fn findings(alloc: std.mem.Allocator, sources: []const Source) ![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    for (sources) |s| {
        if (!isCode(s.path)) continue;
        var it = std.mem.splitScalar(u8, s.data, '\n');
        var n: usize = 0;
        while (it.next()) |line| {
            n += 1;
            for (MARKER_TEXTS) |m| {
                if (std.mem.indexOf(u8, line, m) == null) continue;
                try out.append(alloc, try std.fmt.allocPrint(alloc, "{s}:{d}: {s}", .{ s.path, n, std.mem.trim(u8, line, " \t") }));
                break;
            }
        }
    }
    return out.toOwnedSlice(alloc);
}

/// Every file under `root`, at its path below it, in name order.
fn readTree(alloc: std.mem.Allocator, root: std.fs.Dir) ![]const Source {
    var walker = try root.walk(alloc);
    defer walker.deinit();
    var out = std.ArrayList(Source).empty;
    while (try walker.next()) |e| {
        if (e.kind != .file) continue;
        const data = try root.readFileAlloc(alloc, e.path, std.math.maxInt(usize));
        try out.append(alloc, .{ .path = try alloc.dupe(u8, e.path), .data = data });
    }
    std.mem.sort(Source, out.items, {}, struct {
        fn less(_: void, a: Source, b: Source) bool {
            return std.mem.lessThan(u8, a.path, b.path);
        }
    }.less);
    return out.items;
}

test "no_include_marker_support_remains: no line of code of a tool that reads pages handles the include marker" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.process.getEnvVarOwned(a, "KOMIRA_TEST_WORK");
    var root = try std.fs.cwd().openDir(work, .{ .iterate = true });
    defer root.close();
    const sources = try readTree(a, root);
    // Each tree BUCK gives is staged and holds code: a scan of nothing would
    // pass whatever the code holds.
    for (TREES) |tree| {
        var code: usize = 0;
        for (sources) |s| {
            if (std.mem.startsWith(u8, s.path, tree) and s.path.len > tree.len and s.path[tree.len] == '/' and isCode(s.path)) code += 1;
        }
        if (code == 0) std.debug.print("{s}: no code staged\n", .{tree});
        try t.expect(code > 0);
    }
    const found = try findings(a, sources);
    if (found.len > 0) {
        for (found) |f| std.debug.print("{s}\n", .{f});
    }
    try t.expectEqual(@as(usize, 0), found.len);
}

test "the scan names each line of code that holds the marker, in any code file, with or without the space" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const zig_line = "    if (std.mem.startsWith(u8, s, \"" ++ MARKER_TEXTS[0] ++ " \")) continue;";
    const sources = [_]Source{
        .{ .path = "tools/build/x/a.zig", .data = "const std = @import(\"std\");\n" ++ zig_line ++ "\n" },
        .{ .path = "tools/build/x/BUCK", .data = "# a comment\n# " ++ MARKER_TEXTS[1] ++ " x -->\n" },
        .{ .path = "tools/build/x/rules.bzl", .data = "X = \"" ++ MARKER_TEXTS[0] ++ " \"\n" },
        .{ .path = "tools/build/x/r.bxl", .data = "\n\nY = \"" ++ MARKER_TEXTS[0] ++ "\"\n" },
        .{ .path = "tools/build/x/m.mojo", .data = "var s = \"" ++ MARKER_TEXTS[0] ++ "\"\n" },
        .{ .path = "tools/build/x/p.py", .data = "S = '" ++ MARKER_TEXTS[0] ++ "'\n" },
    };
    const want = [_][]const u8{
        "tools/build/x/a.zig:2: if (std.mem.startsWith(u8, s, \"" ++ MARKER_TEXTS[0] ++ " \")) continue;",
        "tools/build/x/BUCK:2: # " ++ MARKER_TEXTS[1] ++ " x -->",
        "tools/build/x/rules.bzl:1: X = \"" ++ MARKER_TEXTS[0] ++ " \"",
        "tools/build/x/r.bxl:3: Y = \"" ++ MARKER_TEXTS[0] ++ "\"",
        "tools/build/x/m.mojo:1: var s = \"" ++ MARKER_TEXTS[0] ++ "\"",
        "tools/build/x/p.py:1: S = '" ++ MARKER_TEXTS[0] ++ "'",
    };
    const got = try findings(a, &sources);
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

test "the scan reads code alone: prose and other files may name the marker, and a line without it is no finding" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sources = [_]Source{
        .{ .path = "tools/build/x/README.md", .data = MARKER_TEXTS[0] ++ " examples/a.mojo -->\n" },
        .{ .path = "tools/build/x/fixture.txt", .data = MARKER_TEXTS[0] ++ " a -->\n" },
        .{ .path = "tools/build/x/BUCK.md", .data = MARKER_TEXTS[0] ++ " a -->\n" },
        .{ .path = "tools/build/x/a.zig", .data = "// The inline model's hidden lines: <!-- mojo-hidden.\nconst include = @import(\"x.zig\");\n" },
        .{ .path = "tools/build/x/zig", .data = MARKER_TEXTS[0] ++ "\n" },
    };
    try t.expectEqual(@as(usize, 0), (try findings(a, &sources)).len);
}
