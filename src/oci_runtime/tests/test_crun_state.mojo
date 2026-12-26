# =============================================================================
# oci_runtime/tests/test_crun_state.mojo — reading what `crun state` prints.
# =============================================================================
#
# Holds that tests/fixtures/crun_state_running.json, a running container's
# state in the members `crun state` prints (the runtime spec's state and
# `crun`'s `rootfs`, `created`, `owner`, `annotations`), parses to its pid,
# id, status and bundle; that the compact state of jobscheduler's stand-in
# `crun` (`tests/bin/fake_crun.rs`) and a state of `pid` alone parse, as the
# Rust driver reads them; that a pid from 0 to 2^64 - 1 is read exactly;
# and that what the Rust driver refuses is refused `BAD_STATE` with the text
# in the message: no JSON, no object, no pid, a pid that is a string, a
# fraction, an exponent, negative, null or past 64 bits. Holds too that an
# `id`, `status` or `bundle` that is not a string is taken as absent, as the
# Rust driver, which reads the pid alone, reads such a state, and that of a
# member named twice the last is read, as `serde_json` reads it.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from oci_runtime import (
    OciRuntimeError,
    OciRuntimeErrorKind,
    parse_state,
)

comptime _RUNNING = "src/oci_runtime/tests/fixtures/crun_state_running.json"


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _refusal(text: String) raises -> OciRuntimeError:
    try:
        _ = parse_state(text)
    except e:
        return e^
    raise Error(String("the state was read: ", text))


def test_a_running_containers_state_parses() raises:
    var state = parse_state(_read(_RUNNING))
    assert_equal(state.pid, 48213)
    assert_equal(state.id.value(), "lease-1-2")
    assert_equal(state.status.value(), "running")
    assert_equal(state.bundle.value(), "/scratch/lease-1-2/bundle")


def test_the_stand_in_crun_state_and_a_pid_alone_parse() raises:
    var stand_in = parse_state('{"id":"x","pid":7,"status":"running"}\n')
    assert_equal(stand_in.pid, 7)
    assert_equal(stand_in.id.value(), "x")
    assert_equal(stand_in.status.value(), "running")
    assert_false(Bool(stand_in.bundle))
    var stopped = parse_state('{"pid": 0}')
    assert_equal(stopped.pid, 0)
    assert_false(Bool(stopped.id))
    assert_false(Bool(stopped.status))
    assert_false(Bool(stopped.bundle))
    var top = parse_state('{"pid": 18446744073709551615}')
    assert_equal(top.pid, UInt64.MAX)


def test_text_without_a_whole_number_pid_is_refused() raises:
    var texts: List[String] = [
        "",
        "not json",
        "[1]",
        '"pid"',
        '{"id": "x"}',
        '{"pid": "5"}',
        '{"pid": 1.5}',
        '{"pid": 1e3}',
        '{"pid": -1}',
        '{"pid": null}',
        '{"pid": 18446744073709551616}',
        '{"pid": 1} trailing',
    ]
    var whys: List[String] = [
        "no JSON object",
        "no JSON object",
        "no JSON object",
        "no JSON object",
        "no pid",
        "no pid",
        "no pid",
        "no pid",
        "no pid",
        "no pid",
        "no pid",
        "no JSON object",
    ]
    for i in range(len(texts)):
        var e = _refusal(texts[i])
        assert_true(e.kind == OciRuntimeErrorKind.BAD_STATE, texts[i])
        assert_equal(
            String(e),
            String("oci_runtime: crun state: ", whys[i], " in '", texts[i], "'"),
        )


def test_the_message_holds_the_text_without_its_surrounding_space() raises:
    var e = _refusal('  {"id": "x"}\n')
    assert_equal(String(e), "oci_runtime: crun state: no pid in '{\"id\": \"x\"}'")


def test_an_id_status_or_bundle_that_is_not_a_string_is_taken_as_absent() raises:
    var state = parse_state('{"pid": 3, "id": 5, "status": null, "bundle": []}')
    assert_equal(state.pid, 3)
    assert_false(Bool(state.id))
    assert_false(Bool(state.status))
    assert_false(Bool(state.bundle))


def test_of_a_member_named_twice_the_last_is_read() raises:
    var state = parse_state(
        '{"pid": 1, "id": "a", "status": 2, "pid": 2, "id": "b", "status": "running"}'
    )
    assert_equal(state.pid, 2)
    assert_equal(state.id.value(), "b")
    assert_equal(state.status.value(), "running")
    # The last `pid` is the one judged: a whole number before it does not
    # stand in for one that is not.
    var refused = False
    try:
        _ = parse_state('{"pid": 7, "pid": "7"}')
    except e:
        refused = True
        assert_equal(String(e), """oci_runtime: crun state: no pid in '{"pid": 7, "pid": "7"}'""")
    assert_true(refused, "a last pid that is a string was refused")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
