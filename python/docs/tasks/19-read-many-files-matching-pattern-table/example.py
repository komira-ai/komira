from pathlib import Path

import komira
import komira.pl as pl
import pyarrow as pa
import pyarrow.parquet as pq

# One file per month in a folder, all with the same columns. A file that
# does not match the pattern sits beside them. The same files also go in a
# folder per month named month=<month>, the layout Hive and Spark write.
Path("sales").mkdir()
months = {"jan": [(1, "a", 2.5), (2, "b", 3.5)], "feb": [(3, "c", 1.5)], "mar": [(4, "d", 0.5), (5, "e", 4.5)]}
for month, rows in months.items():
    ids, names, amts = zip(*rows)
    table = pa.table({"id": list(ids), "name": list(names), "amt": list(amts)})
    pq.write_table(table, f"sales/sales_{month}.parquet")
    Path(f"by_month/month={month}").mkdir(parents=True)
    pq.write_table(table, f"by_month/month={month}/data.parquet")
    csv = "id,name,amt\n" + "".join(f"{i},{n},{a}\n" for i, n, a in rows)
    Path(f"sales/sales_{month}.csv").write_text(csv)
pq.write_table(pa.table({"id": [9], "name": ["skip"], "amt": [9.0]}), "sales/notes.parquet")

# pandas-shaped: the pattern in the path reads every file it matches as one
# frame, and the frame aggregates like any other.
df = komira.read_parquet("sales/sales_*.parquet")
print(df.sort_values("id").materialize().to_arrow().to_pylist())
print(df.agg(n=("id", "size"), total=("amt", "sum")).materialize().to_arrow().to_pylist())

# polars-shaped: the same pattern.
lf = pl.scan_parquet("sales/sales_*.parquet")
print(lf.sort("id").collect().to_arrow().to_pylist())

# A pattern can also list the names it matches, in braces.
listed = komira.read_parquet("sales/sales_{jan,feb,mar}.parquet")
print(listed.sort_values("id").materialize().to_arrow().to_pylist())

# A komira.files source with the pattern reads the same files, bound on the
# session under a name of its own.
print(komira.read_parquet(komira.files("sales/sales_*.parquet")).sort_values("id").materialize().to_arrow().to_pylist())
print(pl.scan_parquet(komira.files("sales/sales_*.parquet")).sort("id").collect().to_arrow().to_pylist())

# A folder of key=value folders reads as one frame, the key a column.
print(komira.read_parquet("by_month").sort_values("id").materialize().to_arrow().to_pylist())
print(pl.scan_parquet("by_month").sort("id").collect().to_arrow().to_pylist())

# CSV: Python matches the files, komira reads each one.
files = sorted(Path("sales").glob("sales_*.csv"))
print(len(files), "csv files")

# pandas-shaped: read each file, then concat.
df = komira.concat([komira.read_csv(str(f)) for f in files])
print(df.sort_values("id").materialize().to_arrow().to_pylist())

# polars-shaped: scan each file lazily, then concat.
lf = pl.concat([pl.scan_csv(str(f)) for f in files])
print(lf.sort("id").collect().to_arrow().to_pylist())

# The frames of a concat may come from different readers: January's CSV
# file and a pattern over the other months' Parquet files.
mixed = komira.concat([komira.read_csv("sales/sales_jan.csv"), komira.read_parquet("sales/sales_{feb,mar}.parquet")])
print(mixed.sort_values("id").materialize().to_arrow().to_pylist())
