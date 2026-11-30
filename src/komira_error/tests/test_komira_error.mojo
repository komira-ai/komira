"""komira_error: the stage table, the stages' names, and the error's fields.

What it holds:
- `stage_of` gives each library step its stage, and with no step (or an unknown
  one) a `PLAN_WIRE_*` code PARSE and any other code, or none, SETUP;
- each stage writes its own name, and stages compare by value;
- a `KomiraError` keeps every field it is given, defaults the optional ones to
  none, and writes its message and nothing else;
- the error is raised and caught by type, and reaches a plain `raises` caller as
  the text of its message.
"""

from komira_error import (
    ARGUMENT_INVALID,
    COLUMN_NOT_FOUND,
    CONTEXT_NOT_CREATED,
    CPU_UNSUPPORTED,
    EXPRESSION_UNSUPPORTED,
    KomiraError,
    LIBRARY_NOT_LOADED,
    LIBRARY_VERSION_UNSUPPORTED,
    NAME_DUPLICATED,
    RESULT_NOT_READ,
    Stage,
    stage_of,
)
from std.testing import TestSuite, assert_equal, assert_false, assert_true


def _name(stage: Stage) -> String:
    return String(stage)


def test_each_step_has_its_stage() raises:
    assert_true(stage_of(String("parse"), None) == Stage.PARSE)
    assert_true(stage_of(String("bind"), String("SQL_BIND_ERROR")) == Stage.BIND)
    assert_true(stage_of(String("optimize"), None) == Stage.OPTIMIZE)
    assert_true(stage_of(String("lower"), String("LOWERING_SINK_UNSERVED")) == Stage.PHYSICAL_PLAN)
    assert_true(stage_of(String("execute"), String("MEMORY_BUDGET_EXCEEDED")) == Stage.RUNTIME)


def test_the_step_wins_over_a_plan_code() raises:
    assert_true(stage_of(String("bind"), String("PLAN_WIRE_MALFORMED")) == Stage.BIND)


def test_no_step_reads_the_code() raises:
    assert_true(stage_of(None, String("PLAN_WIRE_MALFORMED")) == Stage.PARSE)
    assert_true(stage_of(None, String("PLAN_WIRE_UNSUPPORTED_UDF")) == Stage.PARSE)
    assert_true(stage_of(None, String("PLAN_SCAN")) == Stage.SETUP)
    assert_true(stage_of(None, String("CODEC_LIBRARY_MISSING")) == Stage.SETUP)
    assert_true(stage_of(None, None) == Stage.SETUP)


def test_an_unknown_step_reads_the_code() raises:
    assert_true(stage_of(String("verify"), String("PLAN_WIRE_MALFORMED")) == Stage.PARSE)
    assert_true(stage_of(String("verify"), None) == Stage.SETUP)
    assert_true(stage_of(String(""), None) == Stage.SETUP)


def test_each_stage_writes_its_name() raises:
    assert_equal(_name(Stage.SETUP), "SETUP")
    assert_equal(_name(Stage.PARSE), "PARSE")
    assert_equal(_name(Stage.BIND), "BIND")
    assert_equal(_name(Stage.OPTIMIZE), "OPTIMIZE")
    assert_equal(_name(Stage.PHYSICAL_PLAN), "PHYSICAL_PLAN")
    assert_equal(_name(Stage.RUNTIME), "RUNTIME")


def test_stages_compare_by_value() raises:
    assert_true(Stage.RUNTIME == Stage(5))
    assert_false(Stage.RUNTIME == Stage.SETUP)
    assert_true(Stage.RUNTIME != Stage.PARSE)


def test_the_codes_are_their_own_names() raises:
    assert_equal(String(ARGUMENT_INVALID), "ARGUMENT_INVALID")
    assert_equal(String(COLUMN_NOT_FOUND), "COLUMN_NOT_FOUND")
    assert_equal(String(CONTEXT_NOT_CREATED), "CONTEXT_NOT_CREATED")
    assert_equal(String(CPU_UNSUPPORTED), "CPU_UNSUPPORTED")
    assert_equal(String(EXPRESSION_UNSUPPORTED), "EXPRESSION_UNSUPPORTED")
    assert_equal(String(LIBRARY_NOT_LOADED), "LIBRARY_NOT_LOADED")
    assert_equal(String(LIBRARY_VERSION_UNSUPPORTED), "LIBRARY_VERSION_UNSUPPORTED")
    assert_equal(String(NAME_DUPLICATED), "NAME_DUPLICATED")
    assert_equal(String(RESULT_NOT_READ), "RESULT_NOT_READ")


def test_an_error_keeps_its_fields() raises:
    var e = KomiraError(
        Stage.PARSE,
        "parse: SQL syntax error: unexpected end at line 1, column 8",
        code=String("SQL_SYNTAX_ERROR"),
        step=String("parse"),
        status=-3,
    )
    assert_true(e.stage == Stage.PARSE)
    assert_equal(e.code.value(), "SQL_SYNTAX_ERROR")
    assert_equal(e.step.value(), "parse")
    assert_equal(e.status.value(), -3)
    assert_equal(e.message, "parse: SQL syntax error: unexpected end at line 1, column 8")
    assert_equal(String(e), "parse: SQL syntax error: unexpected end at line 1, column 8")


def test_the_optional_fields_default_to_none() raises:
    var e = KomiraError(Stage.SETUP, "threads must be at least 1, not 0")
    assert_false(Bool(e.code))
    assert_false(Bool(e.step))
    assert_false(Bool(e.status))
    assert_equal(String(e), "threads must be at least 1, not 0")


def _refuse() raises KomiraError:
    raise KomiraError(Stage.RUNTIME, "execute: out of memory", code=String("MEMORY_BUDGET_EXCEEDED"), step=String("execute"), status=-3)


def _plain() raises:
    _refuse()


def test_a_raised_error_is_caught_by_type() raises:
    var stage = Stage.SETUP
    var code = String("")
    try:
        _refuse()
    except e:
        stage = e.stage
        code = e.code.value()
    assert_true(stage == Stage.RUNTIME)
    assert_equal(code, "MEMORY_BUDGET_EXCEEDED")


def test_a_plain_caller_sees_the_message() raises:
    var text = String("")
    try:
        _plain()
    except e:
        text = String(e)
    assert_equal(text, "execute: out of memory")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
