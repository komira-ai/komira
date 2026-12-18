//! The cases of the buck2-farm action (action.yml, next to this file),
//! //:buck2_farm_cases: a `zig_test` run as a build action.
//!
//! The action's own bytes are the subject. The test reads action.yml (the
//! zig_test's `data`, under KOMIRA_TEST_WORK) and checks its shape, then runs
//! its two `run:` lines the way a runner does (`sh -e -o pipefail -c`, with
//! the busybox sh), each with its `env:` filled from the case, in a directory
//! of the case's own that is also its HOME, with no machine buckconfig in it.
//! `./buck2` of a case is `stand_in_buck2` (//tools/build/ci:stand_in_buck2),
//! which plays one recorded buck2 output per call (the tool's fixtures,
//! //tools/build/ci:assert_remote_fixtures, or a log the case derived from
//! one) and exits as the case says, so a case chooses what each run printed
//! and how it ended, and counts the runs. Every case offers the stand-in a
//! passing second run, so a step that ran buck2 again would be seen. The built
//! tool is the real one (`ASSERT_REMOTE`, an exec tool).
//!
//! What the cases catch, each a defect action.yml or the tool could have:
//!  - a step of pr.yml's check without a `timeout-minutes` of its own under the
//!    job's, which would leave a hang in it bounded only by the job; a build
//!    or test step bounded too short for a full merge-group build on a busy
//!    farm, either of the two not ending before the job, or the job not ending
//!    before the merge queue's check timeout that docs/ci.md gives;
//!  - the step's shell is not `bash`, a run line with logic added (`|| true`,
//!    a second command) or the flags of the run-again command line kept, a
//!    `${{ }}` in a run line (script injection), the tool step dropped or its
//!    log differing from the first step's;
//!  - run end to end: a good remote build passes, with buck2's output in the
//!    job log and in the log word for word and nothing of the tool's own; an
//!    action run locally, a summary missing beside network traffic, and a
//!    failed run all fail the job; a buck2 that fails after printing a good
//!    summary fails the first step; a fully cached run, which prints no
//!    summary, passes; a run needs no machine buckconfig;
//!  - a failure of the farm's is final: a build or a test cut by a lost
//!    connection to the farm (buck2's `RE channel error`), and a build whose
//!    jobs the farm failed to start (`input-unavailable`), fail the step
//!    after one run with buck2's own exit code, the failed run's log left
//!    where the tool step and later steps read it, nothing kept beside it and
//!    nothing written to the job summary; so is a real test failure;
//!  - a buck2 ended by a signal fails the step with 128 plus the signal, after
//!    one run, saying so; a log that cannot be written and a buck2 that cannot
//!    be run end the step with the reason, never with a pass.

const std = @import("std");
const t = std.testing;

const Step = struct {
    shell: []const u8 = "",
    run: []const u8 = "",
    env_args: []const u8 = "", // `args` of env BUCK2_ARGS, a `${{ inputs.args }}`
    program: []const u8 = "", // BUCK2_PROGRAM, a `${{ inputs.buck2 }}`
    log: []const u8 = "", // BUCK2_LOG
    tool: []const u8 = "", // ASSERT_REMOTE
    console: []const u8 = "", // BUCK_CONSOLE
};

fn parseSteps(ar: std.mem.Allocator, text: []const u8) ![]Step {
    var steps = std.ArrayList(Step).empty;
    var in_runs = false;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| {
        if (l.len > 0 and l[0] != ' ' and l[0] != '#') in_runs = std.mem.eql(u8, l, "runs:");
        if (!in_runs) continue;
        if (std.mem.startsWith(u8, l, "    - ")) try steps.append(ar, .{});
        if (steps.items.len == 0) continue;
        const s = &steps.items[steps.items.len - 1];
        const trimmed = std.mem.trimLeft(u8, l, " -");
        if (std.mem.startsWith(u8, trimmed, "shell: ")) s.shell = trimmed["shell: ".len..];
        if (std.mem.startsWith(u8, trimmed, "run: ")) s.run = unquote(trimmed["run: ".len..]);
        if (std.mem.startsWith(u8, trimmed, "BUCK2_ARGS: ")) s.env_args = trimmed["BUCK2_ARGS: ".len..];
        if (std.mem.startsWith(u8, trimmed, "BUCK2_PROGRAM: ")) s.program = trimmed["BUCK2_PROGRAM: ".len..];
        if (std.mem.startsWith(u8, trimmed, "BUCK2_LOG: ")) s.log = trimmed["BUCK2_LOG: ".len..];
        if (std.mem.startsWith(u8, trimmed, "BUCK_CONSOLE: ")) s.console = trimmed["BUCK_CONSOLE: ".len..];
        if (std.mem.startsWith(u8, trimmed, "ASSERT_REMOTE: ")) s.tool = trimmed["ASSERT_REMOTE: ".len..];
    }
    return steps.items;
}

fn unquote(v: []const u8) []const u8 {
    if (v.len >= 2 and v[0] == '\'' and v[v.len - 1] == '\'') return v[1 .. v.len - 1];
    return v;
}

fn loadSteps(ar: std.mem.Allocator) ![]Step {
    const work = try std.process.getEnvVarOwned(ar, "KOMIRA_TEST_WORK");
    const path = try std.fs.path.join(ar, &.{ work, "action.yml" });
    return parseSteps(ar, try std.fs.cwd().readFileAlloc(ar, path, 1 << 20));
}

// ---- the shape ---------------------------------------------------------------

test "the two steps are the tool running buck2 and the tool reading its log, each in bash" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const steps = try loadSteps(arena.allocator());
    try t.expectEqual(@as(usize, 2), steps.len);
    // bash, never sh: a runner's bash is `bash -eo pipefail`, its sh is `sh -e`
    try t.expectEqualStrings("bash", steps[0].shell);
    try t.expectEqualStrings("bash", steps[1].shell);
    try t.expectEqualStrings("\"$ASSERT_REMOTE\" run --log \"$BUCK2_LOG\" -- \"$BUCK2_PROGRAM\" $BUCK2_ARGS", steps[0].run);
    try t.expectEqualStrings("\"$ASSERT_REMOTE\" \"$BUCK2_LOG\"", steps[1].run);
}

test "the inputs reach the steps through env, and both steps name the same log and tool" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const steps = try loadSteps(arena.allocator());
    try t.expectEqualStrings("${{ inputs.args }}", steps[0].env_args);
    try t.expectEqualStrings("${{ inputs.assert-remote }}", steps[0].tool);
    try t.expectEqualStrings("${{ inputs.assert-remote }}", steps[1].tool);
    try t.expectEqualStrings("${{ inputs.buck2 }}", steps[0].program);
    try t.expectEqualStrings("${{ runner.temp }}/buck2-farm.log", steps[0].log);
    try t.expectEqualStrings(steps[0].log, steps[1].log);
}

test "buck2 runs on the simple console, whose waiting lines name what a stalled build waits on" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const steps = try loadSteps(arena.allocator());
    try t.expectEqualStrings("simple", steps[0].console);
    try t.expectEqualStrings("", steps[1].console);
}

/// The text of the step of pr.yml named `name`: from its `- name:` line to the next step.
fn prStep(text: []const u8, name: []const u8) ![]const u8 {
    var head_buf: [128]u8 = undefined;
    const head = try std.fmt.bufPrint(&head_buf, "      - name: {s}\n", .{name});
    const start = std.mem.indexOf(u8, text, head) orelse return error.StepMissing;
    const rest = text[start + head.len - 1 ..]; // keeps the newline that ends the `- name:` line
    const end = std.mem.indexOf(u8, rest, "\n      - ") orelse rest.len;
    return rest[0..end];
}

fn minutes(block: []const u8, indent: []const u8) !?u32 {
    var key_buf: [64]u8 = undefined;
    const key = try std.fmt.bufPrint(&key_buf, "\n{s}timeout-minutes: ", .{indent});
    const at = std.mem.indexOf(u8, block, key) orelse return null;
    const v = block[at + key.len ..];
    const nl = std.mem.indexOfScalar(u8, v, '\n') orelse v.len;
    return try std.fmt.parseInt(u32, v[0..nl], 10);
}

/// The minutes docs/ci.md gives the merge queue's `check_response_timeout_minutes`,
/// or null when it gives none.
fn queueMinutes(doc: []const u8) !?u32 {
    const key = "\"check_response_timeout_minutes\": ";
    const at = std.mem.indexOf(u8, doc, key) orelse return null;
    const v = doc[at + key.len ..];
    var end: usize = 0;
    while (end < v.len and std.ascii.isDigit(v[end])) end += 1;
    if (end == 0) return null;
    return try std.fmt.parseInt(u32, v[0..end], 10);
}

/// Why the bounds of pr.yml's check are wrong, or null when they hold: build and
/// test are long enough for a full merge-group build on a busy farm that is still
/// making progress, each of them ends before the job, and the job ends before the
/// merge queue gives up on the check. The two may add up to more than the job's
/// bound: the job's bound, not their sum, is what ends a very slow check.
fn boundsWrong(build: u32, tests: u32, job: u32, queue: u32) ?[]const u8 {
    if (build < 320) return "the build step's bound is under 320 minutes: a full merge-group build on a busy farm takes over 4 hours while it still progresses";
    if (tests < 60) return "the test step's bound is under 60 minutes";
    if (build >= job) return "the build step's bound does not end before the job's";
    if (tests >= job) return "the test step's bound does not end before the job's";
    if (job >= queue) return "the job's bound is not below the merge queue's check timeout: the queue would give up before the check ends";
    return null;
}

test "the pull request check bounds its build and test steps under the job, and the job under the queue" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try std.fs.cwd().readFileAlloc(ar, try std.fs.path.join(ar, &.{ try workDir(ar), "pr.yml" }), 1 << 20);
    const doc = try std.fs.cwd().readFileAlloc(ar, try std.fs.path.join(ar, &.{ try workDir(ar), "ci.md" }), 1 << 22);
    const job = (try minutes(text, "    ")) orelse return error.JobHasNoTimeout;
    const build = (try minutes(try prStep(text, "build"), "        ")) orelse return error.BuildHasNoTimeout;
    const tests = (try minutes(try prStep(text, "test"), "        ")) orelse return error.TestHasNoTimeout;
    const queue = (try queueMinutes(doc)) orelse return error.QueueHasNoTimeout;
    if (boundsWrong(build, tests, job, queue)) |why| std.debug.print("{s}\n", .{why});
    try t.expectEqual(@as(?[]const u8, null), boundsWrong(build, tests, job, queue));
}

test "each wrong bound of the check is refused with its reason, and the edges are held" {
    // the bounds pr.yml sets, and the queue's: they hold, though build and test add up past the job's
    try t.expectEqual(@as(?[]const u8, null), boundsWrong(320, 90, 350, 360));
    // every bound at its edge: build and test at their floors, each one under the job, the job one under the queue
    try t.expectEqual(@as(?[]const u8, null), boundsWrong(320, 60, 321, 322));
    // the build step one under its floor, and at the bound before this one
    try t.expectEqualStrings("the build step's bound is under 320 minutes: a full merge-group build on a busy farm takes over 4 hours while it still progresses", boundsWrong(319, 90, 350, 360).?);
    try t.expectEqualStrings("the build step's bound is under 320 minutes: a full merge-group build on a busy farm takes over 4 hours while it still progresses", boundsWrong(240, 90, 350, 360).?);
    // the test step under its floor
    try t.expectEqualStrings("the test step's bound is under 60 minutes", boundsWrong(320, 59, 350, 360).?);
    // a build step at the job's bound, and one past it
    try t.expectEqualStrings("the build step's bound does not end before the job's", boundsWrong(350, 90, 350, 360).?);
    try t.expectEqualStrings("the build step's bound does not end before the job's", boundsWrong(340, 90, 330, 360).?);
    // a test step at the job's bound, and one past it
    try t.expectEqualStrings("the test step's bound does not end before the job's", boundsWrong(320, 350, 350, 360).?);
    try t.expectEqualStrings("the test step's bound does not end before the job's", boundsWrong(320, 400, 350, 360).?);
    // a job at the queue's timeout, and past it
    try t.expectEqualStrings("the job's bound is not below the merge queue's check timeout: the queue would give up before the check ends", boundsWrong(320, 90, 360, 360).?);
    try t.expectEqualStrings("the job's bound is not below the merge queue's check timeout: the queue would give up before the check ends", boundsWrong(320, 90, 350, 300).?);
}

test "the queue's timeout is read from the doc's ruleset, and its absence is seen" {
    try t.expectEqual(@as(?u32, 360), try queueMinutes("{\n    \"check_response_timeout_minutes\": 360\n}\n"));
    try t.expectEqual(@as(?u32, null), try queueMinutes("{\n    \"check_timeout\": 360\n}\n"));
    try t.expectEqual(@as(?u32, null), try queueMinutes("\"check_response_timeout_minutes\": none\n"));
}

/// The steps of pr.yml's check (each from its `      - ` line to the next) that
/// set no `timeout-minutes` of their own, or set one not under the job's.
fn unboundedSteps(ar: std.mem.Allocator, text: []const u8, job: u32) ![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    const start = std.mem.indexOf(u8, text, "\n    steps:\n") orelse return error.NoSteps;
    var rest = text[start..];
    while (std.mem.indexOf(u8, rest, "\n      - ")) |at| {
        rest = rest[at + 1 ..];
        const end = std.mem.indexOf(u8, rest[1..], "\n      - ") orelse rest.len - 1;
        const step = rest[0 .. end + 1];
        const nl = std.mem.indexOfScalar(u8, step, '\n') orelse step.len;
        const m = try minutes(step, "        ");
        if (m == null or m.? >= job) try out.append(ar, step[0..nl]);
        rest = rest[1..];
    }
    return out.items;
}

test "every step of the pull request check has a bound of its own, under the job's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try std.fs.cwd().readFileAlloc(ar, try std.fs.path.join(ar, &.{ try workDir(ar), "pr.yml" }), 1 << 20);
    const job = (try minutes(text, "    ")) orelse return error.JobHasNoTimeout;
    const unbounded = try unboundedSteps(ar, text, job);
    for (unbounded) |l| std.debug.print("no bound of its own: {s}\n", .{l});
    try t.expectEqual(@as(usize, 0), unbounded.len);
    // the reading finds a step that sets none, and one whose bound is the job's
    const without = try std.mem.replaceOwned(u8, ar, text, "      - name: the change\n        timeout-minutes: 10\n", "      - name: the change\n");
    try t.expectEqualStrings("      - name: the change", (try unboundedSteps(ar, without, job))[0]);
    const stop_at_job = try std.fmt.allocPrint(ar, "      - name: Stop buck2\n        timeout-minutes: {d}\n", .{job});
    const at_job = try std.mem.replaceOwned(u8, ar, text, "      - name: Stop buck2\n        timeout-minutes: 10\n", stop_at_job);
    try t.expectEqualStrings("      - name: Stop buck2", (try unboundedSteps(ar, at_job, job))[0]);
}

test "no run line holds an expression" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for (try loadSteps(arena.allocator())) |s| try t.expect(std.mem.indexOf(u8, s.run, "${{") == null);
}

// ---- the lines, run -------------------------------------------------------------

// ---- the lines, run -------------------------------------------------------------

const Outcome = struct { code: u8, out: []const u8 };

fn runLine(ar: std.mem.Allocator, dir: []const u8, line: []const u8, env: *std.process.EnvMap) !Outcome {
    const r = try std.process.Child.run(.{
        .allocator = ar,
        .argv = &.{ "sh", "-e", "-o", "pipefail", "-c", line },
        .cwd = dir,
        .env_map = env,
        .max_output_bytes = 1 << 22,
    });
    const code: u8 = switch (r.term) {
        .Exited => |c| c,
        else => 255,
    };
    return .{ .code = code, .out = try std.mem.concat(ar, u8, &.{ r.stdout, r.stderr }) };
}

var case_no: usize = 0;

fn workDir(ar: std.mem.Allocator) ![]const u8 {
    return std.process.getEnvVarOwned(ar, "KOMIRA_TEST_WORK");
}

fn recorded(ar: std.mem.Allocator, name: []const u8) ![]u8 {
    const path = try std.fmt.allocPrint(ar, "{s}/fixtures/{s}", .{ try workDir(ar), name });
    return std.fs.cwd().readFileAlloc(ar, path, 1 << 20);
}

/// One call of the stand-in buck2: what it prints and how it exits.
const Run = struct {
    log: union(enum) {
        /// A recorded log, by file name.
        fixture: []const u8,
        /// A log the case made (a recorded one with lines changed).
        text: []const u8,
    },
    code: u8 = 0,
    /// The signal that ends the call, in place of the exit code.
    signal: ?u8 = null,
};

fn fixture(name: []const u8, code: u8) Run {
    return .{ .log = .{ .fixture = name }, .code = code };
}

fn derived(log: []const u8, code: u8) Run {
    return .{ .log = .{ .text = log }, .code = code };
}

const Case = struct {
    /// The exit code of the step that ended the case.
    code: u8,
    /// That step, 1 (the tool running buck2) or 2 (the tool reading the log).
    step: u8,
    /// What step 1 printed, and step 2 if it ran.
    out1: []const u8,
    out2: []const u8,
    /// How many times buck2 ran.
    runs: usize,
    dir: []const u8,

    /// The file `name` of the case's directory, or null if there is none.
    fn file(c: Case, ar: std.mem.Allocator, name: []const u8) !?[]const u8 {
        const path = try std.fs.path.join(ar, &.{ c.dir, name });
        return std.fs.cwd().readFileAlloc(ar, path, 1 << 22) catch |e| switch (e) {
            error.FileNotFound => null,
            else => e,
        };
    }
};

/// What a case breaks around the action, to reach the tool's own errors.
const Setup = struct {
    /// BUCK2_LOG is in a directory that does not exist.
    log_dir_missing: bool = false,
    /// There is no `./buck2`.
    no_buck2: bool = false,
    /// The `buck2` input, in place of its default `./buck2`; the stand-in is put there too.
    program: ?[]const u8 = null,
};

/// Runs the action's two steps in a directory of the case's own, with
/// `./buck2` the stand-in playing `runs` for `./buck2 <subcommand>`: step 1,
/// and step 2 only if step 1 passed (as a runner skips the later steps of a
/// failed job).
fn runCase(ar: std.mem.Allocator, subcommand: []const u8, runs: []const Run) !Case {
    return runCaseWith(ar, subcommand, runs, .{});
}

fn runCaseWith(ar: std.mem.Allocator, subcommand: []const u8, runs: []const Run, setup: Setup) !Case {
    const steps = try loadSteps(ar);
    const w = try workDir(ar);
    case_no += 1;
    const dir = try std.fmt.allocPrint(ar, "{s}/case{d}", .{ w, case_no });
    try std.fs.cwd().makePath(dir);
    if (!setup.no_buck2) {
        const buck2 = try std.fs.path.join(ar, &.{ dir, setup.program orelse "buck2" });
        if (std.fs.path.dirname(buck2)) |d| try std.fs.cwd().makePath(d);
        try std.fs.cwd().copyFile(try std.process.getEnvVarOwned(ar, "STAND_IN_BUCK2"), std.fs.cwd(), buck2, .{});
        var f = try std.fs.cwd().openFile(buck2, .{});
        try f.chmod(0o755);
        f.close();
    }
    var args = std.ArrayList(u8).empty;
    try args.appendSlice(ar, subcommand);
    for (runs, 0..) |r, i| {
        const path = switch (r.log) {
            .fixture => |n| try std.fmt.allocPrint(ar, "{s}/fixtures/{s}", .{ w, n }),
            .text => |log| p: {
                const p = try std.fmt.allocPrint(ar, "{s}/derived{d}.log", .{ dir, i });
                try std.fs.cwd().writeFile(.{ .sub_path = p, .data = log });
                break :p p;
            },
        };
        if (r.signal) |sig| {
            try args.print(ar, " {s}@sig{d}", .{ path, sig });
        } else {
            try args.print(ar, " {s}@{d}", .{ path, r.code });
        }
    }
    var env = std.process.EnvMap.init(ar);
    try env.put("PATH", try std.process.getEnvVarOwned(ar, "PATH"));
    try env.put("BUCK2_ARGS", args.items);
    // the input's default, as a runner fills it, unless the case names a program
    try env.put("BUCK2_PROGRAM", setup.program orelse "./buck2");
    try env.put("BUCK2_LOG", try std.fs.path.join(ar, &.{ dir, if (setup.log_dir_missing) "missing/buck2-farm.log" else "buck2-farm.log" }));
    try env.put("GITHUB_STEP_SUMMARY", try std.fs.path.join(ar, &.{ dir, "summary.md" }));
    try env.put("ASSERT_REMOTE", try std.process.getEnvVarOwned(ar, "ASSERT_REMOTE"));
    // no machine buckconfig under it: the action reads none
    try env.put("HOME", dir);
    const first = try runLine(ar, dir, steps[0].run, &env);
    var c: Case = .{ .code = first.code, .step = 1, .out1 = first.out, .out2 = "", .runs = 0, .dir = dir };
    const calls = (try c.file(ar, "stand_in_buck2.calls")) orelse "";
    c.runs = std.mem.count(u8, calls, "\n");
    if (first.code != 0) return c;
    const second = try runLine(ar, dir, steps[1].run, &env);
    c.code = second.code;
    c.step = 2;
    c.out2 = second.out;
    return c;
}

fn has(out: []const u8, part: []const u8) bool {
    return std.mem.indexOf(u8, out, part) != null;
}

fn show(c: Case) void {
    std.debug.print("step {d}, code {d}, {d} run(s)\nstep 1:\n{s}\nstep 2:\n{s}\n", .{ c.step, c.code, c.runs, c.out1, c.out2 });
}

fn expectPasses(runs: []const Run) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const c = try runCase(arena.allocator(), "build", runs);
    errdefer show(c);
    try t.expectEqual(@as(u8, 2), c.step);
    try t.expectEqual(@as(u8, 0), c.code);
    try t.expectEqual(@as(usize, 1), c.runs);
    // the tool step ran, and said so
    try t.expect(std.mem.startsWith(u8, c.out2, "assert_remote: ok"));
}

test "a build the farm ran passes both steps" {
    try expectPasses(&.{fixture("build_remote.log", 0)});
}

test "a bxl run the farm ran passes" {
    try expectPasses(&.{fixture("bxl_remote.log", 0)});
}

test "a fully cached run, which prints no summary, passes" {
    try expectPasses(&.{fixture("build_cached.log", 0)});
}

test "a passing run's output reaches the job log and the log word for word, with nothing of the tool's own" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = try runCase(a, "build", &.{fixture("build_remote.log", 0)});
    errdefer show(c);
    const want = try recorded(a, "build_remote.log");
    try t.expectEqualStrings(want, c.out1);
    try t.expectEqualStrings(want, (try c.file(a, "buck2-farm.log")).?);
    try t.expect((try c.file(a, "summary.md")) == null);
}

test "the buck2 the input names runs in place of ./buck2, so another repository can pass its own" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = try runCaseWith(a, "build", &.{fixture("build_remote.log", 0)}, .{ .program = "pinned/bin/buck2" });
    errdefer show(c);
    try t.expectEqual(@as(u8, 2), c.step);
    try t.expectEqual(@as(u8, 0), c.code);
    try t.expectEqual(@as(usize, 1), c.runs);
    // there is no ./buck2 in the case: the run was the named program's
    try t.expect((try c.file(a, "buck2")) == null);
}

/// The case must fail in step 2 (the tool) with `message` in what it printed.
fn expectToolRefuses(runs: []const Run, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const c = try runCase(arena.allocator(), "build", runs);
    errdefer show(c);
    try t.expectEqual(@as(u8, 2), c.step);
    try t.expectEqual(@as(u8, 1), c.code);
    try t.expect(has(c.out2, message));
}

test "a local action fails the job at the tool step and names the count" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const log = try std.mem.replaceOwned(u8, a, try recorded(a, "build_remote.log"), "local: 0)", "local: 3)");
    try expectToolRefuses(&.{derived(log, 0)}, "3 action(s) ran locally");
}

test "a log with no summary beside network traffic fails the job" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const log = try std.mem.replaceOwned(u8, a, try recorded(a, "build_remote.log"), "Commands:", "Actions:");
    try expectToolRefuses(&.{derived(log, 0)}, "no `Commands:` summary line");
}

test "a failed run that exited 0 fails the job" {
    try expectToolRefuses(&.{fixture("build_failed_unknown_target.log", 0)}, "BUILD FAILED");
}

// ---- a failed run is final --------------------------------------------------------

/// The step must fail after one run of `subcommand` with `first`'s exit code,
/// though the stand-in has a passing second run to give; the failed run's log
/// stays where the tool step reads it, nothing is kept beside it and nothing
/// goes to the job summary.
fn expectFinal(subcommand: []const u8, first: Run) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = try runCase(a, subcommand, &.{ first, fixture("build_remote.log", 0) });
    errdefer show(c);
    try t.expectEqual(@as(u8, 1), c.step);
    try t.expectEqual(first.code, c.code);
    try t.expectEqual(@as(usize, 1), c.runs);
    const log = switch (first.log) {
        .fixture => |n| try recorded(a, n),
        .text => |l| l,
    };
    try t.expectEqualStrings(log, c.out1);
    try t.expectEqualStrings(log, (try c.file(a, "buck2-farm.log")).?);
    try t.expect((try c.file(a, "buck2-farm.first.log")) == null);
    try t.expect((try c.file(a, "summary.md")) == null);
}

test "a build cut by a lost connection to the farm fails the step after one run" {
    try expectFinal("build", fixture("build_cut.log", 2));
}

test "a test run cut by a lost connection to the farm fails the step after one run" {
    try expectFinal("test", fixture("test_cut.log", 32));
}

test "a build whose jobs the farm failed to start (input-unavailable) fails the step after one run" {
    try expectFinal("build", fixture("build_input_unavailable.log", 3));
}

test "a real test failure fails the step after one run" {
    try expectFinal("test", fixture("test_failed.log", 32));
}

test "a buck2 that exits non-zero after a good summary fails the first step, run once" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const c = try runCase(arena.allocator(), "build", &.{ fixture("build_remote.log", 1), fixture("build_remote.log", 0) });
    errdefer show(c);
    try t.expectEqual(@as(u8, 1), c.step);
    try t.expectEqual(@as(u8, 1), c.code);
    try t.expectEqual(@as(usize, 1), c.runs);
    // the good summary was printed (and copied to the job log), so only the exit code made it fail
    try t.expect(has(c.out1, "local: 0)"));
}

// ---- a killed buck2, and the tool's own errors ----------------------------------

test "a buck2 ended by a signal fails the step with 128 plus the signal, after one run, saying so" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var killed = fixture("build_remote.log", 0);
    killed.signal = 9;
    const c = try runCase(a, "build", &.{ killed, fixture("build_remote.log", 0) });
    errdefer show(c);
    try t.expectEqual(@as(u8, 1), c.step);
    try t.expectEqual(@as(u8, 137), c.code);
    try t.expectEqual(@as(usize, 1), c.runs);
    try t.expect(std.mem.endsWith(u8, c.out1, "buck2-farm: buck2 was ended by signal 9\n"));
}

test "a log that cannot be written stops the step before buck2 runs, with exit 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const c = try runCaseWith(arena.allocator(), "build", &.{fixture("build_remote.log", 0)}, .{ .log_dir_missing = true });
    errdefer show(c);
    try t.expectEqual(@as(u8, 1), c.step);
    try t.expectEqual(@as(u8, 2), c.code);
    try t.expectEqual(@as(usize, 0), c.runs);
    try t.expect(has(c.out1, "buck2-farm: cannot run the command or write "));
}

test "a buck2 that cannot be run fails the step with 127" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const c = try runCaseWith(arena.allocator(), "build", &.{fixture("build_remote.log", 0)}, .{ .no_buck2 = true });
    errdefer show(c);
    try t.expectEqual(@as(u8, 1), c.step);
    try t.expectEqual(@as(u8, 127), c.code);
    try t.expectEqualStrings("assert_remote run: cannot run ./buck2: FileNotFound\n", c.out1);
}
