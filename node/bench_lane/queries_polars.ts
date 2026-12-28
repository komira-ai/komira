// The queries of the corpus (src/bench_corpus: tpch.mojo, h2o.mojo) written in
// nodejs-polars's lazy API: a lazy frame over `scanParquet` per table, the
// query's operators, and the lazy frame the worker collects. Each is written
// once, the way a polars user writes it, with the SQL's columns, names, order
// of columns, row order (ORDER BY) and LIMIT (README.md, "The queries").
//
// The TPC-H queries are derived from TPC-H; not comparable to published TPC-H
// results. Their parameters are those of the validation run, as in tpch.mojo.
//
// Every table is read from its Parquet file in each run, only the columns the
// query names, and a DECIMAL column is cast to Float64 when it is read.

import type { Expr, LazyDataFrame } from "nodejs-polars";

/** The `nodejs-polars` module, which the worker imports after it has set its thread count. */
export type Polars = typeof import("nodejs-polars").default;

/** A lazy frame over the named columns of a registered table. */
export type Scan = (table: string, columns: readonly string[]) => LazyDataFrame;

/** One query: the lazy frame whose collection is the answer. */
export type Query = (pl: Polars, scan: Scan) => LazyDataFrame;

/** The DECIMAL columns of the TPC-H tables (src/bench_corpus/datasets.mojo); every column name is unique across the tables. */
const DECIMAL_COLUMNS: ReadonlySet<string> = new Set([
  "c_acctbal",
  "l_discount",
  "l_extendedprice",
  "l_quantity",
  "l_tax",
  "o_totalprice",
  "p_retailprice",
  "ps_supplycost",
  "s_acctbal",
]);

/** The scan of the tables registered at `paths` (name to Parquet file): the named columns, decimals read as Float64. */
export function parquetScan(pl: Polars, paths: ReadonlyMap<string, string>): Scan {
  return (table, columns) => {
    const path = paths.get(table);
    if (path === undefined) {
      throw new Error(`the table ${table} is not registered`);
    }
    return pl.scanParquet(path).select(columns.map((c) => (DECIMAL_COLUMNS.has(c) ? pl.col(c).cast(pl.Float64) : pl.col(c))));
  };
}

/** A DATE literal from `YYYY-MM-DD`. */
function day(pl: Polars, text: string): Expr {
  const [y, m, d] = text.split("-").map(Number) as [number, number, number];
  return pl.date(y, m, d);
}

/** SQL's `sum`: NULL when no value is not NULL (polars' own sum of nothing is 0). */
function sqlSum(pl: Polars, e: Expr): Expr {
  return pl.when(e.isNotNull().sum().gt(0)).then(e.sum()).otherwise(pl.lit(null));
}

/** Net price of a line item: extendedprice * (1 - discount). */
function netPrice(pl: Polars): Expr {
  return pl.col("l_extendedprice").mul(pl.lit(1).sub(pl.col("l_discount")));
}

// ---- TPC-H ----------------------------------------------------------------

const tpchQ1: Query = (pl, scan) => {
  const col = pl.col;
  return scan("lineitem", ["l_returnflag", "l_linestatus", "l_quantity", "l_extendedprice", "l_discount", "l_tax", "l_shipdate"])
    .filter(col("l_shipdate").ltEq(day(pl, "1998-09-02")))
    .groupBy(["l_returnflag", "l_linestatus"])
    .agg(
      col("l_quantity").sum().alias("sum_qty"),
      col("l_extendedprice").sum().alias("sum_base_price"),
      netPrice(pl).sum().alias("sum_disc_price"),
      netPrice(pl).mul(pl.lit(1).add(col("l_tax"))).sum().alias("sum_charge"),
      col("l_quantity").mean().alias("avg_qty"),
      col("l_extendedprice").mean().alias("avg_price"),
      col("l_discount").mean().alias("avg_disc"),
      pl.len().alias("count_order"),
    )
    .sort(["l_returnflag", "l_linestatus"]);
};

const tpchQ2: Query = (pl, scan) => {
  const col = pl.col;
  const europe = scan("region", ["r_regionkey", "r_name"])
    .filter(col("r_name").eq(pl.lit("EUROPE")))
    .select(col("r_regionkey").alias("n_regionkey"));
  const nations = scan("nation", ["n_nationkey", "n_name", "n_regionkey"])
    .join(europe, { on: "n_regionkey" })
    .select(col("n_nationkey").alias("s_nationkey"), col("n_name"));
  const suppliers = scan("supplier", ["s_suppkey", "s_name", "s_address", "s_nationkey", "s_phone", "s_acctbal", "s_comment"]).join(nations, {
    on: "s_nationkey",
  });
  const offers = scan("partsupp", ["ps_partkey", "ps_suppkey", "ps_supplycost"])
    .rename({ ps_partkey: "p_partkey", ps_suppkey: "s_suppkey" })
    .join(suppliers, { on: "s_suppkey" });
  const cheapest = offers.groupBy("p_partkey").agg(col("ps_supplycost").min().alias("min_supplycost"));
  return scan("part", ["p_partkey", "p_mfgr", "p_size", "p_type"])
    .filter(col("p_size").eq(15).and(col("p_type").str.endsWith("BRASS")))
    .join(offers, { on: "p_partkey" })
    .join(cheapest, { on: "p_partkey" })
    .filter(col("ps_supplycost").eq(col("min_supplycost")))
    .select("s_acctbal", "s_name", "n_name", "p_partkey", "p_mfgr", "s_address", "s_phone", "s_comment")
    .sort(["s_acctbal", "n_name", "s_name", "p_partkey"], [true, false, false, false])
    .limit(100);
};

const tpchQ3: Query = (pl, scan) => {
  const col = pl.col;
  const customers = scan("customer", ["c_custkey", "c_mktsegment"])
    .filter(col("c_mktsegment").eq(pl.lit("BUILDING")))
    .select(col("c_custkey").alias("o_custkey"));
  const orders = scan("orders", ["o_orderkey", "o_custkey", "o_orderdate", "o_shippriority"])
    .filter(col("o_orderdate").lt(day(pl, "1995-03-15")))
    .join(customers, { on: "o_custkey" })
    .rename({ o_orderkey: "l_orderkey" });
  return scan("lineitem", ["l_orderkey", "l_extendedprice", "l_discount", "l_shipdate"])
    .filter(col("l_shipdate").gt(day(pl, "1995-03-15")))
    .join(orders, { on: "l_orderkey" })
    .groupBy(["l_orderkey", "o_orderdate", "o_shippriority"])
    .agg(netPrice(pl).sum().alias("revenue"))
    .select("l_orderkey", "revenue", "o_orderdate", "o_shippriority")
    .sort(["revenue", "o_orderdate"], [true, false])
    .limit(10);
};

const tpchQ4: Query = (pl, scan) => {
  const col = pl.col;
  const late = scan("lineitem", ["l_orderkey", "l_commitdate", "l_receiptdate"])
    .filter(col("l_commitdate").lt(col("l_receiptdate")))
    .select(col("l_orderkey").alias("o_orderkey"));
  return scan("orders", ["o_orderkey", "o_orderdate", "o_orderpriority"])
    .filter(col("o_orderdate").gtEq(day(pl, "1993-07-01")).and(col("o_orderdate").lt(day(pl, "1993-10-01"))))
    .join(late, { on: "o_orderkey", how: "semi" })
    .groupBy("o_orderpriority")
    .agg(pl.len().alias("order_count"))
    .sort("o_orderpriority");
};

const tpchQ5: Query = (pl, scan) => {
  const col = pl.col;
  const asia = scan("region", ["r_regionkey", "r_name"])
    .filter(col("r_name").eq(pl.lit("ASIA")))
    .select(col("r_regionkey").alias("n_regionkey"));
  const nations = scan("nation", ["n_nationkey", "n_name", "n_regionkey"])
    .join(asia, { on: "n_regionkey" })
    .select(col("n_nationkey").alias("s_nationkey"), col("n_name"));
  const suppliers = scan("supplier", ["s_suppkey", "s_nationkey"]).join(nations, { on: "s_nationkey" }).rename({ s_suppkey: "l_suppkey" });
  const customers = scan("customer", ["c_custkey", "c_nationkey"]).rename({ c_custkey: "o_custkey", c_nationkey: "s_nationkey" });
  const orders = scan("orders", ["o_orderkey", "o_custkey", "o_orderdate"])
    .filter(col("o_orderdate").gtEq(day(pl, "1994-01-01")).and(col("o_orderdate").lt(day(pl, "1995-01-01"))))
    .join(customers, { on: "o_custkey" })
    .rename({ o_orderkey: "l_orderkey" });
  return scan("lineitem", ["l_orderkey", "l_suppkey", "l_extendedprice", "l_discount"])
    .join(orders, { on: "l_orderkey" })
    .join(suppliers, { on: ["l_suppkey", "s_nationkey"] })
    .groupBy("n_name")
    .agg(netPrice(pl).sum().alias("revenue"))
    .sort("revenue", true);
};

const tpchQ6: Query = (pl, scan) => {
  const col = pl.col;
  return scan("lineitem", ["l_extendedprice", "l_discount", "l_quantity", "l_shipdate"])
    .filter(
      col("l_shipdate")
        .gtEq(day(pl, "1994-01-01"))
        .and(col("l_shipdate").lt(day(pl, "1995-01-01")))
        .and(col("l_discount").gtEq(0.05))
        .and(col("l_discount").ltEq(0.07))
        .and(col("l_quantity").lt(24)),
    )
    .select(sqlSum(pl, col("l_extendedprice").mul(col("l_discount"))).alias("revenue"));
};

const tpchQ7: Query = (pl, scan) => {
  const col = pl.col;
  const names = ["FRANCE", "GERMANY"];
  const suppliers = scan("supplier", ["s_suppkey", "s_nationkey"]).rename({ s_suppkey: "l_suppkey" });
  const supplierNations = scan("nation", ["n_nationkey", "n_name"])
    .filter(col("n_name").isIn(names))
    .select(col("n_nationkey").alias("s_nationkey"), col("n_name").alias("supp_nation"));
  const customerNations = scan("nation", ["n_nationkey", "n_name"])
    .filter(col("n_name").isIn(names))
    .select(col("n_nationkey").alias("c_nationkey"), col("n_name").alias("cust_nation"));
  const customers = scan("customer", ["c_custkey", "c_nationkey"]).rename({ c_custkey: "o_custkey" });
  const orders = scan("orders", ["o_orderkey", "o_custkey"])
    .join(customers, { on: "o_custkey" })
    .rename({ o_orderkey: "l_orderkey" });
  return scan("lineitem", ["l_orderkey", "l_suppkey", "l_extendedprice", "l_discount", "l_shipdate"])
    .filter(col("l_shipdate").gtEq(day(pl, "1995-01-01")).and(col("l_shipdate").ltEq(day(pl, "1996-12-31"))))
    .join(suppliers, { on: "l_suppkey" })
    .join(supplierNations, { on: "s_nationkey" })
    .join(orders, { on: "l_orderkey" })
    .join(customerNations, { on: "c_nationkey" })
    .filter(
      col("supp_nation")
        .eq(pl.lit("FRANCE"))
        .and(col("cust_nation").eq(pl.lit("GERMANY")))
        .or(col("supp_nation").eq(pl.lit("GERMANY")).and(col("cust_nation").eq(pl.lit("FRANCE")))),
    )
    .groupBy([col("supp_nation"), col("cust_nation"), col("l_shipdate").dt.year().alias("l_year")])
    .agg(netPrice(pl).sum().alias("revenue"))
    .sort(["supp_nation", "cust_nation", "l_year"]);
};

const tpchQ8: Query = (pl, scan) => {
  const col = pl.col;
  const parts = scan("part", ["p_partkey", "p_type"])
    .filter(col("p_type").eq(pl.lit("ECONOMY ANODIZED STEEL")))
    .select(col("p_partkey").alias("l_partkey"));
  const america = scan("region", ["r_regionkey", "r_name"])
    .filter(col("r_name").eq(pl.lit("AMERICA")))
    .select(col("r_regionkey").alias("n_regionkey"));
  const customerNations = scan("nation", ["n_nationkey", "n_regionkey"])
    .join(america, { on: "n_regionkey" })
    .select(col("n_nationkey").alias("c_nationkey"));
  const customers = scan("customer", ["c_custkey", "c_nationkey"])
    .join(customerNations, { on: "c_nationkey" })
    .select(col("c_custkey").alias("o_custkey"));
  const orders = scan("orders", ["o_orderkey", "o_custkey", "o_orderdate"])
    .filter(col("o_orderdate").gtEq(day(pl, "1995-01-01")).and(col("o_orderdate").ltEq(day(pl, "1996-12-31"))))
    .join(customers, { on: "o_custkey" })
    .rename({ o_orderkey: "l_orderkey" });
  const supplierNations = scan("nation", ["n_nationkey", "n_name"]).rename({ n_nationkey: "s_nationkey", n_name: "nation" });
  const suppliers = scan("supplier", ["s_suppkey", "s_nationkey"])
    .join(supplierNations, { on: "s_nationkey" })
    .select(col("s_suppkey").alias("l_suppkey"), col("nation"));
  const volume = netPrice(pl);
  return scan("lineitem", ["l_orderkey", "l_partkey", "l_suppkey", "l_extendedprice", "l_discount"])
    .join(parts, { on: "l_partkey", how: "semi" })
    .join(suppliers, { on: "l_suppkey" })
    .join(orders, { on: "l_orderkey" })
    .groupBy(col("o_orderdate").dt.year().alias("o_year"))
    .agg(
      pl.when(col("nation").eq(pl.lit("BRAZIL"))).then(volume).otherwise(pl.lit(0)).sum().div(volume.sum()).alias("mkt_share"),
    )
    .sort("o_year");
};

const tpchQ9: Query = (pl, scan) => {
  const col = pl.col;
  const parts = scan("part", ["p_partkey", "p_name"])
    .filter(col("p_name").str.contains("green", true))
    .select(col("p_partkey").alias("l_partkey"));
  const nations = scan("nation", ["n_nationkey", "n_name"]).rename({ n_nationkey: "s_nationkey", n_name: "nation" });
  const suppliers = scan("supplier", ["s_suppkey", "s_nationkey"])
    .join(nations, { on: "s_nationkey" })
    .select(col("s_suppkey").alias("l_suppkey"), col("nation"));
  const costs = scan("partsupp", ["ps_partkey", "ps_suppkey", "ps_supplycost"]).rename({ ps_partkey: "l_partkey", ps_suppkey: "l_suppkey" });
  const orders = scan("orders", ["o_orderkey", "o_orderdate"]).rename({ o_orderkey: "l_orderkey" });
  return scan("lineitem", ["l_orderkey", "l_partkey", "l_suppkey", "l_quantity", "l_extendedprice", "l_discount"])
    .join(parts, { on: "l_partkey", how: "semi" })
    .join(suppliers, { on: "l_suppkey" })
    .join(costs, { on: ["l_partkey", "l_suppkey"] })
    .join(orders, { on: "l_orderkey" })
    .groupBy([col("nation"), col("o_orderdate").dt.year().alias("o_year")])
    .agg(netPrice(pl).sub(col("ps_supplycost").mul(col("l_quantity"))).sum().alias("sum_profit"))
    .sort(["nation", "o_year"], [false, true]);
};

const tpchQ10: Query = (pl, scan) => {
  const col = pl.col;
  const orders = scan("orders", ["o_orderkey", "o_custkey", "o_orderdate"])
    .filter(col("o_orderdate").gtEq(day(pl, "1993-10-01")).and(col("o_orderdate").lt(day(pl, "1994-01-01"))))
    .rename({ o_orderkey: "l_orderkey", o_custkey: "c_custkey" });
  const nations = scan("nation", ["n_nationkey", "n_name"]).rename({ n_nationkey: "c_nationkey" });
  const customers = scan("customer", ["c_custkey", "c_name", "c_address", "c_nationkey", "c_phone", "c_acctbal", "c_comment"]).join(nations, {
    on: "c_nationkey",
  });
  return scan("lineitem", ["l_orderkey", "l_extendedprice", "l_discount", "l_returnflag"])
    .filter(col("l_returnflag").eq(pl.lit("R")))
    .join(orders, { on: "l_orderkey" })
    .join(customers, { on: "c_custkey" })
    .groupBy(["c_custkey", "c_name", "c_acctbal", "c_phone", "n_name", "c_address", "c_comment"])
    .agg(netPrice(pl).sum().alias("revenue"))
    .select("c_custkey", "c_name", "revenue", "c_acctbal", "n_name", "c_address", "c_phone", "c_comment")
    .sort("revenue", true)
    .limit(20);
};

const tpchQ11: Query = (pl, scan) => {
  const col = pl.col;
  const germany = scan("nation", ["n_nationkey", "n_name"])
    .filter(col("n_name").eq(pl.lit("GERMANY")))
    .select(col("n_nationkey").alias("s_nationkey"));
  const suppliers = scan("supplier", ["s_suppkey", "s_nationkey"])
    .join(germany, { on: "s_nationkey" })
    .select(col("s_suppkey").alias("ps_suppkey"));
  return scan("partsupp", ["ps_partkey", "ps_suppkey", "ps_supplycost", "ps_availqty"])
    .join(suppliers, { on: "ps_suppkey" })
    .groupBy("ps_partkey")
    .agg(col("ps_supplycost").mul(col("ps_availqty")).sum().alias("value"))
    .filter(col("value").gt(col("value").sum().mul(0.0001)))
    .sort("value", true);
};

const tpchQ12: Query = (pl, scan) => {
  const col = pl.col;
  const urgent = col("o_orderpriority").isIn(["1-URGENT", "2-HIGH"]);
  const orders = scan("orders", ["o_orderkey", "o_orderpriority"]).rename({ o_orderkey: "l_orderkey" });
  return scan("lineitem", ["l_orderkey", "l_shipmode", "l_commitdate", "l_receiptdate", "l_shipdate"])
    .filter(
      col("l_shipmode")
        .isIn(["MAIL", "SHIP"])
        .and(col("l_commitdate").lt(col("l_receiptdate")))
        .and(col("l_shipdate").lt(col("l_commitdate")))
        .and(col("l_receiptdate").gtEq(day(pl, "1994-01-01")))
        .and(col("l_receiptdate").lt(day(pl, "1995-01-01"))),
    )
    .join(orders, { on: "l_orderkey" })
    .groupBy("l_shipmode")
    .agg(
      pl.when(urgent).then(pl.lit(1)).otherwise(pl.lit(0)).sum().alias("high_line_count"),
      pl.when(urgent.not()).then(pl.lit(1)).otherwise(pl.lit(0)).sum().alias("low_line_count"),
    )
    .sort("l_shipmode");
};

const tpchQ13: Query = (pl, scan) => {
  const col = pl.col;
  const orders = scan("orders", ["o_orderkey", "o_custkey", "o_comment"])
    .filter(col("o_comment").str.contains("(?s)special.*requests").not())
    .select("o_orderkey", col("o_custkey").alias("c_custkey"));
  return scan("customer", ["c_custkey"])
    .join(orders, { on: "c_custkey", how: "left" })
    .groupBy("c_custkey")
    .agg(col("o_orderkey").isNotNull().sum().cast(pl.Int64).alias("c_count"))
    .groupBy("c_count")
    .agg(pl.len().alias("custdist"))
    .select("c_count", "custdist")
    .sort(["custdist", "c_count"], [true, true]);
};

const tpchQ14: Query = (pl, scan) => {
  const col = pl.col;
  const parts = scan("part", ["p_partkey", "p_type"]).rename({ p_partkey: "l_partkey" });
  const revenue = netPrice(pl);
  return scan("lineitem", ["l_partkey", "l_extendedprice", "l_discount", "l_shipdate"])
    .filter(col("l_shipdate").gtEq(day(pl, "1995-09-01")).and(col("l_shipdate").lt(day(pl, "1995-10-01"))))
    .join(parts, { on: "l_partkey" })
    .select(
      sqlSum(pl, pl.when(col("p_type").str.startsWith("PROMO")).then(revenue).otherwise(pl.lit(0)))
        .mul(100)
        .div(sqlSum(pl, revenue))
        .alias("promo_revenue"),
    );
};

const tpchQ15: Query = (pl, scan) => {
  const col = pl.col;
  const revenue0 = scan("lineitem", ["l_suppkey", "l_extendedprice", "l_discount", "l_shipdate"])
    .filter(col("l_shipdate").gtEq(day(pl, "1996-01-01")).and(col("l_shipdate").lt(day(pl, "1996-04-01"))))
    .groupBy("l_suppkey")
    .agg(netPrice(pl).sum().alias("total_revenue"))
    .rename({ l_suppkey: "s_suppkey" });
  return scan("supplier", ["s_suppkey", "s_name", "s_address", "s_phone"])
    .join(revenue0, { on: "s_suppkey" })
    .filter(col("total_revenue").eq(col("total_revenue").max()))
    .select("s_suppkey", "s_name", "s_address", "s_phone", "total_revenue")
    .sort("s_suppkey");
};

const tpchQ16: Query = (pl, scan) => {
  const col = pl.col;
  const complaints = scan("supplier", ["s_suppkey", "s_comment"])
    .filter(col("s_comment").str.contains("(?s)Customer.*Complaints"))
    .select(col("s_suppkey").alias("ps_suppkey"));
  const parts = scan("part", ["p_partkey", "p_brand", "p_type", "p_size"])
    .filter(
      col("p_brand")
        .neq(pl.lit("Brand#45"))
        .and(col("p_type").str.startsWith("MEDIUM POLISHED").not())
        .and(col("p_size").isIn([49, 14, 23, 45, 19, 3, 36, 9])),
    )
    .rename({ p_partkey: "ps_partkey" });
  return scan("partsupp", ["ps_partkey", "ps_suppkey"])
    .join(parts, { on: "ps_partkey" })
    .join(complaints, { on: "ps_suppkey", how: "anti" })
    .groupBy(["p_brand", "p_type", "p_size"])
    .agg(col("ps_suppkey").nUnique().alias("supplier_cnt"))
    .sort(["supplier_cnt", "p_brand", "p_type", "p_size"], [true, false, false, false]);
};

const tpchQ17: Query = (pl, scan) => {
  const col = pl.col;
  const parts = scan("part", ["p_partkey", "p_brand", "p_container"])
    .filter(col("p_brand").eq(pl.lit("Brand#23")).and(col("p_container").eq(pl.lit("MED BOX"))))
    .select(col("p_partkey").alias("l_partkey"));
  return scan("lineitem", ["l_partkey", "l_quantity", "l_extendedprice"])
    .join(parts, { on: "l_partkey", how: "semi" })
    .filter(col("l_quantity").lt(col("l_quantity").mean().over("l_partkey").mul(0.2)))
    .select(sqlSum(pl, col("l_extendedprice")).div(7.0).alias("avg_yearly"));
};

const tpchQ18: Query = (pl, scan) => {
  const col = pl.col;
  const big = scan("lineitem", ["l_orderkey", "l_quantity"])
    .groupBy("l_orderkey")
    .agg(col("l_quantity").sum().alias("sum(l_quantity)"))
    .filter(col("sum(l_quantity)").gt(300))
    .rename({ l_orderkey: "o_orderkey" });
  const customers = scan("customer", ["c_custkey", "c_name"]).rename({ c_custkey: "o_custkey" });
  return scan("orders", ["o_orderkey", "o_custkey", "o_orderdate", "o_totalprice"])
    .join(big, { on: "o_orderkey" })
    .join(customers, { on: "o_custkey" })
    .rename({ o_custkey: "c_custkey" })
    .select("c_name", "c_custkey", "o_orderkey", "o_orderdate", "o_totalprice", "sum(l_quantity)")
    .sort(["o_totalprice", "o_orderdate"], [true, false])
    .limit(100);
};

const tpchQ19: Query = (pl, scan) => {
  const col = pl.col;
  const parts = scan("part", ["p_partkey", "p_brand", "p_container", "p_size"]).rename({ p_partkey: "l_partkey" });
  const group = (brand: string, containers: string[], low: number, maxSize: number): Expr =>
    col("p_brand")
      .eq(pl.lit(brand))
      .and(col("p_container").isIn(containers))
      .and(col("l_quantity").gtEq(low))
      .and(col("l_quantity").ltEq(low + 10))
      .and(col("p_size").gtEq(1))
      .and(col("p_size").ltEq(maxSize));
  return scan("lineitem", ["l_partkey", "l_quantity", "l_extendedprice", "l_discount", "l_shipmode", "l_shipinstruct"])
    .filter(col("l_shipmode").isIn(["AIR", "AIR REG"]).and(col("l_shipinstruct").eq(pl.lit("DELIVER IN PERSON"))))
    .join(parts, { on: "l_partkey" })
    .filter(
      group("Brand#12", ["SM CASE", "SM BOX", "SM PACK", "SM PKG"], 1, 5)
        .or(group("Brand#23", ["MED BAG", "MED BOX", "MED PKG", "MED PACK"], 10, 10))
        .or(group("Brand#34", ["LG CASE", "LG BOX", "LG PACK", "LG PKG"], 20, 15)),
    )
    .select(sqlSum(pl, netPrice(pl)).alias("revenue"));
};

const tpchQ20: Query = (pl, scan) => {
  const col = pl.col;
  const forest = scan("part", ["p_partkey", "p_name"])
    .filter(col("p_name").str.startsWith("forest"))
    .select(col("p_partkey").alias("ps_partkey"));
  const shipped = scan("lineitem", ["l_partkey", "l_suppkey", "l_quantity", "l_shipdate"])
    .filter(col("l_shipdate").gtEq(day(pl, "1994-01-01")).and(col("l_shipdate").lt(day(pl, "1995-01-01"))))
    .groupBy(["l_partkey", "l_suppkey"])
    .agg(col("l_quantity").sum().mul(0.5).alias("half_shipped"))
    .rename({ l_partkey: "ps_partkey", l_suppkey: "s_suppkey" });
  const stocked = scan("partsupp", ["ps_partkey", "ps_suppkey", "ps_availqty"])
    .join(forest, { on: "ps_partkey", how: "semi" })
    .rename({ ps_suppkey: "s_suppkey" })
    .join(shipped, { on: ["ps_partkey", "s_suppkey"] })
    .filter(col("ps_availqty").gt(col("half_shipped")))
    .select("s_suppkey");
  const canada = scan("nation", ["n_nationkey", "n_name"])
    .filter(col("n_name").eq(pl.lit("CANADA")))
    .select(col("n_nationkey").alias("s_nationkey"));
  return scan("supplier", ["s_suppkey", "s_name", "s_address", "s_nationkey"])
    .join(canada, { on: "s_nationkey" })
    .join(stocked, { on: "s_suppkey", how: "semi" })
    .select("s_name", "s_address")
    .sort("s_name");
};

const tpchQ21: Query = (pl, scan) => {
  const col = pl.col;
  const late = col("l_receiptdate").gt(col("l_commitdate"));
  const lineitem = scan("lineitem", ["l_orderkey", "l_suppkey", "l_commitdate", "l_receiptdate"]);
  const orderSuppliers = lineitem
    .groupBy("l_orderkey")
    .agg(col("l_suppkey").nUnique().alias("suppliers"), col("l_suppkey").filter(late).nUnique().alias("late_suppliers"));
  const finished = scan("orders", ["o_orderkey", "o_orderstatus"])
    .filter(col("o_orderstatus").eq(pl.lit("F")))
    .select(col("o_orderkey").alias("l_orderkey"));
  const saudi = scan("nation", ["n_nationkey", "n_name"])
    .filter(col("n_name").eq(pl.lit("SAUDI ARABIA")))
    .select(col("n_nationkey").alias("s_nationkey"));
  const suppliers = scan("supplier", ["s_suppkey", "s_name", "s_nationkey"])
    .join(saudi, { on: "s_nationkey" })
    .select(col("s_suppkey").alias("l_suppkey"), col("s_name"));
  return lineitem
    .filter(late)
    .join(finished, { on: "l_orderkey", how: "semi" })
    .join(suppliers, { on: "l_suppkey" })
    .join(orderSuppliers, { on: "l_orderkey" })
    .filter(col("suppliers").gt(1).and(col("late_suppliers").eq(1)))
    .groupBy("s_name")
    .agg(pl.len().alias("numwait"))
    .sort(["numwait", "s_name"], [true, false])
    .limit(100);
};

const tpchQ22: Query = (pl, scan) => {
  const col = pl.col;
  const ordered = scan("orders", ["o_custkey"]).select(col("o_custkey").alias("c_custkey"));
  const customers = scan("customer", ["c_custkey", "c_phone", "c_acctbal"])
    .select(col("c_custkey"), col("c_phone").str.slice(0, 2).alias("cntrycode"), col("c_acctbal"))
    .filter(col("cntrycode").isIn(["13", "31", "23", "29", "30", "18", "17"]));
  return customers
    .filter(col("c_acctbal").gt(col("c_acctbal").filter(col("c_acctbal").gt(0)).mean()))
    .join(ordered, { on: "c_custkey", how: "anti" })
    .groupBy("cntrycode")
    .agg(pl.len().alias("numcust"), col("c_acctbal").sum().alias("totacctbal"))
    .sort("cntrycode");
};

// ---- h2o groupby -----------------------------------------------------------

const h2oQ1: Query = (pl, scan) =>
  scan("x", ["id1", "v1"])
    .groupBy("id1")
    .agg(sqlSum(pl, pl.col("v1").cast(pl.Int64)).alias("v1"));

const h2oQ2: Query = (pl, scan) =>
  scan("x", ["id1", "id2", "v1"])
    .groupBy(["id1", "id2"])
    .agg(sqlSum(pl, pl.col("v1").cast(pl.Int64)).alias("v1"));

const h2oQ3: Query = (pl, scan) =>
  scan("x", ["id3", "v1", "v3"])
    .groupBy("id3")
    .agg(sqlSum(pl, pl.col("v1").cast(pl.Int64)).alias("v1"), pl.col("v3").mean().alias("v3"));

const h2oQ4: Query = (pl, scan) =>
  scan("x", ["id4", "v1", "v2", "v3"])
    .groupBy("id4")
    .agg(pl.col("v1").mean().alias("v1"), pl.col("v2").mean().alias("v2"), pl.col("v3").mean().alias("v3"));

const h2oQ5: Query = (pl, scan) =>
  scan("x", ["id6", "v1", "v2", "v3"])
    .groupBy("id6")
    .agg(
      sqlSum(pl, pl.col("v1").cast(pl.Int64)).alias("v1"),
      sqlSum(pl, pl.col("v2").cast(pl.Int64)).alias("v2"),
      sqlSum(pl, pl.col("v3")).alias("v3"),
    );

const h2oQ6: Query = (pl, scan) =>
  scan("x", ["id4", "id5", "v3"])
    .groupBy(["id4", "id5"])
    .agg(pl.col("v3").median().alias("median_v3"), pl.col("v3").std().alias("sd_v3"));

const h2oQ7: Query = (pl, scan) =>
  scan("x", ["id3", "v1", "v2"])
    .groupBy("id3")
    .agg(pl.col("v1").max().sub(pl.col("v2").min()).alias("range_v1_v2"));

const h2oQ8: Query = (pl, scan) =>
  scan("x", ["id6", "v3"])
    .filter(pl.col("v3").isNotNull())
    .groupBy("id6")
    .agg(pl.col("v3").sort(true).head(2).alias("largest2_v3"))
    .explode("largest2_v3");

const h2oQ9: Query = (pl, scan) =>
  scan("x", ["id2", "id4", "v1", "v2"])
    .groupBy(["id2", "id4"])
    .agg(
      // SQL's corr is NULL when no row has both values, polars' is NaN.
      pl
        .when(pl.col("v1").isNotNull().and(pl.col("v2").isNotNull()).sum().gt(0))
        .then(pl.pearsonCorr("v1", "v2").pow(2))
        .otherwise(pl.lit(null))
        .alias("r2"),
    );

const h2oQ10: Query = (pl, scan) =>
  scan("x", ["id1", "id2", "id3", "id4", "id5", "id6", "v3"])
    .groupBy(["id1", "id2", "id3", "id4", "id5", "id6"])
    .agg(sqlSum(pl, pl.col("v3")).alias("v3"), pl.len().alias("count"));

// ---- h2o join --------------------------------------------------------------

const X_COLUMNS = ["id1", "id2", "id3", "id4", "id5", "id6", "v1"];

const h2oJ1: Query = (pl, scan) =>
  scan("x", X_COLUMNS)
    .join(scan("small", ["id1", "id4", "v2"]).rename({ id4: "small_id4" }), { on: "id1" })
    .select(...X_COLUMNS, "small_id4", "v2");

const h2oJ2: Query = (pl, scan) =>
  scan("x", X_COLUMNS)
    .join(scan("medium", ["id2", "id1", "id4", "id5", "v2"]).rename({ id1: "medium_id1", id4: "medium_id4", id5: "medium_id5" }), { on: "id2" })
    .select(...X_COLUMNS, "medium_id1", "medium_id4", "medium_id5", "v2");

const h2oJ3: Query = (pl, scan) =>
  scan("x", X_COLUMNS)
    .join(scan("medium", ["id2", "id1", "id4", "id5", "v2"]).rename({ id1: "medium_id1", id4: "medium_id4", id5: "medium_id5" }), {
      on: "id2",
      how: "left",
    })
    .select(...X_COLUMNS, "medium_id1", "medium_id4", "medium_id5", "v2");

const h2oJ4: Query = (pl, scan) =>
  scan("x", X_COLUMNS)
    .join(scan("medium", ["id5", "id1", "id2", "id4", "v2"]).rename({ id1: "medium_id1", id2: "medium_id2", id4: "medium_id4" }), { on: "id5" })
    .select(...X_COLUMNS, "medium_id1", "medium_id2", "medium_id4", "v2");

const h2oJ5: Query = (pl, scan) =>
  scan("x", X_COLUMNS)
    .join(
      scan("big", ["id3", "id1", "id2", "id4", "id5", "id6", "v2"]).rename({
        id1: "big_id1",
        id2: "big_id2",
        id4: "big_id4",
        id5: "big_id5",
        id6: "big_id6",
      }),
      { on: "id3" },
    )
    .select(...X_COLUMNS, "big_id1", "big_id2", "big_id4", "big_id5", "big_id6", "v2");

/** The queries by corpus key. */
export const QUERIES: Readonly<Record<string, Query>> = {
  "h2o/j1": h2oJ1,
  "h2o/j2": h2oJ2,
  "h2o/j3": h2oJ3,
  "h2o/j4": h2oJ4,
  "h2o/j5": h2oJ5,
  "h2o/q1": h2oQ1,
  "h2o/q10": h2oQ10,
  "h2o/q2": h2oQ2,
  "h2o/q3": h2oQ3,
  "h2o/q4": h2oQ4,
  "h2o/q5": h2oQ5,
  "h2o/q6": h2oQ6,
  "h2o/q7": h2oQ7,
  "h2o/q8": h2oQ8,
  "h2o/q9": h2oQ9,
  "tpch/q1": tpchQ1,
  "tpch/q10": tpchQ10,
  "tpch/q11": tpchQ11,
  "tpch/q12": tpchQ12,
  "tpch/q13": tpchQ13,
  "tpch/q14": tpchQ14,
  "tpch/q15": tpchQ15,
  "tpch/q16": tpchQ16,
  "tpch/q17": tpchQ17,
  "tpch/q18": tpchQ18,
  "tpch/q19": tpchQ19,
  "tpch/q2": tpchQ2,
  "tpch/q20": tpchQ20,
  "tpch/q21": tpchQ21,
  "tpch/q22": tpchQ22,
  "tpch/q3": tpchQ3,
  "tpch/q4": tpchQ4,
  "tpch/q5": tpchQ5,
  "tpch/q6": tpchQ6,
  "tpch/q7": tpchQ7,
  "tpch/q8": tpchQ8,
  "tpch/q9": tpchQ9,
};
