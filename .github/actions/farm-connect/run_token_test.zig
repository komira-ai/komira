//! The cases of farm-connect's run token (`run-token` of action.yml, written by
//! the step `write the farm's machine buckconfig`), part of //:farm_connect_cases
//! (action_test.zig imports this file).
//!
//! The check and the writer run as in action_test.zig, after a shell function
//! that stands in for `curl`, so no case touches the network: it records its
//! arguments, then fails with the case's exit status or prints the case's answer
//! as GitHub's token endpoint would. The job's ACTIONS_ID_TOKEN_REQUEST_URL and
//! ACTIONS_ID_TOKEN_REQUEST_TOKEN, which GitHub sets for a job with
//! `id-token: write`, are the case's own.
//!
//! What the cases catch: `run-token` true writes `x-ci-oidc-token:<token>` on the
//! one `http_headers` line, after `x-kbf-qos:<class>` and a comma when `farm-qos`
//! is given, and asks for the audience `kbf-job-class` with the request token as
//! the bearer; the token is masked before the buckconfig is written and printed
//! nowhere else; `run-token` false or left out makes no request and writes the
//! buckconfig the action wrote before the input existed; a request that fails,
//! an answer with no token or with a value that is not a JWT's characters, and a
//! job without the request variables write no token header and one warning, print
//! nothing of the answer, and succeed; a `run-token` that is not true or false is
//! refused. Each buckconfig is compared whole.

const std = @import("std");
const t = std.testing;
const at = @import("action_test.zig");
const Value = at.Value;
const runActionOn = at.runActionOn;
const expectRefused = at.expectRefused;
const LINUX_ONLY = at.LINUX_ONLY;
const WITH_BATCH = at.WITH_BATCH;

/// curl's stand-in: records its arguments in $HOME/curl.args, then fails with
/// CURL_EXIT, or prints CURL_ANSWER as GitHub's token endpoint answers.
const CURL_STUB =
    \\curl() {
    \\  printf '%s\n' "$@" > "$HOME/curl.args"
    \\  [ "$CURL_EXIT" = 0 ] || return "$CURL_EXIT"
    \\  printf '%s' "$CURL_ANSWER"
    \\}
    \\
;

/// A JWT's three base64url parts, `-` and `_` among them.
const TOKEN = "eyJhbGciOiJSUzI1NiJ9.eyJhdWQiOiJrYmYtam9iLWNsYXNzIn0.c2ln-bmF0_dXJl";
const REQUEST_URL = "https://token.example.com/idtoken?api-version=2.0";
const REQUEST_TOKEN = "request-bearer";

/// The job environment of a job with `id-token: write`, and GitHub's answer.
fn tokenJob(answer: []const u8, exit: []const u8) [4]Value {
    return .{
        .{ .name = "ACTIONS_ID_TOKEN_REQUEST_URL", .value = REQUEST_URL },
        .{ .name = "ACTIONS_ID_TOKEN_REQUEST_TOKEN", .value = REQUEST_TOKEN },
        .{ .name = "CURL_ANSWER", .value = answer },
        .{ .name = "CURL_EXIT", .value = exit },
    };
}

const GOOD_ANSWER = "{\"count\":2000,\"value\":\"" ++ TOKEN ++ "\"}";

const WITH_TOKEN =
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
    \\  http_headers = x-ci-oidc-token:
++ TOKEN ++ "\n" ++
    \\[komira_re]
    \\  linux_x86_64_properties = OSFamily=Linux,pool=linux
    \\
;

fn count(haystack: []const u8, needle: []const u8) usize {
    return std.mem.count(u8, haystack, needle);
}

test "run-token true asks for the kbf-job-class token and writes x-ci-oidc-token on the http_headers line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const o = try runActionOn(arena.allocator(), &.{.{ .name = "run-token", .value = "true" }}, .{ .stubs = CURL_STUB, .env = &tokenJob(GOOD_ANSWER, "0") });
    if (o.code != 0) std.debug.print("the action failed ({d}):\n{s}\n", .{ o.code, o.out });
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expectEqualStrings(WITH_TOKEN, o.buckconfig orelse "<no buckconfig written>");
    // the request: GitHub's URL with the audience added, and the request token as the bearer
    const args = o.curl_args orelse return error.NoTokenRequest;
    try t.expect(std.mem.indexOf(u8, args, "\n" ++ REQUEST_URL ++ "&audience=kbf-job-class\n") != null);
    try t.expect(std.mem.indexOf(u8, args, "\nAuthorization: bearer " ++ REQUEST_TOKEN ++ "\n") != null);
    try t.expectEqual(@as(usize, 0), count(o.out, "::warning"));
}

test "run-token true with farm-qos batch: one http_headers line, x-kbf-qos kept, then the token after a comma" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const want = try std.mem.replaceOwned(u8, ar, WITH_BATCH, "x-kbf-qos:batch\n", "x-kbf-qos:batch,x-ci-oidc-token:" ++ TOKEN ++ "\n");
    try t.expect(!std.mem.eql(u8, want, WITH_BATCH));
    const o = try runActionOn(ar, &.{ .{ .name = "farm-qos", .value = "batch" }, .{ .name = "run-token", .value = "true" } }, .{ .stubs = CURL_STUB, .env = &tokenJob(GOOD_ANSWER, "0") });
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expectEqualStrings(want, o.buckconfig orelse "<no buckconfig written>");
    try t.expectEqual(@as(usize, 1), count(o.buckconfig.?, "http_headers"));
}

test "the token is masked before the buckconfig is written, and printed nowhere else" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const o = try runActionOn(arena.allocator(), &.{.{ .name = "run-token", .value = "true" }}, .{ .stubs = CURL_STUB, .env = &tokenJob(GOOD_ANSWER, "0") });
    try t.expectEqual(@as(u8, 0), o.code);
    const mask = std.mem.indexOf(u8, o.out, "::add-mask::" ++ TOKEN ++ "\n") orelse return error.TokenNotMasked;
    const wrote = std.mem.indexOf(u8, o.out, "wrote the farm's machine buckconfig") orelse return error.NothingWritten;
    try t.expect(mask < wrote);
    try t.expectEqual(@as(usize, 1), count(o.out, TOKEN));
}

test "run-token false or left out makes no request and writes today's buckconfig byte for byte" {
    for ([_][]const Value{ &.{}, &.{.{ .name = "run-token", .value = "false" }} }) |values| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const o = try runActionOn(arena.allocator(), values, .{ .stubs = CURL_STUB, .env = &tokenJob(GOOD_ANSWER, "0") });
        try t.expectEqual(@as(u8, 0), o.code);
        try t.expectEqualStrings(LINUX_ONLY, o.buckconfig orelse "<no buckconfig written>");
        try t.expect(o.curl_args == null);
        try t.expectEqual(@as(usize, 0), count(o.out, TOKEN));
        try t.expectEqual(@as(usize, 0), count(o.out, "::warning"));
    }
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const o = try runActionOn(arena.allocator(), &.{ .{ .name = "farm-qos", .value = "batch" }, .{ .name = "run-token", .value = "false" } }, .{ .stubs = CURL_STUB, .env = &tokenJob(GOOD_ANSWER, "0") });
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expectEqualStrings(WITH_BATCH, o.buckconfig orelse "<no buckconfig written>");
    try t.expect(o.curl_args == null);
}

/// run-token true, with farm-qos batch, in a job whose token request fails as
/// `env` says: the step succeeds, writes x-kbf-qos alone, prints one warning
/// holding `reason`, and prints nothing of the answer.
fn expectNoToken(env: []const Value, reason: []const u8, unprinted: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const o = try runActionOn(arena.allocator(), &.{ .{ .name = "farm-qos", .value = "batch" }, .{ .name = "run-token", .value = "true" } }, .{ .stubs = CURL_STUB, .env = env });
    if (o.code != 0 or std.mem.indexOf(u8, o.out, reason) == null) std.debug.print("want exit 0 and '{s}'; got exit {d}:\n{s}\n", .{ reason, o.code, o.out });
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expectEqualStrings(WITH_BATCH, o.buckconfig orelse "<no buckconfig written>");
    try t.expectEqual(@as(usize, 1), count(o.out, "::warning title=farm-connect::"));
    try t.expect(std.mem.indexOf(u8, o.out, reason) != null);
    try t.expect(std.mem.indexOf(u8, o.out, "the farm queues this run's actions in its default class") != null);
    if (unprinted.len > 0) try t.expectEqual(@as(usize, 0), count(o.out, unprinted));
}

test "a failed token request writes no token header, warns once, and the step succeeds" {
    try expectNoToken(&tokenJob(GOOD_ANSWER, "22"), "the token request failed (curl exit 22)", TOKEN);
    try expectNoToken(&tokenJob(GOOD_ANSWER, "28"), "the token request failed (curl exit 28)", TOKEN);
}

test "an answer holding no token, or a value that is not a JWT's characters, writes no token header and never prints the answer" {
    try expectNoToken(&tokenJob("{\"message\":\"Not Found\"}", "0"), "GitHub's answer held no token", "Not Found");
    try expectNoToken(&tokenJob("", "0"), "GitHub's answer held no token", "");
    try expectNoToken(&tokenJob("{\"count\":1,\"value\":\"\"}", "0"), "GitHub's answer held no token", "");
    // a comma would start a header of its own in buck2's list; a space, `$` or quote is no JWT
    for ([_][]const u8{ "abc,x-kbf-qos:ci", "abc def", "abc$HOME", "abc\\\"def" }) |bad| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const answer = try std.fmt.allocPrint(arena.allocator(), "{{\"count\":1,\"value\":\"{s}\"}}", .{bad});
        try expectNoToken(&tokenJob(answer, "0"), "GitHub's answer held no token", bad);
    }
}

test "a job without the token request variables (no id-token: write) makes no request, warns once and succeeds" {
    const no_url = [_]Value{
        .{ .name = "ACTIONS_ID_TOKEN_REQUEST_TOKEN", .value = REQUEST_TOKEN },
        .{ .name = "CURL_ANSWER", .value = GOOD_ANSWER },
        .{ .name = "CURL_EXIT", .value = "0" },
    };
    try expectNoToken(&no_url, "the job has no token request variables (it needs permissions: id-token: write)", "");
    const no_bearer = [_]Value{
        .{ .name = "ACTIONS_ID_TOKEN_REQUEST_URL", .value = REQUEST_URL },
        .{ .name = "CURL_ANSWER", .value = GOOD_ANSWER },
        .{ .name = "CURL_EXIT", .value = "0" },
    };
    try expectNoToken(&no_bearer, "the job has no token request variables (it needs permissions: id-token: write)", "");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const o = try runActionOn(arena.allocator(), &.{.{ .name = "run-token", .value = "true" }}, .{ .stubs = CURL_STUB, .env = &no_url });
    try t.expect(o.curl_args == null);
}

test "a run-token that is neither true nor false is refused, the empty string included" {
    for ([_][]const u8{ "yes", "", "True", "1", "true " }) |bad| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const msg = try std.fmt.allocPrint(arena.allocator(), "run-token is '{s}', not true or false", .{bad});
        try expectRefused(&.{.{ .name = "run-token", .value = bad }}, msg);
    }
}
