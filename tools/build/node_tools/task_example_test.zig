//! Unit tests of node_act run-task-example's pure parts: the arguments of the
//! type check and of the run, the file URL, the line of a stack frame, and each
//! verdict with its exact text. The verb's process behaviour is
//! tests//functional/node_act; npm and node run in the targets of
//! //node/docs/tasks.
const std = @import("std");
const T = @import("task_example.zig");
const t = std.testing;

const display = "node/docs/tasks/75-join-value-falls-two-bounds";
const url = "file:///work/project/example.ts";

fn result(did_run: bool, name: []const u8, message: []const u8, code: []const u8, stack: []const u8) T.Result {
    return .{ .ran = did_run, .name = name, .message = message, .code = code, .stack = stack };
}

fn finished() T.Result {
    return result(true, "", "", "", "");
}

fn threwWith(name: []const u8, message: []const u8) T.Result {
    return result(false, name, message, "", "");
}

test "the type check runs tsc strict over the one file, as the design lists" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const argv = try T.tscArgv(arena.allocator(), "/n/bin/node", "/m/node_modules", "example.ts");
    const want = [_][]const u8{
        "/n/bin/node",                          "/m/node_modules/typescript/bin/tsc",
        "--noEmit",                             "--pretty",
        "false",                                "--strict",
        "--target",                             "es2022",
        "--lib",                                "es2023,es2024.string,esnext.disposable",
        "--module",                             "nodenext",
        "--moduleResolution",                   "nodenext",
        "--types",                              "node",
        "--erasableSyntaxOnly",                 "--verbatimModuleSyntax",
        "--skipLibCheck",                       "example.ts",
    };
    try t.expectEqual(want.len, argv.len);
    for (want, argv) |w, g| try t.expectEqualStrings(w, g);
}

test "the run is the pinned node over the wrapper, given the file's URL and the result path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const argv = try T.runArgv(arena.allocator(), "/n/bin/node", url, "/work/result.json");
    try t.expectEqual(@as(usize, 6), argv.len);
    try t.expectEqualStrings("/n/bin/node", argv[0]);
    try t.expectEqualStrings("--input-type=module", argv[1]);
    try t.expectEqualStrings("--eval", argv[2]);
    try t.expectEqualStrings(T.wrapper_source, argv[3]);
    try t.expectEqualStrings(url, argv[4]);
    try t.expectEqualStrings("/work/result.json", argv[5]);
    // The wrapper reads the URL and the path where node puts the first two
    // arguments after the program, and imports the file inside a catch.
    try t.expect(std.mem.indexOf(u8, T.wrapper_source, "const [, url, out] = process.argv;") != null);
    try t.expect(std.mem.indexOf(u8, T.wrapper_source, "await import(url)") != null);
}

test "fileUrl keeps letters, digits and -._~/ and encodes every other byte" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("file:///work/p-1.x_y~z/example.ts", try T.fileUrl(a, "/work/p-1.x_y~z/example.ts"));
    try t.expectEqualStrings("file:///a%20b/c%23d%25e%3Ff/x.ts", try T.fileUrl(a, "/a b/c#d%e?f/x.ts"));
    try t.expectEqualStrings("file:///%C3%A9.ts", try T.fileUrl(a, "/\xc3\xa9.ts"));
}

test "parseResult reads what the wrapper wrote, and refuses anything else" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ok = try T.parseResult(a, "{\"ran\":false,\"name\":\"RangeError\",\"message\":\"m\\nn\",\"code\":\"ERR_X\",\"stack\":\"s\"}");
    try t.expect(!ok.ran);
    try t.expectEqualStrings("RangeError", ok.name);
    try t.expectEqualStrings("m\nn", ok.message);
    try t.expectEqualStrings("ERR_X", ok.code);
    try t.expectEqualStrings("s", ok.stack);
    const done = try T.parseResult(a, "{\"ran\":true,\"name\":\"\",\"message\":\"\",\"code\":\"\",\"stack\":\"\"}");
    try t.expect(done.ran);
    try t.expectError(error.BadResult, T.parseResult(a, ""));
    try t.expectError(error.BadResult, T.parseResult(a, "[]"));
    try t.expectError(error.BadResult, T.parseResult(a, "{\"ran\":true}"));
}

test "firstFrameLine: the first frame in the file, in each form of a frame" {
    const plain =
        \\Error: boom
        \\    at file:///work/project/example.ts:5:9
        \\    at ModuleJob.run (node:internal/modules/esm/module_job:271:25)
    ;
    try t.expectEqual(@as(?u32, 5), T.firstFrameLine(plain, url));
    const asynchronous =
        \\Error: boom
        \\    at async file:///work/project/example.ts:10:16
    ;
    try t.expectEqual(@as(?u32, 10), T.firstFrameLine(asynchronous, url));
    const named =
        \\Error: boom
        \\    at f (file:///work/project/example.ts:3:11)
        \\    at file:///work/project/example.ts:8:1
    ;
    try t.expectEqual(@as(?u32, 3), T.firstFrameLine(named, url));
    const later =
        \\Error: boom
        \\    at helper (file:///work/project/node_modules/pkg/index.js:1:1)
        \\    at file:///work/project/example.ts:12:3
    ;
    try t.expectEqual(@as(?u32, 12), T.firstFrameLine(later, url));
}

test "firstFrameLine: another file, a longer name, a message that names the file, or no frame is no match" {
    try t.expectEqual(@as(?u32, null), T.firstFrameLine("Error: x\n    at file:///work/project/example.tsx:5:9", url));
    try t.expectEqual(@as(?u32, null), T.firstFrameLine("Error: x\n    at file:///work/project/example.ts.map:5:9", url));
    try t.expectEqual(@as(?u32, null), T.firstFrameLine("Error: x\n    at file:///other/work/project/example.ts:5:9", url));
    try t.expectEqual(@as(?u32, null), T.firstFrameLine("Error: x\n    at file:///work/project/example.ts", url));
    try t.expectEqual(@as(?u32, null), T.firstFrameLine("Error: x\n    at file:///work/project/example.ts:5", url));
    try t.expectEqual(@as(?u32, null), T.firstFrameLine("Error: x\n    at file:///work/project/example.ts:5:9x", url));
    try t.expectEqual(@as(?u32, null), T.firstFrameLine("Error: see file:///work/project/example.ts:5:9\n    at g (node:internal/x:1:1)", url));
    try t.expectEqual(@as(?u32, null), T.firstFrameLine("", url));
}

test "typeVerdict: tsc's first line becomes D/<file>:<line>:<col>: <message>, and the whole output is the detail" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const out = "example.ts(7,13): error TS2322: Type 'string' is not assignable to type 'number'.\n" ++
        "example.ts(9,1): error TS2304: Cannot find name 'x'.\n";
    const v = (try T.typeVerdict(a, display, "example.ts", 2, out, "")).?;
    try t.expectEqualStrings(display ++ "/example.ts:7:13: error TS2322: Type 'string' is not assignable to type 'number'.", v.line);
    try t.expectEqualStrings(out, v.detail);
    try t.expectEqual(@as(?T.Verdict, null), try T.typeVerdict(a, display, "example.ts", 0, "", ""));
}

test "typeVerdict: a first line that names no location is named as tsc's, an empty output as tsc's exit" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const no_file = (try T.typeVerdict(a, display, "example.ts", 1, "error TS6053: File 'example.ts' not found.\n", "")).?;
    try t.expectEqualStrings(display ++ "/example.ts: tsc: error TS6053: File 'example.ts' not found.", no_file.line);
    const other_file = (try T.typeVerdict(a, display, "example.ts", 2, "other.ts(1,2): error TS1: x\n", "")).?;
    try t.expectEqualStrings(display ++ "/example.ts: tsc: other.ts(1,2): error TS1: x", other_file.line);
    const bad_position = (try T.typeVerdict(a, display, "example.ts", 2, "example.ts(a,b): error TS1: x\n", "")).?;
    try t.expectEqualStrings(display ++ "/example.ts: tsc: example.ts(a,b): error TS1: x", bad_position.line);
    const from_stderr = (try T.typeVerdict(a, display, "probe_x.ts", 1, "", "node: bad option\n")).?;
    try t.expectEqualStrings(display ++ "/probe_x.ts: tsc: node: bad option", from_stderr.line);
    const silent = (try T.typeVerdict(a, display, "example.ts", 3, "", "")).?;
    try t.expectEqualStrings(display ++ "/example.ts: tsc exited 3", silent.line);
}

test "exampleVerdict: a run that printed the expected output and exited 0 has no refusal" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const run = T.Run{ .code = 0, .stdout = "a\tb\n1\t2\n", .result = finished() };
    try t.expectEqual(@as(?T.Verdict, null), try T.exampleVerdict(a, display, url, run, "a\tb\n1\t2\n"));
}

test "exampleVerdict: a differing output is named by the first differing line, with both texts as detail" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const run = T.Run{ .code = 0, .stdout = "1\n3\n", .result = finished() };
    const v = (try T.exampleVerdict(a, display, url, run, "1\n2\n")).?;
    try t.expectEqualStrings(display ++ "/expected_output.txt:2: expected \"2\", printed \"3\"", v.line);
    try t.expectEqualStrings("--- " ++ display ++ "/expected_output.txt expected ---\n1\n2\n--- printed ---\n1\n3\n--- end ---\n", v.detail);
    const short = T.Run{ .code = 0, .stdout = "1", .result = finished() };
    const m = (try T.exampleVerdict(a, display, url, short, "1\n")).?;
    try t.expectEqualStrings(display ++ "/expected_output.txt:2: expected \"\", printed missing", m.line);
}

test "exampleVerdict: a throw is named with the line of its first frame in the file, or with none" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const stack = "TypeError: no such column\n    at f (file:///work/project/example.ts:14:3)\n    at file:///work/project/example.ts:20:1\n";
    const framed = T.Run{ .code = 0, .stdout = "", .result = result(false, "TypeError", "no such column", "", stack) };
    const v = (try T.exampleVerdict(a, display, url, framed, "")).?;
    try t.expectEqualStrings(display ++ "/example.ts:14: threw TypeError: no such column", v.line);
    const unframed = T.Run{ .code = 0, .stdout = "", .result = result(false, "KomiraError", "bind: x", "", "KomiraError: bind: x\n    at node:internal/x:1:1\n") };
    const w = (try T.exampleVerdict(a, display, url, unframed, "")).?;
    try t.expectEqualStrings(display ++ "/example.ts: threw KomiraError: bind: x", w.line);
    const text = T.Run{ .code = 0, .stdout = "", .result = result(false, "string", "plain text", "", "") };
    try t.expectEqualStrings(display ++ "/example.ts: threw string: plain text", (try T.exampleVerdict(a, display, url, text, "")).?.line);
    const multi = T.Run{ .code = 0, .stdout = "", .result = result(false, "Error", "two\nlines", "", "") };
    try t.expectEqualStrings(display ++ "/example.ts: threw Error: two\\nlines", (try T.exampleVerdict(a, display, url, multi, "")).?.line);
}

test "exampleVerdict: a non-zero exit, or no result, is named by its exit status" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const later = T.Run{ .code = 1, .stdout = "x\n", .result = finished() };
    try t.expectEqualStrings(display ++ "/example.ts: exited 1", (try T.exampleVerdict(a, display, url, later, "x\n")).?.line);
    const none = T.Run{ .code = 3, .stdout = "", .result = null };
    try t.expectEqualStrings(display ++ "/example.ts: exited 3", (try T.exampleVerdict(a, display, url, none, "")).?.line);
    const quiet = T.Run{ .code = 0, .stdout = "", .result = null };
    try t.expectEqualStrings(display ++ "/example.ts: exited 0", (try T.exampleVerdict(a, display, url, quiet, "")).?.line);
}

test "probeVerdict: a probe that threw the line of its error file has no refusal" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const run = T.Run{ .code = 0, .stdout = "", .result = threwWith("KomiraError", "parse: syntax error at or near \"FROM\"") };
    try t.expectEqual(@as(?T.Verdict, null), try T.probeVerdict(a, display, "bad_sql", run, "KomiraError: parse: syntax error at or near \"FROM\""));
}

test "probeVerdict: a probe that ran to the end is refused, saying what to update" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const run = T.Run{ .code = 0, .stdout = "", .result = finished() };
    const v = (try T.probeVerdict(a, display, "asof", run, "KomiraError: asof join is not supported")).?;
    try t.expectEqualStrings(display ++ "/probe_asof.ts: ran to the end, but probe_asof.error.txt says it fails with \"KomiraError: asof join is not supported\": if komira does this now, update the page, its catalogue status and the probe", v.line);
}

test "probeVerdict: another error is named with both lines" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const run = T.Run{ .code = 0, .stdout = "", .result = threwWith("TypeError", "x is not a function") };
    const v = (try T.probeVerdict(a, display, "asof", run, "KomiraError: asof join is not supported")).?;
    try t.expectEqualStrings(display ++ "/probe_asof.error.txt:1: expected \"KomiraError: asof join is not supported\", threw \"TypeError: x is not a function\"", v.line);
    const multi = T.Run{ .code = 0, .stdout = "", .result = threwWith("Error", "a\nb") };
    const w = (try T.probeVerdict(a, display, "asof", multi, "Error: a")).?;
    try t.expectEqualStrings(display ++ "/probe_asof.error.txt:1: expected \"Error: a\", threw \"Error: a\\nb\"", w.line);
}

test "probeVerdict: a SyntaxError or a module that cannot be found is refused whatever the error file says" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const syntax = T.Run{ .code = 0, .stdout = "", .result = threwWith("SyntaxError", "Unexpected token '}'") };
    // The error file holds exactly what the probe threw, and still it is refused.
    const v = (try T.probeVerdict(a, display, "asof", syntax, "SyntaxError: Unexpected token '}'")).?;
    try t.expectEqualStrings(display ++ "/probe_asof.ts: threw SyntaxError: Unexpected token '}', and a probe fails for what komira cannot do yet, never for a SyntaxError or a module that cannot be found", v.line);
    const missing = T.Run{ .code = 0, .stdout = "", .result = result(false, "Error", "Cannot find module '/work/nope.js'", "ERR_MODULE_NOT_FOUND", "") };
    const w = (try T.probeVerdict(a, display, "asof", missing, "Error: Cannot find module '/work/nope.js'")).?;
    try t.expectEqualStrings(display ++ "/probe_asof.ts: threw Error: Cannot find module '/work/nope.js', and a probe fails for what komira cannot do yet, never for a SyntaxError or a module that cannot be found", w.line);
}

test "probeVerdict: no result is named by the exit status" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const run = T.Run{ .code = 4, .stdout = "", .result = null };
    try t.expectEqualStrings(display ++ "/probe_asof.ts: exited 4", (try T.probeVerdict(a, display, "asof", run, "x")).?.line);
}

test "decide: without an expected refusal a run passes only with none, and with one it passes only on that line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("PASS\n", (try T.decide(a, null, null)).pass);
    try t.expectEqualStrings("d/example.ts: exited 1", (try T.decide(a, null, "d/example.ts: exited 1")).fail);
    try t.expectEqualStrings("PASS (failed as expected: d/example.ts: exited 1)\n", (try T.decide(a, "d/example.ts: exited 1", "d/example.ts: exited 1")).pass);
    try t.expectEqualStrings("run_task_example: was expected to fail with \"d/example.ts: exited 1\", and it passed", (try T.decide(a, "d/example.ts: exited 1", null)).fail);
    try t.expectEqualStrings("run_task_example: was expected to fail with \"d/example.ts: exited 1\", and it failed with \"d/example.ts: exited 2\"", (try T.decide(a, "d/example.ts: exited 1", "d/example.ts: exited 2")).fail);
    // A line that only starts like the expected one is another refusal.
    try t.expectEqualStrings("run_task_example: was expected to fail with \"d/example.ts: exited 1\", and it failed with \"d/example.ts: exited 12\"", (try T.decide(a, "d/example.ts: exited 1", "d/example.ts: exited 12")).fail);
}

test "names: a task is one folder, a probe is <task>/<name>, an error file is its text less one line feed" {
    try t.expect(T.isName("75-join-value-falls-two-bounds"));
    try t.expect(!T.isName(""));
    try t.expect(!T.isName("."));
    try t.expect(!T.isName(".."));
    try t.expect(!T.isName("a/b"));
    const p = T.splitProbe("75-x/asof").?;
    try t.expectEqualStrings("75-x", p.task);
    try t.expectEqualStrings("asof", p.name);
    try t.expect(T.splitProbe("75-x") == null);
    try t.expect(T.splitProbe("/asof") == null);
    try t.expect(T.splitProbe("75-x/") == null);
    try t.expect(T.splitProbe("75-x/a/b") == null);
    try t.expect(T.splitProbe("../asof") == null);
    try t.expectEqualStrings("KomiraError: x", T.probeWant("KomiraError: x\n"));
    try t.expectEqualStrings("KomiraError: x", T.probeWant("KomiraError: x"));
    try t.expectEqualStrings("a\n", T.probeWant("a\n\n"));
}

const sql_display = "python/docs/sql_tasks/75-join-value-falls-two-bounds";

test "komira's error classes are the ones of the package, and no other name is" {
    for ([_][]const u8{ "KomiraError", "LibraryLoadError", "UnsupportedCpuError", "UnsupportedOperation" }) |n| try t.expect(T.isKomiraError(n));
    for ([_][]const u8{ "", "Error", "TypeError", "RangeError", "komiraerror", "KomiraErrors", "string" }) |n| try t.expect(!T.isKomiraError(n));
}

test "failureText: a komira error is its message alone, any other error carries its type, on one line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("parse: syntax error", try T.failureText(a, threwWith("KomiraError", "parse: syntax error")));
    try t.expectEqualStrings("bind: no such function", try T.failureText(a, threwWith("UnsupportedOperation", "bind: no such function")));
    try t.expectEqualStrings("TypeError: x is not a function", try T.failureText(a, threwWith("TypeError", "x is not a function")));
    try t.expectEqualStrings("Error: a\\nb", try T.failureText(a, threwWith("Error", "a\nb")));
}

test "sqlExampleVerdict: the expected output, printed and exited 0, has no refusal" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const run = T.Run{ .code = 0, .stdout = "Count\n5\n", .result = finished() };
    try t.expectEqual(@as(?T.Verdict, null), try T.sqlExampleVerdict(a, sql_display, run, "Count\n5\n"));
}

test "sqlExampleVerdict: an output that differs is named by its first differing line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const run = T.Run{ .code = 0, .stdout = "flag\ntrue\n", .result = finished() };
    const v = (try T.sqlExampleVerdict(a, sql_display, run, "flag\nTrue\n")).?;
    try t.expectEqualStrings(sql_display ++ "/expected_output.txt:2: expected \"True\", printed \"true\"", v.line);
    try t.expectEqualStrings("--- " ++ sql_display ++ "/expected_output.txt expected ---\nflag\nTrue\n--- printed ---\nflag\ntrue\n--- end ---\n", v.detail);
}

test "sqlExampleVerdict: a komira error is the example's failure message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const run = T.Run{ .code = 0, .stdout = "", .result = threwWith("KomiraError", "bind: table nope does not exist") };
    const v = (try T.sqlExampleVerdict(a, sql_display, run, "")).?;
    try t.expectEqualStrings(sql_display ++ "/example.sql: failed: bind: table nope does not exist", v.line);
}

test "sqlExampleVerdict: any other error is written with its type, so a harness bug is no refusal of the engine" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const run = T.Run{ .code = 0, .stdout = "", .result = threwWith("TypeError", "table.schema is undefined") };
    const v = (try T.sqlExampleVerdict(a, sql_display, run, "")).?;
    try t.expectEqualStrings(sql_display ++ "/example.sql: failed: TypeError: table.schema is undefined", v.line);
}

test "sqlExampleVerdict: a non-zero exit, or no result, is named by its exit status" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const later = T.Run{ .code = 1, .stdout = "x\n", .result = finished() };
    try t.expectEqualStrings(sql_display ++ "/example.sql: exited 1", (try T.sqlExampleVerdict(a, sql_display, later, "x\n")).?.line);
    const none = T.Run{ .code = 9, .stdout = "", .result = null };
    try t.expectEqualStrings(sql_display ++ "/example.sql: exited 9", (try T.sqlExampleVerdict(a, sql_display, none, "")).?.line);
}

test "sqlProbeVerdict: a probe that failed with the line of its error file has no refusal" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const run = T.Run{ .code = 0, .stdout = "", .result = threwWith("UnsupportedOperation", "parse: ASOF JOIN is not supported") };
    try t.expectEqual(@as(?T.Verdict, null), try T.sqlProbeVerdict(a, sql_display, "asof", run, "parse: ASOF JOIN is not supported"));
}

test "sqlProbeVerdict: a probe that ran to the end is refused, saying what to update" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const run = T.Run{ .code = 0, .stdout = "x\n", .result = finished() };
    const v = (try T.sqlProbeVerdict(a, sql_display, "asof", run, "parse: ASOF JOIN is not supported")).?;
    try t.expectEqualStrings(sql_display ++ "/probe_asof.sql: ran to the end, but probe_asof.error.txt says it fails with \"parse: ASOF JOIN is not supported\": if komira does this now, update the page, its catalogue status and the probe", v.line);
}

test "sqlProbeVerdict: another komira error, or an error that is not komira's, is named with both lines" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const other = T.Run{ .code = 0, .stdout = "", .result = threwWith("KomiraError", "bind: another") };
    const v = (try T.sqlProbeVerdict(a, sql_display, "asof", other, "parse: ASOF JOIN is not supported")).?;
    try t.expectEqualStrings(sql_display ++ "/probe_asof.error.txt:1: expected \"parse: ASOF JOIN is not supported\", failed with \"bind: another\"", v.line);
    // The error file holds the message alone: a TypeError with that message is not the engine's refusal.
    const foreign = T.Run{ .code = 0, .stdout = "", .result = threwWith("TypeError", "parse: ASOF JOIN is not supported") };
    const w = (try T.sqlProbeVerdict(a, sql_display, "asof", foreign, "parse: ASOF JOIN is not supported")).?;
    try t.expectEqualStrings(sql_display ++ "/probe_asof.error.txt:1: expected \"parse: ASOF JOIN is not supported\", failed with \"TypeError: parse: ASOF JOIN is not supported\"", w.line);
}

test "sqlProbeVerdict: no result is named by the exit status" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const run = T.Run{ .code = 4, .stdout = "", .result = null };
    try t.expectEqualStrings(sql_display ++ "/probe_asof.sql: exited 4", (try T.sqlProbeVerdict(a, sql_display, "asof", run, "x")).?.line);
}

test "noTaskLine: a tree with no task folder is refused by name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("python/docs/sql_tasks: no task directory", try T.noTaskLine(arena.allocator(), "python/docs/sql_tasks"));
}

test "firstFailure: none is no refusal, the first is the verdict, and each other is listed as also failed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqual(@as(?T.Verdict, null), try T.firstFailure(a, &.{}));
    const one = (try T.firstFailure(a, &.{.{ .line = "d/a: exited 1", .detail = "stderr\n" }})).?;
    try t.expectEqualStrings("d/a: exited 1", one.line);
    try t.expectEqualStrings("stderr\n", one.detail);
    const three = (try T.firstFailure(a, &.{
        .{ .line = "d/a: exited 1", .detail = "stderr\n" },
        .{ .line = "d/b: exited 2" },
        .{ .line = "d/c: exited 3" },
    })).?;
    try t.expectEqualStrings("d/a: exited 1", three.line);
    try t.expectEqualStrings("stderr\nalso failed: d/b: exited 2\nalso failed: d/c: exited 3\n", three.detail);
}

test "probeName: probe_<name>.sql gives the name, and no other file does" {
    try t.expectEqualStrings("asof", T.probeName("probe_asof.sql").?);
    try t.expectEqualStrings("a.b", T.probeName("probe_a.b.sql").?);
    try t.expect(T.probeName("probe_.sql") == null);
    try t.expect(T.probeName("probe_asof.error.txt") == null);
    try t.expect(T.probeName("probe_asof.ts") == null);
    try t.expect(T.probeName("example.sql") == null);
    try t.expect(T.probeName("xprobe_asof.sql") == null);
    try t.expect(T.probeName("") == null);
}

test "sortNames: names in byte order" {
    var names = [_][]const u8{ "75-b", "11-x", "75-a", "9-z" };
    T.sortNames(&names);
    try t.expectEqualStrings("11-x", names[0]);
    try t.expectEqualStrings("75-a", names[1]);
    try t.expectEqualStrings("75-b", names[2]);
    try t.expectEqualStrings("9-z", names[3]);
}
