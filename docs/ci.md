# Continuous integration

A pull request from a branch of this repository runs ONE check: `pr / check`,
and the same check runs again on each pull request in [the merge queue](#the-merge-queue),
on top of the ones ahead of it, before it reaches `main`. The check is
the job `check` of [`.github/workflows/pr.yml`](#pryml-the-pull-requests-check),
a workflow of its own, on a GitHub-hosted runner that reaches the build farm
over a tailnet. The runner is
a thin buck2 client: it checks the repository out and asks the farm to build
and test the targets the change reaches ([pr.yml](#pryml-the-pull-requests-check)).
Nothing is compiled on the runner.

| event | runs |
|---|---|
| push to `main` | [`release.yml`](#releaseyml-the-release): builds the release set and publishes the mopm packages to the prod registry, on every push (no schedule, no switch); when that run ends, [`main_red.yml`](#main_redyml-the-main-red-alert). And, when the push changes more than documentation, the TestPyPI half of [`pypi.yml`](#pypiyml-publishing-the-python-package): builds the `komira` wheel on the farm, installs the wheel file on a fresh runner per supported Python, uploads it to TestPyPI, installs it from there per supported Python and runs the quickstart, and records the version when all of that passed. And, on the same pushes, [the macOS arm64 wheel in `pypi.yml`](#the-macos-arm64-wheel-in-pypiyml): the same for the macOS arm64 wheel of the same version, in jobs of the same run. And, on the same pushes, [`npm.yml`](#npmyml-publishing-the-npm-packages): builds the npm packages on the farm and runs their install test on each pinned Node.js, the macOS arm64 package's on the farm's macOS workers ([the macOS package in `npm.yml`](#the-macos-package-in-npmyml)); it publishes them while `release/npm_publish.txt` says `publish: on`, which it does |
| push to `main` that changes more than documentation, and manual (`workflow_dispatch`) | [`release-macos.yml`](#the-macos-build-of-the-release): builds the macOS set with its welded tests, the macOS Python harness tests and every `//src` library for darwin-arm64 on the farm's Macs, then configures and analyses the release's macOS set; the only macOS check of the code, after the merge |
| push to `main` | [`corpus.yml`](#corpusyml-the-build-files-as-the-engine-reads-them-not-a-gate): buildrules' build engine reads every `BUCK` file of the merged commit, and its targets are compared with Buck2's uquery of the same commit; informational |
| push to `main` | [`coverage.yml`](#coverageyml-the-coverage-of-each-merge-not-a-gate): the coverage of the Mojo packages the push touches, as the check run `coverage` on the merged commit; informational |
| pull request from a branch of this repository | `pr / check`, which builds nothing for macOS |
| merge group of the [merge queue](#the-merge-queue) (`merge_group`) | `pr / check` on the group's head commit, which is what `main` becomes, and in the same run the job `group_watch`, which cancels the run once the queue drops the group ([A dropped group's run stops](#a-dropped-groups-run-stops)) |
| pull request from a fork | nothing: no farm job runs ([below](#pull-requests-from-forks)) |
| manual (`workflow_dispatch`) | [`release.yml`](#releaseyml-the-release), on the chosen ref, with a reason |
| daily at 05:17 UTC (schedule) and manual (`workflow_dispatch`), on `main` | [the promotion of `pypi.yml`](#the-promotion): the newest version whose TestPyPI smoke passed, downloaded from TestPyPI and held to the sha256 its build recorded, is uploaded to PyPI and installed from there per supported Python; no build. At the same time, [the macOS wheel's promotion jobs in `pypi.yml`](#the-macos-arm64-wheel-in-pypiyml): the same for the macOS arm64 wheel, smoked on a hosted macOS runner |
| weekly (schedule) and manual | [`kpin-update.yml`](../tools/build/kpin/README.md#the-weekly-update): updates the pins and opens one pull request; no farm, and its pull request does not start `pr / check` by itself. A manual run with `real_hosts` instead checks kpin against the real registries |

There is no separate static or lint job, and no other pull request check. The scheduled
runs are the [build-system self-tests](#build-system-self-tests), which are not
the gate, the weekly [`kpin-update.yml`](../tools/build/kpin/README.md#the-weekly-update),
which opens a pull request and gates nothing, and the daily
[promotion of `pypi.yml`](#the-promotion), which publishes the newest Python
package that passed its TestPyPI smoke, each wheel (Linux, macOS) its own newest, and gates nothing.
`ci.yml` and its check `ci / build` no longer exist. The whole-repository
`//...` build they ran on every push to `main` is not run by any workflow now;
a pull request's check builds and tests the targets the change affects, and
`//ci:pr`, the aggregate of every check, holds every check target of the graph
(a guard fails when one is left out), so a change to any target is built
by the check.

## What the check builds

The build is the gate: building a target runs the tests welded to it and to its
dependencies, so the check points at build targets and nothing else. What a
build of the whole repository covers, and so what the affected targets add up to:

1. **`./buck2 build //...`** builds every target of the komira cell on the
   farm. That is more than compiling:
   - A Mojo library or binary that declares `tests = [...]` cannot build
     unless those tests pass, and it builds only on dependencies whose own
     welded tests passed
     ([tools/build/mojo/README.md](../tools/build/mojo/README.md)). So
     building a release target tests every unit it depends on, then the
     target itself.
   - The lints are validations of the targets they guard
     ([tools/build/lint/defs.bzl](../tools/build/lint/defs.bzl)): shellcheck
     over every shell script, the test scripts of
     [tools/build/tests](../tools/build/tests/README.md) included (their
     own cell, reached through `//:tests_lints`); actionlint over the
     workflows; every `uses:` pinned to a commit SHA; every push to `main`
     in a concurrency group of its own; no remote-execution endpoint in a
     committed file; every relative link and anchor in the repository's
     Markdown resolving (`//:docs`, a `markdown_docs` target); and the
     shared core of [AGENTS.md](../AGENTS.md) equal byte for byte to its
     canonical copy and that copy's recorded SHA-256, with `CLAUDE.md`
     importing `AGENTS.md` (`//:agents_md_cases`). The lint of
     the scripts the Mojo and Rust rules run
     is reached through their toolchains, so no Mojo or Rust target builds
     while one of those scripts has a finding. The linters are pinned
     downloads, run on the farm like any other action.
2. **`./buck2 test //...`** runs the standalone tests (`mojo_test` and
   friends).
3. **`./buck2 build --keep-going tests//functional/...`** builds every
   positive target of the `tests` cell, which `//...` does not reach (it is a
   cell of its own so that `//...` holds no target that fails by design). A
   target there that does not build fails the check; the targets that must fail
   are `tests//negative`, built as `expect_red`s by the
   [self-tests](#build-system-self-tests) and not by this one. Every target of `tests//functional` is meant to build, so nothing
   there is excluded: a probe or fixture that is expected to fail belongs in
   `tests//negative`.
A contributor runs the same three commands on any client. A green local
`./buck2 build //... && ./buck2 test //...` is the whole-repository form of
what `pr / check` proves for the targets a change affects, dead Markdown links included (`//:docs`).

Publishing is not part of the check. The release workflow
[release.yml](#releaseyml-the-release) has no `pull_request` trigger: a pull
request never starts it and never shows a skipped release job.

## The runner

A GitHub-hosted `ubuntu-24.04` virtual machine, fresh for every job, so nothing
from one job survives into the next. It holds `git`, and what
[`./buck2`](../buck2) needs: `sh`, `curl`, `zstd` and `sha256sum`.
The self-tests also need `readelf` and `objdump`, and `docker` for the image
run leg of the format test (skipped without it). Its JSON, tar and Mach-O
reads are a Mojo tool,
[`//tools/build/inspect:inspect`](../tools/build/inspect/inspect.mojo), built
on the farm like any other target.

### How it reaches the farm

The first step of each farm job is the local action
[`.github/actions/farm-connect`](../.github/actions/farm-connect/action.yml).
It does three things, in this order:

1. **Joins the tailnet** as a node tagged `tag:ci`
   (`tailscale/github-action`). The credential is workload identity
   federation: the job asks GitHub for an OIDC token and Tailscale trusts
   tokens whose subject is this repository, so no Tailscale secret is stored
   anywhere. The tailnet policy lets `tag:ci` reach the farm's nodes on the
   one port of the remote-execution service and nothing else.
2. **Waits for the farm to answer, and refuses to go on unless it does.** It
   opens a TCP connection to the farm's port, giving each try 5 s with 5 s
   between two, until one is accepted or `farm-wait-minutes` (20 by default,
   a whole number from 1 to 120) have passed since the first; the probe that
   starts at the bound is the last. A new node can take a few seconds to get
   its routes, and the connection between the runner and the farm can be lost
   for minutes at a time. Each minute without an answer prints
   `farm-connect: the farm has not answered for <N> min <M> s; waiting up to <W> min 0 s`
   in the job log. When the farm answers after the first try failed, the job
   summary gets `farm-connect: farm unreachable for <N> min <M> s; went on when it answered (probe <n>)`;
   when the bound passes, the job summary gets
   `farm-connect: farm unreachable for <N> min <M> s, the longest wait; not building`
   and the step fails. buck2 with no farm configured builds on the machine it
   runs on, so a job that cannot reach the farm must fail, not quietly build on
   the runner: the wait never falls back to a local build.
3. **Writes the farm's machine buckconfig**, `~/.buckconfig.d/farm.buckconfig`
   (buck2 reads `~/.buckconfig.d/` and `/etc/buckconfig.d/`): the
   `[buck2_re_client]` addresses, instance name, `tls` and
   `execution_concurrency_limit`, and `linux_x86_64_properties` under
   `[komira_re]`. It also writes two keys for a slow connection to the farm
   (through a tailnet relay it carries a few MB/s for all of a job's
   uploads): `grpc_keepalive_timeout_secs = 120`, since buck2's default of
   10 s to answer a PING drops a connection whose PING waits behind upload
   data, with every stream on it, and the farm's uplink can freeze for up
   to about 70 s, which a 120 s wait outlasts (a dead farm is still given
   up on 150 s after the last read: 30 s to the PING, 120 s to its answer);
   and `max_concurrent_uploads_per_action = 4`, so fewer streams share the
   connection and each blob finishes sooner.
   Developers put the addresses, instance name, `tls` and properties in their own gitignored
   `.buckconfig.local` ([DEVELOPMENT.md](../DEVELOPMENT.md)). Optional
   inputs add the rest: `darwin-properties` with `darwin-macos-hosts` (both or
   neither) write `darwin_arm64_properties` and `darwin_macos_hosts`;
   `macos-library-dirs` (only with `darwin-properties`; absolute directories
   separated by `:` or spaces) writes `macos_library_dirs`; `darwin-config-file`
   (only with `darwin-properties`; an absolute path on the runner) writes those
   macOS keys to that file instead of the machine buckconfig, so only a command
   that names it with `--config-file` configures the macOS platform (`release.yml`'s
   `mopm-stage`, [the mopm jobs](#the-mopm-jobs)); `tls`
   (`false` by default) and `tls-ca-certs`, the absolute path of a PEM CA file
   on the runner, only with `tls: true`, write `tls` and `tls_ca_certs`.
   A user buckconfig is read before the repository's own, so a key the
   repository's `.buckconfig` (or a file it includes) sets wins over the one
   written here.

   The buckconfig also sets `cas_ttl_secs = 300` under `[buck2_re_client]`:
   how long buck2 takes a blob as held in the farm's CAS without asking again,
   both an output it was told of (an action-cache hit or a finished Execute)
   and a "present" answer to FindMissingBlobs. buck2's default is 3 h, and buck2
   2026-11-15 asks again only for a blob whose time runs out
   within 45 minutes, so it can name a blob the farm has since lost in an
   Execute; the farm refuses that Execute (`FAILED_PRECONDITION`, one
   `MISSING` violation per blob) and buck2 fails the action. The farm promises
   no minimum time a blob stays; 300 s is the window the farm's design gives a
   client, and any value under 45 minutes makes buck2 ask before each Execute.
   It cannot be 0: buck2 reads a TTL of 0 as "not held".

Every input is checked before the tailnet is joined: an empty required
input, a value holding a line break, half of the macOS pair, a macOS set equal
to the linux one, a macOS config file without a macOS set, relative or holding
`$`, `tls` other than `true` or `false`, a CA file that is not
an absolute path to a readable file, and a `farm-wait-minutes` that is not a
whole number from 1 to 120 are refused. `//:farm_connect_cases` runs
those checks and the writer from `action.yml`'s own scripts and compares the
buckconfig written whole. It also reads every workflow and holds each step
that uses the action to `tls: ${{ vars.FARM_TLS || 'false' }}` under its
`with:`: a caller that dropped `tls` would connect in plain text whatever
`FARM_TLS` says.
It holds `farm-qos` to `batch` on every step of `release.yml`, `release-macos.yml`, `pypi.yml` and `npm.yml`
and to absent on every step of any other workflow.
It holds `run-token` to `${{ github.event_name == 'merge_group' }}` on every step of `pr.yml` that uses the action
and to absent on every step of any other workflow.

A job that calls it needs `permissions: id-token: write` (to ask GitHub for the
token, and with `run-token` for the run token as well) next to `contents: read`,
and nothing else: the job reads no secret, holds no cloud role and names no
GitHub Environment. The token is useful for the tailnet and for nothing else that
trusts this repository; the run token, whose audience is `kbf-job-class`, only
picks the run's job class on the farm and is no credential there.

**The farm's endpoint is in no committed file.** It arrives as these
repository variables (Settings > Secrets and variables > Actions > Variables):

| variable | what it holds |
|---|---|
| `TS_CLIENT_ID`, `TS_AUDIENCE` | the Tailscale trust credential's client id and audience (identifiers, not secrets) |
| `FARM_ADDRESS` | the remote-execution service as a URL with its port |
| `FARM_INSTANCE` | its instance name |
| `FARM_LINUX_X86_64_PROPERTIES` | the worker property set of the linux x86_64 actions |
| `FARM_DARWIN_ARM64_PROPERTIES`, `FARM_DARWIN_MACOS_HOSTS`, `FARM_MACOS_LIBRARY_DIRS` | the macOS arm64 worker property set, the host identities of those workers, and the directories a macOS test run searches for a library (the last is optional): the `darwin-properties`, `darwin-macos-hosts` and `macos-library-dirs` inputs, passed by the job `release-macos` of `release-macos.yml`, by the job `build-macos-arm64` of `pypi.yml`, by the job `build-macos-arm64` of `npm.yml` and by the job `mopm-stage` of `release.yml` (which also passes `darwin-config-file`, so that only its step `build the packages`, the build of `//release:mopm_release_artifacts`, sees them: [the mopm jobs](#the-mopm-jobs)), and by no other job |
| `FARM_DARWIN_ARM64_LOOPBACK_PROPERTIES` | the pairs a macOS job adds to the macOS worker property set to bind Unix sockets below its directory (optional): the `darwin-loopback-properties` input of farm-connect, written as `[komira_re] darwin_arm64_loopback_properties`, passed by every step that passes `darwin-properties` (`//:farm_connect_cases` refuses a farm-connect step that passes the one without the other); without it a Mojo library with `access = ["loopback"]` fails analysis for macOS, naming the key (tools/build/mojo/access.bzl) |
| `FARM_TLS` | `true` when the service serves REAPI over TLS; unset or empty means `false`. Each workflow passes it as farm-connect's `tls`, so the address and its transport change together |

Variables are not masked, and a job's logs are public. The action masks the
address, and the address is one reachable only from inside the tailnet, so
printing it would still disclose nothing usable. `//:no_endpoint` keeps an
endpoint out of every committed buckconfig, workflow and local action.

The connection is checked on every farm-connected run: the action's
`refuse unless the farm answers` step fails the job before any build when the
farm's port does not answer within `farm-wait-minutes`. The cases of that wait
(`.github/actions/farm-connect/probe_test.zig`, part of `//:farm_connect_cases`)
run the step's own script on a clock of their own, so none sleeps or touches
the network.

**Priority.** What orders the farm's job queue is the run's job class, and the
farm picks the class from the run token: the job's GitHub OIDC token for the
audience `kbf-job-class`, which the action sends as the request header
`x-ci-oidc-token` (buck2's `http_headers`) when its input `run-token` is `true`.
The farm's front end verifies the token and reads only what GitHub signed (the
event, the workflow, the repository), so nothing a pull request writes changes
its class. `pr.yml` passes `run-token: ${{ github.event_name == 'merge_group' }}`
in both of its jobs (`check`, and `group_watch`, which runs on a merge group only):
a merge group's run sends the token, and the farm places the merge-queue class
first; the rest of the work, a pull request's check (which sends no token)
included, is ordered by the job service's class and age rules. A run that sends
no token is the farm's default class, and the farm never refuses a run for its
class, so a failed token request is one warning in the job log and no header,
never a failed step. The token is masked in the log. buck2 sends the one token
the action wrote with every request of the build, and the farm takes it for 6
hours after it was issued rather than to its own 5-minute expiry, so a check of
up to its 350 minutes keeps its class. A farm whose front end is
not configured for the class ignores the header. The class changes the order of
the queue only: a running action keeps its slot.

The action also takes an optional `farm-qos` (`ci` or `batch`) and, when it is
set, writes the request header `x-kbf-qos` on the same `http_headers` line. The
farm does not read that header today (it strips every `x-kbf-` header a client
sends), so `farm-qos` changes nothing about the order. Every job of
`release.yml` passes `batch`, and so do the job `build` of `pypi.yml`, the job
`build-macos-arm64` of `pypi.yml`, the jobs `build`, `test` and
`build-macos-arm64` of `npm.yml` and the job `release-macos` of
`release-macos.yml`; no other workflow passes it. Neither header is a platform
property: neither is part of an action's digest, so a release build, a merge
group and a pull request still share the same action-cache entries.

Give CI its own remote-execution instance name, a sub-instance such as
`<prefix>/ci`, so its action-cache entries are kept apart from developers' on a
service that keys the cache by instance (Buildbarn does; a cache tier that
ignores instance names, such as bazel-remote without
`--enable_ac_key_instance_mangling`, does not).

### Running a buck2 command on the farm

The local action
[`.github/actions/buck2-farm`](../.github/actions/buck2-farm/action.yml) runs
one `./buck2` command (build, test or bxl) and fails its step unless buck2
succeeded and no action ran locally. It is two lines, both the built tool
`//tools/build/ci:assert_remote`
([`assert_remote.zig`](../tools/build/ci/assert_remote/assert_remote.zig)): the
first, `assert_remote run`, runs buck2 with its output copied to the job log
and to a file, and the second reads the file.
The program is `./buck2` unless the action's `buck2` input names another, so
a repository that installs its own pinned buck2 can run its farm builds
through the same action, with the machine buckconfig farm-connect writes.

#### A lost connection to the farm

`assert_remote run`
([`farm_run.zig`](../tools/build/ci/assert_remote/farm_run.zig)) runs buck2
once and exits with buck2's own code (128 plus the signal for a buck2 ended by
one). Nothing in the action runs a failed command again, waits for the farm or
watches the run's connections to it. When the connection between the runner
and the farm is cut, buck2 fails every action in flight at once, each with its
own `Error:` line holding `RE channel error: code:`, and the step fails on that
first run, with buck2's output in the job log and in the log the second line
reads. A job the farm failed to start
(`the job failed to start: input-unavailable`) fails the step the same way.
The failure is the farm's to fix, in the farm's services, and a re-run of the
job is the way to run the step again.

A run that stalls on a connection the farm no longer has (buck2 printing the
same `Waiting on ... [re_execute]` line every few seconds while the farm has
nothing for it) ends at its step's `timeout-minutes`. Every step of
`pr / check` has one of its own, under the job's 350 minutes: 5 or 10 for a
step that builds nothing, 30 for farm-connect and for a buck2 step whose
longest run in 35 green checks took under a minute, 45 for the three whose
longest took 5 to 6 minutes, and build and test keep 320 and 90, as does
the step that runs the build self-test scenarios
(`//:buck2_farm_cases` holds every step to a bound under the job's, and
the job's under the merge queue's 360). The build's 320 sits just under the
job's 350: on a busy farm a full merge-group build takes over 4 hours while it
still progresses, and 320 lets such a build finish and still ends a real stall.
The steps' bounds add up to more than the job's; the job's bound, not their
sum, is what ends a very slow check, before the queue's 360.

#### What the step checks after buck2

The tool step fails when a `Commands:` summary line says `local:` anything
but `0`, when the log ends a failed run (`BUILD FAILED`, `BXL FAILED`), or when
there is no summary line and the log does not show that no build action ran.
`build`, `bxl` and `test` print the same summary, and it counts every action that
ran locally. A run that touched no build action prints no summary line and no
`Cache hits:` line. A build of that kind prints `Network: up 0B  down 0B` and
passes on that line; a build with no summary that used the network fails. A test
run of that kind passes on its `Tests finished:` line and a bxl run on its
`BXL SUCCEEDED` and `Network:` lines, even when they moved bytes: a test run looks
its results up in the farm's cache, and a bxl script that only configures and
analyses sent bytes and ran no action on a change that added source files.
The caller builds the tool first, on the farm, and passes its path as
`assert-remote`. That build, and the few other `./buck2` steps
that do not go through the action (pr.yml's build of its change tool, for
one), run buck2 once too. The cases are recorded buck2 output
(`//tools/build/ci:assert_remote_unit`; `//tools/build/ci:farm_run_unit`, the command
line of `assert_remote run` and its exit code) and the action's own two lines run over
it (`//:buck2_farm_cases`), with a stand-in buck2 that plays one recorded run per call
and counts the calls, so a step that ran buck2 a second time would be seen.

## Pull requests from forks

A fork's pull request gets no OIDC token and no repository variables
(GitHub withholds them from `pull_request` runs of forks), so it cannot join the
tailnet and has no farm address. Remote execution also runs the commands a
build describes, so running a stranger's build would be running its code on the
farm's workers. Therefore:

- The job `check` of `pr.yml` is **skipped** for a fork's pull request:
  `if: github.event_name == 'merge_group' || github.event.pull_request.head.repo.full_name == github.repository`
  (the first term is for the [merge queue](#the-merge-queue), whose groups always run).
  No other job or workflow runs for it, so a fork's pull request has no check at all; the
  repository's only merger reads the change and runs the farm build from a
  branch of this repository.
- ⚠ A skipped job counts as passed for a required status check. Do not rely on
  the `pr / check` check alone to merge a fork's change: read it, push it to a branch
  of this repository, and merge that run's green farm build.
- **Reading the change is the review.** Read the whole change, `.github/`,
  `tools/` and every `BUCK` and `.bzl` file included, before pushing it to a
  branch: the workflow, the rules and the lint scripts all run from that
  branch's tree, and anyone who can push a branch can run code on the farm.
- The workflows use `pull_request` (and `pr.yml` also `merge_group`, which runs
  only what a maintainer queued). There is no `pull_request_target`
  workflow here, on purpose: it runs with the base repository's token, and
  checking the fork's code out under it, then joining the tailnet, would hand
  the farm to the code.
- A job's token is read-only (`permissions: contents: read`) and the checkout
  does not keep it (`persist-credentials: false`).

## What farm access means

An action can run any command on a worker. On a typical Buildbarn
deployment, unless the service is hardened, that command runs with the
worker's privileges, on the worker's network, next to the shared storage: it
can write action-cache entries for any instance directly to storage, and
tamper with files a worker shares between actions. Denying action-cache
writes at the client-facing endpoint does not stop that, because the action
does not come through that endpoint. Joining the tailnet by a hosted runner does not
change this; deciding whose code runs does: only pushes to this repository.

What closes the rest is on the service side, for the farm operator to apply:
authenticate the storage and scheduler servers so only worker identities can
write the action cache or register as workers; run actions as a non-root user
with no write access to the worker's shared cache; restrict the workers'
network so an action cannot reach storage or the scheduler; deny
action-cache writes at the client-facing endpoint. Until then, treat an
approved run as able to affect every build that uses the same service.

## What a farm test action can do

`./buck2 test //src/tests/helpers/komira_test_minio:farm_capability_probe`
([the probe](../src/tests/helpers/komira_test_minio/tests/farm_capability_probe.mojo)) tries,
inside one test action (on the farm, a Linux worker; with no farm
configured, the client, like any other standalone test), each thing an
end-to-end test of a real server needs, and prints one
`FARM-CAPABILITY <name> key=value ...` line per capability. The first four
rows are required: the test fails, naming the capability, when one is
missing. The rest are reported and never fail it.

The probe watches the workers only when it runs: the PR check runs it when
its targets (`//src/tests/helpers/komira_test_minio/...`) are affected, that is, when a PR
touches `komira_test_minio` or one of its dependencies. Anyone can run it on
demand with the command above. A test result is not cached, so each run is a
fresh probe.

A passing test's output is not shown (the gate runner prints a test's log
only when it fails), so the values below were read from two farm runs on
2026-10-05, each with one capability broken on purpose in the probe: one ran
setpriv without `--pdeathsig` (the `pdeathsig` check went red), the other
connected to the wrong port (the `loopback` check went red). Every other line
in each run is what the worker did; the broken row's value comes from the
other run.

| capability | observed | enables |
|---|---|---|
| `child_reap` (required): start `sleep 30` through `supervisor`, stop it, reap it | alive after 300 ms, died of SIGTERM (15), a second reap finds no child | any test that runs its own server process (the embedded MinIO of `komira_test_minio`) |
| `loopback` (required): bind 127.0.0.1 port 0, connect, accept, move one byte | all three yes | a client and a server talking over 127.0.0.1 in one action |
| `pdeathsig` (required): `/usr/bin/setpriv --pdeathsig KILL`, parent SIGKILLed | setpriv present; the child died with its parent; the control child, started without setpriv, outlived its parent | a server that dies with the test (`die_with_parent` in `komira_test_minio/process.mojo`), so a killed test leaves no process behind |
| `disk_1gib` (required): write 1 GiB under `TEST_TMPDIR`, read the size back, delete it | written and deleted, in 0.7 and 0.85 s; 749 and 835 GiB available in the two runs | tests that write large data (object store contents) |
| `uid` (reported): the current uid; `setpriv --reuid --regid --clear-groups` to a non-root `/etc/passwd` entry | the action runs as uid 0; the drop to `nobody` (65534) works; `nobody` cannot create a file in `TEST_TMPDIR` | a server that refuses to run as root (PostgreSQL), given a directory the dropped user can reach |
| `egress` (reported): TCP connect to `conda.modular.com:443` | connects | the install-path test (a package install from Modular's channel) |
| `tmpdir_outside_checkout` (reported): no directory from `TEST_TMPDIR` up to `/` holds `.git` or `.buckconfig` | outside: six levels walked to `/`, no marker | the install-path test, whose scratch must be outside any checkout |

`tmpdir_outside_checkout` is reported, not required: the gate runner
([`gate mojo`](../tools/build/run/README.md)) makes `TEST_TMPDIR`
under the action's working directory, which for an action run on the client
(no farm configured) is inside the checkout, so a required check would fail
there for that reason rather than for a missing capability (derived from the
code; no client run was made). The install-path
test needs the same walk and must refuse to run when it finds a checkout.

## Build-system self-tests

[`tools/build/tests/run_tests.sh`](../tools/build/tests/README.md) tests what a
build does not: where actions ran, cache identity across checkouts,
analysis-time refusals, a `buck2 run` from a fresh clone, targets that must
fail by design (the `tests` cell), and the `./buck2` bootstrap. It is one shell
script of numbered cases, takes well over an hour, and is **not the gate**: the
gate is `pr / check`. It runs in its own workflow,
[`build_system_selftests.yml`](../.github/workflows/build_system_selftests.yml),
on a daily schedule and on demand, never on a push or a pull request, with
the same farm connection and the same job permissions as `pr / check`. Two runs never
overlap. It needs a Linux x86_64 client and refuses any other (exit 2).
The workflow puts the platform table's pinned pixi on `PATH` (built as
`//tools/build/toolchains:pixi`, so buck2 keeps it only at the pin's sha256)
and runs the script with `--require-install`: the conda install cases (33a,
33b) then fail, never skip, when pixi or the network is missing.

Run it by hand on a branch of this repository:

```sh
gh workflow run build_system_selftests.yml --ref <branch>
```

or locally with `tools/build/tests/run_tests.sh`.

**Direction.** The script is being dissolved into the gate, slice by slice
([build_selftests.md](design/build_selftests.md), whose inventory says where
each check goes). Slice 2 moved what needed no new tool: the run check of a
binary with `expected_stdout` is a validation of the binary; the greens that
sat in `tests//negative` or needed `buck2 test` moved to `tests//functional`
or the komira cell; sub-targets and the greens of `tests//negative` and
`tests//src` that must build are named by `target_suite`s
(`//:tests_greens`); the case actions refuse a short report; and the rows the
check already built are gone from the script.
Slice 3 added the scenarios: `buck2 test` targets under
[`tools/build/selftest`](../tools/build/selftest/README.md) that drive buck2
from outside, each inner build on the farm. They are targets of the aggregate `//ci:pr`, which a widened
change (one under `tools/build/`, say) selects, and `pr.yml` runs the
package's graph checks with their BXL script. The analysis-time refusals, where targets execute and the
unconfigured query through the prelude's select moved there.

## The macOS build of the release

The release workflows build macOS after the merge. There are two. The macOS
(darwin-arm64) set of the mopm packages is its own workflow,
[`release-macos.yml`](../.github/workflows/release-macos.yml) (one job, `release-macos`), once per release.
The other is the macOS arm64 wheel of the Python package: the job `build-macos-arm64` of
[`pypi.yml`](../.github/workflows/pypi.yml), at most once per version and only when that
version's macOS file is missing from TestPyPI
([below](#the-macos-arm64-wheel-in-pypiyml)). `release.yml` holds no macOS job, and its job
`mopm-stage` builds the macOS set again as the osx-arm64 half of the packages it publishes, in the same
configuration, so it finds this workflow's actions in the cache ([the mopm jobs](#the-mopm-jobs)).
Nothing is built, configured or analysed for macOS before the merge: `pr / check` has no macOS step, on a pull
request or on a merge group. macOS is checked after the merge by `release-macos.yml` (job `release-macos`), on
every push to `main` that changes more than documentation and on manual runs. It builds the macOS set with its
welded tests, the macOS Python harness tests (every common-task example's macOS twin among them) and every
`//src` library, and its last step configures and analyses the release's macOS set
(`release/darwin_analysis.bxl:check`, which `pr.yml` ran before). The run is after the merge, so a red
`release-macos.yml` run neither blocks the merge nor holds the release (see "Reported, not blocking" below).
The rest of this section is about `release-macos.yml`.

Two things stay in the Linux part of the check. `//node:komira_addon_macho` is the Node addon linked for
darwin-arm64 by zig on a Linux worker, in the Linux configuration, with its loader check (which symbols it
leaves to `node`): nothing in it runs on a Mac, and it is a committed root like any other Linux target
([Adding a target](#adding-a-target-one-file-per-root)). Loading the addon in `node` on a Mac is `npm.yml`'s
macOS job, after the merge. And the committed list of the `//src` libraries that `release-macos.yml` builds is
held to the graph by `cases.bxl` in the check ([below](#the-macos-build-of-every-src-library)).

- **No macOS build in a pull request.** `pr.yml`, the workflow that runs on a pull
  request or a merge group, passes no macOS worker set and names no darwin platform or runner. `//ci:pr` is built for the client's own platform
  only: none of the targets it reaches has a macOS execution platform. A
  `cquery` of `attrregexfilter(exec_compatible_with, "macos", deps(//ci:pr))` is
  empty, and the same query for `--target-platforms
  komira//tools/build/platforms:darwin-arm64` over a library is not.
  `//:release_macos_cases` holds the workflows and the root files of `ci/` (`ci/roots/`, `ci/test_roots/`) to it, and holds
  `pypi.yml` (the macOS wheel's jobs are in it) to not running on a pull request or a merge group. The five targets of the macOS wheel
  (`//python:komira_wheel_macos_arm64`, `//python:wheel_install_test_macos_arm64`,
  `//python:wheel_libs_macos_arm64`, `//python:wheel_same_macos_arm64`,
  `//python/smoke:pypi_smoke_macos_arm64`) and the pinned macOS pyarrow and protobuf wheels its install test reads
  (`//python/tests:pyarrow-25.0.1-cp313-cp313-macosx_12_0_arm64.whl`,
  `//python/tests:protobuf-7.36.2-cp310-abi3-macosx_10_9_universal2.whl`), and the macOS files of the two protobuf edges that
  the CPython 3.13 edge wheels read when configured for macOS
  (`//python/tests:protobuf-5.29.1-cp38-abi3-macosx_10_9_universal2.whl`,
  `//python/tests:protobuf-5.28.3-cp38-abi3-macosx_10_9_universal2.whl`), stay out of the check twice: each has an `EXCLUDED` row in
  `tools/build/ci/rules.bzl`, so the pull-request selector never picks it, and each has
  `target_compatible_with = DARWIN_ARM64` (limit `pypi-wheel-macos-arm64` in
  `tools/build/platforms/limits.tsv`), so it builds only with `--target-platforms
  komira//tools/build/platforms:darwin-arm64`, which only the macOS jobs of `pypi.yml` pass. The Linux
  wheel (`//python:komira_wheel`), the wheels derived from it and every test that installs or reads one
  are the other half: compatible with linux-x86_64 only (limit `manylinux-wheel-linux-x86-64`), so a
  darwin-arm64 build skips them.
- **Analysed after the merge, by the last step.** What fails before anything is built
  (a target of the set's closure incompatible with darwin-arm64, a toolchain with no
  execution platform, a rule that fails at analysis) is named by the last buck2 step of
  `release-macos.yml`, `the macOS release set configures and analyses`: it runs
  `bxl --config-file release/darwin_analysis.buckconfig komira//release/darwin_analysis.bxl:check`,
  which configures `//release:mopm_darwin_libs` and the macOS Python harness tests
  (`DARWIN_PYTHON_HARNESS` of `release/darwin_libs.bzl`, the targets of the workflow's second build
  step) for darwin-arm64 and analyses them, with their whole closure, as the release's build would,
  and so the macOS npm targets of `npm.yml`'s macOS job (`DARWIN_NPM`, the macOS package, its install
  test and the macOS registry install of the TypeScript examples, and `//release:npm_packages_macos_arm64`,
  for Linux, whose transition configures the macOS package), and `//release:darwin_src_libs`, every
  library of `//src`, after holding its committed files to the graph
  ([below](#the-macos-build-of-every-src-library)).
  It also refuses a Zig tool that an action of the closure runs and that is built for another
  platform than the one the action runs on (`release/exec_tools.bzl`): a Linux tool configured for
  the macOS execution platform analyses fine and fails only on the worker, with "cannot execute
  binary file". The os and cpu of the platform a tool is configured for are read from that platform's
  constraint values, so a tool on `darwin-arm64-loopback` (`darwin-arm64` with `mac_loopback`) is held
  to the `darwin-arm64` row. Configuring and analysing run no action, so
  nothing is built for macOS and no macOS worker is asked for anything; the config file
  registers the macOS execution platform with a property set that names no worker, which
  configuration needs and nothing uses. The step has `timeout-minutes: 15` and runs after a red or
  timed-out step too (`if: ${{ !cancelled() && steps.assert.outcome == 'success' }}`), so a red
  build does not hide its answer, and after `what the build said` has read a failed build's log. A step that
  ran out its `timeout-minutes` ends its buck2 client, not the daemon's command, and a buck2 command of
  another configuration waits until that command ends; so the step before the analysis,
  `stop the daemon after a failed step` (`if: failure()`, `timeout-minutes: 5`), runs `./buck2 kill`,
  and after a failed step the analysis starts at once in a fresh daemon, which `Stop buck2`, the job's
  last step, stops. The step fails with buck2's own message (or, for a Zig tool built for the wrong
  platform, with the tool, its triple and its platform), naming the target and the dependency. A
  failure that only a build shows (a compile, a welded test) is a failure of the build steps before it.
  `//:release_macos_cases` holds that this step is in `release-macos.yml` once, through the `buck2-farm`
  action with its assertion, after a red step, between the stop of the daemon after a failed step and
  `Stop buck2`, that no workflow that runs on a pull request or a merge group names the macOS set, and
  that the workflow's harness step builds exactly `DARWIN_PYTHON_HARNESS`.
- **On the farm's Macs, not a hosted runner.** The job runs on the same ubuntu
  runner as the others and asks the farm: `farm-connect` with the macOS worker set
  and hosts (the repository variables above), then
  `build --target-platforms komira//tools/build/platforms:darwin-arm64 --keep-going //release:mopm_darwin_libs`
  through the `buck2-farm` action, which fails the step if any action ran on the
  runner. The compiles and the welded tests run on the macOS workers; the toolchain
  unpack runs on a Linux worker of the same farm. A job without the macOS
  variables fails its second step, naming the key, instead of building on the runner.
- **One list.** `//release:mopm_darwin_libs` (`release/darwin_libs.bzl`) builds the
  `:lib` of every package of `release/readme_e2e/packages.bzl` (every `src/<name>`
  with a `mopm.toml`) except `DARWIN_EXCLUDED` (empty today: a package's own C builds for macOS; a vendored
  third_party C or C++ library is the case that would be listed). A package moved to mopm joins the
  macOS build with no second edit. The target is left out of `//ci:pr` on purpose
  (`EXCLUDED` of `tools/build/ci/rules.bzl`).
- **Priority, timing, bound.** `farm-qos: batch` like every job of the file; once per
  release (a push to `main` that is not documentation-only, or a manual run: the same
  triggers as `release.yml`, so it builds the same commit), never per pull request, in
  parallel with the Linux jobs; nothing in `release.yml` `needs` it or reads its result.
  It is a separate workflow with its own concurrency group, `release-macos-<ref>`, so it never
  queues behind a release and a release never queues behind it. Like `release.yml`'s, the group
  has `cancel-in-progress: false`: a running macOS build always finishes, so every push to `main`
  is built (from the cache, only what the push changed; the cost per push is under
  [the macOS build of every `//src` library](#the-macos-build-of-every-src-library)), and a push
  that comes while one runs waits. Of the runs that wait, GitHub keeps only the newest (it
  cancels the older waiting run when a newer one joins the group), so the pushes that come during
  one build are built once, at the newest. This workflow never queues a release; the macOS build inside `release.yml`, the
  osx-arm64 half of the packages it publishes, does (below, "The publish waits on macOS"). The trigger is
  `push` plus `workflow_dispatch` rather than `workflow_run` after `release.yml`: it
  needs no ordering with the release (nothing waits on it), and `workflow_run` would
  start it only after the whole release finished, build the default branch's head
  instead of the pushed commit, and run for a pull request's `release.yml` run too if
  that ever changed. `timeout-minutes: 185` still bounds a stalled build, and the steps that
  wait on the farm have bounds of their own inside it (farm-connect 5 minutes, the macOS set
  65, the Python harness tests 45, every `//src` library 45, the stop of the daemon after a failed
  step 5, the analysis 15, the analysis beside its buildrules-query twin 4: 184 in all; a cold build of the harness tests'
  closure can take hours, longer than any bound, so that step finishes in time only when the farm's
  cache holds the wheel and its closure):
  a step past its bound fails, so the run ends failed, where a job past its `timeout-minutes`
  is cancelled and GitHub ends its run cancelled.
- **Reported, not blocking (for now).** The run is after the merge, so a red macOS run does not undo it,
  and nothing holds the release for it. A red macOS build is a failed run of
  `release-macos.yml`, with a line in its summary, and the release run, the prod publish and
  `main_red.yml` do not see it: none of them `needs` it or reads its result. The job is not
  `continue-on-error`, which would end a failed build green. The last job,
  `release-macos-result` (`needs: release-macos`, `if: ${{ !cancelled() }}`), fails with "the macOS build
  did not run" when the build job was skipped, and with "did not pass" when it failed, so the
  run list, the commit status and the badge never read green for a Mac build that did not
  pass. A build job that ran out its `timeout-minutes` is cancelled by GitHub while the run
  goes on, so `release-macos-result` runs and fails with "the macOS build was cancelled while
  the run went on" (the run itself still reads cancelled, which is why the farm steps carry
  their own bounds). Only when the run itself was cancelled (by hand) does
  `release-macos-result` not run: the run ends cancelled. A waiting run that a newer push replaced
  never started, and the newer run builds.
  Its message says what happened rather than guessing: when a buck2 step failed (the build
  of the set, of the Python harness tests, or of every `//src` library), `//release/ci:buck2_failure` (built before them)
  reads that step's buck2 output and the message names the targets that failed (the
  `Failed to build` lines after the last `BUILD FAILED`) or, for a step stopped at its bound with
  no result line, the targets of buck2's last `Waiting on` lines, and then gives buck2's own lines
  after `BUILD FAILED` (also written to the run's summary);
  when an earlier step failed, the message names it (that includes the analysis step). The farm connection refuses when a
  repository variable is empty (for the macOS set, `FARM_DARWIN_ARM64_PROPERTIES` and
  `FARM_DARWIN_MACOS_HOSTS` go together), and that is a failed run too.
- **The publish waits on macOS.** The set was green on the runs of this workflow before the
  release shipped osx-arm64, and the release now ships it: `release.yml`'s `mopm-stage` builds
  `//release:mopm_release_artifacts`, whose osx-arm64 half is this set (with each package's native
  archives) configured for darwin-arm64, so a macOS build that does not pass fails `mopm-stage`,
  nothing is staged in prod for either platform, and `main_red.yml` sees a failed release. This
  workflow is unchanged and still reported, not blocking: it builds the Python harness tests too,
  and its own red run says which step failed. The cost is the one the separate workflow avoided: a
  stalled Mac build now holds the release, bounded by `mopm-stage`'s `timeout-minutes: 180`
  ([the limits of the two jobs](#the-limits-of-mopm-stage-and-mopm-try)).

### The macOS build of every `//src` library

`//release:mopm_darwin_libs` covers the mopm packages only, and most of `//src` is not a mopm package.
`release-macos.yml`'s last build step, `build every //src library for macOS`, builds the rest the same
way: `build --target-platforms komira//tools/build/platforms:darwin-arm64 --keep-going
//release:darwin_src_libs`, through the `buck2-farm` action and its assertion (so the summary reads
`local: 0`), in the same job, with the same triggers, concurrency group and `farm-qos: batch`. Building
a library runs its welded tests on the macOS workers. No pull request or merge group builds it.

- **One named target, from a committed list.** `//release:darwin_src_libs`
  ([`release/darwin_src.bzl`](../release/darwin_src.bzl)) is every library target of `//src`: the
  answer of `kind("mojo_library|gated|shared|system|native|cxx_library", //src/...)` (Mojo libraries,
  gated, shared and system libraries, native archives and libraries, and `cxx_library`), less the
  `DARWIN_SRC_EXCLUDED` table. A rule cannot query the graph, so the list is committed the way the
  roots of `ci/` are: one empty file per target, `release/darwin_src/<cell>/<package>:<name>`, which
  `release/BUCK` globs. Two pull requests that add libraries add different files. A library whose
  visibility is its own names `//release:` (and `src/PACKAGE` gives it to every `//src` target that
  names none), since the target depends on each.
- **The checks beside the libraries.** The target also builds `DARWIN_SRC_CHECKS`: tests that compare
  what a macOS build uses with what a Linux build uses, such as the one that holds a generated library's
  sources for macOS equal to those for Linux ([generated sources](design/generated_sources.md)).
- **Kept current in the pull request.** `cases.bxl` in `pr / check` (`release/darwin_src.bxl`'s `stale`) fails
  when the files are not the query's answer less the table, naming each file to add or delete and the
  command that writes them all from the graph:

  ```
  out=$(./buck2 bxl komira//release/darwin_src.bxl:generate) && [ -d "$out" ] && [ "$out" != / ] && git rm -rqf --ignore-unmatch release/darwin_src && git clean -fdq -- release/darwin_src && cp -rL --no-preserve=mode "$out"/. release/ && git add release/darwin_src
  ```

  So a library added under `//src` joins the macOS build in its own pull request, with no other edit.
  After the merge, the analysis step of `release-macos.yml` configures `//release:darwin_src_libs` for
  darwin-arm64 and analyses it with the mopm set, so a library that is incompatible with darwin-arm64, or
  fails analysis there, is named by that run. What only a build shows (a compile, a welded test) is seen
  by the build step of this section, also after the merge, and so are a toolchain change, a change to the
  Mac hosts and a change outside `src` that breaks a library.
- **The table.** `DARWIN_SRC_EXCLUDED` maps a label to the limit (`tools/build/platforms/limits.tsv`) or
  the issue that keeps it out. A row is deleted in the change that lifts its limit or closes its issue,
  and a row that names no library of the query fails the guard. Its rows are the targets that are
  incompatible with darwin-arm64, here by the limit that keeps each out:
  - `connect-conformance-linux-x86-64`, `git-oracle-linux-x86-64`, `h2spec-linux-x86-64`: the
    connect, git pack, git protocol and HTTP conformance suites;
  - `fuse-linux`: the package `fuse`, the Linux kernel's FUSE protocol over `/dev/fuse` (its library,
    its C archive and its native shared library);
  - `isa-variants-linux-x86-64`: the per-CPU-level links of `libkomira`;
  - `s3-adapter-runner-linux`: `komira_test_s3_adapter`.
- **Last, reported, not blocking.** The step comes after the mopm set and the Python harness tests, so a
  red `//src` library skips neither. It has its own bound, and `release-macos-result` names it when it
  failed, with buck2's own lines (`//release/ci:buck2_failure`). Nothing in `release.yml` waits on it.
  `//ci:pr` leaves the target out (`EXCLUDED` of `tools/build/ci/rules.bzl`), as it does
  `mopm_darwin_libs`.

Measured on the farm's Macs from a checkout of `main` on 2026-11-28, building the 415 targets of
the list (the query lists 422 there, of which `DARWIN_SRC_EXCLUDED` holds 7; the sweeps below counted
427 and 425 on the `main` of their day), `./buck2 build --target-platforms komira//tools/build/platforms:darwin-arm64 --keep-going`,
with the build report's per-target results:

| run | Commands | wall time | built | stopped |
| --- | --- | --- | --- | --- |
| the first build of the list, with the farm's cache as `main`'s builds left it | `19662 (cached: 16499, remote: 3163, local: 0)` | 36 min 51 s | 404 | 11 |
| the same again, a new daemon (warm) | `19659 (cached: 19658, remote: 1, local: 0)` | 16 s | 404 | 11 |
| a build with no remote cache (`--no-remote-cache`, a new daemon): every action run again on the Macs | `8026 (cached: 0, remote: 8026, local: 0)` before the farm cut it off | stopped at 5 h 44 min | 193 | 222, every one on the farm's errors, none on a test |

The 11 stopped targets stop on one action, `//src/sdk_exec:sdk_exec`'s welded test
`test_run_sql_make_date` (exit 132 on macOS, komira-ai/komira#2531): `sdk_exec` and the ten libraries that depend on it
(`//src/so:so`, `//src/so:libkomira`, `bench_runner`, `bench_q6_phases`, `sql_e2e` and the decimal
compare, Iceberg scan, multifile scan, `read_json` and SQL conformance suites), whose own tests did not
run. The one remote action of the warm run is that test again: a failed action is not cached.

The build with no remote cache did not finish: after 2 h 53 min of actions the farm answered
`the job failed to start: input-unavailable` for some of them, and 50 minutes later its connection
broke (`h2 protocol error: error reading a body from connection ... broken pipe`); the 222 targets it
did not build name those errors, not a test. It still bounds the step: building every `//src` library
from nothing takes hours, so the step's 45 minutes is set from the builds that start from `main`'s
cache (the first build above, 37 minutes, built what `main` had changed in the days since the sweeps),
and the job's 185 leaves room for it after the other steps' bounds. A run that has to build much more (a new Mojo toolchain) ends at the bound, failed, and the run after it goes
on from what that one cached.

#### The cost per push

The workflow builds every push to `main` (above, "Priority, timing, bound"), so what a push costs on
the Macs is what it changed. Measured on 2026-11-29 on the farm's Macs, building each of seven
consecutive pushes to `main` in turn, every library target of `//src` of that commit less
`DARWIN_SRC_EXCLUDED` (the same `build --target-platforms komira//tools/build/platforms:darwin-arm64
--keep-going` as the step), one daemon, the remote cache on; the first build warms the cache to the
first push and is not a push's cost:

| push | files changed | Commands | wall time | built | stopped |
| --- | --- | --- | --- | --- | --- |
| komira-ai/komira#2551 (the warm-up) | 17 | `12272 (cached: 10379, remote: 1893, local: 0)` | 10 min 18 s | all | 0 |
| komira-ai/komira#2549 | 77 | `6554 (cached: 4793, remote: 1761, local: 0)` | 15 min 21 s | all | 0 |
| komira-ai/komira#2556 | 11 | `17 (cached: 0, remote: 17, local: 0)` | 2 min 1 s | all | 0 |
| komira-ai/komira#2554 | 17 | `12 (cached: 0, remote: 12, local: 0)` | 1 min 34 s | all | 0 |
| komira-ai/komira#2557 | 19 | `14 (cached: 0, remote: 14, local: 0)` | 55 s | all | 0 |
| komira-ai/komira#2523 | 12 | `12 (cached: 0, remote: 12, local: 0)` | 1 min 22 s | all | 0 |
| komira-ai/komira#2559 | 10 | `17 (cached: 0, remote: 17, local: 0)` | 52 s | all | 0 |

A push that adds or changes one library costs one to two minutes and a dozen actions on the Macs: that
library's build and welded tests and those of the libraries that depend on it. A push that changes what
many libraries depend on (komira-ai/komira#2549 changed 77 files, among them the README-example tool and `tools/build/mojo/readme.bzl`, which every library's README examples run through)
costs a quarter of an hour. Every library built and passed its tests at each of the seven pushes:
the `make_date` test that stopped 11 targets on 2026-11-28 passes since komira-ai/komira#2531 was closed.

#### How the `//src` libraries came to build on macOS

The sweeps before the list existed built the same query's answer by hand.
Measured: a `uquery` of `kind(...)` for the library rules (`mojo_library`, gated, shared,
system, native and `cxx_library`) over the `src` directory lists 427 targets. One `build --target-platforms komira//tools/build/platforms:darwin-arm64
--keep-going --skip-incompatible-targets` of that list on the farm builds 416, skips 7 as
incompatible and stops on 4 on main (`Commands: 5685 (cached: 4366, remote: 1319, local: 0)`), and
builds 420, skips 7 and stops on none with the last two rows below fixed (`Commands: 19147 (cached:
19128, remote: 19, local: 0)`). The sweep before this one counted 425 targets: 405 built, 4 skipped
and 16 stopped before its fixes, 415, 7 and 3 after them. A target is counted under the first
failing action its build report names:

| Cause | Targets stopped before the fix | After the fix | Issue |
| --- | --- | --- | --- |
| the mail servers' serve-loop tests moved the clock before the peer's bytes had reached the server, and stepped a fixed number of times; macOS loopback can deliver after the send returns. Fixed: they wait, with `poll`, for the bytes to arrive | 3 (`smtp_server`, `imap_server`, `smtp_client`) | 0 | |
| `db_postgres`'s TLS handshake test alternated 256 busy rounds over TCP loopback. Fixed: a side blocked on read waits in `poll` | 2 (`db_postgres`, `komira_db_conformance`) | 0 | |
| `job_supervisor`'s tests started `/bin/true`, which macOS keeps in `/usr/bin`. Fixed: they start `/bin/sh -c "exit 0"` | 2 (`job_supervisor`, `komira_job_supervisor_loopback`) | 0 | |
| on macOS `//third_party/aws-lc:crypto` re-exports `//src/awslc`'s archive and had no `[static-pic]` for `native_shared_library`, and `komira_crypto_native` listed ELF-only weak names. Fixed: `checked_cxx_library` takes that archive (`archive`) and the weak list is per OS | 2 (`komira_crypto_native`, `komira_http_core_native`) | 0 | |
| the per-CPU-level links of `libkomira` failed analysis instead of being skipped. Fixed: they are linux-x86_64 only (`komira-limit:isa-variants-linux-x86-64`) | 2 | 0 (skipped) | |
| `phase_timers` counted a usage sample that macOS cannot take (no per-thread `getrusage`) as a dropped record | 1 (`bench_q6_phases`) | 0 | |
| `komira_test_s3_adapter`'s runner starts MinIO through setpriv and `PR_SET_PDEATHSIG` and refuses every start elsewhere. It is Linux only, with its two end-to-end binaries (`komira-limit:s3-adapter-runner-linux`) | 1 | 0 (skipped) | |
| a transcendental function's answer (`cbrt` first) is one ulp from the expected one, which comes from the Linux DuckDB on glibc's libm. Fixed: the conformance suites hold such an answer bit for bit on Linux and within 4 ulp elsewhere (`komira_plan_harness.libm_rule`, which names every function it covers) | 2 (`komira_decimal_compare_conformance`, `komira_sql_conformance`) | 0 | komira-ai/komira#2233 |
| the UDF spike helpers' welded tests: the native runtime had no macOS rule for loading a verified library, and the node worker's tests needed a darwin-arm64 `node`. Fixed: the library is loaded from a private copy, and `//third_party/node` stages darwin-arm64's `node` | 2 (`komira_udf_spike_native`, `komira_udf_spike_node_worker`) | 0 | komira-ai/komira#2199 |

The same build of every other target of the repository (a `uquery` of the repository less the `src`
directory: `//tools`, with the examples and `//tools/build/package`, `//python`, `//node`,
`//packaging`, `//release`, `//third_party`, `//ci` and the root package) lists 1836 targets on
main and 1842 with the fixes, which add darwin-arm64's `node` and the macOS protobuf edge wheels.
On main it builds 1331, skips 34 and stops on 471 (`Commands: 786 (cached: 533, remote: 253,
local: 0)`). Most of the 471 are Linux-only by design but were not marked: the Linux interpreters
and their wheels, the manylinux wheel and its read-backs, the README e2e, the release set, OCI
images, the Rust toolchain, kcov and the ELF checks of `libkomira`. Each is now marked with its
limit (`tools/build/platforms/limits.tsv`), and what should build on macOS (the C shim and shared
library examples, `node`'s tests) is fixed. With the fixes it builds 1385, skips 445 and stops on 12
(`Commands: 1897 (cached: 1776, remote: 121, local: 0)`). `//tools/build/examples:hello` builds a
Mach-O `hello`. The 12, each a port with its issue, are both fixed on main since that measurement
(by komira-ai/komira#2299 and komira-ai/komira#2298; inferred from those pull requests, not re-measured
by this sweep):

| Cause | Targets | Issue |
| --- | --- | --- |
| the Python UDF runtime library (`//src/udf_python:komira_udf_python`) was ELF whatever the target, and signalled its workers through pidfds and a `memfd_create` cancel word, which macOS does not have. Fixed: it builds as Mach-O on macOS (`c_shared_lib`'s `target_os`) and signals its workers without either | 11 (`//python/tests:udf_*_test`) | komira-ai/komira#2288 |
| `mojo_shared_lib` refused `native_owners` for darwin-arm64 at analysis, by name: it neither linked nor staged an owner's Mach-O library. Fixed: it links each owner by its install name and stages it in `lib/` | 1 (`//tools/build/examples/shared_lib_native:spike_native`) | komira-ai/komira#2289 |

Fixed by the sweeps before this one: tests that assumed Linux's `PATH_MAX`, a `SIGPIPE` that macOS
raises for the whole process, BSD `yes`, the epoll backend, the `libc.so.6` name, a temporary-file
name that two threads could draw alike on macOS's coarser clock, an NFD file name that APFS treats
as the same file as its NFC form, `bench_data`'s Snappy digests (komira-ai/komira#2208),
`phase_timers`' fork stamp (komira-ai/komira#2200), `http_core`'s s2n shim reset and partial-send
tests (komira-ai/komira#2206, komira-ai/komira#2207), the ELF-only native shared library
(komira-ai/komira#2197) and the UDF spike helpers' C (`probe.c`, `channel.c`, `engine_loop.c`).

Each `macOS build:` issue these sweeps filed was checked against the code on main after the last one
merged and closed with the change that fixed it:

| Issue | What stopped the macOS build | Fixed by |
| --- | --- | --- |
| komira-ai/komira#2196 | aws-lc and s2n-tls had no darwin-arm64 build (133 libraries) | komira-ai/komira#2203, komira-ai/komira#2248 |
| komira-ai/komira#2197 | a library's native shared library was ELF only | komira-ai/komira#2228 |
| komira-ai/komira#2198 | `mojo_shared_lib_exports` ran the Linux `so_exports` on a Mac | komira-ai/komira#2193 |
| komira-ai/komira#2199 | the UDF spike helpers' C and welded tests were Linux-only | komira-ai/komira#2224, komira-ai/komira#2295 |
| komira-ai/komira#2200 | `phase_timers` dropped a join tail stamped on the fork's tick | komira-ai/komira#2220 |
| komira-ai/komira#2201 | `http_core` and `host_probe` tests read `/proc/self/status` | komira-ai/komira#2210 |
| komira-ai/komira#2207 | `http_core`'s partial-send test saw no partial send on macOS | komira-ai/komira#2227 |
| komira-ai/komira#2208 | `bench_data`'s join digests (Snappy hashes differently on arm64) | komira-ai/komira#2220 |
| komira-ai/komira#2233 | `cbrt` one ulp from the Linux DuckDB oracle | komira-ai/komira#2295 (the libm rule) |
| komira-ai/komira#2288 | the Python UDF runtime library was ELF only and used `memfd_create` | komira-ai/komira#2299 |
| komira-ai/komira#2289 | `mojo_shared_lib` refused `native_owners` on darwin-arm64 | komira-ai/komira#2298 |
| komira-ai/komira#2002 | `elfsyms` read no Mach-O archive, so snappy's prefix header failed | komira-ai/komira#2158 |

What those sweeps left, none of it a `//src` library that failed to build for darwin-arm64 then (the
one that failed in that sweep, `test_run_sql_make_date`, is in the table above, komira-ai/komira#2531; it has since moved from `sdk_exec` to `//src/sql_shell:sql_linked_tests`, and the cases of it that libkomira refuses on decode to `test_run_sql_codec_refused` in `//src/sql_shell:run_sql_tests`):

- `//third_party/aws-lc`'s libssl and `bssl` stay linux-x86_64 only (limit `aws-lc-x86-64-linux`).
  No library depends on them: only the `mojo_test`s of `//src/tests/e2e/komira_tls_interop_e2e`,
  which run `bssl` as a TLS peer, name it.
- `//src/http_client`'s `test_rss_gate` checks its flat-RSS bound on macOS only, and returns before
  streaming on Linux, which has no resident-set probe in it (komira-ai/komira#2446).
- The darwin busybox shim is still a shell script with its rows in `no_shell_list.tsv`
  (komira-ai/komira#2023). The darwin actions that use it build.

## release.yml: the release

[`.github/workflows/release.yml`](../.github/workflows/release.yml) builds the
conda packages that `release/artifacts.textproto` declares, as one release set,
with Buck2 targets on the farm. It is written by hand. It holds no job of the Python wheel: `pypi.yml`
builds and installs that on every push that changes code
([below](#pypiyml-publishing-the-python-package)). Nor of the npm packages: `npm.yml` builds and tests
them, the macOS one on the farm's macOS workers ([below](#npmyml-publishing-the-npm-packages)).
**The release set itself publishes to no channel**: the job `release` builds the
set, so a push to `main` still proves the release builds, keeps what it built as
a workflow artifact, and holds no publishing credential and no channel. The
libraries moved to mopm are published by mopm's own jobs: to beta and then to prod, continuously,
on every push to `main` ([below](#the-mopm-jobs); see [releases](releases.md)). Its job
`release` (the mopm jobs, for the packages moved to mopm, are
[below](#the-mopm-jobs)) is on a GitHub-hosted runner (`ubuntu-24.04`) joined to the farm by
[`farm-connect`](#how-it-reaches-the-farm), in the environment `build`, with
`contents: read` and `id-token: write` (for the tailnet only). Triggers: a push
to `main` that is not documentation only (`docs/**`, `**.md`: the stamp does not
count them either), and a manual run with a required `reason`, nothing else. A
pull request never starts it, and a documentation-only push builds and tests no wheel either.

Two checks of the retired build stage are not made here: that every package's
requirements are inside the set (requirement closure), and the refusal of a
duplicate key in a JSON file. Neither is enforced until mopm's publish path
re-creates them; the header of
[`set_json.zig`](../release/ci/release_lib/set_json.zig) lists what was dropped.

Each Buck2 step is the [`buck2-farm`](#running-a-buck2-command-on-the-farm)
action, which fails the step unless buck2 succeeded and no action ran on the
runner; the programs those builds made are then run as binaries, never through
`buck2 run`:

| step | what it does |
|---|---|
| the guard, [`//release/ci:check_release_ref`](../release/ci/check_release_ref.zig) | decides from the run's facts (flags, never environment variables) and two answers of git whether the run builds a release: a push to `main`, of a commit on `main`'s history (`refs/remotes/origin/main`), or a manual run; the checkout's HEAD is the commit the run started on; the ref is not `main` in another case (any other event, a `schedule` included, is refused: the workflow has none); a manual run (break-glass) has a reason of 1 to 200 bytes on one line, which is the first line of the job summary (`BREAK-GLASS: <ref> <commit> by <actor>: <reason>`); a push of a commit without `release/artifacts.textproto` has nothing to release and is skipped (a warning and a summary line, `release=false`, the later steps do not run), a manual run of one is refused. A manual run releases the commit it was started on: there is no revision input. Cases: [`//release/ci/tests:test_release`](../release/ci/tests/test_release.zig), run as a build action of the program. |
| the stamp, `release_json stamp` | the build number (the first-parent commit count of the stamp's commit), the stamp's commit (the newest first-parent commit that touches more than `docs`, `*.md` and `.github`) and its commit time in milliseconds, from git in the full-history checkout; refused for a shallow clone, a HEAD that is not the revision and modified tracked files. The rule is `tools/build/package/release_version.sh`'s. |
| the release set, [`//release:release_set`](../release/release_set.bzl) built with the stamp (`-c komira.package_stamp`, `komira.package_commit`, `komira.package_timestamp_ms`) and the revision and run (`komira.release_revision`, `komira.release_run_id`, `komira.release_attempt`) | every package the artifacts file declares (`<lib>_conda[release]`), the metapackage `komira_all` over them (the packer's `conda-meta`, as an action of the farm), and `release.json` and `set_hash.txt`. One build action holds the set to the artifacts file (the library names, their order, the metapackage's arguments), and `release_json write` checks every package (a directory of exactly the manifest, the package and its metadata, no symlink; the manifest's name, platform, subdir and sha256; the metadata's agreement, size and `stamped`) before it writes `release.json` (format `kci.release_set` major 2, a name kept from the retired kci: the revision, the platform, `produced_by`, the members and the set hash, whose text is [`set_json.zig`](../release/ci/release_lib/set_json.zig)'s header). Built without a stamp (the pull request's check builds `//release:release_set` as part of `//ci:pr`), the same checks run over the unstamped packages, minus `stamped`, and no release directory is produced. |
| the artifact | the release directory (the packages, `release.json`, `set_hash.txt`) leaves the job as one workflow artifact named `release-<commit>`, kept 14 days; the job summary has one line with the set hash. |

One release at a time: a push to `main` is in the concurrency group `release-main` with
`cancel-in-progress: false`, so a running release is never cancelled and two pushes never
publish to beta or prod at once (both would stage against the registry's current state). GitHub keeps at
most one pending run per group, and a newer run replaces only a pending run, which never started
(the newest pushed revision wins; main moves forward only, so it carries the older one's
changes). **Known behaviour:** a run that is pending behind a running release when another push
arrives is cancelled (it shows as cancelled, with no summary), and its run number is never
published: the versions skip it (`0.1.<n>` is followed by `0.1.<n+2>`), and the next run publishes the
then-current `main`. Nothing is half-done, because the replaced run never started. A manual run is in
`release-ref-<ref name>`. The run that ends is what
[`main_red.yml`](#main_redyml-the-main-red-alert) watches.

kci, the build and deploy CLI the repository once had, was retired and removed: no workflow runs it.
The `kci_*` libraries are not release members: `release/artifacts.textproto` and the release set list none and their
source is deleted. Their names are reserved in `release/prod_claimed_names.txt` only: the prod registry serves no
`kci_*` package. Their global (flat) names were taken down like the other flat names, prod refuses a new flat name,
and prod has no `komira-ai/kci_*` package, which only a member of the `komira-ai` namespace can create.

### The mopm jobs

The libraries moved to mopm (every `src/<name>` that has a `mopm.toml`, built
with buildrules' `mojo_package`, which gives each a `:lib` and a `:conda`) go
to the mopm registries `beta` and then `prod`, each as one group, apart from the release set,
**continuously: every push to `main` publishes**. The steps are **build, stage, try, publish to beta,
publish to prod**, and each publish is itself three steps (stage, test, commit). Prod starts only when
beta committed. There is no schedule and no variable that switches either publish on or off. The list is
[`packages.bzl`](../release/readme_e2e/packages.bzl), which
`//:readme_e2e_complete` holds to the `src/` directories that have a
`mopm.toml`, in both directions. Each package is published for two platforms, linux-64 and
osx-arm64, in the same group and at the same version: a member of the plan has one `.conda` per
platform. [`//release:mopm_artifacts`](../release/mopm_artifacts.bzl)
builds each package's `:lib` (the `.mojoc`, which exists only once the tests
passed) into `linux-64/komira-ai/<name>.mojoc`, and each declared native's
archive into `linux-64/komira-ai/<name>.native/lib<id>.a`, or, for a shared native (komira's `libkomira`,
read from the package's unit graph), the library file into `lib<id>.so`;
[`//release:mopm_darwin_libs`](../release/darwin_libs.bzl) does the same under `osx-arm64/`, built
for darwin-arm64; and `//release:mopm_release_artifacts` merges the two into one directory (its rule
configures the macOS half for darwin-arm64 through a transition, so one build of it, for Linux,
builds both). That is the layout mopm reads, which requires the namespace directory: `mopm stage`
packs one `.conda` per subdir that holds a member's library, and refuses a member that declares a
native with no archive for one of them. These jobs of `release.yml` carry the
steps (a documentation-only push does not start the workflow, so it publishes nothing):

| job | when | what it does |
|---|---|---|
| `mopm-stage` | every push to `main`, and a manual run (which sends nothing either) | on the farm (environment `build`, the farm's tailnet token only; it reads no registry token). **Build:** the one mopm the README e2e installs with (`toolchains//:mopm_0_0_173`, `MOPM` of `packages.bzl`) and `//release:mopm_release_artifacts`, the packages of both platforms: its osx-arm64 half compiles and runs its welded tests on the farm's macOS workers. The job's farm connection writes the macOS keys to a buckconfig of their own (`darwin-config-file`), which this build alone names with `--config-file`, so no other step of the job configures a macOS platform; it also passes `-c komira_release.mac_tree=true`, without which the target is incompatible (release/BUCK, limit `release-mac-tree`), so that a Linux graph query of `//...` skips it; a red macOS build fails the step, and nothing is staged. **Version:** `release_beta_version --workspace-root src --version 0.1.<run number>` gives every member the version of this run (below, "The version of every release"). **Stage:** `mopm stage --workspace-root src --artifacts <built> --compiler 1.3.0 --out release/staged_set --registry prod` packs every member from its built `.mojoc`, asks the registry (a read, no token) which versions it holds and writes the staged set S (`plan.json`, each `.conda`, each README: mopm's `spec/staged-set.md`). A version the registry holds with other bytes, or has yanked, fails the step. **Whole:** `release_staged_verify expect` holds the plan of S to every package on every platform the release builds (below). It uploads S, that mopm and the verify tool as the workflow artifact `mopm-staged-<sha>`, kept 7 days, for `mopm-try` and the beta and prod jobs: a rerun of a failed job on a later day still downloads it. `timeout-minutes: 180` ([below](#the-limits-of-mopm-stage-and-mopm-try)). |
| `mopm-try` | after `mopm-stage`, on every run it ran on (no condition of its own) | on the farm (environment `build`, the farm's tailnet token only; it reads no registry token). It downloads `mopm-staged-<sha>`, checks every file of S against `plan.json` (`release_staged_verify verify`: sha256 and size) and writes `release/staged_set` from the files that matched and from nothing else. **Try:** `./buck2 build -c komira_release.staged=stage -c komira_release.beta_version=0.1.<run number> //release/readme_e2e/verify:all` on the farm: every package's README examples are compiled and run as a user of the `.conda` files of S (see the e2e's [README](../tools/build/readme_e2e/README.md)); every locked file of both platforms is checked against the plan, and the linux-64 ones, the farm's, are installed and run. Then `mopm publish --staged S --registry prod --dry-run`: the plan is validated and every file hashed against it, nothing is sent and no token is read. `timeout-minutes: 60` ([below](#the-limits-of-mopm-stage-and-mopm-try)). |
| `beta-stage` | after `release`, `mopm-stage` and `mopm-try`, **only on a push to `main`** (a manual run skips all five beta jobs and all seven prod jobs before they start; there is no other switch) | in the environment `beta`, with `contents: read` and `id-token: write`, no farm and no secret. It downloads the set `mopm-stage` kept and runs `mopm publish --staged S --registry beta --oidc --no-commit`: the beta registry opens a group, holds every file in quarantine, and nothing is visible. It keeps the directory, now with `state.json` (the beta group), as the artifact `mopm-beta-staged-<sha>`, kept 7 days, even when the step failed. |
| `beta-test` | after `beta-stage`, on a push to `main` | as `prod-test` below, on the directory `beta-stage` kept: environment `build`, **no registry identity and no secret**, `release_staged_verify verify` of every file against `plan.json`, then the README e2e on the farm on the files that matched. |
| `beta-commit` | after `beta-test`, on a push to `main` | in the environment `beta`: `mopm publish --staged S --registry beta --oidc` on the directory with its `state.json`, after a fresh OIDC exchange: the beta group is committed and the job waits until it is visible. It keeps `plan.json`, `state.json` and `report.json` as `mopm-beta-committed-<sha>`. |
| `beta-abort` | after `beta-stage`, `beta-test` and `beta-commit`, when one of them failed or the run was cancelled, on a push to `main` and with a `beta-stage` that was not skipped | in the environment `beta`: `mopm publish --staged S --registry beta --oidc --abort` ends the open beta group. |
| `beta-served-readmes` | after `beta-commit`, on a push to `main` | as `prod-served-readmes` below, on what the beta registry serves (`--stage beta`). `prod-stage` does not wait for it. |
| `prod-stage` | after `release`, `mopm-stage`, `mopm-try` and `beta-commit`, **only on a push to `main`** (a manual run skips all seven prod jobs before they start; there is no other switch) | in the environment `prod`, with `contents: read` and `id-token: write`, no farm and no secret. It downloads the set `mopm-stage` kept and runs `mopm publish --staged S --registry prod --oidc --no-commit`: the registry opens a group, holds every file in quarantine, and nothing is visible. It keeps the directory, now with `state.json` (the group), as the artifact `mopm-prod-staged-<sha>`, kept 7 days, even when the step failed. |
| `prod-test` | after `prod-stage`, on a push to `main` | in the environment `build` (the farm's; `id-token: write` for the tailnet join only), with **no registry identity and no secret**. It downloads the directory `prod-stage` kept, checks every file against `plan.json` (`release_staged_verify verify`: sha256 and size), writes `release/staged_set` from the files that matched and from nothing else, and runs `-c komira_release.staged=stage -c komira_release.beta_version=0.1.<run number> //release/readme_e2e/verify:all` on the farm. |
| `prod-commit` | after `prod-test`, on a push to `main` | in the environment `prod`, with `contents: read` and `id-token: write`. The same command without `--no-commit`, on the same directory with its `state.json`, after a fresh OIDC exchange: the same group is committed and the job waits until it is visible. It keeps `plan.json`, `state.json` and `report.json` as `mopm-prod-committed-<sha>`. |
| `prod-abort` | after `prod-stage`, `prod-test` and `prod-commit`, when one of them failed or the run was cancelled, on a push to `main` and with a `prod-stage` that was not skipped | in the environment `prod`, same permissions: `mopm publish --staged S --registry prod --oidc --abort` ends the open group and gives its place back. |
| `prod-smoke` | after `prod-commit`, on a push to `main` | no environment, no identity, no secret, no farm: `release_staged_verify smoke` downloads the published files from the prod channel and compares each with the plan. On a difference it prints the `mopm yank --group <id> ...` command for a human and fails; it yanks nothing. |
| `prod-add` | after `prod-commit` and `prod-smoke`, on a push to `main` | no environment, no identity, no secret, no farm (a farm action has no network): `release_staged_verify add` makes a fresh project with the mopm `mopm-stage` built, sets its Mojo to the one this release was built for, runs `mopm add komira-ai/<name> --registry prod` for `json`, `uuid` and every package that ships a native (`async_api`, `awslc`, `compression`, `crypto`, `komira`, `libc`, `log`, `lz4`, `metrics`) and then `mopm sync`, and checks the lock and the installed files against the plan. It yanks nothing. |
| `prod-served-readmes` | after `prod-commit`, on a push to `main` | in the environment `build` (the farm's; `id-token: write` for the tailnet join only), with **no registry identity and no secret**. `release_staged_verify served --stage prod` downloads, on the runner, every file of the plan from the prod channel and every member's README from the prod API at this run's version, checks them against the plan of the set `mopm-stage` kept (sha256 and size; each README byte for byte), writes `release/staged_set` from what matched, and runs `-c komira_release.staged=stage -c komira_release.beta_version=0.1.<run number> //release/readme_e2e/verify:all` on that set on the farm ([below](#the-readme-e2e-on-what-the-registry-serves)). |

**The staged set is the whole set.** `mopm stage` packs one `.conda` per subdir a member has a library in,
and the checks after it (`verify`, `smoke`, `add`) read the plan, so a plan that lost a platform or a package
would pass them all. Right after `mopm stage`, the step `the staged set is every package on every platform` of
`mopm-stage` runs `release_staged_verify expect --staged release/staged_set --expect <file>`
([`plan_expect.zig`](../tools/build/ci/release_beta_fetch/plan_expect.zig)) and fails, listing every
difference at once, when a package is not a member of `plan.json`, a member is not a package, or a member
lacks a file for a subdir it must have or has one for a subdir it may not have (or two for one). The file is
`//release:mopm_plan_expectation`, written by [`plan_expectation.bzl`](../release/plan_expectation.bzl) from
the two lists the release builds and from no other: every package of `PACKAGES`
([`packages.bzl`](../release/readme_e2e/packages.bzl)) on linux-64, and every package of `DARWIN_PACKAGES`
([`darwin_libs.bzl`](../release/darwin_libs.bzl): the packages not in `DARWIN_EXCLUDED`) on osx-arm64 as
well. It runs before the set is kept, so before the README e2e of `mopm-try` and before `beta-stage` or
`prod-stage` asks a registry for a group, and a short set never reaches either registry. It reads `plan.json` only. **It cannot see the natives:** a package's
`[native.<id>]` archive is inside its `.conda`, not a file of the plan, so a `.conda` that lacks one passes
this step (`mopm stage` refuses a member that declares a native with no archive, and the README e2e links
the linux-64 ones).

**Why `mopm stage` is a step of the job and not a build action.** It asks the
registry which versions exist, and an action is offline. So the farm takes the
set it wrote as an input: `//release/staged_set:set` is the files
of the directory `release/staged_set/` (`mopm stage --out` writes them there; they
are not in the repository, `.gitignore`), `//release/staged_set:taken` is that set
copied by one action, so the farm gets the files once and not once per target, and
[`//release/readme_e2e/verify`](../release/readme_e2e/verify/BUCK) installs from
the copy only under `-c komira_release.staged=stage`. Without that flag the targets
install from `//release/readme_e2e:staged`, the set the build assembles from the
packages it made (same layout, `skip` and `refuse` members aside): hermetic, so
the pull request check builds it, on every change, with no network. The release
job tries the real set; the pull request check tries the assembled one.

The cases of `mopm stage` and `mopm publish --staged` are mopm's. What this
repository holds to is the e2e's own cases
([`tools/build/readme_e2e`](../tools/build/readme_e2e/README.md)) and the
completeness of the list.

#### The limits of `mopm-stage` and `mopm-try`

The README e2e of the staged set is a job of its own so
that each job's `timeout-minutes` is set from its own measured worst case, and neither hides a hang in
the other's margin. `mopm-stage` is bounded by its package build: a push that changes the closure of
`libkomira` rebuilds it and runs the welded tests of both platforms again (`//src/so:libkomira` alone
compiles on one thread, about 27 minutes), and the slowest such run measured took 113 minutes from the
job's start to its end; 1.5 times that, rounded up to the next half hour, is `timeout-minutes: 180`.
`mopm-try` is bounded by the README e2e: the slowest one measured ran 23 minutes and was then cut off by
the old limit of the combined job, still running, so the worst case is above that; twice it, with the
job's setup, rounded up to the hour, is `timeout-minutes: 60`. The welded tests inside the build keep
their own hang limit (`test_hang_limit_s`, 1800 seconds by default:
[`test_limit.bzl`](../tools/build/mojo/test_limit.bzl)), so a hung welded test fails the build by name;
a job's limit is for a stall outside them, such as a worker that stops answering. The cost is the hold:
the whole workflow is one concurrency group, so a stalled Mac build in `mopm-stage` holds the next run
and the prod publish for up to 180 minutes, an hour more than before, and a stalled README e2e in
`mopm-try` for up to 60 minutes after that. A `mopm-try` that failed or ran out reruns with "Re-run
failed jobs" on the same S without the package build: `mopm-staged-<sha>` is already uploaded.

#### The prod publish

Five of the seven `prod-*` jobs publish the set `mopm-try` tried to the prod registry as one group (`prod-add`
installs from it after the commit, and `prod-served-readmes` runs the README e2e on what it serves), on every push to
`main` and with no switch, in three steps that the registry keeps apart: **stage** (upload, nothing visible), **test** (on the bytes the registry holds),
**commit** (visible all at once). `prod-stage` needs `release`, `mopm-stage` and `mopm-try`: the set it stages is
the one `mopm-stage` kept and the README e2e of `mopm-try` passed on, at the version of this run (below), and it
needs `beta-commit`: a
release build or an e2e that failed stops the run before anything is staged in prod, and so does any failure of
the beta publish ([below](#the-beta-publish)). `//:release_workflow_cases` holds the job graph of both
publishes, the gates, the environments, the permissions, the commands and the order of each test job's steps,
that a beta job names only the registry `beta` and every other job only `prod`, that every upload of
`mopm-staged-<sha>`, `mopm-beta-staged-<sha>` and `mopm-prod-staged-<sha>` is kept 7 to 14 days, and that no
schedule exists, and that `mopm-try` checks the kept set against its plan, tries it and dry-runs it before
`beta-stage` and `prod-stage`, which need it; `//:release_plan_expect_cases` holds that `mopm-stage` checks the staged plan against the
expectation as the step right after `mopm stage`, with no condition and no ignored failure, and that `beta-stage`
and `prod-stage` need `mopm-stage`.

**A member must be claimed on prod first.** The registry creates a package name only for its claimed owner, so a
release member whose name is not claimed on the prod registry makes `prod-stage` refuse and turns `main` red. The
pull request check cannot write to the live registry (and does not read it), so the names claimed there are
committed in `release/prod_claimed_names.txt` (one per line, sorted), and `//release:prod_claimed_names_cases`
refuses a pull request in which a member (every `src/<name>` with a `mopm.toml`, `PACKAGES` of
`release/readme_e2e/packages.bzl`) is missing from it: "<name> is a member of the release and is not in
release/prod_claimed_names.txt: claim it on the prod registry first, then add it to release/prod_claimed_names.txt".
A maintainer adds a name to the file only after claiming it on the prod registry, in the pull request that adds the
member or ahead of it: names claimed for libraries not published yet (each with its row in `release/UNPUBLISHED.md`)
are listed too, and the check accepts a name no member has. The file keeps the names of deleted packages (the
`kci_*` libraries), whose names are reserved in the file only, and refuses the dropping of one of them, an unsorted
or repeated line, and an empty file. It is a committed claim, not a live read: it does not notice a claim the
registry lost, and `prod-stage` stays the last word.

**Every library not published says why.** Every Mojo library under `src/` (a directory with a `BUCK` file and either
a `.mojo` file outside its `tests/` or a library built from its generator's output, listed in
`tools/build/gen/built.bzl`) is either a member or has a row in
[`release/UNPUBLISHED.md`](../release/UNPUBLISHED.md) with the reason it is not published, and
`//release:unpublished_cases` refuses a pull request that leaves a library out of both, keeps the row of a member,
keeps a row for a deleted directory, keeps a row that names a published library as the one it waits for, or holds a
row that does not parse, rows out of order, or a line that counts the rows of a reason. So the
pull request that publishes a library deletes its row, and the one that adds a library adds a row.

**Every README says who runs its examples.** [`release/README_COVERAGE.md`](../release/README_COVERAGE.md) lists
every `src/<name>/README.md`: whether the package has a `mopm.toml`, whether `//release/readme_e2e/verify:<name>`
exists, which README gate (`mojo_adopted_library` or `mojo_library`) runs its examples in the build, whether it holds
an example, and so who runs them (the release e2e, a build gate, both, or nobody). The graph check
`//release:readme_coverage`, run by the pull request check as `checks.bxl:check` like every graph check, writes that
text from the build graph (a `uquery` of `//src/...` and `//release/readme_e2e/verify:`) and the READMEs (read by
the README examples tool's own reader) and fails when the committed file is not it byte for byte, printing each line
that differs with the line it must be. So a pull request that adds a README, moves a package to mopm, or gives a
README its first example (or takes its last away) changes the row in the same change.

**The release declaration and the release set agree, and one so package.** `//release:release_checks_cases`
holds `release/artifacts.textproto` to `tools/build/package/release_set.txt`: the same metapackage, the same
members in the same order, and the same `--license`, `--summary` and `--home`, so a member listed in one file and
missing from the other is refused, naming it. It also refuses a release that names both `so_conda` and
`komira_so_libkomira_conda`: they are one package name, version and build with different contents, so a channel
would be handed two files for one name.

1. **`prod-stage`** runs `mopm publish --staged S --registry prod --oidc --no-commit`. The registry creates a
   group, mopm uploads every file, and the run ends 0 with the outcome `staged`: the group is `open`, the
   registry holds the bytes in quarantine, where nothing reads them, and no package is in the API, the
   index or the channel. `state.json` in S names the group.
2. **`prod-test`** reads S as `prod-stage` kept it. `release_staged_verify verify`
   ([source](../tools/build/ci/release_beta_fetch/release_staged_verify.zig),
   `//tools/build/ci:release_staged_verify`) refuses a plan it cannot check (the rules of
   `release_beta_fetch`: every member an `upload` with its files and README, plain paths, a lowercase
   sha256, a file below 64 MiB), compares every file with the plan and names every one that differs
   (missing, another size, another hash), and only then writes `release/staged_set` from the bytes it
   hashed: `state.json`, `report.json` and any file the plan does not name never reach the e2e. Then the
   README e2e of every package runs on the farm against that directory, as `mopm-try` ran it on the set
   before the upload.
3. **`prod-commit`** runs the same command without `--no-commit`. The directory is the artifact of
   `prod-stage`, `state.json` is in it, so mopm asks for the same group (the group is a function of the
   caller and the set; `plan_sha256` in the state refuses a directory whose plan changed), finds every file
   held, commits and waits until the group is `visible`. The identity token of `prod-stage` was used once,
   so this job makes its own exchange.
4. **`prod-abort`** runs only when the stage, the test or the commit failed or the run was cancelled. It
   ends the open group (`--abort`: it reads `plan.json` and `state.json`, none of the files), which gives
   the actor's place among its open groups back at once; otherwise the registry expires the group after
   twelve hours. It `needs` all three jobs that can fail because `failure()` looks only at the jobs a job
   depends on: a test that failed would not reach an abort that needed `prod-stage` alone. A directory
   without `state.json` means the stage failed before it asked for a group, and a step says there is
   nothing to end. Which of the two steps runs is each step's `if: hashFiles('mopm-prod/staged/state.json')`
   (`!= ''` or `== ''`), so the job downloads the directory into the workspace, the only place `hashFiles`
   reads, and no step holds shell logic; `beta-abort` is the same with `mopm-beta`. A group that was already committed is not ended: mopm refuses and says to yank it.
5. **`prod-smoke`** runs once the group is visible. `release_staged_verify smoke` reads the prod index
   (`https://api.mopm.dev/index/config.json`, whose `stage` must be `prod` and whose `channel_url` must be
   exactly `https://conda.mopm.dev/`), downloads `<channel_url><namespace>/<subdir>/<filename>` (each
   namespace, `komira-ai` here, is its own channel) for every file of the plan (https, no redirect
   followed) and compares each file's sha256 and size with the plan, trying up to five times 30 seconds
   apart because the channel's cache can lag a commit by a minute. On failure it prints the exact
   `mopm yank --group <id> --registry prod --reason ...` for the group in `state.json`; a person decides
   whether to run it.
6. **`prod-add`** runs after the smoke, so the channel already serves every file. `release_staged_verify add`
   ([source](../tools/build/ci/release_beta_fetch/prod_add.zig)) does what a user does, with the mopm that
   staged and committed the set (`toolchains//:mopm_0_0_173`), in a directory it makes on the runner (both
   paths absolute):
   `mopm init --name release-check/prod_add`; then it sets `[toolchain] mojo` of the `mopm.toml` that init
   wrote to the Mojo this release was built for, the `<mojo>` of the build string `mojo<mojo>_<n>` of the
   plan's files (init writes mopm's own default, and `mopm add` resolves the newest version built for the
   project's Mojo, so a project left at that default would get the last release built for it); a plan that
   names two Mojo versions, or a `mopm.toml` without exactly one such line, is refused before `mopm add` runs.
   Then `mopm add komira-ai/<name> --registry prod` for packages of
   [`packages.bzl`](../release/readme_e2e/packages.bzl): a library with no dependency (`json`), one with
   dependencies (`uuid`: `atomic_alias`, `awslc`, `clock`), and every package that ships a native
   (the keys of `RELEASE_NATIVES` in [`release/BUCK`](../release/BUCK): `async_api`, `awslc`, `compression`,
   `crypto`, `komira`, `libc`, `log`, `lz4`, `metrics`), each by its own name; then
   `mopm sync --registry prod --cache <its own directory>`. `//tools/build/ci:prod_add_set_cases` fails the
   build when a package of `RELEASE_NATIVES` is not in that list or a name of the list is no package of
   `packages.bzl`, so a native package that joins the release is added from prod from its first release
   on. A command that exits other than 0
   fails the job with that command and the first line of its stderr. Then it reads `mopm.lock` and refuses,
   listing every difference: a `lock_version` other than 3, a `channels` other than exactly
   `https://conda.mopm.dev/`, a `mojo` other than exactly the release's Mojo, an entry with a flat name, with a channel other than its namespace's
   (`https://conda.mopm.dev/komira-ai/`), that is not a member of the plan or is at another version than
   this run's, an artifact whose URL, sha256 or size is not the plan's file, and an added package the lock
   does not hold; the osx-arm64 entries are checked like the others. For each locked file of the runner's
   subdir (linux-64) it checks what `sync` installed: the file
   kept in `.mopm/pkgs` has the plan's sha256 and size, the environment's `conda-meta` record names that
   sha256, and the package's `lib/mojo/<name>.mopm.json` is there. It yanks nothing; a failure says what a
   user would get, and a person decides what to do. Its cases (`//tools/build/ci:release_staged_verify_unit`)
   run a registry and a mopm in memory.

7. **`prod-served-readmes`** runs once the group is visible, beside the smoke and the add. See
   [the README e2e on what the registry serves](#the-readme-e2e-on-what-the-registry-serves).

**The identity.** No job holds a registry token and neither the environment `prod` nor `beta` holds a
secret. The three prod jobs that talk to the registry run in the environment `prod` and exchange the job's
GitHub OIDC token; the registry trusts this repository's `release.yml`, run on `main` from a push, in the
environment `prod`, and lets that identity act for the owner of the packages (the names are owned by the
maintainers' account, not by the repository). The three beta jobs that talk to the registry do the same in
the environment `beta`, which the beta registry must trust in the same way ([not set up
yet](#before-the-first-release)). `beta-test` and `prod-test` are in the environment
`build`, whose identity no registry trusts, and run nothing that reads a token.

**What this proves.** The files the registry holds in quarantine, which it copies when the group is
committed, are the files of S: the registry pinned each sha256 when it opened the group, and `prod-test`
hashed the same directory against the same plan. The README examples of every package ran on exactly those
bytes before anything was committed, and after the commit the channel serves bytes whose sha256 and size
are the plan's, the API serves each package's README as the plan staged it, and the README examples ran
again on those served files and READMEs. A user's `mopm add komira-ai/<name> --registry prod` and `mopm sync` on a clean runner lock
the full names under the namespace's channel at this run's version and install exactly those bytes.

**What it does not prove.**
- The registry's own verdict: a group can still end `rejected` after the tests passed (the commit job
  fails and the group frees its versions); the tests do not read what the registry stored.
- The registry's derived outputs (repodata, the sparse index) are read only for the packages
  `prod-add` adds and their dependencies; the other members are checked as files by `prod-smoke`, not
  resolved from the index.
- A package's own unit tests are not in the `.conda`: they ran when its `.mojoc` was built.
- Native libraries are loaded as the packages say: `prod-add` installs every package that ships a native
  (a static archive, or komira's shared `libkomira`), from the registry, but no job builds or runs a program against what it
  installed.
- A plan member that is not an `upload` (a version the registry already holds) makes the README e2e and
  `release_staged_verify` refuse the set; a release publishes only a set of new versions, which is why every
  run gives the members the version `0.1.<run number>` (below).

**Needs a mopm with `--no-commit` and `--abort`.** The jobs run the mopm that `mopm-stage` built: the pin
`MOPM` in [`packages.bzl`](../release/readme_e2e/packages.bzl) (`toolchains//:mopm_0_0_173` in the
`mopm-stage` job). The first mopm release with both flags is 0.0.66, so the pin has them; a later move of
the pin must keep them, in the same change as the toolchain entry the job builds.

#### The README e2e on what the registry serves

`prod-test` and `beta-test` run the README e2e on the files the registry holds in quarantine, before the
commit; after the commit, a user gets what the registry serves: the files from its channel and each README
from its API. `beta-served-readmes` (after `beta-commit`) and `prod-served-readmes` (after `prod-commit`)
run the README e2e of every package on exactly that. Each is a job of the environment `build` with no
registry identity and no secret, and runs, in order:

1. `release_staged_verify served --stage <beta|prod> --staged <the set mopm-stage kept> --out release/staged_set --attempts 5 --delay 30`
   ([source](../tools/build/ci/release_beta_fetch/served.zig)), on the runner, which has the network the
   farm lacks. It reads `plan.json` and each member's README from the set `mopm-stage` kept (its `.conda`
   files are not read). It reads the registry's index (`https://api.beta.mopm.dev/index/config.json` or
   `https://api.mopm.dev/index/config.json`) and refuses one whose `stage` is not the registry's, whose
   `channel_url` is not its pinned channel (`https://conda.beta.mopm.dev/`, `https://conda.mopm.dev/`) or
   whose `api_v2_url` is not its pinned API root (`https://api.beta.mopm.dev/api/v2`,
   `https://api.mopm.dev/api/v2`). Then, with https GETs that follow no redirect, it downloads every file
   of the plan from `<channel><namespace>/<subdir>/<filename>` and compares its sha256 and size with the
   plan, and reads `<api_v2_url>/packages/<namespace>/<name>/<version>` (mopm's `getVersion`) for every
   member at this run's version: the answer must name the member and the version, in the state
   `published`, with a `readme` equal byte for byte to the plan's README. Every difference (a file or a
   version not served, another size or hash, no readme, a readme of another length or with another byte,
   with the first differing byte) is reported at once; a pass that found one is repeated up to five times
   30 seconds apart, as the smoke's is, because a cache can lag the commit. Only when everything matched
   does it write `release/staged_set` (beside its checked-in `BUCK`): `plan.json`, each README as served
   and each file as downloaded. Its cases (`//tools/build/ci:served_unit`) run a registry in memory, and
   `//tools/build/ci:served_cli_cases` run the built tool with `served` on cases that fail before any request.
2. `./buck2 build -c komira_release.staged=stage -c komira_release.beta_version=0.1.<run number> //release/readme_e2e/verify:all`
   on the farm: the README e2e of every package installs from that set and compiles and runs the
   examples of the README the registry served. A package the set lacks fails at the e2e's phase
   `staged`, and `expect` of `mopm-stage` already holds the plan to every package of the release.

The job fails when a file or a README the registry serves is not the plan's, when a package's version is
not served, or when any README example fails. It yanks nothing: a failure after the commit says what a
user gets, and a person decides what to do ([Yanking a bad release](#yanking-a-bad-release)). `prod-stage` does not need
`beta-served-readmes`, so a beta failure here does not stop the prod publish of the same run; it makes the
run red. `//:release_workflow_cases` holds both jobs
([`release_served_readmes.zig`](../.github/workflows/release_served_readmes.zig)): the needs, the gate, the
environment and permissions, the one artifact (`mopm-staged-<sha>`), the `served` command of its own
registry, the order of the steps, the e2e asserted remote, and no write to a registry.

#### The beta publish

Before prod, every push to `main` publishes the same set S to the registry `beta`, in four jobs with the shape
of the first four prod jobs above and the registry `beta` and the environment `beta` in place of `prod`:
**`beta-stage`** (`mopm publish --staged S --registry beta --oidc --no-commit`, the directory kept as
`mopm-beta-staged-<sha>` even when the step failed), **`beta-test`** (`release_staged_verify verify` of that
directory against `plan.json`, then the README e2e on the files that matched, with no registry identity),
**`beta-commit`** (the same command without `--no-commit`, after a fresh exchange; `plan.json`, `state.json`
and `report.json` kept as `mopm-beta-committed-<sha>`, for whoever has to yank the beta group) and
**`beta-abort`** (`--abort`, when one of the three failed or the run was cancelled and `beta-stage` was not
skipped). `beta-stage` needs `release`, `mopm-stage` and `mopm-try`, as `prod-stage` did; `prod-stage` needs
`beta-commit`.

**One set, one version, two registries.** `mopm stage` plans S against prod, and `plan.json` names no
registry (mopm's `spec/staged-set.md`). Every member of S is a version that neither registry holds yet,
`0.1.<run number>` (below), so every member is an `upload` on either registry and the plan prod's stage wrote
is the plan for beta as well: beta and prod get the same versions of the same bytes. `state.json`, which
`--no-commit` writes, does name its registry, and mopm refuses a state of another registry; so the beta
jobs work on their own directory (`mopm-beta-staged-<sha>`), and `prod-stage` downloads S again from
`mopm-staged-<sha>`, which holds no state. `//:release_workflow_cases` refuses a beta job that names a
registry other than `beta`, any other job that names a registry other than `prod`, the environment `beta`
on any job but `beta-stage`, `beta-commit` and `beta-abort`, and a job that downloads the other registry's
directory.

**When beta fails.** A failure of `beta-stage`, `beta-test` or `beta-commit` (or a cancel) runs `beta-abort`,
which ends the open beta group; `prod-stage` needs `beta-commit`, so every prod job is skipped, and
`prod-abort` does not run either (its `prod-stage` was skipped: there is no prod group). Nothing reaches prod
and the run is red. When beta committed and a prod job fails, the version stays published on beta and
`prod-abort` ends the prod group; the next push publishes a new version to both. A rerun is not the way to
recover: "Re-run failed jobs" of a failed `prod-test` or `prod-commit` finds the group that `prod-abort`
already ended named in `state.json`, and mopm refuses it (the same holds for the beta jobs), and "Re-run all
jobs" fails at `mopm-stage`'s upload of `mopm-staged-<sha>`, which already exists. A failed `beta-stage` or
`prod-stage` does rerun cleanly with "Re-run failed jobs": it starts again from S, which holds no `state.json`,
and the registry opens an ended group again as its next attempt. Otherwise, push again.

**After the commit.** `beta-served-readmes` downloads what the beta registry serves (every file from its
channel, every README from its API) and runs the README e2e on it, as `prod-served-readmes` does for prod
([above](#the-readme-e2e-on-what-the-registry-serves)). No job adds from beta (there is no beta add).

#### Before the first release

This is the one-time setup of the registries, outside this repository. It is done for komira's packages on
`prod`. **It is not done on `beta` yet:** until the beta registry trusts this workflow in the environment
`beta` as a publisher for the packages' owner, every push to `main` fails at `beta-stage` (the exchange is
refused and nothing is created), and because `prod-stage` needs `beta-commit`, nothing is published to prod
either. The first real beta publish is the first push to `main` after that setup. It is listed also because a
repository that copies this workflow must do the same before its first push. There is no variable that turns
the publish on or off, so a push before a registry is ready fails at the first request that is refused and
changes nothing, but that must not be the way it is found out. For each of `beta` and `prod`, in this order:

1. On the registry, the package names exist under the maintainers' publishing account (a personal account the
   maintainers designate, not an organization owner): that account claims the name of every package in
   [`packages.bzl`](../release/readme_e2e/packages.bzl) (every `src/` directory with a `mopm.toml`) on the
   registry.
   Ownership is a registry record, not something `mopm.toml` can express.
2. The registry's group publish is live for that account, and the registry trusts this
   repository's `release.yml`, run on `main` from a push, in the environment of the same name (`beta` or
   `prod`), as a CI publisher of the owner. Without it the exchange is refused (`oidc_not_trusted`) and nothing is created. The registry's
   trust should match the ref, the `job_workflow_ref` and the event (`push`), not the environment alone.
3. The GitHub environment (`beta`, `prod`) deploys only from `main` (selected branches, `main` only). The
   OIDC subject the registry sees names the environment, and a workflow on any branch can declare the same
   environment, so the environment's branch rule is what keeps a branch out; each job's `if` is a second lock,
   and `==` on `github.ref` compares ignoring case.
4. The pinned mopm has `--no-commit` and `--abort` (above).
5. The versions: nothing to set. Each release carries the version `0.1.<run number>` (next section), so no
   version has to be reserved.

The beta and prod jobs start only on a push to `main`: a manual run builds and stages and publishes nothing.

**Beta and prod only on a push: a release without a push is not supported.** A manual run never reaches the
environment `beta` or `prod` (it is break-glass and publishes nothing). To release, merge to `main`: the push is the
release, and its version is its run number.

#### The version of every release

A registry creates a (name, version) pair once, and a mopm version is exactly `MAJOR.MINOR.PATCH`:
`+b123`, `-b123`, `.post123` and `.dev123` are not versions. A registry that holds a version with other
bytes refuses the set (`mopm stage` fails, and the README e2e refuses a plan member that is not an
`upload`), so a fixed version in `mopm.toml` would let only the first release through. So every push to
`main` gives each member of the checkout of `mopm-stage` the version
`0.1.<github.run_number>` before `mopm stage`, and the set that is staged, tested and committed in beta and in prod
has exactly those versions. The number stays inside the
`>=0.1,<0.2` the packages ask of each other, sorts above `0.1.0`, and the newest push is the newest
version. A run that was replaced while pending (above) used a number that is never published, so the
published versions can skip numbers. The README e2e of `mopm-try`, `beta-test` and `prod-test` is told the number with
`-c komira_release.beta_version=0.1.<run number>` (the name is from an earlier beta publish that took it; it is
optional with `staged=stage`, and the tool and the option keep their names so the labels and action keys do
not move). Nothing is committed or pushed back: the
rewritten files exist only on the runner of `mopm-stage`, and `mopm.toml` in the repository keeps its own version.

[`release_beta_version`](../tools/build/ci/release_beta_version/release_beta_version.zig)
(`//tools/build/ci:release_beta_version`, built and run by `mopm-stage`) takes `--workspace-root <dir> --version 0.1.<n>`. `mopm stage` reads
each version from `mopm.toml` when it runs, and the `.mojoc` files the build made carry none, so the
rewrite before the stage is all the packages need: the artifacts are not rebuilt. It edits the text of
each member's manifest (found the way `mopm stage` finds them) and keeps every other byte:

- `[package] version` becomes the new version;
- in `[dependencies]` and `[dev-dependencies]`, keyed by the member's full name as mopm writes it
  (`"komira-ai/json"`) or by a bare or quoted bare name, a requirement on another member with an exact
  comparator `=X.Y.Z` (a string, an inline table's `version`, or `[dependencies."<name>"]`'s `version`)
  gets the new number, because `mopm stage` checks each requirement against the member's version.
  Every other comparator (`^0.1`, `>=0.1, <0.2`, `~0.1.0`, `0.1`, `*`, `=0.1`) accepts every `0.1.x`
  and is kept; `mopm stage` itself refuses a range that does not accept the new version.

It writes nothing and fails when the version is not `0.1.<PATCH>` (digits, no leading zeros, no
suffix), a member's version is not in `0.1.x`, two members share a name, a requirement on a member is
not comparators it can read or pins a number the member does not have, a dependency key is neither a
bare name nor a quoted bare or `"<namespace>/<name>"` name (mopm's grammar), or a manifest holds a
multi-line string or a dependency line it cannot read. Running it again with the same version changes
nothing. Its cases (`//tools/build/ci:release_beta_version_unit`) run on scratch workspaces, and
`//:release_workflow_cases` holds the placement: the rewrite is in `mopm-stage`,
before the stage, with the run number, and the e2e of `mopm-try`, `beta-test` and `prod-test` is given the same number.

#### The plan reader and the registry client

[`release_beta_fetch.zig`](../tools/build/ci/release_beta_fetch/release_beta_fetch.zig) holds what
`release_staged_verify` shares with the old beta check: the plan reader (it refuses a plan it cannot
check: no member, a member that is not an `upload`, a path that leaves its directory, a malformed
sha256, a file above 64 MiB, a name listed twice, two paths of the set that collide, in any letter case)
and the https client that reads a registry's index and files with no redirect followed. It is no longer
built as a program of its own (the earlier beta job that ran it is gone; `beta-test` runs `release_staged_verify`); its cases
(`//tools/build/ci:release_beta_fetch_unit`) run against a registry in memory and a socket on
loopback, and cover a changed byte, another size, a missing package, an index of another stage, and
a redirect.

## pypi.yml: publishing the Python package

[`.github/workflows/pypi.yml`](../.github/workflows/pypi.yml) publishes the Linux x86_64 `komira` wheel
([python/README.md](../python/README.md)) in two halves of one file. It is written by hand. The macOS arm64
wheel of the same version is published by nine more jobs of the same file, with the same two halves
([the macOS arm64 wheel in `pypi.yml`](#the-macos-arm64-wheel-in-pypiyml)): an independent chain, so a red
`pypi` run on `main` is a failure of either chain, and the job names say which
([which run to look at](#which-run-to-look-at)).

| event | half | what the run does |
|---|---|---|
| a push to `main` that changes more than documentation | the TestPyPI half | builds the wheel on the farm, installs the wheel file on a fresh runner per supported Python and runs the quickstart ([the user test](#the-user-test-of-the-wheel-file)), uploads it to TestPyPI, installs it from TestPyPI on a fresh runner per supported Python and runs the quickstart, and, when all of that passed, saves [the record](#the-record-of-a-version-that-passed) of the version. It never touches PyPI. |
| daily at 05:17 UTC (`schedule`, one cron entry, `17 5 * * *`) and manual (`workflow_dispatch`, no input) | [the promotion](#the-promotion) | takes the newest record, downloads that version's file from TestPyPI, holds it to the record's sha256 and size, uploads those same bytes to PyPI and installs it from PyPI per supported Python. It builds nothing. |

**How a run knows its half.** By `github.event_name`, and nothing else: every job of the TestPyPI half has
`if: github.ref == 'refs/heads/main' && github.event_name == 'push'` (the smoke jobs add the state of the
upload), every job of the promotion `... && github.event_name != 'push'`, and the verdict jobs the same with
`always() &&` in front. A run is one half; the other half's jobs are skipped, and a skipped job is not a
failure. `//:pypi_workflow_cases` holds each job's exact gate, and its play (`pypi_workflow_run.zig`) runs
the file for a push, a schedule and a manual run: a push uploads to TestPyPI and to no other index, and the
promotion uploads to PyPI and to no other index. Without the gates a push would promote too; the play holds
that as well.

The push filter is `release.yml`'s (`paths-ignore`: `docs/**`, `**.md`, held equal to `release.yml`'s by the
cases): a push of documentation alone starts no run. The version is `0.1.<N>`, `<N>` the build number of
`release_json stamp`, which counts only commits that change more than `docs`, `*.md` and `.github`
([below](#the-version-and-documentation-only-commits)), so each code commit is a new version. The wheel
carries the Mojo runtime libraries and requires no distribution of Modular's; its requirements are
pyarrow and protobuf. A pull request never starts the
workflow.

**The wheel's description.** The body of `METADATA`, which is the page of the version on PyPI, is
[`python/README.md`](../python/README.md) followed by the assembled changelog, `//python:changelog[description]`.
The tool is [`python/changelog`](../python/changelog/BUCK) (Zig, with its own cases): it puts the section
`## 0.1.<N>` (`<N>` the stamp the wheel takes its version from; `## Unreleased` with none) before the first
release heading of [`python/CHANGELOG.md`](../python/CHANGELOG.md), holding the bullets of every file of
`python/changelog.d/` in file-name order, and writes every heading of the result one level down so that it
nests under the README. A change to the package adds a file there and never a line of `CHANGELOG.md`
([the working guide](../python/README.md#changelog-entries)), so queued pull requests edit no common line,
and the section a release ships lists every change merged since the newest section `CHANGELOG.md` keeps.
The build is stamped with its commit too (`-c komira.package_commit`), and every link of the description to
the repository's `main` (`.../blob/main/...`, `.../tree/main/...`) opens that commit instead, so the pages a
version's PyPI page links to describe that version; the `Documentation` URL is the install page of that
commit, and the `Changelog` URL stays `main`'s `CHANGELOG.md`, which keeps a section for every version on
PyPI. The Linux and the macOS wheel read the one target, so their `METADATA` is the same
(`//python:wheel_same_macos_arm64`). The wheel depends on the target, so a malformed file of `changelog.d/`
(a name that is not a slug and `.md`, an empty file, a line that is neither a bullet nor an indented
continuation, a heading), a `## Unreleased` heading in `CHANGELOG.md` and a `CHANGELOG.md` with no release
heading fail the build of the wheel, naming the file and the line; `//python/tests:changelog_names_test`
fails, listing the names, when a public name of `komira` or `komira.pl` appears in no code span of the
changelog or of a fragment; that a change of behaviour has a fragment of its own is left to review. The workflow runs
the same targets as before.

| job | half | environment | permissions | what it does |
|---|---|---|---|---|
| `build` | push | `build` | `contents: read`, `id-token: write` (the tailnet only) | on the farm ([farm-connect](#how-it-reaches-the-farm), `farm-qos: batch`): builds `//release/ci:release_json` and takes the stamp (`release_json stamp`); builds the wheel and its install test (`//python:komira_wheel[release]` and `//python:wheel_install_test`) with the three stamp flags (`-c komira.package_stamp`, `komira.package_commit`, `komira.package_timestamp_ms`); lists the targets whose tests load libkomira (the step `list the tests that load libkomira`: `./buck2 bxl //release/libkomira_tests.bxl:labels`, written to a file) and runs them (the step `the tests that load libkomira`: `buck2 test --build-default-info @<that file>`), unstamped, since no action of libkomira reads the stamp, so they load the library the wheel carries; builds `//python/smoke:pypi_smoke` and `//python:supported_pythons[linux-x86_64]` (the exact versions of [python/pythons.bzl](../python/pythons.bzl) as a JSON list, `pythons.json`); runs `pypi_smoke dist`, which makes the dist directory and writes `built.txt`, the record of the wheel's file name, sha256 and size; copies the quickstart, its expected output and the ABI table beside the driver; runs `pypi_smoke matrix` (its output `matrix`, one entry per Python). Keeps `pypi-<version>-dist` (the wheel) and `pypi-<version>-smoke` (the driver, those three files, `pythons.json` and `built.txt`) for 14 days. A failing test that loads libkomira, like a failing install test, stops the job before the dist directory is made, so nothing is kept, and `testpypi`, the upload, needs this job. No upload step. |
| `wheel-user-test` | push | none | none | [the user test of the wheel file](#the-user-test-of-the-wheel-file): one job per Python of the list, on a fresh runner with no checkout, `pypi_smoke install --index dist`. |
| `testpypi` | push | `testpypi` | `id-token: write` | after `wheel-user-test`; no farm, no checkout, no buck2. Downloads the two artifacts, prints the size of the project on TestPyPI and on PyPI ([storage](#storage-on-the-indexes)), runs `pypi_smoke state --index testpypi`, and uploads the wheel to TestPyPI only when the state is `absent`. |
| `testpypi-smoke` | push | none | none | one job per entry of `build`'s `matrix` (`fail-fast: false`, so every Python reports): `pypi_smoke verify --index testpypi`, then `pypi_smoke install --index testpypi` with the quickstart files of the smoke artifact, on a runner with that exact version from `actions/setup-python`. Skipped when the state is `differs`. |
| `testpypi-passed` | push | none | none | after every `testpypi-smoke` job passed: saves the smoke artifact in the Actions cache under `pypi-passed-linux-x86_64-<version>` ([the record](#the-record-of-a-version-that-passed)). |
| `result-testpypi` | push | none | none | the push run's verdict (below). |
| `promote` | promotion | none | none | restores the newest record from the cache (`actions/cache/restore` with the prefix `pypi-passed-linux-x86_64-`, `fail-on-cache-miss: true`), prints the size of the project on both indexes, runs `pypi_smoke promote` ([below](#the-promotion)), and `pypi_smoke matrix` on the record's `pythons.json`. Keeps `pypi-<version>-dist` (the file downloaded from TestPyPI) and `pypi-<version>-smoke` (the record) for 14 days. No farm, no build, no identity. |
| `pypi` | promotion | `pypi` | `id-token: write` | after `promote`: downloads the two artifacts, runs `pypi_smoke state --index pypi`, and uploads the file to PyPI only when the state is `absent`. |
| `pypi-smoke` | promotion | none | none | the same as `testpypi-smoke` against PyPI, one job per entry of `promote`'s `matrix`. Skipped when the state is `differs`. |
| `result-pypi` | promotion | none | none | the promotion's verdict (below). |

**The verdict jobs.** A job that was skipped because one before it failed would otherwise leave a run looking
finished, so each half ends in a verdict job that holds no permission, runs `always()`, and prints one
workflow command per step (the job results reach the steps through `env:`, never inside a `run:`). A
failing step names the job that did not succeed and ends the run red; a notice step prints and goes on. The
notice that nothing new was uploaded is the last step, so it prints only when nothing failed.
`result-testpypi` fails when `build`, `wheel-user-test` or `testpypi` did not succeed, when `testpypi-smoke`
or `testpypi-passed` did not (unless the state was `differs`): `... this version is never promoted to PyPI`,
and when an index is over 80 percent of its size limit ([below](#storage-on-the-indexes)); it prints
`bytes differ at the same version: ...` for `differs` and, last, `already on TestPyPI: komira <version> is on
TestPyPI with the bytes built; nothing was uploaded, and the smoke passed` for `same`. `result-pypi` prints
`not promoted: komira <versions> on TestPyPI has no record that its TestPyPI smoke passed (the smoke failed,
or its run had not ended); komira <version> is the newest version that passed` when `promote` skipped
newer versions; it fails when `promote`, `pypi` or `pypi-smoke` did not succeed, when PyPI holds the version
with other bytes than TestPyPI serves, and when an index is over 80 percent; last, it prints `already
published: komira <version> is on PyPI with the bytes TestPyPI served; nothing was uploaded, and the PyPI
smoke passed` for `same`.

**Why one file.** PyPI's trusted publishing binds a publisher to a workflow file name and an
environment, not to an event: the publishers of TestPyPI and PyPI trust `pypi.yml` with the environments
`testpypi` and `pypi`, so the push trigger needed no change on either index, and an upload from another
workflow file would need a publisher of its own (the macOS uploads are in `pypi.yml` too, so the one publisher
per index covers both wheels: [below](#trusted-publishing-of-the-macos-file)). `release.yml` holds no publishing
credential. A job's index identity is the OIDC token of its environment: only `testpypi` and `pypi` hold a
token an index trusts, and only for their own index. `build` names the environment `build`, which no index
trusts, and has no upload step. Every other job holds no permission at all (`permissions: {}`): the
smoke jobs read the quickstart from the smoke artifact, not from a checkout. `//:pypi_workflow_cases`
(`pypi_workflow_contract.zig` says what it holds) pins the triggers, the concurrency, the nineteen jobs in
order and each one's `if:`, runner, `needs`, environment and permissions. Of each chain it pins that
`id-token` is on its build job and its two upload jobs alone, that `farm-connect`, buck2 and a checkout are
in its build job alone, that `actions/cache/save` is in its record job alone and `actions/cache/restore` in
its promote job alone, that the publish action appears only in its two upload jobs and `setup-python` only
in its smoke jobs (and the Linux `wheel-user-test`). Of the file it pins that every action is pinned to a
commit and that no secret, `curl`, `jq`, `twine` or `continue-on-error` is anywhere in it.
`//:release_macos_cases` holds that no Linux job of `pypi.yml` names macOS, that neither chain needs or
reads the other's jobs, and that both build jobs stamp the same way. `//:farm_connect_cases` holds both
build jobs (`build` and `build-macos-arm64`) to `farm-qos: batch`.

### One run at a time, and which commits get a TestPyPI version

A push run is in the concurrency group `pypi-testpypi`, a promotion (scheduled or manual) in `pypi-promote`,
each with `cancel-in-progress: false`. A running run is never cancelled, so an upload is never cut short.
GitHub keeps at most one pending run per group: a newer run of the group cancels the pending one and takes
its place. So when merges land faster than a push run takes, the builds do not pile up: one run builds, one
waits, and the waiting one is always the newest merge. **A commit whose run waited and was replaced gets no
TestPyPI version of its own**: its changes are in the newer commit's wheel (`main` moves forward only), and
its version number is skipped, so the versions on TestPyPI are not consecutive. A commit whose run started is
uploaded at its own version. The two halves are in different groups so that a push never replaces a waiting
promotion, and a promotion never waits behind a day of merges; a promotion that runs beside a push run only
promotes a version whose record was saved before it started. The play of `//:pypi_workflow_cases` (`queue`)
holds this from the file's text: three merges while the first runs leave the first and the third started and
the second cancelled; a promotion starts beside a running push, and a push that lands while a manual run
waits replaces nothing; one group for both halves, or `cancel-in-progress: true`, is refused by what it
would do. The groups are the run's, and a run holds both wheels' chains, so a push run waits until
both chains of the previous run have ended: a macOS build that takes its full time limit holds back the next
Linux TestPyPI version by that long, and a slow Linux job holds back the next macOS one.

### The user test of the wheel file

Before any upload, the push run installs the wheel it built as a user does, on a machine that has never seen
the repository: `wheel-user-test`, one job per supported Python for `linux-x86_64` (today CPython 3.11.17,
3.12.15, 3.13.16 and 3.14.8), each on a fresh GitHub-hosted runner (`ubuntu-24.04`) with no checkout:
downloads the two artifacts, sets up that Python with `actions/setup-python`, and runs `pypi_smoke install
--index dist`. `fail-fast: false`, so every Python finishes and each failure is its own job. `testpypi` needs
it, so a wheel that does not install and run from its own file is uploaded nowhere and takes no file name and
no space on TestPyPI.

**What it runs.** `pypi_smoke install --index dist` is the install of the index smoke with the dist directory
in place of the index: an empty virtual environment of the runner's Python; the wheel's requirements, if it
has any, from PyPI; then `komira==<version>` with `--no-deps --no-index --find-links <dist>`, so pip reads no
index for `komira` and installs the one wheel of the directory; `pip check`, `pip show` and `pip freeze` hold
the environment to `komira` at the built version and the distributions its `Requires-Dist` names (pyarrow and protobuf),
and nothing else; no `modular` package is importable; and
the quickstart, the program the README and the install page show (held byte for byte by
`//python/smoke:readme_shows_quickstart` and `//python/smoke:install_page_shows_quickstart`), runs and must
print exactly what `python/examples/quickstart.expected` says. Today that is import, the version, the
engine's ABI version, a Parquet file the program writes itself, an aggregate and a GROUP BY with an ORDER BY
over it read as rows, a pyarrow Table, a reader and the PyCapsule interface, and the two `KomiraError` messages
of a missing file and a SQL syntax error. When the quickstart grows (a pandas result, say),
this job and the index smokes run the new program with no change here. A local directory does not lag, so
the install is tried once (`--attempts` and `--delay` are refused with `--index dist`).

**One user-like test, in this file.** `release.yml` ran the same job on every merge until the push run of
this file existed. It is gone from there: the push run now builds every code merge's wheel at the same
moment, from the same commit and stamp, and installs it from the file and then from TestPyPI, so the
`release.yml` job told nothing sooner and nothing more. `release.yml`'s cases (`//:release_workflow_cases`)
hold that it has no wheel job, no `setup-python`, no wheel target and no smoke driver. What changed with it:
A merge that breaks either wheel turns this file's push run red, and `main_red.yml` watches this file's push
runs as it watches `release.yml`'s, so it opens the `main red` issue as before.

**The list.** The supported Pythons are one list, [`python/pythons.bzl`](../python/pythons.bzl): each minor's
pinned farm interpreter and the exact version `actions/setup-python` installs on each hosted platform. The
wheel's metadata, the package's tests and every job that installs the wheel once per Python read it. The
build builds `//python:supported_pythons[<platform>]` (a JSON list of exact versions, oldest first) into the
smoke artifact, and `pypi_smoke matrix --pythons <that file> --platform <name>` writes the job matrix, each
entry with the platform's hosted runner (`platforms` in `python/smoke/src/matrix.zig`: `linux-x86_64` on
`ubuntu-24.04`, `macos-arm64` on `macos-15`). The promotion writes its matrix from the record's copy, so the
PyPI smoke of a version installs it on the Pythons its TestPyPI smoke did. Adding a Python is a line in
`pythons.bzl` and its pin: every job matrix gets one more entry with no change to the workflow. A list that is
not JSON strings, a version that is not `3.<minor>.<micro>`, a minor twice or out of order, or an empty list
fails the `matrix` step naming the entry, and `//python/smoke:supported_pythons_lists` holds both real lists to
their versions in the pull request's check. The macOS arm64 wheel has no user test of its file before its
upload: its install test runs on the farm's Macs, and its first install as a user's is its TestPyPI smoke on
`macos-15`.

### The record of a version that passed

What the promotion needs from a push run is what that run's build made and that its TestPyPI smoke passed on
every Python. The build writes it beside the driver (`pypi_smoke dist --record`): `built.txt`, one line,
`<file name> <sha256> <size>`. The smoke artifact, which holds `built.txt`, the driver, the quickstart files
and `pythons.json`, is the record. `testpypi-passed` needs `testpypi-smoke`, a matrix job, which succeeds only
when every one of its entries did, and then saves the record in the repository's Actions cache with
`actions/cache/save` under the key `pypi-passed-linux-x86_64-<version>` (`pypi-passed-macos-arm64-<version>`
for the macOS wheel, saved by its own job of `pypi.yml`; the cache is the branch's, not the workflow's, and the
two prefixes never meet). So "passed" is the push run's own verdict, written down only when it passed: a version
whose smoke failed on any Python, or whose run was cancelled or has not ended, has no record and is never
promoted. The play holds that a smoke failure saves no record, and that a record job that did not wait for the
smoke would save one.

Why the cache: it is the one store a later run of another event can read without a token. A cache key is
written once (a second save of the same key is a no-op), the entries of `main` are written only by runs on
`main` (a run on a pull request writes its own scope and cannot write `main`'s), and a restore with a key
prefix returns the most recently created entry of that prefix (GitHub's documented rule for a partial key
match). That is the newest version that passed as long as the push runs save their records in version
order, which they do one at a time; a re-run of an older run's failed jobs that passes after a newer version
passed breaks the order, and then the promotion restores the older record: `promote` refuses it when PyPI
already holds a newer version (red, nothing published), and otherwise promotes the older version, until the
next push run saves a newer record. GitHub evicts an entry that nothing reads for 7 days (its documented
policy, not measured here); the promotion reads the newest one every day, so only older, superseded records
go. If the promotion is off for more than 7 days with no push in between, it finds no record and is red
until the next push run passes (below).

The record carries the version's own driver, quickstart, expected output and list of Pythons, so the PyPI
smoke of a version runs what that version's TestPyPI smoke ran, not what `main` holds on the day of the
promotion.

### The promotion

**Cadence.** Once a day, at 05:17 UTC (the cron entry `17 5 * * *`; off the hour, when GitHub's scheduled
runs queue least), and on a manual run on `main` (Actions > pypi > Run workflow). An index takes a file name
once, ever, and a PyPI project holds 10 GiB unless its limit is raised (PyPI's documented default), so the
schedule gives PyPI at most one version a day, the newest that passed, while TestPyPI gets one per code
merge. A manual run is a promotion like the daily one (it starts no build and takes no input), so a day with
a manual run can promote twice, when a new version passed in between.

**What it does.** `promote` restores the newest record and runs `pypi_smoke promote --record built.txt --out
<dist>`, which:

1. reads the record: one line, `<file name> <sha256> <size>`, the file name parsed as a wheel's
   (`<name>-<version>-<tag>.whl`);
2. reads TestPyPI's project JSON (`https://test.pypi.org/pypi/komira/json`): the record's version must list
   the record's file with the record's sha256 and size; every newer version that lists a file of the same tag
   (the same platform) has no record, and is named and skipped (`skipped=` output, the `not promoted` notice).
   Versions compare as dot-separated numbers (`0.1.10` is newer than `0.1.9`); a version that is not is left
   out, with a log line;
3. reads PyPI's project JSON: if PyPI's newest version of the same tag is newer than the record's, it refuses
   (a run of an older commit passed after a newer one) and nothing is promoted; equal is fine (the state
   `same` below), and so is no project yet;
4. downloads the file from the URL TestPyPI lists, which must be on `test-files.pythonhosted.org`, and refuses
   it unless its sha256 and size are the record's and it is the wheel the record names;
5. writes it alone into the dist directory and appends `version`, `filename` and `skipped` to the job's
   outputs.

Then `pypi` asks PyPI's state for that file and uploads it for `absent`, and `pypi-smoke` verifies that PyPI
serves those bytes and installs it on every Python of the record. So the bytes on PyPI are the bytes TestPyPI
served and the build recorded: the promotion never rebuilds, and a file TestPyPI changed, or a download cut
short, is refused before any upload.

Each promotion ends in one of these ways, and `pypi_workflow_run.zig` (in `//:pypi_workflow_cases`) plays
each from the workflow's text and holds what the run prints, what it uploads and that it is green or red:

| what TestPyPI and PyPI hold | the run |
|---|---|
| a newest record not on PyPI | PyPI `absent`: uploaded, the PyPI smoke passes; green |
| a newest record not on PyPI, and a newer TestPyPI version with no record | the same, with the notice `not promoted: komira <newer> ...` naming the skipped version; green |
| a newest record already on PyPI (a day with no new version that passed) | PyPI `same`: nothing uploaded, the PyPI smoke runs; green with `already published` (and `not promoted` when a newer version did not pass: the day publishes nothing and says why) |
| no record at all, or `promote` refused (a file TestPyPI changed, a record older than PyPI's newest) | nothing uploaded; red, `the promote job did not succeed`, its log saying why |
| PyPI holds the version's file with other bytes | nothing uploaded, no PyPI smoke; red |
| the upload or the PyPI smoke fails | red, naming the job |

**What a day costs.** The promotion builds nothing: it is the cache restore, two JSON requests and a
download per platform, the upload and the PyPI smoke jobs on hosted runners, minutes in all (inferred from
the jobs it runs; not yet measured). The farm work moved to the push run: one wheel build per code merge,
less when merges land faster than a run (above), with `farm-qos: batch` (a header the farm does not read
today) and no run token, so in the farm's default class. The first release (komira 0.1.1512, a manual run) took 60 minutes from start to the verdict, 56 of
them in `build` (measured from the run's job times); a push run builds the same targets, so expect the same
order until its build hits the cache (inferred).

**Stopping it.** Either disable the workflow (Actions > pypi > the `...` menu > Disable workflow; enable it
again the same way), which stops the push runs, the daily and the manual runs without a commit, or delete the
`schedule:` entry in a pull request, which leaves the push runs and the manual run (`//:pypi_workflow_cases`
then needs the same edit: it holds exactly one schedule). Both wheels' promotions are in this one workflow, so
disabling it stops both. GitHub also disables a scheduled workflow of a
public repository after 60 days with no activity in the repository; enabling it again is the same click.
Required reviewers on the environment `pypi` (owner step 1 below) hold each promotion before its PyPI upload
until someone approves it, which turns the daily release into a watched one; required reviewers on
`testpypi` would hold every push run.

### Storage on the indexes

An index holds a project to a size limit, 10 GiB (`10 * 1024^3` bytes, the indexes' documented default) unless the index raised it, and takes
a file name once, ever: a file can be deleted only by a project owner, in the index's web page, and its name
can never be uploaded again. TestPyPI gets one wheel per platform for every code merge, so it fills first.

Each run prints the size on both indexes in its job summary: `testpypi` (a push run) and `promote` (a
promotion) run `pypi_smoke storage --index <testpypi|pypi> --project komira --limit-gib 10 --over-percent 80`,
once per index and before the state and the upload (so the numbers are there when an upload is refused for
its size). Each sums the `size` of every file of every release in the index's project JSON, and appends a
line such as `- komira on TestPyPI: 3.21 GiB (3446145024 bytes) in 41 files of 37 versions, 32.1% of the 10
GiB limit` to the summary; above 80 percent the line ends `: **over 80%**`, the step prints an `::error` line
and its output `over` is `true`. The step itself succeeds (the upload still runs: the index is not full yet),
and the verdict job ends the run red with `an index holds over 80 percent of the size limit of komira (the
summary of the job ... says which): prune old versions on TestPyPI or ask for a higher limit, docs/ci.md,
Storage on the indexes`. A project the index does not know yet is 0 bytes.

**What to do when it is red.** Whoever watches the release (the maintainer on duty) does one of:

1. **Prune TestPyPI.** A TestPyPI owner of the project deletes old versions in the web page (test.pypi.org >
   Your projects > komira > Manage > Releases > the version > Options > Delete). Delete only versions older
   than the newest version on PyPI: they can never be promoted (the promotion takes the newest record, and
   refuses one older than PyPI's newest), and deleting them changes nothing PyPI serves. Start from the oldest.
   The next run's summary shows the new total.
2. **Ask for a higher limit.** When pruning is not enough (PyPI over 80 percent, where releases are never
   deleted, or TestPyPI full of versions still newer than PyPI's), a higher limit is requested on the indexes'
   public support tracker, [github.com/pypi/support](https://github.com/pypi/support) (the project limit
   request form; it names the project and the index). The request speaks for the project, so it is made by
   the project's owner, or with the owner's go, never by an automation. When the index raises the limit, the
   `--limit-gib` of the storage steps in `pypi.yml` (and in `//:pypi_workflow_cases`) is changed in a pull
   request to the new limit.

### The driver

Every step that does more than start a program is `//python/smoke:pypi_smoke`, a Zig program built by the
push run's `build` and carried to the later jobs as an artifact (and to the promotion in the record), so no
workflow step holds shell logic. It takes flags only. `--index` is `testpypi` (TestPyPI) or `pypi` (PyPI), and
for `install` also `dist` (the dist directory itself, with no index); any other value is a usage error. The
exit status is 0 for success, 1 for a refusal or a failure (the last line printed is `pypi_smoke: FAILED:
<why>`, and an `::error` line for the log) and 2 for a usage error.

| subcommand | flags | what it does |
|---|---|---|
| `dist` | `--wheel <file.whl> --out <dir> --record <file> --github-output <file>` | reads the wheel: exactly one `*.dist-info` directory holding `METADATA` and `WHEEL`, one `Name` and one `Version` in `METADATA`, one `Tag` in `WHEEL`. The file name is `<name>-<version>-<tag>.whl` with the name normalized (each run of `-`, `_` or `.` becomes `_`, lowercase), and the dist-info directory must agree. Writes the same bytes under that name into `--out` (which must not exist or be empty), writes `--record` (one line, `<file name> <sha256> <size>`), and appends `version`, `filename` and `sha256` to the GitHub output file. |
| `state` | `--index <testpypi\|pypi> --dist <dir> --github-output <file>` | `--dist` holds exactly one wheel and nothing else. One request for the version's JSON on the index, no retry. Appends `state=absent`, `same` or `differs` (below). Any other answer than a 404 or a 200 with the expected shape fails. |
| `present` | `--index <testpypi\|pypi> --name-file <file> --github-output <file>` | reads the one-line file name (`komira-<version>-<tag>.whl`) from `--name-file`, asks the index's JSON for that release (as `state` does) and appends `present=true` (the release lists a file of exactly that name) or `present=false`. It needs no wheel, so it runs before anything is built. An index error is a refusal and appends nothing. |
| `verify` | `--index <testpypi\|pypi> --dist <dir> [--attempts <1..20>] [--delay <0..300>]` | asks the index for the file it serves and compares it with the built one (below). A refused attempt is tried again up to `--attempts` times (default 5), `--delay` seconds apart (default 30), because an index can lag an upload. |
| `install` | `--index <testpypi\|pypi\|dist> --dist <dir> --python <exe> --example <quickstart.py> --expect <quickstart.expected> --abi-table <komira.tsv> --work <dir> [--attempts <n>] [--delay <s>]` | installs the published wheel into an empty environment and runs the example (below); with `--index dist`, the wheel of `--dist` itself ([the user test](#the-user-test-of-the-wheel-file)). `--attempts` and `--delay` as for `verify`, for the install of `komira` only; refused with `--index dist`, which installs once. |
| `matrix` | `--pythons <list> --platform <name> --github-output <file>` | reads the list of supported Pythons ([above](#the-user-test-of-the-wheel-file)) and appends `matrix=<JSON>`, the `include` list of a job matrix with the platform, the Python and the hosted runner of every entry. A malformed list is a refusal and appends nothing. |
| `storage` | `--index <testpypi\|pypi> --project <name> --limit-gib <1..1000> --over-percent <1..100> --summary <file> --github-output <file>` | one request for the project's JSON; sums the size of every file of every release; appends the summary line and `over=true\|false` and `bytes=<total>` ([above](#storage-on-the-indexes)). Over the threshold is an `::error` line, not a failure. A 404 is 0 bytes; any other answer that is not a project's JSON with sizes is a refusal and appends nothing. |
| `promote` | `--record <file> --out <dir> --github-output <file>` | [the promotion](#the-promotion)'s choice and download: the record's file from TestPyPI, held to the record; newer TestPyPI versions of the same tag named as skipped; refused when PyPI's newest is newer. Any refusal appends nothing and writes nothing into `--out`. |

The driver's cases (`//python/smoke:*_unit`, one test target per scenario) use a fake index and a fake runner
and make no network request; the live indexes are reached only by a run of this workflow.

**The three index states.** `state` asks the index about the one file of the dist directory,
`komira-0.1.<N>-py3-none-manylinux_2_35_x86_64.whl` (or `...-py3-none-macosx_11_0_arm64.whl` in the macOS chain):

- `absent`: the index has no such file (the version may exist with another file, another platform's wheel).
  The job uploads it, by trusted publishing, with the publish action's defaults (`skip-existing` off,
  attestations on). `testpypi` sets the action's `repository-url` to TestPyPI's upload endpoint; `pypi` sets
  none, the action's default being PyPI.
- `same`: the index has the file with the same sha256. Nothing is uploaded and the smoke runs: a re-run, a push
  that changed only what the stamp ignores, or (on PyPI) a day whose newest record is published already.
- `differs`: the index has the file with another sha256. Nothing is uploaded and the smoke does not run. On
  TestPyPI it is a push that changed only what the stamp ignores and changed the wheel's bytes
  ([below](#the-version-and-documentation-only-commits)): green with a notice. On PyPI it cannot come from the
  promotion, which sends TestPyPI's own bytes, so it is an error: red, and the PyPI owner looks at the release.

**What the smoke proves.** Two checks per index, on a runner that is not the farm, after the upload:

1. `verify`: the file the index serves is the file that was built. The index's JSON for the version names the
   file with its sha256, its size and its URL. The sha256 and size must be the built wheel's, the URL must
   be on the index's file host (`test-files.pythonhosted.org` or `files.pythonhosted.org`), and the bytes
   that URL serves are downloaded and hashed again, so a wheel changed after the index recorded it fails.
   Then the `METADATA` of the served bytes and of the built wheel are compared on `Name`, `Version`,
   `Requires-Python` and the full ordered list of `Requires-Dist`, and `Name` and `Version` must agree with
   the file name. Every difference of an attempt is listed, not only the first.
2. `install`: a user's install works, on each supported Python, one job each. `actions/setup-python` gives that
   CPython at the exact version [python/pythons.bzl](../python/pythons.bzl) names and `pypi_smoke` makes an empty
   virtual environment with it. For TestPyPI, the wheel's `Requires-Dist` requirements are installed first from
   the real PyPI (`--only-binary=:all:`), then `komira==<version>` with `--no-deps` from TestPyPI alone, so
   nothing but `komira` comes from TestPyPI. For PyPI, `komira==<version>` is one install from PyPI. Every pip
   runs `--isolated`, without a cache. Then `pip check` must pass, `pip show komira` must report the version,
   `pip freeze` must list `komira==<version>` once and otherwise only the distributions the wheel's
   `Requires-Dist` names, at any version (pyarrow and protobuf; the wheel carries the Mojo runtime, so no `mojo-compiler`
   and no other distribution is installed), no package named `modular` may be importable, and
   the quickstart runs with `python -I` in a directory holding only the example (it writes its own Parquet
   file there, so no data file is passed): it must exit 0 and print what `python/examples/quickstart.expected`
   says, compared exactly, with `<version>` replaced by the version, `<abi_version>` by the ABI version of the
   `--abi-table` file (`src/so/abi/komira.tsv`: `major * 1000 + minor`, so `1.17` is 1017) and `<cwd>` by the real
   path (symlinks resolved) of that directory, which the missing-file message names. A failed step names the command, its exit
   status and the last lines of its stderr.

The user test of the wheel file is the first gate: `testpypi` `needs` `wheel-user-test`, so a wheel that does
not install and run from its own file is uploaded nowhere. The TestPyPI smoke is the release gate: only a
version whose TestPyPI smoke passed on every Python gets a record, and only a record is promoted to PyPI.

The quickstart is [`python/examples/quickstart.py`](../python/examples/README.md). Today it asserts the
version and the engine's C ABI version; that it writes a small Parquet file with pyarrow, registers it and runs an
aggregate and a GROUP BY with an aggregate and an ORDER BY; that the answers read as rows, as a pyarrow Table with
its schema, with `to_reader()` and through the Arrow PyCapsule interface; that a missing file and a SQL syntax
error raise `KomiraError` with messages naming the file's absolute path and the line and column; and that the
session closes. The README's block under "What works"
is the same text, and the README's output block is `quickstart.expected`, both held byte for byte by
`//python/smoke:readme_shows_quickstart`. The pull request check runs the same quickstart against the installed
wheel on the farm, `//python:wheel_install_test` (`python/tests/test_installed.py`), which compares its stdout with
`quickstart.expected` and uploads nothing. The install page,
[docs/install.md](install.md), shows the same program and what it prints, `quickstart.expected` with the
newest release `python/CHANGELOG.md` keeps ([python/CHANGELOG.md](../python/CHANGELOG.md)) and the ABI version put in, held by
`//python/smoke:install_page_shows_quickstart`.

**What the macOS smokes prove.** The same two checks, `verify` and `install`, on the macOS wheel: on the
GitHub-hosted runner `macos-15` (Apple silicon, free for public repositories), once per supported CPython from
`actions/setup-python` (3.11.9 and 3.12.10 for 3.11 and 3.12: their newer patch releases have no macOS build there), the macOS driver (`//python/smoke:pypi_smoke_macos_arm64`, cross-compiled on the farm for
`aarch64-macos`) checks that the index serves the bytes that were built and that `pip install komira==<version>` into an
empty environment gives a package that imports, reports the version and the ABI version, and runs the quickstart (the same program and expected output, with `<cwd>`
substituted, and no data file).
The wheel is self-contained: `komira/_lib/libkomira.dylib`, the UDF runtime `komira/_lib/libkomira_udf_python.dylib`
beside it and, in `komira/_lib/lib/`, the Mojo runtime libraries (`libAsyncRTRuntimeGlobals.so`,
`libKGENCompilerRTShared.dylib`, `libLLVMSupport.dylib`, `libMSupportGlobals.dylib`); it depends on no package of Modular's.

**What ran where.** The build, the stamp, the wheel's own install test
(`//python:wheel_install_test`, which installs the wheel into an empty environment and loads `libkomira`) and the
tests that load libkomira (the targets `//release/libkomira_tests.bxl:labels` lists) run on the
farm, in the push run's `build`, before any upload, on the same bytes that are uploaded. The macOS wheel's build, its install test
(`//python:wheel_install_test_macos_arm64`) and the tests that load libkomira, over the darwin-arm64 library, run on the
farm's Macs, in `build-macos-arm64` of `pypi.yml`, before its upload. The user test of the wheel
file, `storage`, `state`, the uploads, `promote`, `verify` and `install` run on GitHub-hosted runners, in the later jobs. The index checks and the install from an index
run on a runner only, because a farm action has no network.

**What it does not prove.** It does not run a query (none exists yet). It tests two wheels, linux x86_64 and macOS
arm64, the four supported CPython minors at one patch release each, and one install route (`pip`), and the macOS wheel only on the macOS version of the hosted
runner, not on the oldest macOS it claims (11.0). Wheels for arm64 Linux and for other platforms come later,
each with its own smoke.

### Owner steps before the first run

Steps 1 and 2 were done once, in GitHub and on the indexes, outside this repository, and need no change for
the push trigger (a publisher names the workflow file and the environment, not the event) or for the macOS
wheel, whose uploads are in the same file:

1. In the repository's Settings > Environments, create `testpypi` and `pypi`, each restricted to the
   branch `main` (deployment branches: selected branches, `main` only). Required reviewers on `pypi` are
   optional: they hold each promotion before the PyPI upload. The environment `build` already exists.
2. On test.pypi.org and on pypi.org, add a pending trusted publisher (Your account > Publishing): project
   `komira`, owner `komira-ai`, repository `komira`, workflow `pypi.yml`, environment `testpypi` on
   TestPyPI and `pypi` on PyPI.
   The one publisher per index covers the uploads of both wheels
   ([why](#trusted-publishing-of-the-macos-file)). A publisher naming another workflow file matches no upload;
   the index owner may remove it.

### Yanking a bad release

A release is never deleted from PyPI, by the workflow or by hand: an index does not let a file name be uploaded
again, even after its file is deleted, so a deleted release leaves a version that can never be fixed in place. A
bad release is yanked by the PyPI project's owner: in the project's release settings on pypi.org, on the version,
Yank, with a reason. A yanked version stays installable by `==` and is skipped by a plain `pip install komira`.
The next version is the next code commit whose TestPyPI smoke passes, promoted the next day. Yanking does not
remove the file, so a promotion whose newest record is the yanked version still finds it (`same`) and uploads
nothing; to stop releases while a fix is made, disable the workflow ([above](#the-promotion)).

### The version and documentation-only commits

The version is `0.1.<N>`, with `<N>` from `release_json stamp`, which does not count commits that touch only
documentation (`docs`, `*.md`, `.github`). A push of `docs/**` and `*.md` alone starts no run (the push
filter). A push that changes `.github` alone starts a run that builds the version of the last code commit:
when its bytes are the ones on TestPyPI (`same`), nothing is uploaded, the smoke runs and the run is green with
`already on TestPyPI`; when they differ (`differs`: the wheel's `METADATA` holds the package's description,
`python/README.md` and the assembled changelog, and a README edit, or a file of `python/changelog.d/`, that landed with no code since the version was uploaded changes it),
nothing is uploaded, the smoke does not run, and the run is green with a notice that says the version's bytes
differ. The fix reaches the index with the next commit that changes code, which has the next version.

## The macOS arm64 wheel in pypi.yml

Nine jobs of [`.github/workflows/pypi.yml`](../.github/workflows/pypi.yml), after the Linux jobs of each half,
publish the macOS arm64 `komira` wheel, `komira-0.1.<N>-py3-none-macosx_11_0_arm64.whl`, the same name and
version as the Linux file of the same commit. They run on the file's triggers (a push to `main` that changes
more than documentation, the daily cron, a manual run) and in its two halves, told apart by `github.event_name`:
the push half builds the wheel on the farm's Macs when TestPyPI lacks it, uploads it to TestPyPI, smokes it on a
hosted macOS runner and saves its record; the promotion takes the newest macOS record and publishes that file to
PyPI. The jobs' names say which chain a failure is in, and the two chains are independent
(next paragraphs). Nothing of the macOS chain is skipped or
softened: its build, its uploads, its smokes and its verdict jobs are the ones this section lists.

| job | half | environment | permissions | what it does |
|---|---|---|---|---|
| `build-macos-arm64` | push | `build` | `contents: read`, `id-token: write` (the tailnet only) | on an ubuntu runner that only asks the farm, whose Macs are the workers (`farm-connect` with the macOS worker set and hosts, `farm-qos: batch`): takes the stamp, builds the Linux driver and `//python:supported_pythons[macos-arm64]` and runs `pypi_smoke matrix --platform macos-arm64` (its output `matrix`), builds `//python:komira_wheel_macos_arm64[file_name]` (the wheel's file name, written at analysis) and asks TestPyPI whether it lists that file (`pypi_smoke present`). Only if it does not, it builds `//python:komira_wheel_macos_arm64[release]`, `//python:wheel_install_test_macos_arm64` and the wheel read back (`//python:wheel_libs_macos_arm64` and `//python:wheel_same_macos_arm64`, one step) for `--target-platforms komira//tools/build/platforms:darwin-arm64`; lists the targets whose tests load libkomira for that platform (the step `list the tests that load libkomira`: `./buck2 bxl --target-platforms komira//tools/build/platforms:darwin-arm64 //release/libkomira_tests.bxl:labels`) and runs them on the Macs, over the darwin-arm64 library (the step `the tests that load libkomira on the macOS workers`: `buck2 test --target-platforms komira//tools/build/platforms:darwin-arm64 --build-default-info @<that file>`); builds `//python/smoke:pypi_smoke_macos_arm64` for the same platform, runs `pypi_smoke dist` with its record, copies the quickstart files, and keeps `pypi-<version>-macos-arm64-dist` and `pypi-<version>-macos-arm64-smoke` (both drivers, the quickstart files, `pythons.json`, `built.txt`). A failing test that loads libkomira stops the job before the dist directory is made or kept, and `testpypi-macos-arm64`, the upload, needs this job. Its output `version` is empty when nothing was built. No upload step. |
| `testpypi-macos-arm64`, `testpypi-smoke-macos-arm64`, `testpypi-passed-macos-arm64`, `result-testpypi-macos-arm64` | push | as their twins in `pypi.yml` | as their twins in `pypi.yml` | the same as `pypi.yml`'s `testpypi`, `testpypi-smoke`, `testpypi-passed` and `result-testpypi` on the macOS dist, when the build made a wheel: the upload with the Linux driver (no storage steps), the smoke on the hosted runner `macos-15` (Apple silicon) with the macOS driver, the record under `pypi-passed-macos-arm64-<version>`, the verdict. |
| `promote-macos-arm64`, `pypi-macos-arm64`, `pypi-smoke-macos-arm64`, `result-pypi-macos-arm64` | promotion | as their twins in `pypi.yml` | as their twins in `pypi.yml` | the same as `pypi.yml`'s promotion from the newest macOS record (the prefix `pypi-passed-macos-arm64-`), with the Linux driver on ubuntu and the macOS driver on `macos-15`; no storage steps. |

Both chains are in the concurrency groups of `pypi.yml`, `pypi-testpypi` for a push run and `pypi-promote`
for a promotion, each with `cancel-in-progress: false`. `//:pypi_workflow_cases` holds the file: the contract
files (`pypi_workflow_contract.zig` for the Linux jobs and the triggers, `pypi_macos_jobs_contract.zig` for the
macOS jobs) pin the triggers, the groups, the nineteen jobs in order with each one's `if:`, runner, `needs`,
environment and permissions, and each job's outputs and steps after the build; the plays
(`pypi_workflow_run.zig`, `pypi_macos_jobs_run.zig`) run the file for each event and answer and look at it one
chain at a time: for every pair of a Linux and a macOS outcome of a push or a promotion, a chain's verdict is
green exactly when that chain passed, and the run is green only when both chains are.

**The macOS wheel's chain is independent of the Linux one.** The two chains share a file, not a dependency: a
job needs only jobs of its own chain, no job of either reads the other's results, artifacts or record, and
each chain's verdict job names its own failures (the annotation title is `pypi` for the Linux chain and
`pypi-macos-arm64` for the macOS chain). A red macOS chain never holds the Linux wheel, and a red Linux chain
never holds the macOS wheel; the run is red when either is, so a red macOS chain makes the `pypi` run red.
Both chains of a push build
the same commit (each build job runs the same stamp step), so they carry the same stamp and the same version; the Linux file is
`komira-0.1.<N>-py3-none-manylinux_2_35_x86_64.whl` and the macOS file
`komira-0.1.<N>-py3-none-macosx_11_0_arm64.whl` (the platform `darwin-arm64`, whose floor is macOS 11.0), two
files of one release. Each chain has its own artifacts and its own record, so each promotes the newest
version of its own that passed ([what a Mac user gets](#what-a-mac-user-gets)). A Mac build is the scarce
resource, so it is asked for only when needed: `build-macos-arm64` builds the file name first (no compile)
and runs `pypi_smoke present` against TestPyPI, and every Mac build after that step, and every step after it
but the one that stops buck2, carries `if: steps.testpypi_file.outputs.present != 'true'`: a re-run, or a
push that changed only what the stamp ignores, builds nothing on the Macs. `//:release_macos_cases` holds
the order, the exact gate on each Mac build, that the file-name build alone is ungated, that it lists the tests that load libkomira
from the build graph and runs them on the macOS workers before it makes the dist directory, that
`build-macos-arm64` runs on the ubuntu runner with the macOS worker set, hosts and the `tls` literal, that the
macOS smoke jobs run the macOS driver, that each macOS job is in its half.

**What the macOS wheel holds, read back.** Before anything is uploaded, the build holds the wheel to what a
Mac loads (python/BUCK, "The macOS wheel, read back"). The wheel rule refuses, on every member
(`tools/build/package/native_policy/policy.zig`, `codesign.zig`): an ELF file (a Linux library), a Mach-O file for a
CPU other than arm64 or a universal one, a minimum macOS (LC_BUILD_VERSION) above the tag's `macosx_11_0`,
an install name that is not `@rpath/<file>`, a run path that is not `@loader_path`-relative, a load that is
neither a member nor under `/usr/lib` or `/System/Library`, and a code signature that is missing or whose
CodeDirectory hashes do not match the file (macOS on arm64 maps no unsigned code). The step `the macOS
wheel read back` builds two checks of the finished file: `//python:wheel_libs_macos_arm64` walks the
loads from `komira/_lib/libkomira.dylib` and from the UDF runtime libkomira opens by path
(`komira/_lib/libkomira_udf_python.dylib`) as dyld does, through each library's own LC_RPATH, so every
`@rpath` and `@loader_path` load is a member of the wheel and every Mach-O member is loaded (nothing
points at a build path, a home directory, Homebrew or conda), and the Mojo runtime libraries carry the
darwin toolchain's bytes; `//python:wheel_same_macos_arm64` holds it to the Linux wheel of the same stamp:
the same Python files, METADATA (so the same Requires-Python and classifiers) and licence files byte for
byte, WHEEL differing only in its Tag's platform part (both `py3-none`), and the files only one wheel has
are its native libraries: `libkomira.dylib`, `libkomira_udf_python.dylib` and the runtime libraries on macOS;
`libkomira.so`, `libkomira_udf_python.so` and the runtime `.so` files on Linux (the native owners are linked into `libkomira.so`).

**What the macOS wheel takes from the host, before the merge.** The libraries libkomira opens at run time
with `dlopen` are in neither wheel. `//tools/build/package/libkomira:dist_opens`, a Linux target of the pull
request's check, refuses at analysis a Mojo closure of libkomira that opens a library the hosts of a
platform of the native directory do not provide (`HOST_LIBS` of `tools/build/package/system_libs.bzl`; macOS
provides libz, libbz2 and liblzma). The `dlopen` declarations are the same for every platform, so the
macOS row is judged on Linux, and a change to one of them selects the check through libkomira's closure.
The macOS install test itself stays in this workflow, never in a pull request (B9).


### Which run to look at

There is one run of `pypi` per push and one per promotion; the job names say which chain a failure is in, and
the verdict jobs annotate it under the title `pypi` (Linux) or `pypi-macos-arm64` (macOS).

| to know | look at |
|---|---|
| whether a merge's Linux wheel was built, passed its user test, reached TestPyPI and installs from there | the `pypi` run of that push; its verdict is the job `result-testpypi` |
| whether the same merge's macOS wheel did | the same run; its verdict is `result-testpypi-macos-arm64` |
| what reached PyPI today, and why a newer version did not | the scheduled `pypi` run: `result-pypi` for Linux, `result-pypi-macos-arm64` for macOS; each names the versions it skipped |
| how full the indexes are | the job summary of `testpypi` in a `pypi` push run, or of `promote` in a `pypi` promotion |
| whether `main` is red | the `main red` issue: [`main_red.yml`](#main_redyml-the-main-red-alert) reads the push runs of `release` and `pypi` (not of `release-macos`), so a red macOS chain, which makes the `pypi` run red, opens or keeps it |

Until the farm's macOS workers run build actions, every push run of `pypi` is red at `build-macos-arm64`
(`the macOS build job did not succeed`) and every promotion is red at `promote-macos-arm64` (no macOS record
exists, `fail-on-cache-miss`): that is the macOS chain reporting, and it says nothing about the Linux wheel,
whose jobs and verdict are green or red on their own.

### Trusted publishing of the macOS file

An index's trusted publisher names the repository, the workflow file and the environment; an upload from any
other file is refused by the index. The macOS uploads (`testpypi-macos-arm64` and `pypi-macos-arm64`) are in
`pypi.yml`, as the Linux uploads are, so the one publisher each index has for `pypi.yml` (environment
`testpypi` on TestPyPI, `pypi` on PyPI) covers both wheels, and nothing needs adding on either index.

A publisher that names any other workflow file of this repository matches no upload; the index owner may
remove one, and nothing breaks if it stays.

### What a Mac user gets

PyPI holds, for each version, the files promoted for it, and each platform is promoted on its own (the
newest version whose TestPyPI smoke passed for that platform; `pypi_smoke promote` compares PyPI's newest
version of the same wheel tag only, so a newer Linux file never blocks an older macOS one). pip on a Mac with
Apple silicon and macOS 11 or newer takes, of each version, only a file whose tag fits it
(`macosx_11_0_arm64`), and no source distribution is published, so:

- a version that has only the Linux file does not exist for pip on a Mac: `pip install komira` installs the
  newest version that has a macOS file, `pip install --upgrade komira` stays there, and
  `pip install komira==<that version>` fails with `No matching distribution found`;
- while no version had a macOS file (before 0.1.1623, the first with one), `pip install komira` on a Mac
  failed with `No matching distribution found for komira`; on an Intel Mac it always does;
- a lock file written on Linux (a pin, `uv lock`, Poetry) can name a version with no macOS file, and installing
  from it on a Mac then fails.

**Holding a version until both files passed is not done, and is not recommended now.** A hold (promote only
the newest version that passed on both platforms) would keep every version on PyPI installable on both, but
while the macOS build cannot run no version passes on macOS, so it would stop every PyPI release, Linux
included, for a gap outside the package; and a Mac user gains nothing from it, since pip already gives them
the newest version that has their file. Once macOS builds pass routinely, a hold costs at most a day's delay
and removes the lock-file failure, and is worth deciding then. The promotion rule is unchanged by the move
of the macOS wheel's jobs into `pypi.yml`.

## npm.yml: publishing the npm packages

[`.github/workflows/npm.yml`](../.github/workflows/npm.yml) builds, tests and publishes the npm packages of
[`node/`](../node/README.md) ([the design, section 4](design/typescript_package.md#4-release)): the main
package `@komira-ai/komira` and its platform packages `@komira-ai/komira-linux-x64-gnu` and, built on the
farm's macOS workers, `@komira-ai/komira-darwin-arm64` ([below](#the-macos-package-in-npmyml)). It is written by
hand. It publishes while one committed file says so ([the gate](#the-publish-gate)); while it does not, every
run builds the packages and runs their install test, and the publish and every job after it are skipped. A
version is staged first, under the dist-tag `next`, and becomes `latest` only after the TypeScript task
examples passed against it as npmjs.com serves it, on Linux and on a farm Mac
([Staged, then latest](#staged-then-latest)).

It runs on a push to `main` that changes more than documentation (`paths-ignore`: `docs/**`, `**.md`, the
list of `release.yml` and `pypi.yml`), and on nothing else: no pull request, no schedule, no manual run. The
version is `0.1.<N>`, the wheel's (`<N>` the build number of `release_json stamp`), so the npm packages and
the wheel of one commit carry one version. Every run is in the concurrency group `npm-main` with
`cancel-in-progress: false`: a running run is never cancelled, and of the waiting runs only the newest is
kept, so two runs never publish at once.

| job | environment | permissions | what it does |
|---|---|---|---|
| `build` | `build` | `contents: read`, `id-token: write` (the tailnet only) | on the farm ([farm-connect](#how-it-reaches-the-farm), `farm-qos: batch`): builds `//release/ci:release_json` and takes the stamp, builds `//release/ci:npm_smoke` and the pinned `//third_party/node:node` and `//third_party/node:npm` (npm 11.21.3), reads the gate (`npm_smoke gate`, its output `publish`), builds `//release:npm_packages` with the three stamp flags and release.yml's three release values ([why](#stamped-builds-of-releasebuck)) and holds the directory to its record (`npm_smoke verify`, its output `version`). Keeps `npm-set-<sha>` (the tarballs and `npm_set.json`) and `npm-tools-<sha>` (`npm_smoke`, Node.js, npm) for 14 days. No publish step. |
| `test` | `build` | `contents: read`, `id-token: write` (the tailnet only) | on the farm: downloads the two artifacts, builds `//release:npm_packages[npm_set.json]` again with the build job's stamp and the release values, and runs `npm_smoke verify --built`: the kept directory is its record, and the record is the one this stamp builds, so the tarballs the install test installs (built from the same stamp, reproducible) are the kept ones. Then lists the targets whose tests load libkomira (the step `list the tests that load libkomira`: `./buck2 bxl //release/libkomira_tests.bxl:labels`, written to a file) and runs them (the step `the tests that load libkomira`: `buck2 test --build-default-info @<that file>`), unstamped, since no action of libkomira reads the stamp, so they load the library the packages carry. Then builds `//node:install_test` with the same stamp: npm installs the tarballs into an empty project and the package's tests import it by its name, on Node.js 22, 24 and 26. Then `//node/docs/tasks:install_from_registry` with the same stamp: the same tarballs served by a loopback registry, `npm install @komira-ai/komira` in an empty folder, and every TypeScript task example run there and held to its expected output. A failing step, a test that loads libkomira among them, fails the job, and `publish` needs this job to pass, so nothing is published. No npm identity. |
| `build-macos-arm64` | `build` | `contents: read`, `id-token: write` (the tailnet only) | on the farm with its macOS workers, beside `test`, with the build job's stamp ([below](#the-macos-package-in-npmyml)): builds `//node:install_test_macos_arm64` and `//node/docs/tasks:install_from_registry_macos_arm64` for darwin-arm64, lists the targets whose tests load libkomira for that platform (the step `list the tests that load libkomira`: `./buck2 bxl --target-platforms komira//tools/build/platforms:darwin-arm64 //release/libkomira_tests.bxl:labels`) and runs them on the macOS workers, over the darwin-arm64 library (the step `the tests that load libkomira, on the farm's macOS workers`: `buck2 test --target-platforms komira//tools/build/platforms:darwin-arm64 --build-default-info @<that file>`), then builds `//release:npm_packages_macos_arm64` (with the release values as well), holds the directory to its record (`npm_smoke verify`), and keeps it as `npm-set-macos-arm64-<sha>` for 14 days. The set is uploaded only after every step before the upload passed, so a failing step, a test that loads libkomira among them, keeps no set, and `publish`, which waits for this job but does not need it to pass, then takes the set without the macOS package. No npm identity. |
| `publish` | `npm` | `contents: read`, `id-token: write` (trusted publishing) | only when `build`'s output `publish` is `true`, after `build` and `test` passed and `build-macos-arm64` ended, whatever its result (a cancelled run publishes nothing); no checkout, no farm, no build, no token. Downloads the set with the macOS package (`npm-set-macos-arm64-<sha>`) when `build-macos-arm64` succeeded and the set without it (`npm-set-<sha>`) otherwise, and the tools, and runs `npm_smoke publish`: holds the directory to `npm_set.json` again, then, for each platform package and last the main package (which names them in its `optionalDependencies`), asks the registry for that version and runs `npm publish <file> --access public --tag next` when it is absent. |
| `smoke` | none | none | only when `publish` ran and succeeded, with the set `publish` took (its output `set`); no checkout, no identity. Runs `npm_smoke smoke`: waits until the registry serves every package of the set at the set's version and its tarball (`npm view <name>@<version> version`, then, once that names the version, `npm pack <name>@<version> --dry-run`, which downloads the tarball with an npm cache of its own and writes nothing; asked every 30 seconds for at most 10 minutes, since npmjs.com serves a version some minutes after its publish and can list it minutes before its tarball answers, when an install would skip the platform package; a package not served by then fails the job, naming it and npm's last answer), then installs `@komira-ai/komira` at exactly that version from the registry into an empty project (`npm install --ignore-scripts --engine-strict --prefer-online`, tried up to five times, 30 seconds apart), holds the `integrity` npm recorded in `package-lock.json` for each package to `npm_set.json`, and, with no step between, scans a one-row CSV file through the installed package, which must print the set's version, `n` and `1`. The one job whose test reaches the network, and it reaches only the npm registry. |
| `staged-test` | `build` | `contents: read`, `id-token: write` (the tailnet only) | only when `publish` ran and succeeded, with the set `publish` took. On the runner, `npm_smoke fetch` waits, as `smoke` does, until the registry serves every package of the set at its version and its tarball, then downloads every package of it at its version from the registry by name into `node/docs/tasks/npmjs/` of the checkout, each held to `npm_set.json`; then, on the farm, `//node/docs/tasks:install_from_npmjs`: those bytes served by a loopback registry, `npm install @komira-ai/komira` in an empty folder, and every TypeScript task example run there and held to its expected output ([below](#staged-then-latest)). No npm identity. |
| `staged-test-macos-arm64` | `build` | `contents: read`, `id-token: write` (the tailnet only) | the same on the farm's macOS workers (`//node/docs/tasks:install_from_npmjs_macos_arm64`, for darwin-arm64), only when `build-macos-arm64` succeeded as well, so the set `publish` took names the macOS package. No npm identity. |
| `promote` | `npm` | `contents: read`, `id-token: write` (trusted publishing) | only when `smoke`, `staged-test` and `staged-test-macos-arm64` succeeded; no checkout, no farm, no build, no token. Runs `npm_smoke promote` on the set `publish` took: for each platform package and last the main package, the registry must hold the version with the set's integrity; a package whose `latest` names it already is not tagged again, one whose `latest` names a newer version stops the job, and otherwise `npm dist-tag add <name>@<version> latest`. |

**The set and its record.** `//release:npm_packages` ([release/npm_packages.bzl](../release/npm_packages.bzl))
is one directory: each package's tarball, under the name `npm pack` gives it, and `npm_set.json`, which
`npm_smoke set` writes from the tarballs as a build action: the main package's name, the version, and each
package's name, version, file, SHA-256 and the sha512 `integrity` npm reports, the platform packages first
and the main package last, the order they are published in. Stamped, it takes each package's `[release]`
tarball and refuses an unstamped one; a pull request builds it unstamped (`0.0.0`), which checks all but
the stamp. The main package names exactly the set's platform packages in its `optionalDependencies`:
`npm_smoke set` refuses the set otherwise (`--main-optional`, the names the main package's rule gives it),
so a main package never names a platform package that is not published with it. It is not a member of the
conda `//release:release_set` and not an entry of `release/artifacts.textproto`.
`//release:npm_packages_macos_arm64` is the same set with the macOS package and the main package that names
it ([below](#the-macos-package-in-npmyml)). [`release/npm_names.txt`](../release/npm_names.txt) lists the
two sets' names, and `//release:npm_names_cases` holds the list equal to them (the macOS set's names read
from the list `release/BUCK` declares it with, `//release:npm_macos_arm64_names`, since a pull request does
not build it).

**The tool.** [`//release/ci:npm_smoke`](../release/ci/npm_smoke/cli.zig) is one Zig program for every
step (`set`, `gate`, `verify`, `publish`, `smoke`, `fetch`, `promote`), built behind its cases
(`//release/ci/tests:test_npm_smoke`, with npm and node in memory), so each step of the workflow is one
command. It runs the pinned npm as `<node> <npm>/bin/npm-cli.js` with the public registry, the config files
of its own work directory, written empty, and a cache of its own, so no npmrc of a runner is read. Trusted
publishing needs npm 11.5.1 or later under Node.js 22.14 or later for a publish, and npm 11.21.0 or later for
`npm dist-tag`; the pins are npm 11.21.3 and Node.js 24.21.0.

### Stamped builds of release/BUCK

`release/BUCK` holds `//release:npm_packages` and also calls the macro `release_set`
([release_set.bzl](../release/release_set.bzl)), which fails the evaluation of the whole file, and so the
build of every target in it, when the build is stamped (`komira.package_stamp` set to anything but `0`) and
does not also pass `komira.release_revision`, `komira.release_run_id` and `komira.release_attempt`. So the
three stamped builds of `release/BUCK` in `npm.yml` (the set twice, and the macOS job's
`//release:npm_packages_macos_arm64`) pass the three values exactly as `release.yml`'s build of
`//release:release_set` does (`${{ github.sha }}`, `gh-${{ github.run_id }}`, `${{ github.run_attempt }}`);
the set reads none of them. A pull request builds everything unstamped, so its check never evaluates
`release/BUCK` this way. `//:release_stamp_cases`
([release_stamp_test.zig](../.github/workflows/release_stamp_test.zig) says what it holds), part of the pull
request's check, reads every workflow and local action instead: each command that sets
`komira.package_stamp` and names a target of `release` or of a package that holds a target depending on one
of `release` (the root package, `ci` and `tools/build/ci`; any target of them counts, which is stricter than
the failure), or a recursive pattern over one, must pass the three values, and a
new workflow is read the same way. It also holds `release_set.bzl` to read exactly those keys, so a fourth
value it starts to need turns the case red.

### The publish gate

[`release/npm_publish.txt`](../release/npm_publish.txt) holds one line, `publish: off` or `publish: on`.
`build` reads it (`npm_smoke gate`, the step `gate`) and hands it on as its output `publish`; `publish`,
`smoke`, `staged-test`, `staged-test-macos-arm64` and `promote` run only when it is `true`. The file says `publish: on`: the owner's go (the design's D4, ruled A)
was the pull request in which `sql` first worked from the installed package on Linux and on macOS, which
changed it from `publish: off`. A change of the file is under `release/`, so it needs the release
approver's review. `//release:npm_publish_gate_cases` refuses any other text, so a typo or a merge cannot
leave a gate the build job would fail on, or read as on. To stop publishing again, the same change back.

### Trusted publishing

npm's trusted publishing binds a package's publisher to the workflow file name and an environment, so
publishing has a file of its own, as PyPI's has, and only the jobs `publish` and `promote` run in the
environment `npm`. npm exchanges the OIDC token of `publish` for the publish (and generates the provenance
itself) and that of `promote` for `npm dist-tag add`: no `NPM_TOKEN` exists, and no secret is read. A
publisher allows `npm stage publish` always, `npm publish` and `npm dist-tag` only when its "Allowed actions"
say so; each package's publisher allows the two ([Owner steps](#owner-steps-before-the-first-publish)).
`build`, `test`, `build-macos-arm64`, `staged-test` and `staged-test-macos-arm64` hold `id-token: write`
for the farm connection alone, in the environment `build`, which npm does not trust. `smoke` holds no
permission.
`//:npm_workflow_cases` ([npm_workflow_test.zig](../.github/workflows/npm_workflow_test.zig) says what it
holds) pins the trigger, the top-level `permissions: {}`, the jobs and each one's condition, runner,
`needs`, environment and permissions, the gate, the set `publish` and `smoke` take, the macOS job's install
test and its TypeScript examples installed from a registry, then the tests that load libkomira (listed from
the build graph, then run), then its set and artifact, in that order with no step it may skip or pass over,
that the `test` job lists and runs the tests that load libkomira, with no step it may skip or pass over, and
runs the TypeScript examples installed from a registry from the build job's stamp, that only `publish` runs the
publish command and that neither `publish` nor `smoke` has a checkout, the farm or buck2, and that no line
names a token or a secret, that both staged tests download the set the publish took and build their target,
the macOS one for darwin-arm64, and that only `promote` runs the promotion, after the smoke and both staged
tests, with no checkout, farm or buck2; each defect written into the real file is refused.

### Staged, then latest

The owner's ask was a staging step for npm like the one `pypi.yml` has with TestPyPI: every TypeScript
example runs against the package as the public registry serves it, on Linux and on a Mac, before users get
that version.

**npm's mechanisms.** npm has [staged publishing](https://docs.npmjs.com/staged-publishing) (`npm stage
publish`, npm 11.15.0 or later): the tarball waits in a queue, and "the staged version and its contents are
not publicly available until a maintainer approves the staged package", with 2FA. A
[trusted publisher](https://docs.npmjs.com/trusted-publishers) always allows `npm stage publish`, but the
other stage commands (`list`, `view`, `approve`, `reject`) "require interactive authentication and cannot use
OIDC tokens". So a staged version can be neither installed by the examples nor released by this workflow; it
needs a person for every version, which a release from `main` does not have (rule B12). The same page lists
what OIDC can do: `npm publish`, `npm stage publish` and the dist-tag commands, each when the publisher's
allowed actions include it ("Allow npm dist-tag" is off by default, and `npm dist-tag` takes the OIDC token
from npm 11.21.0). That is the route `npm.yml` takes: the dist-tag `next` is the staging, and `latest` is
the release.

**What runs.**

1. `publish` publishes every package with `npm publish <file> --access public --tag next`: the version is on
   npmjs.com, installable by its exact version or `@next`, and `npm install @komira-ai/komira` still resolves
   the version `latest` names. The registry moves `latest` itself only for the first version of a package,
   and every package has the owner's `0.0.0`.
2. `smoke`, as before: the exact version installed from the registry on a runner, its integrity held to the
   set, a one-row CSV scan.
3. `staged-test` and, when the macOS job succeeded, `staged-test-macos-arm64`: a farm action has no network,
   so the runner downloads the bytes and the farm runs the examples on them. `npm_smoke fetch`
   ([fetch.zig](../release/ci/npm_smoke/fetch.zig)) runs `npm pack <name>@<version>` for every package of the
   set `publish` took (npm resolves the name on the registry and holds the download to the registry's
   `dist.integrity`), after it has waited, as `smoke` does, until the registry serves every package of the
   set at the version and its tarball (`npm view <name>@<version> version`, then `npm pack <name>@<version>
   --dry-run` once the version is listed, since the registry can list a version minutes before its tarball
   answers; asked every 30 seconds for at most 10 minutes; a package not served by then fails the job, naming
   it, and nothing is downloaded); each download is tried up to five times 30 seconds apart should it still
   fail, and it writes the
   tarballs into `node/docs/tasks/npmjs/` only when each has the set's SHA-256 and integrity, the bytes the
   `test` and macOS jobs built and tested. Then `//node/docs/tasks:install_from_npmjs` (or
   `:install_from_npmjs_macos_arm64` for darwin-arm64, on a macOS worker) serves those tarballs and the pinned
   peer's closure from a loopback registry, runs `npm install @komira-ai/komira` in an empty folder, and runs
   every example of the catalogue there, each output held to its `expected_output.txt` byte for byte, as
   `:install_from_registry` does on the tarballs built in the run.
4. `promote` moves `latest` to the version, package by package, platform packages first
   ([promote.zig](../release/ci/npm_smoke/promote.zig)).

**What a failure does.** Any failure before `promote` leaves the version on `next` alone and the run red
([main_red.yml](#main_redyml-the-main-red-alert) watches `npm`): users who install `@komira-ai/komira` keep the
version `latest` named, and the next code commit stages `0.1.<N+1>`. Nothing is published twice or over another
version: `npm_smoke publish` skips a version the registry holds with the set's bytes and stops on one it holds
with other bytes, and `promote` tags only a version the registry holds with the set's bytes. When the macOS
job failed, the set published names no macOS package, `staged-test-macos-arm64` is skipped and `promote` does
not run: `latest` keeps naming a version a Mac can install. `latest` never moves back: a re-run of an older
run after a newer version was promoted stops at the first package whose `latest` is newer. A re-run of failed
jobs promotes the version once its failed staged test passes.

**What it does not prove.** The examples run with the pinned `apache-arrow` closure, not the newest
`apache-arrow` the peer range allows (the smoke's install takes that one, and scans a one-row CSV file); on one
Linux x86_64 worker and one macOS arm64 worker, on Node.js 24.

### The macOS package in npm.yml

`@komira-ai/komira-darwin-arm64` (`//node:package_macos_arm64`: the Mach-O addon and libkomira's macOS
directory, `libkomira.dylib` and the Mojo runtime libraries, as the macOS arm64 wheel carries them) is
built for darwin-arm64 by the job `build-macos-arm64`, on the farm's macOS workers, never by a pull request
(rule B9). The job runs beside `test`, after `build`, whose stamp it takes, so both sets carry one version.
farm-connect passes it the macOS worker set and hosts (`FARM_DARWIN_ARM64_PROPERTIES`,
`FARM_DARWIN_MACOS_HOSTS`, `FARM_MACOS_LIBRARY_DIRS`), as it does `pypi.yml`'s macOS job.

1. `//node:install_test_macos_arm64`, with `--target-platforms komira//tools/build/platforms:darwin-arm64`:
   on a macOS worker, the pinned npm installs `//node:package_with_macos_arm64` (the main package naming both
   platform packages) into an empty project, offline and with no install script, npm resolves its platform
   package to the macOS one by `os` and `cpu`, and `node/install/`'s tests import it by its name on the
   macOS Node.js 22, 24 and 26 (`//third_party/node:node_22_macos_arm64` and the others, unpacked by the
   macOS build of `node_act`). The tests load the addon and `libkomira.dylib`, ad-hoc signed by the linker
   and nothing else, from the files npm wrote; the loader refuses a library it will not run (an invalid
   signature, or a quarantine Gatekeeper rejects), so the load is the test of those files.
2. `//node/docs/tasks:install_from_registry_macos_arm64`, in the same configuration: the same packages served
   by a loopback npm registry on the macOS worker, `npm install @komira-ai/komira` in an empty folder (npm
   resolves the macOS package and the peer by name; the registry answers the linux-x64 package 404, which npm
   skips as another platform's), and every TypeScript task example type-checked and run there on the macOS
   Node.js 24, held to its `expected_output.txt` byte for byte.
3. The tests that load libkomira, over the darwin-arm64 library, on the macOS workers, as `test` runs them
   over the Linux one: the step `list the tests that load libkomira` writes the targets
   `./buck2 bxl --target-platforms komira//tools/build/platforms:darwin-arm64 //release/libkomira_tests.bxl:labels`
   lists to a file, and the step `the tests that load libkomira, on the farm's macOS workers` runs
   `buck2 test --target-platforms komira//tools/build/platforms:darwin-arm64 --build-default-info` over it.
4. `//release:npm_packages_macos_arm64` from the same stamp: the macOS package configured for darwin-arm64 by
   the set's transition, as steps 1 and 2 configured it, so its tarball is the one they installed; the linux-x64
   package and the main package are built on the Linux workers. `npm_smoke verify` holds the directory to
   its record, and the job keeps it as `npm-set-macos-arm64-<sha>`.

The job keeps the set only when every step before it passed: the install test, an example, a test that
loads libkomira or the build of the set failing on the Mac, or the job running out of its 120 minutes,
leaves nothing kept. `publish` takes that set when the job succeeded, and `npm-set-<sha>`
(`//release:npm_packages`, whose main package names the linux-x64 package alone) otherwise, so the main
package of a release names the macOS package only when every step of the job passed. The Linux packages are published whatever the Macs did; `publish` waits for the job to end. A
failed macOS job turns the run red. `publish` hands its choice on as its output `set`, which `smoke` reads,
so a re-run of failed jobs that re-runs the macOS job but not `publish` cannot point the smoke at another set
than the one published; a re-run of `publish` itself after the macOS job's result changed stops at the main
package (the registry holds that version with other bytes), and the next code commit publishes again. Steps 1, 2 and 4 build with `-c komira_release.mac_tree=true` (step 3 runs without it), the gate of the
targets that need the macOS execution platform; the last step of `release-macos.yml` configures and analyses the macOS package,
its install test and the set with it (`release/darwin_analysis.bxl`), running no action, so a change that
leaves them unanalysable is named by that run after the merge.

### A failed run

npm creates a (name, version) once. `npm_smoke publish` asks the registry for each version first: one it
holds with the set's integrity is not published again (a re-run of a run whose publish stopped part way),
and one it holds with other bytes stops the job before anything else is published. A run that fails before
the main package is published leaves only platform packages that nothing names, and the next code commit
publishes `0.1.<N+1>`. A failed smoke turns the run red ([main_red.yml](#main_redyml-the-main-red-alert)
watches `npm`); whether to `npm deprecate` that version is the owner's call. No one publishes a version by hand (the `0.0.0` placeholders of the owner steps below aside).

### Owner steps before the first publish

- Confirm that the `komira-ai` scope on npm is the company's.
- Create each package of `release/npm_names.txt` (`@komira-ai/komira-darwin-arm64` among them) on npm with
  its trusted publisher: the repository
  `komira-ai/komira`, the workflow `npm.yml`, the environment `npm`. A trusted publisher is configured on a
  package that exists, so the owner created each package by publishing a placeholder `0.0.0` by hand, the
  one version not published by `npm.yml`; every version `npm.yml` publishes is `0.1.<N>`, above it, and the
  publish and the smoke ask for the set's exact version, so the placeholder is never installed by them.
- Create the environment `npm` on GitHub, deployable from `main` only.
- Then change `release/npm_publish.txt` to `publish: on`.
- For the promotion ([Staged, then latest](#staged-then-latest)): on each package's trusted publisher (npmjs.com,
  the package's Settings, Trusted publishing), under "Allowed actions", allow `npm publish` and set
  "Allow npm dist-tag" (off by default). Until it is set, `promote` fails with npm's 403, the version stays on
  `next` alone and the run is red; nothing else changes, and the next run promotes its own version.

## pr.yml: the pull request's check

[`.github/workflows/pr.yml`](../.github/workflows/pr.yml) is workflow `pr` with
the job `check`, so the status check is **`pr / check`** (GitHub lists the
context as `check`; the repository's ruleset requires that context, and only
pr.yml has a job of that id). It runs named Buck2 targets on the farm and does
not run kci (retired).

| | |
|---|---|
| trigger | `pull_request` into `main` and `merge_group` (`checks_requested`, into `main`) alone: no push, manual run, `pull_request_target`, `workflow_run` or any other event |
| concurrency | one group per pull request, `pr-<number>`, where a newer push cancels the older check; a merge group has no number and takes its ref (`refs/heads/gh-readonly-queue/main/…`), which is its own, so merge groups never cancel each other; a group the queue dropped is stopped by the job `group_watch` ([A dropped group's run stops](#a-dropped-groups-run-stops)) |
| job | the one job `check`, for every merge group and for a pull request only from a branch of this repository (`github.event_name == 'merge_group' \|\| github.event.pull_request.head.repo.full_name == github.repository`; a fork's run gets no tailnet credential, and a maintainer reads the change and pushes it to a branch here; a merge group's event has no `pull_request`, and without its own term the job would be skipped there, which counts as passed), written bare or as exactly `${{ <condition> }}` (a block scalar or whitespace inside quotes makes GitHub read the `if:` as a format string, which is always true) |
| runner | `runs-on: ubuntu-24.04`, written as that plain scalar: a GitHub-hosted machine, fresh per job. A self-hosted label, label list, runner group, expression (`${{ vars.X }}`) or quoted value is refused, so a pull request's code never reaches a runner that keeps state between jobs |
| permissions | its own `permissions:` mapping, `contents: read` and `id-token: write` (for the farm connection, [farm-connect](#how-it-reaches-the-farm), only); no environment, no secret (no value of the job, nor of the workflow-level `env:`, names `secrets` other than `secrets.GITHUB_TOKEN`), no publish step |
| steps | the pinned full-history checkout of the merge commit (a merge group: its head commit), `farm-connect`, and the farm assertion (`//tools/build/ci:assert_remote`). Then the change, written by `//tools/build/ci:change` (built on the farm like the assertion, run on the runner in the checkout, with the event, the merge group's `base_sha` and the output directory as flags; `tools/build/ci/change/change.zig` says what it runs and refuses, and its cases run its choice of base against a fake git): `git diff --name-only <base>...HEAD` and the coverage holds of both sides. A pull request's base is HEAD^1, the merge commit's first parent (the `main` the pull request is merged into; the step stops when HEAD has no second parent). Never the event's `github.event.pull_request.base.sha`: that is `main` when the event fired, and once `main` moves every change merged to it since then would count as the pull request's own and widen the check. A merge group's base is its `merge_group.base_sha`, the commit the group's head was built on (the step stops when it is not an ancestor of HEAD); the head is a squash commit on top of it, not a merge commit. Any other event stops the step. So does a change that adds a row to a file that only shrinks (`only_shrinks` in `change.zig`: the runtime choice lint's known-uses file, `tests/runtime_choice_known.tsv`): the tool reads the file at the base and at HEAD (`git grep -a -n '' <base> HEAD -- <file> <earlier paths>`) and prints a line naming each row whose package the base's copy has no row for. A file that moved names its earlier paths (`was`), whose copy at the base is read as the base's copy, so the change that moves it adds no row. Then, each as the `buck2-farm` action (so each fails unless no action ran on the runner; the side-by-side step runs `./buck2` from its own tool, for queries and BXL scripts that run no action: [below](#the-bxl-scripts-beside-their-buildrules-queries)): the BXL selector `tools/build/ci/affected.bxl:affected` (the owners of the changed files and everything that depends on them, or `//ci:pr`, the whole check set, when a file cannot be mapped or touches the build system; the heavy checks of `HEAVY` in `tools/build/ci/rules.bzl`, today none since only `komira_base` reaches them, only when the change touches paths that row owns, so a change that owns none builds `//ci:pr_default` in place of `//ci:pr`), `build --keep-going` of its list, the checks only BXL can make over the whole graph (`test_weld.bxl:check` for each test_weld lint, `graph/checks.bxl:check` for each graph_check, `guard.bxl:check` that `//ci:pr` holds every check target, `python_guard.bxl:check` that it reaches no Python outside the SDK, `default_guard.bxl:check` that `//ci:pr_default` is `//ci:pr` without the roots of `HEAVY` and nothing else, `lock_graphs.bxl:check` that each package's `buildrules.mojo.lock.bzl` holds a unit graph for every platform subdir its `mopm.lock` records and that a package which loads a native shared library pins it in `system_libs` of that lock, `cases.bxl:run`, and `readme_e2e/cases.bxl:run`, the cases of the README e2e's completeness guard), and `test` of the list's targets that are not of the tests cell, in two commands: `test ... --exclude selftest_scenario`, then the build self-test scenarios alone, `test ... --include selftest_scenario -- --timeout 5700`, whose runner timeout is over that step's 90 minutes, so a scenario is stopped by its own budget, which does not count the time its builds wait in the farm's queue, and never by the runner while its builds are queued ([tools/build/selftest/README.md](../tools/build/selftest/README.md#time-limits)). Nothing is built, configured or analysed for macOS in this job: no step names a macOS platform or the farm's macOS workers, and macOS is checked after the merge by [`release-macos.yml`](#the-macos-build-of-the-release). A pull request that adds or deletes a package needs no edit to any release file; adding a root to the check set means adding its one empty file, `ci/roots/<cell>/<package>:<name>` (`ci/test_roots/...` for a test), and a new target that depends on an old root deletes the old root's file, so two pull requests that add targets never edit the same file (the guard fails, naming each file to add or delete and the command that writes them all, when they are out of date: [tools/build/ci/README.md](../tools/build/ci/README.md#the-aggregate-cipr)). Nothing ships. |
| every `uses:` | pinned to a full commit id (the local farm-connect action excepted) |
| the other job | `group_watch`, on a merge group only: it stops the run once the queue no longer builds the group ([A dropped group's run stops](#a-dropped-groups-run-stops)). It builds nothing but the watch, tests nothing and is not a required check |

The repository's branch settings require the check **`pr / check`**.
`//:pr_workflow_cases` (`.github/workflows/pr_workflow_test.zig`) holds the
trigger, the job's condition, the concurrency group, that the change step runs
the change tool with the event and the group base, and the job's bound below the
queue's check timeout, that no other workflow has a job `check`, and that the job
`group_watch` runs on every merge group and nothing else and runs the group watch
with its flags.

### Selector agreement

After the README e2e guard cases, and before the tests, four steps hold the affected-target selector to the
graph of the Mojo libraries over landed commits
([tools/build/mojo/graph/README.md](../tools/build/mojo/graph/README.md#selector-agreement)). The steps
build `//tools/build/mojo/graph:agreement` and `//tools/build/mojo/graph:syntactic` on the farm, as the
change tool is built. Next, the runner runs the agreement tool over the commits of
`tools/build/mojo/graph/agreement/commits.list`: the checkout holds main's history, and the tool runs the
runner's git and the farm-built indexer, writing `$RUNNER_TEMP/agreement.txt`. Last, the `buck2-farm`
action runs `tools/build/mojo/graph/agreement.bxl:check` over that file. The check fails, naming the commit
and the test unit, when a unit whose `[graph]` key a commit changes (by the key's definition) is not among those its graph inputs
reach, or one of those is not among what the selector selects.

### The BXL scripts beside their buildrules queries

After the tests, the last steps run BXL scripts beside their twins: `tools/build/rerun/check.bxl`,
`tools/build/coverage/no_gate.bxl`, and the target-list scripts `tools/build/ci/targets.bxl`,
`release/darwin_src.bxl`, `tools/build/ci/cases.bxl` and `tools/build/readme_e2e/cases.bxl`. Each twin
is a `buildrules uquery --json` over the graph store `buildrules graph from-buck2` makes from this
checkout's `buck2 uquery`, plus a Zig program that reads the JSON
([tools/build/side_by_side/README.md](../tools/build/side_by_side/README.md)). The first step builds
`//tools/build/side_by_side:tools` on the farm: the pinned buildrules release, the twins, their data
file and the runner. The second runs the runner on the runner machine, in the checkout. It runs each
case's BXL script and uquery through `./buck2`. Those configure and analyse and write the scripts' own
files; they build nothing. The step fails, naming the case and printing both outcomes (for a script
that writes files, each path one side writes and the other does not), on any difference that
`tools/build/side_by_side/exclusions.tsv` does not list. It also fails when a listed difference no
longer occurs.

`release/darwin_analysis.bxl` configures for macOS, which no pull request does, so its twin runs in
release-macos.yml instead: after the analysis step, `side_by_side --set macos` runs the script again
in the analysis's configuration beside `release/query`'s `darwin_analysis_check`, and the run fails
when their verdicts differ ([The macOS build of the release](#the-macos-build-of-the-release)).

### Adding a target: one file per root

`//ci:pr` lists its roots as literal labels, so they are committed, one empty
file per root named by its label (`ci/roots/komira/src/avro:avro_conda`;
`ci/test_roots/...` for a test; [tools/build/ci/README.md](../tools/build/ci/README.md#the-aggregate-cipr)).
Before, they were rows of eight sorted shard files, so two pull requests that
added targets near each other in one shard (any two task-example batches did,
in one package) conflicted, and each had to merge `main` and regenerate after
every other merge. With one file per root, two such pull requests add
different files and merge in either order. The ways weighed, with what each costs:

| | Merges of two pull requests that add targets | The check's time | What the guard proves |
|---|---|---|---|
| one file per root (this) | no conflict, in one package or two | as before: `ci/BUCK` globs about 1300 empty files | as before: every root has its file and every file is a root's, both ways, each named by its path |
| one committed file per top-level package | a conflict still, for two in one package (`src/` holds most rows) | as before | as before |
| the lists made in the check from the graph, none committed | no file to conflict | a query of the whole graph before the build (the guard asks it already) | nothing about a list: the list is the graph's by construction, and `./buck2 build //ci:pr` with no committed list is no longer one target a person or a step can name |

A pull request opened before this layout conflicts once: each shard file it
edited (`ci/targets/shard_<n>.bzl`) is a modify/delete conflict with `main`,
which deleted them all (the files it did not edit are deleted with no conflict).
Merge `main`, take the deletion of whatever is left
(`git rm -qf --ignore-unmatch ci/targets.bzl 'ci/targets/shard_*.bzl'`), and write the roots
from the graph (the command in the README), or add the one file the guard names
for each root the pull request adds. From then on the pull request merges with
the others with no second round.

## The merge queue

`main` takes a pull request only through GitHub's merge queue. A pull request
whose review passed and whose `pr / check` is green is added to the queue; the
queue makes a branch `gh-readonly-queue/main/pr-<n>-<sha>` holding `main`, the
pull requests ahead of it and its own squash commit, runs `pr / check` there
(event `merge_group`), and moves `main` to that commit when the check is green.
A pull request is no longer brought up to date with `main` and checked again
every time `main` moves: it is checked once more, on top of exactly what will be
ahead of it, and `main` moves only to commits a check built.

The queue is a rule of the repository's ruleset for `main`:

```json
{
  "type": "merge_queue",
  "parameters": {
    "merge_method": "SQUASH",
    "grouping_strategy": "ALLGREEN",
    "max_entries_to_build": 5,
    "min_entries_to_merge": 1,
    "max_entries_to_merge": 5,
    "min_entries_to_merge_wait_minutes": 5,
    "check_response_timeout_minutes": 360
  }
}
```

and the repository's squash message settings are `squash_merge_commit_title:
PR_TITLE` and `squash_merge_commit_message: BLANK`. Why each:

- **Squash, as before.** `main` gets one commit per pull request.
- **The message is the title alone.** The queue writes the squash message from
  the repository's default settings; nobody passes one when queueing. The title
  gives `<title> (#<n>)`, the subject merges had before. The body is left blank:
  the repository is public, and neither the pull request's description nor its
  branch commits (the `COMMIT_MESSAGES` default) are held to the rules of a
  public commit message, so neither is copied into `main`'s history.
- **Each pull request is checked on its own (`ALLGREEN`).** Every queued pull
  request's own commit must pass `pr / check` before it merges, so a red commit
  never reaches `main`, not even inside a group whose last commit is green. The
  check of a merge group builds what is affected between its `base_sha` and its
  head: at least that pull request's own change, built on top of the ones ahead.
- **Five build at once, up to five merge together.** A check takes tens of
  minutes. Five queued pull requests building at once give up to five merges per
  check duration instead of one, while leaving most of the farm to the checks of
  pull requests that are still being written. When the first ones of the queue are green
  together they reach `main` in one push, so `release.yml` runs once for them.
  `min_entries_to_merge: 1` means a pull request never waits for others to make a
  group (so the wait minutes never apply).
- **A pull request whose check fails leaves the queue.** The queue removes it
  and rebuilds the ones behind it without it; it comes back only when it is queued
  again, after a fix. A check that has not reported after
  `check_response_timeout_minutes` (360, the most GitHub allows) counts as
  failed; `pr / check` ends at its `timeout-minutes` of 350 first, so the queue
  sees a red check, not a silence.
- **A merge group builds nothing for macOS.** Its `pr / check` has no macOS step, so a Mac failure
  cannot take a pull request out of the queue or hold `main`. macOS is built after `main` moves, by
  `release-macos.yml` on the push
  ([The macOS build of the release](#the-macos-build-of-the-release)).
- **A merge group's builds go first on the farm.** Its `pr / check` sends the
  run token (`run-token` of farm-connect, [Priority](#how-it-reaches-the-farm)),
  from which the farm places it in the merge-queue class, ahead of the checks of
  pull requests still being written; a pull request's check sends none.
- **`coverage` does not run on a merge group.** It measures what reached `main`, after the push
  ([coverage.yml](#coverageyml-the-coverage-of-each-merge-not-a-gate)), so the queue does not wait for it.

A merge group runs the queued change's code on the farm with the farm
credential, as a push to `main` does. Queue only pull requests from branches of
this repository: a fork's change is read and pushed to a branch here first, as in
[Pull requests from forks](#pull-requests-from-forks). The farm's trust
credential accepts the tokens of this repository's runs; a merge group's token
names the queue's branch, not `main`.

### A dropped group's run stops

The queue builds a pull request in one group at a time. When an entry ahead of
it merges out of turn, fails or leaves the queue, the queue drops the groups
behind it and makes new ones (new refs, new head commits, new runs) for as many
as it builds at once (`max_entries_to_build`); the others wait with no group.
GitHub cancels none of the dropped groups' runs: each `pr / check` there would
build to its bound, taking the farm from the live groups, and nobody reads its
answer. The job `group_watch` of the same run stops it:

- every two minutes it asks GitHub (through `gh`, with the run's token) for the
  status of the run's job `check`, and stops watching once that has completed;
- and for the pull request's entry in the queue
  (`repository.pullRequest(number).mergeQueueEntry.headCommit`, with the queue
  itself, `repository.mergeQueue(branch)`, read in the same query);
- when two reads in a row say the entry names another group, or none (the pull
  request waits behind the ones the queue builds), or that the pull request is
  no longer queued, it cancels the run (`POST /repos/{owner}/{repo}/actions/runs/{run_id}/cancel`),
  which ends the job `check` with it.

A live group is never cancelled: the run exists because the queue made this
group (the `merge_group` event of its head), the queue keeps one entry per pull
request, and while the group is live that entry names its head; a read that
names it starts the count again. A read with no answer (gh failed, an answer
that is not the JSON asked for, a GraphQL error, or a queue or pull request the
token cannot read, which GraphQL answers with nulls) never counts as gone; when
the first three reads all have no answer the job warns that the run would not
be stopped. The watch starts after the job's checkout, farm connection and
build of the tool, so a group dropped before that is cancelled on the watch's
first two reads. It stops by itself after 320 minutes; the check's own bounds
end it before that.

The ways weighed:

| | Stops a dropped group's run | Why not |
|---|---|---|
| a concurrency group per pull request for a merge group | only when the queue makes a new group for that pull request | an expression cannot form the number (no function takes part of a string, and the `merge_group` payload has no pull request), and a pull request that waits with no group, behind the ones the queue builds, starts no run that would cancel the old one |
| a workflow on `delete` of the group's ref | when the ref is deleted | the queue leaves some refs of merged and dropped groups in place, and the run would have to find and cancel another workflow's run |
| the group's ref, read by the watch | when the ref is deleted | the same refs left in place: such a run would never stop |
| the pull request's entry in the queue, read by the watch (this) | two reads after the queue drops the group | a job on a runner for the group's life, and two API calls every two minutes |

The job holds `actions: write` (the cancel, and the job's status), `pull-requests: read`
(the entry), `contents: read` and the farm connection's `id-token: write`. The
tool's cases are `//tools/build/ci:group_watch_unit` and
`//tools/build/ci:group_watch_cli_cases`.

## corpus.yml: the build files as the engine reads them (not a gate)

[`.github/workflows/corpus.yml`](../.github/workflows/corpus.yml) runs on each push to `main`, never on a pull request or a
merge group. It runs `buildrules check-corpus`, from the buildrules release this repository pins
([tools/build/side_by_side/buildrules_pins.bzl](../tools/build/side_by_side/buildrules_pins.bzl)), over the checkout: the
build engine evaluates every `BUCK` file of the root cell as [RULES.toml](../RULES.toml) describes the cells, and its targets
are compared with those `./buck2 uquery --output-all-attributes --json '//...'` prints for the same commit. The query runs on
the runner before the farm connection, so it reads `.buckconfig` alone; the farm builds the command line and the trees of the
external cells RULES.toml pins ([tools/build/check_corpus](../tools/build/check_corpus/README.md)).

The run prints one line per difference and the counts, and fails on a difference
[docs/corpus-differences.md](corpus-differences.md) does not list, on a row of that page no difference matches, and on a run
that compares no node. It is **informational**: it runs after the merge and blocks nothing, and `main_red.yml` does not watch
it. A change that adds or removes a difference updates the page in the same pull request, or a later one when the run shows it.

## coverage.yml: the coverage of each merge (not a gate)

[`.github/workflows/coverage.yml`](../.github/workflows/coverage.yml) runs on
each push to `main`, never on a pull request or a merge group, and posts
the check run `coverage` on the merged commit: the line coverage of the `mojo_library` targets and of
the `mojo_package` packages the push touches (the latter from their
`:coverage[reports]`, one kcov report per test), and the branch coverage of
the libraries whose coverage gate reads branch records
(`COVERAGE_BRANCH_GATE`) and of the packages with `:coverage[branches]` (one
lcov file per test, from the compiler's IR; a `branch` line of such a
package's `coverage_held` is checked against it, and only a package whose
tests link a native library, which has no branch records, has that line left
out of what covcheck reads), as covcheck's summary and
annotations on the lines of the commit. It is **informational**: it runs after the merge, so it
blocks nothing, and a coverage drop it shows is fixed forward. Its
conclusion is `neutral` in the policy's census mode, except that a touched
package under the 99.00% target on a metric it holds (its `coverage_held`: a
`Regression`, which fails in every mode) makes it `failure`. That is the check run's
conclusion, not the workflow run's, and `main_red.yml` does not watch this workflow, so it opens no
`main red` issue.

**What a run measures** is its push: from `main` before it (`github.event.before`)
to the merged commit. For a push of one merge the base is that commit's first
parent; the [merge queue](#the-merge-queue) can move `main` past up to five merges in one
push, which starts one run for all of them. **Every run is kept**: the workflow has no concurrency
group, so runs overlap when merges come faster than a run finishes, and no newer merge cancels or
replaces one. A run that failed, because the farm was unreachable for instance, is
measured by re-running it, over the same range.

Job `measure` (the farm connection of `pr / check`, with `contents: read` and `id-token: write`)
builds the touched libraries' `[coverage][tests]`, and
`[coverage][branch_info]` of those whose gate reads branch records, with
`-c komira.coverage=true` on the farm, in one call, and runs `covcheck
report` over the reports and those records (`--branch-lcov`); a library
whose coverage build fails is listed as not measured, one whose branch
records (or gate) fail as branch not measured, and the job stays green. Job `post` holds the only write permission
(`checks: write`), checks nothing out and sends the bodies `measure`
uploaded. Switching coverage on in
`pr / check` waits for the sweep of tests that fail at `-O0` or under kcov
(in a coverage build one such test leaves its library's conda package
unbuilt: a coverage run or gate blocks only the package it measures from
shipping, never the library or its dependents). Of the `mojo_package`
packages, `pr / check` builds the coverage of those with a
`coverage_floor.txt` (their `:coverage_floor` reads it) and of no other:
those are measured by this workflow alone
([tools/build/ci/README.md](../tools/build/ci/README.md#the-bxl-selector-affectedbxl)).
`//:pr_workflow_cases` holds the trigger, the range,
the absence of a concurrency group and the two jobs' permissions. Details:
[The coverage workflow](../tools/build/coverage/README.md#the-coverage-workflow).

## main_red.yml: the main red alert

Pull requests reach `main` through the [merge queue](#the-merge-queue), which
checks each one on top of the ones ahead of it, and the release run of
`release.yml` builds each push to `main`. The queue's check builds what the
change affects, not the release set, so `main` can still go red. The rule is
**fix forward or revert within the hour**: when the release run of `main`
fails, the author of a culprit pull request lands a fix, or reverts the
pull request, within an hour of the alert, before anything else merges on
top of it.

[`.github/workflows/main_red.yml`](../.github/workflows/main_red.yml) is the
alert. It runs when a run of `release.yml`, `pypi.yml` or `npm.yml` on `main` completes (`workflow_run`),
builds the Zig program [`//release/ci:main_red`](../release/ci/main_red.zig)
on the farm (`./buck2 build`, then runs the binary that build produced) with
`issues: write`, `actions: read`, `contents: read` and the `id-token: write`
the farm connection exchanges, checking out `main` and running no code of any
pull request. The workflows it reads are `--workflow <name>` flags of that
step (and the trigger's `workflows:` list): the program names none itself, so
a replacement push workflow is added to both in its own pull request. It names
three: `release`; `pypi`, whose push run builds the Python wheels (Linux and macOS) and installs them from their files
and from TestPyPI (its scheduled and manual runs are not push runs and are never read); and `npm`, whose
push run builds the npm packages and runs their install test (and, once its gate is on, publishes and smokes
them). The macOS
workflow `release-macos` is not named: a Mac build is reported, not blocking
([The macOS build of the release](#the-macos-build-of-the-release)), so its red run opens no issue. Nor is
`coverage` named: it reports each push's coverage and breaks nothing. Nor is
`corpus` named: it compares the build engine's reading of the build files with Buck2's and breaks nothing. The macOS
wheel's jobs are in `pypi.yml`, so a red macOS chain makes the `pypi` run red and is reported; the
macOS packages the release publishes are built by `release`'s own `mopm-stage`, so a macOS build of them
that fails there is a red `release` run. A green run of
either closes the open issues whose heads it contains, so an issue opened for a red `pypi` run can be
closed by a green `release` run of a later commit; the next red `pypi` run opens or comments again. It acts
only on a run of a named workflow started by a push to `main`:

- **Red** (`failure`, `timed_out`, `startup_failure`): the last green
  commit is the newest commit of a successful push run of a named workflow
  on `main` that is an ancestor of the red one; the culprits are the pull
  requests merged into `main` after it (the first-parent commits of the
  range, newest first); the failing targets are the `Action failed:`,
  `GATED TEST FAILED:` and ``Validation for `<target>` failed`` lines of
  the failed jobs' logs, which are buck2's own output (with none, the
  failed job and step). If no issue
  labelled `main-red` is open, it opens one titled `main red: <first
  failing target>`; otherwise it comments on the open one. A red commit
  that a later green run already contains (a re-run of an old run) is
  left alone.
- **Green** (`success`): every open `main-red` issue is closed with the
  comment `Fixed: main is green at <commit> (run <url>)`, unless it records
  a red head the green commit does not contain (a re-run of an older
  commit went green). The recorded heads are the `Head:` lines of the
  issue's body and of the workflow's own comments (`github-actions[bot]`);
  no other comment counts, and a head the API cannot place on `main`'s
  line is skipped.
- **Cancelled or skipped**: nothing.

The issue body, and each comment on a later red run, is one `Key: value`
line per field, in this order, for tools that read it:

```
Run: <run url>
Head: <full commit id>
Last green: <full commit id, or none>
Culprits: #N, #M            (or: Culprits: unknown)
Failing: <target>           (one line per failing target)
Log: <key log line>         (none, one or two lines)
```

**Nothing hides a red `main`.** The push runs of each watched workflow share one
concurrency group with `cancel-in-progress: false` (`release-main`, and `pypi-testpypi`): a running run is never cancelled,
and a newer push replaces only a pending run, which never started. The run
that replaces it builds a later commit of `main`, which carries the
replaced one's changes, and the culprits come from the whole range since
the last green commit, so the replaced commit's pull request is still
named. `main_red.yml` has no concurrency group, so none of its runs is
replaced or cancelled; if two red runs race to open the issue, the newer
issue is closed as a duplicate of the older. One delay remains: a push
that changes only `docs/**` or `*.md` files starts no `release.yml` run, so a
README example it breaks is found by the next push's run, whose
range names it. Cases: `//release/ci/tests:test_main_red`, a `zig_test` the
program is built behind.

## Running it yourself

```sh
./buck2 build //... && ./buck2 test //...
./buck2 build --keep-going tests//functional/...
```

The build-system self-tests (Linux x86_64 client): `tools/build/tests/run_tests.sh`.

The lints alone, without building the rest:

```sh
./buck2 build //:shell_lint //:workflow_lint //:action_pins //:no_endpoint
```

A failing lint prints `Validation for <target> failed:` and its findings.

## A cold build of the Linux check set

How long the farm takes when nothing is cached: the Linux set that `pr / check` builds when a change
is built as the aggregate (`//ci:pr`; `//ci:pr_default` is the same set less the roots of `HEAVY`), and
the smaller set of `//src/arrow:arrow` and `//src/bench:bench`. A cold measurement is a sanctioned
use of `--no-remote-cache` (B2), never a step of CI. Run it from a fresh worktree at the commit to
measure, when the farm's queue is quiet:

```sh
./buck2 kill && ./buck2 clean
./buck2 cquery 'deps(//ci:pr)' > /dev/null
./buck2 build --no-remote-cache --keep-going --console simple //ci:pr
```

`kill` gives the build a fresh daemon and `clean` drops the outputs of earlier builds in the
worktree. The `cquery` does the analysis first, so the build's time is its execution. The summary
must read `Commands: N (cached: 0, remote: N, local: 0)`. Without `--keep-going`, buck2 starts no
new action after the first failure, so a failed build reports fewer commands than the set has.

The measured builds. `main at` is the merge commit of that pull request on main. The wall times are
`date -u` taken around the build command, except the first row's, which is the build's time from the
record of that run; the `Commands:` lines and the exit codes are buck2's final summary:

| main at | targets | flags | wall | buck2 summary | exit |
|---|---|---|---|---|---|
| komira-ai/komira#2106 | `//src/arrow:arrow //src/bench:bench` | `--no-remote-cache` | 4,818 s (20 Nov 2026) | `Commands: 341 (cached: 0, remote: 341, local: 0)` | 3 |
| komira-ai/komira#2106 | `//src/arrow:arrow //src/bench:bench` | `--no-remote-cache` | 639 s (24 Nov 2026, 02:49:15Z to 02:59:54Z) | `Commands: 482 (cached: 0, remote: 482, local: 0)` | 0 |
| komira-ai/komira#2194 | `//ci:pr` | `--no-remote-cache --keep-going` | 21,101 s (24 Nov 2026, 04:23:53Z to 10:15:34Z) | `Commands: 24028 (cached: 0, remote: 24028, local: 0)` | 2 |

The first two rows build the same commit and targets. The 20 Nov build failed when its test action
`test_codec_libraries` was killed (exit code 137) and it ran without `--keep-going`; either is a
likely reason it reports 341 commands to the later build's 482 (inferred, not measured).

The `//ci:pr` build at komira-ai/komira#2194 failed three actions; this list is of that commit only:

- `buildrules//rules/coverage/branch:llvm23` (`llvm_branch_unpack`): a farm fault, not a build
  defect. The farm answered `the task tool exited nonzero (exit code Some(-1))`, with no output from
  the action.
- `//src/trace:test_span_microbench__cov` (`mojo_cov_run`): the test failed its assertion
  `one name, registered once` (2, expected 1) at `src/trace/tests/test_span_microbench.mojo:103`.
- `//src/bench_q6_phases:bench_q6_phases` (`mojo_build_test test_probe_phases`): the link step
  failed with `unable to find suitable c compiler for linking`.

Each action's wait in the farm's queue, from `queue_time_us` in the build's event log
(`./buck2 log show`): the second row's build waited 2.1 s at the median and 11.9 s at p90; the
`//ci:pr` build waited 36.1 s at the median, 111.7 s at p90 and 589 s at most. In both builds the
first 20 actions waited under 10 s, so the queue was quiet when each started; in the `//ci:pr` build
the farm's capacity set the pace (inferred from the queue times).
