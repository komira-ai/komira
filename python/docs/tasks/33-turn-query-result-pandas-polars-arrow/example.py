from pathlib import Path

import pyarrow as pa

import komira
import komira.pl as kpl

Path("orders.csv").write_text(
    "order_id,customer,region,amount\n"
    "1,Ana,east,120\n"
    "2,Bo,west,80\n"
    "3,Ana,east,45\n"
    "4,Cy,north,200\n"
    "5,Bo,west,150\n"
)

# pandas-shaped: materialize() runs the frame, and its answer is a Result;
# to_arrow() reads the Result as a pyarrow Table.
df = komira.read_csv("orders.csv")
big = df[df["amount"] > 100][["order_id", "customer", "amount"]].sort_values("order_id")
table = big.materialize().to_arrow()
print(table.num_rows, table.column_names)
print(table.to_pylist())
print(table.to_pydict())

# A Result is read once: reading it again says so.
result = big.materialize()
result.to_arrow()
try:
    result.to_arrow()
except komira.KomiraError as e:
    print(e)

# Any Arrow reader takes a Result as it is: pa.table reads it whole, and
# to_reader() hands over its record batches as they arrive.
print(pa.table(big.materialize()).equals(table))
print(sum(batch.num_rows for batch in big.materialize().to_reader()))

# Running the frame again gives a new Result with the same rows.
print(big.materialize().to_arrow().equals(table))

# polars-shaped: collect() runs the frame and returns the same kind of Result.
lf = kpl.scan_csv("orders.csv")
over = lf.filter(kpl.col("amount") > 100).select("order_id", "customer", "amount")
print(over.sort("order_id").collect().to_arrow().to_pylist() == table.to_pylist())
