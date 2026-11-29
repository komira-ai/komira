"""`Series.str.split` and `Series.str.get` (komira/_accessors.py) with no
libkomira: a frame over a Parquet scan whose schema is made here, on a session
stand-in that records the plan bytes it is given. Checked:

- the plan each form of split builds, by equality with a hand-built tree: a
  literal separator escaped for the engine's regular expressions, a regular
  expression as it is, `regex=None` reading a one-character pat as text and a
  longer one as a regular expression, `n` of None, 0 and -1 as every split;
- the frame of `expand=True` with `n` of 1 or more: its columns "0" to "n",
  the first n by the list's item, the last by what follows the n-th separator;
- `str.get`: the item node for a non-negative, a negative and an out-of-range
  index, on a Series of lists;
- every refusal of both, by class and full message;
- the `.str` accessor of a Series of lists reads with `get` only.

    test_series_split.py
"""

import os
import re
import sys
import tempfile

from komira import _ops
from komira._accessors import StringMethods
from komira._errors import UnsupportedOperation
from komira._frame import DataFrame
from komira._ops import ColRef, Field, ListGet, Lit, Regexp, StringFn, Unary, When
from komira._plan import parquet_source
from komira._plan._wire import arrow_id, field, pb

# Never opened: the scan only names the file, and the schema is given here.
PATH = os.path.join(tempfile.gettempdir(), "series_split_test_input.parquet")
FIELDS = (("s", "string"), ("a", "int64"))
S = ColRef("s")


class Stub:
    """A session that records what the plan door is given."""

    def __init__(self):
        self.calls = []

    def _plan_stream(self, plan):
        self.calls.append(("plan_stream", plan))
        return object()

    def _plan_render(self, plan):
        self.calls.append(("plan_render", plan))
        return "rendered plan"


class Env:
    def __init__(self):
        self.stub = Stub()
        schema = pb.WireSchema(fields=[field(n, arrow_id(t), True) for n, t in FIELDS])
        self.sources = {PATH: parquet_source(PATH, schema.SerializeToString())}
        self.scan = _ops.scan(PATH, "parquet", tuple(Field(n, t) for n, t in FIELDS))
        self.df = DataFrame._new(self.stub, self.scan, self.sources)


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refuses(call, cls, message):
    e = raised(call)
    assert type(e) is cls and e.args[0] == message, repr(e)


def column():
    return Env().df["s"]


def split_node(pattern):
    return Regexp("split_to_array", S, pattern)


def expanded(pattern, n):
    """The columns `str.split(..., n=n, expand=True)` builds over the pattern
    the separator becomes."""
    pieces = split_node(pattern)
    items = [(str(i), ListGet(pieces, Lit(i + 1))) for i in range(n)]
    last = ListGet(pieces, Lit(n + 1))
    rest = Regexp("extract", S, "^(?:(?s:.*?)(?:" + pattern + ")){" + str(n) + "}((?s:.*))$", group=1)
    items.append((str(n), When(((Unary("is_not_null", last), rest),), last)))
    return tuple(items)


def expected_plan(items):
    return _ops.Project(Env().scan, items)


# --- split of every split -----------------------------------------------------------


def test_a_one_character_literal_separator_splits_to_a_list_of_strings():
    got = column().str.split(" ")
    assert got._node == split_node("\\ ")
    assert got.dtype == "list"
    assert got._field.child_type_ids[0] == arrow_id("string")


def test_a_literal_separator_is_escaped_for_every_ascii_character_that_is_not_a_word_character():
    cases = {
        ".": "\\.",
        "|": "\\|",
        "(": "\\(",
        "\\": "\\\\",
        "-": "\\-",
        "_": "_",
        "a": "a",
        "7": "7",
        "\n": "\\\n",
    }
    for text, pattern in cases.items():
        assert column().str.split(text)._node == split_node(pattern), repr(text)
    assert column().str.split("--", regex=False)._node == split_node("\\-\\-")
    assert column().str.split("a.b", regex=False)._node == split_node("a\\.b")


def test_a_non_ascii_separator_is_kept_as_it_is_in_the_pattern():
    assert column().str.split("é")._node == split_node("é")
    assert column().str.split("é·", regex=False)._node == split_node("é·")


def test_regex_none_reads_a_longer_pat_as_a_regular_expression_and_a_single_character_as_text():
    assert column().str.split("a.")._node == split_node("a.")
    assert column().str.split("a.", regex=True)._node == split_node("a.")
    assert column().str.split("a.", regex=False)._node == split_node("a\\.")
    assert column().str.split(".")._node == split_node("\\.")
    assert column().str.split(".", regex=False)._node == split_node("\\.")
    assert column().str.split(".", regex=True)._node == split_node(".")
    assert column().str.split("[,;]")._node == split_node("[,;]")


def test_n_of_none_zero_and_minus_one_all_mean_every_split():
    want = split_node("\\ ")
    for n in (None, 0, -1):
        assert column().str.split(" ", n=n)._node == want, n
    assert column().str.split(" ", n=None, expand=False)._node == want


def test_a_literal_pat_of_the_empty_text_raises_the_error_python_gives():
    refuses(lambda: column().str.split("", regex=False), ValueError, "empty separator")


# --- split into columns ---------------------------------------------------------------


def test_expand_with_n_builds_a_frame_of_the_pieces_and_the_rest_after_the_nth_separator():
    got = column().str.split(" ", n=1, expand=True)
    assert type(got) is DataFrame
    assert got.columns == ["0", "1"]
    assert got._plan == expected_plan(expanded("\\ ", 1))
    assert got.dtypes == {"0": "string", "1": "string"}


def test_expand_with_a_larger_n_has_n_plus_one_columns_each_a_string():
    got = column().str.split(",", n=3, expand=True)
    assert got.columns == ["0", "1", "2", "3"]
    assert got._plan == expected_plan(expanded("\\,", 3))
    assert set(got.dtypes.values()) == {"string"}


def test_the_last_column_reads_the_rest_after_the_nth_separator_by_a_regular_expression():
    got = column().str.split("--", n=2, expand=True, regex=False)
    last = dict(got._plan.items)["2"]
    assert isinstance(last, When)
    (condition, rest), = last.cases
    assert rest == Regexp("extract", S, "^(?:(?s:.*?)(?:\\-\\-)){2}((?s:.*))$", group=1)
    assert condition == Unary("is_not_null", ListGet(split_node("\\-\\-"), Lit(3)))
    assert last.default == ListGet(split_node("\\-\\-"), Lit(3))


def test_expand_with_a_regular_expression_separator_repeats_it_in_a_group_of_its_own():
    got = column().str.split("[,;]", n=1, expand=True)
    assert got._plan == expected_plan(expanded("[,;]", 1))


def test_expand_of_a_series_that_is_an_expression_reads_its_node():
    df = Env().df
    got = df["s"].str.lower().str.split(" ", n=1, expand=True)
    lowered = StringFn("lower", S)
    pieces = Regexp("split_to_array", lowered, "\\ ")
    last = ListGet(pieces, Lit(2))
    rest = Regexp("extract", lowered, "^(?:(?s:.*?)(?:\\ )){1}((?s:.*))$", group=1)
    items = (
        ("0", ListGet(pieces, Lit(1))),
        ("1", When(((Unary("is_not_null", last), rest),), last)),
    )
    assert got._plan == expected_plan(items)


def test_expand_of_a_window_series_has_the_split_columns_only():
    shifted = Env().df.sort_values("a")["s"].shift(1)
    got = shifted.str.split(" ", n=1, expand=True)
    assert got.columns == ["0", "1"]
    assert got.dtypes == {"0": "string", "1": "string"}


def test_expanding_runs_nothing_until_the_terminal():
    env = Env()
    env.df["s"].str.split(" ", n=1, expand=True)
    assert env.stub.calls == []


# --- str.get ----------------------------------------------------------------------------


def test_get_reads_the_one_based_item_of_a_non_negative_index_and_the_negative_index_as_it_is():
    pieces = column().str.split(" ")
    for i, index in ((0, 1), (1, 2), (4, 5), (-1, -1), (-2, -2), (7, 8), (-9, -9)):
        got = pieces.str.get(i)
        assert got._node == ListGet(split_node("\\ "), Lit(index)), i
        assert got.dtype == "string", i


def test_get_of_a_series_of_strings_is_refused_by_name():
    refuses(
        lambda: column().str.get(0),
        UnsupportedOperation,
        "str.get() of a string Series is not supported: pandas gives the i-th character and a missing value "
        "past the end, and str.slice(i, i + 1) gives '' past the end; str.get(i) reads the lists str.split returns",
    )


def test_get_takes_an_int_and_refuses_anything_else():
    pieces = column().str.split(" ")
    refuses(lambda: pieces.str.get("0"), TypeError, "str.get(): i must be an int, not str")
    refuses(lambda: pieces.str.get(1.0), TypeError, "str.get(): i must be an int, not float")
    refuses(lambda: pieces.str.get(True), TypeError, "str.get(): i must be an int, not bool")
    refuses(lambda: pieces.str.get(None), TypeError, "str.get(): i must be an int, not NoneType")


def test_the_accessor_of_a_series_of_lists_reads_with_get_only():
    pieces = column().str.split(" ")
    assert type(pieces.str) is StringMethods
    refuses(
        lambda: pieces.str.lower(),
        UnsupportedOperation,
        "this Series holds lists of strings, and of the .str methods only str.get(i) reads a list: "
        "take one piece with str.get(i), or work on the strings before str.split",
    )
    assert not hasattr(Env().df["a"], "str")


def test_a_series_of_a_get_has_the_accessor_of_a_string_series():
    got = column().str.split(" ").str.get(0)
    assert type(got.str) is StringMethods
    assert got.str.upper()._node == StringFn("upper", ListGet(split_node("\\ "), Lit(1)))


# --- refusals ---------------------------------------------------------------------------


def test_pat_none_is_refused_by_name_with_the_separator_to_pass():
    message = (
        "str.split(pat=None) splits on runs of whitespace and drops leading and trailing whitespace, "
        "which a plan cannot do: pass the separator, as str.split(' ')"
    )
    refuses(lambda: column().str.split(), UnsupportedOperation, message)
    refuses(lambda: column().str.split(None, n=1, expand=True), UnsupportedOperation, message)


def test_a_compiled_pattern_is_refused_by_name():
    message = (
        "str.split() of a compiled regular expression is not supported: pass the pattern text, "
        "as str.split(pattern.pattern)"
    )
    refuses(lambda: column().str.split(re.compile(",")), UnsupportedOperation, message)
    refuses(lambda: column().str.split(re.compile(","), regex=False), UnsupportedOperation, message)


def test_arguments_of_the_wrong_type_raise_type_error():
    s = column().str
    refuses(lambda: s.split(1), TypeError, "str.split(): pat must be a str, not int")
    refuses(lambda: s.split(" ", n="1"), TypeError, "str.split(): n must be an int, not str")
    refuses(lambda: s.split(" ", n=True), TypeError, "str.split(): n must be an int, not bool")
    refuses(lambda: s.split(" ", n=1.5), TypeError, "str.split(): n must be an int, not float")
    refuses(lambda: s.split(" ", expand=1), TypeError, "str.split(): expand must be a bool, not int")
    refuses(lambda: s.split(" ", regex=1), TypeError, "str.split(): regex must be a bool, not int")
    assert type(raised(lambda: s.split(" ", 1))) is TypeError


def test_expand_without_a_limit_is_refused_and_says_to_pass_n():
    for n in (None, 0, -1):
        refuses(
            lambda: column().str.split(" ", n=n, expand=True),
            UnsupportedOperation,
            "str.split(expand=True) needs n=: the columns of the result are fixed in the plan, "
            "so pass the number of splits, as str.split(' ', n=1, expand=True)",
        )
    refuses(
        lambda: column().str.split(",", expand=True),
        UnsupportedOperation,
        "str.split(expand=True) needs n=: the columns of the result are fixed in the plan, "
        "so pass the number of splits, as str.split(',', n=1, expand=True)",
    )


def test_a_limit_without_expand_is_refused_and_says_to_expand_with_n():
    refuses(
        lambda: column().str.split(" ", n=2),
        UnsupportedOperation,
        "str.split(n=2) with expand=False keeps the rest of the string in the last item of the list, "
        "and the engine's split has no limit: use expand=True with n=2, or n=-1 for every split",
    )


def test_n_below_minus_one_is_refused_because_pandas_answers_it_two_ways():
    for expand in (False, True):
        refuses(
            lambda: column().str.split(" ", n=-2, expand=expand),
            UnsupportedOperation,
            "str.split(n=-2) gives pandas' literal split every split and its regular expression split none: "
            "use n=-1 for every split",
        )


def test_n_past_the_engines_repetition_limit_is_refused():
    assert column().str.split(" ", n=1000, expand=True).columns[-1] == "1000"
    refuses(
        lambda: column().str.split(" ", n=1001, expand=True),
        UnsupportedOperation,
        "str.split(n=1001, expand=True) needs more repetitions of the separator than the engine's regular "
        "expressions take (1000): use n of 1000 or less",
    )


def test_a_regular_expression_that_can_match_the_empty_string_is_refused():
    message = (
        "str.split() of a pattern that can match the empty string is not supported: re.split splits "
        "there, and the engine's split does not; pass a separator of at least one character"
    )
    for pat in ("", "x*", "a?", "^", "$", r"\b", "(?:a|)"):
        refuses(lambda: column().str.split(pat, regex=True), UnsupportedOperation, message)
    refuses(lambda: column().str.split(""), UnsupportedOperation, message)
    assert column().str.split("x+", regex=True)._node == split_node("x+")


def test_a_regular_expression_with_a_capture_group_is_refused():
    message = (
        "str.split() of a pattern with a capture group is not supported: re.split keeps the group's text "
        "in the result, and the engine's split drops it; write the group as (?:...)"
    )
    for pat in ("(a)|b", "(?P<x>,)", "a(,)b"):
        refuses(lambda: column().str.split(pat), UnsupportedOperation, message)
    assert column().str.split("(?:a)|b")._node == split_node("(?:a)|b")


def test_a_regular_expression_the_engine_reads_differently_from_python_is_refused_by_name():
    def message(what, fix):
        return (
            f"str.split() of a pattern with {what} is not supported: the engine reads it differently from "
            f"Python's re and would split elsewhere than pandas does; {fix}"
        )

    dollar = message(
        "a $",
        "Python's $ also matches before a final newline and the engine's only at the very end: "
        "leave it out, or write the separator as text with regex=False",
    )
    for pat in ("b$", "a|b$", "[x]$"):
        refuses(lambda: column().str.split(pat, regex=True), UnsupportedOperation, dollar)
    escape = "write the character itself, or pass the separator as text with regex=False"
    for pat, what in ((r"\x2c", r"the escape \x"), (r"a\u002c", r"the escape \u"), (r"\N{COMMA}", r"the escape \N"),
                      (r"\0", r"the escape \0"), (r"a\101", r"the escape \1")):
        refuses(lambda: column().str.split(pat, regex=True), UnsupportedOperation, message(what, escape))
    refuses(
        lambda: column().str.split("[[:alpha:]]", regex=True),
        UnsupportedOperation,
        message("a POSIX class [:name:]", "write the class out, as [a-zA-Z] for [[:alpha:]]"),
    )
    refuses(
        lambda: column().str.split("a{,3}b", regex=True),
        UnsupportedOperation,
        message("a repetition {,m}", "write {0,m}"),
    )
    refuses(
        lambda: column().str.split("(?x)a b", regex=True),
        UnsupportedOperation,
        "str.split() of a pattern with the verbose flag (?x) is not supported: the engine's reading of "
        "spaces and # comments is not Python's; write the pattern without it",
    )
    # What is not a difference: an escaped $, a $ inside a class, a literal separator.
    for pat in (r"\$", "[$]", r"a\{,3}", "x{0,3}y"):
        assert column().str.split(pat, regex=True)._node == split_node(pat)
    assert column().str.split("b$", regex=False)._node == split_node("b\\$")


def test_a_python_without_the_regex_parser_the_empty_match_check_reads_is_refused_by_name():
    parser = re._parser
    re._parser = object()
    try:
        refuses(
            lambda: column().str.split("a+", regex=True),
            UnsupportedOperation,
            "str.split() of a regular expression is not supported on this Python: the check that it cannot "
            "match the empty string reads a private part of re that is not here; pass the separator as text "
            "with regex=False",
        )
    finally:
        re._parser = parser
    assert column().str.split("a+", regex=True)._node == split_node("a+")


def test_a_pattern_python_cannot_compile_raises_its_re_error():
    e = raised(lambda: column().str.split("(unclosed", regex=True))
    assert type(e) is re.error, repr(e)
    assert column().str.split("(unclosed", regex=False)._node == split_node("\\(unclosed")


def test_a_stale_series_is_refused_by_split_and_get():
    df = Env().df
    methods = df["s"].str
    df["z"] = 1
    stale = (
        'this Series was taken from its frame before df["name"] = ... replaced the frame\'s columns: '
        "take it from the frame again"
    )
    refuses(lambda: methods.split(" "), UnsupportedOperation, stale)
    refuses(lambda: methods.get(0), UnsupportedOperation, stale)


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("series split: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
    sys.exit(0)
