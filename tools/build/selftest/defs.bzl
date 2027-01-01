"""The build system's self-test scenarios and graph checks.

docs/design/build_selftests.md is the design; README.md here says how to run
them.

`selftest_scenario` is a `buck2 test` target that drives buck2 from outside:
its command is the scenario's Zig binary itself, given the pinned buck2
release, and it runs on the client, from the project root. Every inner
command it issues runs under the scenario's own `--isolation-dir` (or in a
scratch tree) and with `-c komira_selftest.inner=true`, and every action an
inner build runs executes on the farm (the helper library checks that).

A scenario's time limit is its budget (`--budget-s`): `[komira]
test_timeout_s` less the margin a mojo_test keeps (tools/build/mojo/test_limit.bzl),
counted in the scenario's own time, so the time its inner commands wait in the
farm's queue is not counted (lib/budget.zig). Every scenario carries the test
label `selftest_scenario` (SCENARIO_LABEL): the pull request check runs the
scenarios in a `buck2 test` of their own, `--include selftest_scenario`, whose
runner timeout is over the step's bound, so the budget, not the runner's
timeout, is what stops a scenario; its other `buck2 test` passes
`--exclude selftest_scenario` (.github/workflows/pr.yml).

The recursion guard: `//tools/build/selftest:inner` is the config_setting of
`komira_selftest.inner=true`. Under it every scenario is incompatible (a
constraint no platform has), so an inner `//...` skips the scenarios instead
of running them a level deeper; and the scenario binary is given `--nested`,
which the helper library refuses, so a scenario that lost its
incompatibility under the key fails instead of driving buck2.

`graph_check` declares a BXL graph check (graph/checks.bxl): the check's name
and the targets it queries, as strings, never as dependencies, and its Zig
checker. .github/workflows/pr.yml runs the BXL for each graph_check; the checker runs over the facts the BXL collected as a build action.
python_closure and readme_coverage also read files (`trees`, doc_tree targets
as strings, and `srcs`); python_closure takes its allowlist (`surface`,
`ceiling`). libkomira_engine_free, libkomira_no_cycle and libkomira_forbidden_dep
take the labels of the shared library (`library`); the first also the engine's
(`engine`) and its allowlist (`allow`), the last the labels its build closure
may not hold (`forbid`).
"""

load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/mojo:test_limit.bzl", "TEST_LIMIT_MARGIN_S", "test_timeout_s")
load("@komira//tools/build/mojo:toolchain.bzl", "zig_exe")
load("@komira//tools/build/platforms:defs.bzl", "LINUX_X86_64")
load("@komira//tools/build/selftest/graph:graph_check_info.bzl", "GraphCheckInfo")

# Built with zig 0.15.2 (`:zig_next`); the executables are built behind the check
# that the pin is that release.
_ZIG = "komira//tools/build/toolchains:zig_next"
_ZIG_VERSION = "komira//tools/build/toolchains:zig_next_version"

_SELFTEST = "komira//tools/build/selftest"

# The test label of every scenario (see the docstring).
SCENARIO_LABEL = "selftest_scenario"

# The helper library's sources: every scenario's binary imports them, and
# `:lib` (their welded unit tests) gates every scenario's binary.
LIB_SRCS = [
    "lib/args.zig",
    "lib/budget.zig",
    "lib/budget_test.zig",
    "lib/consumer.zig",
    "lib/eventlog.zig",
    "lib/expect.zig",
    "lib/guard.zig",
    "lib/lib.zig",
    "lib/lib_test.zig",
    "lib/parse.zig",
    "lib/reds.zig",
    "lib/refusals.zig",
    "lib/runner.zig",
    "lib/scratch.zig",
    "lib/text.zig",
    "lib/whatran.zig",
]

def _unzst_impl(ctx):
    out = ctx.actions.declare_output(ctx.attrs.out)
    ctx.actions.run(
        cmd_args(ctx.attrs._unzst[RunInfo], ctx.attrs.src, out.as_output()),
        category = "unzst",
    )
    return [DefaultInfo(default_output = out), RunInfo(args = cmd_args(out))]

_unzst_rule = rule(
    impl = _unzst_impl,
    attrs = {
        "out": attrs.string(),
        "src": attrs.source(),
        "_unzst": attrs.exec_dep(default = _SELFTEST + ":unzst", providers = [RunInfo]),
    },
)

def _scenario_impl(ctx):
    command = cmd_args(
        ctx.attrs.scenario[RunInfo],
        "--scenario",
        ctx.label.name,
        "--buck2",
        ctx.attrs.buck2[DefaultInfo].default_outputs[0],
        "--buck2-zst",
        ctx.attrs.buck2_zst,
        "--expect",
        ctx.attrs.expect,
        "--budget-s",
        str(ctx.attrs.budget_s),
        ctx.attrs.guard_args,
    )
    return [
        DefaultInfo(),
        ExternalRunnerTestInfo(
            type = "custom",
            command = [command],
            labels = ctx.attrs.labels + [SCENARIO_LABEL],
            # A scenario reads the checkout (what it tests) and starts its
            # own daemons: it runs on the client, from the project root.
            # Every action of its inner builds runs on the farm.
            run_from_project_root = True,
            default_executor = CommandExecutorConfig(
                local_enabled = True,
                remote_enabled = False,
                use_limited_hybrid = False,
            ),
        ),
    ]

_SCENARIO_ATTRS = {
    "buck2": attrs.exec_dep(default = _SELFTEST + ":buck2"),
    # The release asset `buck2` is unpacked from: the guard holds its
    # sha256 to tools/buck2's pin.
    "buck2_zst": attrs.source(default = _SELFTEST + ":buck2.zst"),
    # The scenario's budget, in seconds of its own time: set by
    # `selftest_scenario` from the root config, never by hand.
    "budget_s": attrs.int(),
    "expect": attrs.enum(["remote", "local"], default = "remote"),
    # `--nested` under the recursion guard's config_setting, else
    # nothing: set by `selftest_scenario`, never by hand.
    "guard_args": attrs.list(attrs.string(), default = []),
    "labels": attrs.list(attrs.string(), default = []),
    "scenario": attrs.exec_dep(providers = [RunInfo]),
}

_scenario_rule = rule(
    impl = _scenario_impl,
    attrs = _SCENARIO_ATTRS,
)

# The same rule under a kind that holds `test`: the aggregate `//ci:pr` files a
# root of such a kind under ci/test_roots/ (tools/build/ci/ci_graph.bzl,
# is_test), so the pull request check's `buck2 test //ci:pr` runs it. A
# scenario of `_scenario_rule` is only built there.
_scenario_test = rule(
    impl = _scenario_impl,
    attrs = _SCENARIO_ATTRS,
)

def selftest_scenario(name, src = None, expect = "remote", labels = [], visibility = None, in_check = False):
    """One scenario: `<name>.zig` (or `src`) built with the helper library,
    and the test target `<name>` that runs it. With `in_check`, the pull
    request check runs it (`_scenario_test`); otherwise it only builds it."""
    zig_exe(
        name = name + "_bin",
        exec_compatible_with = LINUX_X86_64,
        src = src or name + ".zig",
        imports = LIB_SRCS,
        unit_tests = [_SELFTEST + ":lib", _ZIG_VERSION],
        busybox = "komira//tools/build/toolchains:busybox",
        zig = _ZIG,
    )
    (_scenario_test if in_check else _scenario_rule)(
        name = name,
        scenario = ":" + name + "_bin",
        expect = expect,
        labels = labels,
        budget_s = test_timeout_s() - TEST_LIMIT_MARGIN_S,
        guard_args = select({
            _SELFTEST + ":inner": ["--nested"],
            "DEFAULT": [],
        }),
        target_compatible_with = select({  # komira-limit:selftest-not-inner
            _SELFTEST + ":inner": [_SELFTEST + ":never"],
            "DEFAULT": [],
        }),
        visibility = visibility,
    )

def _graph_check_impl(ctx):
    return [
        DefaultInfo(),
        GraphCheckInfo(
            check = ctx.attrs.check,
            cell = ctx.label.cell,
            checker = ctx.attrs.checker[RunInfo],
            exec_compatible_with = LINUX_X86_64,
            label = str(ctx.label.raw_target()),
            targets = ctx.attrs.targets,
            trees = ctx.attrs.trees,
            files = {(ctx.label.package + "/" if ctx.label.package else "") + f.short_path: f for f in ctx.attrs.srcs},
            surface = ctx.attrs.surface,
            ceiling = ctx.attrs.ceiling,
            library = ctx.attrs.library,
            engine = ctx.attrs.engine,
            forbid = ctx.attrs.forbid,
            allow = ctx.attrs.allow,
        ),
    ]

graph_check_rule = rule(
    impl = _graph_check_impl,
    attrs = {
        "check": attrs.string(),
        "checker": attrs.exec_dep(providers = [RunInfo]),
        "targets": attrs.list(attrs.string(), default = []),
        # python_closure and readme_coverage: the doc_tree targets they read
        # the files of, as strings keyed by their cell's path in the
        # repository, and more files of this package (python_closure: the
        # dotfiles a doc_tree skips; readme_coverage: its ledger).
        "trees": attrs.dict(attrs.string(), attrs.string(), default = {}),
        "srcs": attrs.list(attrs.source(), default = []),
        # python_closure's allowlist (graph_checks.zig): package paths of
        # the Python surface, and the exact findings allowed today.
        "surface": attrs.list(attrs.string(), default = []),
        "ceiling": attrs.list(attrs.string(), default = []),
        # libkomira_engine_free, libkomira_no_cycle and libkomira_forbidden_dep:
        # the shared libraries whose loaders or build closure they read.
        # libkomira_engine_free: the libraries a loader may not link, and the
        # TSV of the tests that may (graph/libkomira_loads.zig).
        # libkomira_forbidden_dep: the labels a library's build closure may not
        # hold. Labels are strings, never dependencies.
        "library": attrs.list(attrs.string(), default = []),
        "engine": attrs.list(attrs.string(), default = []),
        "forbid": attrs.list(attrs.string(), default = []),
        "allow": attrs.option(attrs.source(), default = None),
    },
)

unzst = declares_docs(_unzst_rule)
graph_check = declares_docs(graph_check_rule)
