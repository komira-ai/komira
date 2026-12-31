//! The cases of //src/sdk_exec:sdk_exec_closure_test, a `zig_test` run as a build action.
//!
//! A library's `deps` list its full closure (rule M11), so sdk_exec's BUCK `deps` are every Mojo
//! library the package builds on, directly or through another. The facts come from
//! `mojo_closure_facts` (closure_facts.bzl): sdk_exec's `deps` and the closure the build computes of
//! them, by import name. What it refuses, each with a message naming the library and the fix:
//!  - a library of the closure that is not in `deps`: a dependency dropped from the list while
//!    another one still brings it in. (A library that no dependency brings in is not in the
//!    closure, so its import fails to compile instead; a library in `deps` is always in their
//!    closure, so an entry nothing imports is not seen.)
//!  - a library in `deps` that is not in the closure, which the build never computes: the facts are
//!    then wrong;
//!  - facts that do not parse: a line that is not `<kind>\t<name>`, a kind other than `library`,
//!    `deps` and `closure`, an empty name, no `library` line or two, a name listed twice under one
//!    kind.
//! The cases take the real facts and change one thing each, or take small texts, and expect the
//! exact message.

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;

const FACTS = "closure_facts.txt";

const Facts = struct {
    library: []const u8,
    deps: []const []const u8,
    closure: []const []const u8,
};

const Parsed = union(enum) { ok: Facts, refused: []const u8 };

fn contains(list: []const []const u8, name: []const u8) bool {
    for (list) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

/// The facts of `text`, or why they do not parse.
fn parse(ar: Allocator, text: []const u8) !Parsed {
    var library: ?[]const u8 = null;
    var deps = std.ArrayList([]const u8){};
    var closure = std.ArrayList([]const u8){};
    var it = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (it.next()) |line| {
        n += 1;
        if (line.len == 0) continue;
        const tab = std.mem.indexOfScalar(u8, line, '\t') orelse
            return .{ .refused = try std.fmt.allocPrint(ar, "{s}:{d}: a fact is `<kind>\\t<name>`, this line has no tab", .{ FACTS, n }) };
        const kind = line[0..tab];
        const name = line[tab + 1 ..];
        if (name.len == 0 or std.mem.indexOfScalar(u8, name, '\t') != null)
            return .{ .refused = try std.fmt.allocPrint(ar, "{s}:{d}: the name of a `{s}` fact is one non-empty word", .{ FACTS, n, kind }) };
        if (std.mem.eql(u8, kind, "library")) {
            if (library != null) return .{ .refused = try std.fmt.allocPrint(ar, "{s}:{d}: a second `library` line; the facts are of one library", .{ FACTS, n }) };
            library = name;
        } else if (std.mem.eql(u8, kind, "deps") or std.mem.eql(u8, kind, "closure")) {
            const list = if (kind[0] == 'd') &deps else &closure;
            if (contains(list.items, name)) return .{ .refused = try std.fmt.allocPrint(ar, "{s}:{d}: `{s}` is listed twice under `{s}`", .{ FACTS, n, name, kind }) };
            try list.append(ar, name);
        } else {
            return .{ .refused = try std.fmt.allocPrint(ar, "{s}:{d}: `{s}` is no kind of fact (library, deps, closure)", .{ FACTS, n, kind }) };
        }
    }
    const lib = library orelse return .{ .refused = try std.fmt.allocPrint(ar, "{s}: no `library` line names the library", .{FACTS}) };
    return .{ .ok = .{ .library = lib, .deps = try deps.toOwnedSlice(ar), .closure = try closure.toOwnedSlice(ar) } };
}

/// Null when the library's `deps` are exactly the closure of its deps; otherwise every difference,
/// one per line, the missing libraries first, each list in the order of the facts.
fn check(ar: Allocator, text: []const u8) !?[]const u8 {
    const f = switch (try parse(ar, text)) {
        .ok => |f| f,
        .refused => |why| return why,
    };
    var out = std.ArrayList([]const u8){};
    for (f.closure) |name| if (!contains(f.deps, name)) try out.append(ar, try std.fmt.allocPrint(
        ar,
        "{s}: `{s}` is in the closure of its deps and is not one of them: add its library to the deps of {s} (a library's deps list its full closure)",
        .{ f.library, name, f.library },
    ));
    for (f.deps) |name| if (!contains(f.closure, name)) try out.append(ar, try std.fmt.allocPrint(
        ar,
        "{s}: `{s}` is in its deps and not in the closure the build computed of them: {s} is wrong",
        .{ f.library, name, FACTS },
    ));
    if (out.items.len == 0) return null;
    return try std.mem.join(ar, "\n", out.items);
}

// ---- the cases ----------------------------------------------------------------

fn real(ar: Allocator) ![]const u8 {
    const work = try std.process.getEnvVarOwned(ar, "KOMIRA_TEST_WORK");
    return std.fs.cwd().readFileAlloc(ar, try std.fs.path.join(ar, &.{ work, FACTS }), 1 << 20);
}

fn expectRefusal(ar: Allocator, text: []const u8, want: []const u8) !void {
    const got = (try check(ar, text)) orelse {
        std.debug.print("accepted; wanted the refusal: {s}\n", .{want});
        return error.Accepted;
    };
    try t.expectEqualStrings(want, got);
}

/// `s` with its one occurrence of `from` replaced by `to`; fails the case when `from` is not there once.
fn edit(ar: Allocator, s: []const u8, from: []const u8, to: []const u8) ![]const u8 {
    try t.expectEqual(@as(usize, 1), std.mem.count(u8, s, from));
    return std.mem.replaceOwned(u8, ar, s, from, to);
}

test "sdk_exec's deps are the closure the build computes of them (the real facts)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try real(ar);
    if (try check(ar, text)) |why| {
        std.debug.print("{s}\n", .{why});
        return error.Refused;
    }
    // The facts are sdk_exec's and not vacuous: its deps reach libraries through each other.
    const f = (try parse(ar, text)).ok;
    try t.expectEqualStrings("sdk_exec", f.library);
    try t.expect(f.deps.len > 1);
    try t.expectEqual(f.deps.len, f.closure.len);
}

test "each library dropped from the real deps is refused, naming it and the fix" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try real(ar);
    const f = (try parse(ar, text)).ok;
    for (f.deps) |name| {
        const dropped = try edit(ar, text, try std.fmt.allocPrint(ar, "deps\t{s}\n", .{name}), "");
        try expectRefusal(ar, dropped, try std.fmt.allocPrint(
            ar,
            "sdk_exec: `{s}` is in the closure of its deps and is not one of them: add its library to the deps of sdk_exec (a library's deps list its full closure)",
            .{name},
        ));
    }
}

test "every library missing from deps is named, in the closure's order" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    try expectRefusal(ar, "library\tlib\ndeps\tb\nclosure\ta\nclosure\tb\nclosure\tc\n",
        \\lib: `a` is in the closure of its deps and is not one of them: add its library to the deps of lib (a library's deps list its full closure)
        \\lib: `c` is in the closure of its deps and is not one of them: add its library to the deps of lib (a library's deps list its full closure)
    );
    // A library with no deps at all, whose closure is not empty.
    try expectRefusal(ar, "library\tlib\nclosure\ta\n", "lib: `a` is in the closure of its deps and is not one of them: add its library to the deps of lib (a library's deps list its full closure)");
}

test "a library in deps that the closure lacks is refused: the facts are wrong" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    try expectRefusal(ar, "library\tlib\ndeps\ta\ndeps\tb\nclosure\ta\n", "lib: `b` is in its deps and not in the closure the build computed of them: closure_facts.txt is wrong");
    // Both directions at once: the missing library first.
    try expectRefusal(ar, "library\tlib\ndeps\tb\nclosure\ta\n",
        \\lib: `a` is in the closure of its deps and is not one of them: add its library to the deps of lib (a library's deps list its full closure)
        \\lib: `b` is in its deps and not in the closure the build computed of them: closure_facts.txt is wrong
    );
}

test "deps equal to their closure are accepted, in any order and with no deps at all" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    try t.expect((try check(ar, "library\tlib\ndeps\tb\ndeps\ta\nclosure\ta\nclosure\tb\n")) == null);
    try t.expect((try check(ar, "library\tleaf\n")) == null);
}

test "facts that do not parse are refused, naming the line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    try expectRefusal(ar, "library\tlib\ndeps a\n", "closure_facts.txt:2: a fact is `<kind>\\t<name>`, this line has no tab");
    try expectRefusal(ar, "library\tlib\ndeps\t\n", "closure_facts.txt:2: the name of a `deps` fact is one non-empty word");
    try expectRefusal(ar, "library\tlib\nclosure\ta\tb\n", "closure_facts.txt:2: the name of a `closure` fact is one non-empty word");
    try expectRefusal(ar, "library\tlib\nlibrary\tother\n", "closure_facts.txt:2: a second `library` line; the facts are of one library");
    try expectRefusal(ar, "library\tlib\ndeps\ta\ndeps\ta\n", "closure_facts.txt:3: `a` is listed twice under `deps`");
    try expectRefusal(ar, "library\tlib\nclosure\ta\nclosure\ta\n", "closure_facts.txt:3: `a` is listed twice under `closure`");
    try expectRefusal(ar, "library\tlib\ntest_deps\ta\n", "closure_facts.txt:2: `test_deps` is no kind of fact (library, deps, closure)");
    try expectRefusal(ar, "deps\ta\nclosure\ta\n", "closure_facts.txt: no `library` line names the library");
    try expectRefusal(ar, "", "closure_facts.txt: no `library` line names the library");
}

test "the real facts with their library line removed are refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try real(ar);
    try expectRefusal(ar, try edit(ar, text, "library\tsdk_exec\n", ""), "closure_facts.txt: no `library` line names the library");
}
