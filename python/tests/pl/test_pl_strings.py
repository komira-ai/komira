"""komira.pl's string verbs as plans, with no library (komira/pl/_expr.py,
komira/_text.py). What each answers is held to DuckDB in
test_frame_strings.py and to polars in src/tests/e2e/polars_e2e; here, the
node each lowers to, the name and type of its column, and every refusal by
class and full message:

- `+` of two string expressions, of an expression and a string literal on
  either side, and a chain of them (literals first too): concat under one CASE
  with an arm for each operand that can be null (a literal has none); `+` of a string and a number
  refused, numbers still adding;
- `concat_str` of a list, of names, of `*more_exprs`, with and without a
  separator: null where an operand is; with `ignore_nulls=True` the engine's
  concat_ws, which skips them; named after the first operand; each refusal;
- `str.strip_chars`, `str.strip_chars_start` and `str.strip_chars_end`: a
  regular-expression replace of every run of the characters at the end or
  ends, each once, an operator escaped; with no argument Unicode's
  White_Space (no U+001C to U+001F, which Python's `str.isspace` adds); an
  empty argument strips nothing; a non-str refused;
- `str.split(by)`: the regular-expression split of the text `by`, a list
  column, which `LazyFrame.schema` names as a list of strings; `inclusive=True` and an empty `by` refused.

The test is of the `pl/` family (python/tests/BUCK).

    test_pl_strings.py
"""

import os
import tempfile

import pyarrow as pa

import komira.pl as kpl
from komira import Session, UnsupportedOperation, _text
from komira._ops import ColRef, Field, Lit, Regexp, Scan, StringFnN, Unary, When
from komira._plan._wire import arrow_id, field, pb

# Never opened: the stand-in answers its schema.
PATH = os.path.join(tempfile.gettempdir(), "pl_strings.parquet")
TYPES = [("id", "int64"), ("a", "string"), ("b", "string"), ("big", "large_string"), ("x", "int64")]
T = Scan(PATH, "parquet", tuple(Field(n, t) for n, t in TYPES))
A, B, BIG = ColRef("a"), ColRef("b"), ColRef("big")
WHITE = "(?:" + "|".join(_text.UNICODE_WHITE_SPACE) + ")+"


class StandIn(Session):
    """A session with no library: schemas from `schemas`, plans recorded."""

    def __init__(self, schemas):
        self.schemas = schemas
        self.ran = []

    def _parquet_schema(self, path):
        fields = [field(n, arrow_id(t), True) for n, t in self.schemas[path]]
        return pb.WireSchema(fields=fields).SerializeToString()

    def _plan_stream(self, plan, progress=None):
        self.ran.append(plan)
        return "result"

    def close(self):
        pass


SESSION = StandIn({PATH: TYPES})


def frame():
    return kpl.scan_parquet(PATH, session=SESSION)


def raised(call):
    try:
        call()
    except BaseException as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refused(call, cls, message):
    e = raised(call)
    assert type(e) is cls, (type(e), e)
    assert str(e) == message, str(e)


def lowered(expr):
    return frame().select(expr.alias("o"))._plan.items[0][1]


def null_arm(node):
    return (Unary("is_null", node), node)


# ---- + -------------------------------------------------------------------------


def test_plus_of_strings_is_a_concat_null_where_an_operand_is():
    a, b = kpl.col("a"), kpl.col("b")
    assert lowered(a + b) == When((null_arm(A), null_arm(B)), StringFnN("concat", (A, B)))
    assert lowered(a + "-") == When((null_arm(A),), StringFnN("concat", (A, Lit("-"))))
    assert lowered("-" + a) == When((null_arm(A),), StringFnN("concat", (Lit("-"), A)))
    assert lowered(a + kpl.col("big")) == When((null_arm(A), null_arm(BIG)), StringFnN("concat", (A, BIG)))
    assert lowered(kpl.lit("x") + "y" + a) == When((null_arm(A),), StringFnN("concat", (Lit("x"), Lit("y"), A)))
    lf = frame().select(a + b)
    assert lf.columns == ["a"]


def test_a_chain_of_plus_is_one_case_over_one_concat():
    a, b = kpl.col("a"), kpl.col("b")
    assert lowered(a + "-" + b + "!") == When(
        (null_arm(A), null_arm(B)), StringFnN("concat", (A, Lit("-"), B, Lit("!")))
    )


def test_plus_of_a_string_and_a_number_is_refused():
    a, x = kpl.col("a"), kpl.col("x")
    tail = " is not supported: cast the other operand to a string first"
    refused(lambda: lowered(a + x), UnsupportedOperation, "+ of a string and a int64" + tail)
    refused(lambda: lowered(x + a), UnsupportedOperation, "+ of a string and a int64" + tail)
    refused(lambda: lowered(a + 1), UnsupportedOperation, "+ of a string and a int literal" + tail)
    refused(lambda: lowered(a + 1.5), UnsupportedOperation, "+ of a string and a float literal" + tail)
    assert lowered(x + 1) is not None


# ---- concat_str ----------------------------------------------------------------


def test_concat_str_is_null_where_an_operand_is():
    a, b = kpl.col("a"), kpl.col("b")
    assert lowered(kpl.concat_str([a, b])) == When((null_arm(A), null_arm(B)), StringFnN("concat", (A, B)))
    assert lowered(kpl.concat_str([a, b, "big"], separator="-")) == When(
        (null_arm(A), null_arm(B), null_arm(BIG)),
        StringFnN("concat", (A, Lit("-"), B, Lit("-"), BIG)),
    )
    assert lowered(kpl.concat_str(a, b, separator=" ")) == lowered(kpl.concat_str(["a", "b"], separator=" "))
    assert lowered(kpl.concat_str(a)) == When((null_arm(A),), StringFnN("concat", (A,)))
    assert lowered(kpl.concat_str([a, kpl.lit("!")])) == When((null_arm(A),), StringFnN("concat", (A, Lit("!"))))


def test_concat_str_ignoring_nulls_is_concat_ws():
    a, b = kpl.col("a"), kpl.col("b")
    assert lowered(kpl.concat_str([a, b], separator="-", ignore_nulls=True)) == StringFnN(
        "concat_ws", (Lit("-"), A, B)
    )
    assert lowered(kpl.concat_str([a, b], ignore_nulls=True)) == StringFnN("concat_ws", (Lit(""), A, B))


def test_concat_str_is_named_after_its_first_operand():
    assert frame().select(kpl.concat_str(["b", "a"])).columns == ["b"]
    assert frame().select(kpl.concat_str([kpl.col("a").str.to_uppercase(), "b"])).columns == ["a"]


def test_concat_str_refusals():
    refused(lambda: kpl.concat_str([]), ValueError, "concat_str needs at least one expression")
    refused(lambda: kpl.concat_str(["a"], separator=1), TypeError, "concat_str: separator must be a str, not int")
    refused(lambda: kpl.concat_str(["a"], ignore_nulls=1), TypeError, "concat_str: ignore_nulls must be a bool, not int")
    refused(
        lambda: lowered(kpl.concat_str(["a", "x"])),
        UnsupportedOperation,
        "concat_str: 'x' is int64, not a string: cast it to a string first",
    )


# ---- strip_chars ---------------------------------------------------------------


def test_unicode_white_space_is_pythons_whitespace_without_the_four_separators():
    python = {chr(c) for c in range(0x110000) if chr(c).isspace()}
    assert set(_text.UNICODE_WHITE_SPACE) == python - {"\x1c", "\x1d", "\x1e", "\x1f"}
    assert len(set(_text.UNICODE_WHITE_SPACE)) == len(_text.UNICODE_WHITE_SPACE)


def test_strip_chars_is_a_replace_of_every_run_of_white_space_at_the_ends():
    a = kpl.col("a")
    assert lowered(a.str.strip_chars()) == Regexp("replace", A, f"^{WHITE}|{WHITE}$", "", "g")
    assert lowered(a.str.strip_chars_start()) == Regexp("replace", A, f"^{WHITE}", "", "g")
    assert lowered(a.str.strip_chars_end()) == Regexp("replace", A, f"{WHITE}$", "", "g")
    assert frame().select(a.str.strip_chars()).columns == ["a"]


def test_strip_chars_of_given_characters_takes_each_once_and_escapes_operators():
    a = kpl.col("a")
    run = "(?:x|y|\\.|\\||é)+"
    assert lowered(a.str.strip_chars("xy.x|é")) == Regexp("replace", A, f"^{run}|{run}$", "", "g")
    assert lowered(a.str.strip_chars_start("x")) == Regexp("replace", A, "^(?:x)+", "", "g")
    assert lowered(a.str.strip_chars_end("*")) == Regexp("replace", A, "(?:\\*)+$", "", "g")
    for verb in (a.str.strip_chars, a.str.strip_chars_start, a.str.strip_chars_end):
        assert lowered(verb("")) == A


def test_strip_chars_refusals():
    a = kpl.col("a")
    refused(lambda: a.str.strip_chars(1), TypeError, "str.strip_chars: characters must be a str, not int")
    refused(lambda: a.str.strip_chars_start([" "]), TypeError, "str.strip_chars_start: characters must be a str, not list")
    refused(lambda: a.str.strip_chars_end(b" "), TypeError, "str.strip_chars_end: characters must be a str, not bytes")


# ---- split ---------------------------------------------------------------------


def test_split_is_a_list_of_the_pieces():
    a = kpl.col("a")
    assert lowered(a.str.split(",")) == Regexp("split_to_array", A, ",")
    assert lowered(a.str.split("--")) == Regexp("split_to_array", A, "--")
    assert lowered(a.str.split(".")) == Regexp("split_to_array", A, "\\.")
    assert lowered(a.str.split(",", inclusive=False)) == Regexp("split_to_array", A, ",")
    assert frame().select(a.str.split(",")).columns == ["a"]
    assert frame().select(a.str.split(",")).schema == {"a": pa.list_(pa.field("item", pa.string()))}


def test_split_refusals():
    a = kpl.col("a")
    refused(lambda: a.str.split(1), TypeError, "str.split: by must be a str, not int")
    refused(
        lambda: a.str.split(",", inclusive=True),
        UnsupportedOperation,
        "str.split(inclusive=True) keeps each separator on the piece before it, which this release does not "
        "build: split with inclusive=False",
    )
    refused(
        lambda: a.str.split(""),
        UnsupportedOperation,
        "str.split: an empty by splits between characters, which this release does not build: "
        "give a separator with a character in it",
    )


def test_no_verb_reaches_the_session_before_collect():
    a = kpl.col("a")
    frame().select(a + "-", kpl.concat_str(["a", "b"]).alias("c"), a.str.strip_chars().alias("s"))
    assert SESSION.ran == []


def main():
    tests = [(n, f) for n, f in globals().items() if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("pl_strings: {} tests passed".format(len(tests)))


if __name__ == "__main__":
    main()
