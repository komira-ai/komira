"""TPC-H q1 .. q22 at scale factor 1 through the installed wheel, as komira
DataFrame programs (no SQL text), against the answers DuckDB gave (python/BUCK,
`tpch_via_wheel_test`).

The wheel is installed into an empty prefix (python/install_test.bzl, as for
test_installed.py) and this script runs there with the prefix's interpreter in
isolated mode, from an empty directory:

    python3 -I test_tpch_installed.py --site <site directory>
        --compare <tpch_compare.py> --data <dir> --answers <answers.txt>
        --queries <dir> [--host-lib <library>]...

`--data` holds `tpch/sf1/<table>.parquet` for the eight tables, `--answers` is
DuckDB's recorded answers to the 22 queries over those files and `--queries`
the directory of `q1.sql` .. `q22.sql`, all three from
`komira//src/tpch_answers:tpch_sf1` (`[data]`, `[answers.txt]`, `[queries]`).
The answers file names the SHA-256 of the 22 query texts (`# suite tpch sha256`);
the texts read here, which komira does not run, must hash to it, so the programs
below are held to the answers DuckDB gave to those texts.

It holds, for each of the 22 queries, in order:

- the query's DataFrame program (`PROGRAMS`: the pandas-shaped frame over
  `komira.read_parquet`, run at `materialize()`) is accepted and answered; a
  refusal is a `KomiraError` whose message starts `<step>: <reason>` (the token
  printed in the table), and an answer column the comparison has no cell for is
  `RESULT_TYPE_UNSUPPORTED`;
- the answer's signature (tpch_compare.py: row count, per column the counts,
  the exact sums of integers and decimals, the double sums within 1e-9, the
  hash of texts, and the declared type of each column) equals DuckDB's, except
  that a column DuckDB declares HUGEINT may be BIGINT, the type of a frame's sum
  of integers (named in the query's detail; its values still compare exactly);
- the rows are in the order of the query's ORDER BY.

The per-query table is written to standard output. The script fails when any
query is not `PASS`, with every failing query and its refusal token or first
difference on the last line.

The derived-from-TPC-H notice applies: this is not a TPC-H result and is not
comparable to published TPC-H results.
"""

import ctypes
import datetime
import decimal
import hashlib
import importlib.util
import os
import sys

_VALUED = ("--site", "--compare", "--data", "--answers", "--queries")

QUERIES = ["q{}".format(n) for n in range(1, 23)]

TABLES = ("customer", "lineitem", "nation", "orders", "part", "partsupp", "region", "supplier")


# ---- the 22 programs ---------------------------------------------------------
#
# Each program is a function of `Tables`, which reads a table of the staged data
# as a frame of the session, and returns the frame whose answer is the query's:
# the columns in the order of the query's select list, and its row order and
# LIMIT. Decimal columns stay decimals (their sums are exact); a decimal sum is
# written `sum(min_count=1)` (SQL's SUM of a group that has rows), through
# `sums`, which the engine runs on a decimal where its zero-filled default is
# not run on one yet.

D = decimal.Decimal


def day(text):
    return datetime.date.fromisoformat(text)


class Tables:
    """The staged tables of one session, read as frames."""

    def __init__(self, komira, session, data):
        self._komira = komira
        self._session = session
        self._data = data

    def __call__(self, table, *columns):
        path = os.path.join(self._data, "tpch", "sf1", table + ".parquet")
        return self._komira.read_parquet(path, session=self._session)[list(columns)]


def sums(frame, keys, **named):
    """One row per group of `keys` (one row in all when `keys` is empty) with
    `name=column` summed by `sum(min_count=1)`, the keys then the sums."""
    keys = list(keys)
    if not keys:
        frame, keys = frame.assign(whole=0), ["whole"]
    out = None
    for name, column in named.items():
        part = frame.groupby(keys)[column].sum(min_count=1)
        if name != column:
            part = part.rename(columns={column: name})
        out = part if out is None else out.merge(part, on=keys)
    return out


def counts(frame, keys, **named):
    """The `agg` of non-sum reductions, `name=(column, how)`."""
    return frame.groupby(list(keys)).agg(**named)


def by_decimal(frame, column, ascending=True, then=(), then_ascending=()):
    """`frame` sorted by the decimal `column` and then by `then`. The engine's
    sort does not take a decimal key yet, so the sort runs on a float64 copy of
    the column (a decimal of these answers has well under 15 digits, so distinct
    values stay distinct and in order) that is dropped after it."""
    key = column + "_key"
    keys = [key] + list(then)
    sorted_frame = frame.assign(**{key: frame[column].astype("float64")}).sort_values(
        keys, ascending=[ascending] + list(then_ascending)
    )
    return sorted_frame[[c for c in frame.columns]]


def revenue_of(frame):
    """`l_extendedprice * (1 - l_discount)` written over columns alone."""
    return frame["l_extendedprice"] - frame["l_extendedprice"] * frame["l_discount"]


def nations_of_region(t, name):
    region = t("region", "r_regionkey", "r_name")
    region = region[region["r_name"] == name]
    nation = t("nation", "n_nationkey", "n_name", "n_regionkey")
    return nation.merge(region, left_on="n_regionkey", right_on="r_regionkey")[["n_nationkey", "n_name"]]


def nations_named(t, *names):
    nation = t("nation", "n_nationkey", "n_name")
    return nation[nation["n_name"].isin(list(names))]


def q1(t):
    li = t("lineitem", "l_returnflag", "l_linestatus", "l_quantity", "l_extendedprice", "l_discount", "l_tax", "l_shipdate")
    li = li[li["l_shipdate"] <= day("1998-09-02")]
    li = li.assign(disc_price=revenue_of(li))
    li = li.assign(charge=li["disc_price"] + li["disc_price"] * li["l_tax"])
    keys = ["l_returnflag", "l_linestatus"]
    total = sums(li, keys, sum_qty="l_quantity", sum_base_price="l_extendedprice", sum_disc_price="disc_price", sum_charge="charge")
    rest = counts(
        li, keys, avg_qty=("l_quantity", "mean"), avg_price=("l_extendedprice", "mean"), avg_disc=("l_discount", "mean"),
        count_order=("l_quantity", "size"),
    )
    return total.merge(rest, on=keys).sort_values(keys)


def q2(t):
    part = t("part", "p_partkey", "p_mfgr", "p_type", "p_size")
    supplier = t("supplier", "s_suppkey", "s_name", "s_address", "s_nationkey", "s_phone", "s_acctbal", "s_comment")
    partsupp = t("partsupp", "ps_partkey", "ps_suppkey", "ps_supplycost")
    suppliers = supplier.merge(nations_of_region(t, "EUROPE"), left_on="s_nationkey", right_on="n_nationkey")
    offers = partsupp.merge(suppliers, left_on="ps_suppkey", right_on="s_suppkey")
    cheapest = counts(offers, ["ps_partkey"], min_cost=("ps_supplycost", "min"))
    wanted = part[(part["p_size"] == 15) & part["p_type"].str.endswith("BRASS")]
    joined = wanted.merge(offers, left_on="p_partkey", right_on="ps_partkey").merge(cheapest, on="ps_partkey")
    # The hash join does not take a decimal key, so the equality is held on float64 copies of the same values.
    joined = joined[joined["ps_supplycost"].astype("float64") == joined["min_cost"].astype("float64")]
    joined = by_decimal(joined, "s_acctbal", False, ["n_name", "s_name", "p_partkey"], [True, True, True])
    return joined[["s_acctbal", "s_name", "n_name", "p_partkey", "p_mfgr", "s_address", "s_phone", "s_comment"]].head(100)


def q3(t):
    customer = t("customer", "c_custkey", "c_mktsegment")
    orders = t("orders", "o_orderkey", "o_custkey", "o_orderdate", "o_shippriority")
    li = t("lineitem", "l_orderkey", "l_extendedprice", "l_discount", "l_shipdate")
    customer = customer[customer["c_mktsegment"] == "BUILDING"]
    orders = orders[orders["o_orderdate"] < day("1995-03-15")]
    li = li[li["l_shipdate"] > day("1995-03-15")]
    joined = orders.merge(customer[["c_custkey"]], left_on="o_custkey", right_on="c_custkey")
    joined = li.merge(joined, left_on="l_orderkey", right_on="o_orderkey")
    joined = joined.assign(revenue=revenue_of(joined))
    grouped = sums(joined, ["l_orderkey", "o_orderdate", "o_shippriority"], revenue="revenue")
    grouped = by_decimal(grouped, "revenue", False, ["o_orderdate"], [True]).head(10)
    return grouped[["l_orderkey", "revenue", "o_orderdate", "o_shippriority"]]


def q4(t):
    orders = t("orders", "o_orderkey", "o_orderpriority", "o_orderdate")
    li = t("lineitem", "l_orderkey", "l_commitdate", "l_receiptdate")
    orders = orders[(orders["o_orderdate"] >= day("1993-07-01")) & (orders["o_orderdate"] < day("1993-10-01"))]
    late = li[li["l_commitdate"] < li["l_receiptdate"]]
    orders = orders[orders["o_orderkey"].isin(late["l_orderkey"])]
    return counts(orders, ["o_orderpriority"], order_count=("o_orderkey", "size")).sort_values("o_orderpriority")


def q5(t):
    customer = t("customer", "c_custkey", "c_nationkey")
    orders = t("orders", "o_orderkey", "o_custkey", "o_orderdate")
    li = t("lineitem", "l_orderkey", "l_suppkey", "l_extendedprice", "l_discount")
    supplier = t("supplier", "s_suppkey", "s_nationkey")
    orders = orders[(orders["o_orderdate"] >= day("1994-01-01")) & (orders["o_orderdate"] < day("1995-01-01"))]
    joined = orders.merge(customer, left_on="o_custkey", right_on="c_custkey")
    joined = li.merge(joined, left_on="l_orderkey", right_on="o_orderkey")
    joined = joined.merge(supplier, left_on="l_suppkey", right_on="s_suppkey")
    joined = joined[joined["c_nationkey"] == joined["s_nationkey"]]
    joined = joined.merge(nations_of_region(t, "ASIA"), left_on="s_nationkey", right_on="n_nationkey")
    joined = joined.assign(revenue=revenue_of(joined))
    return by_decimal(sums(joined, ["n_name"], revenue="revenue"), "revenue", False)


def q6(t):
    li = t("lineitem", "l_shipdate", "l_discount", "l_quantity", "l_extendedprice")
    li = li[
        (li["l_shipdate"] >= day("1994-01-01"))
        & (li["l_shipdate"] < day("1995-01-01"))
        & li["l_discount"].between(D("0.05"), D("0.07"))
        & (li["l_quantity"] < 24)
    ]
    li = li.assign(volume=li["l_extendedprice"] * li["l_discount"])
    return sums(li, [], revenue="volume")[["revenue"]]


def q7(t):
    supplier = t("supplier", "s_suppkey", "s_nationkey")
    li = t("lineitem", "l_orderkey", "l_suppkey", "l_extendedprice", "l_discount", "l_shipdate")
    orders = t("orders", "o_orderkey", "o_custkey")
    customer = t("customer", "c_custkey", "c_nationkey")
    nations = nations_named(t, "FRANCE", "GERMANY")
    li = li[(li["l_shipdate"] >= day("1995-01-01")) & (li["l_shipdate"] <= day("1996-12-31"))]
    supp_nation = nations.rename(columns={"n_nationkey": "s_nationkey", "n_name": "supp_nation"})
    cust_nation = nations.rename(columns={"n_nationkey": "c_nationkey", "n_name": "cust_nation"})
    supplier = supplier.merge(supp_nation, on="s_nationkey")
    customer = customer.merge(cust_nation, on="c_nationkey")
    joined = li.merge(supplier, left_on="l_suppkey", right_on="s_suppkey")
    joined = joined.merge(orders, left_on="l_orderkey", right_on="o_orderkey")
    joined = joined.merge(customer, left_on="o_custkey", right_on="c_custkey")
    joined = joined[
        ((joined["supp_nation"] == "FRANCE") & (joined["cust_nation"] == "GERMANY"))
        | ((joined["supp_nation"] == "GERMANY") & (joined["cust_nation"] == "FRANCE"))
    ]
    joined = joined.assign(l_year=joined["l_shipdate"].dt.year, volume=revenue_of(joined))
    keys = ["supp_nation", "cust_nation", "l_year"]
    return sums(joined, keys, revenue="volume").sort_values(keys)


def q8(t):
    part = t("part", "p_partkey", "p_type")
    supplier = t("supplier", "s_suppkey", "s_nationkey")
    li = t("lineitem", "l_orderkey", "l_partkey", "l_suppkey", "l_extendedprice", "l_discount")
    orders = t("orders", "o_orderkey", "o_custkey", "o_orderdate")
    customer = t("customer", "c_custkey", "c_nationkey")
    america = nations_of_region(t, "AMERICA")
    supp_nation = t("nation", "n_nationkey", "n_name").rename(columns={"n_nationkey": "s_nationkey", "n_name": "nation"})
    part = part[part["p_type"] == "ECONOMY ANODIZED STEEL"]
    orders = orders[(orders["o_orderdate"] >= day("1995-01-01")) & (orders["o_orderdate"] <= day("1996-12-31"))]
    customer = customer[customer["c_nationkey"].isin(america["n_nationkey"])]
    joined = li.merge(part[["p_partkey"]], left_on="l_partkey", right_on="p_partkey")
    joined = joined.merge(supplier, left_on="l_suppkey", right_on="s_suppkey")
    joined = joined.merge(orders, left_on="l_orderkey", right_on="o_orderkey")
    joined = joined.merge(customer[["c_custkey"]], left_on="o_custkey", right_on="c_custkey")
    joined = joined.merge(supp_nation, on="s_nationkey")
    joined = joined.assign(o_year=joined["o_orderdate"].dt.year, volume=revenue_of(joined))
    total = sums(joined, ["o_year"], volume="volume")
    brazil = sums(joined[joined["nation"] == "BRAZIL"], ["o_year"], brazil="volume")
    both = total.merge(brazil, on="o_year")
    both = both.assign(mkt_share=both["brazil"].astype("float64") / both["volume"].astype("float64"))
    return both[["o_year", "mkt_share"]].sort_values("o_year")


def q9(t):
    part = t("part", "p_partkey", "p_name")
    supplier = t("supplier", "s_suppkey", "s_nationkey")
    li = t("lineitem", "l_orderkey", "l_partkey", "l_suppkey", "l_quantity", "l_extendedprice", "l_discount")
    partsupp = t("partsupp", "ps_partkey", "ps_suppkey", "ps_supplycost")
    orders = t("orders", "o_orderkey", "o_orderdate")
    nation = t("nation", "n_nationkey", "n_name")
    part = part[part["p_name"].str.contains("green", regex=False)]
    joined = li.merge(part[["p_partkey"]], left_on="l_partkey", right_on="p_partkey")
    joined = joined.merge(partsupp, left_on=["l_partkey", "l_suppkey"], right_on=["ps_partkey", "ps_suppkey"])
    joined = joined.merge(supplier, left_on="l_suppkey", right_on="s_suppkey")
    joined = joined.merge(orders, left_on="l_orderkey", right_on="o_orderkey")
    joined = joined.merge(nation, left_on="s_nationkey", right_on="n_nationkey")
    joined = joined.assign(
        nation=joined["n_name"],
        o_year=joined["o_orderdate"].dt.year,
        amount=revenue_of(joined) - joined["ps_supplycost"] * joined["l_quantity"],
    )
    return sums(joined, ["nation", "o_year"], sum_profit="amount").sort_values(["nation", "o_year"], ascending=[True, False])


def q10(t):
    customer = t("customer", "c_custkey", "c_name", "c_acctbal", "c_address", "c_phone", "c_comment", "c_nationkey")
    orders = t("orders", "o_orderkey", "o_custkey", "o_orderdate")
    li = t("lineitem", "l_orderkey", "l_extendedprice", "l_discount", "l_returnflag")
    nation = t("nation", "n_nationkey", "n_name")
    orders = orders[(orders["o_orderdate"] >= day("1993-10-01")) & (orders["o_orderdate"] < day("1994-01-01"))]
    li = li[li["l_returnflag"] == "R"]
    joined = li.merge(orders, left_on="l_orderkey", right_on="o_orderkey")
    joined = joined.merge(customer, left_on="o_custkey", right_on="c_custkey")
    joined = joined.merge(nation, left_on="c_nationkey", right_on="n_nationkey")
    joined = joined.assign(revenue=revenue_of(joined))
    keys = ["c_custkey", "c_name", "c_acctbal", "c_phone", "n_name", "c_address", "c_comment"]
    grouped = by_decimal(sums(joined, keys, revenue="revenue"), "revenue", False).head(20)
    return grouped[["c_custkey", "c_name", "revenue", "c_acctbal", "n_name", "c_address", "c_phone", "c_comment"]]


def q11(t):
    partsupp = t("partsupp", "ps_partkey", "ps_suppkey", "ps_availqty", "ps_supplycost")
    supplier = t("supplier", "s_suppkey", "s_nationkey")
    suppliers = supplier.merge(nations_named(t, "GERMANY"), left_on="s_nationkey", right_on="n_nationkey")
    joined = partsupp.merge(suppliers, left_on="ps_suppkey", right_on="s_suppkey")
    joined = joined.assign(value=joined["ps_supplycost"] * joined["ps_availqty"])
    grand = sums(joined, [], total="value").materialize().to_arrow().column("total")[0].as_py()
    grouped = sums(joined, ["ps_partkey"], value="value")
    grouped = grouped[grouped["value"] > grand * D("0.0001")]
    return by_decimal(grouped, "value", False)


def q12(t):
    orders = t("orders", "o_orderkey", "o_orderpriority")
    li = t("lineitem", "l_orderkey", "l_shipmode", "l_commitdate", "l_receiptdate", "l_shipdate")
    li = li[
        li["l_shipmode"].isin(["MAIL", "SHIP"])
        & (li["l_commitdate"] < li["l_receiptdate"])
        & (li["l_shipdate"] < li["l_commitdate"])
        & (li["l_receiptdate"] >= day("1994-01-01"))
        & (li["l_receiptdate"] < day("1995-01-01"))
    ]
    joined = li.merge(orders, left_on="l_orderkey", right_on="o_orderkey")
    urgent = joined["o_orderpriority"].isin(["1-URGENT", "2-HIGH"])
    joined = joined.assign(high_line_count=urgent.astype("int64"), low_line_count=(~urgent).astype("int64"))
    out = counts(joined, ["l_shipmode"], high_line_count=("high_line_count", "sum"), low_line_count=("low_line_count", "sum"))
    # DuckDB sums an integer as HUGEINT; the frame's sum of an int64 column is int64 (BIGINT), the one
    # declared-type departure `frame_departures_of` sets aside, with the values still compared exactly.
    return out.sort_values("l_shipmode")


def q13(t):
    customer = t("customer", "c_custkey")
    orders = t("orders", "o_orderkey", "o_custkey", "o_comment")
    orders = orders[~orders["o_comment"].str.contains("special.*requests")]
    per_customer = counts(orders, ["o_custkey"], c_count=("o_orderkey", "size"))
    joined = customer.merge(per_customer, left_on="c_custkey", right_on="o_custkey", how="left")
    joined = joined.fillna({"c_count": 0}).astype({"c_count": "int64"})
    out = counts(joined, ["c_count"], custdist=("c_custkey", "size"))
    return out.sort_values(["custdist", "c_count"], ascending=[False, False])


def q14(t):
    li = t("lineitem", "l_partkey", "l_extendedprice", "l_discount", "l_shipdate")
    part = t("part", "p_partkey", "p_type")
    li = li[(li["l_shipdate"] >= day("1995-09-01")) & (li["l_shipdate"] < day("1995-10-01"))]
    joined = li.merge(part, left_on="l_partkey", right_on="p_partkey")
    joined = joined.assign(revenue=revenue_of(joined))
    total = sums(joined, [], total="revenue")
    promo = sums(joined[joined["p_type"].str.startswith("PROMO")], [], promo="revenue")
    both = total.merge(promo, on="whole")
    both = both.assign(promo_revenue=100.0 * both["promo"].astype("float64") / both["total"].astype("float64"))
    return both[["promo_revenue"]]


def q15(t):
    li = t("lineitem", "l_suppkey", "l_extendedprice", "l_discount", "l_shipdate")
    supplier = t("supplier", "s_suppkey", "s_name", "s_address", "s_phone")
    li = li[(li["l_shipdate"] >= day("1996-01-01")) & (li["l_shipdate"] < day("1996-04-01"))]
    li = li.assign(revenue=revenue_of(li))
    revenue0 = sums(li, ["l_suppkey"], total_revenue="revenue").assign(whole=0)
    best = revenue0.groupby("whole").agg(best_revenue=("total_revenue", "max"))
    top = revenue0.merge(best, on="whole")
    top = top[top["total_revenue"].astype("float64") == top["best_revenue"].astype("float64")]
    joined = supplier.merge(top, left_on="s_suppkey", right_on="l_suppkey")
    return joined[["s_suppkey", "s_name", "s_address", "s_phone", "total_revenue"]].sort_values("s_suppkey")


def q16(t):
    partsupp = t("partsupp", "ps_partkey", "ps_suppkey")
    part = t("part", "p_partkey", "p_brand", "p_type", "p_size")
    supplier = t("supplier", "s_suppkey", "s_comment")
    complaints = supplier[supplier["s_comment"].str.contains("Customer.*Complaints")]
    part = part[
        (part["p_brand"] != "Brand#45")
        & ~part["p_type"].str.startswith("MEDIUM POLISHED")
        & part["p_size"].isin([49, 14, 23, 45, 19, 3, 36, 9])
    ]
    partsupp = partsupp[~partsupp["ps_suppkey"].isin(complaints["s_suppkey"])]
    joined = partsupp.merge(part, left_on="ps_partkey", right_on="p_partkey")
    out = counts(joined, ["p_brand", "p_type", "p_size"], supplier_cnt=("ps_suppkey", "nunique"))
    return out.sort_values(["supplier_cnt", "p_brand", "p_type", "p_size"], ascending=[False, True, True, True])


def q17(t):
    li = t("lineitem", "l_partkey", "l_quantity", "l_extendedprice")
    part = t("part", "p_partkey", "p_brand", "p_container")
    part = part[(part["p_brand"] == "Brand#23") & (part["p_container"] == "MED BOX")]
    joined = li.merge(part[["p_partkey"]], left_on="l_partkey", right_on="p_partkey")
    joined = joined.assign(quantity=joined["l_quantity"].astype("float64"))
    joined = joined.assign(average=joined.groupby("l_partkey")["quantity"].transform("mean"))
    small = joined[joined["quantity"] < 0.2 * joined["average"]]
    total = sums(small, [], total="l_extendedprice")
    return total.assign(avg_yearly=total["total"].astype("float64") / 7.0)[["avg_yearly"]]


def q18(t):
    customer = t("customer", "c_custkey", "c_name")
    orders = t("orders", "o_orderkey", "o_custkey", "o_orderdate", "o_totalprice")
    li = t("lineitem", "l_orderkey", "l_quantity")
    quantity = sums(li, ["l_orderkey"], total_quantity="l_quantity")
    big = quantity[quantity["total_quantity"] > 300]
    orders = orders.merge(big, left_on="o_orderkey", right_on="l_orderkey")
    joined = orders.merge(customer, left_on="o_custkey", right_on="c_custkey")
    joined = by_decimal(joined, "o_totalprice", False, ["o_orderdate"], [True]).head(100)
    out = joined[["c_name", "c_custkey", "o_orderkey", "o_orderdate", "o_totalprice", "total_quantity"]]
    return out.rename(columns={"total_quantity": "sum(l_quantity)"})


def q19(t):
    li = t("lineitem", "l_partkey", "l_quantity", "l_extendedprice", "l_discount", "l_shipmode", "l_shipinstruct")
    part = t("part", "p_partkey", "p_brand", "p_container", "p_size")
    li = li[li["l_shipmode"].isin(["AIR", "AIR REG"]) & (li["l_shipinstruct"] == "DELIVER IN PERSON")]
    joined = li.merge(part, left_on="l_partkey", right_on="p_partkey")

    def group(brand, containers, low, high, size):
        return (
            (joined["p_brand"] == brand)
            & joined["p_container"].isin(containers)
            & joined["l_quantity"].between(low, high)
            & joined["p_size"].between(1, size)
        )

    chosen = joined[
        group("Brand#12", ["SM CASE", "SM BOX", "SM PACK", "SM PKG"], 1, 11, 5)
        | group("Brand#23", ["MED BAG", "MED BOX", "MED PKG", "MED PACK"], 10, 20, 10)
        | group("Brand#34", ["LG CASE", "LG BOX", "LG PACK", "LG PKG"], 20, 30, 15)
    ]
    chosen = chosen.assign(volume=revenue_of(chosen))
    return sums(chosen, [], revenue="volume")[["revenue"]]


def q20(t):
    supplier = t("supplier", "s_suppkey", "s_name", "s_address", "s_nationkey")
    partsupp = t("partsupp", "ps_partkey", "ps_suppkey", "ps_availqty")
    part = t("part", "p_partkey", "p_name")
    li = t("lineitem", "l_partkey", "l_suppkey", "l_quantity", "l_shipdate")
    forest = part[part["p_name"].str.startswith("forest")]
    li = li[(li["l_shipdate"] >= day("1994-01-01")) & (li["l_shipdate"] < day("1995-01-01"))]
    shipped = sums(li, ["l_partkey", "l_suppkey"], shipped_quantity="l_quantity")
    partsupp = partsupp[partsupp["ps_partkey"].isin(forest["p_partkey"])]
    joined = partsupp.merge(shipped, left_on=["ps_partkey", "ps_suppkey"], right_on=["l_partkey", "l_suppkey"])
    # availqty > 0.5 * shipped, written without a fractional literal.
    joined = joined[joined["ps_availqty"] * 2 > joined["shipped_quantity"]]
    supplier = supplier[supplier["s_suppkey"].isin(joined["ps_suppkey"])]
    supplier = supplier.merge(nations_named(t, "CANADA"), left_on="s_nationkey", right_on="n_nationkey")
    return supplier[["s_name", "s_address"]].sort_values("s_name")


def q21(t):
    supplier = t("supplier", "s_suppkey", "s_name", "s_nationkey")
    li = t("lineitem", "l_orderkey", "l_suppkey", "l_receiptdate", "l_commitdate")
    orders = t("orders", "o_orderkey", "o_orderstatus")
    late = li[li["l_receiptdate"] > li["l_commitdate"]]
    suppliers_of_order = counts(li, ["l_orderkey"], n_suppliers=("l_suppkey", "nunique"))
    late_suppliers_of_order = counts(late, ["l_orderkey"], n_late=("l_suppkey", "nunique"))
    orders = orders[orders["o_orderstatus"] == "F"]
    supplier = supplier.merge(nations_named(t, "SAUDI ARABIA"), left_on="s_nationkey", right_on="n_nationkey")
    joined = late.merge(orders[["o_orderkey"]], left_on="l_orderkey", right_on="o_orderkey")
    joined = joined.merge(supplier[["s_suppkey", "s_name"]], left_on="l_suppkey", right_on="s_suppkey")
    joined = joined.merge(suppliers_of_order, on="l_orderkey").merge(late_suppliers_of_order, on="l_orderkey")
    # Another supplier has a line of the order, and no other supplier's line of it came late.
    joined = joined[(joined["n_suppliers"] > 1) & (joined["n_late"] == 1)]
    out = counts(joined, ["s_name"], numwait=("l_orderkey", "size"))
    return out.sort_values(["numwait", "s_name"], ascending=[False, True]).head(100)


def q22(t):
    customer = t("customer", "c_custkey", "c_phone", "c_acctbal")
    orders = t("orders", "o_custkey")
    customer = customer.assign(cntrycode=customer["c_phone"].str.slice(0, 2))
    customer = customer[customer["cntrycode"].isin(["13", "31", "23", "29", "30", "18", "17"])]
    positive = customer[customer["c_acctbal"] > 0].assign(whole=0)
    average = positive.groupby("whole").agg(average=("c_acctbal", "mean"))
    customer = customer.assign(whole=0).merge(average, on="whole")
    customer = customer[customer["c_acctbal"].astype("float64") > customer["average"]]
    customer = customer[~customer["c_custkey"].isin(orders["o_custkey"])]
    out = counts(customer, ["cntrycode"], numcust=("c_custkey", "size")).merge(
        sums(customer, ["cntrycode"], totacctbal="c_acctbal"), on="cntrycode"
    )
    return out.sort_values("cntrycode")


PROGRAMS = {"q{}".format(n): globals()["q{}".format(n)] for n in range(1, 23)}


def parse(argv):
    opts = {"host-lib": []}
    for i in range(0, len(argv), 2):
        flag = argv[i]
        if (flag not in _VALUED and flag != "--host-lib") or i + 1 >= len(argv):
            raise SystemExit("test_tpch_installed: bad flag {}".format(flag))
        if flag == "--host-lib":
            opts["host-lib"].append(argv[i + 1])
        else:
            opts[flag[2:]] = argv[i + 1]
    for flag in _VALUED:
        if flag[2:] not in opts:
            raise SystemExit("test_tpch_installed: {} is required".format(flag))
    return opts


def load_compare(path):
    spec = importlib.util.spec_from_file_location("tpch_compare", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def suite_digest(texts):
    """The SHA-256 of one line per query, `tpch/<id> <sha256 of the text>`, as
    src/bench_corpus names a suite's hash."""
    lines = "".join("tpch/{} {}\n".format(q, hashlib.sha256(texts[q].encode("utf-8")).hexdigest()) for q in QUERIES)
    return hashlib.sha256(lines.encode("utf-8")).hexdigest()


def recorded_suite_digest(answers_path):
    with open(answers_path, encoding="utf-8") as f:
        for line in f:
            if line.startswith("# suite tpch sha256 "):
                return line.split()[-1]
    raise AssertionError("{} names no suite digest".format(answers_path))


def token_of(message):
    """The refusal token of a KomiraError message: its `<step>` (the text before
    the first colon), or the whole message when it has none."""
    head, sep, _ = message.partition(":")
    return head.strip() if sep and head.strip() and " " not in head.strip() else message.strip()


# The one declared type a frame answers differently from DuckDB's text: the sum
# of an integer column is BIGINT (int64, as pandas sums it), where DuckDB sums
# into HUGEINT. The values are still compared exactly, so only the type line of
# such a column is set aside, and the query's detail names it.
_FRAME_SUM_TYPE = ("BIGINT", "HUGEINT")


def frame_departures_of(reasons):
    """(the other reasons, the departures named) of a comparison's reasons: a
    declared-type reason `BIGINT against HUGEINT` is the frame's integer sum and
    becomes a departure; every other reason stays."""
    kept, named = [], []
    for reason in reasons:
        head, sep, tail = reason.partition(" declared type differs: ")
        if sep and head.startswith("column ") and tail == "{} against {}".format(*_FRAME_SUM_TYPE):
            named.append("{} is the frame's integer sum, BIGINT for DuckDB's HUGEINT".format(head))
        else:
            kept.append(reason)
    return kept, named


def run_query(tables, cmp, answer, program):
    """(`PASS` or a failure, detail) for one query's program."""
    import komira

    try:
        table = program(tables).materialize().to_arrow()
    except komira.KomiraError as e:
        return "REFUSED", "{} ({})".format(token_of(str(e)), str(e).replace("\n", " "))
    except Exception as e:  # reading the answer failed: named, and the other queries still run
        return "ERROR", "{}: {}".format(type(e).__name__, str(e).replace("\n", " "))
    try:
        result = cmp.result_of_table(table)
    except cmp.Refused as e:
        return "REFUSED", str(e)
    try:
        reasons, _departures = cmp.compare(cmp.signature_of(result), answer.signature)
        reasons, frame_departures = frame_departures_of(reasons)
        if reasons:
            return "DIVERGENT", reasons[0]
        bad = cmp.check_order(result, answer.order)
    except ValueError as e:
        return "ERROR", "ValueError: {}".format(e)
    if bad:
        return "ORDER", bad
    if frame_departures:
        return "PASS", "departure: " + "; ".join(frame_departures)
    return "PASS", ""


def main(argv):
    opts = parse(argv)
    # The C++ runtime of the interpreter's host, which the action passes as
    # --host-lib; the environment has no library path.
    for lib in opts["host-lib"]:
        ctypes.CDLL(lib, mode=ctypes.RTLD_GLOBAL)
    site = os.path.realpath(opts["site"])
    import komira

    assert os.path.realpath(os.path.dirname(os.path.dirname(komira.__file__))) == site, "komira is imported from {}, not from {}".format(komira.__file__, site)
    cmp = load_compare(opts["compare"])
    answers = cmp.parse_answers(opts["answers"])
    assert sorted(answers) == sorted("tpch/" + q for q in QUERIES), "the answers hold {}, not tpch/q1 .. tpch/q22".format(sorted(answers))

    texts = {}
    for q in QUERIES:
        with open(os.path.join(opts["queries"], q + ".sql"), "rb") as f:
            texts[q] = f.read().decode("utf-8")
    recorded = recorded_suite_digest(opts["answers"])
    assert suite_digest(texts) == recorded, "the query texts hash to {}, the answers were recorded for {}".format(suite_digest(texts), recorded)

    rows = []
    for table in TABLES:
        path = os.path.join(opts["data"], "tpch", "sf1", table + ".parquet")
        assert os.path.isfile(path), "the staged TPC-H file {} is missing".format(path)
    with komira.Session() as session:
        tables = Tables(komira, session, opts["data"])
        for q in QUERIES:
            rows.append((q,) + run_query(tables, cmp, answers["tpch/" + q], PROGRAMS[q]))

    print("TPC-H sf1 through the installed wheel against DuckDB (derived from TPC-H; not comparable to published TPC-H results)")
    print("query   result     detail")
    for q, verdict, detail in rows:
        print("{:<7} {:<10} {}".format(q, verdict, detail))
    passed = sum(1 for r in rows if r[1] == "PASS")
    print("{} of {} pass".format(passed, len(rows)))
    failing = ["{} {}: {}".format(q, v, d) for q, v, d in rows if v != "PASS"]
    assert not failing, "{} of {} queries do not pass: {}".format(len(failing), len(rows), "; ".join(failing))


if __name__ == "__main__":
    main(sys.argv[1:])
