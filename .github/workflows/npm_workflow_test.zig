//! The cases of npm.yml, //:npm_workflow_cases: a `zig_test` run as a build action. The workflow's own bytes
//! are the subject (the zig_test's `data`, under KOMIRA_TEST_WORK/workflows/npm.yml).
//!
//! npm.yml builds, tests and publishes the npm packages (docs/ci.md, "npm.yml: publishing the npm packages").
//! npm's trusted publishing trusts this file's name and the environment `npm`, so what a job may hold is the
//! contract. What the cases catch:
//!  - the triggers: `on:` is exactly a push to main with the documentation paths ignored; a pull request, a
//!    pull_request_target, a merge group, a schedule or a manual run anywhere in it is red;
//!  - the top-level `permissions` is `{}`, so a job holds only what it names;
//!  - the jobs are exactly `build`, `test`, `build-macos-arm64`, `publish`, `smoke`, `staged-test`,
//!    `staged-test-macos-arm64` and `promote`, each on the hosted runner ubuntu-24.04;
//!  - each job's exact `if:` (a push to main; for `publish` also `build` and `test` passed and the gate's
//!    output `true`; for `smoke` and `staged-test` the publish passed, whatever the macOS job did; for
//!    `staged-test-macos-arm64` the publish and the macOS job passed; for `promote` the publish, the smoke and
//!    both staged tests passed), its exact `needs` (`test` and `build-macos-arm64` need `build`, `publish`
//!    needs those three, `smoke` and `staged-test` need `build` and `publish`, `staged-test-macos-arm64` also
//!    `build-macos-arm64`, `promote` the publish, the smoke and both staged tests), its environment (`build`
//!    for the five farm jobs, `npm` for `publish` and `promote` alone, none for `smoke`) and its exact
//!    permissions (`contents: read` and `id-token: write` for the farm jobs, `publish` and `promote`, `{}` for
//!    `smoke`);
//!  - the macOS package: `publish` takes the set with the macOS package exactly when `build-macos-arm64`
//!    succeeded, and the set without it otherwise, and hands that choice on as its output `set`, which
//!    `smoke` downloads (so a re-run cannot point the smoke at another set); only that job keeps that set, after
//!    its install test (//node:install_test_macos_arm64) and the run of the TypeScript examples against it
//!    installed from a registry (//node/docs/tasks:install_from_registry_macos_arm64), both on the farm's macOS
//!    workers, and then the set's build, with no step it may skip or pass over (no `continue-on-error`, no step
//!    condition but the `always()` of Stop buck2): so the main package names the macOS package only when both
//!    passed;
//!  - the examples on Linux: `test`, which the publish needs, runs the TypeScript examples against the package
//!    installed from a registry (//node/docs/tasks:install_from_registry) from the build job's stamp;
//!  - the tests that load libkomira: `test`, and `build-macos-arm64` before the set's build, list them from the
//!    build graph (release/libkomira_tests.bxl) and run that list, with no step they may skip or pass over, so a
//!    failing one stops the publish, or the macOS package;
//!  - the gate: `build` reads release/npm_publish.txt with `npm_smoke gate` in the step `gate`, and its output
//!    `publish` is that step's, so the publish cannot run while the file says off;
//!  - the publish: `publish` is the only job that runs `npm_smoke publish`, with the set the build kept, and it
//!    has no checkout, no farm and no build; no other job names the publish command, and `smoke` holds no
//!    identity and reaches no farm;
//!  - the staging: `staged-test` and `staged-test-macos-arm64` download the set the publish took, run
//!    `npm_smoke fetch` into node/docs/tasks/npmjs and then build //node/docs/tasks:install_from_npmjs (the macOS
//!    one //node/docs/tasks:install_from_npmjs_macos_arm64 for darwin-arm64), in that order, with no step they
//!    may skip or pass over; `promote` is the only job that runs `npm_smoke promote`, with the set the publish
//!    took, and it has no checkout, no farm and no build;
//!  - no token: no line outside a comment names NPM_TOKEN, NODE_AUTH_TOKEN, an npm auth token or `secrets`.
//! Each defect is written into the real text and must be refused with its exact message.

const std = @import("std");
const t = std.testing;

const JOBS = [_][]const u8{ "build", "test", "build-macos-arm64", "publish", "smoke", "staged-test", "staged-test-macos-arm64", "promote" };

/// The jobs as a refusal lists them.
const JOBS_TEXT = "build, test, build-macos-arm64, publish, smoke, staged-test, staged-test-macos-arm64, promote";

const STAGED_JOB = "staged-test";
const STAGED_MAC_JOB = "staged-test-macos-arm64";

const MACOS_JOB = "build-macos-arm64";

const ON_BLOCK = [_][]const u8{
    "on:",
    "  push:",
    "    branches: [main]",
    "    paths-ignore:",
    "      - 'docs/**'",
    "      - '**.md'",
};

const PUSH_GATE = "    if: github.ref == 'refs/heads/main' && github.event_name == 'push'";
const PUBLISH_GATE = "    if: ${{ !cancelled() && github.ref == 'refs/heads/main' && github.event_name == 'push' && needs.build.result == 'success' && needs.test.result == 'success' && needs.build.outputs.publish == 'true' }}";
const SMOKE_GATE = "    if: ${{ !cancelled() && github.ref == 'refs/heads/main' && github.event_name == 'push' && needs.publish.result == 'success' && needs.build.outputs.publish == 'true' }}";
/// The Linux staged test runs when the smoke does: after the publish passed, whatever the macOS job did.
const STAGED_GATE = SMOKE_GATE;
const STAGED_MAC_GATE = "    if: ${{ !cancelled() && github.ref == 'refs/heads/main' && github.event_name == 'push' && needs.publish.result == 'success' && needs.build-macos-arm64.result == 'success' && needs.build.outputs.publish == 'true' }}";
const PROMOTE_GATE = "    if: ${{ !cancelled() && github.ref == 'refs/heads/main' && github.event_name == 'push' && needs.publish.result == 'success' && needs.smoke.result == 'success' && needs.staged-test.result == 'success' && needs.staged-test-macos-arm64.result == 'success' && needs.build.outputs.publish == 'true' }}";
const RUNNER = "    runs-on: ubuntu-24.04";

const FARM_PERMISSIONS = [_][]const u8{ "    permissions:", "      contents: read", "      id-token: write" };
const NO_PERMISSIONS = [_][]const u8{"    permissions: {}"};

const GATE_ID = "        id: gate";
const GATE_RUN = "        run: '\"$RUNNER_TEMP/npm/tools/npm_smoke\" gate --file release/npm_publish.txt --github-output \"$GITHUB_OUTPUT\"'";
const GATE_OUTPUT = "      publish: ${{ steps.gate.outputs.publish }}";
const PUBLISH_RUN = "        run: '\"$RUNNER_TEMP/npm/tools/npm_smoke\" publish --set \"$RUNNER_TEMP/npm/set/npm_set.json\" --dir \"$RUNNER_TEMP/npm/set\" --node \"$RUNNER_TEMP/npm/tools/node/bin/node\" --npm \"$RUNNER_TEMP/npm/tools/npm\" --work \"$RUNNER_TEMP/npm/publish\"'";
const PUBLISH_WORD = "npm_smoke\" publish";

/// The set `publish` downloads: the one with the macOS package exactly when the macOS job succeeded; its
/// output `set`, the same choice; and the smoke's download of that output.
const CHOICE = "${{ needs.build-macos-arm64.result == 'success' && format('npm-set-macos-arm64-{0}', github.sha) || format('npm-set-{0}', github.sha) }}";
const SET_CHOICE = "          name: " ++ CHOICE;
const SET_OUTPUT = "      set: " ++ CHOICE;
const SMOKE_SET = "          name: ${{ needs.publish.outputs.set }}";
/// The macOS job's install test, the set it then builds, and the artifact it keeps, in that order.
const MAC_INSTALL_TEST = "          args: build --target-platforms komira//tools/build/platforms:darwin-arm64 -c komira_release.mac_tree=true -c komira.package_stamp=${{ needs.build.outputs.build_number }} -c komira.package_commit=${{ needs.build.outputs.source_commit }} -c komira.package_timestamp_ms=${{ needs.build.outputs.timestamp_ms }} //node:install_test_macos_arm64";
/// The run of the TypeScript examples against the macOS package installed from a registry, in the install
/// test's configuration.
const MAC_EXAMPLES = "          args: build --target-platforms komira//tools/build/platforms:darwin-arm64 -c komira_release.mac_tree=true -c komira.package_stamp=${{ needs.build.outputs.build_number }} -c komira.package_commit=${{ needs.build.outputs.source_commit }} -c komira.package_timestamp_ms=${{ needs.build.outputs.timestamp_ms }} //node/docs/tasks:install_from_registry_macos_arm64";
/// The same on Linux, in the test job.
/// The tests that load libkomira: the list of the build graph, then the run of that list.
const LOADERS_LIST = "        run: ./buck2 bxl //release/libkomira_tests.bxl:labels > \"$RUNNER_TEMP/libkomira_tests.txt\"";
const LOADERS_RUN = "          args: test --build-default-info @${{ runner.temp }}/libkomira_tests.txt";
const MAC_LOADERS_LIST = "        run: ./buck2 bxl --target-platforms komira//tools/build/platforms:darwin-arm64 //release/libkomira_tests.bxl:labels > \"$RUNNER_TEMP/libkomira_tests.txt\"";
const MAC_LOADERS_RUN = "          args: test --target-platforms komira//tools/build/platforms:darwin-arm64 --build-default-info @${{ runner.temp }}/libkomira_tests.txt";
const LINUX_EXAMPLES = "          args: build -c komira.package_stamp=${{ needs.build.outputs.build_number }} -c komira.package_commit=${{ needs.build.outputs.source_commit }} -c komira.package_timestamp_ms=${{ needs.build.outputs.timestamp_ms }} //node/docs/tasks:install_from_registry";
const MAC_SET_BUILD = "          args: build -c komira_release.mac_tree=true -c komira.package_stamp=${{ needs.build.outputs.build_number }} -c komira.package_commit=${{ needs.build.outputs.source_commit }} -c komira.package_timestamp_ms=${{ needs.build.outputs.timestamp_ms }} -c komira.release_revision=${{ github.sha }} -c komira.release_run_id=gh-${{ github.run_id }} -c komira.release_attempt=${{ github.run_attempt }} //release:npm_packages_macos_arm64 --out ${{ runner.temp }}/npm/macos-set";
const MAC_KEEP = "          name: npm-set-macos-arm64-${{ github.sha }}";
const MAC_SET_WORD = "npm-set-macos-arm64-";
const STOP_STEP = "      - name: Stop buck2";
const STOP_IF = "        if: always()";
const SMOKE_WORD = "npm_smoke\" smoke";
/// The download of the staged version from the registry, and the run of the examples against it, in each staged
/// test; the promotion.
const FETCH_RUN = "        run: '\"$RUNNER_TEMP/npm/tools/npm_smoke\" fetch --set \"$RUNNER_TEMP/npm/set/npm_set.json\" --node \"$RUNNER_TEMP/npm/tools/node/bin/node\" --npm \"$RUNNER_TEMP/npm/tools/npm\" --work \"$RUNNER_TEMP/npm/fetch\" --out \"$GITHUB_WORKSPACE/node/docs/tasks/npmjs\" --attempts 5 --delay 30'";
const STAGED_EXAMPLES = "          args: build //node/docs/tasks:install_from_npmjs";
const STAGED_MAC_EXAMPLES = "          args: build --target-platforms komira//tools/build/platforms:darwin-arm64 -c komira_release.mac_tree=true //node/docs/tasks:install_from_npmjs_macos_arm64";
const PROMOTE_RUN = "        run: '\"$RUNNER_TEMP/npm/tools/npm_smoke\" promote --set \"$RUNNER_TEMP/npm/set/npm_set.json\" --node \"$RUNNER_TEMP/npm/tools/node/bin/node\" --npm \"$RUNNER_TEMP/npm/tools/npm\" --work \"$RUNNER_TEMP/npm/promote\"'";
const PROMOTE_WORD = "npm_smoke\" promote";

/// Words no line outside a comment may hold: a token, a secret, a trigger of another event.
const BANNED = [_][]const u8{ "NPM_TOKEN", "NODE_AUTH_TOKEN", "_authToken", "secrets", "pull_request", "merge_group", "workflow_dispatch", "schedule", "self-hosted" };

/// Words a job without a farm or a checkout may not hold.
const FARM_WORDS = [_][]const u8{ "actions/checkout", "farm-connect", "buck2" };

const Want = struct {
    name: []const u8,
    needs: ?[]const u8,
    gate: []const u8,
    environment: ?[]const u8,
    permissions: []const []const u8,
    /// The permissions as the refusal names them.
    permissions_text: []const u8,
    /// No checkout, no farm, no build.
    farmless: bool,
};

const WANT = [_]Want{
    .{ .name = "build", .needs = null, .gate = PUSH_GATE, .environment = "build", .permissions = &FARM_PERMISSIONS, .permissions_text = "contents: read and id-token: write", .farmless = false },
    .{ .name = "test", .needs = "    needs: build", .gate = PUSH_GATE, .environment = "build", .permissions = &FARM_PERMISSIONS, .permissions_text = "contents: read and id-token: write", .farmless = false },
    .{ .name = MACOS_JOB, .needs = "    needs: build", .gate = PUSH_GATE, .environment = "build", .permissions = &FARM_PERMISSIONS, .permissions_text = "contents: read and id-token: write", .farmless = false },
    .{ .name = "publish", .needs = "    needs: [build, test, build-macos-arm64]", .gate = PUBLISH_GATE, .environment = "npm", .permissions = &FARM_PERMISSIONS, .permissions_text = "contents: read and id-token: write", .farmless = true },
    .{ .name = "smoke", .needs = "    needs: [build, publish]", .gate = SMOKE_GATE, .environment = null, .permissions = &NO_PERMISSIONS, .permissions_text = "{}", .farmless = true },
    .{ .name = STAGED_JOB, .needs = "    needs: [build, publish]", .gate = STAGED_GATE, .environment = "build", .permissions = &FARM_PERMISSIONS, .permissions_text = "contents: read and id-token: write", .farmless = false },
    .{ .name = STAGED_MAC_JOB, .needs = "    needs: [build, build-macos-arm64, publish]", .gate = STAGED_MAC_GATE, .environment = "build", .permissions = &FARM_PERMISSIONS, .permissions_text = "contents: read and id-token: write", .farmless = false },
    .{ .name = "promote", .needs = "    needs: [build, publish, smoke, staged-test, staged-test-macos-arm64]", .gate = PROMOTE_GATE, .environment = "npm", .permissions = &FARM_PERMISSIONS, .permissions_text = "contents: read and id-token: write", .farmless = true },
};

fn isComment(line: []const u8) bool {
    const s = std.mem.trimLeft(u8, line, " ");
    return s.len == 0 or s[0] == '#';
}

fn indentOf(line: []const u8) usize {
    return line.len - std.mem.trimLeft(u8, line, " ").len;
}

/// The lines of the top-level key `key` (the key's own line and the indented lines under it), comments and
/// blank lines left out; null when there is no such key.
fn topBlock(ar: std.mem.Allocator, text: []const u8, key: []const u8) !?[]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    var inside = false;
    var found = false;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        if (isComment(line)) continue;
        if (indentOf(line) == 0) {
            inside = std.mem.startsWith(u8, line, key) and line.len > key.len and line[key.len] == ':';
            if (inside) found = true;
        }
        if (inside) try out.append(ar, line);
    }
    if (!found) return null;
    return try out.toOwnedSlice(ar);
}

/// The names of the jobs (the keys at two spaces of indent under `jobs:`), in order.
fn jobNames(ar: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    const jobs = (try topBlock(ar, text, "jobs")) orelse return out.toOwnedSlice(ar);
    for (jobs[1..]) |line| {
        if (indentOf(line) == 2 and std.mem.endsWith(u8, line, ":")) try out.append(ar, line[2 .. line.len - 1]);
    }
    return out.toOwnedSlice(ar);
}

/// The lines of job `name` under `jobs:`, comments and blank lines left out; null when there is none.
fn jobLines(ar: std.mem.Allocator, text: []const u8, name: []const u8) !?[]const []const u8 {
    const jobs = (try topBlock(ar, text, "jobs")) orelse return null;
    var out = std.ArrayList([]const u8).empty;
    var inside = false;
    var found = false;
    for (jobs[1..]) |line| {
        if (indentOf(line) == 2) {
            inside = line.len == name.len + 3 and std.mem.eql(u8, line[2 .. line.len - 1], name) and line[line.len - 1] == ':';
            if (inside) found = true;
            continue;
        }
        if (inside) try out.append(ar, line);
    }
    if (!found) return null;
    return try out.toOwnedSlice(ar);
}

/// The lines of the job's key `key` (at four spaces): its own line and the deeper lines under it.
fn jobKey(ar: std.mem.Allocator, job: []const []const u8, key: []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    var inside = false;
    for (job) |line| {
        if (indentOf(line) <= 4) {
            const s = line[indentOf(line)..];
            inside = indentOf(line) == 4 and std.mem.startsWith(u8, s, key) and s.len > key.len and s[key.len] == ':';
        }
        if (inside) try out.append(ar, line);
    }
    return out.toOwnedSlice(ar);
}

fn sameLines(a: []const []const u8, b: []const []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!std.mem.eql(u8, x, y)) return false;
    return true;
}

fn has(lines: []const []const u8, exact: []const u8) bool {
    for (lines) |l| if (std.mem.eql(u8, l, exact)) return true;
    return false;
}

fn mentions(lines: []const []const u8, needle: []const u8) bool {
    for (lines) |l| if (std.mem.indexOf(u8, l, needle) != null) return true;
    return false;
}

/// The index of the first line of `lines` that is exactly `exact`.
fn indexOfLine(lines: []const []const u8, exact: []const u8) ?usize {
    for (lines, 0..) |l, i| if (std.mem.eql(u8, l, exact)) return i;
    return null;
}

/// Null if the macOS job keeps its set only after its install test passed, else the refusal: the install
/// test, then the set's build, then the artifact, and no step it may skip or pass over.
fn macosRefusal(job: []const []const u8) ?[]const u8 {
    const tested = indexOfLine(job, MAC_INSTALL_TEST) orelse return "npm.yml: build-macos-arm64 does not run the macOS install test (//node:install_test_macos_arm64) on the farm's macOS workers";
    const built = indexOfLine(job, MAC_SET_BUILD) orelse return "npm.yml: build-macos-arm64 does not build //release:npm_packages_macos_arm64 from the build job's stamp";
    const examples = indexOfLine(job, MAC_EXAMPLES) orelse return "npm.yml: build-macos-arm64 does not run the TypeScript examples against the macOS package installed from a registry (//node/docs/tasks:install_from_registry_macos_arm64) on the farm's macOS workers";
    const kept = indexOfLine(job, MAC_KEEP) orelse return "npm.yml: build-macos-arm64 does not keep the set with the macOS package";
    if (!(tested < built and built < kept)) return "npm.yml: build-macos-arm64 keeps the set with the macOS package before its install test passed: the install test, the set's build and the artifact are in that order";
    if (!(examples < built)) return "npm.yml: build-macos-arm64 builds the set with the macOS package before the TypeScript examples passed against it: the examples run before the set's build";
    if (mentions(job, "continue-on-error")) return "npm.yml: build-macos-arm64 has continue-on-error: a failed install test would leave the job green and the set kept";
    for (job, 0..) |line, i| {
        if (indentOf(line) < 6 or !std.mem.startsWith(u8, std.mem.trimLeft(u8, line, " "), "if:")) continue;
        if (!(std.mem.eql(u8, line, STOP_IF) and i > 0 and std.mem.eql(u8, job[i - 1], STOP_STEP)))
            return "npm.yml: a step of build-macos-arm64 has a condition: only Stop buck2 runs always(), and no step of the install test or the set is skipped";
    }
    return null;
}

/// Null if `job` lists the tests that load libkomira and then runs that list, else the refusal.
fn loadersRefusal(ar: std.mem.Allocator, job: []const []const u8, name: []const u8, list: []const u8, run: []const u8) !?[]const u8 {
    const listed = indexOfLine(job, list) orelse return try std.fmt.allocPrint(ar, "npm.yml: {s} does not list the tests that load libkomira from the build graph (//release/libkomira_tests.bxl:labels)", .{name});
    const ran = indexOfLine(job, run) orelse return try std.fmt.allocPrint(ar, "npm.yml: {s} does not run the listed tests that load libkomira (test --build-default-info)", .{name});
    if (!(listed < ran)) return try std.fmt.allocPrint(ar, "npm.yml: {s} runs the tests that load libkomira before it listed them", .{name});
    return null;
}

/// Null if the job `test` runs the tests that load libkomira with no step it may skip or pass over, else the refusal.
fn testJobRefusal(ar: std.mem.Allocator, job: []const []const u8) !?[]const u8 {
    if (try loadersRefusal(ar, job, "test", LOADERS_LIST, LOADERS_RUN)) |why| return why;
    if (mentions(job, "continue-on-error")) return "npm.yml: test has continue-on-error: a failed test would leave the job green and the packages published";
    for (job, 0..) |line, i| {
        if (indentOf(line) < 6 or !std.mem.startsWith(u8, std.mem.trimLeft(u8, line, " "), "if:")) continue;
        if (!(std.mem.eql(u8, line, STOP_IF) and i > 0 and std.mem.eql(u8, job[i - 1], STOP_STEP)))
            return "npm.yml: a step of test has a condition: only Stop buck2 runs always(), and no test is skipped";
    }
    return null;
}

/// Null if staged test `name` downloads the set the publish took, then the staged version from the registry, and
/// then builds `examples` (its target, the label as `what` names it) with no step it may skip or pass over, else
/// the refusal.
fn stagedRefusal(ar: std.mem.Allocator, job: []const []const u8, name: []const u8, examples: []const u8, what: []const u8) !?[]const u8 {
    if (!has(job, SMOKE_SET)) return try std.fmt.allocPrint(ar, "npm.yml: {s} does not download the set the publish took (needs.publish.outputs.set)", .{name});
    const fetched = indexOfLine(job, FETCH_RUN) orelse return try std.fmt.allocPrint(ar, "npm.yml: {s} does not download the staged version from the registry into node/docs/tasks/npmjs with npm_smoke fetch", .{name});
    const ran = indexOfLine(job, examples) orelse return try std.fmt.allocPrint(ar, "npm.yml: {s} does not run the TypeScript examples against the staged version ({s})", .{ name, what });
    if (!(fetched < ran)) return try std.fmt.allocPrint(ar, "npm.yml: {s} runs the examples before it downloaded the staged version", .{name});
    if (mentions(job, "continue-on-error")) return try std.fmt.allocPrint(ar, "npm.yml: {s} has continue-on-error: a failed example would leave the job green and the version promoted", .{name});
    for (job, 0..) |line, i| {
        if (indentOf(line) < 6 or !std.mem.startsWith(u8, std.mem.trimLeft(u8, line, " "), "if:")) continue;
        if (!(std.mem.eql(u8, line, STOP_IF) and i > 0 and std.mem.eql(u8, job[i - 1], STOP_STEP)))
            return try std.fmt.allocPrint(ar, "npm.yml: a step of {s} has a condition: only Stop buck2 runs always(), and no step of the download or the examples is skipped", .{name});
    }
    return null;
}

/// Null if the workflow text holds the contract, else the refusal.
pub fn check(ar: std.mem.Allocator, text: []const u8) !?[]const u8 {
    var it = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (it.next()) |line| {
        n += 1;
        if (isComment(line)) continue;
        for (BANNED) |word| {
            if (std.mem.indexOf(u8, line, word) != null) return try std.fmt.allocPrint(ar, "npm.yml:{d} names {s}: the workflow runs on a push to main alone, on a hosted runner, and holds no token or secret", .{ n, word });
        }
    }
    const on = (try topBlock(ar, text, "on")) orelse return "npm.yml has no on:";
    if (!sameLines(on, &ON_BLOCK)) return "npm.yml: on: is not exactly a push to main with docs/** and **.md ignored";
    const perms = (try topBlock(ar, text, "permissions")) orelse return "npm.yml has no top-level permissions: a job would hold the repository's default token";
    if (!sameLines(perms, &.{"permissions: {}"})) return "npm.yml: the top-level permissions are not {}";

    const names = try jobNames(ar, text);
    if (!sameLines(names, &JOBS)) return try std.fmt.allocPrint(ar, "npm.yml: the jobs are {s}, not " ++ JOBS_TEXT, .{try std.mem.join(ar, ", ", names)});

    for (WANT) |w| {
        const job = (try jobLines(ar, text, w.name)).?;
        if (!has(job, RUNNER)) return try std.fmt.allocPrint(ar, "npm.yml: {s} does not run on the hosted runner ubuntu-24.04", .{w.name});
        const gate = try jobKey(ar, job, "if");
        if (!sameLines(gate, &.{w.gate})) return try std.fmt.allocPrint(ar, "npm.yml: the condition of {s} is not `{s}`", .{ w.name, std.mem.trimLeft(u8, w.gate, " ") });
        const needs = try jobKey(ar, job, "needs");
        if (w.needs) |want| {
            if (!sameLines(needs, &.{want})) return try std.fmt.allocPrint(ar, "npm.yml: {s} does not have `{s}`", .{ w.name, std.mem.trimLeft(u8, want, " ") });
        } else if (needs.len != 0) return try std.fmt.allocPrint(ar, "npm.yml: {s} needs another job", .{w.name});
        const env = try jobKey(ar, job, "environment");
        if (w.environment) |e| {
            const line = try std.fmt.allocPrint(ar, "    environment: {s}", .{e});
            if (!sameLines(env, &.{line})) return try std.fmt.allocPrint(ar, "npm.yml: {s} does not run in the environment {s}", .{ w.name, e });
        } else if (env.len != 0) return try std.fmt.allocPrint(ar, "npm.yml: {s} runs in an environment: it holds no identity", .{w.name});
        const permissions = try jobKey(ar, job, "permissions");
        if (!sameLines(permissions, w.permissions)) return try std.fmt.allocPrint(ar, "npm.yml: the permissions of {s} are not exactly {s}", .{ w.name, w.permissions_text });
        if (w.farmless) {
            for (FARM_WORDS) |word| {
                if (mentions(job, word)) return try std.fmt.allocPrint(ar, "npm.yml: {s} names {s}: it has no checkout, no farm and no build", .{ w.name, word });
            }
        }
        const runs_publish = mentions(job, PUBLISH_WORD);
        if (std.mem.eql(u8, w.name, "publish")) {
            if (!has(job, PUBLISH_RUN)) return "npm.yml: publish does not run npm_smoke publish on the set the build kept";
        } else if (runs_publish) return try std.fmt.allocPrint(ar, "npm.yml: {s} runs npm_smoke publish: only the job publish publishes", .{w.name});
        if (std.mem.eql(u8, w.name, "smoke") and !mentions(job, SMOKE_WORD)) return "npm.yml: smoke does not run npm_smoke smoke";
        if (std.mem.eql(u8, w.name, "promote")) {
            if (!has(job, PROMOTE_RUN)) return "npm.yml: promote does not run npm_smoke promote on the set the publish took";
            if (!has(job, SMOKE_SET)) return "npm.yml: promote does not download the set the publish took (needs.publish.outputs.set)";
        } else if (mentions(job, PROMOTE_WORD)) return try std.fmt.allocPrint(ar, "npm.yml: {s} runs npm_smoke promote: only the job promote moves latest", .{w.name});
        // the set with the macOS package: taken by the publish and the smoke exactly when the macOS job
        // succeeded, and kept by that job alone
        const takes = std.mem.eql(u8, w.name, "publish");
        if (takes and !(has(job, SET_CHOICE) and has(job, SET_OUTPUT))) return "npm.yml: publish does not take the set with the macOS package exactly when build-macos-arm64 succeeded, and the set without it otherwise, and hand that choice on as its output set";
        if (std.mem.eql(u8, w.name, "smoke") and !has(job, SMOKE_SET)) return "npm.yml: smoke does not download the set the publish took (needs.publish.outputs.set)";
        for (job) |line| {
            if (std.mem.indexOf(u8, line, MAC_SET_WORD) == null) continue;
            const ok = if (takes) std.mem.eql(u8, line, SET_CHOICE) or std.mem.eql(u8, line, SET_OUTPUT) else std.mem.eql(u8, w.name, MACOS_JOB) and std.mem.eql(u8, line, MAC_KEEP);
            if (!ok) return try std.fmt.allocPrint(ar, "npm.yml: {s} names the set with the macOS package other than as its keeper (build-macos-arm64) or the publish's choice", .{w.name});
        }
    }
    const mac_job = (try jobLines(ar, text, MACOS_JOB)).?;
    if (macosRefusal(mac_job)) |why| return why;
    if (try loadersRefusal(ar, mac_job, MACOS_JOB, MAC_LOADERS_LIST, MAC_LOADERS_RUN)) |why| return why;
    if (!(indexOfLine(mac_job, MAC_LOADERS_RUN).? < indexOfLine(mac_job, MAC_SET_BUILD).?)) return "npm.yml: build-macos-arm64 builds the set with the macOS package before the tests that load libkomira passed";
    if (try testJobRefusal(ar, (try jobLines(ar, text, "test")).?)) |why| return why;
    if (!has((try jobLines(ar, text, "test")).?, LINUX_EXAMPLES)) return "npm.yml: test does not run the TypeScript examples against the package installed from a registry (//node/docs/tasks:install_from_registry) from the build job's stamp";
    if (try stagedRefusal(ar, (try jobLines(ar, text, STAGED_JOB)).?, STAGED_JOB, STAGED_EXAMPLES, "//node/docs/tasks:install_from_npmjs")) |why| return why;
    if (try stagedRefusal(ar, (try jobLines(ar, text, STAGED_MAC_JOB)).?, STAGED_MAC_JOB, STAGED_MAC_EXAMPLES, "//node/docs/tasks:install_from_npmjs_macos_arm64 for darwin-arm64")) |why| return why;

    // the gate: the build job's output `publish` is the gate step's, which reads the committed file
    const build = (try jobLines(ar, text, "build")).?;
    if (!has(build, GATE_OUTPUT)) return "npm.yml: the output publish of build is not the gate step's (steps.gate.outputs.publish)";
    var gate_steps: usize = 0;
    var gate_ids: usize = 0;
    for (build, 0..) |line, i| {
        if (std.mem.eql(u8, std.mem.trimLeft(u8, line, " "), "id: gate")) gate_ids += 1;
        if (!std.mem.eql(u8, line, GATE_RUN)) continue;
        gate_steps += 1;
        if (i == 0 or !std.mem.eql(u8, build[i - 1], GATE_ID)) return "npm.yml: the step that reads release/npm_publish.txt is not the step gate";
    }
    if (gate_steps != 1) return "npm.yml: build does not read release/npm_publish.txt with npm_smoke gate once";
    if (gate_ids != 1) return "npm.yml: build has a second step gate";
    return null;
}

fn read(ar: std.mem.Allocator) ![]const u8 {
    const work = try std.process.getEnvVarOwned(ar, "KOMIRA_TEST_WORK");
    return std.fs.cwd().readFileAlloc(ar, try std.fs.path.join(ar, &.{ work, "workflows", "npm.yml" }), 1 << 20);
}

/// The real text with `from` (which must be in it once) replaced by `to`.
fn edit(ar: std.mem.Allocator, text: []const u8, from: []const u8, to: []const u8) ![]const u8 {
    try t.expectEqual(@as(usize, 1), std.mem.count(u8, text, from));
    return std.mem.replaceOwned(u8, ar, text, from, to);
}

fn expectRefused(ar: std.mem.Allocator, text: []const u8, want: []const u8) !void {
    const got = (try check(ar, text)) orelse {
        std.debug.print("accepted; wanted the refusal: {s}\n", .{want});
        return error.Accepted;
    };
    try t.expectEqualStrings(want, got);
}

/// The text of job `name` in the real file, from its key line to the next job's.
fn jobText(text: []const u8, name: []const u8) ![]const u8 {
    var key_buf: [64]u8 = undefined;
    const key = try std.fmt.bufPrint(&key_buf, "\n  {s}:\n", .{name});
    const start = std.mem.indexOf(u8, text, key) orelse return error.NoJob;
    var end = text.len;
    for (JOBS) |other| {
        var other_buf: [64]u8 = undefined;
        const other_key = try std.fmt.bufPrint(&other_buf, "\n  {s}:\n", .{other});
        if (std.mem.indexOfPos(u8, text, start + 1, other_key)) |at| {
            if (at > start and at < end) end = at;
        }
    }
    // the comment lines above the next job belong to it
    return text[start..end];
}

/// The real text with `from` replaced by `to` inside job `name` only.
fn editJob(ar: std.mem.Allocator, text: []const u8, name: []const u8, from: []const u8, to: []const u8) ![]const u8 {
    const job = try jobText(text, name);
    const start = @intFromPtr(job.ptr) - @intFromPtr(text.ptr);
    try t.expectEqual(@as(usize, 1), std.mem.count(u8, job, from));
    const changed = try std.mem.replaceOwned(u8, ar, job, from, to);
    return std.mem.concat(ar, u8, &.{ text[0..start], changed, text[start + job.len ..] });
}

test "npm.yml holds the contract (the real file)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    if (try check(ar, try read(ar))) |why| {
        std.debug.print("{s}\n", .{why});
        return error.Refused;
    }
}

test "a trigger other than the push to main, or top-level permissions other than {}, is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try read(ar);
    const push = "  push:\n    branches: [main]\n";
    try expectRefused(ar, try edit(ar, text, push, "  pull_request:\n" ++ push), try banned(ar, text, "  push:", "pull_request"));
    try expectRefused(ar, try edit(ar, text, push, "  workflow_dispatch:\n" ++ push), try banned(ar, text, "  push:", "workflow_dispatch"));
    try expectRefused(ar, try edit(ar, text, "      - '**.md'\n", "      - '**.md'\n  release:\n    types: [published]\n"), "npm.yml: on: is not exactly a push to main with docs/** and **.md ignored");
    try expectRefused(ar, try edit(ar, text, "    branches: [main]\n", "    branches: [main, 'release/**']\n"), "npm.yml: on: is not exactly a push to main with docs/** and **.md ignored");
    try expectRefused(ar, try edit(ar, text, "      - '**.md'\n", ""), "npm.yml: on: is not exactly a push to main with docs/** and **.md ignored");
    try expectRefused(ar, try edit(ar, text, "\npermissions: {}\n", "\n"), "npm.yml has no top-level permissions: a job would hold the repository's default token");
    try expectRefused(ar, try edit(ar, text, "\npermissions: {}\n", "\npermissions:\n  contents: read\n"), "npm.yml: the top-level permissions are not {}");
}

test "the jobs are exactly build, test, build-macos-arm64, publish, smoke, staged-test, staged-test-macos-arm64 and promote, each on the hosted runner" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try read(ar);
    try expectRefused(ar, try std.fmt.allocPrint(ar, "{s}\n  stage:\n    runs-on: ubuntu-24.04\n    steps:\n      - run: true\n", .{text}), "npm.yml: the jobs are " ++ JOBS_TEXT ++ ", stage, not " ++ JOBS_TEXT);
    try expectRefused(ar, try edit(ar, text, "\n  smoke:\n", "\n  smoke-registry:\n"), "npm.yml: the jobs are build, test, build-macos-arm64, publish, smoke-registry, staged-test, staged-test-macos-arm64, promote, not " ++ JOBS_TEXT);
    // the promotion dropped: the version would stay on next forever, and a reader would think it released
    const promote_at = std.mem.indexOf(u8, text, "\n  # The release: `latest` of every package").?;
    try expectRefused(ar, text[0 .. promote_at + 1], "npm.yml: the jobs are build, test, build-macos-arm64, publish, smoke, staged-test, staged-test-macos-arm64, not " ++ JOBS_TEXT);
    try expectRefused(ar, try editJob(ar, text, STAGED_MAC_JOB, RUNNER ++ "\n", "    runs-on: macos-15\n"), "npm.yml: staged-test-macos-arm64 does not run on the hosted runner ubuntu-24.04");
    try expectRefused(ar, try editJob(ar, text, "publish", RUNNER ++ "\n", "    runs-on: ubuntu-latest\n"), "npm.yml: publish does not run on the hosted runner ubuntu-24.04");
    try expectRefused(ar, try editJob(ar, text, "build", RUNNER ++ "\n", "    runs-on: [self-hosted, linux]\n"), try banned(ar, text, RUNNER, "self-hosted"));
    // the macOS job on a hosted Mac: the farm's Macs build it, reached from the Linux runner
    try expectRefused(ar, try editJob(ar, text, MACOS_JOB, RUNNER ++ "\n", "    runs-on: macos-15\n"), "npm.yml: build-macos-arm64 does not run on the hosted runner ubuntu-24.04");
}

test "publish and smoke run only when the gate is true, and each job's needs are exact" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try read(ar);
    // the gate dropped from the publish or the smoke
    try expectRefused(ar, try editJob(ar, text, "publish", PUBLISH_GATE ++ "\n", PUSH_GATE ++ "\n"), "npm.yml: the condition of publish is not `" ++ PUBLISH_GATE[4..] ++ "`");
    try expectRefused(ar, try editJob(ar, text, "smoke", SMOKE_GATE ++ "\n", PUSH_GATE ++ "\n"), "npm.yml: the condition of smoke is not `" ++ SMOKE_GATE[4..] ++ "`");
    // the publish after a failed install test, and the smoke after a failed publish
    try expectRefused(ar, try editJob(ar, text, "publish", " && needs.test.result == 'success'", ""), "npm.yml: the condition of publish is not `" ++ PUBLISH_GATE[4..] ++ "`");
    try expectRefused(ar, try editJob(ar, text, "smoke", " && needs.publish.result == 'success'", ""), "npm.yml: the condition of smoke is not `" ++ SMOKE_GATE[4..] ++ "`");
    // the publish waiting on the macOS job to pass: a failed Mac would stop the Linux packages too
    try expectRefused(ar, try editJob(ar, text, "publish", PUBLISH_GATE ++ "\n", PUBLISH_GATE[0 .. PUBLISH_GATE.len - 3] ++ " && needs.build-macos-arm64.result == 'success' }}\n"), "npm.yml: the condition of publish is not `" ++ PUBLISH_GATE[4..] ++ "`");
    // a gate that is always true, and a second condition line
    try expectRefused(ar, try editJob(ar, text, "publish", PUBLISH_GATE ++ "\n", PUSH_GATE ++ " && (needs.build.outputs.publish == 'true' || true)\n"), "npm.yml: the condition of publish is not `" ++ PUBLISH_GATE[4..] ++ "`");
    try expectRefused(ar, try editJob(ar, text, "publish", "    environment: npm\n", "    environment: npm\n    if: always()\n"), "npm.yml: the condition of publish is not `" ++ PUBLISH_GATE[4..] ++ "`");
    // the build and the test run on every push
    try expectRefused(ar, try editJob(ar, text, "test", PUSH_GATE ++ "\n", PUBLISH_GATE ++ "\n"), "npm.yml: the condition of test is not `" ++ PUSH_GATE[4..] ++ "`");
    // the publish without the install test, the smoke before the publish
    try expectRefused(ar, try editJob(ar, text, "publish", "    needs: [build, test, build-macos-arm64]\n", "    needs: [build, build-macos-arm64]\n"), "npm.yml: publish does not have `needs: [build, test, build-macos-arm64]`");
    try expectRefused(ar, try editJob(ar, text, "smoke", "    needs: [build, publish]\n", "    needs: [build, test]\n"), "npm.yml: smoke does not have `needs: [build, publish]`");
    // the publish not waiting for the macOS job, whose result chooses the set
    try expectRefused(ar, try editJob(ar, text, "publish", "    needs: [build, test, build-macos-arm64]\n", "    needs: [build, test]\n"), "npm.yml: publish does not have `needs: [build, test, build-macos-arm64]`");
    try expectRefused(ar, try editJob(ar, text, MACOS_JOB, "    needs: build\n", ""), "npm.yml: build-macos-arm64 does not have `needs: build`");
    try expectRefused(ar, try editJob(ar, text, "build", RUNNER ++ "\n", RUNNER ++ "\n    needs: test\n"), "npm.yml: build needs another job");
}

test "the publish gate is the committed file, read by the step gate whose output the build job hands on" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try read(ar);
    try expectRefused(ar, try edit(ar, text, GATE_OUTPUT ++ "\n", "      publish: 'true'\n"), "npm.yml: the output publish of build is not the gate step's (steps.gate.outputs.publish)");
    try expectRefused(ar, try edit(ar, text, "--file release/npm_publish.txt", "--file release/npm_names.txt"), "npm.yml: build does not read release/npm_publish.txt with npm_smoke gate once");
    try expectRefused(ar, try edit(ar, text, GATE_ID ++ "\n", "        id: gate_file\n"), "npm.yml: the step that reads release/npm_publish.txt is not the step gate");
    try expectRefused(ar, try edit(ar, text, "        id: stamp\n", "        id: gate\n"), "npm.yml: build has a second step gate");
}

test "each job's environment and permissions are exact: npm and id-token for the publish, the farm's for build and test, nothing for the smoke" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try read(ar);
    try expectRefused(ar, try editJob(ar, text, "publish", "    environment: npm\n", "    environment: build\n"), "npm.yml: publish does not run in the environment npm");
    try expectRefused(ar, try editJob(ar, text, "build", "    environment: build\n", "    environment: npm\n"), "npm.yml: build does not run in the environment build");
    try expectRefused(ar, try editJob(ar, text, "test", "    environment: build\n", ""), "npm.yml: test does not run in the environment build");
    try expectRefused(ar, try editJob(ar, text, "smoke", "    permissions: {}\n", "    environment: npm\n    permissions: {}\n"), "npm.yml: smoke runs in an environment: it holds no identity");
    try expectRefused(ar, try editJob(ar, text, "smoke", "    permissions: {}\n", "    permissions:\n      id-token: write\n"), "npm.yml: the permissions of smoke are not exactly {}");
    try expectRefused(ar, try editJob(ar, text, "publish", "      contents: read\n", "      contents: write\n"), "npm.yml: the permissions of publish are not exactly contents: read and id-token: write");
    try expectRefused(ar, try editJob(ar, text, "test", "      id-token: write\n", "      id-token: write\n      packages: write\n"), "npm.yml: the permissions of test are not exactly contents: read and id-token: write");
    try expectRefused(ar, try editJob(ar, text, MACOS_JOB, "    environment: build\n", "    environment: npm\n"), "npm.yml: build-macos-arm64 does not run in the environment build");
}

test "the publish takes the set with the macOS package exactly when build-macos-arm64 succeeded, and the smoke reads its choice" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try read(ar);
    // always the set with the macOS package: a failed macOS job would leave the publish nothing to take,
    // and a main package naming a package whose install test failed
    const refused = "npm.yml: publish does not take the set with the macOS package exactly when build-macos-arm64 succeeded, and the set without it otherwise, and hand that choice on as its output set";
    try expectRefused(ar, try editJob(ar, text, "publish", SET_CHOICE ++ "\n", "          name: npm-set-macos-arm64-${{ github.sha }}\n"), refused);
    // the set with it unless the macOS job failed: a cancelled or skipped one would still choose it
    const not_failed = "          name: ${{ needs.build-macos-arm64.result != 'failure' && format('npm-set-macos-arm64-{0}', github.sha) || format('npm-set-{0}', github.sha) }}\n";
    try expectRefused(ar, try editJob(ar, text, "publish", SET_CHOICE ++ "\n", not_failed), refused);
    // the choice not handed on, or another choice handed on than the one the publish took
    try expectRefused(ar, try editJob(ar, text, "publish", SET_OUTPUT ++ "\n", ""), refused);
    try expectRefused(ar, try editJob(ar, text, "publish", SET_OUTPUT ++ "\n", "      set: npm-set-${{ github.sha }}\n"), refused);
    // the smoke always on the set without it, or choosing again from the macOS job's result, which a re-run
    // of failed jobs can change after the publish: it would hold the registry to another set than the publish's
    const smoke_refused = "npm.yml: smoke does not download the set the publish took (needs.publish.outputs.set)";
    try expectRefused(ar, try editJob(ar, text, "smoke", SMOKE_SET ++ "\n", "          name: npm-set-${{ github.sha }}\n"), smoke_refused);
    try expectRefused(ar, try editJob(ar, text, "smoke", SMOKE_SET ++ "\n", SET_CHOICE ++ "\n"), smoke_refused);
    // a second keeper of the set with the macOS package
    const keep = "      - uses: actions/upload-artifact@043fb46d1a93c77aae656e7c1c64a875d1fc6a0a # v7.0.1\n        with:\n" ++ MAC_KEEP ++ "\n          path: x\n      - name: Stop buck2\n";
    try expectRefused(ar, try editJob(ar, text, "test", "      - name: Stop buck2\n", keep), "npm.yml: test names the set with the macOS package other than as its keeper (build-macos-arm64) or the publish's choice");
}

test "the macOS job keeps its set only after its install test passed on the farm's macOS workers" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try read(ar);
    // the install test left out, or another target in its place
    try expectRefused(ar, try editJob(ar, text, MACOS_JOB, " //node:install_test_macos_arm64\n", " //node:package_macos_arm64\n"), "npm.yml: build-macos-arm64 does not run the macOS install test (//node:install_test_macos_arm64) on the farm's macOS workers");
    // built for the Linux platform: the install test would not run on a Mac
    const linux_line = try std.mem.replaceOwned(u8, ar, MAC_INSTALL_TEST, "--target-platforms komira//tools/build/platforms:darwin-arm64 ", "");
    try expectRefused(ar, try editJob(ar, text, MACOS_JOB, MAC_INSTALL_TEST ++ "\n", try std.mem.concat(ar, u8, &.{ linux_line, "\n" })), "npm.yml: build-macos-arm64 does not run the macOS install test (//node:install_test_macos_arm64) on the farm's macOS workers");
    // the set from another stamp, and no set kept
    try expectRefused(ar, try editJob(ar, text, MACOS_JOB, "-c komira.package_stamp=${{ needs.build.outputs.build_number }} -c komira.package_commit=${{ needs.build.outputs.source_commit }} -c komira.package_timestamp_ms=${{ needs.build.outputs.timestamp_ms }} -c komira.release_revision", "-c komira.release_revision"), "npm.yml: build-macos-arm64 does not build //release:npm_packages_macos_arm64 from the build job's stamp");
    try expectRefused(ar, try editJob(ar, text, MACOS_JOB, MAC_KEEP ++ "\n", "          name: npm-macos-${{ github.sha }}\n"), "npm.yml: build-macos-arm64 does not keep the set with the macOS package");
    // the set built and kept before the install test ran
    const job = try jobText(text, MACOS_JOB);
    const test_at = std.mem.indexOf(u8, job, "      - name: the install test of the macOS package").?;
    const set_at = std.mem.indexOf(u8, job, "      - name: build the npm packages with the macOS package").?;
    const stop_at = std.mem.indexOf(u8, job, STOP_STEP ++ "\n").?;
    // the install test's step (and the comment above the set's build) moved to just before Stop buck2
    const test_step = job[test_at..set_at];
    const moved = try std.mem.concat(ar, u8, &.{ job[0..test_at], job[set_at..stop_at], test_step, job[stop_at..] });
    try expectRefused(ar, try std.mem.replaceOwned(u8, ar, text, job, moved), "npm.yml: build-macos-arm64 keeps the set with the macOS package before its install test passed: the install test, the set's build and the artifact are in that order");
    // a failed install test passed over, or the install test skipped
    try expectRefused(ar, try editJob(ar, text, MACOS_JOB, "      - name: the install test of the macOS package on each pinned Node.js, on the farm's macOS workers\n", "      - name: the install test of the macOS package on each pinned Node.js, on the farm's macOS workers\n        continue-on-error: true\n"), "npm.yml: build-macos-arm64 has continue-on-error: a failed install test would leave the job green and the set kept");
    try expectRefused(ar, try editJob(ar, text, MACOS_JOB, "      - name: the install test of the macOS package on each pinned Node.js, on the farm's macOS workers\n", "      - name: the install test of the macOS package on each pinned Node.js, on the farm's macOS workers\n        if: false\n"), "npm.yml: a step of build-macos-arm64 has a condition: only Stop buck2 runs always(), and no step of the install test or the set is skipped");
    try expectRefused(ar, try editJob(ar, text, MACOS_JOB, "      - name: build the npm packages with the macOS package\n", "      - name: build the npm packages with the macOS package\n        if: always()\n"), "npm.yml: a step of build-macos-arm64 has a condition: only Stop buck2 runs always(), and no step of the install test or the set is skipped");
}

test "the test job and the macOS job run the tests that load libkomira, listed from the build graph, before anything is published" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try read(ar);
    const Job = struct { name: []const u8, list: []const u8, run: []const u8 };
    for ([_]Job{
        .{ .name = "test", .list = LOADERS_LIST, .run = LOADERS_RUN },
        .{ .name = MACOS_JOB, .list = MAC_LOADERS_LIST, .run = MAC_LOADERS_RUN },
    }) |j| {
        const list = try std.mem.concat(ar, u8, &.{ j.list, "\n" });
        const run = try std.mem.concat(ar, u8, &.{ j.run, "\n" });
        const unlisted = try std.fmt.allocPrint(ar, "npm.yml: {s} does not list the tests that load libkomira from the build graph (//release/libkomira_tests.bxl:labels)", .{j.name});
        const not_run = try std.fmt.allocPrint(ar, "npm.yml: {s} does not run the listed tests that load libkomira (test --build-default-info)", .{j.name});
        // a list written by hand in place of the query
        try expectRefused(ar, try editJob(ar, text, j.name, list, "        run: echo //src/komira:komira > \"$RUNNER_TEMP/libkomira_tests.txt\"\n"), unlisted);
        // the list never run, or only built, which runs no mojo_test
        try expectRefused(ar, try editJob(ar, text, j.name, run, "          args: build //src/so:libkomira\n"), not_run);
        try expectRefused(ar, try editJob(ar, text, j.name, run, try std.mem.replaceOwned(u8, ar, run, "args: test ", "args: build ")), not_run);
        // run before it is listed
        const swapped = try editJob(ar, try editJob(ar, try editJob(ar, text, j.name, list, "        run: LIST\n"), j.name, run, list), j.name, "        run: LIST\n", run);
        try expectRefused(ar, swapped, try std.fmt.allocPrint(ar, "npm.yml: {s} runs the tests that load libkomira before it listed them", .{j.name}));
    }
    // the macOS job over the Linux library
    try expectRefused(ar, try editJob(ar, text, MACOS_JOB, MAC_LOADERS_RUN ++ "\n", LOADERS_RUN ++ "\n"), "npm.yml: build-macos-arm64 does not run the listed tests that load libkomira (test --build-default-info)");
    // a failing test passed over, or the tests skipped, in the job `test`
    const step = "      - name: the tests that load libkomira\n";
    try expectRefused(ar, try editJob(ar, text, "test", step, step ++ "        continue-on-error: true\n"), "npm.yml: test has continue-on-error: a failed test would leave the job green and the packages published");
    try expectRefused(ar, try editJob(ar, text, "test", step, step ++ "        if: false\n"), "npm.yml: a step of test has a condition: only Stop buck2 runs always(), and no test is skipped");
    // the macOS set built before the tests ran
    const job = try jobText(text, MACOS_JOB);
    const tests_at = std.mem.indexOf(u8, job, "      - name: list the tests that load libkomira").?;
    const set_at = std.mem.indexOf(u8, job, "      - name: build the npm packages with the macOS package").?;
    const keep_at = std.mem.indexOf(u8, job, "      - name: the directory holds the set with the macOS package, stamped").?;
    const moved = try std.mem.concat(ar, u8, &.{ job[0..tests_at], job[set_at..keep_at], job[tests_at..set_at], job[keep_at..] });
    try expectRefused(ar, try std.mem.replaceOwned(u8, ar, text, job, moved), "npm.yml: build-macos-arm64 builds the set with the macOS package before the tests that load libkomira passed");
}

test "the macOS job builds its set only after the TypeScript examples passed against the macOS package installed from a registry" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try read(ar);
    const left_out = "npm.yml: build-macos-arm64 does not run the TypeScript examples against the macOS package installed from a registry (//node/docs/tasks:install_from_registry_macos_arm64) on the farm's macOS workers";
    // the examples left out, another target in their place, or built for the Linux platform
    try expectRefused(ar, try editJob(ar, text, MACOS_JOB, " //node/docs/tasks:install_from_registry_macos_arm64\n", " //node/docs/tasks:install_from_registry\n"), left_out);
    try expectRefused(ar, try editJob(ar, text, MACOS_JOB, "args: build --target-platforms komira//tools/build/platforms:darwin-arm64 -c komira_release.mac_tree=true -c komira.package_stamp=${{ needs.build.outputs.build_number }} -c komira.package_commit=${{ needs.build.outputs.source_commit }} -c komira.package_timestamp_ms=${{ needs.build.outputs.timestamp_ms }} //node/docs/tasks", "args: build -c komira_release.mac_tree=true -c komira.package_stamp=${{ needs.build.outputs.build_number }} -c komira.package_commit=${{ needs.build.outputs.source_commit }} -c komira.package_timestamp_ms=${{ needs.build.outputs.timestamp_ms }} //node/docs/tasks"), left_out);
    // the examples from no stamp: they would install other bytes than the set's
    try expectRefused(ar, try editJob(ar, text, MACOS_JOB, "-c komira.package_timestamp_ms=${{ needs.build.outputs.timestamp_ms }} //node/docs/tasks:install_from_registry_macos_arm64", "//node/docs/tasks:install_from_registry_macos_arm64"), left_out);
    // the examples' step moved after the set's build
    const job = try jobText(text, MACOS_JOB);
    const ex_at = std.mem.indexOf(u8, job, "      # The catalogue's TypeScript examples against the same packages").?;
    const set_at = std.mem.indexOf(u8, job, "      - name: build the npm packages with the macOS package").?;
    const keep_at = std.mem.indexOf(u8, job, "      - name: the directory holds the set with the macOS package, stamped").?;
    const moved = try std.mem.concat(ar, u8, &.{ job[0..ex_at], job[set_at..keep_at], job[ex_at..set_at], job[keep_at..] });
    try expectRefused(ar, try std.mem.replaceOwned(u8, ar, text, job, moved), "npm.yml: build-macos-arm64 builds the set with the macOS package before the TypeScript examples passed against it: the examples run before the set's build");
    // the examples passed over
    try expectRefused(ar, try editJob(ar, text, MACOS_JOB, "      - name: the TypeScript examples against the macOS package installed by name from a registry, on the farm's macOS workers\n", "      - name: the TypeScript examples against the macOS package installed by name from a registry, on the farm's macOS workers\n        if: false\n"), "npm.yml: a step of build-macos-arm64 has a condition: only Stop buck2 runs always(), and no step of the install test or the set is skipped");
}

test "the test job, which the publish needs, runs the TypeScript examples against the package installed from a registry" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try read(ar);
    const left_out = "npm.yml: test does not run the TypeScript examples against the package installed from a registry (//node/docs/tasks:install_from_registry) from the build job's stamp";
    try expectRefused(ar, try editJob(ar, text, "test", " //node/docs/tasks:install_from_registry\n", " //node/docs/tasks:examples\n"), left_out);
    try expectRefused(ar, try editJob(ar, text, "test", "-c komira.package_timestamp_ms=${{ needs.build.outputs.timestamp_ms }} //node/docs/tasks:install_from_registry\n", "//node/docs/tasks:install_from_registry\n"), left_out);
}

test "only the publish job publishes, and it and the smoke have no checkout, no farm and no build" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try read(ar);
    const step = "      - name: publish early\n" ++ PUBLISH_RUN ++ "\n";
    try expectRefused(ar, try editJob(ar, text, "test", "      - name: Stop buck2\n", step ++ "      - name: Stop buck2\n"), "npm.yml: test runs npm_smoke publish: only the job publish publishes");
    try expectRefused(ar, try editJob(ar, text, "build", "      - name: Stop buck2\n", step ++ "      - name: Stop buck2\n"), "npm.yml: build runs npm_smoke publish: only the job publish publishes");
    try expectRefused(ar, try editJob(ar, text, "publish", PUBLISH_RUN ++ "\n", "        run: npm publish --access public\n"), "npm.yml: publish does not run npm_smoke publish on the set the build kept");
    try expectRefused(ar, try editJob(ar, text, "publish", "    steps:\n", "    steps:\n      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1\n"), "npm.yml: publish names actions/checkout: it has no checkout, no farm and no build");
    try expectRefused(ar, try editJob(ar, text, "smoke", "    steps:\n", "    steps:\n      - uses: ./.github/actions/farm-connect\n"), "npm.yml: smoke names farm-connect: it has no checkout, no farm and no build");
    try expectRefused(ar, try editJob(ar, text, "publish", "    steps:\n", "    steps:\n      - run: ./buck2 build //release:npm_packages\n"), "npm.yml: publish names buck2: it has no checkout, no farm and no build");
    try expectRefused(ar, try editJob(ar, text, "smoke", "npm_smoke\" smoke", "npm_smoke\" verify"), "npm.yml: smoke does not run npm_smoke smoke");
}

test "no token and no secret: a line outside a comment that names one is refused, and a comment may" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try read(ar);
    // a token from a variable, or from a secret, in the publish's environment
    const env = "        env:\n          NODE_AUTH_TOKEN: ${{ vars.TOKEN }}\n" ++ PUBLISH_RUN ++ "\n";
    try expectRefused(ar, try editJob(ar, text, "publish", PUBLISH_RUN ++ "\n", env), try bannedAt(ar, lineStarting(text, PUBLISH_RUN) + 1, "NODE_AUTH_TOKEN"));
    const secret = "        env:\n          TOKEN: ${{ secrets.NPM_TOKEN }}\n" ++ PUBLISH_RUN ++ "\n";
    try expectRefused(ar, try editJob(ar, text, "publish", PUBLISH_RUN ++ "\n", secret), try bannedAt(ar, lineStarting(text, PUBLISH_RUN) + 1, "NPM_TOKEN"));
    try expectRefused(ar, try editJob(ar, text, "smoke", "    permissions: {}\n", "    permissions: {}\n    env:\n      GH: ${{ secrets.GITHUB_TOKEN }}\n"), try bannedAt(ar, lineStarting(text, "  smoke:") + 7, "secrets"));
    // a token written into an npmrc
    try expectRefused(ar, try editJob(ar, text, "publish", PUBLISH_RUN ++ "\n", "        run: echo \"//registry.npmjs.org/:_authToken=x\" > .npmrc\n" ++ PUBLISH_RUN ++ "\n"), try bannedAt(ar, lineStarting(text, PUBLISH_RUN), "_authToken"));
    // the header says there is no NPM_TOKEN: a comment is not a use
    try t.expect(std.mem.indexOf(u8, text, "No NPM_TOKEN exists") != null);
}

/// The number of the first line of `text` that is exactly `line`.
fn lineStarting(text: []const u8, line: []const u8) usize {
    var it = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (it.next()) |l| {
        n += 1;
        if (std.mem.eql(u8, l, line)) return n;
    }
    unreachable;
}

/// The refusal of a line `n` that names `word`.
fn bannedAt(ar: std.mem.Allocator, n: usize, word: []const u8) ![]const u8 {
    return std.fmt.allocPrint(ar, "npm.yml:{d} names {s}: the workflow runs on a push to main alone, on a hosted runner, and holds no token or secret", .{ n, word });
}

/// The refusal of a line naming `word` written where the line `at` of the real text was.
fn banned(ar: std.mem.Allocator, text: []const u8, at: []const u8, word: []const u8) ![]const u8 {
    return bannedAt(ar, lineStarting(text, at), word);
}

test "the staged tests run when the publish passed, the macOS one also only when the macOS job did, and promote only after both and the smoke" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try read(ar);
    const promote_refused = "npm.yml: the condition of promote is not `" ++ PROMOTE_GATE[4..] ++ "`";
    // the promotion after a failed smoke, staged test or macOS staged test, or with the macOS one skipped
    try expectRefused(ar, try editJob(ar, text, "promote", " && needs.smoke.result == 'success'", ""), promote_refused);
    try expectRefused(ar, try editJob(ar, text, "promote", " && needs.staged-test.result == 'success'", ""), promote_refused);
    try expectRefused(ar, try editJob(ar, text, "promote", " && needs.staged-test-macos-arm64.result == 'success'", ""), promote_refused);
    try expectRefused(ar, try editJob(ar, text, "promote", "needs.staged-test-macos-arm64.result == 'success'", "needs.staged-test-macos-arm64.result != 'failure'"), promote_refused);
    try expectRefused(ar, try editJob(ar, text, "promote", PROMOTE_GATE ++ "\n", "    if: always()\n"), promote_refused);
    // the promotion not waiting for a staged test, or for the smoke
    try expectRefused(ar, try editJob(ar, text, "promote", "    needs: [build, publish, smoke, staged-test, staged-test-macos-arm64]\n", "    needs: [build, publish, smoke, staged-test]\n"), "npm.yml: promote does not have `needs: [build, publish, smoke, staged-test, staged-test-macos-arm64]`");
    try expectRefused(ar, try editJob(ar, text, "promote", "    needs: [build, publish, smoke, staged-test, staged-test-macos-arm64]\n", "    needs: [build, publish, staged-test, staged-test-macos-arm64]\n"), "npm.yml: promote does not have `needs: [build, publish, smoke, staged-test, staged-test-macos-arm64]`");
    // the macOS staged test without the macOS job's success: the set the publish took names no macOS package
    try expectRefused(ar, try editJob(ar, text, STAGED_MAC_JOB, " && needs.build-macos-arm64.result == 'success'", ""), "npm.yml: the condition of staged-test-macos-arm64 is not `" ++ STAGED_MAC_GATE[4..] ++ "`");
    try expectRefused(ar, try editJob(ar, text, STAGED_MAC_JOB, "    needs: [build, build-macos-arm64, publish]\n", "    needs: [build, publish]\n"), "npm.yml: staged-test-macos-arm64 does not have `needs: [build, build-macos-arm64, publish]`");
    // the Linux staged test before the publish passed
    try expectRefused(ar, try editJob(ar, text, STAGED_JOB, " && needs.publish.result == 'success'", ""), "npm.yml: the condition of staged-test is not `" ++ STAGED_GATE[4..] ++ "`");
    try expectRefused(ar, try editJob(ar, text, STAGED_JOB, "    needs: [build, publish]\n", "    needs: [build, test]\n"), "npm.yml: staged-test does not have `needs: [build, publish]`");
}

test "promote alone runs in the environment npm beside the publish, and the staged tests hold only the farm's identity" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try read(ar);
    try expectRefused(ar, try editJob(ar, text, "promote", "    environment: npm\n", "    environment: build\n"), "npm.yml: promote does not run in the environment npm");
    try expectRefused(ar, try editJob(ar, text, "promote", "      id-token: write\n", ""), "npm.yml: the permissions of promote are not exactly contents: read and id-token: write");
    try expectRefused(ar, try editJob(ar, text, STAGED_JOB, "    environment: build\n", "    environment: npm\n"), "npm.yml: staged-test does not run in the environment build");
    try expectRefused(ar, try editJob(ar, text, STAGED_MAC_JOB, "      contents: read\n", "      contents: write\n"), "npm.yml: the permissions of staged-test-macos-arm64 are not exactly contents: read and id-token: write");
    // no checkout, farm or build in the promotion
    try expectRefused(ar, try editJob(ar, text, "promote", "    steps:\n", "    steps:\n      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1\n"), "npm.yml: promote names actions/checkout: it has no checkout, no farm and no build");
    try expectRefused(ar, try editJob(ar, text, "promote", "    steps:\n", "    steps:\n      - uses: ./.github/actions/farm-connect\n"), "npm.yml: promote names farm-connect: it has no checkout, no farm and no build");
}

test "only promote moves latest, with the set the publish took" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try read(ar);
    const step = "      - name: promote early\n" ++ PROMOTE_RUN ++ "\n";
    try expectRefused(ar, try editJob(ar, text, "publish", "      - name: publish the platform packages, then the main package, under the tag next\n", step ++ "      - name: publish the platform packages, then the main package, under the tag next\n"), "npm.yml: publish runs npm_smoke promote: only the job promote moves latest");
    try expectRefused(ar, try editJob(ar, text, STAGED_JOB, "      - name: Stop buck2\n", step ++ "      - name: Stop buck2\n"), "npm.yml: staged-test runs npm_smoke promote: only the job promote moves latest");
    try expectRefused(ar, try editJob(ar, text, "promote", PROMOTE_RUN ++ "\n", "        run: npm dist-tag add @komira-ai/komira@0.1.7 latest\n"), "npm.yml: promote does not run npm_smoke promote on the set the publish took");
    // the promotion of the set without the macOS package, whatever the publish took
    try expectRefused(ar, try editJob(ar, text, "promote", SMOKE_SET ++ "\n", "          name: npm-set-${{ github.sha }}\n"), "npm.yml: promote does not download the set the publish took (needs.publish.outputs.set)");
}

test "each staged test downloads the set the publish took and the staged version, then runs the examples against it on the farm" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try read(ar);
    // another set than the publish's
    try expectRefused(ar, try editJob(ar, text, STAGED_JOB, SMOKE_SET ++ "\n", "          name: npm-set-${{ github.sha }}\n"), "npm.yml: staged-test does not download the set the publish took (needs.publish.outputs.set)");
    // no download from the registry: the examples would run on nothing, or on bytes from elsewhere
    try expectRefused(ar, try editJob(ar, text, STAGED_JOB, FETCH_RUN ++ "\n", "        run: true\n"), "npm.yml: staged-test does not download the staged version from the registry into node/docs/tasks/npmjs with npm_smoke fetch");
    try expectRefused(ar, try editJob(ar, text, STAGED_MAC_JOB, "--out \"$GITHUB_WORKSPACE/node/docs/tasks/npmjs\"", "--out \"$RUNNER_TEMP/npmjs\""), "npm.yml: staged-test-macos-arm64 does not download the staged version from the registry into node/docs/tasks/npmjs with npm_smoke fetch");
    // the examples against the tarballs built here, or on Linux in the macOS job
    try expectRefused(ar, try editJob(ar, text, STAGED_JOB, STAGED_EXAMPLES ++ "\n", "          args: build //node/docs/tasks:install_from_registry\n"), "npm.yml: staged-test does not run the TypeScript examples against the staged version (//node/docs/tasks:install_from_npmjs)");
    try expectRefused(ar, try editJob(ar, text, STAGED_MAC_JOB, "args: build --target-platforms komira//tools/build/platforms:darwin-arm64 -c komira_release.mac_tree=true //node", "args: build -c komira_release.mac_tree=true //node"), "npm.yml: staged-test-macos-arm64 does not run the TypeScript examples against the staged version (//node/docs/tasks:install_from_npmjs_macos_arm64 for darwin-arm64)");
    // the examples before the download
    const job = try jobText(text, STAGED_JOB);
    const fetch_at = std.mem.indexOf(u8, job, "      - name: download the staged version from the registry by name, held to the set\n").?;
    const connect_at = std.mem.indexOf(u8, job, "      - uses: ./.github/actions/farm-connect\n").?;
    const stop_at = std.mem.indexOf(u8, job, STOP_STEP ++ "\n").?;
    const moved = try std.mem.concat(ar, u8, &.{ job[0..fetch_at], job[connect_at..stop_at], job[fetch_at..connect_at], job[stop_at..] });
    try expectRefused(ar, try std.mem.replaceOwned(u8, ar, text, job, moved), "npm.yml: staged-test runs the examples before it downloaded the staged version");
    // a failed example passed over, or a step skipped
    try expectRefused(ar, try editJob(ar, text, STAGED_JOB, "      - name: the TypeScript examples against the staged version as the registry serves it\n", "      - name: the TypeScript examples against the staged version as the registry serves it\n        continue-on-error: true\n"), "npm.yml: staged-test has continue-on-error: a failed example would leave the job green and the version promoted");
    try expectRefused(ar, try editJob(ar, text, STAGED_MAC_JOB, "      - name: download the staged version from the registry by name, held to the set\n", "      - name: download the staged version from the registry by name, held to the set\n        if: false\n"), "npm.yml: a step of staged-test-macos-arm64 has a condition: only Stop buck2 runs always(), and no step of the download or the examples is skipped");
}
