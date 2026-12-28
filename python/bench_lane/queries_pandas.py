"""The corpus queries (src/bench_corpus) written for eager pandas.

`QUERIES` maps a corpus key (`tpch/q1` .. `tpch/q22`, `h2o/q1` .. `h2o/q10`,
`h2o/j1` .. `h2o/j5`) to a function of `Inputs` that returns a DataFrame with
the columns, names and order of the SQL's answer, in the SQL's row order when
it has an ORDER BY and with its LIMIT.

Each query reads the columns it needs from the Parquet files when it runs
(`Inputs.read`), with every DECIMAL column cast to float64 at the read, then
filters, joins and aggregates the way pandas is written. A date column is
read as datetime64 and written back as `datetime.date` in the answer, so that
a date stays a date. Integer aggregates are int64, averages float64; a sum of
no rows is NaN (`min_count=1`), which the answer holds as NULL.

The TPC-H queries are derived from TPC-H; not comparable to published TPC-H
results.
"""

import pandas as pd
import pyarrow as pa
import pyarrow.parquet as pq


class Inputs:
    """The Parquet files of one `prepare`: {table name: path}."""

    def __init__(self, paths):
        self._paths = paths

    def read(self, table, columns):
        """The `columns` of `table` as a DataFrame: DECIMAL columns as
        float64, DATE columns as datetime64."""
        arrow = pq.read_table(self._paths[table], columns=list(columns))
        fields = [
            f.with_type(pa.float64()) if pa.types.is_decimal(f.type) else f
            for f in arrow.schema
        ]
        return arrow.cast(pa.schema(fields)).to_pandas(date_as_object=False)


def _day(text):
    return pd.Timestamp(text)


def _as_dates(frame, *columns):
    """`frame` with the datetime64 `columns` as dates again."""
    return frame.assign(**{c: frame[c].dt.date for c in columns})


def _all_nations(t):
    """Every nation: n_nationkey, n_name."""
    return t.read("nation", ["n_nationkey", "n_name"])


def _nation_named(t, *names):
    """The nations called `names`: n_nationkey, n_name."""
    nation = t.read("nation", ["n_nationkey", "n_name"])
    return nation[nation.n_name.isin(names)]


def _nations_of_region(t, region_name):
    """The nations of the region `region_name`: n_nationkey, n_name."""
    nation = t.read("nation", ["n_nationkey", "n_name", "n_regionkey"])
    region = t.read("region", ["r_regionkey", "r_name"])
    region = region[region.r_name == region_name]
    joined = nation.merge(region, left_on="n_regionkey", right_on="r_regionkey")
    return joined[["n_nationkey", "n_name"]]


def tpch_q1(t):
    li = t.read(
        "lineitem",
        ["l_returnflag", "l_linestatus", "l_quantity", "l_extendedprice", "l_discount", "l_tax", "l_shipdate"],
    )
    li = li[li.l_shipdate <= _day("1998-09-02")]
    li = li.assign(disc_price=li.l_extendedprice * (1 - li.l_discount))
    li = li.assign(charge=li.disc_price * (1 + li.l_tax))
    return li.groupby(["l_returnflag", "l_linestatus"], as_index=False).agg(
        sum_qty=("l_quantity", "sum"),
        sum_base_price=("l_extendedprice", "sum"),
        sum_disc_price=("disc_price", "sum"),
        sum_charge=("charge", "sum"),
        avg_qty=("l_quantity", "mean"),
        avg_price=("l_extendedprice", "mean"),
        avg_disc=("l_discount", "mean"),
        count_order=("l_quantity", "size"),
    )


def tpch_q2(t):
    part = t.read("part", ["p_partkey", "p_mfgr", "p_type", "p_size"])
    supplier = t.read(
        "supplier", ["s_suppkey", "s_name", "s_address", "s_nationkey", "s_phone", "s_acctbal", "s_comment"]
    )
    partsupp = t.read("partsupp", ["ps_partkey", "ps_suppkey", "ps_supplycost"])
    europe = _nations_of_region(t, "EUROPE")
    suppliers = supplier.merge(europe, left_on="s_nationkey", right_on="n_nationkey")
    offers = partsupp.merge(suppliers, left_on="ps_suppkey", right_on="s_suppkey")
    cheapest = offers.groupby("ps_partkey", as_index=False).agg(min_cost=("ps_supplycost", "min"))
    wanted = part[(part.p_size == 15) & part.p_type.str.endswith("BRASS")]
    joined = wanted.merge(offers, left_on="p_partkey", right_on="ps_partkey")
    joined = joined.merge(cheapest, on="ps_partkey")
    joined = joined[joined.ps_supplycost == joined.min_cost]
    joined = joined.sort_values(["s_acctbal", "n_name", "s_name", "p_partkey"], ascending=[False, True, True, True])
    out = joined[["s_acctbal", "s_name", "n_name", "p_partkey", "p_mfgr", "s_address", "s_phone", "s_comment"]]
    return out.head(100).reset_index(drop=True)


def tpch_q3(t):
    customer = t.read("customer", ["c_custkey", "c_mktsegment"])
    orders = t.read("orders", ["o_orderkey", "o_custkey", "o_orderdate", "o_shippriority"])
    li = t.read("lineitem", ["l_orderkey", "l_extendedprice", "l_discount", "l_shipdate"])
    customer = customer[customer.c_mktsegment == "BUILDING"]
    orders = orders[orders.o_orderdate < _day("1995-03-15")]
    li = li[li.l_shipdate > _day("1995-03-15")]
    joined = orders.merge(customer[["c_custkey"]], left_on="o_custkey", right_on="c_custkey")
    joined = li.merge(joined, left_on="l_orderkey", right_on="o_orderkey")
    joined = joined.assign(revenue=joined.l_extendedprice * (1 - joined.l_discount))
    grouped = joined.groupby(["l_orderkey", "o_orderdate", "o_shippriority"], as_index=False).agg(
        revenue=("revenue", "sum")
    )
    grouped = grouped.sort_values(["revenue", "o_orderdate"], ascending=[False, True]).head(10)
    out = _as_dates(grouped[["l_orderkey", "revenue", "o_orderdate", "o_shippriority"]], "o_orderdate")
    return out.reset_index(drop=True)


def tpch_q4(t):
    orders = t.read("orders", ["o_orderkey", "o_orderpriority", "o_orderdate"])
    li = t.read("lineitem", ["l_orderkey", "l_commitdate", "l_receiptdate"])
    orders = orders[(orders.o_orderdate >= _day("1993-07-01")) & (orders.o_orderdate < _day("1993-10-01"))]
    late = li[li.l_commitdate < li.l_receiptdate]
    orders = orders[orders.o_orderkey.isin(late.l_orderkey)]
    return orders.groupby("o_orderpriority", as_index=False).agg(order_count=("o_orderkey", "size"))


def tpch_q5(t):
    customer = t.read("customer", ["c_custkey", "c_nationkey"])
    orders = t.read("orders", ["o_orderkey", "o_custkey", "o_orderdate"])
    li = t.read("lineitem", ["l_orderkey", "l_suppkey", "l_extendedprice", "l_discount"])
    supplier = t.read("supplier", ["s_suppkey", "s_nationkey"])
    asia = _nations_of_region(t, "ASIA")
    orders = orders[(orders.o_orderdate >= _day("1994-01-01")) & (orders.o_orderdate < _day("1995-01-01"))]
    joined = orders.merge(customer, left_on="o_custkey", right_on="c_custkey")
    joined = li.merge(joined, left_on="l_orderkey", right_on="o_orderkey")
    joined = joined.merge(supplier, left_on="l_suppkey", right_on="s_suppkey")
    joined = joined[joined.c_nationkey == joined.s_nationkey]
    joined = joined.merge(asia, left_on="s_nationkey", right_on="n_nationkey")
    joined = joined.assign(revenue=joined.l_extendedprice * (1 - joined.l_discount))
    out = joined.groupby("n_name", as_index=False).agg(revenue=("revenue", "sum"))
    return out.sort_values("revenue", ascending=False).reset_index(drop=True)


def tpch_q6(t):
    li = t.read("lineitem", ["l_shipdate", "l_discount", "l_quantity", "l_extendedprice"])
    li = li[
        (li.l_shipdate >= _day("1994-01-01"))
        & (li.l_shipdate < _day("1995-01-01"))
        & li.l_discount.between(0.05, 0.07)
        & (li.l_quantity < 24)
    ]
    return pd.DataFrame({"revenue": [(li.l_extendedprice * li.l_discount).sum(min_count=1)]})


def tpch_q7(t):
    supplier = t.read("supplier", ["s_suppkey", "s_nationkey"])
    li = t.read("lineitem", ["l_orderkey", "l_suppkey", "l_extendedprice", "l_discount", "l_shipdate"])
    orders = t.read("orders", ["o_orderkey", "o_custkey"])
    customer = t.read("customer", ["c_custkey", "c_nationkey"])
    nations = _nation_named(t, "FRANCE", "GERMANY")
    li = li[(li.l_shipdate >= _day("1995-01-01")) & (li.l_shipdate <= _day("1996-12-31"))]
    supp_nation = nations.rename(columns={"n_nationkey": "s_nationkey", "n_name": "supp_nation"})
    cust_nation = nations.rename(columns={"n_nationkey": "c_nationkey", "n_name": "cust_nation"})
    supplier = supplier.merge(supp_nation, on="s_nationkey")
    customer = customer.merge(cust_nation, on="c_nationkey")
    joined = li.merge(supplier, left_on="l_suppkey", right_on="s_suppkey")
    joined = joined.merge(orders, left_on="l_orderkey", right_on="o_orderkey")
    joined = joined.merge(customer, left_on="o_custkey", right_on="c_custkey")
    joined = joined[
        ((joined.supp_nation == "FRANCE") & (joined.cust_nation == "GERMANY"))
        | ((joined.supp_nation == "GERMANY") & (joined.cust_nation == "FRANCE"))
    ]
    joined = joined.assign(
        l_year=joined.l_shipdate.dt.year.astype("int64"),
        volume=joined.l_extendedprice * (1 - joined.l_discount),
    )
    out = joined.groupby(["supp_nation", "cust_nation", "l_year"], as_index=False).agg(revenue=("volume", "sum"))
    return out.sort_values(["supp_nation", "cust_nation", "l_year"]).reset_index(drop=True)


def tpch_q8(t):
    part = t.read("part", ["p_partkey", "p_type"])
    supplier = t.read("supplier", ["s_suppkey", "s_nationkey"])
    li = t.read("lineitem", ["l_orderkey", "l_partkey", "l_suppkey", "l_extendedprice", "l_discount"])
    orders = t.read("orders", ["o_orderkey", "o_custkey", "o_orderdate"])
    customer = t.read("customer", ["c_custkey", "c_nationkey"])
    america = _nations_of_region(t, "AMERICA")
    supp_nation = _all_nations(t).rename(columns={"n_nationkey": "s_nationkey", "n_name": "nation"})
    part = part[part.p_type == "ECONOMY ANODIZED STEEL"]
    orders = orders[(orders.o_orderdate >= _day("1995-01-01")) & (orders.o_orderdate <= _day("1996-12-31"))]
    customer = customer[customer.c_nationkey.isin(america.n_nationkey)]
    joined = li.merge(part[["p_partkey"]], left_on="l_partkey", right_on="p_partkey")
    joined = joined.merge(supplier, left_on="l_suppkey", right_on="s_suppkey")
    joined = joined.merge(orders, left_on="l_orderkey", right_on="o_orderkey")
    joined = joined.merge(customer[["c_custkey"]], left_on="o_custkey", right_on="c_custkey")
    joined = joined.merge(supp_nation, on="s_nationkey")
    volume = joined.l_extendedprice * (1 - joined.l_discount)
    joined = joined.assign(
        o_year=joined.o_orderdate.dt.year.astype("int64"),
        volume=volume,
        brazil=volume.where(joined.nation == "BRAZIL", 0.0),
    )
    sums = joined.groupby("o_year", as_index=False).agg(brazil=("brazil", "sum"), volume=("volume", "sum"))
    out = sums.assign(mkt_share=sums.brazil / sums.volume)
    return out[["o_year", "mkt_share"]].sort_values("o_year").reset_index(drop=True)


def tpch_q9(t):
    part = t.read("part", ["p_partkey", "p_name"])
    supplier = t.read("supplier", ["s_suppkey", "s_nationkey"])
    li = t.read(
        "lineitem", ["l_orderkey", "l_partkey", "l_suppkey", "l_quantity", "l_extendedprice", "l_discount"]
    )
    partsupp = t.read("partsupp", ["ps_partkey", "ps_suppkey", "ps_supplycost"])
    orders = t.read("orders", ["o_orderkey", "o_orderdate"])
    nation = _all_nations(t)
    part = part[part.p_name.str.contains("green", regex=False)]
    joined = li.merge(part[["p_partkey"]], left_on="l_partkey", right_on="p_partkey")
    joined = joined.merge(partsupp, left_on=["l_partkey", "l_suppkey"], right_on=["ps_partkey", "ps_suppkey"])
    joined = joined.merge(supplier, left_on="l_suppkey", right_on="s_suppkey")
    joined = joined.merge(orders, left_on="l_orderkey", right_on="o_orderkey")
    joined = joined.merge(nation, left_on="s_nationkey", right_on="n_nationkey")
    joined = joined.assign(
        nation=joined.n_name,
        o_year=joined.o_orderdate.dt.year.astype("int64"),
        amount=joined.l_extendedprice * (1 - joined.l_discount) - joined.ps_supplycost * joined.l_quantity,
    )
    out = joined.groupby(["nation", "o_year"], as_index=False).agg(sum_profit=("amount", "sum"))
    return out.sort_values(["nation", "o_year"], ascending=[True, False]).reset_index(drop=True)


def tpch_q10(t):
    customer = t.read(
        "customer", ["c_custkey", "c_name", "c_acctbal", "c_address", "c_phone", "c_comment", "c_nationkey"]
    )
    orders = t.read("orders", ["o_orderkey", "o_custkey", "o_orderdate"])
    li = t.read("lineitem", ["l_orderkey", "l_extendedprice", "l_discount", "l_returnflag"])
    nation = _all_nations(t)
    orders = orders[(orders.o_orderdate >= _day("1993-10-01")) & (orders.o_orderdate < _day("1994-01-01"))]
    li = li[li.l_returnflag == "R"]
    joined = li.merge(orders, left_on="l_orderkey", right_on="o_orderkey")
    joined = joined.merge(customer, left_on="o_custkey", right_on="c_custkey")
    joined = joined.merge(nation, left_on="c_nationkey", right_on="n_nationkey")
    joined = joined.assign(revenue=joined.l_extendedprice * (1 - joined.l_discount))
    keys = ["c_custkey", "c_name", "c_acctbal", "c_phone", "n_name", "c_address", "c_comment"]
    grouped = joined.groupby(keys, as_index=False).agg(revenue=("revenue", "sum"))
    grouped = grouped.sort_values("revenue", ascending=False).head(20)
    out = grouped[["c_custkey", "c_name", "revenue", "c_acctbal", "n_name", "c_address", "c_phone", "c_comment"]]
    return out.reset_index(drop=True)


def tpch_q11(t):
    partsupp = t.read("partsupp", ["ps_partkey", "ps_suppkey", "ps_availqty", "ps_supplycost"])
    supplier = t.read("supplier", ["s_suppkey", "s_nationkey"])
    germany = _nation_named(t, "GERMANY")
    suppliers = supplier.merge(germany, left_on="s_nationkey", right_on="n_nationkey")
    joined = partsupp.merge(suppliers, left_on="ps_suppkey", right_on="s_suppkey")
    joined = joined.assign(value=joined.ps_supplycost * joined.ps_availqty)
    threshold = joined.value.sum() * 0.0001
    grouped = joined.groupby("ps_partkey", as_index=False).agg(value=("value", "sum"))
    grouped = grouped[grouped.value > threshold]
    return grouped.sort_values("value", ascending=False).reset_index(drop=True)


def tpch_q12(t):
    orders = t.read("orders", ["o_orderkey", "o_orderpriority"])
    li = t.read("lineitem", ["l_orderkey", "l_shipmode", "l_commitdate", "l_receiptdate", "l_shipdate"])
    li = li[
        li.l_shipmode.isin(["MAIL", "SHIP"])
        & (li.l_commitdate < li.l_receiptdate)
        & (li.l_shipdate < li.l_commitdate)
        & (li.l_receiptdate >= _day("1994-01-01"))
        & (li.l_receiptdate < _day("1995-01-01"))
    ]
    joined = li.merge(orders, left_on="l_orderkey", right_on="o_orderkey")
    urgent = joined.o_orderpriority.isin(["1-URGENT", "2-HIGH"])
    joined = joined.assign(
        high_line_count=urgent.astype("int64"),
        low_line_count=(~urgent).astype("int64"),
    )
    out = joined.groupby("l_shipmode", as_index=False).agg(
        high_line_count=("high_line_count", "sum"), low_line_count=("low_line_count", "sum")
    )
    return out.sort_values("l_shipmode").reset_index(drop=True)


def tpch_q13(t):
    customer = t.read("customer", ["c_custkey"])
    orders = t.read("orders", ["o_orderkey", "o_custkey", "o_comment"])
    orders = orders[~orders.o_comment.str.contains("special.*requests")]
    per_customer = orders.groupby("o_custkey", as_index=False).agg(c_count=("o_orderkey", "size"))
    joined = customer.merge(per_customer, left_on="c_custkey", right_on="o_custkey", how="left")
    joined = joined.assign(c_count=joined.c_count.fillna(0).astype("int64"))
    out = joined.groupby("c_count", as_index=False).agg(custdist=("c_custkey", "size"))
    return out.sort_values(["custdist", "c_count"], ascending=[False, False]).reset_index(drop=True)


def tpch_q14(t):
    li = t.read("lineitem", ["l_partkey", "l_extendedprice", "l_discount", "l_shipdate"])
    part = t.read("part", ["p_partkey", "p_type"])
    li = li[(li.l_shipdate >= _day("1995-09-01")) & (li.l_shipdate < _day("1995-10-01"))]
    joined = li.merge(part, left_on="l_partkey", right_on="p_partkey")
    revenue = joined.l_extendedprice * (1 - joined.l_discount)
    promo = revenue.where(joined.p_type.str.startswith("PROMO"), 0.0)
    return pd.DataFrame({"promo_revenue": [100.00 * promo.sum(min_count=1) / revenue.sum(min_count=1)]})


def tpch_q15(t):
    li = t.read("lineitem", ["l_suppkey", "l_extendedprice", "l_discount", "l_shipdate"])
    supplier = t.read("supplier", ["s_suppkey", "s_name", "s_address", "s_phone"])
    li = li[(li.l_shipdate >= _day("1996-01-01")) & (li.l_shipdate < _day("1996-04-01"))]
    li = li.assign(revenue=li.l_extendedprice * (1 - li.l_discount))
    revenue0 = li.groupby("l_suppkey", as_index=False).agg(total_revenue=("revenue", "sum"))
    top = revenue0[revenue0.total_revenue == revenue0.total_revenue.max()]
    joined = supplier.merge(top, left_on="s_suppkey", right_on="l_suppkey")
    out = joined[["s_suppkey", "s_name", "s_address", "s_phone", "total_revenue"]]
    return out.sort_values("s_suppkey").reset_index(drop=True)


def tpch_q16(t):
    partsupp = t.read("partsupp", ["ps_partkey", "ps_suppkey"])
    part = t.read("part", ["p_partkey", "p_brand", "p_type", "p_size"])
    supplier = t.read("supplier", ["s_suppkey", "s_comment"])
    complaints = supplier[supplier.s_comment.str.contains("Customer.*Complaints")]
    part = part[
        (part.p_brand != "Brand#45")
        & ~part.p_type.str.startswith("MEDIUM POLISHED")
        & part.p_size.isin([49, 14, 23, 45, 19, 3, 36, 9])
    ]
    partsupp = partsupp[~partsupp.ps_suppkey.isin(complaints.s_suppkey)]
    joined = partsupp.merge(part, left_on="ps_partkey", right_on="p_partkey")
    out = joined.groupby(["p_brand", "p_type", "p_size"], as_index=False).agg(supplier_cnt=("ps_suppkey", "nunique"))
    out = out.sort_values(["supplier_cnt", "p_brand", "p_type", "p_size"], ascending=[False, True, True, True])
    return out.reset_index(drop=True)


def tpch_q17(t):
    li = t.read("lineitem", ["l_partkey", "l_quantity", "l_extendedprice"])
    part = t.read("part", ["p_partkey", "p_brand", "p_container"])
    part = part[(part.p_brand == "Brand#23") & (part.p_container == "MED BOX")]
    joined = li.merge(part[["p_partkey"]], left_on="l_partkey", right_on="p_partkey")
    average = joined.groupby("l_partkey").l_quantity.transform("mean")
    small = joined[joined.l_quantity < 0.2 * average]
    return pd.DataFrame({"avg_yearly": [small.l_extendedprice.sum(min_count=1) / 7.0]})


def tpch_q18(t):
    customer = t.read("customer", ["c_custkey", "c_name"])
    orders = t.read("orders", ["o_orderkey", "o_custkey", "o_orderdate", "o_totalprice"])
    li = t.read("lineitem", ["l_orderkey", "l_quantity"])
    quantity = li.groupby("l_orderkey", as_index=False).agg(total_quantity=("l_quantity", "sum"))
    big = quantity[quantity.total_quantity > 300]
    orders = orders.merge(big, left_on="o_orderkey", right_on="l_orderkey")
    joined = orders.merge(customer, left_on="o_custkey", right_on="c_custkey")
    joined = joined.sort_values(["o_totalprice", "o_orderdate"], ascending=[False, True]).head(100)
    out = joined[["c_name", "c_custkey", "o_orderkey", "o_orderdate", "o_totalprice", "total_quantity"]]
    out = out.rename(columns={"total_quantity": "sum(l_quantity)"})
    return _as_dates(out, "o_orderdate").reset_index(drop=True)


def tpch_q19(t):
    li = t.read(
        "lineitem",
        ["l_partkey", "l_quantity", "l_extendedprice", "l_discount", "l_shipmode", "l_shipinstruct"],
    )
    part = t.read("part", ["p_partkey", "p_brand", "p_container", "p_size"])
    li = li[li.l_shipmode.isin(["AIR", "AIR REG"]) & (li.l_shipinstruct == "DELIVER IN PERSON")]
    joined = li.merge(part, left_on="l_partkey", right_on="p_partkey")
    first = (
        (joined.p_brand == "Brand#12")
        & joined.p_container.isin(["SM CASE", "SM BOX", "SM PACK", "SM PKG"])
        & joined.l_quantity.between(1, 11)
        & joined.p_size.between(1, 5)
    )
    second = (
        (joined.p_brand == "Brand#23")
        & joined.p_container.isin(["MED BAG", "MED BOX", "MED PKG", "MED PACK"])
        & joined.l_quantity.between(10, 20)
        & joined.p_size.between(1, 10)
    )
    third = (
        (joined.p_brand == "Brand#34")
        & joined.p_container.isin(["LG CASE", "LG BOX", "LG PACK", "LG PKG"])
        & joined.l_quantity.between(20, 30)
        & joined.p_size.between(1, 15)
    )
    chosen = joined[first | second | third]
    return pd.DataFrame({"revenue": [(chosen.l_extendedprice * (1 - chosen.l_discount)).sum(min_count=1)]})


def tpch_q20(t):
    supplier = t.read("supplier", ["s_suppkey", "s_name", "s_address", "s_nationkey"])
    partsupp = t.read("partsupp", ["ps_partkey", "ps_suppkey", "ps_availqty"])
    part = t.read("part", ["p_partkey", "p_name"])
    li = t.read("lineitem", ["l_partkey", "l_suppkey", "l_quantity", "l_shipdate"])
    canada = _nation_named(t, "CANADA")
    forest = part[part.p_name.str.startswith("forest")]
    li = li[(li.l_shipdate >= _day("1994-01-01")) & (li.l_shipdate < _day("1995-01-01"))]
    shipped = li.groupby(["l_partkey", "l_suppkey"], as_index=False).agg(shipped_quantity=("l_quantity", "sum"))
    partsupp = partsupp[partsupp.ps_partkey.isin(forest.p_partkey)]
    joined = partsupp.merge(shipped, left_on=["ps_partkey", "ps_suppkey"], right_on=["l_partkey", "l_suppkey"])
    joined = joined[joined.ps_availqty > 0.5 * joined.shipped_quantity]
    supplier = supplier[supplier.s_suppkey.isin(joined.ps_suppkey)]
    supplier = supplier.merge(canada, left_on="s_nationkey", right_on="n_nationkey")
    return supplier[["s_name", "s_address"]].sort_values("s_name").reset_index(drop=True)


def tpch_q21(t):
    supplier = t.read("supplier", ["s_suppkey", "s_name", "s_nationkey"])
    li = t.read("lineitem", ["l_orderkey", "l_suppkey", "l_receiptdate", "l_commitdate"])
    orders = t.read("orders", ["o_orderkey", "o_orderstatus"])
    saudi = _nation_named(t, "SAUDI ARABIA")
    late = li[li.l_receiptdate > li.l_commitdate]
    suppliers_of_order = li.groupby("l_orderkey").l_suppkey.nunique()
    late_suppliers_of_order = late.groupby("l_orderkey").l_suppkey.nunique()
    orders = orders[orders.o_orderstatus == "F"]
    supplier = supplier.merge(saudi, left_on="s_nationkey", right_on="n_nationkey")
    joined = late.merge(orders[["o_orderkey"]], left_on="l_orderkey", right_on="o_orderkey")
    joined = joined.merge(supplier[["s_suppkey", "s_name"]], left_on="l_suppkey", right_on="s_suppkey")
    # Another supplier has a line of the order, and no other supplier's line
    # of it came late.
    joined = joined[
        (joined.l_orderkey.map(suppliers_of_order) > 1) & (joined.l_orderkey.map(late_suppliers_of_order) == 1)
    ]
    out = joined.groupby("s_name", as_index=False).agg(numwait=("l_orderkey", "size"))
    out = out.sort_values(["numwait", "s_name"], ascending=[False, True]).head(100)
    return out.reset_index(drop=True)


def tpch_q22(t):
    customer = t.read("customer", ["c_custkey", "c_phone", "c_acctbal"])
    orders = t.read("orders", ["o_custkey"])
    codes = ["13", "31", "23", "29", "30", "18", "17"]
    customer = customer.assign(cntrycode=customer.c_phone.str.slice(0, 2))
    customer = customer[customer.cntrycode.isin(codes)]
    average = customer[customer.c_acctbal > 0.00].c_acctbal.mean()
    customer = customer[(customer.c_acctbal > average) & ~customer.c_custkey.isin(orders.o_custkey)]
    out = customer.groupby("cntrycode", as_index=False).agg(
        numcust=("c_custkey", "size"), totacctbal=("c_acctbal", "sum")
    )
    return out.sort_values("cntrycode").reset_index(drop=True)


def h2o_q1(t):
    x = t.read("x", ["id1", "v1"])
    return x.groupby("id1", as_index=False).agg(v1=("v1", "sum"))


def h2o_q2(t):
    x = t.read("x", ["id1", "id2", "v1"])
    return x.groupby(["id1", "id2"], as_index=False).agg(v1=("v1", "sum"))


def h2o_q3(t):
    x = t.read("x", ["id3", "v1", "v3"])
    return x.groupby("id3", as_index=False).agg(v1=("v1", "sum"), v3=("v3", "mean"))


def h2o_q4(t):
    x = t.read("x", ["id4", "v1", "v2", "v3"])
    return x.groupby("id4", as_index=False).agg(v1=("v1", "mean"), v2=("v2", "mean"), v3=("v3", "mean"))


def h2o_q5(t):
    x = t.read("x", ["id6", "v1", "v2", "v3"])
    return x.groupby("id6", as_index=False).agg(v1=("v1", "sum"), v2=("v2", "sum"), v3=("v3", "sum"))


def h2o_q6(t):
    x = t.read("x", ["id4", "id5", "v3"])
    return x.groupby(["id4", "id5"], as_index=False).agg(median_v3=("v3", "median"), sd_v3=("v3", "std"))


def h2o_q7(t):
    x = t.read("x", ["id3", "v1", "v2"])
    g = x.groupby("id3", as_index=False).agg(max_v1=("v1", "max"), min_v2=("v2", "min"))
    return g.assign(range_v1_v2=g.max_v1 - g.min_v2)[["id3", "range_v1_v2"]]


def h2o_q8(t):
    x = t.read("x", ["id6", "v3"])
    x = x[x.v3.notna()].sort_values("v3", ascending=False)
    return x.groupby("id6").head(2).rename(columns={"v3": "largest2_v3"}).reset_index(drop=True)


def h2o_q9(t):
    x = t.read("x", ["id2", "id4", "v1", "v2"])
    corr = x.groupby(["id2", "id4"])[["v1", "v2"]].corr().xs("v1", level=2)["v2"]
    return (corr**2).rename("r2").reset_index()


def h2o_q10(t):
    x = t.read("x", ["id1", "id2", "id3", "id4", "id5", "id6", "v3"])
    return x.groupby(["id1", "id2", "id3", "id4", "id5", "id6"], as_index=False).agg(
        v3=("v3", "sum"), count=("v3", "size")
    )


def h2o_j1(t):
    x = t.read("x", ["id1", "id2", "id3", "id4", "id5", "id6", "v1"])
    small = t.read("small", ["id1", "id4", "v2"]).rename(columns={"id4": "small_id4"})
    return x.merge(small, on="id1")


def h2o_j2(t):
    x = t.read("x", ["id1", "id2", "id3", "id4", "id5", "id6", "v1"])
    medium = t.read("medium", ["id1", "id2", "id4", "id5", "v2"])
    medium = medium.rename(columns={"id1": "medium_id1", "id4": "medium_id4", "id5": "medium_id5"})
    return x.merge(medium[["id2", "medium_id1", "medium_id4", "medium_id5", "v2"]], on="id2")


def h2o_j3(t):
    x = t.read("x", ["id1", "id2", "id3", "id4", "id5", "id6", "v1"])
    medium = t.read("medium", ["id1", "id2", "id4", "id5", "v2"])
    medium = medium.rename(columns={"id1": "medium_id1", "id4": "medium_id4", "id5": "medium_id5"})
    return x.merge(medium[["id2", "medium_id1", "medium_id4", "medium_id5", "v2"]], on="id2", how="left")


def h2o_j4(t):
    x = t.read("x", ["id1", "id2", "id3", "id4", "id5", "id6", "v1"])
    medium = t.read("medium", ["id1", "id2", "id4", "id5", "v2"])
    medium = medium.rename(columns={"id1": "medium_id1", "id2": "medium_id2", "id4": "medium_id4"})
    return x.merge(medium[["id5", "medium_id1", "medium_id2", "medium_id4", "v2"]], on="id5")


def h2o_j5(t):
    x = t.read("x", ["id1", "id2", "id3", "id4", "id5", "id6", "v1"])
    big = t.read("big", ["id1", "id2", "id3", "id4", "id5", "id6", "v2"])
    big = big.rename(
        columns={"id1": "big_id1", "id2": "big_id2", "id4": "big_id4", "id5": "big_id5", "id6": "big_id6"}
    )
    return x.merge(big[["id3", "big_id1", "big_id2", "big_id4", "big_id5", "big_id6", "v2"]], on="id3")


QUERIES = {
    "tpch/q{}".format(n): globals()["tpch_q{}".format(n)] for n in range(1, 23)
} | {
    "h2o/q{}".format(n): globals()["h2o_q{}".format(n)] for n in range(1, 11)
} | {
    "h2o/j{}".format(n): globals()["h2o_j{}".format(n)] for n in range(1, 6)
}
