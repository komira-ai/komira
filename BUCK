# Lints of the files at the top of the repository. Each is a validation
# (tools/build/lint/defs.bzl), so `./buck2 build //...` fails when one finds
# anything.
load("@komira//tools/build/coverage:census.bzl", "coverage_census")
load("@komira//tools/build/coverage:defs.bzl", "coverage_ci_cases")
load("@komira//tools/build/gen:built.bzl", "built_outputs")
load("@komira//tools/build/lint:doc_tree.bzl", "doc_tree", "docs_checked")
load("@komira//tools/build/lint:defs.bzl", "action_pins", "design_index", "lint_suite", "markdown_docs", "no_endpoint", "pointer_lint", "public_boundary", "retired_names", "shell_lint", "src_layout", "target_suite", "workflow_lint")
load("@komira//tools/build/lint:generated_tree.bzl", "generated_tree")
load("@komira//tools/build/lint:readme_api_coverage.bzl", "readme_api_coverage")
load("@komira//tools/build/lint:runtime_choice_lint.bzl", "runtime_choice_lint")
load("@komira//tools/build/lint:steal_lint.bzl", "steal_lint")
load("@komira//tools/build/lint:surface_capability_matrix.bzl", "surface_capability_matrix")
load("@komira//tools/build/lint:test_weld.bzl", "test_weld")
load("@komira//tools/build/mojo:toolchain.bzl", "zig_test")
load("@komira//tools/build/platforms:defs.bzl", "LINUX_X86_64")
load("@komira//tools/build/platforms/limits:limits.bzl", "limits")
load("@komira//tools/build/readme_e2e:defs.bzl", "readme_e2e_complete")
load("@komira//tools/build/selftest:defs.bzl", "graph_check")
load("@komira//tools/build/ci:rules.bzl", "EXCLUDED")
load("//release/readme_e2e:packages.bzl", README_E2E_PACKAGES = "PACKAGES", README_E2E_MOPM = "MOPM", README_E2E_FIRST_MOPM_WITH_OVERLAY = "FIRST_MOPM_WITH_OVERLAY")
load("//tests:python_closure_allowlist.bzl", "PYTHON_CEILING", "PYTHON_SURFACE")
load("//tests:surface_capability_matrix.bzl", "CAPABILITIES", "MATRIX", "NOT_CAPABILITIES", "SURFACES")

# The licence text every published package carries (tools/build/package/conda.bzl).
export_file(name = "LICENSE", visibility = ["PUBLIC"])

# The notices the wheel carries beside LICENSE (tools/build/package/wheel.bzl).
export_file(name = "NOTICE", visibility = ["PUBLIC"])

# The manifest of the docs of the repository's pages (docs.toml): the README of each package of src/ is checked
# by docblocks against it (tools/build/docs_readmes, `//src/<package>:docs_readmes`).
export_file(name = "docs.toml", visibility = ["PUBLIC"])

# The install page, whose python and text blocks the smoke driver's
# install_page_shows_quickstart test holds to the quickstart (python/smoke/BUCK).
export_file(
    name = "docs/install.md",
    src = "docs/install.md",
    visibility = ["//python/smoke:"],
)

# The SQL shell's page: the README its release artifacts install
# (//src/sql_shell:komira_sql_archive, :komira_sql_conda), and the console
# examples //src/tests/e2e/komira_sql_install_e2e runs with the installed
# program.
export_file(
    name = "docs/sql_shell.md",
    src = "docs/sql_shell.md",
    visibility = [
        "//src/sql_shell:",
        "//src/tests/e2e/komira_sql_install_e2e:",
    ],
)

# The files under .github/, which the root doc_tree's glob skips, at their
# paths, for the interpreter list (//tools/build/lint:interpreter_budget).
doc_tree(
    name = "github_tree",
    srcs = glob([".github/**"]),
    visibility = [
        "//tools/build/lint:interpreter_budget",
        "//tools/build/lint:no_shell",
        "//tools/build/lint:timing",
    ],
)

shell_lint(
    name = "shell_lint",
    srcs = ["buck2"] + glob([".github/ci/**/*.sh"]),
)

# The cases of the coverage workflow's two scripts (.github/workflows/coverage.yml's
# poster and .github/ci/coverage_measure.sh), against stand-ins for gh, git and
# buck2 and the real covcheck: .github/ci/tests/coverage_ci_cases.sh. A
# validation, so building this target (or `//...`) runs them.
coverage_ci_cases(
    name = "coverage_ci_cases",
    script = ".github/ci/tests/coverage_ci_cases.sh",
    srcs = [
        ".github/ci/coverage_measure.sh",
        ".github/ci/tests/build_report_branch_failed.json",
        ".github/ci/tests/build_report_gate_failed.json",
        ".github/workflows/coverage.yml",
    ],
    data = {
        "tools/build/coverage/policy.bzl": "//tools/build/coverage:policy.bzl",
        "tools/build/mojo/coverage_branch.bzl": "//tools/build/mojo:coverage_branch.bzl",
    },
)

# The cases of the farm-connect action (.github/actions/farm-connect/action_test.zig
# says what each catches): its input checks and the buckconfig it writes, run
# from action.yml's own scripts with the busybox sh in a HOME of each case's
# own; its wait for the farm, run on a clock of each case's own
# (probe_test.zig); and every workflow step that uses the action, which must pass `tls`
# from the FARM_TLS variable, and with the macOS worker set the macOS loopback set
# (darwin_loopback_test.zig). A build action, so a failing case fails
# `./buck2 build //...`.
WORKFLOWS = glob([".github/workflows/*.yml"])

# The local actions the workflows call (.github/actions/<name>/action.yml): not
# workflows, so actionlint does not read them, but the pins, the endpoint
# lints and //:release_stamp_cases do.
ACTIONS = glob([".github/actions/*/action.yml"])

zig_test(
    name = "farm_connect_cases",
    exec_compatible_with = LINUX_X86_64,
    src = ".github/actions/farm-connect/action_test.zig",
    # The cases of the macOS loopback set of the workflows, of the step that waits for the farm
    # and of the run token, imported by action_test.zig.
    imports = [
        ".github/actions/farm-connect/darwin_loopback_test.zig",
        ".github/actions/farm-connect/probe_test.zig",
        ".github/actions/farm-connect/run_token_test.zig",
    ],
    data = dict(
        {"action.yml": ".github/actions/farm-connect/action.yml"},
        **{w.removeprefix(".github/"): w for w in WORKFLOWS}
    ),
    busybox = "komira//tools/build/toolchains:busybox",
    zig = "komira//tools/build/toolchains:zig_next",
)

# The repository's engineering rules (tools/build/agents_md/agents_md_test.zig says what each
# case catches): the shared core of AGENTS.md is byte for byte its canonical copy,
# tools/build/agents_md/shared_core.md, whose SHA-256 is the one in shared_core.sha256 beside it
# (the copy and the hash are the same in every repository carrying the core), and CLAUDE.md
# imports AGENTS.md (a line `@AGENTS.md` outside a code block or code span). A build action.
zig_test(
    name = "agents_md_cases",
    exec_compatible_with = LINUX_X86_64,
    src = "tools/build/agents_md/agents_md_test.zig",
    data = {
        "AGENTS.md": "AGENTS.md",
        "CLAUDE.md": "CLAUDE.md",
        "shared_core.md": "tools/build/agents_md/shared_core.md",
        "shared_core.sha256": "tools/build/agents_md/shared_core.sha256",
    },
    # The repository's Markdown reader: lines, line endings and fenced blocks of CLAUDE.md.
    deps = ["komira//tools/build/markdown:markdown"],
    busybox = "komira//tools/build/toolchains:busybox",
    zig = "komira//tools/build/toolchains:zig_next",
)

# The cases of the mopm jobs of release.yml: the continuous publish to beta and then prod (each
# beta and prod job's gate, needs, environment and permissions, the commands, each job's registry,
# and prod-stage needing beta-commit), no schedule, the release-main concurrency group, no secret,
# the version of every run, and that the staged set (mopm-staged-<sha>, mopm-beta-staged-<sha>,
# mopm-prod-staged-<sha>) is kept 7 to 14 days for a rerun on a later day
# (.github/workflows/release_workflow_test.zig and release_publish_group.zig say what each
# catches), and no wheel stage (no wheel job, no setup-python, no wheel target, no smoke driver:
# pypi.yml tests the wheel), the jobs that run the README e2e on what beta and prod serve after
# each commit (.github/workflows/release_served_readmes.zig), and mopm-try, the job that checks the
# set mopm-stage kept, runs the README e2e and the dry-run on it before beta-stage and prod-stage,
# which need it (.github/workflows/release_try.zig). A build action.
zig_test(
    name = "release_workflow_cases",
    exec_compatible_with = LINUX_X86_64,
    src = ".github/workflows/release_workflow_test.zig",
    imports = [
        ".github/workflows/release_publish_group.zig",
        ".github/workflows/release_served_readmes.zig",
        ".github/workflows/release_try.zig",
    ],
    data = {
        "workflows/release.yml": ".github/workflows/release.yml",
        "packages.bzl": "//release/readme_e2e:packages.bzl",
        "ci.md": "docs/ci.md",
    },
    busybox = "komira//tools/build/toolchains:busybox",
    zig = "komira//tools/build/toolchains:zig_next",
)

# The whole-set check of release.yml (.github/workflows/release_plan_expect_test.zig says what each case
# catches): `mopm-stage` builds //release:mopm_plan_expectation on the farm and, as the step right after
# `mopm stage`, runs `release_staged_verify expect` on the staged plan with it, with no condition and no
# ignored failure, and `beta-stage` and `prod-stage` need `mopm-stage`, so a set that is not every
# package on every platform stops before either registry is asked for a group. A build action.
zig_test(
    name = "release_plan_expect_cases",
    exec_compatible_with = LINUX_X86_64,
    src = ".github/workflows/release_plan_expect_test.zig",
    data = {"workflows/release.yml": ".github/workflows/release.yml"},
    busybox = "komira//tools/build/toolchains:busybox",
    zig = "komira//tools/build/toolchains:zig_next",
)

# The cases of the pull request's check on its two events (.github/workflows/pr_workflow_test.zig
# says what each catches): pr.yml runs the job `check`, the one required status check, on a pull
# request and on a merge group of the merge queue, with a concurrency group per merge group, the
# change base of each event and a bound below the queue's check timeout that docs/ci.md sets; no
# other workflow has a job `check`; and the job `group_watch` runs on every merge group alone and runs
# the group watch (tools/build/ci/group_watch) with its flags. A build action.
zig_test(
    name = "pr_workflow_cases",
    exec_compatible_with = LINUX_X86_64,
    src = ".github/workflows/pr_workflow_test.zig",
    data = dict(
        {"ci.md": "docs/ci.md"},
        **{"workflows/" + w.removeprefix(".github/workflows/"): w for w in WORKFLOWS}
    ),
    busybox = "komira//tools/build/toolchains:busybox",
    zig = "komira//tools/build/toolchains:zig_next",
)

# The cases of pypi.yml, the publish of the Python package's Linux x86_64 and macOS arm64 wheels
# (.github/workflows/pypi_workflow_contract.zig says what the contract of its text and its Linux jobs
# holds and pypi_macos_jobs_contract.zig what its macOS jobs hold; pypi_workflow_test.zig and
# pypi_macos_jobs_test.zig write each defect into the real text; pypi_workflow_run.zig and
# pypi_macos_jobs_run.zig play runs of it with pypi_workflow_play.zig): a push to main of code with
# release.yml's paths-ignore, one daily schedule and a manual run, one concurrency group per half that
# cancels no run, the nineteen jobs of the two wheels' two halves (the TestPyPI half on a push, the
# promotion to PyPI otherwise) with the exact gate, runner, needs, environment and permissions of each,
# the identity in the build and upload jobs alone, the farm in the build jobs alone, each record saved
# only after every TestPyPI smoke of its wheel passed and restored by its promotion alone, the size of
# the project printed on both indexes, and every action pinned; and runs played from the file for each
# event and each answer of the farm and the indexes (a push uploads to TestPyPI and never to PyPI, a push
# of documentation starts no run, the promotion uploads the newest version that passed and names a newer
# one that did not, a version on PyPI is not uploaded again, two waiting pushes leave the newer, a failed
# job is a red run naming it, and for every pair of a Linux and a macOS outcome each chain uploads and
# records what its own outcome says and the run is green exactly when both chains are). The independence
# of the two chains and the macOS build's own steps are //:release_macos_cases'. A build action.
zig_test(
    name = "pypi_workflow_cases",
    exec_compatible_with = LINUX_X86_64,
    src = ".github/workflows/pypi_workflow_test.zig",
    imports = [
        ".github/workflows/pypi_macos_jobs_contract.zig",
        ".github/workflows/pypi_macos_jobs_run.zig",
        ".github/workflows/pypi_macos_jobs_test.zig",
        ".github/workflows/pypi_workflow_contract.zig",
        ".github/workflows/pypi_workflow_play.zig",
        ".github/workflows/pypi_workflow_run.zig",
        ".github/workflows/pypi_workflow_text.zig",
        ".github/workflows/wheel_user_test_job.zig",
    ],
    data = {
        "workflows/pypi.yml": ".github/workflows/pypi.yml",
        "workflows/release.yml": ".github/workflows/release.yml",
    },
    busybox = "komira//tools/build/toolchains:busybox",
    zig = "komira//tools/build/toolchains:zig_next",
)

# The cases of npm.yml, the publish of the npm packages (.github/workflows/npm_workflow_test.zig says what
# each catches): a push to main of code alone, top-level permissions {}, the jobs build, test,
# build-macos-arm64, publish, smoke, staged-test, staged-test-macos-arm64 and promote on the hosted runner,
# each job's exact condition, needs, environment and permissions (the environment npm and its id-token for the
# publish and the promotion alone, the farm's for build, test, the macOS job and the two staged tests, nothing
# for the smoke), every job after the build gated on its output of release/npm_publish.txt, the set with the
# macOS package taken exactly when the macOS job succeeded and kept by that job alone after its install test,
# the publish command in the publish job alone, the staged tests' download of the published version and their
# examples against it, the promotion in the promote job alone after the smoke and both staged tests, no
# checkout or farm in the publish, the smoke or the promotion, and no token or secret. A build action.
zig_test(
    name = "npm_workflow_cases",
    exec_compatible_with = LINUX_X86_64,
    src = ".github/workflows/npm_workflow_test.zig",
    data = {"workflows/npm.yml": ".github/workflows/npm.yml"},
    busybox = "komira//tools/build/toolchains:busybox",
    zig = "komira//tools/build/toolchains:zig_next",
)

# The cases of the stamped builds that evaluate release/BUCK (.github/workflows/release_stamp_test.zig says
# what each catches): release/BUCK calls release_set, which fails a stamped evaluation of the file without
# the release's revision, run id and attempt, so every command of a workflow or a local action that builds
# a target of release, or of a package holding a target that depends on one, with komira.package_stamp passes
# the three values the way
# release.yml does; a new workflow is read too. A build action.
zig_test(
    name = "release_stamp_cases",
    exec_compatible_with = LINUX_X86_64,
    src = ".github/workflows/release_stamp_test.zig",
    data = dict(
        {
            "release_set.bzl": "//release:release_set.bzl",
            "release.BUCK": "//release:release_buck",
        },
        **dict(
            {"workflows/" + w.removeprefix(".github/workflows/"): w for w in WORKFLOWS},
            **{"actions/" + a.removeprefix(".github/actions/").replace("/action.yml", ".yml"): a for a in ACTIONS}
        )
    ),
    busybox = "komira//tools/build/toolchains:busybox",
    zig = "komira//tools/build/toolchains:zig_next",
)

# The cases of the macOS builds of the release workflows (.github/workflows/release_macos_test.zig
# says what each catches): macOS is built, configured and analysed only after the merge. The workflow
# release-macos.yml builds the macOS set on the farm, in a concurrency group of its own, and as its last
# step configures and analyses the macOS release set (bounded, through the buck2-farm action, after the
# daemon of a failed step is stopped), then runs that analysis beside its buildrules-query twin
# (`side_by_side --set macos`, its tools built before the macOS set), and release.yml holds no macOS job; pypi.yml's macOS jobs build
# only when TestPyPI lacks the wheel and share no needs, artifact or record with its Linux jobs; the
# builds hold up nothing; no workflow that runs on a pull request or a merge group names a macOS platform,
# with no line excepted; the check set holds no macOS build or macOS wheel target, and the set's
# definition is one list; the step before the analysis builds every //src library
# (//release:darwin_src_libs) for darwin-arm64 and is reported by name when it fails;
# release-macos-result's script, run for each result of the build job, passes only a build that
# succeeded. A build action.
zig_test(
    name = "release_macos_cases",
    exec_compatible_with = LINUX_X86_64,
    src = ".github/workflows/release_macos_test.zig",
    imports = [
        ".github/workflows/release_macos_harness_test.zig",
        ".github/workflows/release_macos_result_test.zig",
        ".github/workflows/release_macos_src_test.zig",
    ],
    data = dict(
        {
            "packages.bzl": "//release/readme_e2e:packages.bzl",
            "darwin_libs.bzl": "//release:darwin_libs.bzl",
            "release.BUCK": "//release:release_buck",
            "ci_roots": "//ci:root_files",
        },
        **{"workflows/" + w.removeprefix(".github/workflows/"): w for w in WORKFLOWS}
    ),
    busybox = "komira//tools/build/toolchains:busybox",
    zig = "komira//tools/build/toolchains:zig_next",
)

# The cases of the buck2-farm action (.github/actions/buck2-farm/action_test.zig
# says what each catches): action.yml's shape, and its two run lines run
# end to end over recorded buck2 output with the real //tools/build/ci:assert_remote:
# each step runs buck2 once, and a run that failed, a cut connection to the
# farm or a job the farm failed to start included, fails the step. They also
# hold pr.yml's step bounds under its job's, and the job's under the merge
# queue's check timeout that docs/ci.md gives.
zig_test(
    name = "buck2_farm_cases",
    exec_compatible_with = LINUX_X86_64,
    src = ".github/actions/buck2-farm/action_test.zig",
    data = {
        "action.yml": ".github/actions/buck2-farm/action.yml",
        "ci.md": "docs/ci.md",
        "pr.yml": ".github/workflows/pr.yml",
        "fixtures": "//tools/build/ci:assert_remote_fixtures",
    },
    exec_tools = {
        "ASSERT_REMOTE": "//tools/build/ci:assert_remote",
        "STAND_IN_BUCK2": "//tools/build/ci:stand_in_buck2",
    },
    busybox = "komira//tools/build/toolchains:busybox",
    zig = "komira//tools/build/toolchains:zig_next",
)

# The cases of corpus.yml, the engine's reading of the build files after each merge
# (.github/workflows/corpus_workflow_test.zig says what each catches): a push to main alone, check-corpus
# run from the pinned buildrules release against Buck2's uquery with --listed docs/corpus-differences.md and
# without --allow-empty, in a step that fails the run when it fails. A build action.
zig_test(
    name = "corpus_workflow_cases",
    exec_compatible_with = LINUX_X86_64,
    src = ".github/workflows/corpus_workflow_test.zig",
    data = {"workflows/corpus.yml": ".github/workflows/corpus.yml"},
    busybox = "komira//tools/build/toolchains:busybox",
    zig = "komira//tools/build/toolchains:zig_next",
)

workflow_lint(
    name = "workflow_lint",
    srcs = WORKFLOWS,
    config = ".github/actionlint.yaml",
)

action_pins(
    name = "action_pins",
    srcs = WORKFLOWS + ACTIONS,
)

no_endpoint(
    name = "no_endpoint",
    # Every committed buckconfig. The example is not one: it spells the keys, with
    # example.* addresses, so it is only searched for addresses.
    buckconfigs = [".buckconfig", "tools/build/consumer.buckconfig"],
    gitignore = ".gitignore",
    srcs = [".buckconfig.local.example"] + WORKFLOWS + ACTIONS,
)

# The README e2e covers every package moved to mopm (tools/build/readme_e2e/README.md):
# a `src/<name>/mopm.toml` with no target in //release/readme_e2e/verify fails this
# target's analysis, naming the package, and so does a target for a package that has
# none. The paths are those of the cell's root doc_tree, which holds every file.
# Analysed and never built: the e2e targets it names are not built here.
[readme_e2e_complete(
    name = "readme_e2e_complete",
    covered = sorted(README_E2E_PACKAGES.keys()),
    excluded = [p for p, _ in EXCLUDED],
    first_mopm_with_overlay = README_E2E_FIRST_MOPM_WITH_OVERLAY,
    mopm = README_E2E_MOPM,
    targets = ["//release/readme_e2e/verify:" + name for name in sorted(README_E2E_PACKAGES.keys())],
    tree = ":doc_tree",
) for _ in [1] if docs_checked()]

# The layout of src/ (tools/build/lint/defs.bzl, src_layout): src/<name> holds
# what komira ships; a package that exists only to test others is
# src/tests/<kind>/<name> (e2e, conformance, helpers; docs/architecture.md
# says which). So a *_e2e, *_loopback or *_conformance package directly
# under src/ fails the build, and so does a komira_test_* one `shipped` does
# not name. The packages are read from the build graph (every BUCK file under
# src/), so a new one is checked with no edit here. `map` is the module map:
# every one of those packages has exactly one row there, and no row names a
# directory that is not a package, so a new, moved or deleted package fails
# here until the map says so. The rows of each table of the map are in name
# order, so two changes that each add a package edit different lines.
# Declared in every checkout, so a repository using komira as a cell builds
# it by name.
src_layout(
    name = "src_layout",
    map = "docs/architecture.md",
    # The test libraries komira ships, directly under src/ (the harnesses
    # under src/tests/helpers build on them).
    shipped = [
        "test_run_id",
        "test_verdict",
    ],
)

# The design docs and the docs index (tools/build/lint/defs.bzl,
# design_index): every docs/design/*.md is linked from docs/index.md, so a
# design doc that lands without its row fails the build. Declared in every
# checkout, so a repository using komira as a cell builds it by name.
design_index(
    name = "design_index",
    docs = glob(["docs/design/*.md"]),
    index = "docs/index.md",
)

# The shell lints of the tests cell (tools/build/tests: run_tests.sh and
# the scripts it runs). `//...` does not reach into another cell, so this
# target names them: `./buck2 build //...` fails on a finding in a test
# script as in any other. A repository using komira as a cell has no
# `tests` cell, so there the list is empty and the target is not declared.
# A package of the tests cell that holds a shell script declares its
# shell_lint and is named here.
_TESTS_LINTS = [
    "tests//:shell_lint",
    "tests//functional/darwin:shell_lint",
    "tests//functional/install_gate:shell_lint",
    "tests//functional/platform_table:shell_lint",
    "tests//golden:shell_lint",
] if read_root_config("cells", "tests") else []

[lint_suite(
    name = "tests_lints",
    lints = _TESTS_LINTS,
) for _ in _TESTS_LINTS[:1]]

# The greens of the tests cell that the aggregate `//ci:pr` does not hold: it
# holds the checks of this cell and of `tests//functional/...` (rules.bzl
# UNIVERSE in tools/build/ci), so a target of tests//negative or tests//src that must build, beside the
# planted defects it serves, is named here, through its package's
# target_suite (a package's sub-targets need one too, and a suite in the same
# package names them with no visibility to grant). Not declared where there
# is no tests cell.
[target_suite(
    name = "tests_greens",
    targets = [
        "tests//negative/coverage:greens",
        "tests//src/tests/coverage:greens",
    ],
    # The coverage fixtures exist on linux x86_64 only (limit `coverage-linux-x86-64`).
    target_compatible_with = LINUX_X86_64,  # komira-limit:coverage-linux-x86-64
) for _ in _TESTS_LINTS[:1]]

# The repository's documentation: every relative link and #anchor in every
# Markdown file resolves (tools/build/lint/defs.bzl, markdown_docs), so
# `./buck2 build //...` fails on a dead link. The tree is the whole
# repository: `:doc_tree`, which every package's rules declare and which
# collects its subpackages' (tools/build/lint/doc_tree.bzl), the dotfiles
# here that a glob skips, and the tests cell's tree. No BUCK file names its
# package's files for this. The toolchains cell is not in it: it is one BUCK
# file, the template a consuming repository copies, whose targets test 7
# pins equal to a consumer's (test 17 requires it to hold no Markdown). A
# repository using komira as a cell has no `tests` cell, so there the target
# is not declared.
[markdown_docs(
    name = "docs",
    srcs = glob(["*.md"]),
    tree = [
        ".buckconfig",
        ".buckconfig.local.example",
        ".gitignore",
    ] + glob([".github/**"]),
    packages = [":doc_tree"],
    # A directory source does not descend into another cell.
    cells = {"tools/build/tests": "tests//:doc_tree"},
    unchecked = [
        # A copy of mopm's spec, byte for byte: its links are to mopm's files.
        "tools/build/mojo/spec/build-settings.md",
        # The planted dead links of test 17.
        "tools/build/tests/negative/doc_links/dead.md",
    ],
) for _ in _TESTS_LINTS[:1]]

# Retired names: a package or type that was renamed may appear only in a
# dated history note (a line carrying a YYYY-MM-DD date). The tree is every
# file of the cell (`:doc_tree`) plus the dotfiles a glob skips. Each name is
# spelt in parts so this file does not hold it. `unchecked` leaves out a
# fixture that must hold a retired name and cannot carry a date.
[retired_names(
    name = "retired_names",
    names = [
        "kci" + "_contract",
        "kci" + "_stage" + "_graph",
        "Stage" + "Graph",
        # The package of the superseded one-library plan for komira's C
        # (docs/design/native_packaging.md).
        "komira" + "_native",
        # A comptime core count is the core count of the build worker that
        # compiled the package, not of the machine the program runs on
        # (komira-ai/komira#994). Query std.sys.num_physical_cores() at run
        # time instead.
        "NUM" + "_CORES",
    ],
    srcs = [".buckconfig.local.example"] + glob([".github/**"]),
    tree = ":doc_tree",
    # The metadata of the release-order fixture that requires that package
    # (tools/build/package/BUCK), so that its exemption cannot come back.
    unchecked = ["tools/build/package/release_order/requires_" + "komira" + "_native.json"],
) for _ in _TESTS_LINTS[:1]]

# Removed exports: libkomira ABI 2.0 has no call that runs SQL text or
# registers a table, and the Python, TypeScript and Mojo packages run frames
# only (SQL text runs in the SQL shell, src/sql_shell). The documents a user
# of libkomira or of a package reads, and the design docs and READMEs under
# docs/ and src/, may not name one of the calls that left them, except on a
# line that records the call as history and carries the date it was
# removed. The changelogs are not listed: they record which calls were
# removed. This target passing while they and other files of the cell hold
# the names is what shows `checked` narrows the tree.
[retired_names(
    name = "removed_exports",
    checked = [
        "docs/",
        "node/README.md",
        "node/docs/",
        "python/README.md",
        "python/docs/",
        "python/examples/README.md",
        "src/",
    ],
    names = [
        "BindError",
        "ParseError",
        "Session.register",
        "Session.sql",
        "addSqlBinding",
        "add_sql_binding",
        "komira.sql(",
        "komira_add_sql_binding",
        "komira_register_arrow_stream",
        "komira_register_csv",
        "komira_register_json",
        "komira_register_parquet",
        "komira_sql_stream",
        "registerCsv",
        "registerNdjson",
        "registerParquet",
        "register_csv",
        "register_json",
        "register_parquet",
    ],
    tree = ":doc_tree",
    # These four name live calls whose names hold a removed name as a
    # substring: sql_parquet_catalog's `register_parquet_table` (its README
    # and its row in docs/architecture.md), the SQL shell's and `sql_run`'s
    # `register_parquet` (src/sql_shell/README.md) and the test door's
    # `register_parquet` (src/tests/helpers/komira_so_door). A date would
    # mark a current call as history.
    unchecked = [
        "docs/architecture.md",
        "src/sql_parquet_catalog/README.md",
        "src/sql_shell/README.md",
        "src/tests/helpers/komira_so_door/README.md",
    ],
) for _ in _TESTS_LINTS[:1]]

# Test welding (tools/build/lint/test_weld.bzl): every tests/test_*.mojo under
# src/ is welded by a target, so it runs; and every package with a .mojo
# source welds a test. The exceptions are the rows of
# tests/known_untested.tsv, which only shrinks. The .mojo files are those of
# the cell (`:doc_tree`); what is welded is read from the build graph: the
# `test_srcs` of every mojo_library (mojo_proto_library's welded form is one)
# and the `main` of every mojo_test under src/, as the rules received them.
# Building this target checks nothing: `./buck2 bxl
# //tools/build/lint/test_weld.bxl:check -- --lint //:test_weld` checks it, and
# the pull request's check runs that (.github/workflows/pr.yml).
[test_weld(
    name = "test_weld",
    known_untested = "tests/known_untested.tsv",
    tree = ":doc_tree",
    welds = "//src/...",
) for _ in _TESTS_LINTS[:1]]

# README API coverage (tools/build/lint/readme_api_coverage.bzl; the rules and
# today's census: docs/readme_api_coverage.md): per package under src/ (not
# the test-only ones under src/tests/, which publish no API), the
# public API its __init__.mojo exports and which of it the README's examples
# (the welded [tests][readme] test) use. `[report]`, `[packages]` and
# `[symbols]` are the census. The tree is every file of the cell (`:doc_tree`).
# The ledger, tests/readme_api_exceptions.tsv, only shrinks: a malformed or
# repeated row, or one for a symbol no longer exported or used by its README
# now, fails the build. Report-only today: `enforce = True` makes every undocumented symbol
# without a ledger row a finding.
[readme_api_coverage(
    name = "readme_api_coverage",
    enforce = False,
    exceptions = "tests/readme_api_exceptions.tsv",
    tree = ":doc_tree",
) for _ in _TESTS_LINTS[:1]]

# The surface x capability matrix (tools/build/lint/surface_capability_matrix.bzl;
# the rules and today's census: docs/surface_capability_matrix.md): for every
# surface and every capability of the plan, the surface e2e test target that
# exercises it end to end (in src/tests/e2e/<surface>_e2e/, the sql surface's in src/sql_shell), or `-`. The
# ledger is tests/surface_capability_matrix.bzl, Starlark so the build graph
# resolves each named target (one that does not exist fails the build). It
# fails on a malformed or lying row (a duplicate pair, an unknown name, a
# target outside its surface's package or no test), on a capability not
# grounded in the plan constants of the files `grounding` names (or a
# constant of those families no capability or NOT_CAPABILITIES row names),
# and on fewer filled cells than `floor`. Raising the floor to the new count
# in the change that fills a cell, and never lowering it, is a review rule:
# the lint fails only below it. A missing cell is never a finding:
# `[report]` and `[matrix]` are the census.
[surface_capability_matrix(
    name = "surface_capability_matrix",
    capabilities = CAPABILITIES,
    floor = 87,
    grounding = {
        "src/arrow/src/arrow/write_target.mojo": ["WFMT_"],
        "src/plan_expr/expr.mojo": ["EXPR_"],
        "src/plan_expr/fs_descriptor_pod.mojo": ["FS_SCHEME_"],
        "src/plan_expr/udf_data.mojo": ["UDF_KIND_"],
        "src/plan_ir/logical_plan.mojo": ["PLAN_", "SOURCE_", "JOIN_"],
    },
    not_capabilities = NOT_CAPABILITIES,
    # The sql surface's end-to-end tests are src/sql_shell's sql_e2e libraries; every
    # other surface keeps src/tests/e2e/<surface>_e2e.
    packages = {"sql": "src/sql_shell"},
    rows = MATRIX,
    surfaces = SURFACES,
    tree = ":doc_tree",
) for _ in _TESTS_LINTS[:1]]

# The coverage census (tools/build/coverage/census.md): its default output,
# coverage_census.md, is the doc tools/build/coverage/census.sh renders from
# every package's coverage_census.tsv and coverage_held, found in
# `:doc_tree` (`--show-output` prints its path; it is not committed), and the
# build fails while a package the census measured at the 99% target does not
# hold it in its coverage_held.
[coverage_census(
    name = "coverage_census",
    tree = ":doc_tree",
) for _ in _TESTS_LINTS[:1]]

# The Mojo pointer rules (docs/design/mojo_safety_and_idioms.md, "What must
# always hold?"; tools/build/lint/defs.bzl, pointer_lint): over every .mojo
# file of the cell (`:doc_tree`), no wildcard origin outside an FFI module, no
# `unsafe_from_address=`, no partial move through a pointer, no `parallelize[`,
# no second declaration of libc read/open, and no public function of a library
# under src/ taking or returning a pointer. tests/pointer_lint_ffi.tsv lists
# the FFI modules (each holds a `# FFI-BOUNDARY:` comment); the sites that
# predate the lint are held, per rule and file with an exact count, in
# tests/pointer_lint_holds.tsv, which only shrinks.
[pointer_lint(
    name = "pointer_lint",
    ffi = "tests/pointer_lint_ffi.tsv",
    holds = "tests/pointer_lint_holds.tsv",
    tree = ":doc_tree",
) for _ in _TESTS_LINTS[:1]]

# A library never picks or starts a runtime
# (docs/design/work_stealing_runtime.md; tools/build/lint/runtime_choice_lint.bzl):
# no library file under src/ names a concrete runtime type in code, outside
# the packages of tests/runtime_choice_known.tsv, which only shrinks. The file
# sits beside the pointer lint's data files, outside tools/build/ (rules.bzl
# WIDEN): a change that removes a row selects these two lints and what depends
# on them, not the whole check set
# (tools/build/ci/runtime_choice_known_cases.bxl). Not read: async_rt, which
# defines the runtimes; the engine's entry points engine_runtime and sdk_exec,
# which build one; and app_entry, the komira entry point the build setting
# drives, which builds the runtime of the place the setting names
# (komira-ai/mopm docs/design/build-settings.md, "A library stays
# runtime-neutral").
_RUNTIME_ENTRY_POINTS = [
    "app_entry",
    "async_rt",
    "engine_runtime",
    "sdk_exec",
]

[runtime_choice_lint(
    name = "runtime_choice_lint",
    known = "tests/runtime_choice_known.tsv",
    not_read = _RUNTIME_ENTRY_POINTS,
    tree = ":doc_tree",
) for _ in _TESTS_LINTS[:1]]

# The same two lints over the sources no checkout holds: those of each library
# that is built from its generator's output and commits none (BUILT of
# tools/build/gen/built.bzl), each at `<package>/generated/<name>/`. Targets
# of their own, because a generator is built behind its conformance tests, which
# build engine libraries: the two lints above read the checkout and wait for
# nothing.
[(
    generated_tree(
        name = "mojo_tree",
        generated = built_outputs(),
        tree = ":doc_tree",
    ),
    pointer_lint(
        name = "pointer_lint_generated",
        ffi = "tests/pointer_lint_ffi.tsv",
        holds = "tests/pointer_lint_holds.tsv",
        tree = ":mojo_tree",
    ),
    runtime_choice_lint(
        name = "runtime_choice_lint_generated",
        known = "tests/runtime_choice_known.tsv",
        not_read = _RUNTIME_ENTRY_POINTS,
        tree = ":mojo_tree",
    ),
) for _ in _TESTS_LINTS[:1]]

# A task that any worker may run keeps no state of a thread
# (docs/design/work_stealing_runtime.md, "Thread safety in Mojo";
# tools/build/lint/steal_lint.bzl): over every .mojo file of the cell, no
# struct that declares StealableTask holds a field of a type of the design's
# deny list (a pointer or a borrow, a worker's or reactor's address, a
# per-core reactor, a borrowed erased handle, per-thread state), and none
# builds a borrowed erased handle. The list is the tool's,
# tools/build/lint/steal_lint.zig.
[steal_lint(
    name = "steal_lint",
    tree = ":doc_tree",
) for _ in _TESTS_LINTS[:1]]

# The public boundary (tools/build/lint/defs.bzl, public_boundary; the tool's
# tools/build/lint/public_boundary/src/rules.zig says what each rule matches): no file of
# the repository (the cell's `:doc_tree`, the dotfiles a glob skips, and the
# tests cell's tree) holds a date from `window_from` up to `public_from`, a
# home directory naming a person, a private or written-out network address, a
# URL host outside the reserved example names and
# tests/public_boundary_hosts.tsv, an email address outside the reserved
# example domains, or a commit id in prose, in its contents or (dates, home
# directories, deny-list words) its path. Binary data is not read; its path
# is. Nothing committed is upstream bytes (upstream sources are pinned
# downloads), so third_party/ is read whole. Not read: the toolchains cell's
# one BUCK file, the template a consuming repository copies byte for byte
# (test 7 pins its targets equal to a consumer's copy), which so cannot export
# itself to this target; review holds it. The findings a file must keep
# (fixtures, test vectors, planted defects) are held, per rule and file at an
# exact count, in tests/public_boundary_holds.tsv, which only shrinks.
# A repository that keeps words of its own out of this one passes a list of
# them, one per line, kept outside it: `-c komira_lint.public_boundary_deny=`
# a target or a path from the root (`.public_boundary_deny` is gitignored for
# it). No row may hold a word of that list, and no such list is committed here.
#
# The public history starts on 2026-09-01. Dates before 2025 in this tree are
# data (epochs, certificates, standards), so the window starts there. A
# narrower window would let a date through, so the values are pinned: loading
# this file fails if the window starts after 2025 or the history before
# 2026-09-01.
_PUBLIC_FROM = "2026-09-01"
_WINDOW_FROM = 2025

[fail("BUCK: public_boundary's window is from {} up to {}; the public rule's is from 2025 (or earlier) up to 2026-09-01 (or later), and a narrower window lets a date through".format(_WINDOW_FROM, _PUBLIC_FROM)) for _ in range(1) if _WINDOW_FROM > 2025 or _PUBLIC_FROM < "2026-09-01"]

[public_boundary(
    name = "public_boundary",
    cells = {"tools/build/tests": "tests//:doc_tree"},
    deny = read_root_config("komira_lint", "public_boundary_deny", None),
    holds = "tests/public_boundary_holds.tsv",
    hosts = "tests/public_boundary_hosts.tsv",
    # The tests cell's dotfile, which its doc_tree's glob skips.
    paths = {"tools/build/tests/.buckconfig": "tests//:buckconfig"},
    public_from = _PUBLIC_FROM,
    srcs = [".buckconfig", ".buckconfig.local.example", ".gitignore"] + glob([".github/**"]),
    tree = ":doc_tree",
    window_from = _WINDOW_FROM,
) for _ in _TESTS_LINTS[:1]]

# The limits of the build (tools/build/platforms/README.md, "Limits, and the
# golden"; the rule is tools/build/platforms/limits/limits.bzl): every place
# the build says it builds for one platform only carries a `komira-limit:<id>`
# marker naming a row of tools/build/platforms/limits.tsv, every row has a
# marker, and the rows are well formed, over every file of the repository but
# Markdown, the check's own directory (its sources and fixtures spell
# both) and the files of targets.bxl's twin and its fixtures, which read the
# attribute as data of a buildrules query and declare no limit
# (tools/build/ci/query/README.md).
# Whether a row's retiring PR has merged is the platform table's check, which
# reads git (tests//functional/platform_table).
limits(
    name = "limits",
    cells = {"tools/build/tests": "tests//:doc_tree"},
    exclude = [
        "tools/build/ci/query/cases_test.zig",
        "tools/build/ci/query/roots.zig",
        "tools/build/ci/query/roots_test.zig",
        "tools/build/ci/query/testdata/",
        "tools/build/platforms/limits/",
    ],
    limits = "tools/build/platforms/limits.tsv",
    srcs = [".buckconfig", ".buckconfig.local.example", ".gitignore"] + glob([".github/**"]),
    tree = ":doc_tree",
)

# No Python outside the Python surface (the graph check python_closure,
# tools/build/selftest/graph/python_closure.zig says what it refuses): no
# target of `//...` or `tests//functional/...` whose closure (every kind of
# dependency) holds a target under third_party/python/ or
# tools/build/python/, a Python rule or a `.py` source; no `.py` file in the
# repository; no release textproto or GitHub workflow that runs Python. Building
# it checks nothing: .github/workflows/pr.yml runs `./buck2 bxl
# //tools/build/selftest/graph/checks.bxl:check -- --check //:python_closure`,
# as it does for every graph_check.
#
# The allowlist, tests/python_closure_allowlist.bzl: the Python surface
# (the binding tests and the Python package, python/) and the ceiling,
# every finding allowed today, which only shrinks.
[graph_check(
    name = "python_closure",
    check = "python_closure",
    checker = "//tools/build/selftest/graph:graph_checks",
    targets = ["//...", "tests//functional/..."],
    trees = {
        "": "//:doc_tree",
        "tools/build/tests/": "tests//:doc_tree",
    },
    srcs = [".buckconfig", ".buckconfig.local.example", ".gitignore"] + glob([".github/**"]),
    surface = PYTHON_SURFACE,
    ceiling = PYTHON_CEILING,
) for _ in _TESTS_LINTS[:1]]
