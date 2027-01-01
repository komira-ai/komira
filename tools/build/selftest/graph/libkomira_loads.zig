//! libkomira_loads: the checkers of the three graph checks over what loads
//! libkomira when it runs and what it is built from (checks.bxl).
//!
//! A test that loads libkomira (`lib_dirs`, tools/build/mojo/README.md) is
//! compiled against light packages only, so it is fast to build, and it runs
//! after the library is built and gated. Two edits undo that, and each has a
//! check:
//!
//!   libkomira_engine_free  a target whose runs are given a directory of the
//!                          library links the engine, so its tests compile the
//!                          whole engine again.
//!   libkomira_no_cycle     a target the library is built from depends on the
//!                          library, so the library would wait for itself.
//!                          Buck2 refuses such a cycle in the configuration it
//!                          builds; this check reads every branch of every
//!                          `select`, so a Linux run finds one that only a
//!                          macOS build has.
//!
//! A third check holds what the library is built from to a list of what it
//! may not contain:
//!
//!   libkomira_forbidden_dep  the build closure of a library (its `deps`, and
//!                          every edge that is neither of `deps` nor of
//!                          `test_deps`, such as the inputs of a shared
//!                          library; never `test_deps`) holds none of the
//!                          labels the check forbids.
//!
//! The facts are tab-separated lines, in any order:
//!
//!   library <label>              the shared library (the check's `library`)
//!   engine <label>               what a loader may not link (its `engine`)
//!   forbid <label>               what a library may not depend on (its `forbid`)
//!   loader <label>               a target whose runs are given a directory
//!                                that a library of the check makes
//!   lib <label> <import name>    a Mojo library
//!   edge <label> <attribute> <label>
//!                                a direct dependency: `deps`, `test_deps`, or
//!                                `other` for one that is in neither
//!   test <label> <path>          a test file a loader runs
//!   allow <path>                 the allowlist
//!   scan <path>                  a file whose text is in --scan: the test
//!                                files and the allowlist
//!
//! What links the engine. From a loader, every dependency counts but the
//! library itself. From there on, a Mojo library hands on its `deps` alone:
//! what its own tests compile against, or read, is no part of what depends on
//! it, and is judged at that library when it is a loader. Any other target
//! (a program a test reads the output of) hands on everything it depends on.
//!
//! Findings of libkomira_engine_free:
//!
//!   - the engine is reached through `deps`: every test of the loader, or the
//!     loader when it has none;
//!   - through `test_deps`: each test that imports a package that links the
//!     engine; the loader, when an entry links it and no test imports from
//!     that entry;
//!   - through anything else (a test's data): the loader.
//!
//! The allowlist holds one finding per line, `<label> TAB <test path> TAB
//! <reason>`, sorted; a line that starts with `#` is a comment. Only a finding
//! that names a test can be in it. A row that names no finding is refused, so
//! no row outlives its reason.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Outcome = struct {
    /// Loaders read (engine_free), or targets the library is built from (no_cycle).
    read: usize,
    /// Findings the allowlist allows.
    allowed: usize = 0,
    /// Every refusal, one message each.
    refused: []const []const u8,
};

const Attr = enum { deps, test_deps, other };
const Edge = struct { to: usize, attr: Attr };

const Node = struct {
    label: []const u8,
    library: bool = false,
    engine: bool = false,
    forbid: bool = false,
    loader: bool = false,
    /// The import name of a Mojo library, or null.
    import: ?[]const u8 = null,
    edges: std.ArrayList(Edge) = .empty,
    tests: std.ArrayList([]const u8) = .empty,
};

const Graph = struct {
    a: Allocator,
    nodes: std.ArrayList(Node) = .empty,
    index: std.StringHashMap(usize),
    allow: ?[]const u8 = null,

    fn node(g: *Graph, label: []const u8) !usize {
        const e = try g.index.getOrPut(label);
        if (!e.found_existing) {
            e.value_ptr.* = g.nodes.items.len;
            try g.nodes.append(g.a, .{ .label = label });
        }
        return e.value_ptr.*;
    }

    /// Whether `from` hands the edge `e` on to what depends on it: never the
    /// library, and of a Mojo library only its `deps`.
    fn handsOn(g: *const Graph, from: usize, e: Edge) bool {
        if (g.nodes.items[e.to].library) return false;
        return g.nodes.items[from].import == null or e.attr == .deps;
    }

    /// The shortest way from `origin` to the engine, as `a -> b -> c`; null
    /// without one. With `first`, the way starts with the edge to it, whatever
    /// its attribute; without, with what `origin` hands on.
    fn way(g: *const Graph, origin: usize, first: ?usize) !?[]const u8 {
        const prev = try g.a.alloc(?usize, g.nodes.items.len);
        @memset(prev, null);
        var todo = std.ArrayList(usize).empty;
        try todo.append(g.a, origin);
        var i: usize = 0;
        while (i < todo.items.len) : (i += 1) {
            const from = todo.items[i];
            if (from != origin and g.nodes.items[from].engine) return try g.spell(origin, from, prev);
            for (g.nodes.items[from].edges.items) |e| {
                if (e.to == origin or prev[e.to] != null) continue;
                if (from == origin and first != null) {
                    if (e.to != first.?) continue;
                } else if (!g.handsOn(from, e)) continue;
                prev[e.to] = from;
                try todo.append(g.a, e.to);
            }
        }
        return null;
    }

    fn spell(g: *const Graph, origin: usize, to: usize, prev: []const ?usize) ![]const u8 {
        var steps = std.ArrayList([]const u8).empty;
        var at = to;
        while (at != origin) : (at = prev[at].?) try steps.append(g.a, g.nodes.items[at].label);
        try steps.append(g.a, g.nodes.items[origin].label);
        std.mem.reverse([]const u8, steps.items);
        return std.mem.join(g.a, " -> ", steps.items);
    }

    /// The import names, below the loader's dependency `dep`, of the Mojo
    /// libraries that link the engine or are it.
    fn heavyImports(g: *const Graph, dep: usize) !std.StringHashMap(void) {
        var out = std.StringHashMap(void).init(g.a);
        const seen = try g.a.alloc(bool, g.nodes.items.len);
        @memset(seen, false);
        var todo = std.ArrayList(usize).empty;
        try todo.append(g.a, dep);
        seen[dep] = true;
        while (todo.pop()) |n| {
            const nd = &g.nodes.items[n];
            if (nd.import) |name| {
                if (nd.engine or try g.way(n, null) != null) try out.put(name, {});
            }
            for (nd.edges.items) |e| if (!seen[e.to] and g.handsOn(n, e)) {
                seen[e.to] = true;
                try todo.append(g.a, e.to);
            };
        }
        return out;
    }
};

fn read(a: Allocator, facts: []const u8, refused: *std.ArrayList([]const u8)) !Graph {
    var g = Graph{ .a = a, .index = std.StringHashMap(usize).init(a) };
    var lines = std.mem.splitScalar(u8, facts, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        var f = std.mem.splitScalar(u8, line, '\t');
        const kind = f.first();
        const x = f.next() orelse "";
        const y = f.next();
        const z = f.next();
        const n: usize = if (z != null) 3 else if (y != null) 2 else 1;
        if (x.len > 0 and f.next() == null) {
            if (std.mem.eql(u8, kind, "scan") and n == 1) continue;
            if (std.mem.eql(u8, kind, "allow") and n == 1) {
                g.allow = x;
                continue;
            }
            if (std.mem.eql(u8, kind, "library") and n == 1) {
                g.nodes.items[try g.node(x)].library = true;
                continue;
            }
            if (std.mem.eql(u8, kind, "engine") and n == 1) {
                g.nodes.items[try g.node(x)].engine = true;
                continue;
            }
            if (std.mem.eql(u8, kind, "forbid") and n == 1) {
                g.nodes.items[try g.node(x)].forbid = true;
                continue;
            }
            if (std.mem.eql(u8, kind, "loader") and n == 1) {
                g.nodes.items[try g.node(x)].loader = true;
                continue;
            }
            if (std.mem.eql(u8, kind, "lib") and n == 2) {
                g.nodes.items[try g.node(x)].import = y.?;
                continue;
            }
            if (std.mem.eql(u8, kind, "test") and n == 2) {
                const at = try g.node(x);
                try g.nodes.items[at].tests.append(a, y.?);
                continue;
            }
            if (std.mem.eql(u8, kind, "edge") and n == 3) if (std.meta.stringToEnum(Attr, y.?)) |attr| {
                const from = try g.node(x);
                const to = try g.node(z.?);
                try g.nodes.items[from].edges.append(a, .{ .to = to, .attr = attr });
                continue;
            };
        }
        try refused.append(a, try std.fmt.allocPrint(a, "malformed fact `{s}`", .{line}));
    }
    return g;
}

/// The package a Mojo import line names first that `names` holds, or null:
/// `from a.b import c`, `import a.b as d, e`. A relative import names none.
fn importOf(text: []const u8, names: *const std.StringHashMap(void)) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        const from = std.mem.startsWith(u8, line, "from ");
        if (!from and !std.mem.startsWith(u8, line, "import ")) continue;
        const rest = line[if (from) "from ".len else "import ".len..];
        var parts = std.mem.splitScalar(u8, rest, ',');
        while (parts.next()) |part| {
            const p = std.mem.trimLeft(u8, part, " ");
            const end = std.mem.indexOfAny(u8, p, " .;#") orelse p.len;
            if (names.getKey(p[0..end])) |name| return name;
            if (from) break;
        }
    }
    return null;
}

const Rows = struct {
    a: Allocator,
    /// `<label> <test path>` -> whether a finding used the row.
    used: std.StringArrayHashMap(bool),
    findings: std.ArrayList([]const u8) = .empty,
    allowed: usize = 0,

    /// A finding about the test `path` of `label`, unless a row allows it.
    fn onTest(r: *Rows, label: []const u8, path: []const u8, why: []const u8) !void {
        const key = try std.fmt.allocPrint(r.a, "{s} {s}", .{ label, path });
        if (r.used.getPtr(key)) |u| {
            u.* = true;
            r.allowed += 1;
        } else try r.findings.append(r.a, try std.fmt.allocPrint(r.a, "{s}: {s}", .{ key, why }));
    }

    fn onTarget(r: *Rows, label: []const u8, why: []const u8) !void {
        try r.findings.append(r.a, try std.fmt.allocPrint(r.a, "{s}: {s}", .{ label, why }));
    }

    fn load(r: *Rows, file: []const u8, text: []const u8) !void {
        var last: []const u8 = "";
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            if (line.len == 0 or line[0] == '#') continue;
            var f = std.mem.splitScalar(u8, line, '\t');
            const label = f.first();
            const path = f.next() orelse "";
            const reason = f.next() orelse "";
            if (label.len == 0 or path.len == 0 or std.mem.trim(u8, reason, " ").len == 0 or f.next() != null) {
                try r.findings.append(r.a, try std.fmt.allocPrint(r.a, "{s}: the row `{s}` is not `<label> TAB <test path> TAB <reason>`", .{ file, line }));
                continue;
            }
            if (std.mem.order(u8, last, line) != .lt) try r.findings.append(r.a, try std.fmt.allocPrint(r.a, "{s}: the row of `{s} {s}` is not in sorted order", .{ file, label, path }));
            last = line;
            try r.used.put(try std.fmt.allocPrint(r.a, "{s} {s}", .{ label, path }), false);
        }
    }
};

fn judge(g: *const Graph, r: *Rows, at: usize, texts: *const std.StringHashMap([]const u8)) !void {
    const n = &g.nodes.items[at];
    var by_deps: ?[]const u8 = null;
    var imported = std.StringHashMap(void).init(g.a);
    for (n.edges.items) |e| {
        if (g.nodes.items[e.to].library) continue;
        const way = try g.way(at, e.to) orelse continue;
        switch (e.attr) {
            .deps => if (by_deps == null) {
                by_deps = way;
            },
            .other => try r.onTarget(n.label, try std.fmt.allocPrint(g.a, "an input that is no package of `deps` or `test_deps` links the engine: {s}", .{way})),
            .test_deps => {
                const names = try g.heavyImports(e.to);
                var any = false;
                for (n.tests.items) |src| {
                    const text = texts.get(src) orelse {
                        try r.onTarget(n.label, try std.fmt.allocPrint(g.a, "the text of its test {s} was not given", .{src}));
                        continue;
                    };
                    const name = importOf(text, &names) orelse continue;
                    any = true;
                    if ((try imported.getOrPut(src)).found_existing) continue;
                    try r.onTest(n.label, src, try std.fmt.allocPrint(g.a, "imports `{s}` from `test_deps`, which links the engine: {s}", .{ name, way }));
                }
                if (!any) try r.onTarget(n.label, try std.fmt.allocPrint(g.a, "`test_deps` links the engine and no test imports from it, so delete the entry: {s}", .{way}));
            },
        }
    }
    const way = by_deps orelse return;
    if (n.tests.items.len == 0) try r.onTarget(n.label, try std.fmt.allocPrint(g.a, "its `deps` link the engine: {s}", .{way}));
    for (n.tests.items) |src| if (!imported.contains(src))
        try r.onTest(n.label, src, try std.fmt.allocPrint(g.a, "is compiled against `deps` that link the engine: {s}", .{way}));
}

/// libkomira_engine_free. `texts` holds the files the facts name as `scan`.
pub fn engineFree(a: Allocator, facts: []const u8, texts: *const std.StringHashMap([]const u8)) !Outcome {
    var r = Rows{ .a = a, .used = std.StringArrayHashMap(bool).init(a) };
    const g = try read(a, facts, &r.findings);
    if (g.allow) |file| {
        if (texts.get(file)) |text| try r.load(file, text) else try r.findings.append(a, try std.fmt.allocPrint(a, "the text of the allowlist {s} was not given", .{file}));
    }
    var loaders: usize = 0;
    var libraries = std.ArrayList([]const u8).empty;
    for (g.nodes.items, 0..) |n, i| {
        if (n.library) try libraries.append(a, n.label);
        if (!n.loader) continue;
        loaders += 1;
        try judge(&g, &r, i, texts);
    }
    const named = try std.mem.join(a, ", ", libraries.items);
    if (loaders == 0) {
        try r.findings.append(a, try std.fmt.allocPrint(a, "no target loads {s}, so it checked nothing", .{named}));
        return .{ .read = 0, .refused = r.findings.items };
    }
    // An engine label that the library is not built from is a stale one: no
    // loader would ever be found to link it.
    for (g.nodes.items) |e| if (e.engine) {
        var built = false;
        for (g.nodes.items, 0..) |n, i| {
            if (n.library and try reaches(&g, i, e.label)) built = true;
        }
        if (!built) try r.findings.append(a, try std.fmt.allocPrint(a, "{s} is named as the engine, but {s} is not built from it", .{ e.label, named }));
    };
    for (r.used.keys(), r.used.values()) |row, used| {
        if (!used) try r.findings.append(a, try std.fmt.allocPrint(a, "the allowlist row `{s}` names nothing the check finds: delete it", .{row}));
    }
    return .{ .read = loaders, .allowed = r.allowed, .refused = r.findings.items };
}

fn reaches(g: *const Graph, from: usize, label: []const u8) !bool {
    const seen = try g.a.alloc(bool, g.nodes.items.len);
    @memset(seen, false);
    var todo = std.ArrayList(usize).empty;
    try todo.append(g.a, from);
    while (todo.pop()) |n| {
        if (std.mem.eql(u8, g.nodes.items[n].label, label)) return true;
        for (g.nodes.items[n].edges.items) |e| if (!seen[e.to]) {
            seen[e.to] = true;
            try todo.append(g.a, e.to);
        };
    }
    return false;
}

/// libkomira_no_cycle: no target a library is built from depends on it.
pub fn noCycle(a: Allocator, facts: []const u8) !Outcome {
    var refused = std.ArrayList([]const u8).empty;
    const g = try read(a, facts, &refused);
    var below: usize = 0;
    var libraries: usize = 0;
    for (g.nodes.items, 0..) |l, root| {
        if (!l.library) continue;
        libraries += 1;
        const prev = try a.alloc(?usize, g.nodes.items.len);
        @memset(prev, null);
        var todo = std.ArrayList(usize).empty;
        try todo.append(a, root);
        var i: usize = 0;
        while (i < todo.items.len) : (i += 1) {
            const from = todo.items[i];
            for (g.nodes.items[from].edges.items) |e| {
                if (e.to == root) {
                    try refused.append(a, try std.fmt.allocPrint(a, "{s} depends on {s}, which is built from it: {s} -> {s}", .{ g.nodes.items[from].label, l.label, try g.spell(root, from, prev), l.label }));
                } else if (prev[e.to] == null) {
                    prev[e.to] = from;
                    try todo.append(a, e.to);
                }
            }
        }
        if (todo.items.len == 1) try refused.append(a, try std.fmt.allocPrint(a, "{s} depends on nothing, so it checked nothing", .{l.label}));
        below += todo.items.len - 1;
    }
    if (libraries == 0) try refused.append(a, "it names no library, so it checked nothing");
    return .{ .read = below, .refused = refused.items };
}

/// libkomira_forbidden_dep: no label of the check's `forbid` is in the build
/// closure of a library. The closure follows `deps` and `other` edges, never
/// `test_deps`, so a test of a library may author its plans with a package the
/// library itself may not contain. Each library is searched on its own, and a
/// forbidden label it reaches is one finding with the shortest way to it.
pub fn forbiddenDep(a: Allocator, facts: []const u8) !Outcome {
    var refused = std.ArrayList([]const u8).empty;
    const g = try read(a, facts, &refused);
    var below: usize = 0;
    var libraries: usize = 0;
    var forbidden: usize = 0;
    for (g.nodes.items) |n| if (n.forbid) {
        forbidden += 1;
    };
    for (g.nodes.items, 0..) |l, root| {
        if (!l.library) continue;
        libraries += 1;
        const prev = try a.alloc(?usize, g.nodes.items.len);
        @memset(prev, null);
        var todo = std.ArrayList(usize).empty;
        try todo.append(a, root);
        var i: usize = 0;
        while (i < todo.items.len) : (i += 1) {
            for (g.nodes.items[todo.items[i]].edges.items) |e| {
                if (e.attr == .test_deps or e.to == root or prev[e.to] != null) continue;
                prev[e.to] = todo.items[i];
                try todo.append(a, e.to);
            }
        }
        if (todo.items.len == 1) try refused.append(a, try std.fmt.allocPrint(a, "{s} depends on nothing, so it checked nothing", .{l.label}));
        below += todo.items.len - 1;
        for (todo.items[1..]) |at| {
            if (!g.nodes.items[at].forbid) continue;
            try refused.append(a, try std.fmt.allocPrint(a, "{s} depends on {s}, which it may not: {s}", .{ l.label, g.nodes.items[at].label, try g.spell(root, at, prev) }));
        }
    }
    if (libraries == 0) try refused.append(a, "it names no library, so it checked nothing");
    if (forbidden == 0) try refused.append(a, "it names no forbidden label, so it checked nothing");
    return .{ .read = below, .refused = refused.items };
}

// ---- cases ---------------------------------------------------------------------

const t = std.testing;

const Case = struct {
    arena: std.heap.ArenaAllocator,
    texts: std.StringHashMap([]const u8),

    fn init() Case {
        return .{ .arena = std.heap.ArenaAllocator.init(t.allocator), .texts = undefined };
    }

    /// The refusals of `facts` over the files `files` (path, text), by exact equality.
    fn engine(c: *Case, facts: []const u8, files: []const [2][]const u8, want: []const []const u8) !Outcome {
        const a = c.arena.allocator();
        c.texts = std.StringHashMap([]const u8).init(a);
        for (files) |f| try c.texts.put(f[0], f[1]);
        const o = try engineFree(a, facts, &c.texts);
        try same(want, o.refused);
        return o;
    }
};

fn same(want: []const []const u8, got: []const []const u8) !void {
    for (want, 0..) |w, i| try t.expectEqualStrings(w, if (i < got.len) got[i] else "(no refusal)");
    try t.expectEqual(want.len, got.len);
}

// so:lib is built from x:engine; x:mid links the engine; p:p loads so:lib.
const BASE =
    "library\tso:lib\nengine\tx:engine\nlib\tx:engine\tengine\nlib\tx:mid\tmid\nlib\tx:light\tlight\n" ++
    "edge\tso:lib\tother\tx:engine\nedge\tx:mid\tdeps\tx:engine\nedge\tx:mid\ttest_deps\tx:light\n" ++
    "loader\tp:p\nlib\tp:p\tp\nedge\tp:p\tother\tso:lib\n";
const HEAVY = "from engine.run import run\n";
const LIGHT = "from light import x\n# import engine\nfrom .engine import y\nfrom enginex import z\n";

test "a loader that links light packages only holds, and the way through the library is not counted" {
    var c = Case.init();
    defer c.arena.deinit();
    const o = try c.engine(BASE ++ "edge\tp:p\tdeps\tx:light\ntest\tp:p\ta.mojo\n", &.{.{ "a.mojo", HEAVY }}, &.{});
    try t.expectEqual(@as(usize, 1), o.read);
}

test "the engine in deps, direct or below a package: every test is named, or the loader when it has none" {
    var c = Case.init();
    defer c.arena.deinit();
    _ = try c.engine(BASE ++ "edge\tp:p\tdeps\tx:mid\ntest\tp:p\ta.mojo\ntest\tp:p\tb.mojo\n", &.{}, &.{
        "p:p a.mojo: is compiled against `deps` that link the engine: p:p -> x:mid -> x:engine",
        "p:p b.mojo: is compiled against `deps` that link the engine: p:p -> x:mid -> x:engine",
    });
    _ = try c.engine(BASE ++ "edge\tp:p\tdeps\tx:engine\n", &.{}, &.{"p:p: its `deps` link the engine: p:p -> x:engine"});
}

test "the engine in test_deps: only the test that imports it, by its own name or by a package that links it" {
    var c = Case.init();
    defer c.arena.deinit();
    const facts = BASE ++ "edge\tp:p\ttest_deps\tx:mid\ntest\tp:p\ta.mojo\ntest\tp:p\tb.mojo\ntest\tp:p\tc.mojo\n";
    _ = try c.engine(facts, &.{ .{ "a.mojo", HEAVY }, .{ "b.mojo", LIGHT }, .{ "c.mojo", "def f():\n    import light.a as b, mid\n" } }, &.{
        "p:p a.mojo: imports `engine` from `test_deps`, which links the engine: p:p -> x:mid -> x:engine",
        "p:p c.mojo: imports `mid` from `test_deps`, which links the engine: p:p -> x:mid -> x:engine",
    });
}

test "a test_deps entry that links the engine and that no test imports is named with its loader" {
    var c = Case.init();
    defer c.arena.deinit();
    _ = try c.engine(BASE ++ "edge\tp:p\ttest_deps\tx:mid\ntest\tp:p\tb.mojo\n", &.{.{ "b.mojo", LIGHT }}, &.{
        "p:p: `test_deps` links the engine and no test imports from it, so delete the entry: p:p -> x:mid -> x:engine",
    });
}

test "a test that imports a package whose own tests link the engine imports none of it" {
    var c = Case.init();
    defer c.arena.deinit();
    _ = try c.engine(BASE ++ "edge\tp:p\ttest_deps\tx:both\nlib\tx:both\tboth\nedge\tx:both\tdeps\tx:mid\nedge\tx:both\tdeps\tx:q\n" ++
        "lib\tx:q\tq\nedge\tx:q\ttest_deps\tx:engine\ntest\tp:p\ta.mojo\ntest\tp:p\tb.mojo\n", &.{ .{ "a.mojo", "from q import x\n" }, .{ "b.mojo", "import both\n" } }, &.{
        "p:p b.mojo: imports `both` from `test_deps`, which links the engine: p:p -> x:both -> x:mid -> x:engine",
    });
}

test "a test with two reasons is named once" {
    var c = Case.init();
    defer c.arena.deinit();
    _ = try c.engine(BASE ++ "edge\tp:p\tdeps\tx:mid\nedge\tp:p\ttest_deps\tx:engine\ntest\tp:p\ta.mojo\n", &.{.{ "a.mojo", HEAVY }}, &.{
        "p:p a.mojo: imports `engine` from `test_deps`, which links the engine: p:p -> x:engine",
    });
}

test "a file a test reads, made by a program that links the engine, is an input that links it" {
    var c = Case.init();
    defer c.arena.deinit();
    _ = try c.engine(BASE ++ "edge\tp:p\tother\tx:data\nedge\tx:data\tother\tx:tool\nedge\tx:tool\tdeps\tx:mid\n", &.{}, &.{
        "p:p: an input that is no package of `deps` or `test_deps` links the engine: p:p -> x:data -> x:tool -> x:mid -> x:engine",
    });
}

test "what a dependency's own tests link is not what its dependents link" {
    var c = Case.init();
    defer c.arena.deinit();
    _ = try c.engine(BASE ++ "edge\tp:p\tdeps\tx:q\nlib\tx:q\tq\nedge\tx:q\ttest_deps\tx:engine\nedge\tx:q\tother\tx:mid\n", &.{}, &.{});
}

test "the allowlist: a row takes its finding, a row with none is refused, and so is a malformed or unsorted one" {
    var c = Case.init();
    defer c.arena.deinit();
    const facts = BASE ++ "edge\tp:p\ttest_deps\tx:mid\ntest\tp:p\ta.mojo\nallow\tl.tsv\nscan\tl.tsv\n";
    const a_mojo = [2][]const u8{ "a.mojo", HEAVY };
    const o = try c.engine(facts, &.{ a_mojo, .{ "l.tsv", "# why\n\np:p\ta.mojo\tthe oracle\n" } }, &.{});
    try t.expectEqual(@as(usize, 1), o.allowed);
    _ = try c.engine(facts, &.{ a_mojo, .{ "l.tsv", "p:p\ta.mojo\tthe oracle\np:p\tb.mojo\tgone\n" } }, &.{
        "the allowlist row `p:p b.mojo` names nothing the check finds: delete it",
    });
    _ = try c.engine(facts, &.{ a_mojo, .{ "l.tsv", "p:p\ta.mojo\t \n" } }, &.{
        "l.tsv: the row `p:p\ta.mojo\t ` is not `<label> TAB <test path> TAB <reason>`",
        "p:p a.mojo: imports `engine` from `test_deps`, which links the engine: p:p -> x:mid -> x:engine",
    });
    _ = try c.engine(facts, &.{ a_mojo, .{ "l.tsv", "p:q\tb.mojo\tx\np:p\ta.mojo\tthe oracle\n" } }, &.{
        "l.tsv: the row of `p:p a.mojo` is not in sorted order",
        "the allowlist row `p:q b.mojo` names nothing the check finds: delete it",
    });
    _ = try c.engine(facts, &.{a_mojo}, &.{
        "the text of the allowlist l.tsv was not given",
        "p:p a.mojo: imports `engine` from `test_deps`, which links the engine: p:p -> x:mid -> x:engine",
    });
}

test "a check that reads nothing is refused: no loader, an engine the library is not built from, a test with no text" {
    var c = Case.init();
    defer c.arena.deinit();
    _ = try c.engine("library\tso:lib\nengine\tx:engine\n", &.{}, &.{"no target loads so:lib, so it checked nothing"});
    _ = try c.engine(BASE ++ "engine\tx:renamed\n", &.{}, &.{"x:renamed is named as the engine, but so:lib is not built from it"});
    _ = try c.engine(BASE ++ "edge\tp:p\ttest_deps\tx:engine\ntest\tp:p\ta.mojo\n", &.{}, &.{
        "p:p: the text of its test a.mojo was not given",
        "p:p: `test_deps` links the engine and no test imports from it, so delete the entry: p:p -> x:engine",
    });
}

test "a fact of another shape is refused, never skipped" {
    var c = Case.init();
    defer c.arena.deinit();
    for ([_][]const u8{ "edge\tp:p\tdeps", "edge\tp:p\tsrcs\tx:mid", "loader\t", "loader", "lib\tx:y", "node\tx:y", "edge\tp:p\tdeps\tx:mid\tz" }) |line| {
        const facts = try std.fmt.allocPrint(c.arena.allocator(), "{s}{s}\n", .{ BASE, line });
        const want = try std.fmt.allocPrint(c.arena.allocator(), "malformed fact `{s}`", .{line});
        _ = try c.engine(facts, &.{}, &.{want});
    }
}

test "no_cycle: a target below the library that depends on it is named with the way round, others are not" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ok = "library\tso:lib\nedge\tso:lib\tother\tx:so\nedge\tx:so\tother\tx:helper\nedge\tp:p\tother\tso:lib\n";
    const held = try noCycle(a, ok);
    try same(&.{}, held.refused);
    try t.expectEqual(@as(usize, 2), held.read);
    try same(&.{"x:helper depends on so:lib, which is built from it: so:lib -> x:so -> x:helper -> so:lib"}, (try noCycle(a, ok ++ "edge\tx:helper\tother\tso:lib\n")).refused);
    // Two links of one library, each built from what loads one of them.
    try same(
        &.{"x:helper depends on so:v3, which is built from it: so:v3 -> x:so -> x:helper -> so:v3"},
        (try noCycle(a, ok ++ "library\tso:v3\nedge\tso:v3\tother\tx:so\nedge\tx:helper\tother\tso:v3\n")).refused,
    );
}

test "no_cycle: a library with no dependency, and a check with no library, checked nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try same(&.{"so:lib depends on nothing, so it checked nothing"}, (try noCycle(arena.allocator(), "library\tso:lib\n")).refused);
    try same(&.{"it names no library, so it checked nothing"}, (try noCycle(arena.allocator(), "edge\ta\tother\tb\n")).refused);
}

// so:lib -> x:so -> x:helper; x:sql is forbidden.
const CLOSED = "library\tso:lib\nforbid\tx:sql\nedge\tso:lib\tdeps\tx:so\nedge\tx:so\tother\tx:helper\n";

test "forbidden_dep: a closure with no forbidden label holds, and a test_deps edge to one is not followed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const held = try forbiddenDep(a, CLOSED);
    try same(&.{}, held.refused);
    try t.expectEqual(@as(usize, 2), held.read);
    try same(&.{}, (try forbiddenDep(a, CLOSED ++ "edge\tso:lib\ttest_deps\tx:sql\nedge\tx:so\ttest_deps\tx:sql\nedge\tx:sql\tdeps\tx:so\n")).refused);
    // One node that reaches the label by `test_deps` and by `deps`: the `deps` edge is the finding.
    try same(
        &.{"so:lib depends on x:sql, which it may not: so:lib -> x:so -> x:helper -> x:sql"},
        (try forbiddenDep(a, CLOSED ++ "edge\tx:helper\ttest_deps\tx:sql\nedge\tx:helper\tdeps\tx:sql\n")).refused,
    );
}

test "forbidden_dep: a direct dependency and a transitive one each give the exact way" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try same(
        &.{"so:lib depends on x:sql, which it may not: so:lib -> x:sql"},
        (try forbiddenDep(a, CLOSED ++ "edge\tso:lib\tdeps\tx:sql\n")).refused,
    );
    try same(
        &.{"so:lib depends on x:sql, which it may not: so:lib -> x:so -> x:helper -> x:sql"},
        (try forbiddenDep(a, CLOSED ++ "edge\tx:helper\tother\tx:sql\n")).refused,
    );
    // The shortest way, when two lead there.
    try same(
        &.{"so:lib depends on x:sql, which it may not: so:lib -> x:so -> x:sql"},
        (try forbiddenDep(a, CLOSED ++ "edge\tx:helper\tdeps\tx:sql\nedge\tx:so\tdeps\tx:sql\n")).refused,
    );
}

test "forbidden_dep: each library and each forbidden label it reaches is a finding of its own, nearest first" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try same(&.{
        "so:lib depends on x:catalog, which it may not: so:lib -> x:so -> x:catalog",
        "so:lib depends on x:sql, which it may not: so:lib -> x:so -> x:helper -> x:sql",
        "so:v3 depends on x:catalog, which it may not: so:v3 -> x:so -> x:catalog",
        "so:v3 depends on x:sql, which it may not: so:v3 -> x:so -> x:helper -> x:sql",
    }, (try forbiddenDep(a, CLOSED ++ "library\tso:v3\nforbid\tx:catalog\nedge\tso:v3\tother\tx:so\n" ++
        "edge\tx:helper\tdeps\tx:sql\nedge\tx:so\tdeps\tx:catalog\n")).refused);
}

test "forbidden_dep: a cycle below the library does not loop, and a library is not a finding of itself" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try same(&.{}, (try forbiddenDep(a, CLOSED ++ "edge\tx:helper\tdeps\tx:so\nedge\tx:helper\tother\tso:lib\n")).refused);
}

test "forbidden_dep: no library, no forbidden label and a library with no dependency checked nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try same(&.{"it names no library, so it checked nothing"}, (try forbiddenDep(a, "forbid\tx:sql\nedge\tso:lib\tdeps\tx:so\n")).refused);
    try same(&.{"it names no forbidden label, so it checked nothing"}, (try forbiddenDep(a, "library\tso:lib\nedge\tso:lib\tdeps\tx:so\n")).refused);
    try same(&.{"so:lib depends on nothing, so it checked nothing"}, (try forbiddenDep(a, "library\tso:lib\nforbid\tx:sql\n")).refused);
    // A library whose only edges are test_deps ones depends on nothing the check follows.
    try same(&.{"so:lib depends on nothing, so it checked nothing"}, (try forbiddenDep(a, "library\tso:lib\nforbid\tx:sql\nedge\tso:lib\ttest_deps\tx:sql\n")).refused);
    try same(&.{"malformed fact `forbid`"}, (try forbiddenDep(a, CLOSED ++ "forbid\n")).refused);
}
