"""(pandas, temporal_extract) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover the `dt` year, quarter, month, day,
hour, minute, second, microsecond, day of week and day of year of a timestamp
column with a missing value, at the edges of weeks, months, years and a leap
day, and `dt.floor` to a day.

    test_temporal_extract.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case(
        "fields",
        lambda P, d, o: d.assign(
            y=d["t"].dt.year,
            q=d["t"].dt.quarter,
            mo=d["t"].dt.month,
            dd=d["t"].dt.day,
            h=d["t"].dt.hour,
            mi=d["t"].dt.minute,
            sec=d["t"].dt.second,
            us=d["t"].dt.microsecond,
            dow=d["t"].dt.dayofweek,
            doy=d["t"].dt.dayofyear,
        )[["n", "y", "q", "mo", "dd", "h", "mi", "sec", "us", "dow", "doy"]],
        False,
    ),
    Case("floor_to_day", lambda P, d, o: d.assign(day=d["t"].dt.floor("D"))[["n", "day"]], False),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "temporal_extract", cases=CASES)
