"""(pandas, cast) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover `astype` of an integer column with
missing values to float64, of int32 to int64 and to float64, of an integer to
string, and of int32, with zeros, to bool.

The edge `date_text_to_date32` casts a string column of date text to the
Arrow date, through files of its own:

- pandas' spellings `"date32[pyarrow]"` and `"date32[day][pyarrow]"` of a
  column of `YYYY-MM-DD` text, with a missing value, leap days, the year
  9999 and the turn of a year, answer pandas' dates;
- each text pandas' cast refuses (surrounding spaces, a one-digit month or
  day, another separator, a time of day, a sign, `Z`, a day the month does
  not have, a non-leap February 29, an empty string, words, DuckDB's
  `infinity` and `epoch`) fails the query in komira as it raises in pandas;
- a bare `"date32"` and `pa.date32()` are pandas' TypeError in both.

    test_cast.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import os
import sys

import komira
import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case(
        "astype",
        lambda P, d, o: d.assign(
            kf=d["k"].astype("float64"),
            il=d["i32"].astype("int64"),
            idbl=d["i32"].astype("float64"),
            ns=d["n"].astype("string"),
            ib=d["i32"].astype("bool"),
        )[["n", "kf", "il", "idbl", "ns", "ib"]],
        False,
    ),
]

# Text pandas' date32[pyarrow] reads, with a missing value (row 2).
DATE_TEXT = ["2026-09-15", "2028-02-29", None, "9999-12-31", "2027-01-01", "2400-02-29", "2026-12-31"]

# Text pandas' date32[pyarrow] refuses: the query fails on each one alone.
NOT_DATE_TEXT = [
    " 2026-09-15 ",
    "2026-9-5",
    "2026/09/15",
    "2026 09 15",
    "2026-09-15 10:11:12",
    "2026-09-15T10:11:12",
    "+2026-09-15",
    "-2026-09-15",
    "2026-09-15Z",
    "2026-02-30",
    "2026-02-29",
    "2100-02-29",
    "2026-13-01",
    "2026-09-00",
    "12026-09-15",
    "20260915",
    "",
    "not a date",
    "infinity",
    "epoch",
]


def _write_text(path, values):
    import pyarrow as pa
    import pyarrow.parquet as pq

    pq.write_table(pa.table({"id": pa.array(range(len(values)), pa.int64()), "ds": pa.array(values, pa.string())}), path)
    return path


def _raises(call):
    try:
        call()
    except Exception as e:  # the type and text are each caller's to check
        return e
    return None


def date_text_to_date32(session, work):
    import pyarrow as pa

    pd = pandas_oracle.pandas()
    path = _write_text(os.path.join(work, "date_text.parquet"), DATE_TEXT)
    for spelling in ("date32[pyarrow]", "date32[day][pyarrow]"):
        got = komira.read_parquet(path, session=session).astype({"ds": spelling}).sort_values("id")
        want = pd.read_parquet(path).astype({"ds": spelling}).sort_values("id")
        pandas_oracle.check("astype " + spelling, got, want, True)
    k = komira.read_parquet(path, session=session)
    got = k.assign(dd=k["ds"].astype(pd.ArrowDtype(pa.date32())))[["id", "dd"]].sort_values("id")
    p = pd.read_parquet(path)
    want = p.assign(dd=p["ds"].astype(pd.ArrowDtype(pa.date32())))[["id", "dd"]].sort_values("id")
    pandas_oracle.check("Series.astype ArrowDtype(date32)", got, want, True)

    failures = []
    for i, text in enumerate(NOT_DATE_TEXT):
        one = _write_text(os.path.join(work, "not_date_{}.parquet".format(i)), [text])
        p = _raises(lambda: pd.read_parquet(one).astype({"ds": "date32[pyarrow]"}))
        k = _raises(lambda: komira.read_parquet(one, session=session).astype({"ds": "date32[pyarrow]"}).materialize().to_arrow())
        if p is None:
            failures.append("{!r}: pandas read it, so it does not belong in NOT_DATE_TEXT".format(text))
        elif k is None:
            failures.append("{!r}: pandas raises {}, komira answered".format(text, type(p).__name__))
    if failures:
        raise AssertionError("text pandas refuses: " + "; ".join(failures))

    for spelling, label in (("date32", "'date32'"), (pa.date32(), "pa.date32()")):
        p = _raises(lambda: pd.read_parquet(path).astype({"ds": spelling}))
        k = _raises(lambda: komira.read_parquet(path, session=session).astype({"ds": spelling}))
        if not (isinstance(p, TypeError) and isinstance(k, TypeError) and str(k).startswith(str(p))):
            raise AssertionError("astype({}): pandas {!r}, komira {!r}".format(label, p, k))


if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "cast", cases=CASES, edges=(date_text_to_date32,))
