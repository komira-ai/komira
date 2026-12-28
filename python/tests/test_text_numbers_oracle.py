"""Text cast to a number by komira's two skins, against pandas and polars
themselves, on the real libkomira.

A Parquet file holds a column of texts: digits with signs, leading zeros and
the integer ranges' edges; fractions and exponents; whitespace, ASCII and
Unicode; `_` in and out of place; hexadecimal and binary; inf, infinity and
nan spellings; floats past each width's range and below it; a text whose
float32 differs when rounded once from when rounded through a float64; digits
of other scripts; and text that is no number. Each skin casts the column to
int64, int32, float64 and float32 (komira/_text_numbers.py), and each answer
is held to the library's own answer for the same text:

- komira.pl `cast(dtype, strict=False)` equals polars' column, value for
  value, a NaN by its sign and a zero by its sign;
- komira.pl `cast(dtype)` (strict) gives polars' values where polars reads
  every text, and fails the query, naming the text, for each text polars
  fails on;
- `astype(dtype)` of the pandas-shaped frame gives pandas' values for the
  texts pandas reads, and fails the query naming the text for each text
  pandas fails on, saying so where the text holds a character outside ASCII
  (other than a Unicode space). The one departure: a text pandas reads by
  its digits of another script (`'٣'`) fails, with that message; the test
  holds that every text pandas reads and komira does not is one with a
  non-ASCII decimal digit;
- both skins cast a computed string (the text lower-cased) as they cast a
  column, so the engine evaluates a regular expression over an expression.

A missing value stays missing in both skins and at every target (polars
keeps it null; pandas would raise for an integer and give NaN for a float,
and komira keeps a NULL, as its null rules say).

The test is in python/tests/BUCK as `text_numbers_oracle_test`: CPython 3.13
(the minor with a pinned polars), on the real libkomira, with the plan
modules, protobuf, pandas, polars and pyarrow.

    test_text_numbers_oracle.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import argparse
import os
import struct
import sys
import tempfile
import warnings

import pandas as pd
import polars as pl
import pyarrow as pa
import pyarrow.parquet as pq

import komira
import komira.pl as kpl
from komira import KomiraError, Session
from komira import _native

assert pd.__version__ == "3.0.6", pd.__version__
assert pl.__version__ == "1.44.2", pl.__version__

TEXTS = [
    # digits, signs, leading zeros, the integer ranges' edges
    "12", "-7", "+5", "007", "0", "00", "-0", "--1", "+-5", "-+5", "+", "-",
    "9223372036854775807", "9223372036854775808", "-9223372036854775808", "-9223372036854775809",
    "2147483647", "2147483648", "-2147483648", "-2147483649", "9007199254740993",
    "123456789012345678901234567890",
    # fractions and exponents
    "3.5", "2.5", "-2.5", "1.0", "-0.0", ".5", "5.", "+.5", "-.5", ".", "-.", "5.e1", ".e1",
    "1e3", "1E2", "1e+5", "1e-5", "5e-2", "1.5e3", "1e", "e1", "1e+", "1ex", "1e2.5", "1.2.3",
    "0.1", "7.58", "1.7976931348623157e308", "1.7976931348623159e308", "1e400", "-1e400",
    "1e-400", "-1e-400", "4.9e-324", "2.2250738585072011e-308",
    # float32's range and its rounding
    "3.4028235e38", "3.4028236e38", "3.4028235677973366e38", "3.4028235677973362e38", "-3.5e38",
    "1e39", "1.4e-45", "1e-46", "1.0000000596046447753906250066",
    # whitespace
    " 12 ", "\t7\n", "\x0b7\x0c", "\r7", "   ", "", "1 2", "\x1c7", "7\x85", "\xa012", "12\u2003",
    "\u3000 1.5\u3000", "\u2028-3\u2029", " \xa0 7 \u205f",
    # underscores
    "1_000", "1_0.5", "1.5_5", "1e1_0", "1__0", "_1", "1_", "1_.5", "1._5", "1_e1",
    # hexadecimal, binary, separators, other text
    "0x1F", "0b101", "+0x1F", "0x10", "1,000", "12a", "abc", "oops",
    # inf, infinity, nan
    "inf", "-inf", "+inf", "Inf", "INF", "infinity", "-Infinity", "iNfInItY", "infinit", "infx",
    "nan", "NaN", "-nan", "+nan", "nan(1)", "nanx", " inf", "inf ",
    # digits of other scripts, and other characters outside ASCII
    "\u0663", "\uff11\uff12", "1\u0663", "-\u0661.5", "caf\u00e9", "1.5\u20ac", "\u00e9",
]
assert len(TEXTS) == len(set(TEXTS))

NULL_ID = len(TEXTS)
POLARS = {"int64": pl.Int64, "int32": pl.Int32, "float64": pl.Float64, "float32": pl.Float32}
# The engine's name of each target in its cast error.
ENGINE = {"int64": "INT64", "int32": "INT32", "float64": "DOUBLE", "float32": "FLOAT"}
# The engine type pandas' astype casts the text to: a float32 is read as a
# float64 and rounded again (komira/_text_numbers.py), so its text fails in
# the cast to DOUBLE.
PANDAS_ENGINE = {**ENGINE, "float32": "DOUBLE"}


def names_the_text(message, prefix, text, engine_type):
    """`message` is the engine's cast error for `text` cast to `engine_type`:
    behind `prefix` where the skin's grammar does not read it, or alone where
    it reads but is out of the target's range."""
    return any(f"Could not convert string '{shown}' to {engine_type}" in message for shown in (prefix + text, text))


def same(a, b, target):
    """`a` and `b` are one value of `target`: equal ints, or the same float
    bits at the target's width (so a NaN's sign and a zero's sign count)."""
    if a is None or b is None:
        return a is None and b is None
    if target.startswith("int"):
        return int(a) == int(b)
    code = "<d" if target == "float64" else "<f"
    return struct.pack(code, float(a)) == struct.pack(code, float(b))


def raised(call):
    try:
        call()
    except KomiraError as e:
        return str(e)
    return None


def other_script_digit(text):
    return any(ord(ch) > 127 and ch.isdecimal() for ch in text)


# The Unicode spaces Python strips around a number.
UNICODE_SPACES = frozenset("\x85\xa0\u1680\u2000\u2001\u2002\u2003\u2004\u2005\u2006\u2007\u2008\u2009\u200a\u2028\u2029\u202f\u205f\u3000")


def outside_ascii(text):
    return any(ord(ch) > 127 and ch not in UNICODE_SPACES for ch in text)


class Files:
    """Parquet files of chosen rows of the texts, one per set of ids, so a
    frame reads exactly those rows (no filter by a long id list)."""

    def __init__(self, work):
        self.work = work
        self.paths = {}

    def of(self, ids):
        key = tuple(ids)
        if key not in self.paths:
            path = os.path.join(self.work, f"rows_{len(self.paths)}.parquet")
            texts = [TEXTS[i] if i < len(TEXTS) else None for i in key]
            pq.write_table(
                pa.table({"id": pa.array(key, type=pa.int64()), "t": pa.array(texts, type=pa.string())}),
                path,
            )
            self.paths[key] = path
        return self.paths[key]


# ---- polars --------------------------------------------------------------------


def kpl_column(session, files, target, strict, ids, lower=False):
    lf = kpl.scan_parquet(files.of(ids), session=session)
    t = kpl.col("t").str.to_lowercase() if lower else kpl.col("t")
    lf = lf.select("id", t.cast(target, strict=strict).alias("t")).sort("id")
    return lf.collect().to_arrow().column("t").to_pylist()


def polars_values(target):
    """polars' answer for each text: its value, None for a null, and whether
    strict=True fails on it."""
    out = []
    for text in TEXTS:
        lax = pl.Series([text], dtype=pl.String).cast(POLARS[target], strict=False)[0]
        try:
            strict = pl.Series([text], dtype=pl.String).cast(POLARS[target], strict=True)[0]
            fails = False
        except pl.exceptions.InvalidOperationError:
            strict, fails = None, True
        assert fails == (lax is None), (text, target)
        assert fails or same(strict, lax, target), (text, target)
        out.append(lax)
    return out


ALL = list(range(len(TEXTS) + 1))


def test_polars_lax_cast_equals_polars(session, files):
    for target in POLARS:
        want = polars_values(target) + [None]
        got = kpl_column(session, files, target, strict=False, ids=ALL)
        assert len(got) == len(want), target
        for text, g, w in zip(TEXTS + [None], got, want):
            assert same(g, w, target), (target, text, g, w)


def test_polars_strict_cast_fails_where_polars_fails(session, files):
    for target, name in (("int64", "Int64"), ("int32", "Int32"), ("float64", "Float64"), ("float32", "Float32")):
        want = polars_values(target)
        reads = [i for i, w in enumerate(want) if w is not None]
        got = kpl_column(session, files, target, strict=True, ids=reads + [NULL_ID])
        assert len(got) == len(reads) + 1, target
        for i, g in zip(reads, got):
            assert same(g, want[i], target), (target, TEXTS[i], g, want[i])
        assert got[-1] is None, target
        for i, w in enumerate(want):
            if w is not None:
                continue
            message = raised(lambda: kpl_column(session, files, target, strict=True, ids=[i]))
            if message is None:
                raise AssertionError(f"cast({name}, strict=True) of {TEXTS[i]!r} gave a value; polars fails")
            prefix = f"cast({name}, strict=True) cannot read the text: "
            assert names_the_text(message, prefix, TEXTS[i], ENGINE[target]), (target, TEXTS[i], message)


def test_polars_strict_message_names_the_text(session, files):
    i = TEXTS.index("3.5")
    message = raised(lambda: kpl_column(session, files, "int64", strict=True, ids=[i]))
    assert "Could not convert string 'cast(Int64, strict=True) cannot read the text: 3.5' to INT64" in message, message


# ---- pandas --------------------------------------------------------------------


def pandas_value(text, target):
    """pandas' value for `text` cast to `target`, or None where it fails."""
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        try:
            return pd.Series([text], dtype="str").astype(target)[0]
        except (ValueError, OverflowError):
            return None


def astype_column(session, files, target, ids, lower=False):
    df = komira.read_parquet(files.of(ids), session=session)
    t = df["t"].str.lower() if lower else df["t"]
    df = df.assign(t=t.astype(target)).sort_values("id")
    return df.materialize().to_arrow().column("t").to_pylist()


def test_pandas_astype_equals_pandas(session, files):
    for target in POLARS:
        want = [pandas_value(text, target) for text in TEXTS]
        reads = [i for i, w in enumerate(want) if w is not None and not other_script_digit(TEXTS[i])]
        got = astype_column(session, files, target, reads + [NULL_ID])
        assert len(got) == len(reads) + 1, target
        for i, g in zip(reads, got):
            assert same(g, want[i], target), (target, TEXTS[i], g, want[i])
        assert got[-1] is None, target
        for i, w in enumerate(want):
            if i in reads:
                continue
            text = TEXTS[i]
            message = raised(lambda: astype_column(session, files, target, [i]))
            if message is None:
                raise AssertionError(f"astype({target}) of {text!r} gave a value; pandas gives {w!r}")
            # the departure: pandas reads these digits, and komira does not
            assert w is None or other_script_digit(text), (target, text, w)
            if outside_ascii(text):
                prefix = f"astype({target}) cannot read the text, which holds a character outside ASCII: "
            else:
                prefix = f"astype({target}) cannot read the text: "
            assert names_the_text(message, prefix, text, PANDAS_ENGINE[target]), (target, text, message)


def test_pandas_messages_name_the_text(session, files):
    i = TEXTS.index("3.5")
    message = raised(lambda: astype_column(session, files, "int64", [i]))
    assert "Could not convert string 'astype(int64) cannot read the text: 3.5' to INT64" in message, message
    i = TEXTS.index("\u0663")
    message = raised(lambda: astype_column(session, files, "float64", [i]))
    expected = (
        "Could not convert string 'astype(float64) cannot read the text, which holds a character "
        "outside ASCII: \u0663' to DOUBLE"
    )
    assert expected in message, message
    i = TEXTS.index("--1")
    message = raised(lambda: astype_column(session, files, "float32", [i]))
    assert "Could not convert string 'astype(float32) cannot read the text: --1' to DOUBLE" in message, message


def test_a_computed_string_is_cast_as_a_column_is(session, files):
    """The text lower-cased, then cast: polars' and pandas' answers for the
    lower-cased text, on the rows each library reads."""
    for target in POLARS:
        lowered = [text.lower() for text in TEXTS]
        want = [pl.Series([t], dtype=pl.String).cast(POLARS[target], strict=False)[0] for t in lowered] + [None]
        got = kpl_column(session, files, target, strict=False, ids=ALL, lower=True)
        for text, g, w in zip(TEXTS + [None], got, want):
            assert same(g, w, target), ("polars lower", target, text, g, w)
        reads = [
            i
            for i, t in enumerate(lowered)
            if pandas_value(t, target) is not None and not other_script_digit(t)
        ]
        got = astype_column(session, files, target, reads, lower=True)
        for i, g in zip(reads, got):
            assert same(g, pandas_value(lowered[i], target), target), ("pandas lower", target, TEXTS[i], g)


def test_the_float32_texts_tell_the_two_roundings_apart():
    """The cases above hold each skin to its library's rounding only if the
    roundings differ on some text of the file; they do."""
    text = "1.0000000596046447753906250066"
    assert TEXTS.index(text) >= 0
    assert pandas_value(text, "float32") == 1.0
    assert pl.Series([text]).cast(pl.Float32)[0] == 1.0000001192092896


def main(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument("--lib-dir", required=True)
    parser.add_argument("--runtime-dir", required=True)
    args = parser.parse_args(argv)
    _native.load(os.path.join(args.lib_dir, "libkomira"))
    with tempfile.TemporaryDirectory() as work:
        files = Files(work)
        with Session() as session:
            test_polars_lax_cast_equals_polars(session, files)
            test_polars_strict_cast_fails_where_polars_fails(session, files)
            test_polars_strict_message_names_the_text(session, files)
            test_pandas_astype_equals_pandas(session, files)
            test_pandas_messages_name_the_text(session, files)
            test_a_computed_string_is_cast_as_a_column_is(session, files)
            test_the_float32_texts_tell_the_two_roundings_apart()
    print(f"text_numbers_oracle: {len(TEXTS)} texts at four targets in both skins")


if __name__ == "__main__":
    main(sys.argv[1:])
