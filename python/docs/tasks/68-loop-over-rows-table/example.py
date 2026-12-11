from pathlib import Path

import komira

Path("orders.csv").write_text(
    "order_id,customer,amount\n"
    "1,Ana,120\n"
    "2,Bo,80\n"
    "3,Cy,200\n"
)

# pandas-shaped: there is no iterrows(); run the frame, then loop over plain
# Python dicts.
df = komira.read_csv("orders.csv")
rows = df.sort_values("order_id").materialize().to_arrow().to_pylist()
for row in rows:
    print(row["order_id"], row["customer"], row["amount"])

# A big table: loop over the batches as they arrive, never holding all rows.
reader = df[["customer", "amount"]].sort_values("customer").materialize().to_reader()
for batch in reader:
    for row in batch.to_pylist():
        print(row)

# One column: read it as a list of values.
for name in df.sort_values("order_id").materialize().to_arrow().column("customer").to_pylist():
    print(name)
