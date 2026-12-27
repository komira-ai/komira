// The queries of the corpus (src/bench_corpus: tpch.mojo, h2o.mojo) written in
// komira's TypeScript lazy frame, the same programs as queries_polars.ts: a lazy
// frame over `scanParquet` per table, the query's operators, and the lazy frame
// the worker collects. The frame has nodejs-polars's names, so most bodies are
// the polars ones; where it has no verb the program says the same with the
// operators it has (a rename is an alias, the largest two of a group are the
// first two rows of a window, a correlation is its sums). Each is written once,
// with the SQL's columns, names, order of columns, row order (ORDER BY) and
// LIMIT (README.md, "The queries").
//
// The TPC-H queries are derived from TPC-H; not comparable to published TPC-H
// results. Their parameters are those of the validation run, as in tpch.mojo.
//
// Every table is read from its Parquet file in each run, only the columns the
// query names, and a DECIMAL column is cast to Float64 when it is read.

import type { Expr, LazyDataFrame, Session } from "@komira-ai/komira";

/** The `@komira-ai/komira` module, which the worker imports. */
export type Komira = typeof import("@komira-ai/komira");

/** The names a scan gives columns: the column's name in the file, then its name in the frame. */
export type Renames = Readonly<Record<string, string>>;

/** A lazy frame over the named columns of a registered table, some of them under other names. */
export type Scan = (table: string, columns: readonly string[], renames?: Renames) => LazyDataFrame;

/** One query: the lazy frame whose collection is the answer. */
export type Query = (k: Komira, scan: Scan) => LazyDataFrame;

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

/**
 * The scan of the tables registered at `paths` (name to Parquet file) on
 * `session`: the named columns, decimals read as Float64, each under its name
 * in `renames` when it has one.
 */
export function parquetScan(k: Komira, session: Session, paths: ReadonlyMap<string, string>): Scan {
  return (table, columns, renames = {}) => {
    const path = paths.get(table);
    if (path === undefined) {
      throw new Error(`the table ${table} is not registered`);
    }
    return k.scanParquet(path, { session }).select(
      columns.map((c) => {
        const read = DECIMAL_COLUMNS.has(c) ? k.col(c).cast(k.DataType.Float64) : k.col(c);
        return Object.hasOwn(renames, c) ? read.alias(renames[c] as string) : read;
      }),
    );
  };
}

/** A DATE literal from `YYYY-MM-DD`. */
function day(k: Komira, text: string): Expr {
  const [y, m, d] = text.split("-").map(Number) as [number, number, number];
  return k.date(y, m, d);
}

/** SQL's `sum`: NULL when no value is not NULL (the frame's own sum of nothing is 0). */
function sqlSum(k: Komira, e: Expr): Expr {
  return k.when(e.isNotNull().sum().gt(0)).then(e.sum()).otherwise(k.lit(null));
}

/** Net price of a line item: extendedprice * (1 - discount). */
function netPrice(k: Komira): Expr {
  return k.col("l_extendedprice").mul(k.lit(1).sub(k.col("l_discount")));
}

// ---- TPC-H ----------------------------------------------------------------

const tpchQ1: Query = (k, scan) => {
  const col = k.col;
  return scan("lineitem", ["l_returnflag", "l_linestatus", "l_quantity", "l_extendedprice", "l_discount", "l_tax", "l_shipdate"])
    .filter(col("l_shipdate").ltEq(day(k, "1998-09-02")))
    .groupBy(["l_returnflag", "l_linestatus"])
    .agg(
      col("l_quantity").sum().alias("sum_qty"),
      col("l_extendedprice").sum().alias("sum_base_price"),
      netPrice(k).sum().alias("sum_disc_price"),
      netPrice(k).mul(k.lit(1).add(col("l_tax"))).sum().alias("sum_charge"),
      col("l_quantity").mean().alias("avg_qty"),
      col("l_extendedprice").mean().alias("avg_price"),
      col("l_discount").mean().alias("avg_disc"),
      k.len().alias("count_order"),
    )
    .sort(["l_returnflag", "l_linestatus"]);
};

const tpchQ2: Query = (k, scan) => {
  const col = k.col;
  const europe = scan("region", ["r_regionkey", "r_name"])
    .filter(col("r_name").eq(k.lit("EUROPE")))
    .select(col("r_regionkey").alias("n_regionkey"));
  const nations = scan("nation", ["n_nationkey", "n_name", "n_regionkey"])
    .join(europe, { on: "n_regionkey" })
    .select(col("n_nationkey").alias("s_nationkey"), col("n_name"));
  const suppliers = scan("supplier", ["s_suppkey", "s_name", "s_address", "s_nationkey", "s_phone", "s_acctbal", "s_comment"]).join(nations, {
    on: "s_nationkey",
  });
  const offers = scan("partsupp", ["ps_partkey", "ps_suppkey", "ps_supplycost"], { ps_partkey: "p_partkey", ps_suppkey: "s_suppkey" })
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

const tpchQ3: Query = (k, scan) => {
  const col = k.col;
  const customers = scan("customer", ["c_custkey", "c_mktsegment"])
    .filter(col("c_mktsegment").eq(k.lit("BUILDING")))
    .select(col("c_custkey").alias("o_custkey"));
  const orders = scan("orders", ["o_orderkey", "o_custkey", "o_orderdate", "o_shippriority"], { o_orderkey: "l_orderkey" })
    .filter(col("o_orderdate").lt(day(k, "1995-03-15")))
    .join(customers, { on: "o_custkey" });
  return scan("lineitem", ["l_orderkey", "l_extendedprice", "l_discount", "l_shipdate"])
    .filter(col("l_shipdate").gt(day(k, "1995-03-15")))
    .join(orders, { on: "l_orderkey" })
    .groupBy(["l_orderkey", "o_orderdate", "o_shippriority"])
    .agg(netPrice(k).sum().alias("revenue"))
    .select("l_orderkey", "revenue", "o_orderdate", "o_shippriority")
    .sort(["revenue", "o_orderdate"], [true, false])
    .limit(10);
};

const tpchQ4: Query = (k, scan) => {
  const col = k.col;
  const late = scan("lineitem", ["l_orderkey", "l_commitdate", "l_receiptdate"])
    .filter(col("l_commitdate").lt(col("l_receiptdate")))
    .select(col("l_orderkey").alias("o_orderkey"));
  return scan("orders", ["o_orderkey", "o_orderdate", "o_orderpriority"])
    .filter(col("o_orderdate").gtEq(day(k, "1993-07-01")).and(col("o_orderdate").lt(day(k, "1993-10-01"))))
    .join(late, { on: "o_orderkey", how: "semi" })
    .groupBy("o_orderpriority")
    .agg(k.len().alias("order_count"))
    .sort("o_orderpriority");
};

const tpchQ5: Query = (k, scan) => {
  const col = k.col;
  const asia = scan("region", ["r_regionkey", "r_name"])
    .filter(col("r_name").eq(k.lit("ASIA")))
    .select(col("r_regionkey").alias("n_regionkey"));
  const nations = scan("nation", ["n_nationkey", "n_name", "n_regionkey"])
    .join(asia, { on: "n_regionkey" })
    .select(col("n_nationkey").alias("s_nationkey"), col("n_name"));
  const suppliers = scan("supplier", ["s_suppkey", "s_nationkey"], { s_suppkey: "l_suppkey" }).join(nations, { on: "s_nationkey" });
  const customers = scan("customer", ["c_custkey", "c_nationkey"], { c_custkey: "o_custkey", c_nationkey: "s_nationkey" });
  const orders = scan("orders", ["o_orderkey", "o_custkey", "o_orderdate"], { o_orderkey: "l_orderkey" })
    .filter(col("o_orderdate").gtEq(day(k, "1994-01-01")).and(col("o_orderdate").lt(day(k, "1995-01-01"))))
    .join(customers, { on: "o_custkey" });
  return scan("lineitem", ["l_orderkey", "l_suppkey", "l_extendedprice", "l_discount"])
    .join(orders, { on: "l_orderkey" })
    .join(suppliers, { on: ["l_suppkey", "s_nationkey"] })
    .groupBy("n_name")
    .agg(netPrice(k).sum().alias("revenue"))
    .sort("revenue", true);
};

const tpchQ6: Query = (k, scan) => {
  const col = k.col;
  return scan("lineitem", ["l_extendedprice", "l_discount", "l_quantity", "l_shipdate"])
    .filter(
      col("l_shipdate")
        .gtEq(day(k, "1994-01-01"))
        .and(col("l_shipdate").lt(day(k, "1995-01-01")))
        .and(col("l_discount").gtEq(0.05))
        .and(col("l_discount").ltEq(0.07))
        .and(col("l_quantity").lt(24)),
    )
    .select(sqlSum(k, col("l_extendedprice").mul(col("l_discount"))).alias("revenue"));
};

const tpchQ7: Query = (k, scan) => {
  const col = k.col;
  const names = ["FRANCE", "GERMANY"];
  const suppliers = scan("supplier", ["s_suppkey", "s_nationkey"], { s_suppkey: "l_suppkey" });
  const supplierNations = scan("nation", ["n_nationkey", "n_name"])
    .filter(col("n_name").isIn(names))
    .select(col("n_nationkey").alias("s_nationkey"), col("n_name").alias("supp_nation"));
  const customerNations = scan("nation", ["n_nationkey", "n_name"])
    .filter(col("n_name").isIn(names))
    .select(col("n_nationkey").alias("c_nationkey"), col("n_name").alias("cust_nation"));
  const customers = scan("customer", ["c_custkey", "c_nationkey"], { c_custkey: "o_custkey" });
  const orders = scan("orders", ["o_orderkey", "o_custkey"], { o_orderkey: "l_orderkey" })
    .join(customers, { on: "o_custkey" });
  return scan("lineitem", ["l_orderkey", "l_suppkey", "l_extendedprice", "l_discount", "l_shipdate"])
    .filter(col("l_shipdate").gtEq(day(k, "1995-01-01")).and(col("l_shipdate").ltEq(day(k, "1996-12-31"))))
    .join(suppliers, { on: "l_suppkey" })
    .join(supplierNations, { on: "s_nationkey" })
    .join(orders, { on: "l_orderkey" })
    .join(customerNations, { on: "c_nationkey" })
    .filter(
      col("supp_nation")
        .eq(k.lit("FRANCE"))
        .and(col("cust_nation").eq(k.lit("GERMANY")))
        .or(col("supp_nation").eq(k.lit("GERMANY")).and(col("cust_nation").eq(k.lit("FRANCE")))),
    )
    .groupBy([col("supp_nation"), col("cust_nation"), col("l_shipdate").dt.year().alias("l_year")])
    .agg(netPrice(k).sum().alias("revenue"))
    .sort(["supp_nation", "cust_nation", "l_year"]);
};

const tpchQ8: Query = (k, scan) => {
  const col = k.col;
  const parts = scan("part", ["p_partkey", "p_type"])
    .filter(col("p_type").eq(k.lit("ECONOMY ANODIZED STEEL")))
    .select(col("p_partkey").alias("l_partkey"));
  const america = scan("region", ["r_regionkey", "r_name"])
    .filter(col("r_name").eq(k.lit("AMERICA")))
    .select(col("r_regionkey").alias("n_regionkey"));
  const customerNations = scan("nation", ["n_nationkey", "n_regionkey"])
    .join(america, { on: "n_regionkey" })
    .select(col("n_nationkey").alias("c_nationkey"));
  const customers = scan("customer", ["c_custkey", "c_nationkey"])
    .join(customerNations, { on: "c_nationkey" })
    .select(col("c_custkey").alias("o_custkey"));
  const orders = scan("orders", ["o_orderkey", "o_custkey", "o_orderdate"], { o_orderkey: "l_orderkey" })
    .filter(col("o_orderdate").gtEq(day(k, "1995-01-01")).and(col("o_orderdate").ltEq(day(k, "1996-12-31"))))
    .join(customers, { on: "o_custkey" });
  const supplierNations = scan("nation", ["n_nationkey", "n_name"], { n_nationkey: "s_nationkey", n_name: "nation" });
  const suppliers = scan("supplier", ["s_suppkey", "s_nationkey"])
    .join(supplierNations, { on: "s_nationkey" })
    .select(col("s_suppkey").alias("l_suppkey"), col("nation"));
  const volume = netPrice(k);
  return scan("lineitem", ["l_orderkey", "l_partkey", "l_suppkey", "l_extendedprice", "l_discount"])
    .join(parts, { on: "l_partkey", how: "semi" })
    .join(suppliers, { on: "l_suppkey" })
    .join(orders, { on: "l_orderkey" })
    .groupBy(col("o_orderdate").dt.year().alias("o_year"))
    .agg(
      k.when(col("nation").eq(k.lit("BRAZIL"))).then(volume).otherwise(k.lit(0)).sum().div(volume.sum()).alias("mkt_share"),
    )
    .sort("o_year");
};

const tpchQ9: Query = (k, scan) => {
  const col = k.col;
  const parts = scan("part", ["p_partkey", "p_name"])
    .filter(col("p_name").str.contains("green", true))
    .select(col("p_partkey").alias("l_partkey"));
  const nations = scan("nation", ["n_nationkey", "n_name"], { n_nationkey: "s_nationkey", n_name: "nation" });
  const suppliers = scan("supplier", ["s_suppkey", "s_nationkey"])
    .join(nations, { on: "s_nationkey" })
    .select(col("s_suppkey").alias("l_suppkey"), col("nation"));
  const costs = scan("partsupp", ["ps_partkey", "ps_suppkey", "ps_supplycost"], { ps_partkey: "l_partkey", ps_suppkey: "l_suppkey" });
  const orders = scan("orders", ["o_orderkey", "o_orderdate"], { o_orderkey: "l_orderkey" });
  return scan("lineitem", ["l_orderkey", "l_partkey", "l_suppkey", "l_quantity", "l_extendedprice", "l_discount"])
    .join(parts, { on: "l_partkey", how: "semi" })
    .join(suppliers, { on: "l_suppkey" })
    .join(costs, { on: ["l_partkey", "l_suppkey"] })
    .join(orders, { on: "l_orderkey" })
    .groupBy([col("nation"), col("o_orderdate").dt.year().alias("o_year")])
    .agg(netPrice(k).sub(col("ps_supplycost").mul(col("l_quantity"))).sum().alias("sum_profit"))
    .sort(["nation", "o_year"], [false, true]);
};

const tpchQ10: Query = (k, scan) => {
  const col = k.col;
  const orders = scan("orders", ["o_orderkey", "o_custkey", "o_orderdate"], { o_orderkey: "l_orderkey", o_custkey: "c_custkey" }).filter(
    col("o_orderdate").gtEq(day(k, "1993-10-01")).and(col("o_orderdate").lt(day(k, "1994-01-01"))),
  );
  const nations = scan("nation", ["n_nationkey", "n_name"], { n_nationkey: "c_nationkey" });
  const customers = scan("customer", ["c_custkey", "c_name", "c_address", "c_nationkey", "c_phone", "c_acctbal", "c_comment"]).join(nations, {
    on: "c_nationkey",
  });
  return scan("lineitem", ["l_orderkey", "l_extendedprice", "l_discount", "l_returnflag"])
    .filter(col("l_returnflag").eq(k.lit("R")))
    .join(orders, { on: "l_orderkey" })
    .join(customers, { on: "c_custkey" })
    .groupBy(["c_custkey", "c_name", "c_acctbal", "c_phone", "n_name", "c_address", "c_comment"])
    .agg(netPrice(k).sum().alias("revenue"))
    .select("c_custkey", "c_name", "revenue", "c_acctbal", "n_name", "c_address", "c_phone", "c_comment")
    .sort("revenue", true)
    .limit(20);
};

const tpchQ11: Query = (k, scan) => {
  const col = k.col;
  const germany = scan("nation", ["n_nationkey", "n_name"])
    .filter(col("n_name").eq(k.lit("GERMANY")))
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

const tpchQ12: Query = (k, scan) => {
  const col = k.col;
  const urgent = col("o_orderpriority").isIn(["1-URGENT", "2-HIGH"]);
  const orders = scan("orders", ["o_orderkey", "o_orderpriority"], { o_orderkey: "l_orderkey" });
  return scan("lineitem", ["l_orderkey", "l_shipmode", "l_commitdate", "l_receiptdate", "l_shipdate"])
    .filter(
      col("l_shipmode")
        .isIn(["MAIL", "SHIP"])
        .and(col("l_commitdate").lt(col("l_receiptdate")))
        .and(col("l_shipdate").lt(col("l_commitdate")))
        .and(col("l_receiptdate").gtEq(day(k, "1994-01-01")))
        .and(col("l_receiptdate").lt(day(k, "1995-01-01"))),
    )
    .join(orders, { on: "l_orderkey" })
    .groupBy("l_shipmode")
    .agg(
      k.when(urgent).then(k.lit(1)).otherwise(k.lit(0)).sum().alias("high_line_count"),
      k.when(urgent.not()).then(k.lit(1)).otherwise(k.lit(0)).sum().alias("low_line_count"),
    )
    .sort("l_shipmode");
};

const tpchQ13: Query = (k, scan) => {
  const col = k.col;
  const orders = scan("orders", ["o_orderkey", "o_custkey", "o_comment"])
    .filter(col("o_comment").str.contains("(?s)special.*requests").not())
    .select("o_orderkey", col("o_custkey").alias("c_custkey"));
  return scan("customer", ["c_custkey"])
    .join(orders, { on: "c_custkey", how: "left" })
    .groupBy("c_custkey")
    .agg(col("o_orderkey").isNotNull().sum().cast(k.DataType.Int64).alias("c_count"))
    .groupBy("c_count")
    .agg(k.len().alias("custdist"))
    .select("c_count", "custdist")
    .sort(["custdist", "c_count"], [true, true]);
};

const tpchQ14: Query = (k, scan) => {
  const col = k.col;
  const parts = scan("part", ["p_partkey", "p_type"], { p_partkey: "l_partkey" });
  const revenue = netPrice(k);
  return scan("lineitem", ["l_partkey", "l_extendedprice", "l_discount", "l_shipdate"])
    .filter(col("l_shipdate").gtEq(day(k, "1995-09-01")).and(col("l_shipdate").lt(day(k, "1995-10-01"))))
    .join(parts, { on: "l_partkey" })
    .select(
      sqlSum(k, k.when(col("p_type").str.startsWith("PROMO")).then(revenue).otherwise(k.lit(0)))
        .mul(100)
        .div(sqlSum(k, revenue))
        .alias("promo_revenue"),
    );
};

const tpchQ15: Query = (k, scan) => {
  const col = k.col;
  const revenue0 = scan("lineitem", ["l_suppkey", "l_extendedprice", "l_discount", "l_shipdate"])
    .filter(col("l_shipdate").gtEq(day(k, "1996-01-01")).and(col("l_shipdate").lt(day(k, "1996-04-01"))))
    .groupBy(col("l_suppkey").alias("s_suppkey"))
    .agg(netPrice(k).sum().alias("total_revenue"));
  return scan("supplier", ["s_suppkey", "s_name", "s_address", "s_phone"])
    .join(revenue0, { on: "s_suppkey" })
    .filter(col("total_revenue").eq(col("total_revenue").max()))
    .select("s_suppkey", "s_name", "s_address", "s_phone", "total_revenue")
    .sort("s_suppkey");
};

const tpchQ16: Query = (k, scan) => {
  const col = k.col;
  const complaints = scan("supplier", ["s_suppkey", "s_comment"])
    .filter(col("s_comment").str.contains("(?s)Customer.*Complaints"))
    .select(col("s_suppkey").alias("ps_suppkey"));
  const parts = scan("part", ["p_partkey", "p_brand", "p_type", "p_size"], { p_partkey: "ps_partkey" })
    .filter(
      col("p_brand")
        .neq(k.lit("Brand#45"))
        .and(col("p_type").str.startsWith("MEDIUM POLISHED").not())
        .and(col("p_size").isIn([49, 14, 23, 45, 19, 3, 36, 9])),
    );
  return scan("partsupp", ["ps_partkey", "ps_suppkey"])
    .join(parts, { on: "ps_partkey" })
    .join(complaints, { on: "ps_suppkey", how: "anti" })
    .groupBy(["p_brand", "p_type", "p_size"])
    .agg(col("ps_suppkey").nUnique().alias("supplier_cnt"))
    .sort(["supplier_cnt", "p_brand", "p_type", "p_size"], [true, false, false, false]);
};

const tpchQ17: Query = (k, scan) => {
  const col = k.col;
  const parts = scan("part", ["p_partkey", "p_brand", "p_container"])
    .filter(col("p_brand").eq(k.lit("Brand#23")).and(col("p_container").eq(k.lit("MED BOX"))))
    .select(col("p_partkey").alias("l_partkey"));
  return scan("lineitem", ["l_partkey", "l_quantity", "l_extendedprice"])
    .join(parts, { on: "l_partkey", how: "semi" })
    .filter(col("l_quantity").lt(col("l_quantity").mean().over("l_partkey").mul(0.2)))
    .select(sqlSum(k, col("l_extendedprice")).div(7.0).alias("avg_yearly"));
};

const tpchQ18: Query = (k, scan) => {
  const col = k.col;
  const big = scan("lineitem", ["l_orderkey", "l_quantity"])
    .groupBy(col("l_orderkey").alias("o_orderkey"))
    .agg(col("l_quantity").sum().alias("sum(l_quantity)"))
    .filter(col("sum(l_quantity)").gt(300));
  const customers = scan("customer", ["c_custkey", "c_name"], { c_custkey: "o_custkey" });
  return scan("orders", ["o_orderkey", "o_custkey", "o_orderdate", "o_totalprice"])
    .join(big, { on: "o_orderkey" })
    .join(customers, { on: "o_custkey" })
    .select("c_name", col("o_custkey").alias("c_custkey"), "o_orderkey", "o_orderdate", "o_totalprice", "sum(l_quantity)")
    .sort(["o_totalprice", "o_orderdate"], [true, false])
    .limit(100);
};

const tpchQ19: Query = (k, scan) => {
  const col = k.col;
  const parts = scan("part", ["p_partkey", "p_brand", "p_container", "p_size"], { p_partkey: "l_partkey" });
  const group = (brand: string, containers: string[], low: number, maxSize: number): Expr =>
    col("p_brand")
      .eq(k.lit(brand))
      .and(col("p_container").isIn(containers))
      .and(col("l_quantity").gtEq(low))
      .and(col("l_quantity").ltEq(low + 10))
      .and(col("p_size").gtEq(1))
      .and(col("p_size").ltEq(maxSize));
  return scan("lineitem", ["l_partkey", "l_quantity", "l_extendedprice", "l_discount", "l_shipmode", "l_shipinstruct"])
    .filter(col("l_shipmode").isIn(["AIR", "AIR REG"]).and(col("l_shipinstruct").eq(k.lit("DELIVER IN PERSON"))))
    .join(parts, { on: "l_partkey" })
    .filter(
      group("Brand#12", ["SM CASE", "SM BOX", "SM PACK", "SM PKG"], 1, 5)
        .or(group("Brand#23", ["MED BAG", "MED BOX", "MED PKG", "MED PACK"], 10, 10))
        .or(group("Brand#34", ["LG CASE", "LG BOX", "LG PACK", "LG PKG"], 20, 15)),
    )
    .select(sqlSum(k, netPrice(k)).alias("revenue"));
};

const tpchQ20: Query = (k, scan) => {
  const col = k.col;
  const forest = scan("part", ["p_partkey", "p_name"])
    .filter(col("p_name").str.startsWith("forest"))
    .select(col("p_partkey").alias("ps_partkey"));
  const shipped = scan("lineitem", ["l_partkey", "l_suppkey", "l_quantity", "l_shipdate"])
    .filter(col("l_shipdate").gtEq(day(k, "1994-01-01")).and(col("l_shipdate").lt(day(k, "1995-01-01"))))
    .groupBy([col("l_partkey").alias("ps_partkey"), col("l_suppkey").alias("s_suppkey")])
    .agg(col("l_quantity").sum().mul(0.5).alias("half_shipped"));
  const stocked = scan("partsupp", ["ps_partkey", "ps_suppkey", "ps_availqty"], { ps_suppkey: "s_suppkey" })
    .join(forest, { on: "ps_partkey", how: "semi" })
    .join(shipped, { on: ["ps_partkey", "s_suppkey"] })
    .filter(col("ps_availqty").gt(col("half_shipped")))
    .select("s_suppkey");
  const canada = scan("nation", ["n_nationkey", "n_name"])
    .filter(col("n_name").eq(k.lit("CANADA")))
    .select(col("n_nationkey").alias("s_nationkey"));
  return scan("supplier", ["s_suppkey", "s_name", "s_address", "s_nationkey"])
    .join(canada, { on: "s_nationkey" })
    .join(stocked, { on: "s_suppkey", how: "semi" })
    .select("s_name", "s_address")
    .sort("s_name");
};

const tpchQ21: Query = (k, scan) => {
  const col = k.col;
  const late = col("l_receiptdate").gt(col("l_commitdate"));
  const lineitem = scan("lineitem", ["l_orderkey", "l_suppkey", "l_commitdate", "l_receiptdate"]);
  const orderSuppliers = lineitem
    .groupBy("l_orderkey")
    .agg(col("l_suppkey").nUnique().alias("suppliers"));
  // The suppliers of an order's late lines, counted over the late lines alone.
  const lateSuppliers = lineitem
    .filter(late)
    .groupBy("l_orderkey")
    .agg(col("l_suppkey").nUnique().alias("late_suppliers"));
  const finished = scan("orders", ["o_orderkey", "o_orderstatus"])
    .filter(col("o_orderstatus").eq(k.lit("F")))
    .select(col("o_orderkey").alias("l_orderkey"));
  const saudi = scan("nation", ["n_nationkey", "n_name"])
    .filter(col("n_name").eq(k.lit("SAUDI ARABIA")))
    .select(col("n_nationkey").alias("s_nationkey"));
  const suppliers = scan("supplier", ["s_suppkey", "s_name", "s_nationkey"])
    .join(saudi, { on: "s_nationkey" })
    .select(col("s_suppkey").alias("l_suppkey"), col("s_name"));
  return lineitem
    .filter(late)
    .join(finished, { on: "l_orderkey", how: "semi" })
    .join(suppliers, { on: "l_suppkey" })
    .join(orderSuppliers, { on: "l_orderkey" })
    .join(lateSuppliers, { on: "l_orderkey" })
    .filter(col("suppliers").gt(1).and(col("late_suppliers").eq(1)))
    .groupBy("s_name")
    .agg(k.len().alias("numwait"))
    .sort(["numwait", "s_name"], [true, false])
    .limit(100);
};

const tpchQ22: Query = (k, scan) => {
  const col = k.col;
  const ordered = scan("orders", ["o_custkey"]).select(col("o_custkey").alias("c_custkey"));
  const customers = scan("customer", ["c_custkey", "c_phone", "c_acctbal"])
    .select(col("c_custkey"), col("c_phone").str.slice(0, 2).alias("cntrycode"), col("c_acctbal"))
    .filter(col("cntrycode").isIn(["13", "31", "23", "29", "30", "18", "17"]));
  return customers
    .filter(col("c_acctbal").gt(k.when(col("c_acctbal").gt(0)).then(col("c_acctbal")).otherwise(k.lit(null)).mean()))
    .join(ordered, { on: "c_custkey", how: "anti" })
    .groupBy("cntrycode")
    .agg(k.len().alias("numcust"), col("c_acctbal").sum().alias("totacctbal"))
    .sort("cntrycode");
};

// ---- h2o groupby -----------------------------------------------------------

const h2oQ1: Query = (k, scan) =>
  scan("x", ["id1", "v1"])
    .groupBy("id1")
    .agg(sqlSum(k, k.col("v1").cast(k.DataType.Int64)).alias("v1"));

const h2oQ2: Query = (k, scan) =>
  scan("x", ["id1", "id2", "v1"])
    .groupBy(["id1", "id2"])
    .agg(sqlSum(k, k.col("v1").cast(k.DataType.Int64)).alias("v1"));

const h2oQ3: Query = (k, scan) =>
  scan("x", ["id3", "v1", "v3"])
    .groupBy("id3")
    .agg(sqlSum(k, k.col("v1").cast(k.DataType.Int64)).alias("v1"), k.col("v3").mean().alias("v3"));

const h2oQ4: Query = (k, scan) =>
  scan("x", ["id4", "v1", "v2", "v3"])
    .groupBy("id4")
    .agg(k.col("v1").mean().alias("v1"), k.col("v2").mean().alias("v2"), k.col("v3").mean().alias("v3"));

const h2oQ5: Query = (k, scan) =>
  scan("x", ["id6", "v1", "v2", "v3"])
    .groupBy("id6")
    .agg(
      sqlSum(k, k.col("v1").cast(k.DataType.Int64)).alias("v1"),
      sqlSum(k, k.col("v2").cast(k.DataType.Int64)).alias("v2"),
      sqlSum(k, k.col("v3")).alias("v3"),
    );

const h2oQ6: Query = (k, scan) =>
  scan("x", ["id4", "id5", "v3"])
    .groupBy(["id4", "id5"])
    .agg(k.col("v3").median().alias("median_v3"), k.col("v3").std().alias("sd_v3"));

const h2oQ7: Query = (k, scan) =>
  scan("x", ["id3", "v1", "v2"])
    .groupBy("id3")
    .agg(k.col("v1").max().sub(k.col("v2").min()).alias("range_v1_v2"));

// The two largest v3 of each group: the rows a window numbers from the largest
// down, the first two of each.
const h2oQ8: Query = (k, scan) =>
  scan("x", ["id6", "v3"])
    .filter(k.col("v3").isNotNull())
    .withColumns(k.col("v3").cumCount().over({ partitionBy: "id6", orderBy: "v3", descending: true }).alias("place"))
    .filter(k.col("place").ltEq(2))
    .select("id6", k.col("v3").alias("largest2_v3"));

// SQL's corr is NULL when no row has both values; Pearson's r from the sums of
// the rows that have both, in floats (the sums of the corpus' small integers are
// exact), so that a constant column is 0 / 0, NaN, as DuckDB's.
const h2oQ9: Query = (k, scan) => {
  const col = k.col;
  const both = col("v1").isNotNull().and(col("v2").isNotNull());
  const x = k.when(both).then(col("v1").cast(k.DataType.Float64)).otherwise(k.lit(null));
  const y = k.when(both).then(col("v2").cast(k.DataType.Float64)).otherwise(k.lit(null));
  const n = x.count().cast(k.DataType.Float64);
  const covariance = n.mul(x.mul(y).sum()).sub(x.sum().mul(y.sum()));
  const varianceX = n.mul(x.mul(x).sum()).sub(x.sum().mul(x.sum()));
  const varianceY = n.mul(y.mul(y).sum()).sub(y.sum().mul(y.sum()));
  return scan("x", ["id2", "id4", "v1", "v2"])
    .groupBy(["id2", "id4"])
    .agg(k.when(n.gt(0)).then(covariance.div(varianceX.mul(varianceY).sqrt()).pow(2)).otherwise(k.lit(null)).alias("r2"));
};

const h2oQ10: Query = (k, scan) =>
  scan("x", ["id1", "id2", "id3", "id4", "id5", "id6", "v3"])
    .groupBy(["id1", "id2", "id3", "id4", "id5", "id6"])
    .agg(sqlSum(k, k.col("v3")).alias("v3"), k.len().alias("count"));

// ---- h2o join --------------------------------------------------------------

const X_COLUMNS = ["id1", "id2", "id3", "id4", "id5", "id6", "v1"];

const h2oJ1: Query = (k, scan) =>
  scan("x", X_COLUMNS)
    .join(scan("small", ["id1", "id4", "v2"], { id4: "small_id4" }), { on: "id1" })
    .select(...X_COLUMNS, "small_id4", "v2");

const h2oJ2: Query = (k, scan) =>
  scan("x", X_COLUMNS)
    .join(scan("medium", ["id2", "id1", "id4", "id5", "v2"], { id1: "medium_id1", id4: "medium_id4", id5: "medium_id5" }), { on: "id2" })
    .select(...X_COLUMNS, "medium_id1", "medium_id4", "medium_id5", "v2");

const h2oJ3: Query = (k, scan) =>
  scan("x", X_COLUMNS)
    .join(scan("medium", ["id2", "id1", "id4", "id5", "v2"], { id1: "medium_id1", id4: "medium_id4", id5: "medium_id5" }), {
      on: "id2",
      how: "left",
    })
    .select(...X_COLUMNS, "medium_id1", "medium_id4", "medium_id5", "v2");

const h2oJ4: Query = (k, scan) =>
  scan("x", X_COLUMNS)
    .join(scan("medium", ["id5", "id1", "id2", "id4", "v2"], { id1: "medium_id1", id2: "medium_id2", id4: "medium_id4" }), { on: "id5" })
    .select(...X_COLUMNS, "medium_id1", "medium_id2", "medium_id4", "v2");

const h2oJ5: Query = (k, scan) =>
  scan("x", X_COLUMNS)
    .join(
      scan("big", ["id3", "id1", "id2", "id4", "id5", "id6", "v2"], {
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
