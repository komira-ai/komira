# kernels

Expression kernels of the query engine: the code that evaluates a
`plan_expr` expression over Arrow columns from `arrow`. The
package root exports nothing; import from the modules. The main ones:

- `expr_interpreter`: `interpret_expr` evaluates an `Expr` for one row given
  as a `RowContext` (column name to value), returning an `EvalScalar` that is
  an integer, float, boolean, string or NULL. It covers column references,
  literals, arithmetic, comparisons, `AND`/`OR`/`NOT`, `IS [NOT] NULL`, a few
  numeric unary functions, casts and aliases; mixed integer and float
  arithmetic is done in float; a missing column reads as NULL; other
  expression kinds evaluate to NULL. It is the slow fallback the engine uses
  for shapes no specialised kernel covers.
- `temporal_extract`: year, quarter, month, day, hour, minute, second, ISO
  week, day of week or year and `date_trunc` over `DATE32` (days since
  1970-01-01) and timestamp columns; NULL rows stay NULL.
- `cast_string_to_number`: text read as BIGINT, INTEGER, DOUBLE or REAL
  exactly as DuckDB reads it in `CAST` (a fraction rounds an integer half
  away from zero, `'1e3'`, `'1_000'` and `'0x1F'` are numbers, floats are
  correctly rounded): `parse_text_int64` and its three twins answer the value
  or None, and the column casts raise DuckDB's Conversion Error on a value
  that does not convert, or yield NULL for it in `try_mode` (TRY_CAST).
- `cast_to_varchar_kernels`: integer, float, boolean, dictionary and null
  columns written as strings.
- `date_add`: `date32_add_months_days` moves a `DATE32` column by a constant
  number of calendar months (the day of month clamps to the last day of the
  target month) and then by a constant number of days, raising when a result
  does not fit `DATE32`; `date32_to_timestamp_us` widens it to microsecond
  timestamps at midnight. NULL rows stay NULL.
- `row_sample`: the column kernels of a row sample over `INT64` ids,
  `row_sample_key_array` (the sort key), `row_sample_in_range_array` (whether
  the hash lies in `[lo, hi)`, with no upper bound when `has_hi` is false) and
  `row_sample_mix_array` (the hash of a pair), over the hash of
  `hashing.row_sample`. A NULL id, or for the mix either side NULL, gives NULL.
- `sel_kernels`, `match_fn`, `binary_fn`, `hash_fn` and their `builtin_*`
  conformers: compile-time specialised comparison, arithmetic and hash loops
  over columns and selection vectors; `kleene` and `comparison_kleene`:
  three-valued (`TRUE`/`FALSE`/`NULL`) logic for filters; `join_key_envelope`:
  which column types may form a composite hash-join key; `simd_of` and
  `eval_chunks`: SIMD chunk types the kernels share; `runtime_expr` and
  `expr_kernel_templates`: the expression shapes the specialised kernels are
  chosen for.

It does not plan or optimise queries, and it reads no files.

## Examples

Evaluate an expression for one row:

```mojo module
from std.testing import assert_equal, assert_true
from plan_expr.expr import Expr, BIN_AND, BIN_GT, BIN_MUL, BIN_SUB, UN_IS_NULL
from plan_expr.scalar_value import ScalarValue
from kernels.expr_interpreter import EVAL_KIND_BOOL, EVAL_KIND_FLOAT, RowContext, interpret_expr


def main() raises:
    var row = RowContext.empty()
    row.set_float("price", 100.0)
    row.set_float("discount", 0.25)
    row.set_int("qty", 30)

    # price * (1 - discount)
    var net = Expr.binary(
        BIN_MUL,
        Expr.col_ref("price"),
        Expr.binary(BIN_SUB, Expr.literal(ScalarValue.from_float(1.0)), Expr.col_ref("discount")),
    )
    var r = interpret_expr(net, row)
    assert_equal(r.kind, EVAL_KIND_FLOAT)
    assert_equal(r.float_val, 75.0)

    # qty > 25 AND note IS NULL; "note" is not in the row, so it reads as NULL.
    var check = Expr.binary(
        BIN_AND,
        Expr.binary(BIN_GT, Expr.col_ref("qty"), Expr.literal(ScalarValue.from_int64(25))),
        Expr.unary(UN_IS_NULL, Expr.col_ref("note")),
    )
    var b = interpret_expr(check, row)
    assert_equal(b.kind, EVAL_KIND_BOOL)
    assert_true(b.bool_val)
```

Date parts of a `DATE32` column, and text read as numbers:

```mojo module
from std.testing import assert_equal, assert_true
from arrow.primitive_array import PrimitiveArray
from arrow.string_array import StringArray
from kernels.cast_string_to_number import cast_string_to_int64, parse_text_float64, parse_text_int64
from kernels.cast_to_varchar_kernels import cast_int64_to_string
from kernels.date_add import date32_add_months_days, date32_to_timestamp_us
from kernels.temporal_extract import date_trunc_date32, extract_day_date32, extract_month_date32, extract_quarter_date32, extract_year_date32, parse_trunc_unit


def main() raises:
    # 2026-11-04 and 2028-02-29, as days since 1970-01-01.
    var days = List[Scalar[DType.int32]]()
    days.append(20761)
    days.append(21243)
    var dates = PrimitiveArray[DType.int32].from_list(days)
    var years = extract_year_date32(dates)
    var months = extract_month_date32(dates)
    var day_of_month = extract_day_date32(dates)
    assert_equal(years.get(0), 2026)
    assert_equal(months.get(0), 11)
    assert_equal(day_of_month.get(0), 4)
    assert_equal(extract_quarter_date32(dates).get(0), 4)
    assert_equal(years.get(1), 2028)
    assert_equal(months.get(1), 2)
    assert_equal(day_of_month.get(1), 29)
    var month_start = date_trunc_date32(dates, parse_trunc_unit("month"))
    assert_equal(month_start.get(0), 20758)  # 2026-11-01

    # One month later, then 3 days later: 2026-12-04 plus 3 days is 2026-12-07.
    var shifted = date32_add_months_days(dates, 1, 3)
    assert_equal(shifted.get(0), 20794)  # 2026-12-07
    assert_equal(date32_to_timestamp_us(dates).get(0), 20761 * 86_400_000_000)

    var text = List[String]()
    text.append("42")
    text.append("-7")
    text.append("seven")
    var strings = StringArray.from_strings(text)
    var ints = cast_string_to_int64(strings, try_mode=True)
    assert_equal(ints.get(0), 42)
    assert_equal(ints.get(1), -7)
    assert_true(ints.is_null(2))  # does not parse: NULL in try mode

    var strict_refused = False
    try:
        _ = cast_string_to_int64(strings)
    except:
        strict_refused = True
    assert_true(strict_refused)  # and an error in strict mode

    # One value, as DuckDB's CAST reads it: None where the cast fails.
    assert_equal(parse_text_int64("2.5").value(), 3)  # half away from zero
    assert_equal(parse_text_int64("-2.5").value(), -3)
    assert_equal(parse_text_int64(" 1e3 ").value(), 1000)
    assert_equal(parse_text_int64("0x1F").value(), 31)
    assert_true(not parse_text_int64("seven"))
    assert_equal(parse_text_float64("1_000.5").value(), 1000.5)

    var back = cast_int64_to_string(ints)
    assert_equal(back.get(0), "42")
    assert_equal(back.get(1), "-7")
    assert_true(back.is_null(2))
```

A row sample over `INT64` ids, as the kernels of `EXPR_ROW_SAMPLE` run it; each
row equals the scalar function of `hashing`, and a NULL id stays NULL:

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo
from arrow.primitive_array import PrimitiveArray
from hashing import row_sample_key, row_sample_mix
from kernels.row_sample import row_sample_in_range_array, row_sample_key_array, row_sample_mix_array

var ids = PrimitiveArray[DType.int64].allocate_nullable(3)
ids.set(0, 0)
ids.set(1, 1)
ids.set(2, -1)
ids._set_null(1)

var keys = row_sample_key_array(0, ids)
assert_equal(keys.get(0), 5150775175532752089)  # the key of id 0 under seed 0
assert_equal(keys.get(2), row_sample_key(0, -1))
assert_true(keys.is_null(1))

# The window [0xc000000000000000, no upper bound) holds the hash of id 0 (0xc77b...).
var kept = row_sample_in_range_array(0, 0xC000000000000000, 0, False, ids)
assert_true(kept.get(0))
assert_false(kept.get(2))
assert_true(kept.is_null(1))

var mixed = row_sample_mix_array(ids, ids)
assert_equal(mixed.get(0), row_sample_mix(0, 0))
assert_true(mixed.is_null(1))
```
