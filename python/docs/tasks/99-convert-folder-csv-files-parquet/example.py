from pathlib import Path

import komira

# A folder of CSV files with the same columns.
folder = Path("sales").resolve()
folder.mkdir()
(folder / "jan.csv").write_text("order_id,item,qty\n1,apple,3\n2,pear,5\n")
(folder / "feb.csv").write_text("order_id,item,qty\n3,apple,2\n4,fig,7\n5,pear,1\n")
(folder / "mar.csv").write_text("order_id,item,qty\n6,fig,4\n")

# One Parquet file per CSV file: read_csv reads the rows and to_parquet writes
# them; reading the new file back counts the rows it holds.
out = Path("parquet").resolve()
out.mkdir()
for src in sorted(folder.glob("*.csv")):
    dest = out / (src.stem + ".parquet")
    komira.read_csv(src).to_parquet(dest)
    written = komira.read_parquet(dest).agg(n=("order_id", "size")).materialize().to_arrow().to_pylist()
    print(src.name, "->", dest.name, written[0]["n"], "rows")

# Read one of the new files back.
feb = komira.read_parquet(out / "feb.parquet")
for row in feb.sort_values("order_id").materialize().to_arrow().to_pylist():
    print(row)
