# plan_expr

The expression language of a plan (Expr, AggExpr, ScalarValue, ColExpr builder, UDF payloads, ExprId/ExprPool) and the comptime schema descriptor.

There is no facade: import from the sub-modules (`plan_expr.col_expr`,
`plan_expr.expr`, `plan_expr.agg_expr`,
`plan_expr.scalar_value`, and so on).

- `col(name)` and `lit(value)` start a `ColExpr`, a builder whose comparison
  (`> < == !=`) and boolean (`& |`) operators return an `Expr`, and whose
  arithmetic (`+ - * /`) returns another `ColExpr`. `.alias(name)` names the
  output column.
- `Expr` is the tree a plan holds. Its text (`write_to`, so `String(e)`) names
  every node and value; a plan's render, and so its structural hash, is built
  from it, so two different expressions render differently.
- `AggExpr` is an aggregation (`sum`, `count`, `min`, `max`, `mean`, ...) with
  an optional output name.
- `ScalarValue` is one typed value: a literal, a statistic, a NULL. A timestamp
  literal carries a zone tag (`ts_tz`, empty when naive).

## Examples

A filter predicate and a computed column, and their text:

```mojo module
from std.testing import assert_equal, assert_true
from plan_expr.col_expr import ColExpr, col
from plan_expr.expr import BIN_AND, BIN_GT


def main() raises:
    var adult = col("age") > 25
    assert_true(adult.is_binary())
    assert_equal(Int(adult.binary_op()), Int(BIN_GT))
    assert_equal(adult.binary_left_ref().col_ref_name(), "age")
    assert_equal(String(adult), "BinaryOp(GT, ColRef(age), Literal(ScalarValue(int64, 25)))")

    # `&` combines two predicates into one AND node.
    var both = ColExpr(adult^) & (col("score") > col("bar"))
    assert_equal(Int(both.binary_op()), Int(BIN_AND))
    assert_equal(
        String(both),
        "BinaryOp(AND, BinaryOp(GT, ColRef(age), Literal(ScalarValue(int64, 25))),"
        + " BinaryOp(GT, ColRef(score), ColRef(bar)))",
    )

    # Arithmetic stays a ColExpr until `.alias` names the output column.
    var total = (col("price") * col("quantity")).alias("total")
    assert_true(total.is_alias())
    assert_equal(total.alias_name(), "total")
    assert_equal(String(total), 'Alias(BinaryOp(MUL, ColRef(price), ColRef(quantity)), "total")')
```

A row sample's expansion: the key of a row id's hash, a range test on it, and
a mix of two values. Its text carries the seed and both bounds:

```mojo module
from std.testing import assert_equal
from plan_expr.expr import Expr


def main() raises:
    var key = Expr.row_sample_key(UInt64(7), Expr.col_ref("id"))
    assert_equal(String(key), "RowSample(op=0, seed=7, lo=0, hi=none, v=1, n=1, ColRef(id))")

    var in_range = Expr.row_sample_in_range(UInt64(7), UInt64(2), UInt64(9), True, Expr.col_ref("id"))
    assert_equal(String(in_range), "RowSample(op=1, seed=7, lo=2, hi=9, v=1, n=1, ColRef(id))")

    var mixed = Expr.row_sample_mix(Expr.col_ref("a"), Expr.col_ref("b"))
    assert_equal(
        String(mixed),
        "RowSample(op=2, seed=0, lo=0, hi=none, v=1, n=2, ColRef(a), ColRef(b))",
    )
```

Aggregations, named and unnamed:

```mojo module
from std.testing import assert_equal, assert_false
from plan_expr.agg_expr import AGG_COUNT, AGG_SUM, count, sum
from plan_expr.col_expr import col


def main() raises:
    var revenue = sum(col("amount")).alias("revenue")
    assert_equal(Int(revenue.func), Int(AGG_SUM))
    assert_equal(revenue.alias_name.value(), "revenue")
    assert_equal(String(revenue), 'SUM(ColRef(amount)).alias("revenue")')

    var rows = count()  # COUNT(*): no argument, no name
    assert_equal(Int(rows.func), Int(AGG_COUNT))
    assert_false(Bool(rows.alias_name))
    assert_equal(String(rows), "COUNT(*)")
```

The median, and a quartile whose fraction is a FLOAT64 literal in its second
slot:

```mojo module
from std.testing import assert_equal
from plan_expr.agg_expr import (
    AGG_MEDIAN,
    AGG_QUANTILE_CONT,
    median,
    quantile_cont,
)
from plan_expr.col_expr import col


def main() raises:
    var mid = median(col("price"))
    assert_equal(Int(mid.func), Int(AGG_MEDIAN))

    var q1 = quantile_cont(col("price"), 0.25).alias("q1")
    assert_equal(Int(q1.func), Int(AGG_QUANTILE_CONT))
    assert_equal(q1.child1.value().literal_value().float_val, 0.25)
    assert_equal(
        String(q1),
        'QUANTILE_CONT(ColRef(price), Literal(ScalarValue(float64, 0.25))).alias("q1")',
    )
```

Scalar values compare by type and value, and a NULL is its own kind:

```mojo module
from std.testing import assert_equal, assert_true, assert_false
from plan_expr.scalar_value import ScalarValue


def main() raises:
    var seven = ScalarValue.from_int(7)
    assert_true(seven.is_int())
    assert_true(seven == ScalarValue.from_int(7))
    assert_true(seven != ScalarValue.from_int(8))
    assert_equal(String(seven), "ScalarValue(int64, 7)")
    assert_equal(String(ScalarValue.from_string("eu")), 'ScalarValue(utf8, "eu")')
    assert_equal(String(ScalarValue.from_bool(True)), "ScalarValue(bool, true)")

    var missing = ScalarValue.null(DType.int64)
    assert_true(missing.is_null())
    assert_false(missing.is_int())
    assert_true(missing.null_type() == DType.int64)  # the NULL keeps its column type
```

A zone conversion over a timestamp column, and a zoned literal. Only "UTC" is
served as a zone name for now; the shape of a node (localize, to-local, retag)
is checked when the plan is checked:

```mojo module
from std.testing import assert_equal, assert_true, assert_false
from plan_expr.expr import Expr
from plan_expr.scalar_value import ScalarValue


def main() raises:
    # A naive child read as a wall clock in "UTC" and tagged "UTC": a localize.
    var localized = Expr.zone_convert(Expr.col_ref("ts"), "UTC", "UTC")
    assert_true(localized.is_zone_convert())
    assert_equal(localized.zone_convert_zone(), "UTC")
    assert_equal(localized.zone_convert_result_tz(), "UTC")
    assert_equal(
        String(localized),
        'ZoneConvert(ColRef(ts), zone="UTC", result_tz="UTC", gap=0, fold=0)',
    )

    # A zoned literal holds UTC ticks; it differs from the naive literal.
    var zoned = ScalarValue.timestamp_micros_tz(5, "UTC")
    assert_equal(String(zoned), 'ScalarValue(timestamp[us, tz="UTC"], 5)')
    assert_false(zoned == ScalarValue.timestamp_micros(5))
```
