"""The corpus queries (src/bench_corpus) written for komira's polars-shaped
lazy frame (komira.pl), the same programs as queries_polars.py.

`QUERIES` maps a corpus key (`tpch/q1` .. `tpch/q22`, `h2o/q1` .. `h2o/q10`,
`h2o/j1` .. `h2o/j5`) to a function of a scan that returns the LazyFrame
with the columns, names and order of columns of the SQL's answer, in the
SQL's row order when it has an ORDER BY and with its LIMIT. The worker
collects it. The frame has polars' names, so most bodies are the polars
ones; where komira.pl has no verb the program says the same with the
operators it has: a year is integer arithmetic on the day count, the first
two characters of a phone number are a chain of `starts_with`, the largest
two of a group are the first two rows of a window, and a correlation is
its sums.

`parquet_scan` is the scan every program starts from: a LazyFrame over the
named columns of a Parquet file read when the frame is collected, a DECIMAL
column cast to float64, some columns under another name.

The TPC-H queries are derived from TPC-H; not comparable to published TPC-H
results. Their parameters are those of the validation run, as in tpch.mojo.
"""

from datetime import date

import komira.pl as kpl

# The DECIMAL columns of the TPC-H tables (src/bench_corpus/datasets.mojo);
# every column name is unique across the tables.
DECIMAL_COLUMNS = frozenset(
    [
        "c_acctbal",
        "l_discount",
        "l_extendedprice",
        "l_quantity",
        "l_tax",
        "o_totalprice",
        "p_retailprice",
        "ps_supplycost",
        "s_acctbal",
    ]
)


def parquet_scan(session, paths):
    """`scan(table, columns, renames=None)`: a LazyFrame of the named
    `columns` of the Parquet file `paths[table]` on `session`, decimals as
    float64, each column under `renames[column]` when it has one."""

    def scan(table, columns, renames=None):
        if table not in paths:
            raise KeyError("the table {} is not registered".format(table))
        renames = renames or {}
        items = []
        for name in columns:
            read = kpl.col(name).cast("float64") if name in DECIMAL_COLUMNS else kpl.col(name)
            items.append(read.alias(renames[name]) if name in renames else read)
        return kpl.scan_parquet(paths[table], session=session).select(*items)

    return scan


def _sql_sum(e):
    """SQL's `sum`: NULL when no value is not NULL (the frame's own sum of
    nothing is 0)."""
    return kpl.when(e.count() > 0).then(e.sum()).otherwise(None)


def _net_price():
    return kpl.col("l_extendedprice") * (1 - kpl.col("l_discount"))


def _with_year(frame, day, name):
    """`frame` with the column `name`, the calendar year of the Date column
    `day`: the day count from 1970-01-01 read by the proleptic Gregorian
    calendar's era arithmetic, in steps so that no expression nests deeply."""
    col = kpl.col
    z = col(day).dt.epoch("d").cast("int64") + 719468
    return (
        frame.with_columns((z // 146097).alias("_era"), (z % 146097).alias("_doe"))
        .with_columns(
            ((col("_doe") - col("_doe") // 1460 + col("_doe") // 36524 - col("_doe") // 146096) // 365).alias("_yoe")
        )
        .with_columns(
            (col("_doe") - (365 * col("_yoe") + col("_yoe") // 4 - col("_yoe") // 100)).alias("_doy")
        )
        .with_columns(
            (
                col("_yoe") + col("_era") * 400 + kpl.when((5 * col("_doy") + 2) // 153 >= 10).then(1).otherwise(0)
            ).alias(name)
        )
        .drop("_era", "_doe", "_yoe", "_doy")
    )


def _days(column, first, last_exclusive):
    return (kpl.col(column) >= first) & (kpl.col(column) < last_exclusive)


def tpch_q1(scan):
    col = kpl.col
    return (
        scan(
            "lineitem",
            ["l_returnflag", "l_linestatus", "l_quantity", "l_extendedprice", "l_discount", "l_tax", "l_shipdate"],
        )
        .filter(col("l_shipdate") <= date(1998, 9, 2))
        .group_by("l_returnflag", "l_linestatus")
        .agg(
            col("l_quantity").sum().alias("sum_qty"),
            col("l_extendedprice").sum().alias("sum_base_price"),
            _net_price().sum().alias("sum_disc_price"),
            (_net_price() * (1 + col("l_tax"))).sum().alias("sum_charge"),
            col("l_quantity").mean().alias("avg_qty"),
            col("l_extendedprice").mean().alias("avg_price"),
            col("l_discount").mean().alias("avg_disc"),
            kpl.len().alias("count_order"),
        )
        .sort("l_returnflag", "l_linestatus")
    )


def tpch_q2(scan):
    col = kpl.col
    europe = scan("region", ["r_regionkey", "r_name"]).filter(col("r_name") == "EUROPE").select(
        col("r_regionkey").alias("n_regionkey")
    )
    nations = (
        scan("nation", ["n_nationkey", "n_name", "n_regionkey"])
        .join(europe, on="n_regionkey")
        .select(col("n_nationkey").alias("s_nationkey"), "n_name")
    )
    suppliers = scan(
        "supplier", ["s_suppkey", "s_name", "s_address", "s_nationkey", "s_phone", "s_acctbal", "s_comment"]
    ).join(nations, on="s_nationkey")
    offers = scan(
        "partsupp",
        ["ps_partkey", "ps_suppkey", "ps_supplycost"],
        {"ps_partkey": "p_partkey", "ps_suppkey": "s_suppkey"},
    ).join(suppliers, on="s_suppkey")
    cheapest = offers.group_by("p_partkey").agg(col("ps_supplycost").min().alias("min_supplycost"))
    return (
        scan("part", ["p_partkey", "p_mfgr", "p_size", "p_type"])
        .filter((col("p_size") == 15) & col("p_type").str.ends_with("BRASS"))
        .join(offers, on="p_partkey")
        .join(cheapest, on="p_partkey")
        .filter(col("ps_supplycost") == col("min_supplycost"))
        .select("s_acctbal", "s_name", "n_name", "p_partkey", "p_mfgr", "s_address", "s_phone", "s_comment")
        .sort("s_acctbal", "n_name", "s_name", "p_partkey", descending=[True, False, False, False])
        .head(100)
    )


def tpch_q3(scan):
    col = kpl.col
    customers = scan("customer", ["c_custkey", "c_mktsegment"]).filter(col("c_mktsegment") == "BUILDING").select(
        col("c_custkey").alias("o_custkey")
    )
    orders = (
        scan(
            "orders",
            ["o_orderkey", "o_custkey", "o_orderdate", "o_shippriority"],
            {"o_orderkey": "l_orderkey"},
        )
        .filter(col("o_orderdate") < date(1995, 3, 15))
        .join(customers, on="o_custkey")
    )
    return (
        scan("lineitem", ["l_orderkey", "l_extendedprice", "l_discount", "l_shipdate"])
        .filter(col("l_shipdate") > date(1995, 3, 15))
        .join(orders, on="l_orderkey")
        .group_by("l_orderkey", "o_orderdate", "o_shippriority")
        .agg(_net_price().sum().alias("revenue"))
        .select("l_orderkey", "revenue", "o_orderdate", "o_shippriority")
        .sort("revenue", "o_orderdate", descending=[True, False])
        .head(10)
    )


def tpch_q4(scan):
    col = kpl.col
    late = (
        scan("lineitem", ["l_orderkey", "l_commitdate", "l_receiptdate"])
        .filter(col("l_commitdate") < col("l_receiptdate"))
        .select(col("l_orderkey").alias("o_orderkey"))
    )
    return (
        scan("orders", ["o_orderkey", "o_orderdate", "o_orderpriority"])
        .filter(_days("o_orderdate", date(1993, 7, 1), date(1993, 10, 1)))
        .join(late, on="o_orderkey", how="semi")
        .group_by("o_orderpriority")
        .agg(kpl.len().alias("order_count"))
        .sort("o_orderpriority")
    )


def tpch_q5(scan):
    col = kpl.col
    asia = scan("region", ["r_regionkey", "r_name"]).filter(col("r_name") == "ASIA").select(
        col("r_regionkey").alias("n_regionkey")
    )
    nations = (
        scan("nation", ["n_nationkey", "n_name", "n_regionkey"])
        .join(asia, on="n_regionkey")
        .select(col("n_nationkey").alias("s_nationkey"), "n_name")
    )
    suppliers = scan("supplier", ["s_suppkey", "s_nationkey"], {"s_suppkey": "l_suppkey"}).join(
        nations, on="s_nationkey"
    )
    customers = scan(
        "customer", ["c_custkey", "c_nationkey"], {"c_custkey": "o_custkey", "c_nationkey": "s_nationkey"}
    )
    orders = (
        scan("orders", ["o_orderkey", "o_custkey", "o_orderdate"], {"o_orderkey": "l_orderkey"})
        .filter(_days("o_orderdate", date(1994, 1, 1), date(1995, 1, 1)))
        .join(customers, on="o_custkey")
    )
    return (
        scan("lineitem", ["l_orderkey", "l_suppkey", "l_extendedprice", "l_discount"])
        .join(orders, on="l_orderkey")
        .join(suppliers, on=["l_suppkey", "s_nationkey"])
        .group_by("n_name")
        .agg(_net_price().sum().alias("revenue"))
        .sort("revenue", descending=True)
    )


def tpch_q6(scan):
    col = kpl.col
    return (
        scan("lineitem", ["l_extendedprice", "l_discount", "l_quantity", "l_shipdate"])
        .filter(
            _days("l_shipdate", date(1994, 1, 1), date(1995, 1, 1))
            & (col("l_discount") >= 0.05)
            & (col("l_discount") <= 0.07)
            & (col("l_quantity") < 24)
        )
        .select(_sql_sum(col("l_extendedprice") * col("l_discount")).alias("revenue"))
    )


def tpch_q7(scan):
    col = kpl.col
    names = ["FRANCE", "GERMANY"]
    suppliers = scan("supplier", ["s_suppkey", "s_nationkey"], {"s_suppkey": "l_suppkey"})
    supplier_nations = (
        scan("nation", ["n_nationkey", "n_name"])
        .filter(col("n_name").is_in(names))
        .select(col("n_nationkey").alias("s_nationkey"), col("n_name").alias("supp_nation"))
    )
    customer_nations = (
        scan("nation", ["n_nationkey", "n_name"])
        .filter(col("n_name").is_in(names))
        .select(col("n_nationkey").alias("c_nationkey"), col("n_name").alias("cust_nation"))
    )
    customers = scan("customer", ["c_custkey", "c_nationkey"], {"c_custkey": "o_custkey"})
    orders = scan("orders", ["o_orderkey", "o_custkey"], {"o_orderkey": "l_orderkey"}).join(
        customers, on="o_custkey"
    )
    pair = ((col("supp_nation") == "FRANCE") & (col("cust_nation") == "GERMANY")) | (
        (col("supp_nation") == "GERMANY") & (col("cust_nation") == "FRANCE")
    )
    shipped = (
        scan("lineitem", ["l_orderkey", "l_suppkey", "l_extendedprice", "l_discount", "l_shipdate"])
        .filter((col("l_shipdate") >= date(1995, 1, 1)) & (col("l_shipdate") <= date(1996, 12, 31)))
        .join(suppliers, on="l_suppkey")
        .join(supplier_nations, on="s_nationkey")
        .join(orders, on="l_orderkey")
        .join(customer_nations, on="c_nationkey")
        .filter(pair)
    )
    return (
        _with_year(shipped, "l_shipdate", "l_year")
        .group_by("supp_nation", "cust_nation", "l_year")
        .agg(_net_price().sum().alias("revenue"))
        .sort("supp_nation", "cust_nation", "l_year")
    )


def tpch_q8(scan):
    col = kpl.col
    parts = scan("part", ["p_partkey", "p_type"]).filter(col("p_type") == "ECONOMY ANODIZED STEEL").select(
        col("p_partkey").alias("l_partkey")
    )
    america = scan("region", ["r_regionkey", "r_name"]).filter(col("r_name") == "AMERICA").select(
        col("r_regionkey").alias("n_regionkey")
    )
    customer_nations = (
        scan("nation", ["n_nationkey", "n_regionkey"])
        .join(america, on="n_regionkey")
        .select(col("n_nationkey").alias("c_nationkey"))
    )
    customers = (
        scan("customer", ["c_custkey", "c_nationkey"])
        .join(customer_nations, on="c_nationkey")
        .select(col("c_custkey").alias("o_custkey"))
    )
    orders = (
        scan(
            "orders", ["o_orderkey", "o_custkey", "o_orderdate"], {"o_orderkey": "l_orderkey"}
        )
        .filter((col("o_orderdate") >= date(1995, 1, 1)) & (col("o_orderdate") <= date(1996, 12, 31)))
        .join(customers, on="o_custkey")
    )
    supplier_nations = scan(
        "nation", ["n_nationkey", "n_name"], {"n_nationkey": "s_nationkey", "n_name": "nation"}
    )
    suppliers = (
        scan("supplier", ["s_suppkey", "s_nationkey"])
        .join(supplier_nations, on="s_nationkey")
        .select(col("s_suppkey").alias("l_suppkey"), "nation")
    )
    volume = _net_price()
    sold = (
        scan("lineitem", ["l_orderkey", "l_partkey", "l_suppkey", "l_extendedprice", "l_discount"])
        .join(parts, on="l_partkey", how="semi")
        .join(suppliers, on="l_suppkey")
        .join(orders, on="l_orderkey")
    )
    return (
        _with_year(sold, "o_orderdate", "o_year")
        .group_by("o_year")
        .agg(
            (kpl.when(col("nation") == "BRAZIL").then(volume).otherwise(0.0).sum() / volume.sum()).alias(
                "mkt_share"
            )
        )
        .sort("o_year")
    )


def tpch_q9(scan):
    col = kpl.col
    parts = scan("part", ["p_partkey", "p_name"]).filter(col("p_name").str.contains("green", literal=True)).select(
        col("p_partkey").alias("l_partkey")
    )
    nations = scan("nation", ["n_nationkey", "n_name"], {"n_nationkey": "s_nationkey", "n_name": "nation"})
    suppliers = (
        scan("supplier", ["s_suppkey", "s_nationkey"])
        .join(nations, on="s_nationkey")
        .select(col("s_suppkey").alias("l_suppkey"), "nation")
    )
    costs = scan(
        "partsupp",
        ["ps_partkey", "ps_suppkey", "ps_supplycost"],
        {"ps_partkey": "l_partkey", "ps_suppkey": "l_suppkey"},
    )
    orders = scan("orders", ["o_orderkey", "o_orderdate"], {"o_orderkey": "l_orderkey"})
    sold = (
        scan("lineitem", ["l_orderkey", "l_partkey", "l_suppkey", "l_quantity", "l_extendedprice", "l_discount"])
        .join(parts, on="l_partkey", how="semi")
        .join(suppliers, on="l_suppkey")
        .join(costs, on=["l_partkey", "l_suppkey"])
        .join(orders, on="l_orderkey")
    )
    return (
        _with_year(sold, "o_orderdate", "o_year")
        .group_by("nation", "o_year")
        .agg((_net_price() - col("ps_supplycost") * col("l_quantity")).sum().alias("sum_profit"))
        .sort("nation", "o_year", descending=[False, True])
    )


def tpch_q10(scan):
    col = kpl.col
    orders = scan(
        "orders",
        ["o_orderkey", "o_custkey", "o_orderdate"],
        {"o_orderkey": "l_orderkey", "o_custkey": "c_custkey"},
    ).filter(_days("o_orderdate", date(1993, 10, 1), date(1994, 1, 1)))
    nations = scan("nation", ["n_nationkey", "n_name"], {"n_nationkey": "c_nationkey"})
    customers = scan(
        "customer", ["c_custkey", "c_name", "c_address", "c_nationkey", "c_phone", "c_acctbal", "c_comment"]
    ).join(nations, on="c_nationkey")
    return (
        scan("lineitem", ["l_orderkey", "l_extendedprice", "l_discount", "l_returnflag"])
        .filter(col("l_returnflag") == "R")
        .join(orders, on="l_orderkey")
        .join(customers, on="c_custkey")
        .group_by("c_custkey", "c_name", "c_acctbal", "c_phone", "n_name", "c_address", "c_comment")
        .agg(_net_price().sum().alias("revenue"))
        .select("c_custkey", "c_name", "revenue", "c_acctbal", "n_name", "c_address", "c_phone", "c_comment")
        .sort("revenue", descending=True)
        .head(20)
    )


def tpch_q11(scan):
    col = kpl.col
    germany = scan("nation", ["n_nationkey", "n_name"]).filter(col("n_name") == "GERMANY").select(
        col("n_nationkey").alias("s_nationkey")
    )
    suppliers = (
        scan("supplier", ["s_suppkey", "s_nationkey"])
        .join(germany, on="s_nationkey")
        .select(col("s_suppkey").alias("ps_suppkey"))
    )
    return (
        scan("partsupp", ["ps_partkey", "ps_suppkey", "ps_supplycost", "ps_availqty"])
        .join(suppliers, on="ps_suppkey")
        .group_by("ps_partkey")
        .agg((col("ps_supplycost") * col("ps_availqty")).sum().alias("value"))
        .filter(col("value") > col("value").sum() * 0.0001)
        .sort("value", descending=True)
    )


def tpch_q12(scan):
    col = kpl.col
    urgent = col("o_orderpriority").is_in(["1-URGENT", "2-HIGH"])
    orders = scan("orders", ["o_orderkey", "o_orderpriority"], {"o_orderkey": "l_orderkey"})
    return (
        scan("lineitem", ["l_orderkey", "l_shipmode", "l_commitdate", "l_receiptdate", "l_shipdate"])
        .filter(
            col("l_shipmode").is_in(["MAIL", "SHIP"])
            & (col("l_commitdate") < col("l_receiptdate"))
            & (col("l_shipdate") < col("l_commitdate"))
            & _days("l_receiptdate", date(1994, 1, 1), date(1995, 1, 1))
        )
        .join(orders, on="l_orderkey")
        .group_by("l_shipmode")
        .agg(
            kpl.when(urgent).then(1).otherwise(0).sum().alias("high_line_count"),
            kpl.when(~urgent).then(1).otherwise(0).sum().alias("low_line_count"),
        )
        .sort("l_shipmode")
    )


def tpch_q13(scan):
    col = kpl.col
    orders = (
        scan("orders", ["o_orderkey", "o_custkey", "o_comment"])
        .filter(~col("o_comment").str.contains("(?s)special.*requests"))
        .select("o_orderkey", col("o_custkey").alias("c_custkey"))
    )
    return (
        scan("customer", ["c_custkey"])
        .join(orders, on="c_custkey", how="left")
        .group_by("c_custkey")
        .agg(col("o_orderkey").is_not_null().sum().cast("int64").alias("c_count"))
        .group_by("c_count")
        .agg(kpl.len().alias("custdist"))
        .select("c_count", "custdist")
        .sort("custdist", "c_count", descending=[True, True])
    )


def tpch_q14(scan):
    col = kpl.col
    parts = scan("part", ["p_partkey", "p_type"], {"p_partkey": "l_partkey"})
    revenue = _net_price()
    promo = kpl.when(col("p_type").str.starts_with("PROMO")).then(revenue).otherwise(0.0)
    return (
        scan("lineitem", ["l_partkey", "l_extendedprice", "l_discount", "l_shipdate"])
        .filter(_days("l_shipdate", date(1995, 9, 1), date(1995, 10, 1)))
        .join(parts, on="l_partkey")
        .select((_sql_sum(promo) * 100 / _sql_sum(revenue)).alias("promo_revenue"))
    )


def tpch_q15(scan):
    col = kpl.col
    revenue0 = (
        scan("lineitem", ["l_suppkey", "l_extendedprice", "l_discount", "l_shipdate"], {"l_suppkey": "s_suppkey"})
        .filter(_days("l_shipdate", date(1996, 1, 1), date(1996, 4, 1)))
        .group_by("s_suppkey")
        .agg(_net_price().sum().alias("total_revenue"))
    )
    return (
        scan("supplier", ["s_suppkey", "s_name", "s_address", "s_phone"])
        .join(revenue0, on="s_suppkey")
        .filter(col("total_revenue") == col("total_revenue").max())
        .select("s_suppkey", "s_name", "s_address", "s_phone", "total_revenue")
        .sort("s_suppkey")
    )


def tpch_q16(scan):
    col = kpl.col
    complaints = (
        scan("supplier", ["s_suppkey", "s_comment"])
        .filter(col("s_comment").str.contains("(?s)Customer.*Complaints"))
        .select(col("s_suppkey").alias("ps_suppkey"))
    )
    parts = scan("part", ["p_partkey", "p_brand", "p_type", "p_size"], {"p_partkey": "ps_partkey"}).filter(
        (col("p_brand") != "Brand#45")
        & ~col("p_type").str.starts_with("MEDIUM POLISHED")
        & col("p_size").is_in([49, 14, 23, 45, 19, 3, 36, 9])
    )
    return (
        scan("partsupp", ["ps_partkey", "ps_suppkey"])
        .join(parts, on="ps_partkey")
        .join(complaints, on="ps_suppkey", how="anti")
        .group_by("p_brand", "p_type", "p_size")
        .agg(col("ps_suppkey").n_unique().alias("supplier_cnt"))
        .sort("supplier_cnt", "p_brand", "p_type", "p_size", descending=[True, False, False, False])
    )


def tpch_q17(scan):
    col = kpl.col
    parts = (
        scan("part", ["p_partkey", "p_brand", "p_container"])
        .filter((col("p_brand") == "Brand#23") & (col("p_container") == "MED BOX"))
        .select(col("p_partkey").alias("l_partkey"))
    )
    return (
        scan("lineitem", ["l_partkey", "l_quantity", "l_extendedprice"])
        .join(parts, on="l_partkey", how="semi")
        .filter(col("l_quantity") < col("l_quantity").mean().over("l_partkey") * 0.2)
        .select((_sql_sum(col("l_extendedprice")) / 7.0).alias("avg_yearly"))
    )


def tpch_q18(scan):
    col = kpl.col
    big = (
        scan("lineitem", ["l_orderkey", "l_quantity"], {"l_orderkey": "o_orderkey"})
        .group_by("o_orderkey")
        .agg(col("l_quantity").sum().alias("sum(l_quantity)"))
        .filter(col("sum(l_quantity)") > 300)
    )
    customers = scan("customer", ["c_custkey", "c_name"], {"c_custkey": "o_custkey"})
    return (
        scan("orders", ["o_orderkey", "o_custkey", "o_orderdate", "o_totalprice"])
        .join(big, on="o_orderkey")
        .join(customers, on="o_custkey")
        .select(
            "c_name",
            col("o_custkey").alias("c_custkey"),
            "o_orderkey",
            "o_orderdate",
            "o_totalprice",
            "sum(l_quantity)",
        )
        .sort("o_totalprice", "o_orderdate", descending=[True, False])
        .head(100)
    )


def tpch_q19(scan):
    col = kpl.col
    parts = scan("part", ["p_partkey", "p_brand", "p_container", "p_size"], {"p_partkey": "l_partkey"})

    def group(brand, containers, low, max_size):
        return (
            (col("p_brand") == brand)
            & col("p_container").is_in(containers)
            & (col("l_quantity") >= low)
            & (col("l_quantity") <= low + 10)
            & (col("p_size") >= 1)
            & (col("p_size") <= max_size)
        )

    return (
        scan(
            "lineitem",
            ["l_partkey", "l_quantity", "l_extendedprice", "l_discount", "l_shipmode", "l_shipinstruct"],
        )
        .filter(col("l_shipmode").is_in(["AIR", "AIR REG"]) & (col("l_shipinstruct") == "DELIVER IN PERSON"))
        .join(parts, on="l_partkey")
        .filter(
            group("Brand#12", ["SM CASE", "SM BOX", "SM PACK", "SM PKG"], 1, 5)
            | group("Brand#23", ["MED BAG", "MED BOX", "MED PKG", "MED PACK"], 10, 10)
            | group("Brand#34", ["LG CASE", "LG BOX", "LG PACK", "LG PKG"], 20, 15)
        )
        .select(_sql_sum(_net_price()).alias("revenue"))
    )


def tpch_q20(scan):
    col = kpl.col
    forest = (
        scan("part", ["p_partkey", "p_name"])
        .filter(col("p_name").str.starts_with("forest"))
        .select(col("p_partkey").alias("ps_partkey"))
    )
    shipped = (
        scan(
            "lineitem",
            ["l_partkey", "l_suppkey", "l_quantity", "l_shipdate"],
            {"l_partkey": "ps_partkey", "l_suppkey": "s_suppkey"},
        )
        .filter(_days("l_shipdate", date(1994, 1, 1), date(1995, 1, 1)))
        .group_by("ps_partkey", "s_suppkey")
        .agg((col("l_quantity").sum() * 0.5).alias("half_shipped"))
    )
    stocked = (
        scan("partsupp", ["ps_partkey", "ps_suppkey", "ps_availqty"], {"ps_suppkey": "s_suppkey"})
        .join(forest, on="ps_partkey", how="semi")
        .join(shipped, on=["ps_partkey", "s_suppkey"])
        .filter(col("ps_availqty") > col("half_shipped"))
        .select("s_suppkey")
    )
    canada = scan("nation", ["n_nationkey", "n_name"]).filter(col("n_name") == "CANADA").select(
        col("n_nationkey").alias("s_nationkey")
    )
    return (
        scan("supplier", ["s_suppkey", "s_name", "s_address", "s_nationkey"])
        .join(canada, on="s_nationkey")
        .join(stocked, on="s_suppkey", how="semi")
        .select("s_name", "s_address")
        .sort("s_name")
    )


def tpch_q21(scan):
    col = kpl.col
    late = col("l_receiptdate") > col("l_commitdate")
    lineitem = scan("lineitem", ["l_orderkey", "l_suppkey", "l_commitdate", "l_receiptdate"])
    order_suppliers = lineitem.group_by("l_orderkey").agg(col("l_suppkey").n_unique().alias("suppliers"))
    # The suppliers of an order's late lines, counted over the late lines alone.
    late_suppliers = (
        lineitem.filter(late).group_by("l_orderkey").agg(col("l_suppkey").n_unique().alias("late_suppliers"))
    )
    finished = scan("orders", ["o_orderkey", "o_orderstatus"]).filter(col("o_orderstatus") == "F").select(
        col("o_orderkey").alias("l_orderkey")
    )
    saudi = scan("nation", ["n_nationkey", "n_name"]).filter(col("n_name") == "SAUDI ARABIA").select(
        col("n_nationkey").alias("s_nationkey")
    )
    suppliers = (
        scan("supplier", ["s_suppkey", "s_name", "s_nationkey"])
        .join(saudi, on="s_nationkey")
        .select(col("s_suppkey").alias("l_suppkey"), "s_name")
    )
    return (
        lineitem.filter(late)
        .join(finished, on="l_orderkey", how="semi")
        .join(suppliers, on="l_suppkey")
        .join(order_suppliers, on="l_orderkey")
        .join(late_suppliers, on="l_orderkey")
        .filter((col("suppliers") > 1) & (col("late_suppliers") == 1))
        .group_by("s_name")
        .agg(kpl.len().alias("numwait"))
        .sort("numwait", "s_name", descending=[True, False])
        .head(100)
    )


_COUNTRY_CODES = ["13", "31", "23", "29", "30", "18", "17"]


def _country_code(phone):
    """The first two characters of `phone` when they are one of the corpus'
    country codes, else NULL."""
    code = None
    for text in _COUNTRY_CODES:
        branch = kpl.when(phone.str.starts_with(text)).then(text) if code is None else code.when(
            phone.str.starts_with(text)
        ).then(text)
        code = branch
    return code.otherwise(None)


def tpch_q22(scan):
    col = kpl.col
    ordered = scan("orders", ["o_custkey"]).select(col("o_custkey").alias("c_custkey"))
    customers = (
        scan("customer", ["c_custkey", "c_phone", "c_acctbal"])
        .select("c_custkey", _country_code(col("c_phone")).alias("cntrycode"), "c_acctbal")
        .filter(col("cntrycode").is_not_null())
    )
    positive = kpl.when(col("c_acctbal") > 0).then(col("c_acctbal")).otherwise(None)
    return (
        customers.filter(col("c_acctbal") > positive.mean())
        .join(ordered, on="c_custkey", how="anti")
        .group_by("cntrycode")
        .agg(kpl.len().alias("numcust"), col("c_acctbal").sum().alias("totacctbal"))
        .sort("cntrycode")
    )


def _v1_as_int(name="v1"):
    return kpl.col(name).cast("int64")


def h2o_q1(scan):
    return (
        scan("x", ["id1", "v1"]).group_by("id1").agg(_sql_sum(_v1_as_int()).alias("v1"))
    )


def h2o_q2(scan):
    return scan("x", ["id1", "id2", "v1"]).group_by("id1", "id2").agg(_sql_sum(_v1_as_int()).alias("v1"))


def h2o_q3(scan):
    col = kpl.col
    return (
        scan("x", ["id3", "v1", "v3"])
        .group_by("id3")
        .agg(_sql_sum(_v1_as_int()).alias("v1"), col("v3").mean().alias("v3"))
    )


def h2o_q4(scan):
    col = kpl.col
    return (
        scan("x", ["id4", "v1", "v2", "v3"])
        .group_by("id4")
        .agg(col("v1").mean().alias("v1"), col("v2").mean().alias("v2"), col("v3").mean().alias("v3"))
    )


def h2o_q5(scan):
    col = kpl.col
    return (
        scan("x", ["id6", "v1", "v2", "v3"])
        .group_by("id6")
        .agg(
            _sql_sum(_v1_as_int()).alias("v1"),
            _sql_sum(_v1_as_int("v2")).alias("v2"),
            _sql_sum(col("v3")).alias("v3"),
        )
    )


def h2o_q6(scan):
    col = kpl.col
    return (
        scan("x", ["id4", "id5", "v3"])
        .group_by("id4", "id5")
        .agg(col("v3").median().alias("median_v3"), col("v3").std().alias("sd_v3"))
    )


def h2o_q7(scan):
    col = kpl.col
    return (
        scan("x", ["id3", "v1", "v2"])
        .group_by("id3")
        .agg((col("v1").max() - col("v2").min()).alias("range_v1_v2"))
    )


def h2o_q8(scan):
    """The two largest v3 of each group: the rows a window numbers from the
    largest down, the first two of each."""
    col = kpl.col
    return (
        scan("x", ["id6", "v3"])
        .filter(col("v3").is_not_null())
        .with_columns(col("v3").cum_count().over("id6", order_by="v3", descending=True).alias("place"))
        .filter(col("place") <= 2)
        .select("id6", col("v3").alias("largest2_v3"))
    )


def h2o_q9(scan):
    """SQL's corr is NULL when no row has both values; r squared is
    covariance squared over the product of the variances, from the sums of the
    rows that have both, in floats (the sums of the corpus' small integers are
    exact), so that a constant column is 0 / 0, NaN, as DuckDB's."""
    col = kpl.col
    both = col("v1").is_not_null() & col("v2").is_not_null()
    x = kpl.when(both).then(col("v1").cast("float64")).otherwise(None)
    y = kpl.when(both).then(col("v2").cast("float64")).otherwise(None)
    n = x.count().cast("float64")
    covariance = n * (x * y).sum() - x.sum() * y.sum()
    variance_x = n * (x * x).sum() - x.sum() * x.sum()
    variance_y = n * (y * y).sum() - y.sum() * y.sum()
    r2 = covariance * covariance / (variance_x * variance_y)
    return (
        scan("x", ["id2", "id4", "v1", "v2"])
        .group_by("id2", "id4")
        .agg(kpl.when(n > 0).then(r2).otherwise(None).alias("r2"))
    )


def h2o_q10(scan):
    return (
        scan("x", ["id1", "id2", "id3", "id4", "id5", "id6", "v3"])
        .group_by("id1", "id2", "id3", "id4", "id5", "id6")
        .agg(_sql_sum(kpl.col("v3")).alias("v3"), kpl.len().alias("count"))
    )


_X = ["id1", "id2", "id3", "id4", "id5", "id6", "v1"]


def h2o_j1(scan):
    return (
        scan("x", _X)
        .join(scan("small", ["id1", "id4", "v2"], {"id4": "small_id4"}), on="id1")
        .select(*_X, "small_id4", "v2")
    )


def h2o_j2(scan):
    medium = scan(
        "medium",
        ["id2", "id1", "id4", "id5", "v2"],
        {"id1": "medium_id1", "id4": "medium_id4", "id5": "medium_id5"},
    )
    return (
        scan("x", _X).join(medium, on="id2").select(*_X, "medium_id1", "medium_id4", "medium_id5", "v2")
    )


def h2o_j3(scan):
    medium = scan(
        "medium",
        ["id2", "id1", "id4", "id5", "v2"],
        {"id1": "medium_id1", "id4": "medium_id4", "id5": "medium_id5"},
    )
    return (
        scan("x", _X)
        .join(medium, on="id2", how="left")
        .select(*_X, "medium_id1", "medium_id4", "medium_id5", "v2")
    )


def h2o_j4(scan):
    medium = scan(
        "medium",
        ["id5", "id1", "id2", "id4", "v2"],
        {"id1": "medium_id1", "id2": "medium_id2", "id4": "medium_id4"},
    )
    return (
        scan("x", _X).join(medium, on="id5").select(*_X, "medium_id1", "medium_id2", "medium_id4", "v2")
    )


def h2o_j5(scan):
    big = scan(
        "big",
        ["id3", "id1", "id2", "id4", "id5", "id6", "v2"],
        {"id1": "big_id1", "id2": "big_id2", "id4": "big_id4", "id5": "big_id5", "id6": "big_id6"},
    )
    return (
        scan("x", _X)
        .join(big, on="id3")
        .select(*_X, "big_id1", "big_id2", "big_id4", "big_id5", "big_id6", "v2")
    )


QUERIES = {
    "tpch/q{}".format(n): globals()["tpch_q{}".format(n)] for n in range(1, 23)
} | {
    "h2o/q{}".format(n): globals()["h2o_q{}".format(n)] for n in range(1, 11)
} | {
    "h2o/j{}".format(n): globals()["h2o_j{}".format(n)] for n in range(1, 6)
}
