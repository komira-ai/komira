"""The corpus queries (src/bench_corpus) written for polars' lazy API.

`QUERIES` maps a corpus key (`tpch/q1` .. `tpch/q22`, `h2o/q1` .. `h2o/q10`,
`h2o/j1` .. `h2o/j5`) to a function of `Inputs` that returns a LazyFrame with
the columns, names and order of the SQL's answer, in the SQL's row order when
it has an ORDER BY and with its LIMIT. The worker collects it.

Each query scans the Parquet files when it is collected (`Inputs.scan`, only
the columns it needs), with every DECIMAL column cast to float64 at the scan.
Counts and sums of integers are Int64, as SQL's are; a sum over no rows is
NULL (`_or_null`).

The TPC-H queries are derived from TPC-H; not comparable to published TPC-H
results.
"""

from datetime import date

import polars as pl
import polars.selectors as cs


class Inputs:
    """The Parquet files of one `prepare`: {table name: path}."""

    def __init__(self, paths):
        self._paths = paths

    def scan(self, table, columns):
        """The `columns` of `table` as a LazyFrame: DECIMAL columns as
        Float64."""
        lazy = pl.scan_parquet(self._paths[table]).select(columns)
        return lazy.with_columns(cs.decimal().cast(pl.Float64))


def _or_null(value, over):
    """`value`, an aggregate, or NULL when `over` has no non-null value."""
    return pl.when(over.count() > 0).then(value)


def _revenue():
    return pl.col("l_extendedprice") * (1 - pl.col("l_discount"))


def _between_days(column, first, last_exclusive):
    return (pl.col(column) >= first) & (pl.col(column) < last_exclusive)


def _all_nations(t):
    return t.scan("nation", ["n_nationkey", "n_name"])


def _nation_named(t, *names):
    return _all_nations(t).filter(pl.col("n_name").is_in(names))


def _nations_of_region(t, region_name):
    nation = t.scan("nation", ["n_nationkey", "n_name", "n_regionkey"])
    region = t.scan("region", ["r_regionkey", "r_name"]).filter(pl.col("r_name") == region_name)
    return nation.join(region, left_on="n_regionkey", right_on="r_regionkey", how="semi").select(
        "n_nationkey", "n_name"
    )


def tpch_q1(t):
    li = t.scan(
        "lineitem",
        ["l_returnflag", "l_linestatus", "l_quantity", "l_extendedprice", "l_discount", "l_tax", "l_shipdate"],
    )
    return (
        li.filter(pl.col("l_shipdate") <= date(1998, 9, 2))
        .group_by("l_returnflag", "l_linestatus")
        .agg(
            sum_qty=pl.col("l_quantity").sum(),
            sum_base_price=pl.col("l_extendedprice").sum(),
            sum_disc_price=_revenue().sum(),
            sum_charge=(_revenue() * (1 + pl.col("l_tax"))).sum(),
            avg_qty=pl.col("l_quantity").mean(),
            avg_price=pl.col("l_extendedprice").mean(),
            avg_disc=pl.col("l_discount").mean(),
            count_order=pl.len().cast(pl.Int64),
        )
        .sort("l_returnflag", "l_linestatus")
    )


def tpch_q2(t):
    part = t.scan("part", ["p_partkey", "p_mfgr", "p_type", "p_size"])
    supplier = t.scan(
        "supplier", ["s_suppkey", "s_name", "s_address", "s_nationkey", "s_phone", "s_acctbal", "s_comment"]
    )
    partsupp = t.scan("partsupp", ["ps_partkey", "ps_suppkey", "ps_supplycost"])
    suppliers = supplier.join(_nations_of_region(t, "EUROPE"), left_on="s_nationkey", right_on="n_nationkey")
    offers = partsupp.join(suppliers, left_on="ps_suppkey", right_on="s_suppkey")
    cheapest = (
        offers.group_by("ps_partkey")
        .agg(min_cost=pl.col("ps_supplycost").min())
        .rename({"ps_partkey": "p_partkey"})
    )
    wanted = part.filter((pl.col("p_size") == 15) & pl.col("p_type").str.ends_with("BRASS"))
    return (
        wanted.join(offers, left_on="p_partkey", right_on="ps_partkey")
        .join(cheapest, on="p_partkey")
        .filter(pl.col("ps_supplycost") == pl.col("min_cost"))
        .sort("s_acctbal", "n_name", "s_name", "p_partkey", descending=[True, False, False, False])
        .head(100)
        .select("s_acctbal", "s_name", "n_name", "p_partkey", "p_mfgr", "s_address", "s_phone", "s_comment")
    )


def tpch_q3(t):
    customer = t.scan("customer", ["c_custkey", "c_mktsegment"]).filter(pl.col("c_mktsegment") == "BUILDING")
    orders = t.scan("orders", ["o_orderkey", "o_custkey", "o_orderdate", "o_shippriority"]).filter(
        pl.col("o_orderdate") < date(1995, 3, 15)
    )
    li = t.scan("lineitem", ["l_orderkey", "l_extendedprice", "l_discount", "l_shipdate"]).filter(
        pl.col("l_shipdate") > date(1995, 3, 15)
    )
    orders = orders.join(customer, left_on="o_custkey", right_on="c_custkey", how="semi")
    return (
        li.join(orders, left_on="l_orderkey", right_on="o_orderkey")
        .group_by("l_orderkey", "o_orderdate", "o_shippriority")
        .agg(revenue=_revenue().sum())
        .sort("revenue", "o_orderdate", descending=[True, False])
        .head(10)
        .select("l_orderkey", "revenue", "o_orderdate", "o_shippriority")
    )


def tpch_q4(t):
    orders = t.scan("orders", ["o_orderkey", "o_orderpriority", "o_orderdate"]).filter(
        _between_days("o_orderdate", date(1993, 7, 1), date(1993, 10, 1))
    )
    late = t.scan("lineitem", ["l_orderkey", "l_commitdate", "l_receiptdate"]).filter(
        pl.col("l_commitdate") < pl.col("l_receiptdate")
    )
    return (
        orders.join(late, left_on="o_orderkey", right_on="l_orderkey", how="semi")
        .group_by("o_orderpriority")
        .agg(order_count=pl.len().cast(pl.Int64))
        .sort("o_orderpriority")
    )


def tpch_q5(t):
    customer = t.scan("customer", ["c_custkey", "c_nationkey"])
    orders = t.scan("orders", ["o_orderkey", "o_custkey", "o_orderdate"]).filter(
        _between_days("o_orderdate", date(1994, 1, 1), date(1995, 1, 1))
    )
    li = t.scan("lineitem", ["l_orderkey", "l_suppkey", "l_extendedprice", "l_discount"])
    supplier = t.scan("supplier", ["s_suppkey", "s_nationkey"])
    return (
        li.join(orders, left_on="l_orderkey", right_on="o_orderkey")
        .join(customer, left_on="o_custkey", right_on="c_custkey")
        .join(supplier, left_on="l_suppkey", right_on="s_suppkey")
        .filter(pl.col("c_nationkey") == pl.col("s_nationkey"))
        .join(_nations_of_region(t, "ASIA"), left_on="s_nationkey", right_on="n_nationkey")
        .group_by("n_name")
        .agg(revenue=_revenue().sum())
        .sort("revenue", descending=True)
    )


def tpch_q6(t):
    li = t.scan("lineitem", ["l_shipdate", "l_discount", "l_quantity", "l_extendedprice"]).filter(
        _between_days("l_shipdate", date(1994, 1, 1), date(1995, 1, 1))
        & pl.col("l_discount").is_between(0.05, 0.07)
        & (pl.col("l_quantity") < 24)
    )
    value = pl.col("l_extendedprice") * pl.col("l_discount")
    return li.select(revenue=_or_null(value.sum(), value))


def tpch_q7(t):
    supplier = t.scan("supplier", ["s_suppkey", "s_nationkey"])
    li = t.scan("lineitem", ["l_orderkey", "l_suppkey", "l_extendedprice", "l_discount", "l_shipdate"]).filter(
        pl.col("l_shipdate").is_between(date(1995, 1, 1), date(1996, 12, 31))
    )
    orders = t.scan("orders", ["o_orderkey", "o_custkey"])
    customer = t.scan("customer", ["c_custkey", "c_nationkey"])
    nations = _nation_named(t, "FRANCE", "GERMANY")
    supplier = supplier.join(
        nations.rename({"n_nationkey": "s_nationkey", "n_name": "supp_nation"}), on="s_nationkey"
    )
    customer = customer.join(
        nations.rename({"n_nationkey": "c_nationkey", "n_name": "cust_nation"}), on="c_nationkey"
    )
    pair = (
        (pl.col("supp_nation") == "FRANCE") & (pl.col("cust_nation") == "GERMANY")
    ) | ((pl.col("supp_nation") == "GERMANY") & (pl.col("cust_nation") == "FRANCE"))
    return (
        li.join(supplier, left_on="l_suppkey", right_on="s_suppkey")
        .join(orders, left_on="l_orderkey", right_on="o_orderkey")
        .join(customer, left_on="o_custkey", right_on="c_custkey")
        .filter(pair)
        .with_columns(l_year=pl.col("l_shipdate").dt.year().cast(pl.Int64))
        .group_by("supp_nation", "cust_nation", "l_year")
        .agg(revenue=_revenue().sum())
        .sort("supp_nation", "cust_nation", "l_year")
    )


def tpch_q8(t):
    part = t.scan("part", ["p_partkey", "p_type"]).filter(pl.col("p_type") == "ECONOMY ANODIZED STEEL")
    supplier = t.scan("supplier", ["s_suppkey", "s_nationkey"])
    li = t.scan("lineitem", ["l_orderkey", "l_partkey", "l_suppkey", "l_extendedprice", "l_discount"])
    orders = t.scan("orders", ["o_orderkey", "o_custkey", "o_orderdate"]).filter(
        pl.col("o_orderdate").is_between(date(1995, 1, 1), date(1996, 12, 31))
    )
    customer = t.scan("customer", ["c_custkey", "c_nationkey"]).join(
        _nations_of_region(t, "AMERICA"), left_on="c_nationkey", right_on="n_nationkey", how="semi"
    )
    supplier_nation = _all_nations(t).rename({"n_nationkey": "s_nationkey", "n_name": "nation"})
    return (
        li.join(part, left_on="l_partkey", right_on="p_partkey", how="semi")
        .join(supplier, left_on="l_suppkey", right_on="s_suppkey")
        .join(orders, left_on="l_orderkey", right_on="o_orderkey")
        .join(customer, left_on="o_custkey", right_on="c_custkey", how="semi")
        .join(supplier_nation, on="s_nationkey")
        .with_columns(o_year=pl.col("o_orderdate").dt.year().cast(pl.Int64), volume=_revenue())
        .group_by("o_year")
        .agg(
            mkt_share=pl.when(pl.col("nation") == "BRAZIL").then(pl.col("volume")).otherwise(0.0).sum()
            / pl.col("volume").sum()
        )
        .sort("o_year")
    )


def tpch_q9(t):
    part = t.scan("part", ["p_partkey", "p_name"]).filter(pl.col("p_name").str.contains("green", literal=True))
    supplier = t.scan("supplier", ["s_suppkey", "s_nationkey"])
    li = t.scan(
        "lineitem", ["l_orderkey", "l_partkey", "l_suppkey", "l_quantity", "l_extendedprice", "l_discount"]
    )
    partsupp = t.scan("partsupp", ["ps_partkey", "ps_suppkey", "ps_supplycost"])
    orders = t.scan("orders", ["o_orderkey", "o_orderdate"])
    return (
        li.join(part, left_on="l_partkey", right_on="p_partkey", how="semi")
        .join(partsupp, left_on=["l_partkey", "l_suppkey"], right_on=["ps_partkey", "ps_suppkey"])
        .join(supplier, left_on="l_suppkey", right_on="s_suppkey")
        .join(orders, left_on="l_orderkey", right_on="o_orderkey")
        .join(_all_nations(t), left_on="s_nationkey", right_on="n_nationkey")
        .with_columns(
            nation=pl.col("n_name"),
            o_year=pl.col("o_orderdate").dt.year().cast(pl.Int64),
            amount=_revenue() - pl.col("ps_supplycost") * pl.col("l_quantity"),
        )
        .group_by("nation", "o_year")
        .agg(sum_profit=pl.col("amount").sum())
        .sort("nation", "o_year", descending=[False, True])
    )


def tpch_q10(t):
    customer = t.scan(
        "customer", ["c_custkey", "c_name", "c_acctbal", "c_address", "c_phone", "c_comment", "c_nationkey"]
    ).rename({"c_custkey": "o_custkey"})
    orders = t.scan("orders", ["o_orderkey", "o_custkey", "o_orderdate"]).filter(
        _between_days("o_orderdate", date(1993, 10, 1), date(1994, 1, 1))
    )
    li = t.scan("lineitem", ["l_orderkey", "l_extendedprice", "l_discount", "l_returnflag"]).filter(
        pl.col("l_returnflag") == "R"
    )
    return (
        li.join(orders, left_on="l_orderkey", right_on="o_orderkey")
        .join(customer, on="o_custkey")
        .join(_all_nations(t), left_on="c_nationkey", right_on="n_nationkey")
        .group_by("o_custkey", "c_name", "c_acctbal", "c_phone", "n_name", "c_address", "c_comment")
        .agg(revenue=_revenue().sum())
        .sort("revenue", descending=True)
        .head(20)
        .select(
            pl.col("o_custkey").alias("c_custkey"),
            "c_name",
            "revenue",
            "c_acctbal",
            "n_name",
            "c_address",
            "c_phone",
            "c_comment",
        )
    )


def tpch_q11(t):
    partsupp = t.scan("partsupp", ["ps_partkey", "ps_suppkey", "ps_availqty", "ps_supplycost"])
    supplier = t.scan("supplier", ["s_suppkey", "s_nationkey"]).join(
        _nation_named(t, "GERMANY"), left_on="s_nationkey", right_on="n_nationkey", how="semi"
    )
    return (
        partsupp.join(supplier, left_on="ps_suppkey", right_on="s_suppkey", how="semi")
        .group_by("ps_partkey")
        .agg(value=(pl.col("ps_supplycost") * pl.col("ps_availqty")).sum())
        .filter(pl.col("value") > pl.col("value").sum() * 0.0001)
        .sort("value", descending=True)
    )


def tpch_q12(t):
    orders = t.scan("orders", ["o_orderkey", "o_orderpriority"])
    li = t.scan("lineitem", ["l_orderkey", "l_shipmode", "l_commitdate", "l_receiptdate", "l_shipdate"]).filter(
        pl.col("l_shipmode").is_in(["MAIL", "SHIP"])
        & (pl.col("l_commitdate") < pl.col("l_receiptdate"))
        & (pl.col("l_shipdate") < pl.col("l_commitdate"))
        & _between_days("l_receiptdate", date(1994, 1, 1), date(1995, 1, 1))
    )
    urgent = pl.col("o_orderpriority").is_in(["1-URGENT", "2-HIGH"])
    return (
        li.join(orders, left_on="l_orderkey", right_on="o_orderkey")
        .group_by("l_shipmode")
        .agg(
            high_line_count=urgent.sum().cast(pl.Int64),
            low_line_count=(~urgent).sum().cast(pl.Int64),
        )
        .sort("l_shipmode")
    )


def tpch_q13(t):
    customer = t.scan("customer", ["c_custkey"])
    orders = t.scan("orders", ["o_orderkey", "o_custkey", "o_comment"]).filter(
        ~pl.col("o_comment").str.contains("special.*requests")
    )
    per_customer = orders.group_by("o_custkey").agg(c_count=pl.len())
    return (
        customer.join(per_customer, left_on="c_custkey", right_on="o_custkey", how="left")
        .with_columns(c_count=pl.col("c_count").fill_null(0).cast(pl.Int64))
        .group_by("c_count")
        .agg(custdist=pl.len().cast(pl.Int64))
        .sort("custdist", "c_count", descending=[True, True])
    )


def tpch_q14(t):
    li = t.scan("lineitem", ["l_partkey", "l_extendedprice", "l_discount", "l_shipdate"]).filter(
        _between_days("l_shipdate", date(1995, 9, 1), date(1995, 10, 1))
    )
    part = t.scan("part", ["p_partkey", "p_type"])
    promo = pl.when(pl.col("p_type").str.starts_with("PROMO")).then(_revenue()).otherwise(0.0)
    return li.join(part, left_on="l_partkey", right_on="p_partkey").select(
        promo_revenue=_or_null(100.00 * promo.sum() / _revenue().sum(), _revenue())
    )


def tpch_q15(t):
    supplier = t.scan("supplier", ["s_suppkey", "s_name", "s_address", "s_phone"])
    revenue0 = (
        t.scan("lineitem", ["l_suppkey", "l_extendedprice", "l_discount", "l_shipdate"])
        .filter(_between_days("l_shipdate", date(1996, 1, 1), date(1996, 4, 1)))
        .group_by("l_suppkey")
        .agg(total_revenue=_revenue().sum())
    )
    top = revenue0.filter(pl.col("total_revenue") == pl.col("total_revenue").max())
    return (
        supplier.join(top, left_on="s_suppkey", right_on="l_suppkey")
        .select("s_suppkey", "s_name", "s_address", "s_phone", "total_revenue")
        .sort("s_suppkey")
    )


def tpch_q16(t):
    partsupp = t.scan("partsupp", ["ps_partkey", "ps_suppkey"])
    part = t.scan("part", ["p_partkey", "p_brand", "p_type", "p_size"]).filter(
        (pl.col("p_brand") != "Brand#45")
        & ~pl.col("p_type").str.starts_with("MEDIUM POLISHED")
        & pl.col("p_size").is_in([49, 14, 23, 45, 19, 3, 36, 9])
    )
    complaints = (
        t.scan("supplier", ["s_suppkey", "s_comment"])
        .filter(pl.col("s_comment").str.contains("Customer.*Complaints"))
        .select("s_suppkey")
    )
    return (
        partsupp.join(complaints, left_on="ps_suppkey", right_on="s_suppkey", how="anti")
        .join(part, left_on="ps_partkey", right_on="p_partkey")
        .group_by("p_brand", "p_type", "p_size")
        .agg(supplier_cnt=pl.col("ps_suppkey").n_unique().cast(pl.Int64))
        .sort("supplier_cnt", "p_brand", "p_type", "p_size", descending=[True, False, False, False])
    )


def tpch_q17(t):
    li = t.scan("lineitem", ["l_partkey", "l_quantity", "l_extendedprice"])
    part = t.scan("part", ["p_partkey", "p_brand", "p_container"]).filter(
        (pl.col("p_brand") == "Brand#23") & (pl.col("p_container") == "MED BOX")
    )
    price = pl.col("l_extendedprice")
    return (
        li.join(part, left_on="l_partkey", right_on="p_partkey", how="semi")
        .filter(pl.col("l_quantity") < 0.2 * pl.col("l_quantity").mean().over("l_partkey"))
        .select(avg_yearly=_or_null(price.sum() / 7.0, price))
    )


def tpch_q18(t):
    customer = t.scan("customer", ["c_custkey", "c_name"])
    orders = t.scan("orders", ["o_orderkey", "o_custkey", "o_orderdate", "o_totalprice"])
    big = (
        t.scan("lineitem", ["l_orderkey", "l_quantity"])
        .group_by("l_orderkey")
        .agg(total_quantity=pl.col("l_quantity").sum())
        .filter(pl.col("total_quantity") > 300)
    )
    return (
        orders.join(big, left_on="o_orderkey", right_on="l_orderkey")
        .join(customer, left_on="o_custkey", right_on="c_custkey")
        .sort("o_totalprice", "o_orderdate", descending=[True, False])
        .head(100)
        .select(
            "c_name",
            pl.col("o_custkey").alias("c_custkey"),
            "o_orderkey",
            "o_orderdate",
            "o_totalprice",
            pl.col("total_quantity").alias("sum(l_quantity)"),
        )
    )


def tpch_q19(t):
    li = t.scan(
        "lineitem",
        ["l_partkey", "l_quantity", "l_extendedprice", "l_discount", "l_shipmode", "l_shipinstruct"],
    ).filter(pl.col("l_shipmode").is_in(["AIR", "AIR REG"]) & (pl.col("l_shipinstruct") == "DELIVER IN PERSON"))
    part = t.scan("part", ["p_partkey", "p_brand", "p_container", "p_size"])
    first = (
        (pl.col("p_brand") == "Brand#12")
        & pl.col("p_container").is_in(["SM CASE", "SM BOX", "SM PACK", "SM PKG"])
        & pl.col("l_quantity").is_between(1, 11)
        & pl.col("p_size").is_between(1, 5)
    )
    second = (
        (pl.col("p_brand") == "Brand#23")
        & pl.col("p_container").is_in(["MED BAG", "MED BOX", "MED PKG", "MED PACK"])
        & pl.col("l_quantity").is_between(10, 20)
        & pl.col("p_size").is_between(1, 10)
    )
    third = (
        (pl.col("p_brand") == "Brand#34")
        & pl.col("p_container").is_in(["LG CASE", "LG BOX", "LG PACK", "LG PKG"])
        & pl.col("l_quantity").is_between(20, 30)
        & pl.col("p_size").is_between(1, 15)
    )
    return (
        li.join(part, left_on="l_partkey", right_on="p_partkey")
        .filter(first | second | third)
        .select(revenue=_or_null(_revenue().sum(), _revenue()))
    )


def tpch_q20(t):
    supplier = t.scan("supplier", ["s_suppkey", "s_name", "s_address", "s_nationkey"])
    partsupp = t.scan("partsupp", ["ps_partkey", "ps_suppkey", "ps_availqty"])
    forest = t.scan("part", ["p_partkey", "p_name"]).filter(pl.col("p_name").str.starts_with("forest"))
    shipped = (
        t.scan("lineitem", ["l_partkey", "l_suppkey", "l_quantity", "l_shipdate"])
        .filter(_between_days("l_shipdate", date(1994, 1, 1), date(1995, 1, 1)))
        .group_by("l_partkey", "l_suppkey")
        .agg(shipped_quantity=pl.col("l_quantity").sum())
    )
    enough = (
        partsupp.join(forest, left_on="ps_partkey", right_on="p_partkey", how="semi")
        .join(shipped, left_on=["ps_partkey", "ps_suppkey"], right_on=["l_partkey", "l_suppkey"])
        .filter(pl.col("ps_availqty") > 0.5 * pl.col("shipped_quantity"))
        .select("ps_suppkey")
    )
    return (
        supplier.join(enough, left_on="s_suppkey", right_on="ps_suppkey", how="semi")
        .join(_nation_named(t, "CANADA"), left_on="s_nationkey", right_on="n_nationkey", how="semi")
        .select("s_name", "s_address")
        .sort("s_name")
    )


def tpch_q21(t):
    supplier = t.scan("supplier", ["s_suppkey", "s_name", "s_nationkey"]).join(
        _nation_named(t, "SAUDI ARABIA"), left_on="s_nationkey", right_on="n_nationkey", how="semi"
    )
    li = t.scan("lineitem", ["l_orderkey", "l_suppkey", "l_receiptdate", "l_commitdate"])
    orders = t.scan("orders", ["o_orderkey", "o_orderstatus"]).filter(pl.col("o_orderstatus") == "F")
    late = li.filter(pl.col("l_receiptdate") > pl.col("l_commitdate"))
    suppliers_of_order = li.group_by("l_orderkey").agg(order_suppliers=pl.col("l_suppkey").n_unique())
    late_suppliers_of_order = late.group_by("l_orderkey").agg(late_suppliers=pl.col("l_suppkey").n_unique())
    # Another supplier has a line of the order, and no other supplier's line
    # of it came late.
    return (
        late.join(orders, left_on="l_orderkey", right_on="o_orderkey", how="semi")
        .join(supplier.select("s_suppkey", "s_name"), left_on="l_suppkey", right_on="s_suppkey")
        .join(suppliers_of_order, on="l_orderkey")
        .join(late_suppliers_of_order, on="l_orderkey")
        .filter((pl.col("order_suppliers") > 1) & (pl.col("late_suppliers") == 1))
        .group_by("s_name")
        .agg(numwait=pl.len().cast(pl.Int64))
        .sort("numwait", "s_name", descending=[True, False])
        .head(100)
    )


def tpch_q22(t):
    customer = t.scan("customer", ["c_custkey", "c_phone", "c_acctbal"])
    orders = t.scan("orders", ["o_custkey"])
    codes = ["13", "31", "23", "29", "30", "18", "17"]
    balance = pl.col("c_acctbal")
    return (
        customer.with_columns(cntrycode=pl.col("c_phone").str.slice(0, 2))
        .filter(pl.col("cntrycode").is_in(codes))
        .filter(balance > balance.filter(balance > 0.00).mean())
        .join(orders, left_on="c_custkey", right_on="o_custkey", how="anti")
        .group_by("cntrycode")
        .agg(numcust=pl.len().cast(pl.Int64), totacctbal=balance.sum())
        .sort("cntrycode")
    )


def h2o_q1(t):
    return t.scan("x", ["id1", "v1"]).group_by("id1").agg(pl.col("v1").cast(pl.Int64).sum())


def h2o_q2(t):
    return t.scan("x", ["id1", "id2", "v1"]).group_by("id1", "id2").agg(pl.col("v1").cast(pl.Int64).sum())


def h2o_q3(t):
    return (
        t.scan("x", ["id3", "v1", "v3"])
        .group_by("id3")
        .agg(pl.col("v1").cast(pl.Int64).sum(), pl.col("v3").mean())
    )


def h2o_q4(t):
    return (
        t.scan("x", ["id4", "v1", "v2", "v3"])
        .group_by("id4")
        .agg(pl.col("v1").mean(), pl.col("v2").mean(), pl.col("v3").mean())
    )


def h2o_q5(t):
    return (
        t.scan("x", ["id6", "v1", "v2", "v3"])
        .group_by("id6")
        .agg(pl.col("v1").cast(pl.Int64).sum(), pl.col("v2").cast(pl.Int64).sum(), pl.col("v3").sum())
    )


def h2o_q6(t):
    return (
        t.scan("x", ["id4", "id5", "v3"])
        .group_by("id4", "id5")
        .agg(median_v3=pl.col("v3").median(), sd_v3=pl.col("v3").std())
    )


def h2o_q7(t):
    return (
        t.scan("x", ["id3", "v1", "v2"])
        .group_by("id3")
        .agg(range_v1_v2=pl.col("v1").max() - pl.col("v2").min())
    )


def h2o_q8(t):
    return (
        t.scan("x", ["id6", "v3"])
        .filter(pl.col("v3").is_not_null())
        .group_by("id6")
        .agg(largest2_v3=pl.col("v3").top_k(2))
        .explode("largest2_v3")
    )


def h2o_q9(t):
    return (
        t.scan("x", ["id2", "id4", "v1", "v2"])
        .group_by("id2", "id4")
        .agg(r2=pl.corr("v1", "v2").pow(2))
    )


def h2o_q10(t):
    return (
        t.scan("x", ["id1", "id2", "id3", "id4", "id5", "id6", "v3"])
        .group_by("id1", "id2", "id3", "id4", "id5", "id6")
        .agg(v3=pl.col("v3").sum(), count=pl.len().cast(pl.Int64))
    )


_X = ["id1", "id2", "id3", "id4", "id5", "id6", "v1"]


def h2o_j1(t):
    small = t.scan("small", ["id1", "id4", "v2"]).rename({"id4": "small_id4"})
    return t.scan("x", _X).join(small, on="id1")


def h2o_j2(t):
    medium = (
        t.scan("medium", ["id1", "id2", "id4", "id5", "v2"])
        .rename({"id1": "medium_id1", "id4": "medium_id4", "id5": "medium_id5"})
        .select("id2", "medium_id1", "medium_id4", "medium_id5", "v2")
    )
    return t.scan("x", _X).join(medium, on="id2")


def h2o_j3(t):
    medium = (
        t.scan("medium", ["id1", "id2", "id4", "id5", "v2"])
        .rename({"id1": "medium_id1", "id4": "medium_id4", "id5": "medium_id5"})
        .select("id2", "medium_id1", "medium_id4", "medium_id5", "v2")
    )
    return t.scan("x", _X).join(medium, on="id2", how="left")


def h2o_j4(t):
    medium = (
        t.scan("medium", ["id1", "id2", "id4", "id5", "v2"])
        .rename({"id1": "medium_id1", "id2": "medium_id2", "id4": "medium_id4"})
        .select("id5", "medium_id1", "medium_id2", "medium_id4", "v2")
    )
    return t.scan("x", _X).join(medium, on="id5")


def h2o_j5(t):
    big = (
        t.scan("big", ["id1", "id2", "id3", "id4", "id5", "id6", "v2"])
        .rename({"id1": "big_id1", "id2": "big_id2", "id4": "big_id4", "id5": "big_id5", "id6": "big_id6"})
        .select("id3", "big_id1", "big_id2", "big_id4", "big_id5", "big_id6", "v2")
    )
    return t.scan("x", _X).join(big, on="id3")


QUERIES = {
    "tpch/q{}".format(n): globals()["tpch_q{}".format(n)] for n in range(1, 23)
} | {
    "h2o/q{}".format(n): globals()["h2o_q{}".format(n)] for n in range(1, 11)
} | {
    "h2o/j{}".format(n): globals()["h2o_j{}".format(n)] for n in range(1, 6)
}
