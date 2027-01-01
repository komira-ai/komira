//! The cases of corpus.yml, //:corpus_workflow_cases: a `zig_test` run as a build action. The workflow's own bytes
//! are the subject (the zig_test's `data`, under KOMIRA_TEST_WORK/workflows/corpus.yml).
//!
//! corpus.yml runs `buildrules check-corpus` over each push to main (docs/ci.md, "corpus.yml: the build files as the
//! engine reads them"). What the cases catch, each written into the real text and refused with its exact message:
//!  - the trigger: `on:` is exactly a push to main;
//!  - the command line: a step builds the pinned buildrules release (//tools/build/side_by_side:buildrules) into
//!    `$RUNNER_TEMP/buildrules`, and the comparing step runs `check-corpus` from that file, not from another
//!    `buildrules`;
//!  - the comparison: the step compares against the uquery a step writes, with `--listed docs/corpus-differences.md`,
//!    without `--allow-empty`, and with no `if:` or `continue-on-error` that lets it fail without failing the run.

const std = @import("std");
const t = std.testing;

const ON = "on:\n  push:\n    branches: [main]\n\n";
const BUILD_CLI = "        run: ./buck2 build --out \"$RUNNER_TEMP/buildrules\" //tools/build/side_by_side:buildrules\n";
const UQUERY = "> \"$RUNNER_TEMP/corpus_komira.json\"\n";
const COMPARE_STEP = "      - name: the engine's targets of this checkout against Buck2's\n";
const RUN_CLI = "\"$RUNNER_TEMP/buildrules\" check-corpus ";
const AGAINST = "--against \"$RUNNER_TEMP/corpus_komira.json\"";
const LISTED = "--listed docs/corpus-differences.md";

/// Null if `text` runs check-corpus as the file comment says; otherwise why not.
fn check(text: []const u8) ?[]const u8 {
    if (std.mem.indexOf(u8, text, ON) == null or std.mem.count(u8, text, "\non:") != 1)
        return "on: is not exactly a push to main";
    if (std.mem.count(u8, text, BUILD_CLI) != 1)
        return "no step builds the pinned buildrules command line (//tools/build/side_by_side:buildrules) into $RUNNER_TEMP/buildrules";
    if (std.mem.count(u8, text, UQUERY) != 1) return "no step writes Buck2's uquery to $RUNNER_TEMP/corpus_komira.json";
    if (std.mem.count(u8, text, COMPARE_STEP) != 1) return "there is not exactly one comparing step";
    // From the newline that ends the step's name line, so a key on the next line is read as `\n        key:`.
    const start = std.mem.indexOf(u8, text, COMPARE_STEP).? + COMPARE_STEP.len - 1;
    const rest = text[start..];
    const step = rest[0 .. std.mem.indexOf(u8, rest, "\n      - ") orelse rest.len];
    if (std.mem.indexOf(u8, step, RUN_CLI) == null) return "the comparing step does not run check-corpus from the pinned command line";
    if (std.mem.indexOf(u8, step, AGAINST) == null) return "the comparing step does not compare against Buck2's uquery";
    if (std.mem.indexOf(u8, step, LISTED) == null) return "the comparing step does not pass --listed docs/corpus-differences.md";
    if (std.mem.indexOf(u8, step, "--allow-empty") != null) return "the comparing step passes --allow-empty: a run that compares no node would pass";
    if (std.mem.indexOf(u8, step, "\n        if:") != null or std.mem.indexOf(u8, step, "continue-on-error") != null)
        return "the comparing step can fail without failing the run";
    return null;
}

fn real(a: std.mem.Allocator) ![]const u8 {
    const work = try std.process.getEnvVarOwned(a, "KOMIRA_TEST_WORK");
    return std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ work, "workflows", "corpus.yml" }), 1 << 20);
}

fn expectRefused(a: std.mem.Allocator, text: []const u8, from: []const u8, to: []const u8, want: []const u8) !void {
    if (std.mem.indexOf(u8, text, from) == null) {
        std.debug.print("the case's anchor is not in the text: {s}\n", .{from});
        return error.NoAnchor;
    }
    const edited = try std.mem.replaceOwned(u8, a, text, from, to);
    const got = check(edited) orelse {
        std.debug.print("accepted a corpus.yml that must be refused with: {s}\n", .{want});
        return error.Accepted;
    };
    try t.expectEqualStrings(want, got);
}

test "the real corpus.yml runs check-corpus from the pinned release with the listed page, after each push to main" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const text = try real(arena.allocator());
    if (check(text)) |why| {
        std.debug.print("corpus.yml: {s}\n", .{why});
        return error.Refused;
    }
}

test "each edit of the real corpus.yml that drops the page, the pinned release or the failure is refused with its message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try real(a);
    // the page
    try expectRefused(a, text, " --listed docs/corpus-differences.md", "", "the comparing step does not pass --listed docs/corpus-differences.md");
    try expectRefused(a, text, "--listed docs/corpus-differences.md", "--listed docs/other.md", "the comparing step does not pass --listed docs/corpus-differences.md");
    try expectRefused(a, text, LISTED, LISTED ++ " --allow-empty", "the comparing step passes --allow-empty: a run that compares no node would pass");
    // the pinned release
    try expectRefused(a, text, "//tools/build/side_by_side:buildrules", "//tools/build/check_corpus:buildrules", "no step builds the pinned buildrules command line (//tools/build/side_by_side:buildrules) into $RUNNER_TEMP/buildrules");
    try expectRefused(a, text, RUN_CLI, "buildrules check-corpus ", "the comparing step does not run check-corpus from the pinned command line");
    // Buck2's side
    try expectRefused(a, text, AGAINST, "--against \"$RUNNER_TEMP/other.json\"", "the comparing step does not compare against Buck2's uquery");
    try expectRefused(a, text, UQUERY, "> \"$RUNNER_TEMP/other.json\"\n", "no step writes Buck2's uquery to $RUNNER_TEMP/corpus_komira.json");
    // a failure that does not fail the run
    try expectRefused(a, text, COMPARE_STEP, COMPARE_STEP ++ "        continue-on-error: true\n", "the comparing step can fail without failing the run");
    try expectRefused(a, text, COMPARE_STEP, COMPARE_STEP ++ "        if: false\n", "the comparing step can fail without failing the run");
    try expectRefused(a, text, COMPARE_STEP, "", "there is not exactly one comparing step");
    // the trigger
    try expectRefused(a, text, "    branches: [main]\n", "    branches: [main, release]\n", "on: is not exactly a push to main");
    try expectRefused(a, text, "on:\n  push:\n", "on:\n  pull_request:\n  push:\n", "on: is not exactly a push to main");
}
