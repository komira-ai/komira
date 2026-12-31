//! The cases of the farm-connect action (action.yml, next to this file),
//! //:farm_connect_cases: a `zig_test` run as a build action.
//!
//! The action's own bytes are the subject. The test reads action.yml (the
//! zig_test's `data`, under KOMIRA_TEST_WORK), takes the `run:` script and the
//! `env:` of each step, and runs the two steps that need no network, the
//! input check and the buckconfig writer, in that order, with the busybox
//! `sh` (the launcher's PATH) and a HOME of the case's own. Each step gets
//! its `env:` with every `${{ inputs.<name> }}` replaced by the case's value,
//! or else the input's `default:`. The tailnet join is skipped: a case that
//! passes the check is one the action would go on to connect with. The wait
//! for the farm's port has cases of its own, on a clock of each case's own
//! (probe_test.zig, imported below).
//!
//! What the cases catch:
//!  - the buckconfig written is compared whole, so a key dropped, renamed,
//!    added or given the wrong value (`tls = false` written whatever `tls`
//!    says, `tls_ca_certs`, `macos_library_dirs` or the macOS keys written when
//!    not asked for, or not written when asked for) fails a case; every case's
//!    buckconfig holds `grpc_keepalive_timeout_secs = 120` and
//!    `max_concurrent_uploads_per_action = 4`, whatever the inputs, so a writer
//!    that drops either (and leaves buck2's 10 s PING answer and unbounded
//!    uploads per action) fails every case;
//!  - every case's buckconfig also holds `cas_ttl_secs = 300` under
//!    `[buck2_re_client]`, whatever the inputs, so a writer that drops it (and
//!    leaves buck2 2026-11-15 taking an output or a "present" answer as held
//!    for its default of 3 h) or writes another value fails every case;
//!  - with `darwin-config-file`, the macOS keys are written to that file alone
//!    and the machine buckconfig is the linux-only one, both compared whole, so
//!    a writer that leaves the keys in the machine buckconfig (and registers the
//!    macOS platform for every step of the job) or drops one from the file fails;
//!  - each refusal (macOS set without hosts and the reverse, a macOS set equal
//!    to the linux one, macOS library directories without a macOS set, a
//!    relative one, one holding `$`, or none at all, a macOS config file without
//!    a macOS set, relative or holding `$`, `tls` neither true nor false, a CA file with TLS off,
//!    relative, holding `$`, missing or a directory, a line break or carriage
//!    return in a value) is a case that must exit 1 with its message and write
//!    no buckconfig and no macOS file, so a check deleted or weakened fails it;
//!  - the checks must come before the tailnet join (the step order is pinned),
//!    no `run:` script may hold a `${{ }}` expression (script injection: inputs
//!    arrive through `env:` only), and every input is used and every use is a
//!    declared input;
//!  - every step of every workflow (the zig_test's `data`, under
//!    KOMIRA_TEST_WORK/workflows) that uses the action passes exactly
//!    `tls: ${{ vars.FARM_TLS || 'false' }}` under its `with:`, so a caller
//!    that drops `tls` (and connects in plain text whatever FARM_TLS says),
//!    hard-codes it, or loses the `|| 'false'` (an unset variable is then the
//!    empty string, which the action refuses) fails; a mention of the action
//!    outside a step's `uses:` fails too, so a caller the reader cannot see is
//!    not skipped. The reader's own cases are workflow texts written here;
//!  - the longest wait: `farm-wait-minutes` bounds the wait for the farm and
//!    is not written to the machine buckconfig, which carries no section of
//!    the CI's own; a value that is not a whole number of minutes from 1 to
//!    120 is refused;
//!  - the qos header: `farm-qos` set to `batch` or `ci` writes exactly one
//!    `http_headers = x-kbf-qos:<class>` line under `[buck2_re_client]`, and left out
//!    writes none (so a pull-request check sends no x-kbf-qos); any other value, or
//!    one with a line break, is refused. Every workflow step that uses the action in
//!    release.yml, release-macos.yml, pypi.yml (both of pypi.yml's build jobs) or
//!    npm.yml (its build, test and macOS jobs) passes `farm-qos: batch`, and no step
//!    of any other workflow passes `farm-qos` at all. The header is what the action
//!    writes; the farm does not read it today (docs/ci.md, "Priority");
//!  - the macOS loopback set: every workflow step that uses the action with
//!    `darwin-properties` also passes the loopback set from its variable
//!    (darwin_loopback_test.zig, imported below);
//!  - the run token: what `run-token` writes, asks and prints has cases of its
//!    own (run_token_test.zig, imported below). Every workflow step that uses the
//!    action passes `run-token` only in pr.yml, and there exactly
//!    `${{ github.event_name == 'merge_group' }}`, so only a merge group's check
//!    sends the token.

const std = @import("std");
const t = std.testing;

pub const Input = struct { name: []const u8, default: ?[]const u8 };
pub const EnvVar = struct { name: []const u8, input: ?[]const u8, literal: []const u8 };
pub const Step = struct { name: []const u8, env: []const EnvVar, run: ?[]const u8 };
pub const Action = struct { inputs: []const Input, steps: []const Step, runs: []const u8 };

const CHECK = "the farm variables are set";
const JOIN = "join the tailnet";
pub const PROBE = "refuse unless the farm answers";
const WRITE = "write the farm's machine buckconfig";

fn indentOf(line: []const u8) usize {
    var i: usize = 0;
    while (i < line.len and line[i] == ' ') i += 1;
    return i;
}

fn unquote(v: []const u8) []const u8 {
    if (v.len >= 2 and v[0] == '"' and v[v.len - 1] == '"') return v[1 .. v.len - 1];
    return v;
}

/// The input named by a whole `${{ inputs.<name> }}` value, or null.
fn inputRef(v: []const u8) ?[]const u8 {
    const pre = "${{ inputs.";
    const post = " }}";
    if (std.mem.startsWith(u8, v, pre) and std.mem.endsWith(u8, v, post)) return v[pre.len .. v.len - post.len];
    return null;
}

/// The subset of YAML action.yml is written in: `inputs:` entries at indent
/// 2 with `default:` at 4, `runs:` > `steps:` items at indent 4 (`- `), their
/// keys at 6, `env:` entries at 8 and `run: |` scripts indented by 8.
fn parse(ar: std.mem.Allocator, text: []const u8) !Action {
    var lines = std.ArrayList([]const u8).empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| try lines.append(ar, l);
    const ls = lines.items;

    var inputs = std.ArrayList(Input).empty;
    var steps = std.ArrayList(Step).empty;
    var runs_at: ?usize = null;
    var section: enum { none, inputs, runs } = .none;
    var i: usize = 0;
    while (i < ls.len) : (i += 1) {
        const l = ls[i];
        if (l.len > 0 and l[0] != ' ' and l[0] != '#') {
            section = if (std.mem.eql(u8, l, "inputs:")) .inputs else if (std.mem.eql(u8, l, "runs:")) .runs else .none;
            if (section == .runs) runs_at = std.mem.indexOf(u8, text, "\nruns:\n").? + 1;
            continue;
        }
        switch (section) {
            .none => {},
            .inputs => {
                if (indentOf(l) == 2 and std.mem.endsWith(u8, l, ":")) {
                    try inputs.append(ar, .{ .name = l[2 .. l.len - 1], .default = null });
                } else if (indentOf(l) == 4 and std.mem.startsWith(u8, l[4..], "default: ")) {
                    inputs.items[inputs.items.len - 1].default = unquote(l[4 + "default: ".len ..]);
                }
            },
            .runs => {
                if (indentOf(l) == 4 and std.mem.startsWith(u8, l[4..], "- ")) {
                    try steps.append(ar, .{ .name = "", .env = &.{}, .run = null });
                    // A step's first key may sit on the `- ` line.
                    if (std.mem.startsWith(u8, l[6..], "name: ")) steps.items[steps.items.len - 1].name = l[6 + "name: ".len ..];
                    continue;
                }
                if (steps.items.len == 0) continue;
                const s = &steps.items[steps.items.len - 1];
                if (indentOf(l) != 6) continue;
                const key = l[6..];
                if (std.mem.startsWith(u8, key, "name: ")) {
                    s.name = key["name: ".len..];
                } else if (std.mem.eql(u8, key, "env:")) {
                    var env = std.ArrayList(EnvVar).empty;
                    while (i + 1 < ls.len and indentOf(ls[i + 1]) == 8 and ls[i + 1].len > 8) : (i += 1) {
                        const e = ls[i + 1][8..];
                        const colon = std.mem.indexOf(u8, e, ": ") orelse return error.BadEnvLine;
                        const value = e[colon + 2 ..];
                        try env.append(ar, .{ .name = e[0..colon], .input = inputRef(value), .literal = value });
                    }
                    s.env = env.items;
                } else if (std.mem.eql(u8, key, "run: |")) {
                    var body = std.ArrayList(u8).empty;
                    while (i + 1 < ls.len and (ls[i + 1].len == 0 or indentOf(ls[i + 1]) >= 8)) : (i += 1) {
                        const b = ls[i + 1];
                        if (b.len > 0) try body.appendSlice(ar, b[8..]);
                        try body.append(ar, '\n');
                    }
                    s.run = body.items;
                }
            },
        }
    }
    return .{ .inputs = inputs.items, .steps = steps.items, .runs = text[runs_at orelse return error.NoRuns ..] };
}

pub fn loadAction(ar: std.mem.Allocator) !Action {
    const work = try std.process.getEnvVarOwned(ar, "KOMIRA_TEST_WORK");
    const path = try std.fs.path.join(ar, &.{ work, "action.yml" });
    const text = try std.fs.cwd().readFileAlloc(ar, path, 1 << 20);
    return parse(ar, text);
}

pub fn step(action: Action, name: []const u8) !Step {
    for (action.steps) |s| if (std.mem.eql(u8, s.name, name)) return s;
    std.debug.print("action.yml has no step named '{s}'\n", .{name});
    return error.NoSuchStep;
}

pub const Value = struct { name: []const u8, value: []const u8 };

pub const Outcome = struct {
    /// The exit status of the first step that failed, or 0.
    code: u8,
    out: []const u8,
    /// $HOME/.buckconfig.d/farm.buckconfig, or null when none was written.
    buckconfig: ?[]const u8,
    /// $HOME/darwin.buckconfig, the file a case names as darwin-config-file
    /// (`@HOME@/darwin.buckconfig`), or null when none was written.
    darwin_file: ?[]const u8,
    /// The arguments of the last `curl` call, one per line, when the case's
    /// stand-in for curl was called; null when it never was.
    curl_args: ?[]const u8 = null,
};

/// A case's value may name the case's own HOME as `@HOME@`: an absolute path the
/// case cannot know in advance.
const HOME_TOKEN = "@HOME@";

/// The required inputs of every case; a case's values replace or add to them.
const BASE = [_]Value{
    .{ .name = "ts-client-id", .value = "client-id" },
    .{ .name = "ts-audience", .value = "audience" },
    .{ .name = "farm-address", .value = "grpc://re.example.com:8980" },
    .{ .name = "farm-instance", .value = "main" },
    .{ .name = "farm-properties", .value = "OSFamily=Linux,pool=linux" },
};

pub fn valueOf(action: Action, values: []const Value, name: []const u8) ![]const u8 {
    var i = values.len;
    while (i > 0) {
        i -= 1;
        if (std.mem.eql(u8, values[i].name, name)) return values[i].value;
    }
    for (BASE) |v| if (std.mem.eql(u8, v.name, name)) return v.value;
    for (action.inputs) |in| if (std.mem.eql(u8, in.name, name)) return in.default orelse "";
    std.debug.print("a step reads input '{s}', which action.yml does not declare\n", .{name});
    return error.UndeclaredInput;
}

/// What a case adds to the runner it stands for: shell functions prepended to
/// each step's script (a stand-in for a command), and variables of the job's
/// environment, which reach a step without its `env:` (GitHub sets
/// ACTIONS_ID_TOKEN_REQUEST_URL and ACTIONS_ID_TOKEN_REQUEST_TOKEN there).
pub const Runner = struct {
    stubs: []const u8 = "",
    env: []const Value = &.{},
};

/// Runs the check, then the writer, as the runner would (bash -e there,
/// busybox sh -e here: the scripts are POSIX sh), in a HOME of its own.
fn runAction(ar: std.mem.Allocator, values: []const Value) !Outcome {
    return runActionOn(ar, values, .{});
}

pub fn runActionOn(ar: std.mem.Allocator, values: []const Value, runner: Runner) !Outcome {
    const action = try loadAction(ar);
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const home = try tmp.dir.realpathAlloc(ar, ".");
    var out = std.ArrayList(u8).empty;
    for ([_][]const u8{ CHECK, WRITE }) |name| {
        const s = try step(action, name);
        var env = std.process.EnvMap.init(ar);
        try env.put("PATH", try std.process.getEnvVarOwned(ar, "PATH"));
        try env.put("HOME", home);
        for (runner.env) |e| try env.put(e.name, e.value);
        for (s.env) |e| {
            const v = if (e.input) |in| try valueOf(action, values, in) else e.literal;
            try env.put(e.name, try std.mem.replaceOwned(u8, ar, v, HOME_TOKEN, home));
        }
        const r = try std.process.Child.run(.{
            .allocator = ar,
            .argv = &.{ "sh", "-e", "-c", try std.mem.concat(ar, u8, &.{ runner.stubs, s.run.? }) },
            .env_map = &env,
        });
        try out.appendSlice(ar, r.stdout);
        try out.appendSlice(ar, r.stderr);
        const code: u8 = switch (r.term) {
            .Exited => |c| c,
            else => 255,
        };
        if (code != 0) return .{ .code = code, .out = out.items, .buckconfig = readBuckconfig(ar, tmp.dir), .darwin_file = readDarwinFile(ar, tmp.dir), .curl_args = readCurlArgs(ar, tmp.dir) };
    }
    return .{ .code = 0, .out = out.items, .buckconfig = readBuckconfig(ar, tmp.dir), .darwin_file = readDarwinFile(ar, tmp.dir), .curl_args = readCurlArgs(ar, tmp.dir) };
}

fn readCurlArgs(ar: std.mem.Allocator, home: std.fs.Dir) ?[]const u8 {
    return home.readFileAlloc(ar, "curl.args", 1 << 20) catch null;
}

fn readBuckconfig(ar: std.mem.Allocator, home: std.fs.Dir) ?[]const u8 {
    return home.readFileAlloc(ar, ".buckconfig.d/farm.buckconfig", 1 << 20) catch null;
}

fn readDarwinFile(ar: std.mem.Allocator, home: std.fs.Dir) ?[]const u8 {
    return home.readFileAlloc(ar, "darwin.buckconfig", 1 << 20) catch null;
}

fn expectWritten(values: []const Value, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const o = try runAction(arena.allocator(), values);
    if (o.code != 0) std.debug.print("the action failed ({d}):\n{s}\n", .{ o.code, o.out });
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expectEqualStrings(want, o.buckconfig orelse "<no buckconfig written>");
    try t.expect(o.darwin_file == null);
}

/// The machine buckconfig and the file of the macOS keys, each compared whole.
fn expectWrittenApart(values: []const Value, want: []const u8, want_darwin: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const o = try runAction(arena.allocator(), values);
    if (o.code != 0) std.debug.print("the action failed ({d}):\n{s}\n", .{ o.code, o.out });
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expectEqualStrings(want, o.buckconfig orelse "<no buckconfig written>");
    try t.expectEqualStrings(want_darwin, o.darwin_file orelse "<no macOS file written>");
}

pub fn expectRefused(values: []const Value, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const o = try runAction(arena.allocator(), values);
    if (o.code != 1 or std.mem.indexOf(u8, o.out, message) == null)
        std.debug.print("want exit 1 and '{s}'; got exit {d}:\n{s}\n", .{ message, o.code, o.out });
    try t.expectEqual(@as(u8, 1), o.code);
    try t.expect(std.mem.indexOf(u8, o.out, "::error title=farm-connect::") != null);
    try t.expect(std.mem.indexOf(u8, o.out, message) != null);
    try t.expect(o.buckconfig == null);
    try t.expect(o.darwin_file == null);
}

pub const LINUX_ONLY =
    \\[buck2_re_client]
    \\  engine_address = grpc://re.example.com:8980
    \\  action_cache_address = grpc://re.example.com:8980
    \\  cas_address = grpc://re.example.com:8980
    \\  instance_name = main
    \\  cas_ttl_secs = 300
    \\  tls = false
    \\  execution_concurrency_limit = 256
    \\  grpc_keepalive_timeout_secs = 120
    \\  max_concurrent_uploads_per_action = 4
    \\[komira_re]
    \\  linux_x86_64_properties = OSFamily=Linux,pool=linux
    \\
;

// ---- what the action writes ----------------------------------------------

test "the required inputs alone: the linux-only, plain-text buckconfig" {
    try expectWritten(&.{}, LINUX_ONLY);
}

test "macOS properties and hosts: both keys under [komira_re], after the linux set" {
    try expectWritten(&.{
        .{ .name = "darwin-properties", .value = "OSFamily=Darwin,label.pool=mac" },
        .{ .name = "darwin-macos-hosts", .value = "26.5-0123456789abcdef 27.0-fedcba9876543210" },
        .{ .name = "execution-concurrency-limit", .value = "64" },
    },
        \\[buck2_re_client]
        \\  engine_address = grpc://re.example.com:8980
        \\  action_cache_address = grpc://re.example.com:8980
        \\  cas_address = grpc://re.example.com:8980
        \\  instance_name = main
        \\  cas_ttl_secs = 300
        \\  tls = false
        \\  execution_concurrency_limit = 64
        \\  grpc_keepalive_timeout_secs = 120
        \\  max_concurrent_uploads_per_action = 4
        \\[komira_re]
        \\  linux_x86_64_properties = OSFamily=Linux,pool=linux
        \\  darwin_arm64_properties = OSFamily=Darwin,label.pool=mac
        \\  darwin_macos_hosts = 26.5-0123456789abcdef 27.0-fedcba9876543210
        \\
    );
}

test "macOS library directories: written verbatim after the hosts, spaces and colons kept" {
    try expectWritten(&.{
        .{ .name = "darwin-properties", .value = "OSFamily=Darwin,label.pool=mac" },
        .{ .name = "darwin-macos-hosts", .value = "26.5-0123456789abcdef" },
        .{ .name = "macos-library-dirs", .value = "/opt/homebrew/lib:/usr/local/opt/lz4/lib /opt/other" },
    },
        \\[buck2_re_client]
        \\  engine_address = grpc://re.example.com:8980
        \\  action_cache_address = grpc://re.example.com:8980
        \\  cas_address = grpc://re.example.com:8980
        \\  instance_name = main
        \\  cas_ttl_secs = 300
        \\  tls = false
        \\  execution_concurrency_limit = 256
        \\  grpc_keepalive_timeout_secs = 120
        \\  max_concurrent_uploads_per_action = 4
        \\[komira_re]
        \\  linux_x86_64_properties = OSFamily=Linux,pool=linux
        \\  darwin_arm64_properties = OSFamily=Darwin,label.pool=mac
        \\  darwin_macos_hosts = 26.5-0123456789abcdef
        \\  macos_library_dirs = /opt/homebrew/lib:/usr/local/opt/lz4/lib /opt/other
        \\
    );
}

test "macOS properties and hosts without library directories write no macos_library_dirs" {
    try expectWritten(&.{
        .{ .name = "darwin-properties", .value = "OSFamily=Darwin,label.pool=mac" },
        .{ .name = "darwin-macos-hosts", .value = "26.5-0123456789abcdef" },
        .{ .name = "macos-library-dirs", .value = "" },
    },
        \\[buck2_re_client]
        \\  engine_address = grpc://re.example.com:8980
        \\  action_cache_address = grpc://re.example.com:8980
        \\  cas_address = grpc://re.example.com:8980
        \\  instance_name = main
        \\  cas_ttl_secs = 300
        \\  tls = false
        \\  execution_concurrency_limit = 256
        \\  grpc_keepalive_timeout_secs = 120
        \\  max_concurrent_uploads_per_action = 4
        \\[komira_re]
        \\  linux_x86_64_properties = OSFamily=Linux,pool=linux
        \\  darwin_arm64_properties = OSFamily=Darwin,label.pool=mac
        \\  darwin_macos_hosts = 26.5-0123456789abcdef
        \\
    );
}

test "macOS loopback pairs: written verbatim after the macOS keys" {
    try expectWritten(&.{
        .{ .name = "darwin-properties", .value = "OSFamily=Darwin,label.pool=mac" },
        .{ .name = "darwin-macos-hosts", .value = "26.5-0123456789abcdef" },
        .{ .name = "darwin-loopback-properties", .value = "net=loopback,x=1" },
    },
        \\[buck2_re_client]
        \\  engine_address = grpc://re.example.com:8980
        \\  action_cache_address = grpc://re.example.com:8980
        \\  cas_address = grpc://re.example.com:8980
        \\  instance_name = main
        \\  cas_ttl_secs = 300
        \\  tls = false
        \\  execution_concurrency_limit = 256
        \\  grpc_keepalive_timeout_secs = 120
        \\  max_concurrent_uploads_per_action = 4
        \\[komira_re]
        \\  linux_x86_64_properties = OSFamily=Linux,pool=linux
        \\  darwin_arm64_properties = OSFamily=Darwin,label.pool=mac
        \\  darwin_macos_hosts = 26.5-0123456789abcdef
        \\  darwin_arm64_loopback_properties = net=loopback,x=1
        \\
    );
}

test "a macOS config file: the machine buckconfig is the linux-only one, and the file holds the macOS keys alone" {
    try expectWrittenApart(&.{
        .{ .name = "darwin-properties", .value = "OSFamily=Darwin,label.pool=mac" },
        .{ .name = "darwin-macos-hosts", .value = "26.5-0123456789abcdef 27.0-fedcba9876543210" },
        .{ .name = "macos-library-dirs", .value = "/opt/homebrew/lib" },
        .{ .name = "darwin-config-file", .value = HOME_TOKEN ++ "/darwin.buckconfig" },
    }, LINUX_ONLY,
        \\[komira_re]
        \\  darwin_arm64_properties = OSFamily=Darwin,label.pool=mac
        \\  darwin_macos_hosts = 26.5-0123456789abcdef 27.0-fedcba9876543210
        \\  macos_library_dirs = /opt/homebrew/lib
        \\
    );
}

test "a macOS config file without library directories holds no macos_library_dirs" {
    try expectWrittenApart(&.{
        .{ .name = "darwin-properties", .value = "OSFamily=Darwin,label.pool=mac" },
        .{ .name = "darwin-macos-hosts", .value = "26.5-0123456789abcdef" },
        .{ .name = "darwin-config-file", .value = HOME_TOKEN ++ "/darwin.buckconfig" },
    }, LINUX_ONLY,
        \\[komira_re]
        \\  darwin_arm64_properties = OSFamily=Darwin,label.pool=mac
        \\  darwin_macos_hosts = 26.5-0123456789abcdef
        \\
    );
}

test "tls true with no CA file: tls = true and no tls_ca_certs (the system's roots)" {
    try expectWritten(&.{.{ .name = "tls", .value = "true" }},
        \\[buck2_re_client]
        \\  engine_address = grpc://re.example.com:8980
        \\  action_cache_address = grpc://re.example.com:8980
        \\  cas_address = grpc://re.example.com:8980
        \\  instance_name = main
        \\  cas_ttl_secs = 300
        \\  tls = true
        \\  execution_concurrency_limit = 256
        \\  grpc_keepalive_timeout_secs = 120
        \\  max_concurrent_uploads_per_action = 4
        \\[komira_re]
        \\  linux_x86_64_properties = OSFamily=Linux,pool=linux
        \\
    );
}

test "tls false said outright is the default's buckconfig" {
    try expectWritten(&.{.{ .name = "tls", .value = "false" }}, LINUX_ONLY);
}

pub const WITH_BATCH =
    \\[buck2_re_client]
    \\  engine_address = grpc://re.example.com:8980
    \\  action_cache_address = grpc://re.example.com:8980
    \\  cas_address = grpc://re.example.com:8980
    \\  instance_name = main
    \\  cas_ttl_secs = 300
    \\  tls = false
    \\  execution_concurrency_limit = 256
    \\  grpc_keepalive_timeout_secs = 120
    \\  max_concurrent_uploads_per_action = 4
    \\  http_headers = x-kbf-qos:batch
    \\[komira_re]
    \\  linux_x86_64_properties = OSFamily=Linux,pool=linux
    \\
;

test "farm-qos batch writes the x-kbf-qos header under [buck2_re_client], and nothing else changes" {
    try expectWritten(&.{.{ .name = "farm-qos", .value = "batch" }}, WITH_BATCH);
}

test "farm-qos ci writes the ci header, and an empty farm-qos writes none" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ci = try std.mem.replaceOwned(u8, arena.allocator(), WITH_BATCH, "qos:batch", "qos:ci");
    try expectWritten(&.{.{ .name = "farm-qos", .value = "ci" }}, ci);
    try expectWritten(&.{.{ .name = "farm-qos", .value = "" }}, LINUX_ONLY);
}

test "a farm-qos that is neither ci nor batch is refused" {
    for ([_][]const u8{ "interactive", "urgent", "Batch", "batch,ci", "batch ", " batch" }) |bad| {
        try expectRefused(&.{.{ .name = "farm-qos", .value = bad }}, "farm-qos is neither ci nor batch");
    }
}

test "tls true with a CA file: tls_ca_certs names that path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "ca.pem", .data = "not parsed by the action\n" });
    const ca = try tmp.dir.realpathAlloc(ar, "ca.pem");
    const want = try std.fmt.allocPrint(ar,
        \\[buck2_re_client]
        \\  engine_address = grpc://re.example.com:8980
        \\  action_cache_address = grpc://re.example.com:8980
        \\  cas_address = grpc://re.example.com:8980
        \\  instance_name = main
        \\  cas_ttl_secs = 300
        \\  tls = true
        \\  tls_ca_certs = {s}
        \\  execution_concurrency_limit = 256
        \\  grpc_keepalive_timeout_secs = 120
        \\  max_concurrent_uploads_per_action = 4
        \\[komira_re]
        \\  linux_x86_64_properties = OSFamily=Linux,pool=linux
        \\
    , .{ca});
    try expectWritten(&.{ .{ .name = "tls", .value = "true" }, .{ .name = "tls-ca-certs", .value = ca } }, want);
}

// ---- what the action refuses ---------------------------------------------

test "macOS properties without hosts are refused" {
    try expectRefused(&.{.{ .name = "darwin-properties", .value = "OSFamily=Darwin" }}, "darwin-properties is set but darwin-macos-hosts is empty");
}

test "macOS hosts without properties are refused" {
    try expectRefused(&.{.{ .name = "darwin-macos-hosts", .value = "26.5-0123456789abcdef" }}, "darwin-macos-hosts is set but darwin-properties is empty");
}

test "a macOS set equal to the linux set is refused" {
    try expectRefused(&.{
        .{ .name = "darwin-properties", .value = "OSFamily=Linux,pool=linux" },
        .{ .name = "darwin-macos-hosts", .value = "26.5-0123456789abcdef" },
    }, "darwin-properties equals farm-properties");
}

test "macOS library directories without a macOS set are refused" {
    try expectRefused(&.{.{ .name = "macos-library-dirs", .value = "/opt/homebrew/lib" }}, "macos-library-dirs is set but darwin-properties is empty");
}

test "a relative, $-holding or empty macOS library directory list is refused" {
    const mac = [_]Value{
        .{ .name = "darwin-properties", .value = "OSFamily=Darwin" },
        .{ .name = "darwin-macos-hosts", .value = "26.5-0123456789abcdef" },
    };
    try expectRefused(&(mac ++ [_]Value{.{ .name = "macos-library-dirs", .value = "lib" }}), "macos-library-dirs holds 'lib', which is not an absolute directory");
    try expectRefused(&(mac ++ [_]Value{.{ .name = "macos-library-dirs", .value = "/opt/homebrew/lib:../lib" }}), "holds '../lib'");
    try expectRefused(&(mac ++ [_]Value{.{ .name = "macos-library-dirs", .value = "/opt/$HOME/lib" }}), "macos-library-dirs holds a $");
    try expectRefused(&(mac ++ [_]Value{.{ .name = "macos-library-dirs", .value = ": :" }}), "macos-library-dirs is set but names no directory");
}

test "macOS loopback pairs without a macOS set are refused" {
    try expectRefused(&.{.{ .name = "darwin-loopback-properties", .value = "net=loopback" }}, "darwin-loopback-properties is set but darwin-properties is empty");
}

test "macOS loopback pairs that are not key=value pairs are refused" {
    const mac = [_]Value{
        .{ .name = "darwin-properties", .value = "OSFamily=Darwin" },
        .{ .name = "darwin-macos-hosts", .value = "26.5-0123456789abcdef" },
    };
    try expectRefused(&(mac ++ [_]Value{.{ .name = "darwin-loopback-properties", .value = "loopback" }}), "darwin-loopback-properties holds 'loopback', which is no key=value pair");
    try expectRefused(&(mac ++ [_]Value{.{ .name = "darwin-loopback-properties", .value = "net=loopback,,x=1" }}), "is not key=value pairs separated by commas");
    try expectRefused(&(mac ++ [_]Value{.{ .name = "darwin-loopback-properties", .value = "=loopback" }}), "is not key=value pairs separated by commas");
    try expectRefused(&(mac ++ [_]Value{.{ .name = "darwin-loopback-properties", .value = "net=" }}), "is not key=value pairs separated by commas");
}

test "a macOS config file without a macOS set is refused" {
    try expectRefused(&.{.{ .name = "darwin-config-file", .value = HOME_TOKEN ++ "/darwin.buckconfig" }}, "darwin-config-file is set but darwin-properties is empty");
}

test "a relative or $-holding macOS config file is refused" {
    const mac = [_]Value{
        .{ .name = "darwin-properties", .value = "OSFamily=Darwin,label.pool=mac" },
        .{ .name = "darwin-macos-hosts", .value = "26.5-0123456789abcdef" },
    };
    try expectRefused(&(mac ++ [_]Value{.{ .name = "darwin-config-file", .value = "darwin.buckconfig" }}), "darwin-config-file is 'darwin.buckconfig', not an absolute path");
    try expectRefused(&(mac ++ [_]Value{.{ .name = "darwin-config-file", .value = "/opt/$HOME/darwin.buckconfig" }}), "darwin-config-file holds a $");
}

test "tls neither true nor false is refused, the empty string included" {
    try expectRefused(&.{.{ .name = "tls", .value = "yes" }}, "tls is 'yes', not true or false");
    try expectRefused(&.{.{ .name = "tls", .value = "" }}, "tls is '', not true or false");
    try expectRefused(&.{.{ .name = "tls", .value = "True" }}, "not true or false");
}

test "a CA file with tls false is refused" {
    try expectRefused(&.{.{ .name = "tls-ca-certs", .value = "/etc/hostname" }}, "tls-ca-certs is set but tls is false");
}

test "a relative CA path is refused" {
    try expectRefused(&.{ .{ .name = "tls", .value = "true" }, .{ .name = "tls-ca-certs", .value = "ca.pem" } }, "tls-ca-certs is not an absolute path");
}

test "a CA path holding $ is refused" {
    try expectRefused(&.{ .{ .name = "tls", .value = "true" }, .{ .name = "tls-ca-certs", .value = "/$HOME/ca.pem" } }, "tls-ca-certs holds a $");
}

test "a CA path that is missing, or a directory, is refused" {
    try expectRefused(&.{ .{ .name = "tls", .value = "true" }, .{ .name = "tls-ca-certs", .value = "/nonexistent/ca.pem" } }, "tls-ca-certs is not a readable file on this runner");
    try expectRefused(&.{ .{ .name = "tls", .value = "true" }, .{ .name = "tls-ca-certs", .value = "/" } }, "tls-ca-certs is not a readable file on this runner");
}

test "a line break or carriage return in any value written is refused" {
    const msg = "an input holds a line break";
    const names = [_][]const u8{ "farm-address", "farm-instance", "farm-properties", "darwin-properties", "darwin-macos-hosts", "macos-library-dirs", "darwin-loopback-properties", "darwin-config-file", "tls", "tls-ca-certs", "farm-qos", "run-token" };
    for (names) |name| {
        // The macOS pair is given whole, so only the line break can be refused.
        try expectRefused(&.{
            .{ .name = "darwin-properties", .value = "OSFamily=Darwin" },
            .{ .name = "darwin-macos-hosts", .value = "26.5-0123456789abcdef" },
            .{ .name = name, .value = "x\n[buck2_re_client]\n  tls = false" },
        }, msg);
        try expectRefused(&.{
            .{ .name = "darwin-properties", .value = "OSFamily=Darwin" },
            .{ .name = "darwin-macos-hosts", .value = "26.5-0123456789abcdef" },
            .{ .name = name, .value = "x\r" },
        }, msg);
    }
}

test "an empty required input is refused by name" {
    try expectRefused(&.{.{ .name = "farm-address", .value = "" }}, "these repository variables are empty: FARM_ADDRESS");
    try expectRefused(&.{.{ .name = "farm-properties", .value = "" }}, "FARM_LINUX_X86_64_PROPERTIES");
}

test "a concurrency limit that is not a number is refused" {
    try expectRefused(&.{.{ .name = "execution-concurrency-limit", .value = "64x" }}, "execution-concurrency-limit is not a number");
}

test "farm-wait-minutes bounds the wait only: the machine buckconfig carries no section of the CI's own" {
    try t.expect(std.mem.indexOf(u8, LINUX_ONLY, "[komira_ci]") == null);
    try expectWritten(&.{.{ .name = "farm-wait-minutes", .value = "45" }}, LINUX_ONLY);
    try expectWritten(&.{.{ .name = "farm-wait-minutes", .value = "120" }}, LINUX_ONLY);
}

test "a farm-wait-minutes that is not a whole number from 1 to 120 is refused" {
    for ([_][]const u8{ "", "0", "121", "600", "20m", "-1", "1.5", "07", " 5", "5 " }) |bad| {
        try expectRefused(&.{.{ .name = "farm-wait-minutes", .value = bad }}, "not a whole number of minutes from 1 to 120");
    }
}

// The cases of the step that waits for the farm, on a clock of their own.
test {
    _ = @import("probe_test.zig");
}

// The cases of the macOS loopback set that a workflow step passing the macOS worker set passes too.
test {
    _ = @import("darwin_loopback_test.zig");
}

// The cases of the run token, with a stand-in for curl.
test {
    _ = @import("run_token_test.zig");
}

// ---- the shape of the action ---------------------------------------------

test "the steps run in this order: the check comes before the tailnet join" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const action = try loadAction(arena.allocator());
    const want = [_][]const u8{ CHECK, JOIN, PROBE, WRITE };
    try t.expectEqual(want.len, action.steps.len);
    for (want, action.steps) |w, s| try t.expectEqualStrings(w, s.name);
}

test "no run script holds a ${{ }} expression: inputs arrive through env only" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const action = try loadAction(arena.allocator());
    var scripts: usize = 0;
    for (action.steps) |s| {
        const r = s.run orelse continue;
        scripts += 1;
        if (std.mem.indexOf(u8, r, "${{") != null) std.debug.print("step '{s}' has an expression in its script\n", .{s.name});
        try t.expect(std.mem.indexOf(u8, r, "${{") == null);
    }
    try t.expectEqual(@as(usize, 3), scripts);
}

/// The 1-based lines of `text` whose value, at a key of `inputs:` (`description:`,
/// `default:`, `required:`), is a plain YAML scalar holding `: ` or ` #`: GitHub
/// refuses such a manifest ("mapping values are not allowed") before any step runs,
/// or cuts the value at the comment.
fn plainValueFaults(ar: std.mem.Allocator, text: []const u8) ![]const usize {
    var faults = std.ArrayList(usize).empty;
    var in_inputs = false;
    var it = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (it.next()) |l| {
        n += 1;
        if (l.len > 0 and l[0] != ' ' and l[0] != '#') in_inputs = std.mem.eql(u8, l, "inputs:");
        if (!in_inputs or indentOf(l) != 4) continue;
        const colon = std.mem.indexOf(u8, l, ": ") orelse continue;
        const value = l[colon + 2 ..];
        if (value.len == 0 or value[0] == '"' or value[0] == '\'' or value[0] == '|' or value[0] == '>') continue;
        if (std.mem.indexOf(u8, value, ": ") != null or std.mem.indexOf(u8, value, " #") != null or std.mem.endsWith(u8, value, ":"))
            try faults.append(ar, n);
    }
    return faults.items;
}

test "a plain input value holding `: ` or ` #` is a fault; a quoted or block one is not" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try plainValueFaults(arena.allocator(),
        \\inputs:
        \\  a:
        \\    description: Needs `id-token: write`, which the join needs.
        \\    required: false
        \\  b:
        \\    description: "Needs `id-token: write`."
        \\    default: x # a comment
        \\  c:
        \\    description: >-
        \\      Needs `id-token: write`.
        \\    default: "false"
        \\runs:
        \\  steps:
        \\    - run: echo "a: b"
        \\
    );
    try t.expectEqualSlices(usize, &.{ 3, 7 }, got);
}

test "action.yml's inputs hold no plain value that GitHub would refuse or cut" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try std.fs.cwd().readFileAlloc(ar, try std.fs.path.join(ar, &.{ try std.process.getEnvVarOwned(ar, "KOMIRA_TEST_WORK"), "action.yml" }), 1 << 20);
    const faults = try plainValueFaults(ar, text);
    for (faults) |f| std.debug.print("action.yml:{d}: a plain value holds `: ` or ` #`; quote it or reword it\n", .{f});
    try t.expectEqual(@as(usize, 0), faults.len);
}

test "every input is used, and every use names a declared input" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const action = try loadAction(ar);
    // Every input the file declares is read: one `description:` per input.
    const text = try std.fs.cwd().readFileAlloc(ar, try std.fs.path.join(ar, &.{ try std.process.getEnvVarOwned(ar, "KOMIRA_TEST_WORK"), "action.yml" }), 1 << 20);
    const declared_inputs = text[std.mem.indexOf(u8, text, "\ninputs:\n").? .. std.mem.indexOf(u8, text, "\nruns:\n").?];
    try t.expect(action.inputs.len > 0);
    try t.expectEqual(std.mem.count(u8, declared_inputs, "\n    description: "), action.inputs.len);
    for (action.inputs) |in| {
        const use = try std.fmt.allocPrint(ar, "${{{{ inputs.{s} }}}}", .{in.name});
        if (std.mem.indexOf(u8, action.runs, use) == null) std.debug.print("input '{s}' is never used\n", .{in.name});
        try t.expect(std.mem.indexOf(u8, action.runs, use) != null);
    }
    var rest = action.runs;
    var uses: usize = 0;
    while (std.mem.indexOf(u8, rest, "inputs.")) |at| {
        rest = rest[at + "inputs.".len ..];
        const end = std.mem.indexOfAny(u8, rest, " }\n") orelse rest.len;
        uses += 1;
        var declared = false;
        for (action.inputs) |in| declared = declared or std.mem.eql(u8, in.name, rest[0..end]);
        if (!declared) std.debug.print("inputs.{s} is not declared\n", .{rest[0..end]});
        try t.expect(declared);
    }
    try t.expect(uses >= action.inputs.len);
}

// ---- the workflows that call the action ----------------------------------

const ACTION_REF = "./.github/actions/farm-connect";
const TLS_VALUE = "${{ vars.FARM_TLS || 'false' }}";
/// The workflows whose farm steps run at the lower class (the release, the macOS build of the
/// release, the publish of the Python package's two wheels and the publish of the npm packages), and
/// the class.
const RELEASE_WORKFLOW = "release.yml";
const RELEASE_MACOS_WORKFLOW = "release-macos.yml";
const PYPI_WORKFLOW = "pypi.yml";
const NPM_WORKFLOW = "npm.yml";
fn isReleaseWorkflow(file: []const u8) bool {
    return std.mem.eql(u8, file, RELEASE_WORKFLOW) or std.mem.eql(u8, file, RELEASE_MACOS_WORKFLOW) or std.mem.eql(u8, file, PYPI_WORKFLOW) or std.mem.eql(u8, file, NPM_WORKFLOW);
}
const RELEASE_QOS = "batch";
/// The one workflow whose farm step sends the run token, and the value it passes: the
/// token on a merge group's run only.
const PR_WORKFLOW = "pr.yml";
const RUN_TOKEN_VALUE = "${{ github.event_name == 'merge_group' }}";

pub const Caller = struct {
    /// 1-based line of the step's `uses:`.
    line: usize,
    /// The value of `tls:` under the step's `with:`, or null when it has none.
    tls: ?[]const u8,
    /// The value of `farm-qos:` under the step's `with:`, or null when it has none.
    qos: ?[]const u8 = null,
    /// The value of `run-token:` under the step's `with:`, or null when it has none.
    run_token: ?[]const u8 = null,
    /// The value of `darwin-properties:` under the step's `with:`, or null when it has none.
    darwin: ?[]const u8 = null,
    /// The value of `darwin-loopback-properties:` under the step's `with:`, or null when it has none.
    darwin_loopback: ?[]const u8 = null,
    /// 1-based line of that `darwin-loopback-properties:`, or 0 when the step has none.
    darwin_loopback_line: usize = 0,
};

pub const Callers = struct {
    callers: []const Caller,
    /// 1-based lines that name the action but are no step's `uses:` of it
    /// (comments excluded): a caller this reader cannot see.
    unread: []const usize,
};

fn trimRight(s: []const u8) []const u8 {
    return std.mem.trimRight(u8, s, " \t\r");
}

fn isComment(l: []const u8) bool {
    const rest = l[indentOf(l)..];
    return rest.len > 0 and rest[0] == '#';
}

fn isBlank(l: []const u8) bool {
    return trimRight(l).len == 0;
}

/// Whether `l` names the farm-connect action: `actions/farm-connect` not
/// followed by a character of a longer name (`farm-connect-other`).
fn mentionsAction(l: []const u8) bool {
    const needle = "actions/farm-connect";
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, l, from, needle)) |at| {
        const after = at + needle.len;
        if (after == l.len) return true;
        const c = l[after];
        if (!(std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.')) return true;
        from = after;
    }
    return false;
}

fn unquoteAny(v: []const u8) []const u8 {
    if (v.len >= 2 and (v[0] == '"' or v[0] == '\'') and v[v.len - 1] == v[0]) return v[1 .. v.len - 1];
    return v;
}

/// The steps of a workflow that use the farm-connect action. A step is a
/// block-style sequence item (`- `); its `uses:` is on the `- ` line or a key
/// of the item; its `with:` is a key of the same item, a block mapping whose
/// entries are one indent deeper.
pub fn farmConnectCallers(ar: std.mem.Allocator, text: []const u8) !Callers {
    var lines = std.ArrayList([]const u8).empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| try lines.append(ar, l);
    const ls = lines.items;

    var callers = std.ArrayList(Caller).empty;
    var unread = std.ArrayList(usize).empty;
    for (ls, 0..) |l, i| {
        if (isComment(l) or !mentionsAction(l)) continue;
        const ind = indentOf(l);
        var rest = l[ind..];
        var dash = false;
        if (std.mem.startsWith(u8, rest, "- ")) {
            dash = true;
            rest = rest[2..];
        }
        const key_ind = if (dash) ind + 2 else ind;
        const value = if (std.mem.startsWith(u8, rest, "uses: ")) unquoteAny(trimRight(rest["uses: ".len..])) else "";
        if (!(std.mem.eql(u8, value, ACTION_REF) or std.mem.eql(u8, value, ACTION_REF ++ "/")) or key_ind < 2) {
            try unread.append(ar, i + 1);
            continue;
        }
        // The item's `- ` line: this line, or the nearest line above at the
        // item's indent that opens one.
        var start = i;
        if (!dash) {
            var found = false;
            var j = i;
            while (j > 0) {
                j -= 1;
                const p = ls[j];
                if (isBlank(p) or isComment(p)) continue;
                if (indentOf(p) == key_ind - 2 and std.mem.startsWith(u8, p[key_ind - 2 ..], "- ")) {
                    start = j;
                    found = true;
                    break;
                }
                if (indentOf(p) < key_ind) break;
            }
            if (!found) {
                try unread.append(ar, i + 1);
                continue;
            }
        }
        // The item ends at the next line indented no deeper than its `- `.
        var end = start + 1;
        while (end < ls.len and (isBlank(ls[end]) or isComment(ls[end]) or indentOf(ls[end]) >= key_ind)) end += 1;
        var tls: ?[]const u8 = null;
        var qos: ?[]const u8 = null;
        var run_token: ?[]const u8 = null;
        var darwin: ?[]const u8 = null;
        var darwin_loopback: ?[]const u8 = null;
        var darwin_loopback_line: usize = 0;
        var k = start;
        while (k < end) : (k += 1) {
            const kl = ls[k];
            // The `- ` line's key starts after the dash; any other key of
            // the item sits at the same indent.
            if (k != start and (indentOf(kl) != key_ind or isComment(kl))) continue;
            if (!std.mem.eql(u8, trimRight(kl[key_ind..]), "with:")) continue;
            var m = k + 1;
            var entry_ind: ?usize = null;
            while (m < end) : (m += 1) {
                const ml = ls[m];
                if (isBlank(ml) or isComment(ml)) continue;
                if (indentOf(ml) <= key_ind) break;
                if (entry_ind == null) entry_ind = indentOf(ml);
                if (indentOf(ml) != entry_ind.?) continue;
                const e = ml[entry_ind.?..];
                if (std.mem.startsWith(u8, e, "tls: ")) tls = trimRight(e["tls: ".len..]);
                if (std.mem.startsWith(u8, e, "farm-qos: ")) qos = trimRight(e["farm-qos: ".len..]);
                if (std.mem.startsWith(u8, e, "run-token: ")) run_token = trimRight(e["run-token: ".len..]);
                if (std.mem.startsWith(u8, e, "darwin-properties: ")) darwin = trimRight(e["darwin-properties: ".len..]);
                if (std.mem.startsWith(u8, e, "darwin-loopback-properties: ")) {
                    darwin_loopback = trimRight(e["darwin-loopback-properties: ".len..]);
                    darwin_loopback_line = m + 1;
                }
            }
        }
        try callers.append(ar, .{ .line = i + 1, .tls = tls, .qos = qos, .run_token = run_token, .darwin = darwin, .darwin_loopback = darwin_loopback, .darwin_loopback_line = darwin_loopback_line });
    }
    return .{ .callers = callers.items, .unread = unread.items };
}

/// The callers of `text` that do not pass `tls: <TLS_VALUE>`, printed, and
/// the lines naming the action that are no caller; their total.
fn wrongCallers(ar: std.mem.Allocator, file: []const u8, text: []const u8) !struct { callers: usize, wrong: usize } {
    const cs = try farmConnectCallers(ar, text);
    var wrong: usize = 0;
    for (cs.callers) |c| {
        if (c.tls == null or !std.mem.eql(u8, c.tls.?, TLS_VALUE)) {
            wrong += 1;
            std.debug.print("{s}:{d}: the farm-connect step passes tls: {s}; want tls: {s}\n", .{ file, c.line, c.tls orelse "<none>", TLS_VALUE });
        }
        // The release workflow's steps are lowered; no other workflow's step is.
        const want_qos: ?[]const u8 = if (isReleaseWorkflow(file)) RELEASE_QOS else null;
        const same = if (want_qos) |w| (c.qos != null and std.mem.eql(u8, c.qos.?, w)) else c.qos == null;
        if (!same) {
            wrong += 1;
            std.debug.print("{s}:{d}: the farm-connect step passes farm-qos: {s}; want {s}\n", .{ file, c.line, c.qos orelse "<none>", want_qos orelse "no farm-qos" });
        }
        // pr.yml's step sends the run token on a merge group's run; no other step sends it.
        const want_token: ?[]const u8 = if (std.mem.eql(u8, file, PR_WORKFLOW)) RUN_TOKEN_VALUE else null;
        const same_token = if (want_token) |w| (c.run_token != null and std.mem.eql(u8, c.run_token.?, w)) else c.run_token == null;
        if (!same_token) {
            wrong += 1;
            std.debug.print("{s}:{d}: the farm-connect step passes run-token: {s}; want {s}\n", .{ file, c.line, c.run_token orelse "<none>", want_token orelse "no run-token" });
        }
    }
    for (cs.unread) |n| {
        wrong += 1;
        std.debug.print("{s}:{d}: names the farm-connect action outside a step's `uses:`\n", .{ file, n });
    }
    return .{ .callers = cs.callers.len, .wrong = wrong };
}

fn expectCallers(text: []const u8, want: []const Caller, want_unread: []const usize) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try farmConnectCallers(arena.allocator(), text);
    try t.expectEqual(want.len, got.callers.len);
    for (want, got.callers) |w, g| {
        try t.expectEqual(w.line, g.line);
        if (w.tls) |wt| try t.expectEqualStrings(wt, g.tls orelse "<none>") else try t.expect(g.tls == null);
        if (w.qos) |wq| try t.expectEqualStrings(wq, g.qos orelse "<none>") else try t.expect(g.qos == null);
        if (w.run_token) |wr| try t.expectEqualStrings(wr, g.run_token orelse "<none>") else try t.expect(g.run_token == null);
    }
    try t.expectEqualSlices(usize, want_unread, got.unread);
}

test "reader: a caller on its `- uses:` line, and one whose `uses:` follows its name" {
    try expectCallers(
        \\jobs:
        \\  a:
        \\    steps:
        \\      - uses: ./.github/actions/farm-connect
        \\        with:
        \\          farm-address: ${{ vars.FARM_ADDRESS }}
        \\          tls: ${{ vars.FARM_TLS || 'false' }}
        \\      - name: connect
        \\        if: always()
        \\        # a comment between keys
        \\        uses: "./.github/actions/farm-connect/"
        \\        with:
        \\
        \\          tls: ${{ vars.FARM_TLS || 'false' }}   
        \\      - run: true
        \\
    , &.{ .{ .line = 4, .tls = TLS_VALUE }, .{ .line = 11, .tls = TLS_VALUE } }, &.{});
}

test "reader: a caller without tls, and one whose tls is a value of its own" {
    try expectCallers(
        \\    steps:
        \\      - uses: ./.github/actions/farm-connect
        \\        with:
        \\          farm-address: ${{ vars.FARM_ADDRESS }}
        \\      - uses: ./.github/actions/farm-connect
        \\        with:
        \\          tls: ${{ vars.FARM_TLS }}
        \\      - uses: ./.github/actions/farm-connect
        \\
    , &.{ .{ .line = 2, .tls = null }, .{ .line = 5, .tls = "${{ vars.FARM_TLS }}" }, .{ .line = 8, .tls = null } }, &.{});
}

test "reader: tls of the next step, or nested deeper, or outside with:, is not the caller's" {
    try expectCallers(
        \\    steps:
        \\      - uses: ./.github/actions/farm-connect
        \\        with:
        \\          farm-address: ${{ vars.FARM_ADDRESS }}
        \\          other:
        \\            tls: ${{ vars.FARM_TLS || 'false' }}
        \\        env:
        \\          tls: ${{ vars.FARM_TLS || 'false' }}
        \\      - uses: ./.github/actions/other
        \\        with:
        \\          tls: ${{ vars.FARM_TLS || 'false' }}
        \\
    , &.{.{ .line = 2, .tls = null }}, &.{});
}

test "reader: a mention that is no step's uses: is reported, a comment or another action is not" {
    try expectCallers(
        \\# uses: ./.github/actions/farm-connect
        \\    steps:
        \\      - uses: ./.github/actions/farm-connect-other
        \\      - run: echo ./.github/actions/farm-connect
        \\      - uses: ./.github/actions/farm-connect@v1
        \\
    , &.{}, &.{ 4, 5 });
}

test "reader: farm-qos of the step's with: is read, that of the next step, a nested one or env: is not" {
    try expectCallers(
        \\    steps:
        \\      - uses: ./.github/actions/farm-connect
        \\        with:
        \\          tls: ${{ vars.FARM_TLS || 'false' }}
        \\          farm-qos: batch
        \\      - uses: ./.github/actions/farm-connect
        \\        with:
        \\          tls: ${{ vars.FARM_TLS || 'false' }}
        \\          other:
        \\            farm-qos: batch
        \\        env:
        \\          farm-qos: batch
        \\      - uses: ./.github/actions/other
        \\        with:
        \\          farm-qos: batch
        \\
    , &.{ .{ .line = 2, .tls = TLS_VALUE, .qos = "batch" }, .{ .line = 6, .tls = TLS_VALUE } }, &.{});
}

fn wrongIn(file: []const u8, qos_line: []const u8) !usize {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try std.fmt.allocPrint(ar,
        \\    steps:
        \\      - uses: ./.github/actions/farm-connect
        \\        with:
        \\          tls: ${{{{ vars.FARM_TLS || 'false' }}}}
        \\{s}      - run: true
        \\
    , .{qos_line});
    return (try wrongCallers(ar, file, text)).wrong;
}

test "the priority rule: a release.yml, release-macos.yml, pypi.yml or npm.yml step must pass batch, every other workflow's step none" {
    const batch = "          farm-qos: batch\n";
    const ci = "          farm-qos: ci\n";
    // release.yml: batch is right; none, ci or another value is the lower class missing
    try t.expectEqual(@as(usize, 0), try wrongIn("release.yml", batch));
    try t.expectEqual(@as(usize, 0), try wrongIn("release-macos.yml", batch));
    try t.expectEqual(@as(usize, 1), try wrongIn("release-macos.yml", ""));
    try t.expectEqual(@as(usize, 0), try wrongIn("pypi.yml", batch));
    try t.expectEqual(@as(usize, 1), try wrongIn("pypi.yml", ""));
    try t.expectEqual(@as(usize, 1), try wrongIn("pypi.yml", ci));
    try t.expectEqual(@as(usize, 0), try wrongIn("npm.yml", batch));
    try t.expectEqual(@as(usize, 1), try wrongIn("npm.yml", ""));
    try t.expectEqual(@as(usize, 1), try wrongIn("npm.yml", ci));
    try t.expectEqual(@as(usize, 1), try wrongIn("release.yml", ""));
    try t.expectEqual(@as(usize, 1), try wrongIn("release.yml", ci));
    try t.expectEqual(@as(usize, 1), try wrongIn("release.yml", "          farm-qos: interactive\n"));
    // the pull-request check (with its run-token line) and every other workflow: no farm-qos at all
    const token = "          run-token: " ++ RUN_TOKEN_VALUE ++ "\n";
    try t.expectEqual(@as(usize, 0), try wrongIn("pr.yml", token));
    try t.expectEqual(@as(usize, 1), try wrongIn("pr.yml", token ++ batch));
    try t.expectEqual(@as(usize, 1), try wrongIn("pr.yml", token ++ ci));
    for ([_][]const u8{ "main_red.yml", "coverage.yml", "build_system_selftests.yml" }) |file| {
        try t.expectEqual(@as(usize, 0), try wrongIn(file, ""));
        try t.expectEqual(@as(usize, 1), try wrongIn(file, batch));
        try t.expectEqual(@as(usize, 1), try wrongIn(file, ci));
    }
}

test "the priority rule holds each farm-connect step of one workflow: in pypi.yml, a second build job without batch is the one wrong step" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const two = try std.fmt.allocPrint(ar,
        \\    steps:
        \\      - uses: ./.github/actions/farm-connect
        \\        with:
        \\          tls: ${{{{ vars.FARM_TLS || 'false' }}}}
        \\          farm-qos: batch
        \\      - uses: ./.github/actions/farm-connect
        \\        with:
        \\          tls: ${{{{ vars.FARM_TLS || 'false' }}}}
        \\{s}
    , .{"\n"});
    const r = try wrongCallers(ar, "pypi.yml", two);
    try t.expectEqual(@as(usize, 2), r.callers);
    try t.expectEqual(@as(usize, 1), r.wrong);
}

test "reader: run-token of the step's with: is read, that of a nested key or env: is not" {
    try expectCallers(
        \\    steps:
        \\      - uses: ./.github/actions/farm-connect
        \\        with:
        \\          tls: ${{ vars.FARM_TLS || 'false' }}
        \\          run-token: ${{ github.event_name == 'merge_group' }}
        \\      - uses: ./.github/actions/farm-connect
        \\        with:
        \\          tls: ${{ vars.FARM_TLS || 'false' }}
        \\          other:
        \\            run-token: true
        \\        env:
        \\          run-token: true
        \\
    , &.{ .{ .line = 2, .tls = TLS_VALUE, .run_token = RUN_TOKEN_VALUE }, .{ .line = 6, .tls = TLS_VALUE } }, &.{});
}

test "the run-token rule: only pr.yml's step passes run-token, and only as the merge_group expression" {
    const token = "          run-token: " ++ RUN_TOKEN_VALUE ++ "\n";
    const batch = "          farm-qos: batch\n";
    try t.expectEqual(@as(usize, 0), try wrongIn("pr.yml", token));
    // pr.yml without it: a merge group's check would send no token
    try t.expectEqual(@as(usize, 1), try wrongIn("pr.yml", ""));
    // pr.yml with any other value: a pull request's run would send it, or no run would
    for ([_][]const u8{
        "true",
        "false",
        "${{ github.event_name == 'pull_request' }}",
        "${{ 'merge_group' == github.event_name }}",
        "${{ github.event_name != 'merge_group' }}",
        "${{ github.event_name == 'merge_group' || true }}",
    }) |other| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const line = try std.fmt.allocPrint(arena.allocator(), "          run-token: {s}\n", .{other});
        try t.expectEqual(@as(usize, 1), try wrongIn("pr.yml", line));
    }
    // any other workflow: run-token is a fault, the release workflows' batch steps included
    try t.expectEqual(@as(usize, 1), try wrongIn("release.yml", batch ++ token));
    try t.expectEqual(@as(usize, 1), try wrongIn("npm.yml", batch ++ token));
    for ([_][]const u8{ "main_red.yml", "coverage.yml", "build_system_selftests.yml" }) |file| {
        try t.expectEqual(@as(usize, 1), try wrongIn(file, token));
        try t.expectEqual(@as(usize, 1), try wrongIn(file, "          run-token: true\n"));
    }
}

test "every workflow step that uses the action passes tls from FARM_TLS, and farm-qos only in the release workflows" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const work = try std.process.getEnvVarOwned(ar, "KOMIRA_TEST_WORK");
    var dir = try std.fs.cwd().openDir(try std.fs.path.join(ar, &.{ work, "workflows" }), .{ .iterate = true });
    defer dir.close();
    var files: usize = 0;
    var callers: usize = 0;
    var wrong: usize = 0;
    var release_callers: usize = 0;
    var macos_callers: usize = 0;
    var pypi_callers: usize = 0;
    var npm_callers: usize = 0;
    var pr_callers: usize = 0;
    var di = dir.iterate();
    while (try di.next()) |e| {
        if (!std.mem.endsWith(u8, e.name, ".yml")) continue;
        files += 1;
        const text = try dir.readFileAlloc(ar, e.name, 1 << 20);
        const r = try wrongCallers(ar, e.name, text);
        callers += r.callers;
        wrong += r.wrong;
        if (std.mem.eql(u8, e.name, RELEASE_WORKFLOW)) release_callers = r.callers;
        if (std.mem.eql(u8, e.name, RELEASE_MACOS_WORKFLOW)) macos_callers = r.callers;
        if (std.mem.eql(u8, e.name, PYPI_WORKFLOW)) pypi_callers = r.callers;
        if (std.mem.eql(u8, e.name, NPM_WORKFLOW)) npm_callers = r.callers;
        if (std.mem.eql(u8, e.name, PR_WORKFLOW)) pr_callers = r.callers;
    }
    // The staged workflows are read, and the action has callers: a staging
    // or reader fault would otherwise pass with nothing checked.
    try t.expect(files > 0);
    try t.expect(callers > 0);
    // release.yml is read and has its farm steps: with none seen, the priority rule would pass empty.
    try t.expect(release_callers > 0);
    try t.expect(macos_callers > 0);
    // pypi.yml holds the farm-connect steps of both builds, the Linux one and the macOS one
    try t.expect(pypi_callers >= 2);
    // npm.yml holds the farm-connect steps of its build, its test and its macOS job
    try t.expect(npm_callers >= 3);
    // pr.yml is read and has its farm step: with none seen, the run-token rule would pass empty
    try t.expect(pr_callers > 0);
    try t.expectEqual(@as(usize, 0), wrong);
}
