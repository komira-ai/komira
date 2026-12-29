"""Functions `Series.map` and `Series.apply` take and refuse
(test_series_map.py, test_series_apply.py), and komira.pl's `map_elements`
and `map_batches` (test_pl_map.py), declared with the public `komira.udf` or
left plain."""

import komira


@komira.udf
def double(x: int) -> int:
    return x * 2


@komira.udf(null_mode="manual")
def double_manual(x: int) -> int:
    return -1 if x is None else x * 2


@komira.udf(kind="map_batches_column", return_dtype="int64")
def shifted(values):
    return values


@komira.udf(kind="row", return_dtype="int64", columns=["a"])
def row_a(r):
    return r.a


@komira.udf(kind="map_batches_frame", schema={"a": "int64"}, columns=["a"])
def frame_a(df):
    return df


@komira.udf
def pair(a: int, b: int) -> int:
    return a + b


@komira.udf
def keyword_only(*, x: int) -> int:
    return x


def plain(x: int) -> str:
    return str(x)


def plain_complex(x: int) -> complex:
    return complex(x)


def plain_no_return_hint(x):
    return x


def plain_pair(a, b):
    return a


def plain_with_default(x: int, step: int = 1) -> int:
    return x + step
