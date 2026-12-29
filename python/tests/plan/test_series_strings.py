"""The string verbs of the pandas-shaped frame (komira/_accessors.py,
komira/_series.py, komira/_frame.py, komira/_text.py) with no libkomira: a
frame over a Parquet scan whose schema is made here, on a session stand-in
that records the plan it is given. What each verb answers is held to DuckDB in
test_frame_strings.py; here, the node each builds, its type, and every refusal
by class and full message:

- `+` of two string Series, of a Series and a str on either side, and a chain
  of them: concat under a CASE with an arm for each operand that can be NULL
  (a str has none), one CASE for the chain; `+` of a string and a number
  refused;
- `str.strip`, `str.lstrip` and `str.rstrip`: a regular-expression replace of
  every run of the characters at the end or ends, each character once and an
  operator escaped; with no argument Python's whitespace, which is exactly
  the characters `str.isspace()` holds for; an empty argument strips nothing;
- `str.cat` with one Series, a list, `sep` and `na_rep`, and each refusal;
- `str.split` as a list per row, with `expand=True` and `n` as a frame of
  pieces "0" to `n`, and each refusal;
- `str.partition` as a frame of three columns, and each refusal;
- `str.extract` with `expand=True` as a frame named by group, and each
  refusal;
- `df[[...]] = pieces` sets the columns in order, keeps a sort whose keys it
  does not set, and is refused for names that are not str, a frame that is
  not a `.str` verb's of this frame, pieces made before the frame changed,
  and a count of names that differs from the pieces;
- nothing reaches the session until a terminal.

    test_series_strings.py
"""

import os
import sys
import tempfile

from komira import _ops, _text, _windows
from komira._errors import UnsupportedOperation
from komira._frame import DataFrame
from komira._ops import ColRef, Compare, Field, Lit, Regexp, StringFnN, Unary, When
from komira._plan import parquet_source
from komira._plan._wire import arrow_id, field, pb

# Never opened: the scan only names the file, and the schema is given here.
PATH = os.path.join(tempfile.gettempdir(), "series_strings_test_input.parquet")
FIELDS = (("id", "int64"), ("s", "string"), ("u", "string"), ("big", "large_string"), ("a", "int64"))
S, U, BIG = ColRef("s"), ColRef("u"), ColRef("big")

WHITE = "(?:" + "|".join(_text.PYTHON_WHITESPACE) + ")+"
ANY, REST = "(?s:.*?)", "(?s:.*)"


class Stub:
    """A session that records what the plan door is given."""

    def __init__(self):
        self.calls = []

    def _plan_stream(self, plan, progress=None):
        self.calls.append(("plan_stream", plan))
        return object()


def frame():
    stub = Stub()
    schema = pb.WireSchema(fields=[field(n, arrow_id(t), True) for n, t in FIELDS])
    sources = {PATH: parquet_source(PATH, schema.SerializeToString())}
    scan = _ops.scan(PATH, "parquet", tuple(Field(n, t) for n, t in FIELDS))
    return DataFrame._new(stub, scan, sources)


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refuses(call, cls, message):
    e = raised(call)
    assert type(e) is cls and e.args[0] == message, repr(e)


def check(result, node, dtype):
    assert result._node == node, (result._node, node)
    assert result.dtype == dtype, (result.dtype, dtype)


def null_arm(node):
    return (Unary("is_null", node), node)


def setitem(df, key, value):
    df[key] = value


# --- + ------------------------------------------------------------------------


def test_plus_of_strings_is_a_concat_null_where_an_operand_is():
    df = frame()
    check(df["s"] + df["u"], When((null_arm(S), null_arm(U)), StringFnN("concat", (S, U))), "string")
    check(df["s"] + "-", When((null_arm(S),), StringFnN("concat", (S, Lit("-")))), "string")
    check("-" + df["s"], When((null_arm(S),), StringFnN("concat", (Lit("-"), S))), "string")
    check(df["s"] + df["big"], When((null_arm(S), null_arm(BIG)), StringFnN("concat", (S, BIG))), "string")


def test_a_chain_of_plus_is_one_case_over_one_concat():
    df = frame()
    chained = df["s"] + "-" + df["u"] + "!"
    check(
        chained,
        When((null_arm(S), null_arm(U)), StringFnN("concat", (S, Lit("-"), U, Lit("!")))),
        "string",
    )


def test_plus_of_a_string_and_a_number_is_refused():
    df = frame()
    message = "+ of a string Series takes a string Series or a str, not int64"
    refuses(lambda: df["s"] + df["a"], TypeError, message)
    refuses(lambda: df["a"] + df["s"], TypeError, message)
    refuses(lambda: df["s"] + 1, TypeError, message)
    # Numbers still add.
    assert (df["a"] + 1).dtype == "int64"


# --- strip ----------------------------------------------------------------------


def test_python_whitespace_is_what_isspace_holds_for():
    every = {chr(c) for c in range(0x110000) if chr(c).isspace()}
    assert set(_text.PYTHON_WHITESPACE) == every
    assert len(_text.PYTHON_WHITESPACE) == len(every)
    assert set(_text.UNICODE_WHITE_SPACE) == every - {"\x1c", "\x1d", "\x1e", "\x1f"}


def test_strip_is_a_replace_of_every_run_of_whitespace_at_the_ends():
    s = frame()["s"]
    check(s.str.strip(), Regexp("replace", S, f"^{WHITE}|{WHITE}$", "", "g"), "string")
    check(s.str.lstrip(), Regexp("replace", S, f"^{WHITE}", "", "g"), "string")
    check(s.str.rstrip(), Regexp("replace", S, f"{WHITE}$", "", "g"), "string")
    check(s.str.strip(None), Regexp("replace", S, f"^{WHITE}|{WHITE}$", "", "g"), "string")


def test_strip_of_given_characters_takes_each_once_and_escapes_operators():
    s = frame()["s"]
    run = "(?:x|y|\\.|\\||é)+"
    check(s.str.strip("xy.x|é"), Regexp("replace", S, f"^{run}|{run}$", "", "g"), "string")
    check(s.str.lstrip("x"), Regexp("replace", S, "^(?:x)+", "", "g"), "string")
    check(s.str.rstrip("$"), Regexp("replace", S, "(?:\\$)+$", "", "g"), "string")


def test_strip_of_no_characters_is_the_column_itself():
    s = frame()["s"]
    check(s.str.strip(""), S, "string")
    check(s.str.lstrip(""), S, "string")
    check(s.str.rstrip(""), S, "string")


def test_strip_refusals():
    s = frame()["s"]
    refuses(lambda: s.str.strip(1), TypeError, "str.strip(): to_strip must be a str, not int")
    refuses(lambda: s.str.lstrip([" "]), TypeError, "str.lstrip(): to_strip must be a str, not list")
    refuses(lambda: s.str.rstrip(b" "), TypeError, "str.rstrip(): to_strip must be a str, not bytes")


# --- cat ------------------------------------------------------------------------


def test_cat_of_one_series_and_of_a_list_with_sep():
    df = frame()
    check(df["s"].str.cat(df["u"]), When((null_arm(S), null_arm(U)), StringFnN("concat", (S, U))), "string")
    check(
        df["s"].str.cat([df["u"], df["big"]], sep="-"),
        When(
            (null_arm(S), null_arm(U), null_arm(BIG)),
            StringFnN("concat", (S, Lit("-"), U, Lit("-"), BIG)),
        ),
        "string",
    )
    check(df["s"].str.cat((df["u"],), sep=""), When((null_arm(S), null_arm(U)), StringFnN("concat", (S, U))), "string")
    for join in ("left", "right", "outer", "inner"):
        assert df["s"].str.cat(df["u"], join=join)._node == df["s"].str.cat(df["u"])._node


def test_cat_with_na_rep_stands_it_in_for_each_missing_operand():
    df = frame()
    check(
        df["s"].str.cat([df["u"]], sep=" ", na_rep="?"),
        StringFnN(
            "concat",
            (When(((Unary("is_null", S), Lit("?")),), S), Lit(" "), When(((Unary("is_null", U), Lit("?")),), U)),
        ),
        "string",
    )


def test_cat_refusals():
    df = frame()
    s = df["s"]
    refuses(
        lambda: s.str.cat(),
        UnsupportedOperation,
        "str.cat() without others joins the whole column into one str, which needs the rows: "
        "pass others, a Series or a list of Series of this frame, to join row by row",
    )
    refuses(lambda: s.str.cat([]), ValueError, "str.cat(): others is empty")
    refuses(lambda: s.str.cat(df["u"], join="cross"), ValueError,
            "str.cat(): join must be 'left', 'right', 'outer' or 'inner', not 'cross'")
    refuses(lambda: s.str.cat(["x"]), TypeError, "str.cat(): others must be a Series or a list of Series, not str")
    refuses(lambda: s.str.cat(df["a"]), TypeError, "str.cat() joins string Series, not int64")
    refuses(lambda: s.str.cat(df["u"], sep=1), TypeError, "str.cat(): sep must be a str, not int")
    refuses(lambda: s.str.cat(df["u"], na_rep=0), TypeError, "str.cat(): na_rep must be a str, not int")
    other = frame()
    refuses(
        lambda: s.str.cat(other["u"]),
        UnsupportedOperation,
        "this Series belongs to another frame, and a komira frame has no index to align two frames by: "
        'take the column from the frame you use it with, or pass a function, as in assign(name=lambda d: d["column"])',
    )


# --- split ----------------------------------------------------------------------


def test_split_without_expand_is_a_list_per_row():
    s = frame()["s"]
    for call in (lambda: s.str.split(","), lambda: s.str.split(",", n=0), lambda: s.str.split(",", n=None)):
        assert call()._node == Regexp("split_to_array", S, ",")
    assert s.str.split("--")._node == Regexp("split_to_array", S, "--")
    assert s.str.split(".", regex=False)._node == Regexp("split_to_array", S, "\\.")
    assert s.str.split("|")._node == Regexp("split_to_array", S, "\\|")


def pieces_of(result, names, nodes):
    assert result.columns == names, result.columns
    assert result._pieces[2] == nodes, result._pieces[2]


def test_split_with_expand_is_a_frame_of_n_pieces_and_the_rest():
    df = frame()
    head = Regexp("extract", S, f"^({ANY})(?:,|\\z)", group=1)

    def piece(pattern):
        return When(((Regexp("like", S, pattern), Regexp("extract", S, pattern, group=1)),), Regexp("substr", S, pattern))

    one = df["s"].str.split(",", n=1, expand=True)
    pieces_of(one, ["0", "1"], (head, piece(f"^(?:{ANY},){{1}}({REST})\\z")))
    assert one.dtypes == {"0": "string", "1": "string"}
    two = df["s"].str.split(",", n=2, expand=True)
    pieces_of(two, ["0", "1", "2"], (head, piece(f"^(?:{ANY},){{1}}({ANY})(?:,|\\z)"), piece(f"^(?:{ANY},){{2}}({REST})\\z")))
    long = df["s"].str.split("--", n=1, expand=True)
    assert long._pieces[2][0] == Regexp("extract", S, f"^({ANY})(?:--|\\z)", group=1)


def test_split_refusals():
    s = frame()["s"]
    refuses(
        lambda: s.str.split(),
        UnsupportedOperation,
        "str.split() with no pat splits on runs of whitespace, which this release does not build: "
        'pass the separator, as str.split(" ")',
    )
    refuses(lambda: s.str.split(""), ValueError, "str.split(): pat is empty")
    refuses(lambda: s.str.split(1), TypeError, "str.split(): pat must be a str, not int")
    refuses(
        lambda: s.str.split(r"\s+"),
        UnsupportedOperation,
        "str.split() of the regular expression '\\\\s+' is not supported yet: pass the separator as text with regex=False",
    )
    refuses(
        lambda: s.str.split(".", regex=True),
        UnsupportedOperation,
        "str.split() of the regular expression '.' is not supported yet: pass the separator as text with regex=False",
    )
    refuses(lambda: s.str.split(",", regex=1), TypeError, "str.split(): regex must be a bool, not int")
    refuses(lambda: s.str.split(",", n="1"), TypeError, "str.split(): n must be an int, not str")
    refuses(lambda: s.str.split(",", expand=1), TypeError, "str.split(): expand must be a bool, not int")
    refuses(
        lambda: s.str.split(",", n=2),
        UnsupportedOperation,
        "str.split(n=2) without expand keeps the rest in the last item of each list, which this release does not "
        "build: pass expand=True for a column per piece",
    )
    for n in (-1, 0):
        refuses(
            lambda n=n: s.str.split(",", n=n, expand=True),
            UnsupportedOperation,
            "str.split(expand=True) needs n=: a frame's columns are fixed before it runs, so pass the number of "
            "splits, as str.split(pat, n=1, expand=True)",
        )


# --- partition ------------------------------------------------------------------


def test_partition_is_head_separator_and_tail():
    df = frame()
    found = Compare("gt", StringFnN("strpos", (S, Lit("="))), Lit(0))
    got = df["s"].str.partition("=")
    pieces_of(
        got,
        ["0", "1", "2"],
        (
            Regexp("extract", S, f"^({ANY})(?:=|\\z)", group=1),
            When(((Unary("is_null", S), S), (found, Lit("="))), Lit("")),
            Regexp("extract", S, f"^{ANY}=({REST})\\z", group=1),
        ),
    )
    assert got.dtypes == {"0": "string", "1": "string", "2": "string"}
    # The default separator is a space, an operator escaped.
    assert df["s"].str.partition()._pieces[2][0] == Regexp("extract", S, f"^({ANY})(?: |\\z)", group=1)
    assert df["s"].str.partition("+")._pieces[2][2] == Regexp("extract", S, f"^{ANY}\\+({REST})\\z", group=1)


def test_partition_refusals():
    s = frame()["s"]
    refuses(lambda: s.str.partition(""), ValueError, "str.partition(): sep is empty")
    refuses(lambda: s.str.partition(1), TypeError, "str.partition(): sep must be a str, not int")
    refuses(lambda: s.str.partition(",", expand=1), TypeError, "str.partition(): expand must be a bool, not int")
    refuses(
        lambda: s.str.partition(",", expand=False),
        UnsupportedOperation,
        "str.partition(expand=False) gives a tuple per row, which a komira Series does not hold: "
        "use expand=True for three columns",
    )


# --- extract --------------------------------------------------------------------


def test_extract_with_expand_is_a_frame_named_by_group():
    s = frame()["s"]
    pat = r"(?P<key>\w+)=(\w+)"
    got = s.str.extract(pat)
    pieces_of(got, ["key", "1"], (Regexp("extract", S, pat, group=1), Regexp("extract", S, pat, group=2)))
    assert got.dtypes == {"key": "string", "1": "string"}
    one = s.str.extract(r"(\d+)", expand=True)
    pieces_of(one, ["0"], (Regexp("extract", S, r"(\d+)", group=1),))
    nine = "".join(f"({c})" for c in "abcdefghi")
    assert s.str.extract(nine).columns == [str(k) for k in range(9)]


def test_extract_with_expand_refusals():
    s = frame()["s"]
    refuses(lambda: s.str.extract("ab"), ValueError, "pattern contains no capture groups")
    refuses(
        lambda: s.str.extract("".join(f"({c})" for c in "abcdefghij")),
        UnsupportedOperation,
        "str.extract() of a pattern with 10 capture groups is not supported: the engine extracts groups 1 to 9",
    )


# --- df[[...]] = pieces ---------------------------------------------------------


def test_setting_pieces_sets_each_column_in_order():
    df = frame()
    before = df._plan
    pieces = df["s"].str.split(",", n=1, expand=True)
    df[["first", "rest"]] = pieces
    assert df._plan == _windows.project_plan(before, (("first", pieces._pieces[2][0]), ("rest", pieces._pieces[2][1])), ())
    assert df.columns == ["id", "s", "u", "big", "a", "first", "rest"]
    assert df.dtypes["first"] == "string" and df.dtypes["rest"] == "string"
    # A name the frame has is replaced in place; a tuple of names is a list.
    df[("s", "tail")] = df["s"].str.extract(r"(\w)(\w*)")
    assert df.columns == ["id", "s", "u", "big", "a", "first", "rest", "tail"]


def test_setting_pieces_keeps_a_sort_on_other_columns_and_drops_one_it_sets():
    df = frame().sort_values("id")
    df[["first", "rest"]] = df["s"].str.split(",", n=1, expand=True)
    assert isinstance(df._plan, _ops.Sort), df._plan
    df[["id"]] = df["s"].str.extract(r"(\w)")
    assert not isinstance(df._plan, _ops.Sort), df._plan


def test_a_frame_of_pieces_is_over_the_frames_rows():
    df = frame()
    got = df["s"].str.split(",", n=1, expand=True)
    assert got._plan == _ops.select(
        _windows.project_plan(df._plan, (("0", got._pieces[2][0]), ("1", got._pieces[2][1])), ()), ("0", "1")
    )


def test_setting_pieces_refusals():
    df = frame()
    pieces = df["s"].str.split(",", n=1, expand=True)
    refuses(lambda: setitem(df, ["a", 1], pieces), TypeError,
            "df[[...]] = value takes column names, which are str, not int")
    taken = (
        "df[[...]] = value takes the frame of a .str verb of this frame (str.split(..., expand=True), "
        'str.partition(), str.extract()); set any other column with df["name"] = ...'
    )
    refuses(lambda: setitem(df, ["x", "y"], df[["s", "u"]]), UnsupportedOperation, taken)
    refuses(lambda: setitem(df, ["x", "y"], frame()["s"].str.split(",", n=1, expand=True)), UnsupportedOperation, taken)
    refuses(lambda: setitem(df, ["x"], df["s"]), UnsupportedOperation, taken)
    refuses(lambda: setitem(df, ["x", "y", "z"], pieces), ValueError, "Columns must be same length as key")
    refuses(lambda: setitem(df, ["x"], pieces), ValueError, "Columns must be same length as key")
    df["z"] = 1
    refuses(
        lambda: setitem(df, ["x", "y"], pieces),
        UnsupportedOperation,
        'this frame of pieces was made before df["name"] = ... replaced the frame\'s columns: make it from the frame again',
    )


def test_no_verb_reaches_the_session_before_a_terminal():
    df = frame()
    df[["first", "rest"]] = df["s"].str.split(",", n=1, expand=True)
    _ = df.assign(p=df["s"] + df["u"], t=df["s"].str.strip(), c=df["s"].str.cat(df["u"], sep="-"))
    _ = df["s"].str.partition(",")
    assert df._session.calls == []


def main():
    tests = [(name, fn) for name, fn in globals().items() if name.startswith("test_") and callable(fn)]
    for name, fn in tests:
        fn()
        print("ok", name)
    print(f"{len(tests)} tests passed")


if __name__ == "__main__":
    main()
    sys.exit(0)
