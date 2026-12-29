"""The package takes no SQL text (docs/design/sql_frontend.md): with no
library,

- test_no_sql_error_class_is_public: `ParseError` and `BindError` are not in
  `komira.__all__` or `dir(komira)`, and reading either from the module raises
  Python's own `AttributeError` naming it, word for word;
- test_session_has_no_sql_method: a `Session` has none of `sql`,
  `register_parquet`, `register_csv`, `register_json`, `register` and
  `add_sql_binding`, on the class or through `getattr`;
- test_no_private_sql_runner: the private modules hold no SQL entry either:
  `komira._run` has no `run_sql`, and `komira._errors` defines neither class;
- test_parse_and_bind_refusals_are_komira_errors: a refusal of the engine at
  the parse or bind step, or with a SQL code, is a plain `KomiraError`, the
  class a frame's refusal with no other class has.

    test_no_sql.py
"""

import komira
from komira import _errors, _run

REMOVED_CLASSES = ["BindError", "ParseError"]

REMOVED_SESSION_METHODS = [
    "add_sql_binding",
    "register",
    "register_csv",
    "register_json",
    "register_parquet",
    "sql",
]


def attribute_error(read):
    try:
        read()
    except AttributeError as e:
        return str(e)
    raise AssertionError("the name was found")


def test_no_sql_error_class_is_public():
    for name in REMOVED_CLASSES:
        assert name not in komira.__all__, name
        assert name not in dir(komira), name
        assert not hasattr(komira, name), name
        got = attribute_error(lambda: getattr(komira, name))
        assert got == f"module 'komira' has no attribute '{name}'", got


def test_session_has_no_sql_method():
    for name in REMOVED_SESSION_METHODS:
        assert name not in vars(komira.Session), name
        assert not hasattr(komira.Session, name), name
        got = attribute_error(lambda: getattr(komira.Session, name))
        assert got == f"type object 'Session' has no attribute '{name}'", got


def test_no_private_sql_runner():
    assert not hasattr(_run, "run_sql")
    for name in REMOVED_CLASSES:
        assert not hasattr(_errors, name), name


def test_parse_and_bind_refusals_are_komira_errors():
    engine_refusal = -3
    for code, step in [
        ("SQL_SYNTAX_ERROR", "parse"),
        ("SQL_BIND_ERROR", "bind"),
        ("BIND_NAME_UNBOUND", "bind"),
        (None, "parse"),
        (None, "bind"),
    ]:
        got = _errors.error_class(engine_refusal, code, step)
        assert got is komira.KomiraError, (code, step, got)


if __name__ == "__main__":
    test_no_sql_error_class_is_public()
    test_session_has_no_sql_method()
    test_no_private_sql_runner()
    test_parse_and_bind_refusals_are_komira_errors()
