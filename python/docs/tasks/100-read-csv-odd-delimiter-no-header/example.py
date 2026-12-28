from pathlib import Path

import komira
import komira.pl as kpl

# A pipe-separated file and a semicolon-separated one, each with a header line.
Path("orders.psv").write_text("id|name|qty\n1|Ana|3\n2|Bo|5\n")
Path("orders_eu.csv").write_text("id;name;qty\n3;Cy;7\n4;Di;2\n")

# pandas-shaped: sep= is the delimiter, as in pandas.
orders = komira.read_csv("orders.psv", sep="|")
print(orders.sort_values("id").materialize().to_arrow().to_pylist())

eu = komira.read_csv("orders_eu.csv", sep=";")
print(eu.sort_values("id").materialize().to_arrow().to_pylist())

# A file with a note line above its header.
Path("notes.csv").write_text("exported by the till\nid,name,qty\n5,Ed,1\n6,Flo,4\n")

# pandas-shaped: skiprows= is the number of lines to skip, as in pandas.
notes = komira.read_csv("notes.csv", skiprows=1)
print(notes.sort_values("id").materialize().to_arrow().to_pylist())

# No header line: every line is a row, and the columns are named column0,
# column1, ... as DuckDB names them.
Path("scores.csv").write_text('1,Ana,3\n2,"Bo, Jr.",5\n')

# polars-shaped: has_header=False.
print(kpl.scan_csv("scores.csv", has_header=False).sort("column0").collect().to_arrow().to_pylist())

# pandas-shaped: header=None.
bare = komira.read_csv("scores.csv", header=None)
print(bare.sort_values("column0").materialize().to_arrow().to_pylist())
