"""The time limit of a `mojo_test` under `buck2 test` (`gate mojo --deadline-s`,
tools/build/run).

buck2 runs a test that gives ExternalRunnerTestInfo (every test rule here)
through its test runner, which gives each test a timeout: the runner's
`--timeout`, 600 s unless `buck2 test <targets> -- --timeout <s>` sets another.
buck2 sends it to the executor as the action's timeout (buck2's `[test]
timeout_default_s` is the timeout of InternalRunnerTestInfo tests, and does not
reach these). A remote executor stops the action there, and buck2 then reports
an ordinary failure, with no word of the timeout; the test's output, which its
runner holds until the test exits, is lost with it. So the gate kills a
mojo_test TEST_LIMIT_MARGIN_S seconds earlier and says so (`TEST TIME LIMIT: killed <label> after <n> s, ...`).

The runner's `--timeout` is a command-line argument, which no rule can read,
so the root cell's `[komira] test_timeout_s` states it (600, buck2's default,
when unset); with `-- --timeout <s>`, pass `-c komira.test_timeout_s=<s>`
too. The `mojo_test` macro reads the key when the BUCK file is loaded (a rule
cannot read configuration) and passes it as `test_timeout_s`; a BUCK file may
not set it. A library's `test_srcs` are build actions, not tests: buck2 gives
them no timeout, and this limit does not apply to them: their own is the
hang limit at the end of this file (README.md, "Time limits"). A build
self-test scenario's budget is test_timeout_s less TEST_LIMIT_MARGIN_S too,
counted in its own time (tools/build/selftest/README.md, "Time limits").
"""

# The `--timeout` of buck2's test runner when `buck2 test` passes none.
BUCK2_TEST_RUNNER_TIMEOUT_S = 600

# How long before the runner's timeout the gate kills the test: the time the
# action spends around the test itself (staging its tree, the gate's report,
# the kill's 10 s grace), with room to spare.
TEST_LIMIT_MARGIN_S = 60

def test_timeout_s():
    """`[komira] test_timeout_s` of the root cell: the runner's timeout."""
    raw = read_root_config("komira", "test_timeout_s", None)
    if raw == None:
        return BUCK2_TEST_RUNNER_TIMEOUT_S
    raw = raw.strip()
    if not regex_match("^[0-9]+$", raw):
        fail("[komira] test_timeout_s = {} is not a whole number of seconds".format(repr(raw)))
    timeout = int(raw)
    if timeout <= TEST_LIMIT_MARGIN_S:
        fail("[komira] test_timeout_s = {} must be over {} s: a mojo_test is stopped {} s before it".format(timeout, TEST_LIMIT_MARGIN_S, TEST_LIMIT_MARGIN_S))
    return timeout

def with_test_limit(test_rule):
    """`test_rule` (mojo_test_rule), given `test_timeout_s` from the config."""
    def call(**kwargs):
        if "test_timeout_s" in kwargs:
            fail("{}: test_timeout_s is [komira] test_timeout_s of the root .buckconfig; a BUCK file may not set it".format(kwargs.get("name", "?")))
        return test_rule(test_timeout_s = test_timeout_s(), **kwargs)
    return call

TEST_LIMIT_ATTRS = {
    # Set by the mojo_test macro; see with_test_limit.
    "test_timeout_s": attrs.int(),
}

def deadline_flags(ctx, label):
    """The gate's flags for the time limit (`gate mojo --deadline-s
    --runner-timeout-s`)."""
    timeout = ctx.attrs.test_timeout_s
    if timeout <= TEST_LIMIT_MARGIN_S:
        fail("{}: test_timeout_s = {} must be over {} s".format(label, timeout, TEST_LIMIT_MARGIN_S))
    return ["--deadline-s", str(timeout - TEST_LIMIT_MARGIN_S), "--runner-timeout-s", str(timeout)]

# ---- the hang limit of a welded test action ----------------------------------
#
# A library's `test_srcs` (and its README's examples, and a shared library's
# gate drivers) run as build actions, which buck2 gives no timeout. A test
# never waits on time (it waits on events), so one that loses an event would
# hold its worker forever. The gate stops it after a hang limit and says it
# hung. The limit is infrastructure, not a test's assertion: no test may lower
# it to pass, and a test that is merely slow raises it on its target.

# The default of `test_hang_limit_s`, in seconds.
DEFAULT_TEST_HANG_LIMIT_S = 1800

# The status of `gate mojo` for a test stopped by its hang limit
# (tools/build/run/mojo.zig, `hang_exit`).
TEST_HANG_EXIT = 125

HANG_LIMIT_ATTRS = {
    "test_hang_limit_s": attrs.int(default = DEFAULT_TEST_HANG_LIMIT_S),
}

def hang_limit_flags(where, seconds):
    """The gate's flag for a welded test's hang limit (`gate mojo
    --hang-limit-s`); `seconds` is `test_hang_limit_s`."""
    if seconds <= 0:
        fail("{}: test_hang_limit_s = {} must be a positive number of seconds".format(where, seconds))
    return ["--hang-limit-s", str(seconds)]
