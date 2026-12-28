from pathlib import Path

import pyarrow as pa
import pyarrow.parquet as pq

import komira

# A Hive-partitioned dataset: one directory per yr and region.
parts = {
    (2028, "east"): ([1, 2], [120, 80]),
    (2028, "west"): ([3], [45]),
    (2029, "east"): ([4, 5], [200, 150]),
    (2029, "west"): ([6], [60]),
}
for (yr, region), (ids, amounts) in parts.items():
    folder = Path("sales") / f"yr={yr}" / f"region={region}"
    folder.mkdir(parents=True)
    pq.write_table(pa.table({"order_id": ids, "amount": amounts}), folder / "part-0.parquet")

# pandas-shaped: the glob finds every file; yr and region become columns.
sales = komira.read_parquet("sales/**/*.parquet")

# A filter on a partition column keeps only the matching directories' rows.
recent = sales[sales["yr"] == 2029]
print(recent[["order_id", "yr", "region"]].sort_values("order_id").materialize().to_arrow().to_pylist())

per_region = recent.groupby("region").agg(n=("order_id", "size"))
print(per_region.materialize().to_arrow().to_pylist())

# The same from the folder alone: every Parquet file under it, keys as columns.
every = komira.read_parquet(Path("sales").resolve())
print(every[["order_id", "region"]].sort_values("order_id").materialize().to_arrow().to_pylist())
