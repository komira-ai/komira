"""Times the five tasks of the site's Performance section in komira, pandas
and polars, and writes results.tsv.

    run.py --out <results.tsv>

The input is generated here: ROWS rows of `orders` and a 50-row `regions`,
from a fixed seed, in the scratch directory, as a CSV file and a Parquet file.
Every task starts from files and ends with its answer in memory (a file for
write_parquet): read_csv reads the CSV file, the others read the Parquet file.
komira runs through its SQL Session API. A first run of each task in each
library is the check: the three answers must be equal (compare_lib), or this
fails with a message naming the task and the library. Then each task is timed
RUNS times in each library and the median, minimum and maximum are written
(compare_lib.results_text). The measurement does not run in the pull request's
check (tools/build/ci/rules.bzl); compare_lib's cases do.
"""

import argparse
import datetime
import gc
import os
import platform
import tempfile
import time

import compare_lib

ROWS = 5_000_000
REGIONS = 50
SEED = 20261129
RUNS = 5


def generate(directory):
    """Writes orders.csv, orders.parquet and regions.parquet below `directory`."""
    import numpy as np
    import pyarrow as pa
    import pyarrow.csv as pacsv
    import pyarrow.parquet as pq

    rng = np.random.default_rng(SEED)
    orders = pa.table(
        {
            "order_id": np.arange(ROWS, dtype=np.int64),
            "region_id": rng.integers(1, REGIONS + 1, ROWS, dtype=np.int64),
            "qty": rng.integers(1, 10, ROWS, dtype=np.int64),
            "amount": rng.integers(1, 1000, ROWS, dtype=np.int64),
        }
    )
    regions = pa.table(
        {
            "region_id": np.arange(1, REGIONS + 1, dtype=np.int64),
            "region_name": ["region_%02d" % i for i in range(1, REGIONS + 1)],
        }
    )
    pacsv.write_csv(orders, os.path.join(directory, "orders.csv"))
    pq.write_table(orders, os.path.join(directory, "orders.parquet"))
    pq.write_table(regions, os.path.join(directory, "regions.parquet"))


def komira_tasks(d):
    import komira

    session = komira.Session()
    session.register_parquet("orders", d["orders_parquet"])
    session.register_parquet("regions", d["regions_parquet"])

    def sql(text):
        return lambda: session.sql(text).to_arrow()

    def write():
        session.sql("COPY (SELECT * FROM orders) TO '" + d["out_komira"] + "' (FORMAT parquet)").to_arrow()
        return d["out_komira"]

    return {
        "read_csv": sql("SELECT * FROM read_csv('" + d["orders_csv"] + "')"),
        "filter": sql("SELECT order_id, region_id, amount FROM orders WHERE amount > 900 AND region_id <= 10"),
        "group_by_sum": sql("SELECT region_id, SUM(amount) AS total_amount FROM orders GROUP BY region_id"),
        "join": sql(
            "SELECT o.order_id AS order_id, r.region_name AS region_name, o.amount AS amount"
            " FROM orders AS o JOIN regions AS r ON o.region_id = r.region_id"
        ),
        "write_parquet": write,
    }


def pandas_tasks(d):
    import pandas as pd
    import pyarrow as pa

    def table(df):
        return pa.Table.from_pandas(df, preserve_index=False)

    def filter_():
        df = pd.read_parquet(d["orders_parquet"])
        return table(df[(df["amount"] > 900) & (df["region_id"] <= 10)][["order_id", "region_id", "amount"]])

    def group_by_sum():
        df = pd.read_parquet(d["orders_parquet"])
        out = df.groupby("region_id", as_index=False)["amount"].sum()
        return table(out.rename(columns={"amount": "total_amount"}))

    def join():
        orders = pd.read_parquet(d["orders_parquet"])
        regions = pd.read_parquet(d["regions_parquet"])
        return table(orders.merge(regions, on="region_id")[["order_id", "region_name", "amount"]])

    def write():
        pd.read_parquet(d["orders_parquet"]).to_parquet(d["out_pandas"])
        return d["out_pandas"]

    return {
        "read_csv": lambda: table(pd.read_csv(d["orders_csv"])),
        "filter": filter_,
        "group_by_sum": group_by_sum,
        "join": join,
        "write_parquet": write,
    }


def polars_tasks(d):
    import polars as pl

    def filter_():
        lf = pl.scan_parquet(d["orders_parquet"]).filter((pl.col("amount") > 900) & (pl.col("region_id") <= 10))
        return lf.select("order_id", "region_id", "amount").collect().to_arrow()

    def group_by_sum():
        lf = pl.scan_parquet(d["orders_parquet"]).group_by("region_id").agg(pl.col("amount").sum().alias("total_amount"))
        return lf.collect().to_arrow()

    def join():
        orders = pl.scan_parquet(d["orders_parquet"])
        regions = pl.scan_parquet(d["regions_parquet"])
        return orders.join(regions, on="region_id").select("order_id", "region_name", "amount").collect().to_arrow()

    def write():
        pl.read_parquet(d["orders_parquet"]).write_parquet(d["out_polars"])
        return d["out_polars"]

    return {
        "read_csv": lambda: pl.read_csv(d["orders_csv"]).to_arrow(),
        "filter": filter_,
        "group_by_sum": group_by_sum,
        "join": join,
        "write_parquet": write,
    }


def answer(task, result):
    """The table a task's result stands for: write_parquet's result is the file it wrote."""
    if task == "write_parquet":
        import pyarrow.parquet as pq

        return pq.read_table(result)
    return result


def header(rows):
    import komira
    import pandas
    import polars

    with open("/proc/cpuinfo") as f:
        cpuinfo = f.read()
    with open("/proc/meminfo") as f:
        meminfo = f.read()
    return {
        "cpu": compare_lib.model_name(cpuinfo),
        "cores": compare_lib.core_count(cpuinfo),
        "memory": compare_lib.memory_text(meminfo),
        "os": platform.platform(),
        "python": platform.python_version(),
        "komira": komira.__version__,
        "pandas": pandas.__version__,
        "polars": polars.__version__,
        "rows": rows,
        "date": datetime.date.today().isoformat(),
    }


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", required=True)
    args = parser.parse_args(argv)
    with tempfile.TemporaryDirectory() as scratch:
        generate(scratch)
        d = {
            "orders_csv": os.path.join(scratch, "orders.csv"),
            "orders_parquet": os.path.join(scratch, "orders.parquet"),
            "regions_parquet": os.path.join(scratch, "regions.parquet"),
        }
        for lib in compare_lib.LIBRARIES:
            d["out_" + lib] = os.path.join(scratch, "out_" + lib + ".parquet")
        impls = {"komira": komira_tasks(d), "pandas": pandas_tasks(d), "polars": polars_tasks(d)}
        lines = []
        for task in compare_lib.TASKS:
            expected = None
            for lib in compare_lib.LIBRARIES:
                got = answer(task, impls[lib][task]())
                if lib == "komira":
                    expected = compare_lib.canonical(got)
                else:
                    compare_lib.check_equal(task, lib, expected, got)
                del got
            expected = None
            for lib in compare_lib.LIBRARIES:
                seconds = []
                for _ in range(RUNS):
                    gc.collect()
                    start = time.perf_counter()
                    impls[lib][task]()
                    seconds.append(time.perf_counter() - start)
                lines.append(compare_lib.summary(task, lib, seconds))
                print(lines[-1], flush=True)
        text = compare_lib.results_text(header(ROWS), lines)
    with open(args.out, "w") as f:
        f.write(text)


if __name__ == "__main__":
    main()
