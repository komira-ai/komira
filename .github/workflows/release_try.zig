//! The job that tries the staged set before any registry is sent it, `mopm-try`, for //:release_workflow_cases
//! (release_workflow_test.zig imports this file, calls `checkTry` from its `check` and runs its tests).
//!
//! `mopm-stage` builds the packages, stages the set S, holds its plan to the whole release and keeps S as the
//! artifact `mopm-staged-<sha>`. `mopm-try`, a job of its own so that each job's `timeout-minutes` is set from
//! its own measured worst case (docs/ci.md, "The mopm jobs"), takes S from that artifact, checks every file of
//! it against `plan.json`, runs the README e2e of every package on the files that matched, on the farm, and then
//! `mopm publish --staged --dry-run`. What the cases catch:
//!  - the job is there once, needs exactly `mopm-stage`, has no condition of its own (it runs wherever
//!    `mopm-stage` ran: on every push and on a manual run), holds the environment `build` and the permissions
//!    `contents: read` and `id-token: write` (for farm-connect), carries a `timeout-minutes` of its own (with
//!    none, GitHub's default of six hours would bound it), and ignores no failure;
//!  - the set: it downloads `mopm-staged-<sha>` and no other artifact, once, and runs `release_staged_verify
//!    verify` on it into `release/staged_set` before the e2e, so the e2e tries exactly the bytes `mopm-stage`
//!    kept, and nothing else of the job writes that directory;
//!  - the e2e: `-c komira_release.staged=stage` at this run's version (0.1.<run number>), after it joined the
//!    farm, asserted remote, with no macOS keys (the job writes none), the job's one farm build;
//!  - the dry-run: `mopm publish --staged release/staged_set --registry prod --dry-run`, after the e2e, and no
//!    other verb that writes to a registry or exchanges an identity;
//!  - `mopm-stage` itself runs neither the e2e nor the dry-run any more, so its bound is its build's alone;
//!  - nothing is sent a set `mopm-try` did not pass on: `beta-stage` and `prod-stage`, the two jobs that open a
//!    group on a registry, need it (their exact `needs` are checkJobs's, in release_publish_group.zig and
//!    release_workflow_test.zig).
//! Each defect is written into the real release.yml and must be refused with its message.

const std = @import("std");
const t = std.testing;
const wf = @import("release_workflow_test.zig");

pub const TRY_JOB = "mopm-try";
const TRY_NEEDS = "    needs: mopm-stage";
const TRY_ENVIRONMENT = "    environment: build";
const TRY_BOUND = "    timeout-minutes: ";
const STAGED_DOWNLOAD = "          name: mopm-staged-${{ github.sha }}";
pub const TRY_VERIFY_RUN = "        run: '\"$RUNNER_TEMP/mopm-publish/release_staged_verify\" verify --staged \"$RUNNER_TEMP/mopm-publish/staged\" --out release/staged_set'";
pub const TRY_DRY_RUN = "        run: '\"$RUNNER_TEMP/mopm-publish/mopm\" publish --staged release/staged_set --registry prod --dry-run'";
/// What no line of `mopm-try` may contain: it sends nothing to a registry and asks for no identity (the dry-run's
/// own line excepted).
const TRY_FORBIDDEN = [_][]const u8{ "--oidc", "--abort", "--no-commit", "yank", "login", "curl", "wget", "-X PUT", "-X POST", "--request", "--data", "--upload-file" };

fn count(lines: []const []const u8, needle: []const u8) usize {
    var n: usize = 0;
    for (lines) |l| if (std.mem.indexOf(u8, l, needle) != null) {
        n += 1;
    };
    return n;
}

/// Null if `mopm-try` holds its contract (the header), else the refusal.
pub fn checkTry(ar: std.mem.Allocator, text: []const u8) !?[]const u8 {
    var n: usize = 0;
    const job = (try wf.jobLines(ar, text, TRY_JOB, &n)) orelse return "no job mopm-try: the staged set would reach a registry untried";
    if (n != 1) return "mopm-try is defined more than once";
    if (!wf.has(job, TRY_NEEDS)) return "mopm-try: needs is not exactly `needs: mopm-stage`";
    for (job) |l| if (std.mem.startsWith(u8, l, "    if:")) return "mopm-try has a condition: it runs wherever mopm-stage ran";
    if (!wf.has(job, TRY_ENVIRONMENT) or count(job, "    environment:") != 1) return "mopm-try: environment is not `environment: build`";
    var bounds: usize = 0;
    for (job) |l| if (std.mem.startsWith(u8, l, TRY_BOUND)) {
        const minutes = std.fmt.parseInt(u32, l[TRY_BOUND.len..], 10) catch return "mopm-try: timeout-minutes is not a number";
        if (minutes == 0) return "mopm-try: timeout-minutes is 0";
        bounds += 1;
    };
    if (bounds != 1) return "mopm-try does not have exactly one timeout-minutes of its own (with none, GitHub's six hours would bound it)";
    if (!wf.has(job, "    permissions:") or !wf.has(job, "      contents: read") or !wf.has(job, "      id-token: write") or count(job, ": write") != 1)
        return "mopm-try: permissions are not exactly contents: read and id-token: write (for farm-connect)";
    if (wf.mentions(job, "continue-on-error")) return "mopm-try ignores a failure";
    for (job) |l| {
        if (std.mem.indexOf(u8, l, "|| true") != null and !std.mem.eql(u8, l, "        run: ./buck2 kill || true")) return "mopm-try ignores a failure";
        for (TRY_FORBIDDEN) |word| {
            if (std.ascii.indexOfIgnoreCase(l, word) != null) return "mopm-try publishes, yanks, logs in or exchanges an identity: it only tries the set";
        }
        // a step's name may say what it runs; any other line that runs `publish --...` is the dry-run, as written
        if (!std.mem.startsWith(u8, l, "      - name:") and std.mem.indexOf(u8, l, "publish --") != null and !std.mem.eql(u8, l, TRY_DRY_RUN))
            return "mopm-try runs a mopm publish other than the dry-run";
    }
    // the set mopm-stage kept, and no other artifact
    var downloads: usize = 0;
    for (job) |l| if (std.mem.startsWith(u8, l, "          name: ")) {
        if (!std.mem.eql(u8, l, STAGED_DOWNLOAD)) return "mopm-try downloads an artifact other than mopm-staged-<sha>: it tries the set mopm-stage kept";
        downloads += 1;
    };
    if (downloads != 1) return "mopm-try does not download the set mopm-stage kept (mopm-staged-<sha>) once";
    const download_at = wf.lineAt(job, STAGED_DOWNLOAD).?;
    const verify_at = wf.lineAt(job, TRY_VERIFY_RUN) orelse return "mopm-try does not check the kept set against its plan into release/staged_set (release_staged_verify verify)";
    if (count(job, "release_staged_verify\" ") != 1) return "mopm-try runs release_staged_verify more than once";
    if (!(download_at < verify_at)) return "mopm-try checks the set before it has it";
    // the e2e, on what verify wrote, at this run's version, on the farm
    const connect_at = wf.lineAt(job, wf.E2E_FARM_CONNECT) orelse return "mopm-try does not join the farm";
    const e2e_at = wf.lineAt(job, wf.PROD_E2E_RUN) orelse return "mopm-try does not run the e2e on the staged set at this run's version (staged=stage, beta_version=0.1.<run number>)";
    if (!(verify_at < e2e_at)) return "mopm-try runs the e2e before it checked the set against its plan";
    if (!(connect_at < e2e_at)) return "mopm-try runs the e2e before it joins the farm";
    if (count(job, "uses: ./.github/actions/buck2-farm") != 1) return "mopm-try has a farm build other than the e2e";
    if (e2e_at + 1 >= job.len or !std.mem.eql(u8, job[e2e_at + 1], wf.E2E_ASSERT) or count(job, "assert-remote:") != 1)
        return "mopm-try has a farm step that is not asserted remote";
    if (count(job, "darwin") != 0) return "mopm-try names the macOS keys: it configures no macOS platform";
    // nothing but verify writes the directory the e2e and the dry-run read
    for (job) |l| if (std.mem.indexOf(u8, l, "staged_set") != null and !std.mem.eql(u8, l, TRY_VERIFY_RUN) and !std.mem.eql(u8, l, TRY_DRY_RUN))
        return "mopm-try names release/staged_set other than in verify and the dry-run";
    const dry_at = wf.lineAt(job, TRY_DRY_RUN) orelse return "mopm-try does not run mopm publish --staged release/staged_set --registry prod --dry-run";
    if (!(e2e_at < dry_at)) return "mopm-try runs the dry-run before the e2e";

    // mopm-stage hands the set on and tries none of it itself
    var sn: usize = 0;
    const stage = (try wf.jobLines(ar, text, "mopm-stage", &sn)) orelse return "no job mopm-stage";
    if (count(stage, "//release/readme_e2e/verify") != 0) return "mopm-stage runs the README e2e: it is mopm-try's, so that mopm-stage's bound is its build's";
    if (count(stage, "--dry-run") != 0) return "mopm-stage runs the dry-run: it is mopm-try's";
    return null;
}

test "release.yml holds the contract of mopm-try" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try wf.readWorkflow(ar);
    if (try checkTry(ar, text)) |why| {
        std.debug.print("release.yml: {s}\n", .{why});
        return error.Refused;
    }
    // the whole contract holds too, with this job in it
    try t.expect((try wf.check(ar, text)) == null);
}

const HEAD = "  mopm-try:\n" ++ TRY_NEEDS ++ "\n    runs-on: ubuntu-24.04\n" ++ TRY_ENVIRONMENT ++ "\n";

test "a mopm-try that is missing, twice, or under another needs, condition, environment, bound or permissions is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try wf.readWorkflow(ar);
    try wf.expectRefused(ar, try wf.replaced(ar, text, "  mopm-try:\n", "  mopm-try-old:\n"), "no job mopm-try");
    try wf.expectRefused(ar, try wf.replaced(ar, text, "  beta-stage:\n", "  mopm-try:\n    runs-on: ubuntu-24.04\n\n  beta-stage:\n"), "mopm-try is defined more than once");
    inline for ([_][]const u8{ "    needs: release\n", "    needs: [mopm-stage, release]\n", "" }) |w|
        try wf.expectRefused(ar, try wf.replaced(ar, text, HEAD, "  mopm-try:\n" ++ w ++ HEAD["  mopm-try:\n".len + TRY_NEEDS.len + 1 ..]), "mopm-try: needs is not exactly");
    // no condition: a push-only or a success-only one would let a manual run, or a rerun, skip the try
    inline for ([_][]const u8{ "    if: github.event_name == 'push'\n", "    if: always()\n" }) |w|
        try wf.expectRefused(ar, try wf.replaced(ar, text, HEAD, HEAD ++ w), "mopm-try has a condition");
    try wf.expectRefused(ar, try wf.replaced(ar, text, HEAD, HEAD[0 .. HEAD.len - TRY_ENVIRONMENT.len - 1] ++ "    environment: prod\n"), "mopm-try: environment is not");
    try wf.expectRefused(ar, try wf.replaced(ar, text, HEAD, HEAD[0 .. HEAD.len - TRY_ENVIRONMENT.len - 1]), "mopm-try: environment is not");
    // its own bound: none, twice, zero, not a number
    const bound = HEAD ++ "    timeout-minutes: 60\n";
    try wf.expectRefused(ar, try wf.replaced(ar, text, bound, HEAD), "mopm-try does not have exactly one timeout-minutes of its own");
    try wf.expectRefused(ar, try wf.replaced(ar, text, bound, bound ++ "    timeout-minutes: 60\n"), "mopm-try does not have exactly one timeout-minutes of its own");
    try wf.expectRefused(ar, try wf.replaced(ar, text, bound, HEAD ++ "    timeout-minutes: 0\n"), "mopm-try: timeout-minutes is 0");
    try wf.expectRefused(ar, try wf.replaced(ar, text, bound, HEAD ++ "    timeout-minutes: sixty\n"), "mopm-try: timeout-minutes is not a number");
    const perms = bound ++ "    permissions:\n      contents: read\n";
    try wf.expectRefused(ar, try wf.replaced(ar, text, perms, bound ++ "    permissions:\n      contents: write\n"), "mopm-try: permissions are not exactly");
    try wf.expectRefused(ar, try wf.replaced(ar, text, perms, perms ++ "      packages: write\n"), "mopm-try: permissions are not exactly");
    try wf.expectRefused(ar, try wf.replaced(ar, text, bound, bound ++ "    continue-on-error: true\n"), "mopm-try ignores a failure");
}

test "each edit of mopm-try's steps that breaks the contract is refused with its message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try wf.readWorkflow(ar);
    const download = STAGED_DOWNLOAD ++ "\n          path: ${{ runner.temp }}/mopm-publish\n      - name: the kept tools are executable\n";
    const verify_step = "      - name: check the kept set against the plan\n" ++ TRY_VERIFY_RUN ++ "\n";
    const e2e_step = "      - name: the README e2e against the staged set\n        uses: ./.github/actions/buck2-farm\n        with:\n" ++ wf.PROD_E2E_RUN ++ "\n" ++ wf.E2E_ASSERT ++ "\n";
    const dry_step = "      - name: mopm publish --staged --dry-run\n" ++ TRY_DRY_RUN ++ "\n";
    // the comment between the e2e step and the dry-run's
    const reads = "      # Reads plan.json and hashes every file; sends nothing and reads no token.\n";
    // the set mopm-stage kept, once, and no other artifact
    try wf.expectRefused(ar, try wf.replaced(ar, text, download, "          name: mopm-beta-staged-${{ github.sha }}" ++ download[STAGED_DOWNLOAD.len..]), "mopm-try takes an artifact of the other registry (mopm-beta-...)");
    try wf.expectRefused(ar, try wf.replaced(ar, text, download, "          name: release-${{ github.sha }}" ++ download[STAGED_DOWNLOAD.len..]), "mopm-try downloads an artifact other than mopm-staged-<sha>");
    try wf.expectRefused(ar, try wf.replaced(ar, text, verify_step, verify_step ++ "      - uses: actions/download-artifact@3e5f45b2cfb9172054b4087a40e8e0b5a5461e7c # v8.0.1\n        with:\n" ++ STAGED_DOWNLOAD ++ "\n          path: x\n"), "mopm-try does not download the set mopm-stage kept (mopm-staged-<sha>) once");
    // the download before verify, the farm joined before the e2e
    const dl_step = "      - uses: actions/download-artifact@3e5f45b2cfb9172054b4087a40e8e0b5a5461e7c # v8.0.1\n        with:\n" ++ STAGED_DOWNLOAD ++ "\n          path: ${{ runner.temp }}/mopm-publish\n";
    const kept = "      - name: the kept tools are executable\n";
    try wf.expectRefused(ar, try wf.replaced(ar, try wf.replaced(ar, text, dl_step ++ kept, kept), verify_step, verify_step ++ dl_step), "mopm-try checks the set before it has it");
    const connect = wf.E2E_FARM_CONNECT ++ "\n        with:\n          ts-client-id: ${{ vars.TS_CLIENT_ID }}\n";
    const try_connect = "        run: chmod +x \"$RUNNER_TEMP/mopm-publish/mopm\" \"$RUNNER_TEMP/mopm-publish/release_staged_verify\"\n" ++ connect;
    const no_connect = "        run: chmod +x \"$RUNNER_TEMP/mopm-publish/mopm\" \"$RUNNER_TEMP/mopm-publish/release_staged_verify\"\n      - with:\n          ts-client-id: ${{ vars.TS_CLIENT_ID }}\n";
    try wf.expectRefused(ar, try wf.replaced(ar, text, try_connect, no_connect), "mopm-try does not join the farm");
    try wf.expectRefused(ar, try wf.replaced(ar, try wf.replaced(ar, text, try_connect, no_connect), dry_step, dry_step ++ wf.E2E_FARM_CONNECT ++ "\n"), "mopm-try runs the e2e before it joins the farm");
    // verify, before the e2e, once, and the only writer of the directory the e2e reads
    try wf.expectRefused(ar, try wf.replaced(ar, text, verify_step, ""), "mopm-try does not check the kept set against its plan");
    try wf.expectRefused(ar, try wf.replaced(ar, text, verify_step, "      - name: keep\n        run: cp -r \"$RUNNER_TEMP/mopm-publish/staged\" release/staged_set\n"), "mopm-try does not check the kept set against its plan");
    try wf.expectRefused(ar, try wf.replaced(ar, text, verify_step, verify_step ++ verify_step), "mopm-try runs release_staged_verify more than once");
    try wf.expectRefused(ar, try wf.replaced(ar, try wf.replaced(ar, text, verify_step, ""), dry_step, dry_step ++ verify_step), "mopm-try runs the e2e before it checked the set against its plan");
    try wf.expectRefused(ar, try wf.replaced(ar, text, verify_step, verify_step ++ "      - run: cp extra.conda release/staged_set/\n"), "mopm-try names release/staged_set other than in verify and the dry-run");
    // the e2e: at this run's version, on the farm, asserted remote, the one farm build, no macOS keys
    const e2e_wrong = "mopm-try does not run the e2e on the staged set at this run's version";
    try wf.expectRefused(ar, try wf.replaced(ar, text, e2e_step ++ reads, ""), e2e_wrong);
    try wf.expectRefused(ar, try wf.replaced(ar, text, wf.PROD_E2E_RUN ++ "\n" ++ wf.E2E_ASSERT ++ "\n      # Reads plan.json", "          args: build -c komira_release.staged=stage //release/readme_e2e/verify:all\n" ++ wf.E2E_ASSERT ++ "\n      # Reads plan.json"), e2e_wrong);
    try wf.expectRefused(ar, try wf.replaced(ar, text, wf.PROD_E2E_RUN ++ "\n" ++ wf.E2E_ASSERT ++ "\n      # Reads plan.json", "          args: build -c komira_release.staged=stage -c komira_release.beta_version=0.1.${{ github.run_attempt }} //release/readme_e2e/verify:all\n" ++ wf.E2E_ASSERT ++ "\n      # Reads plan.json"), e2e_wrong);
    try wf.expectRefused(ar, try wf.replaced(ar, text, e2e_step ++ reads, "      - name: the README e2e against the staged set\n        uses: ./.github/actions/buck2-farm\n        with:\n" ++ wf.PROD_E2E_RUN ++ "\n" ++ reads), "mopm-try has a farm step that is not asserted remote");
    try wf.expectRefused(ar, try wf.replaced(ar, text, e2e_step ++ reads, e2e_step ++ e2e_step ++ reads), "mopm-try has a farm build other than the e2e");
    try wf.expectRefused(ar, try wf.replaced(ar, text, verify_step ++ "      # TRY.", verify_step ++ "      - name: other\n        uses: ./.github/actions/buck2-farm\n        with:\n          args: build //release:mopm_artifacts\n      # TRY."), "mopm-try has a farm build other than the e2e");
    try wf.expectRefused(ar, try wf.replaced(ar, text, HEAD, HEAD ++ "    env:\n      MAC: ${{ runner.temp }}/darwin.buckconfig\n"), "mopm-try names the macOS keys");
    // the dry-run: after the e2e, on the verified set, prod, and no publish that writes
    try wf.expectRefused(ar, try wf.replaced(ar, text, dry_step, ""), "mopm-try does not run mopm publish --staged release/staged_set --registry prod --dry-run");
    try wf.expectRefused(ar, try wf.replaced(ar, try wf.replaced(ar, text, dry_step, ""), verify_step, verify_step ++ dry_step), "mopm-try runs the dry-run before the e2e");
    try wf.expectRefused(ar, try wf.replaced(ar, text, dry_step, dry_step ++ "      - run: '\"$RUNNER_TEMP/mopm-publish/mopm\" publish --staged release/staged_set --registry prod'\n"), "mopm-try runs a mopm publish other than the dry-run");
    try wf.expectRefused(ar, try wf.replaced(ar, text, dry_step, dry_step ++ "      - run: ./mopm publish --staged release/staged_set --registry prod\n"), "mopm-try runs a mopm publish other than the dry-run");
    try wf.expectRefused(ar, try wf.replaced(ar, text, dry_step, dry_step ++ "      - run: '\"$RUNNER_TEMP/mopm-publish/mopm\" publish --staged release/staged_set --registry prod --oidc --no-commit'\n"), "mopm-try publishes, yanks, logs in or exchanges an identity");
    try wf.expectRefused(ar, try wf.replaced(ar, text, dry_step, dry_step ++ "      - run: mopm yank --group g --registry prod --reason x\n"), "mopm-try publishes, yanks, logs in or exchanges an identity");
    try wf.expectRefused(ar, try wf.replaced(ar, text, TRY_DRY_RUN ++ "\n", TRY_DRY_RUN[0 .. TRY_DRY_RUN.len - 1] ++ " || true'\n"), "mopm-try ignores a failure");
}

test "a mopm-stage that tries the set itself, or a stage on a registry that does not need mopm-try, is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text = try wf.readWorkflow(ar);
    const keep = "      - name: keep the staged set\n";
    const e2e_step = "      - name: the README e2e against the staged set\n        uses: ./.github/actions/buck2-farm\n        with:\n          args: build -c komira_release.staged=stage //release/readme_e2e/verify:all\n";
    try wf.expectRefused(ar, try wf.replaced(ar, text, keep, e2e_step ++ keep), "mopm-stage runs the README e2e: it is mopm-try's");
    try wf.expectRefused(ar, try wf.replaced(ar, text, keep, "      - run: '\"$RUNNER_TEMP/mopm-publish/mopm\" publish --staged release/staged_set --registry prod --dry-run'\n" ++ keep), "mopm-stage runs the dry-run: it is mopm-try's");
    // beta-stage and prod-stage open a group on a registry: each needs mopm-try
    try wf.expectRefused(ar, try wf.replaced(ar, text, "  beta-stage:\n    needs: [release, mopm-stage, mopm-try]\n", "  beta-stage:\n    needs: [release, mopm-stage]\n"), "beta-stage: needs is not exactly `needs: [release, mopm-stage, mopm-try]`");
    try wf.expectRefused(ar, try wf.replaced(ar, text, "    needs: [release, mopm-stage, mopm-try, beta-commit]\n", "    needs: [release, mopm-stage, beta-commit]\n"), "prod-stage: needs is not exactly `needs: [release, mopm-stage, mopm-try, beta-commit]`");
}
