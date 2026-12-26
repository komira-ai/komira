# =============================================================================
# oci_runtime/tests/test_crun_args.mojo — the argument lists of `crun`.
# =============================================================================
#
# Holds that each command's list is the one jobscheduler's Rust driver runs
# `crun` with (`crates/js-contain/src/oci/crun.rs`, through the `runc`
# crate's option order: `--root`, `--debug`, `--log`, `--log-format json`,
# then the command): `run` of a lease, as `tests/oci_runner.rs` records it;
# a host lease's `run` with its `--pid-file` between the bundle and the id
# (`start_lock.rs`, as the `runc` crate places it); a helper's `run` with
# `--debug` and its log; the blocking `delete --force`, `state` and helper
# `run` with `--root` alone; `kill <id> <signal>`, the number as given; and
# `create --bundle` and `start` in the same form. Holds too what is refused
# before a list is made: a container id `crun` would refuse or read as an
# option, and a state folder, log, bundle or pid file that is relative,
# empty or holds a NUL byte, each by its kind and with the value in the
# message.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from oci_runtime import ContainerId, Crun, OciRuntimeError, OciRuntimeErrorKind


def _line(args: List[String]) -> String:
    var out = String()
    for i in range(len(args)):
        if i > 0:
            out += " "
        out += args[i]
    return out^


comptime _LEASE = "/scratch/lease-1-2"


def _client() raises -> Crun:
    """The driver's client of a lease: its state folder and its JSON log."""
    return Crun(
        String(_LEASE, "/crun"),
        Optional[String](String(_LEASE, "/crun.log")),
    )


def test_a_leases_run_is_the_rust_drivers_line() raises:
    var id = ContainerId("lease-1-2")
    assert_equal(
        _line(_client().run(id, String(_LEASE, "/bundle"))),
        String(
            "--root /scratch/lease-1-2/crun --log /scratch/lease-1-2/crun.log",
            " --log-format json run --bundle /scratch/lease-1-2/bundle lease-1-2",
        ),
    )


def test_a_kill_names_the_container_then_the_signal_number() raises:
    assert_equal(
        _line(_client().kill(ContainerId("c"), 15)),
        String(
            "--root /scratch/lease-1-2/crun --log /scratch/lease-1-2/crun.log",
            " --log-format json kill c 15",
        ),
    )
    assert_equal(_line(Crun("/s").kill(ContainerId("c"), 9)), "--root /s kill c 9")
    # The number as given, as the Rust driver passes it: `crun` judges it.
    assert_equal(_line(Crun("/s").kill(ContainerId("c"), 0)), "--root /s kill c 0")
    assert_equal(
        _line(Crun("/s").kill(ContainerId("c"), UInt32.MAX)),
        "--root /s kill c 4294967295",
    )


def test_a_host_leases_run_writes_its_pid_file_before_the_id() raises:
    var id = ContainerId("lease-1-2")
    var pid_file = Optional[String](String(_LEASE, "/crun.pid"))
    assert_equal(
        _line(_client().run(id, String(_LEASE, "/bundle"), pid_file)),
        String(
            "--root /scratch/lease-1-2/crun --log /scratch/lease-1-2/crun.log",
            " --log-format json run --bundle /scratch/lease-1-2/bundle",
            " --pid-file /scratch/lease-1-2/crun.pid lease-1-2",
        ),
    )
    assert_equal(
        _line(Crun("/s").create(id, "/b", Optional[String]("/p"))),
        "--root /s create --bundle /b --pid-file /p lease-1-2",
    )


def test_a_helpers_run_takes_debug_before_its_log() raises:
    var crun = Crun(
        "/scratch/lease-1-2/state",
        Optional[String]("/scratch/lease-1-2/state.log"),
        debug=True,
    )
    assert_equal(
        _line(crun.run(ContainerId("h"), "/scratch/lease-1-2/helper-unpack")),
        String(
            "--root /scratch/lease-1-2/state --debug",
            " --log /scratch/lease-1-2/state.log --log-format json",
            " run --bundle /scratch/lease-1-2/helper-unpack h",
        ),
    )
    # `--debug` with no log: the flag alone.
    assert_equal(
        _line(Crun("/s", debug=True).start(ContainerId("c"))),
        "--root /s --debug start c",
    )


def test_the_blocking_commands_take_the_state_folder_alone() raises:
    var crun = Crun("/scratch/lease-1-2/crun")
    var id = ContainerId("c")
    assert_equal(_line(crun.delete(id)), "--root /scratch/lease-1-2/crun delete --force c")
    assert_equal(_line(crun.state(id)), "--root /scratch/lease-1-2/crun state c")
    assert_equal(
        _line(crun.run(ContainerId("h"), "/scratch/lease-1-2/bundle")),
        "--root /scratch/lease-1-2/crun run --bundle /scratch/lease-1-2/bundle h",
    )


def test_create_and_start_split_a_run_in_two() raises:
    var crun = _client()
    var id = ContainerId("lease-1-2")
    assert_equal(
        _line(crun.create(id, "/scratch/lease-1-2/bundle")),
        String(
            "--root /scratch/lease-1-2/crun --log /scratch/lease-1-2/crun.log",
            " --log-format json create --bundle /scratch/lease-1-2/bundle lease-1-2",
        ),
    )
    assert_equal(
        _line(crun.start(id)),
        String(
            "--root /scratch/lease-1-2/crun --log /scratch/lease-1-2/crun.log",
            " --log-format json start lease-1-2",
        ),
    )
    # Each argument is one element: a path with a space stays whole.
    var spaced = Crun("/a b").create(id, "/c d")
    assert_equal(len(spaced), 6)
    assert_equal(spaced[1], "/a b")
    assert_equal(spaced[4], "/c d")


def test_ids_crun_would_refuse_or_read_as_an_option_are_refused() raises:
    var good: List[String] = ["c", "lease-1-2", "A_b.c+d", "0", "a..b", "x-"]
    for i in range(len(good)):
        assert_equal(ContainerId(good[i]).text(), good[i])
        assert_equal(String(ContainerId(good[i])), good[i])
    var bad: List[String] = ["", "-c", "--all", ".", "..", "a/b", "a b", "é", String("a", chr(0))]
    for i in range(len(bad)):
        var refused = False
        try:
            _ = ContainerId(bad[i])
        except e:
            refused = True
            assert_true(e.kind == OciRuntimeErrorKind.BAD_ID)
            assert_equal(
                String(e),
                String("oci_runtime: '", bad[i], "' is not a container id"),
            )
        assert_true(refused, String("'", bad[i], "' was refused"))


def _path_refusal(root: String, log: Optional[String]) raises -> OciRuntimeError:
    try:
        _ = Crun(root, log)
    except e:
        return e^
    raise Error(String("the state folder ", root, " was taken"))


def test_a_state_folder_log_bundle_or_pid_file_not_absolute_is_refused() raises:
    var e = _path_refusal("crun", None)
    assert_true(e.kind == OciRuntimeErrorKind.BAD_PATH)
    assert_equal(String(e), "oci_runtime: the state folder 'crun' is not an absolute path")
    e = _path_refusal("", None)
    assert_equal(String(e), "oci_runtime: the state folder '' is not an absolute path")
    e = _path_refusal("/s", Optional[String]("crun.log"))
    assert_equal(String(e), "oci_runtime: the log 'crun.log' is not an absolute path")
    e = _path_refusal(String("/s", chr(0), "x"), None)
    assert_true(e.kind == OciRuntimeErrorKind.BAD_PATH)
    assert_equal(
        String(e),
        String("oci_runtime: the state folder '/s", chr(0), "x' is not an absolute path"),
    )
    e = _path_refusal("/s", Optional[String](""))
    assert_equal(String(e), "oci_runtime: the log '' is not an absolute path")
    e = _path_refusal("/s", Optional[String](String("/l", chr(0))))
    assert_equal(String(e), String("oci_runtime: the log '/l", chr(0), "' is not an absolute path"))
    var refused = 0
    var crun = Crun("/s")
    var bundles: List[String] = ["bundle", "./bundle", "", String("/b", chr(0))]
    for i in range(len(bundles)):
        try:
            _ = crun.create(ContainerId("c"), bundles[i])
        except e:
            refused += 1
            assert_true(e.kind == OciRuntimeErrorKind.BAD_PATH)
            assert_equal(
                String(e),
                String("oci_runtime: the bundle '", bundles[i], "' is not an absolute path"),
            )
        try:
            _ = crun.run(ContainerId("c"), bundles[i])
        except e:
            refused += 1
    assert_equal(refused, 2 * len(bundles))
    # A pid file is held to the same rule, for create and for run.
    var pid_files: List[String] = ["crun.pid", "", String("/p", chr(0))]
    for i in range(len(pid_files)):
        try:
            _ = crun.run(ContainerId("c"), "/b", Optional[String](pid_files[i]))
        except e:
            refused += 1
            assert_equal(
                String(e),
                String("oci_runtime: the pid file '", pid_files[i], "' is not an absolute path"),
            )
        try:
            _ = crun.create(ContainerId("c"), "/b", Optional[String](pid_files[i]))
        except e:
            refused += 1
    assert_equal(refused, 2 * len(bundles) + 2 * len(pid_files))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
