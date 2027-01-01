# komira_sql_stream_run on libkomira: the cancel and the progress of a SQL run
# under a caller's run handle.
#
# Each test runs on one session of the published libkomira, which has no table
# registered, and reads the statement's answer as an arrow Table and a refusal
# as komira_last_error's text, step and code (`SoRefusal`). A run that a cancel
# stopped answers status -6, and every other refusal -3.
#
# What each test proves (each through libkomira):
#   * test_a_fresh_control_answers_and_counts_every_segment: `select 1 as n`
#     under a fresh run handle answers its one row and leaves the handle's
#     progress at done == total, total above 0.
#   * test_a_cancelled_control_raises_the_named_error: the same statement under
#     a cancelled run handle is refused with status -6 and exactly
#     `QUERY_CANCELLED: execute: pipeline_exec: the query was cancelled: the
#     caller cancelled the run`, which is also the context's last error, with
#     step execute and code QUERY_CANCELLED; the progress stays at done == 0,
#     and the session answers the next query.
#   * test_a_bind_refusal_keeps_its_own_text: a statement over a table that is
#     not registered, under a cancelled run handle, is refused with status -3
#     (not -6) and a text that starts `bind: ` and is not the cancelled text,
#     with step bind and code SQL_BIND_ERROR.
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira_so_session import SoSession

# The values of src/so/abi/komira.tsv.
comptime KOMIRA_ERR_CANCELLED = -6
comptime KOMIRA_ERR_ENGINE = -3
comptime KOMIRA_STEP_BIND = 2
comptime KOMIRA_STEP_EXECUTE = 5
# The code the library gives a run a cancel stopped, and the text it leads with.
comptime QUERY_CANCELLED = "QUERY_CANCELLED"

comptime _CANCELLED = (
    "QUERY_CANCELLED: execute: pipeline_exec: the query was cancelled: the"
    " caller cancelled the run"
)


def test_a_fresh_control_answers_and_counts_every_segment() raises:
    var s = SoSession.open()
    var control = s.door.new_run()
    var result = s.sql(String("select 1 as n"), control)
    assert_equal(result.chunk(0).num_rows(), 1)
    var p = control.progress()
    assert_true(p.total > 0)
    assert_equal(p.done, p.total)


def test_a_cancelled_control_raises_the_named_error() raises:
    var s = SoSession.open()
    var control = s.door.new_run()
    control.cancel()
    var refusal = s.sql_refusal(String("select 1 as n"), control)
    assert_equal(refusal.message, String(_CANCELLED))
    assert_equal(refusal.status, KOMIRA_ERR_CANCELLED)
    assert_equal(control.progress().done, 0)
    var last = s.last_error()
    assert_equal(last.message, String(_CANCELLED))
    assert_equal(last.step, KOMIRA_STEP_EXECUTE)
    assert_equal(last.code, String(QUERY_CANCELLED))
    # The session answers the next query.
    var result = s.sql(String("select 1 as n"))
    assert_equal(result.chunk(0).num_rows(), 1)


def test_a_bind_refusal_keeps_its_own_text() raises:
    var s = SoSession.open()
    var control = s.door.new_run()
    control.cancel()
    var refusal = s.sql_refusal(String("select * from nosuch"), control)
    assert_true(refusal.message.startswith("bind: "), refusal.message)
    assert_false(refusal.message.startswith(String(QUERY_CANCELLED) + ": "))
    assert_equal(refusal.status, KOMIRA_ERR_ENGINE)
    assert_equal(refusal.step, KOMIRA_STEP_BIND)
    assert_equal(refusal.code, String("SQL_BIND_ERROR"))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
