from pathlib import Path

import pyarrow as pa
import pyarrow.parquet as pq

import komira

# A CSV file and a Parquet file to query.
Path("sales.csv").write_text(
    "id,region,amount\n"
    "1,east,120\n"
    "2,west,80\n"
    "3,east,45\n"
    "4,north,200\n"
    "5,west,150\n"
)
targets = pa.table({"region": ["east", "west", "north"], "target": [100, 100, 150]})
pq.write_table(targets, "targets.parquet")

# Each file is read into a frame, and the query is the frame's verbs: here a
# group, three aggregates with the names you give, sorted by the key.
sales = komira.read_csv("sales.csv")
by_region = sales.groupby("region").agg(
    orders=("id", "size"), biggest=("amount", "max"), mean=("amount", "mean")
)
for row in by_region.materialize().to_arrow().to_pylist():
    print(row)
goals = komira.read_parquet("targets.parquet")
print(goals.sort_values("region").materialize().to_arrow().to_pylist())

# Two files join as two frames: merge on the key, then keep the rows over target.
both = sales.merge(goals, on="region")
over = both[both["amount"] > both["target"]].sort_values("id")
print(over[["id", "region", "amount", "target"]].materialize().to_arrow().to_pylist())

# A frame is a query you can keep building on: filter it, then select from it.
big = sales[sales["amount"] > 100]
print(big[["id", "amount"]].sort_values("id").materialize().to_arrow().to_pylist())
print(goals[goals["target"] > 100][["region"]].materialize().to_arrow().to_pylist())
