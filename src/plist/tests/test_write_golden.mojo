# =============================================================================
# plist/tests/test_write_golden.mojo — the writer's output equals hostkeeper's
# launchd plist goldens, byte for byte.
# =============================================================================
#
# tests/golden/ holds the three goldens of komira-ai/hostkeeper's
# `crates/hostkeeper-launchd/tests/golden/`, copied in: the daemon's own job
# (`daemon.plist`), a service package's job (`service.plist`, `KeepAlive` a
# dictionary of a dictionary) and a step's job (`step.plist`). Each is what
# hostkeeper's launchd writer writes for the job below; the values are those
# of that crate's tests, keys in the order the writer sets them.
#
# Holds that `write_plist_xml` of each job equals its golden byte for byte
# (the header, the tab indent, the line feeds, the key order), and that each
# golden reads back equal to its job.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from plist import PlistKind, PlistValue, read_plist, write_plist_xml


comptime _DIR = "src/plist/tests/golden/"


def _read(name: String) raises -> String:
    with open(String(_DIR, name), "r") as f:
        return f.read()


def _job(
    label: String,
    argv: List[String],
    var own: PlistValue,
    stdout: String,
    stderr: String,
) raises -> PlistValue:
    """A launchd job as hostkeeper's writer lays it out: `Label`,
    `ProgramArguments`, the job's own keys (the dictionary `own`, in order),
    then the two output paths."""
    var job = PlistValue(PlistKind.DICTIONARY)
    job.insert("Label", PlistValue(string=label))
    var args = PlistValue(PlistKind.ARRAY)
    for i in range(len(argv)):
        args.append(PlistValue(string=argv[i]))
    job.insert("ProgramArguments", args^)
    var keys = own.keys()
    for i in range(len(keys)):
        job.insert(keys[i], own.get(keys[i]).copy())
    job.insert("StandardOutPath", PlistValue(string=stdout))
    job.insert("StandardErrorPath", PlistValue(string=stderr))
    return job^


def _daemon() raises -> PlistValue:
    var own = PlistValue(PlistKind.DICTIONARY)
    own.insert("RunAtLoad", PlistValue(boolean=True))
    own.insert("KeepAlive", PlistValue(boolean=True))
    return _job(
        "dev.hostkeeper.hostkeeper",
        ["/usr/local/bin/hostkeeper", "daemon"],
        own^,
        "/var/log/hostkeeper/daemon.out.log",
        "/var/log/hostkeeper/daemon.err.log",
    )


def _service() raises -> PlistValue:
    var path_state = PlistValue(PlistKind.DICTIONARY)
    path_state.insert(
        "/var/lib/updater/hooks/hello/slots/a", PlistValue(boolean=True)
    )
    var keep_alive = PlistValue(PlistKind.DICTIONARY)
    keep_alive.insert("PathState", path_state^)
    var own = PlistValue(PlistKind.DICTIONARY)
    own.insert("RunAtLoad", PlistValue(boolean=False))
    own.insert("KeepAlive", keep_alive^)
    return _job(
        "hello.a",
        [
            "/var/lib/hostkeeper/packages/hello/current/bin/hello",
            "--port",
            "9310",
        ],
        own^,
        "/var/log/hello.a.out.log",
        "/var/log/hello.a.err.log",
    )


def _step() raises -> PlistValue:
    var label = "dev.hostkeeper.hostkeeper.step.web.cutover.7"
    var own = PlistValue(PlistKind.DICTIONARY)
    own.insert("RunAtLoad", PlistValue(boolean=True))
    own.insert("AbandonProcessGroup", PlistValue(boolean=False))
    return _job(
        label,
        [
            "/var/lib/hostkeeper/packages/web/current/bin/web",
            "update-hook",
            "cutover",
            "--params",
            "/var/lib/updater/state/web/params.toml",
        ],
        own^,
        String("/var/run/hostkeeper/steps/", label, "/stdout"),
        String("/var/run/hostkeeper/steps/", label, "/stderr"),
    )


def test_the_daemon_job_equals_its_golden() raises:
    assert_equal(write_plist_xml(_daemon()), _read("daemon.plist"))


def test_the_service_job_equals_its_golden() raises:
    assert_equal(write_plist_xml(_service()), _read("service.plist"))


def test_the_step_job_equals_its_golden() raises:
    assert_equal(write_plist_xml(_step()), _read("step.plist"))


def test_each_golden_reads_back_equal_to_its_job() raises:
    assert_true(read_plist(_read("daemon.plist").as_bytes()) == _daemon())
    assert_true(read_plist(_read("service.plist").as_bytes()) == _service())
    assert_true(read_plist(_read("step.plist").as_bytes()) == _step())


def test_the_written_keys_keep_the_order_they_were_set_in() raises:
    """The goldens' key order is the order the jobs set their keys, not byte
    order: `RunAtLoad` before `KeepAlive`, the output paths last."""
    var keys = read_plist(_read("service.plist").as_bytes()).keys()
    var want: List[String] = [
        "Label",
        "ProgramArguments",
        "RunAtLoad",
        "KeepAlive",
        "StandardOutPath",
        "StandardErrorPath",
    ]
    assert_equal(len(keys), len(want))
    for i in range(len(want)):
        assert_equal(keys[i], want[i])


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
