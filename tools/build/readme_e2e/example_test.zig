//! Unit tests of the steps that follow `prepare` (example.zig) and of the words `prepare` leaves for them
//! (verify.zig, `relocatable`): `join`'s verdict over the markers it is given, and what `example` and
//! `scenario` refuse before they compile anything. The compile and the run themselves are the scenarios'
//! (scenario.zig), over the stand-ins of fake.zig.

const std = @import("std");
const t = std.testing;
const cli = @import("cli.zig");
const verify = @import("verify.zig");

const Run = struct { code: u8, out: []const u8 };

fn run(a: std.mem.Allocator, args: []const []const u8) !Run {
    var out: std.ArrayList(u8) = .empty;
    const code = try cli.execute(a, args, &out);
    return .{ .code = code, .out = out.items };
}

/// A scratch directory and its absolute path, for files the commands read and write.
const Scratch = struct {
    tmp: std.testing.TmpDir,
    root: []const u8,
    a: std.mem.Allocator,

    fn init(a: std.mem.Allocator) !Scratch {
        const tmp = std.testing.tmpDir(.{});
        return .{ .tmp = tmp, .root = try tmp.dir.realpathAlloc(a, "."), .a = a };
    }

    fn deinit(self: *Scratch) void {
        self.tmp.cleanup();
    }

    fn path(self: Scratch, rel: []const u8) ![]const u8 {
        return std.fs.path.join(self.a, &.{ self.root, rel });
    }

    fn put(self: Scratch, rel: []const u8, bytes: []const u8) ![]const u8 {
        if (std.fs.path.dirname(rel)) |d| try self.tmp.dir.makePath(d);
        try self.tmp.dir.writeFile(.{ .sub_path = rel, .data = bytes });
        return self.path(rel);
    }

    fn exists(self: Scratch, rel: []const u8) bool {
        self.tmp.dir.access(rel, .{}) catch return false;
        return true;
    }
};

// ---- relocatable and rebased ------------------------------------------------

test "relocatable writes the prefix as @prefix@ wherever a word holds it, one word per line, and rebased puts another prefix back" {
    var ar = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const words = [_][]const u8{ "-L/build/a/prefix/lib", "-lgood", "-Xlinker", "/build/a/prefix/lib/mojo/libx.a", "--lib-dir", "/build/a/prefix/lib", "-rpath" };
    const text = try verify.relocatable(a, &words, "/build/a/prefix");
    try t.expectEqualStrings("-L@prefix@/lib\n-lgood\n-Xlinker\n@prefix@/lib/mojo/libx.a\n--lib-dir\n@prefix@/lib\n-rpath\n", text);
    const back = try verify.rebased(a, text, "/elsewhere/b/prefix");
    const want = [_][]const u8{ "-L/elsewhere/b/prefix/lib", "-lgood", "-Xlinker", "/elsewhere/b/prefix/lib/mojo/libx.a", "--lib-dir", "/elsewhere/b/prefix/lib", "-rpath" };
    try t.expectEqual(want.len, back.len);
    for (want, back) |w, b| try t.expectEqualStrings(w, b);
}

test "no words are an empty file, and an empty file is no words" {
    var ar = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqualStrings("", try verify.relocatable(a, &.{}, "/p"));
    try t.expectEqual(@as(usize, 0), (try verify.rebased(a, "", "/p")).len);
}

test "an empty word is kept through relocatable and rebased" {
    var ar = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const text = try verify.relocatable(a, &.{ "-a", "", "/p/lib" }, "/p");
    try t.expectEqualStrings("-a\n\n@prefix@/lib\n", text);
    const back = try verify.rebased(a, text, "/q");
    try t.expectEqual(@as(usize, 3), back.len);
    try t.expectEqualStrings("-a", back[0]);
    try t.expectEqualStrings("", back[1]);
    try t.expectEqualStrings("/q/lib", back[2]);
}

// ---- join ---------------------------------------------------------------------

const pass_7 = "example README.md:7: compiled and passed\n";
const pass_12 = "example README.md:12: compiled and passed\n";
const pass_hello = "scenario hello: compiled, ran, and printed the expected 6 byte(s)\n";

/// `join` of example/good 1.2.3 over the list `list` with `extra` (its `--example` and `--scenario`
/// flags), the marker at `out.marker`.
fn join(s: Scratch, list: []const u8, extra: []const []const u8) !Run {
    const examples = try s.put("examples.list", list);
    const head = [_][]const u8{ "join", "--package", "example/good", "--version", "1.2.3", "--examples", examples, "--marker", try s.path("out.marker") };
    return run(s.a, try std.mem.concat(s.a, []const u8, &.{ &head, extra }));
}

test "join passes when each example of the list and each scenario passed, and writes the verdict to the marker" {
    var ar = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer ar.deinit();
    var s = try Scratch.init(ar.allocator());
    defer s.deinit();
    const r = try join(s, "7\n12\n", &.{ "--scenario", "hello", try s.put("h", pass_hello), "--example", "12", try s.put("b", pass_12), "--example", "7", try s.put("a", pass_7) });
    const verdict = "PASS example/good 1.2.3: 2 README example(s) compiled and ran against the installed package, and 1 scenario(s) printed what was expected\n";
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings(verdict, r.out);
    try t.expectEqualStrings(verdict, try s.tmp.dir.readFileAlloc(s.a, "out.marker", 1 << 10));
}

test "join with no scenario says only the examples" {
    var ar = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer ar.deinit();
    var s = try Scratch.init(ar.allocator());
    defer s.deinit();
    const r = try join(s, "7\n", &.{ "--example", "7", try s.put("a", pass_7) });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings("PASS example/good 1.2.3: 1 README example(s) compiled and ran against the installed package\n", r.out);
}

/// The step fails with exactly `want` and writes no marker.
fn expectFails(s: Scratch, r: Run, want: []const u8) !void {
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings(want, r.out);
    try t.expect(!s.exists("out.marker"));
}

test "join fails naming an example of the list that has no marker" {
    var ar = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer ar.deinit();
    var s = try Scratch.init(ar.allocator());
    defer s.deinit();
    const r = try join(s, "7\n12\n", &.{ "--example", "7", try s.put("a", pass_7) });
    try expectFails(s, r, "FAIL join: example/good: README.md:12 has no marker: the example was not compiled and run\n");
}

test "join fails naming an example whose marker is not the one of that example passing" {
    var ar = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer ar.deinit();
    var s = try Scratch.init(ar.allocator());
    defer s.deinit();
    const swapped = try s.put("a", pass_12);
    const r = try join(s, "7\n", &.{ "--example", "7", swapped });
    try expectFails(s, r, try std.fmt.allocPrint(s.a, "FAIL join: example/good: the marker {s} of README.md:7 says `example README.md:12: compiled and passed`, not that the example passed\n", .{swapped}));
}

test "join fails naming a marker for a line the list does not hold" {
    var ar = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer ar.deinit();
    var s = try Scratch.init(ar.allocator());
    defer s.deinit();
    const stray = try s.put("b", pass_12);
    const r = try join(s, "7\n", &.{ "--example", "7", try s.put("a", pass_7), "--example", "12", stray });
    try expectFails(s, r, try std.fmt.allocPrint(s.a, "FAIL join: example/good: the marker {s} is for README.md:12, which is not an example of the README\n", .{stray}));
}

test "join fails naming a scenario whose marker is not the one of that scenario passing" {
    var ar = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer ar.deinit();
    var s = try Scratch.init(ar.allocator());
    defer s.deinit();
    const other = try s.put("h", "scenario other: compiled, ran, and printed the expected 6 byte(s)\n");
    const r = try join(s, "7\n", &.{ "--example", "7", try s.put("a", pass_7), "--scenario", "hello", other });
    try expectFails(s, r, try std.fmt.allocPrint(s.a, "FAIL join: example/good: the marker {s} of scenario hello says `scenario other: compiled, ran, and printed the expected 6 byte(s)`, not that the scenario passed\n", .{other}));
}

test "join fails naming a marker it cannot read" {
    var ar = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer ar.deinit();
    var s = try Scratch.init(ar.allocator());
    defer s.deinit();
    const gone = try s.path("gone");
    const r = try join(s, "7\n", &.{ "--example", "7", gone });
    try expectFails(s, r, try std.fmt.allocPrint(s.a, "FAIL join: example/good: cannot read the marker {s} of README.md:7: FileNotFound\n", .{gone}));
}

test "join of a list with no example fails as prepare does, and a list it cannot read fails naming it" {
    var ar = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer ar.deinit();
    var s = try Scratch.init(ar.allocator());
    defer s.deinit();
    try expectFails(s, try join(s, "\n \n", &.{}), "FAIL readme: example/good: the README holds no ```mojo example, so nothing would be compiled or run\n");
    const gone = try s.path("no.list");
    const r = try run(s.a, &.{ "join", "--package", "example/good", "--version", "1.2.3", "--examples", gone, "--marker", try s.path("out.marker") });
    try expectFails(s, r, try std.fmt.allocPrint(s.a, "FAIL join: example/good: cannot read the list of examples {s}: FileNotFound\n", .{gone}));
}

test "a step that passed and cannot write its marker exits 2 naming it" {
    var ar = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer ar.deinit();
    var s = try Scratch.init(ar.allocator());
    defer s.deinit();
    const marker = try s.path("no/such/dir/out.marker");
    const r = try run(s.a, &.{ "join", "--package", "example/good", "--version", "1.2.3", "--examples", try s.put("examples.list", "7\n"), "--marker", marker, "--example", "7", try s.put("a", pass_7) });
    try t.expectEqual(@as(u8, 2), r.code);
    try t.expect(std.mem.indexOf(u8, r.out, try std.fmt.allocPrint(s.a, "readme_e2e: cannot write {s}: FileNotFound\n", .{marker})) != null);
}

// ---- example and scenario over a prepared directory that lacks its files -------

/// The words of `example` (or of `scenario`, with `scenario`) over `prepared`, with command files that
/// hold a word, so the step reaches the prepared directory.
fn step(s: Scratch, scenario: bool, prepared: []const u8) !Run {
    const cmd = try s.put("cmd", "unused\n");
    var args: std.ArrayList([]const u8) = .empty;
    if (scenario) {
        try args.appendSlice(s.a, &.{ "scenario", "--package", "example/good", "--name", "hello", "--program", try s.put("p.mojo", ""), "--expected", try s.put("p.out", "") });
    } else {
        try args.appendSlice(s.a, &.{ "example", "--package", "example/good", "--line", "7", "--readme-tool", cmd });
    }
    try args.appendSlice(s.a, &.{ "--prepared", prepared, "--work", try s.path("work"), "--marker", try s.path("out.marker"), "--compile", cmd, "--run", cmd });
    return run(s.a, args.items);
}

test "example and scenario fail at their own phase when the prepared directory holds no prefix" {
    var ar = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer ar.deinit();
    var s = try Scratch.init(ar.allocator());
    defer s.deinit();
    try s.tmp.dir.makePath("prepared");
    const prepared = try s.path("prepared");
    try expectFails(s, try step(s, false, prepared), try std.fmt.allocPrint(s.a, "FAIL compile: example/good: the prepared directory {s} holds no prefix: FileNotFound\n", .{prepared}));
    try expectFails(s, try step(s, true, prepared), try std.fmt.allocPrint(s.a, "FAIL scenario: example/good: the prepared directory {s} holds no prefix: FileNotFound\n", .{prepared}));
}

test "example and scenario fail naming the words file the prepared directory lacks" {
    var ar = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer ar.deinit();
    var s = try Scratch.init(ar.allocator());
    defer s.deinit();
    try s.tmp.dir.makePath("prepared/prefix");
    const prepared = try s.path("prepared");
    try expectFails(s, try step(s, false, prepared), try std.fmt.allocPrint(s.a, "FAIL compile: example/good: the prepared directory {s} holds no link.args: FileNotFound\n", .{prepared}));
    _ = try s.put("prepared/link.args", "");
    try expectFails(s, try step(s, true, prepared), try std.fmt.allocPrint(s.a, "FAIL scenario: example/good: the prepared directory {s} holds no run.args: FileNotFound\n", .{prepared}));
}

// ---- the command lines of the steps -----------------------------------------------

fn expectUsage(args: []const []const u8, want: []const u8) !void {
    var ar = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer ar.deinit();
    const r = try run(ar.allocator(), args);
    try t.expectEqual(@as(u8, 2), r.code);
    const first = std.mem.sliceTo(r.out, '\n');
    try t.expectEqualStrings(want, first);
    try t.expect(std.mem.indexOf(u8, r.out, "usage: readme_e2e prepare") != null);
}

test "a step's command line that is not one is refused with exit 2, the reason and the usage" {
    const ex = [_][]const u8{ "example", "--package", "p", "--prepared", "d", "--work", "w", "--marker", "m", "--readme-tool", "r", "--compile", "c", "--run", "x" };
    try expectUsage(&(ex ++ [_][]const u8{ "--line", "7a" }), "readme_e2e: --line '7a' is not a README line number");
    try expectUsage(&ex, "readme_e2e: --line is required");
    try expectUsage(&(ex ++ [_][]const u8{ "--line", "7", "--line", "8" }), "readme_e2e: --line is given twice");
    try expectUsage(&.{ "example", "--line" }, "readme_e2e: --line takes a value");
    const sc = [_][]const u8{ "scenario", "--package", "p", "--prepared", "d", "--program", "f", "--expected", "e", "--work", "w", "--marker", "m", "--compile", "c", "--run", "x" };
    try expectUsage(&(sc ++ [_][]const u8{ "--name", "a-b" }), "readme_e2e: --name 'a-b' is not letters, digits and underscores");
    try expectUsage(&(sc ++ [_][]const u8{ "--name", "" }), "readme_e2e: --name is required");
    const jn = [_][]const u8{ "join", "--package", "p", "--version", "v", "--examples", "l", "--marker", "m" };
    try expectUsage(&(jn ++ [_][]const u8{ "--example", "7" }), "readme_e2e: --example takes two values");
    try expectUsage(&(jn ++ [_][]const u8{ "--scenario", "a" }), "readme_e2e: --scenario takes two values");
    try expectUsage(&(jn ++ [_][]const u8{ "--example", "x", "f" }), "readme_e2e: --example 'x' is not a README line number");
    try expectUsage(&(jn ++ [_][]const u8{ "--example", "7", "" }), "readme_e2e: --example 7 names an empty file");
    try expectUsage(&(jn ++ [_][]const u8{ "--example", "7", "f", "--example", "7", "g" }), "readme_e2e: --example 7 is given twice");
    try expectUsage(&(jn ++ [_][]const u8{ "--scenario", "a-b", "f" }), "readme_e2e: --scenario name 'a-b' is not letters, digits and underscores");
    try expectUsage(&(jn ++ [_][]const u8{ "--scenario", "a", "f", "--scenario", "a", "g" }), "readme_e2e: --scenario a is given twice");
    try expectUsage(&.{ "join", "--package", "p", "--version", "v", "--examples", "l" }, "readme_e2e: --marker is required");
    try expectUsage(&.{ "join", "--wat", "x" }, "readme_e2e: unknown argument --wat");
}

test "a step whose command file cannot be read, or holds no word, is refused with exit 2" {
    var ar = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer ar.deinit();
    var s = try Scratch.init(ar.allocator());
    defer s.deinit();
    const empty = try s.put("empty", "\n\n");
    const one = try s.put("one", "word\n");
    const gone = try s.path("gone");
    const base = [_][]const u8{ "example", "--package", "p", "--prepared", "d", "--line", "7", "--work", "w", "--marker", "m", "--readme-tool", one, "--run", one, "--compile" };
    try expectUsage(try std.mem.concat(s.a, []const u8, &.{ &base, &.{gone} }), "readme_e2e: cannot read --compile: FileNotFound");
    try expectUsage(try std.mem.concat(s.a, []const u8, &.{ &base, &.{empty} }), "readme_e2e: a command file holds no word");
    try expectUsage(&.{ "prepare", "--package", "p", "--version", "v", "--mojo", "m", "--staged", "s", "--work", "w", "--examples", "e", "--mopm", gone, "--readme-tool", one }, "readme_e2e: cannot read --mopm: FileNotFound");
}
