"""`Series.str.get` (komira/_accessors.py) with no libkomira: a frame over a
Parquet scan whose schema is made here, on a session stand-in that records the
plan bytes it is given. Checked:

- the item node `str.get` builds for a non-negative, a negative and an
  out-of-range index, on the Series of lists `str.split` returns;
- its refusals, by class and full message;
- the `.str` accessor of a Series of lists reads with `get` only, and the
  Series a `get` returns has the accessor of a string Series.

    test_series_get.py
"""

import os
import sys
import tempfile

from komira import _ops, _text
from komira._accessors import StringMethods
from komira._errors import UnsupportedOperation
from komira._frame import DataFrame
from komira._ops import ColRef, Field, ListGet, Lit, Regexp, StringFn
from komira._plan import parquet_source
from komira._plan._wire import arrow_id, field, pb

# Never opened: the scan only names the file, and the schema is given here.
PATH = os.path.join(tempfile.gettempdir(), "series_get_test_input.parquet")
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


def pieces_node():
    """The node of `str.split(" ")`: the list of every piece."""
    return Regexp("split_to_array", S, _text.literal_pattern(" "))


# --- str.get ------------------------------------------------------------------------


def test_get_reads_the_one_based_item_of_a_non_negative_index_and_the_negative_index_as_it_is():
    pieces = column().str.split(" ")
    for i, index in ((0, 1), (1, 2), (4, 5), (-1, -1), (-2, -2), (7, 8), (-9, -9)):
        got = pieces.str.get(i)
        assert got._node == ListGet(pieces_node(), Lit(index)), i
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
    assert got.str.upper()._node == StringFn("upper", ListGet(pieces_node(), Lit(1)))


def test_a_stale_series_is_refused_by_get():
    df = Env().df
    pieces = df["s"].str.split(" ")
    methods = pieces.str
    df["z"] = 1
    refuses(
        lambda: methods.get(0),
        UnsupportedOperation,
        'this Series was taken from its frame before df["name"] = ... replaced the frame\'s columns: '
        "take it from the frame again",
    )


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("series get: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
    sys.exit(0)
