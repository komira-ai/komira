"""The exception table (komira/_errors.py) on the stand-ins of fake_libkomira.c:

- on an ABI 1.12 stand-in, whose komira_plan_stream answers a plan holding
  `@@refuse <status> <step> [<code>]@@` with that status, step number and code
  (the stand-in reads the command between the `@@` of the plan's bytes, as
  fake_threads.c does; the bytes are no plan, which the stand-in does not
  decode):
  - every code of the table raises its class, with `status` -3, `code`, the
    message unchanged and `step` None when the refusal names no step;
  - the code is chosen before the step: SQL_NOT_SUPPORTED at the parse or the
    bind step is an UnsupportedOperation, with that step;
  - with no code, the step is kept and picks no class: the parse, bind,
    optimize, lower and execute steps are each a KomiraError with `step` set;
  - an unknown code is a plain KomiraError that keeps the code; an unknown
    step number is `step` None, and does not pick a class;
  - a status of -2 or -5 is a plain KomiraError whatever the code and step,
    which it still carries;
  - the memory budget's refusal, MEMORY_BUDGET_EXCEEDED, is a MemoryLimitError
    at the execute step, and the same code at another step is one too;
  - the codes of a database write (DATABASE_TABLE_EXISTS and five more) are a
    DatabaseError, which is also a ValueError, whether the refusal comes at a
    call or while the stream is read, and DATABASE_TYPE_UNSUPPORTED is an
    UnsupportedOperation;
  - a credential refusal is a CredentialsError with its code and the bind step;
  - the last error's code and step read as None when there is no error;
- on an ABI 1.3 stand-in, which has neither call: a refusal of the library's
  schema call (the stand-in's mode `capacity`, status -3, and `null_arg`,
  status -2) has `code` and `step` None and is a plain KomiraError, and a
  credential refusal a CredentialsError;
- every class is a KomiraError and a name of `komira.__all__`.

The codes of the SQL front end (SQL_CODES) name no class: the package takes no
SQL text, so a refusal with one of them, or with no code at the parse or bind
step, is a plain KomiraError that keeps its code and step (check_sql_codes,
check_sql_refusals).

    test_errors.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/fake_v1_12/libkomira.so` and `<dir>/fake_v1_3/libkomira.so` are the
stand-ins (`--runtime-dir`, which the rule passes, is not read). A process
holds one library, so the test clears the loader's record of the first before
it loads the second.
"""

import ctypes
import os
import sys

import komira
from komira import _errors, _native, _session

PARSE, BIND, OPTIMIZE, LOWER, EXECUTE = 1, 2, 3, 4, 5

# The table, written out here from the design (docs/design/credentials_and_writes.md,
# section 11): class name -> its codes.
TABLE = {
    "UnsupportedOperation": [
        "SQL_NOT_SUPPORTED",
        "STATEMENT_NOT_A_QUERY",
        "OPTIMIZE_UNRESOLVED_SCALAR",
        "LOWERING_UNCUTTABLE_NODE",
        "LOWERING_SCAN_NOT_TOTAL",
        "LOWERING_SINK_UNSERVED",
        "LOWERING_JOIN_UNSERVED",
        "LOWERING_WINDOW_UNSERVED",
        "LOWERING_UDF_UNSERVED",
        "SQL_STATEMENT_UNSUPPORTED",
        "COPY_OPTION_UNSUPPORTED",
        "COPY_FORMAT_NOT_INFERRED",
        "COPY_TYPE_UNSUPPORTED",
        "TABLE_TYPE_UNSUPPORTED",
        "COPY_COMPRESSION_UNSUPPORTED",
        "COPY_TARGET_EXISTS",
        "STORAGE_URL_REFUSED",
        "STORAGE_RANGE_NOT_SUPPORTED",
        "STORAGE_WRITE_UNSUPPORTED",
        "PLAN_URL_QUERY_REFUSED",
        "DATABASE_LOCATION_REFUSED",
        "DATABASE_PARTITION_UNSUPPORTED",
        "DATABASE_SNAPSHOT_UNAVAILABLE",
        "DATABASE_TYPE_UNSUPPORTED",
    ],
    # The refusals of a database write; the class is also a ValueError.
    "DatabaseError": [
        "DATABASE_CAST_FAILED",
        "DATABASE_COLUMN_MISMATCH",
        "DATABASE_COMMIT_UNKNOWN",
        "DATABASE_CONSTRAINT_VIOLATED",
        "DATABASE_PRIVILEGE_DENIED",
        "DATABASE_TABLE_EXISTS",
    ],
    # Named rows, so that a refusal at the bind step stays a KomiraError.
    "KomiraError": [
        "DATABASE_BUSY",
        "DATABASE_FILE_NOT_A_DATABASE",
        "DATABASE_PROTOCOL_UNSUPPORTED",
        "DATABASE_QUERY_NOT_ONE_RESULT",
        "DATABASE_SCHEMA_CHANGED",
        "DATABASE_SERVER_ERROR",
        "DATABASE_TABLE_AMBIGUOUS",
        "DATABASE_TABLE_NOT_FOUND",
        "DATABASE_VALUE_TYPE_MISMATCH",
        "DATABASE_VALUE_UNREPRESENTABLE",
    ],
    "MemoryLimitError": ["MEMORY_BUDGET_EXCEEDED"],
    "CredentialsError": [
        "DATABASE_AUTH_FAILED",
        "DATABASE_AUTH_METHOD_UNSUPPORTED",
        "CREDENTIAL_UNBOUND",
        "CREDENTIAL_NAME_CONFLICT",
        "CREDENTIAL_KIND_MISMATCH",
        "CREDENTIALS_NOT_FOUND",
        "CREDENTIALS_INVALID",
    ],
    "StorageError": [
        "STORAGE_REGION_UNKNOWN",
        "STORAGE_NOT_FOUND",
        "STORAGE_ACCESS_DENIED",
        "STORAGE_THROTTLED",
        "STORAGE_TRANSPORT",
        "STORAGE_MALFORMED",
        "STORAGE_OBJECT_CHANGED",
        "STORAGE_IO",
        "DATABASE_TLS_REQUIRED",
        "DATABASE_TLS_VERIFY_FAILED",
        "DATABASE_TRANSPORT",
    ],
}

# The codes of the SQL front end, which name no class.
SQL_CODES = [
    "BIND_NAME_UNBOUND",
    "BIND_NOT_A_CATALOG",
    "BIND_SCOPE_NOT_A_TABLE",
    "BIND_VIEW_NOT_A_QUERY",
    "SQL_BIND_ERROR",
    "SQL_SYNTAX_ERROR",
]

STEP_NAMES = {PARSE: "parse", BIND: "bind", OPTIMIZE: "optimize", LOWER: "lower", EXECUTE: "execute"}


def refusal(native, ctx, status, step, code=""):
    """The error komira_plan_stream raises when the stand-in refuses with
    `status`, step number `step` and `code`, and the message it carries."""
    text = "refuse {} {} {}".format(status, step, code).rstrip()
    message = "stand-in refusal status {} step {} code {}".format(status, step, code)
    try:
        native.plan_stream(ctx, b"@@" + text.encode() + b"@@")
    except komira.KomiraError as e:
        assert str(e) == message, str(e)
        assert e.status == status, e.status
        return e
    raise AssertionError("the stand-in did not refuse " + text)


def set_mode(native, mode):
    """Sets the stand-in's mode, which the answers of its schema call and its
    last error follow (fake_libkomira.c)."""
    fn = ctypes.CDLL(native.path).komira_fake_set_mode
    fn.restype, fn.argtypes = None, [ctypes.c_char_p]
    fn(mode.encode())


def check_classes():
    for name in list(TABLE) + ["LibraryLoadError", "UnsupportedCpuError"]:
        cls = getattr(_errors, name)
        assert issubclass(cls, komira.KomiraError), name
        assert name in komira.__all__, name
        assert getattr(komira, name) is cls, name
    assert "KomiraError" in komira.__all__
    assert set(_errors._CODE_CLASSES) == {code for codes in TABLE.values() for code in codes}
    # The function the loader calls, without a library.
    assert _errors.error_class(-3, None, "lower") is komira.KomiraError
    assert _errors.error_class(-3, None, None, komira.CredentialsError) is komira.CredentialsError
    assert _errors.error_class(-2, "SQL_SYNTAX_ERROR", "parse", komira.CredentialsError) is komira.KomiraError
    e = komira.KomiraError("m")
    assert (e.status, e.code, e.step) == (None, None, None)
    assert issubclass(komira.DatabaseError, ValueError)
    check_sql_codes()
    check_stream_failures()


def check_sql_codes():
    """The codes of the SQL front end, and the parse and bind steps with no
    code, pick no class: a refusal with one is a KomiraError, or the call's own
    class when it has one."""
    for name in ("BindError", "ParseError"):
        assert not hasattr(_errors, name), name
        assert name not in komira.__all__, name
    for code in SQL_CODES:
        assert code not in _errors._CODE_CLASSES, code
        assert _errors.error_class(-3, code, "bind") is komira.KomiraError, code
    assert _errors.error_class(-3, None, "parse") is komira.KomiraError
    assert _errors.error_class(-3, None, "bind") is komira.KomiraError
    assert _errors.error_class(-3, None, "bind", komira.CredentialsError) is komira.CredentialsError


def check_stream_failures():
    """The error of a stream that fails while it is read has the code and step
    of a database read's failure, and neither for any other failure."""
    text = "DATABASE_VALUE_TYPE_MISMATCH: read sqlite:/d/a.db table=t column=n: declared as 'INTEGER' (BIGINT)"
    for message, step in ((text, "execute"), ("execute: " + text, "execute"), ("bind: " + text, "bind")):
        e = _session._stream_failure(OSError(5, message))
        assert type(e) is komira.KomiraError, repr(e)
        assert str(e) == "[Errno 5] " + message, str(e)
        assert (e.status, e.code, e.step) == (None, "DATABASE_VALUE_TYPE_MISMATCH", step), (e.status, e.code, e.step)
    e = _session._stream_failure(OSError(5, "DATABASE_LOCATION_REFUSED: open sqlite:/d/a.db"))
    assert type(e) is komira.UnsupportedOperation and e.code == "DATABASE_LOCATION_REFUSED", repr(e)
    text = "DATABASE_CONSTRAINT_VIOLATED: write sqlite:/d/a.db table=t: row 3 broke a NOT NULL constraint"
    e = _session._stream_failure(OSError(5, text))
    assert type(e) is komira.DatabaseError and isinstance(e, ValueError), repr(e)
    assert (e.status, e.code, e.step) == (None, "DATABASE_CONSTRAINT_VIOLATED", "execute"), (e.status, e.code, e.step)
    for message in ("execute: the stand-in fails at batch 2", "MEMORY_BUDGET_EXCEEDED: Sort"):
        e = _session._stream_failure(OSError(5, message))
        assert type(e) is komira.KomiraError, repr(e)
        assert (e.status, e.code, e.step) == (None, None, None), (e.status, e.code, e.step)


def check_v1_12(native):
    assert native.abi_version == 1012, native.abi_version
    ctx = native.ctx_new()

    # No error held: no code, no step.
    assert native.last_error_code(ctx) is None
    assert native.last_error_step(ctx) is None

    # Every code of the table raises its class; with no step, `step` is None.
    for name, codes in TABLE.items():
        for code in codes:
            e = refusal(native, ctx, -3, 0, code)
            assert type(e) is getattr(komira, name), (code, repr(e))
            assert (e.code, e.step) == (code, None), (e.code, e.step)

    # The code is chosen before the step.
    for step in (PARSE, BIND):
        e = refusal(native, ctx, -3, step, "SQL_NOT_SUPPORTED")
        assert type(e) is komira.UnsupportedOperation, repr(e)
        assert (e.code, e.step) == ("SQL_NOT_SUPPORTED", STEP_NAMES[step])

    # The memory budget's code is its own class, at the step that raised it
    # and at any other.
    e = refusal(native, ctx, -3, EXECUTE, "MEMORY_BUDGET_EXCEEDED")
    assert type(e) is komira.MemoryLimitError, repr(e)
    assert (e.status, e.code, e.step) == (-3, "MEMORY_BUDGET_EXCEEDED", "execute"), (e.status, e.code, e.step)
    e = refusal(native, ctx, -3, LOWER, "MEMORY_BUDGET_EXCEEDED")
    assert type(e) is komira.MemoryLimitError and e.step == "lower", repr(e)

    # A database code keeps its own class at the bind step.
    e = refusal(native, ctx, -3, BIND, "DATABASE_TABLE_NOT_FOUND")
    assert type(e) is komira.KomiraError, repr(e)
    assert (e.status, e.code, e.step) == (-3, "DATABASE_TABLE_NOT_FOUND", "bind"), (e.status, e.code, e.step)
    e = refusal(native, ctx, -3, BIND, "DATABASE_LOCATION_REFUSED")
    assert type(e) is komira.UnsupportedOperation and e.step == "bind", repr(e)

    # With no code, every step is kept as `step`.
    for step in (PARSE, BIND, OPTIMIZE, LOWER, EXECUTE):
        e = refusal(native, ctx, -3, step)
        assert isinstance(e, komira.KomiraError) and (e.code, e.step) == (None, STEP_NAMES[step]), repr(e)
    for step in (OPTIMIZE, LOWER, EXECUTE):
        assert type(refusal(native, ctx, -3, step)) is komira.KomiraError
    e = refusal(native, ctx, -3, 0)
    assert type(e) is komira.KomiraError and (e.code, e.step) == (None, None), repr(e)

    # An unknown code keeps its spelling; an unknown step number is no step.
    e = refusal(native, ctx, -3, 0, "SOME_FUTURE_CODE")
    assert type(e) is komira.KomiraError and (e.code, e.step) == ("SOME_FUTURE_CODE", None), repr(e)
    e = refusal(native, ctx, -3, 9)
    assert type(e) is komira.KomiraError and (e.code, e.step) == (None, None), repr(e)
    e = refusal(native, ctx, -3, 9, "SQL_SYNTAX_ERROR")
    assert isinstance(e, komira.KomiraError) and (e.code, e.step) == ("SQL_SYNTAX_ERROR", None), repr(e)

    # A code of the SQL front end is chosen before the step; with no code the
    # parse and bind steps keep their step.
    e = refusal(native, ctx, -3, LOWER, "SQL_SYNTAX_ERROR")
    assert isinstance(e, komira.KomiraError) and (e.code, e.step) == ("SQL_SYNTAX_ERROR", "lower"), repr(e)

    # Only an engine refusal is classified; the code and step stay readable.
    for status in (-2, -5):
        e = refusal(native, ctx, status, PARSE, "SQL_SYNTAX_ERROR")
        assert type(e) is komira.KomiraError and (e.code, e.step) == ("SQL_SYNTAX_ERROR", "parse"), repr(e)

    # The calls read the held error without clearing it.
    assert native.last_error_code(ctx) == "SQL_SYNTAX_ERROR"
    assert native.last_error_step(ctx) == "parse"
    assert native.last_error_code(ctx) == "SQL_SYNTAX_ERROR"

    check_sql_refusals(native, ctx)

    # A credential refusal: the library's code and the bind step.
    try:
        native.credential_add(ctx, 1, "refuse_add")
    except komira.KomiraError as e:
        assert type(e) is komira.CredentialsError, repr(e)
        assert str(e) == "CREDENTIALS_INVALID: add: the stand-in refuses kind 1", str(e)
        assert (e.status, e.code, e.step) == (-3, "CREDENTIALS_INVALID", "bind"), (e.status, e.code, e.step)
    else:
        raise AssertionError("the stand-in did not refuse the credential")

    # A call that succeeds clears the code and the step with the message.
    assert native.credential_add(ctx, 1, "fine") > 0
    assert native.last_error(ctx) == ""
    assert native.last_error_code(ctx) is None
    assert native.last_error_step(ctx) is None
    native.ctx_free(ctx)


def check_sql_refusals(native, ctx):
    """A refusal with a code of the SQL front end, or with no code at the parse
    or bind step, is a plain KomiraError that keeps its code and step."""
    for code in SQL_CODES:
        e = refusal(native, ctx, -3, 0, code)
        assert type(e) is komira.KomiraError and (e.code, e.step) == (code, None), repr(e)
    e = refusal(native, ctx, -3, LOWER, "SQL_SYNTAX_ERROR")
    assert type(e) is komira.KomiraError and e.step == "lower", repr(e)
    e = refusal(native, ctx, -3, PARSE)
    assert type(e) is komira.KomiraError and (e.code, e.step) == (None, "parse"), repr(e)
    e = refusal(native, ctx, -3, BIND)
    assert type(e) is komira.KomiraError and (e.code, e.step) == (None, "bind"), repr(e)
    e = refusal(native, ctx, -3, 9, "SQL_SYNTAX_ERROR")
    assert type(e) is komira.KomiraError and (e.code, e.step) == ("SQL_SYNTAX_ERROR", None), repr(e)


def check_v1_3(native):
    assert native.abi_version == 1003, native.abi_version
    ctx = native.ctx_new()
    assert native.last_error_code(ctx) is None
    assert native.last_error_step(ctx) is None
    # An engine refusal of the schema call, which a 1.3 library answers with
    # no code and no step; a status of -2 is a plain KomiraError too.
    for mode, status, message in (("capacity", -3, "capacity 00000000000000000029"), ("null_arg", -2, "name is NULL")):
        set_mode(native, mode)
        try:
            native.parquet_schema(ctx, "p.parquet")
        except komira.KomiraError as e:
            assert type(e) is komira.KomiraError and str(e) == message, repr(e)
            assert (e.status, e.code, e.step) == (status, None, None), (e.status, e.code, e.step)
        else:
            raise AssertionError("the stand-in did not refuse in mode " + mode)
        assert native.last_error_code(ctx) is None and native.last_error_step(ctx) is None
    set_mode(native, "ok")
    try:
        native.credential_add(ctx, 1, "refuse_add")
    except komira.KomiraError as e:
        assert type(e) is komira.CredentialsError, repr(e)
        assert str(e) == "CREDENTIALS_INVALID: add: the stand-in refuses kind 1", str(e)
        assert (e.status, e.code, e.step) == (-3, None, None), (e.status, e.code, e.step)
    else:
        raise AssertionError("the stand-in did not refuse the credential")
    native.ctx_free(ctx)


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    check_classes()
    for fake, check in (("fake_v1_12", check_v1_12), ("fake_v1_3", check_v1_3)):
        _native._loaded = None
        _native._loaded_dir = None
        check(_native.load(os.path.join(lib_dir, fake)))
    print("errors: the exception table maps each code and step, and a 1.3 library gives neither")


if __name__ == "__main__":
    main(sys.argv[1:])
