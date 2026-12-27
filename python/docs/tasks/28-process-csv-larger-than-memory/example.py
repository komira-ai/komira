from pathlib import Path

import komira

# A stand-in for a big file: 5000 sales rows, id,city,amount.
cities = ["Oslo", "Lima", "Pune"]
rows = (f"{i},{cities[i % 3]},{i % 50}\n" for i in range(1, 5001))
Path("sales.csv").write_text("id,city,amount\n" + "".join(rows))

# pandas-shaped: read_csv reads the start of the file to infer the columns,
# and the frame is lazy: the filter and the group-by are one query, which
# reads the file when it runs, and only the answer reaches Python.
df = komira.read_csv("sales.csv")
totals = df[df["amount"] >= 10].groupby("city").agg(n=("id", "size"), total=("amount", "sum"))
for row in totals.sort_values("city").materialize().to_arrow().to_pylist():
    print(row["city"], row["n"], row["total"])

# An answer too big to hold is read batch by batch.
big = df[df["amount"] >= 40][["id", "amount"]].materialize().to_reader()
rows_seen = 0
amount_sum = 0
for batch in big:
    rows_seen += batch.num_rows
    amount_sum += sum(batch.column("amount").to_pylist())
print(rows_seen, amount_sum)

# The count alone, per city.
by_city = df[df["amount"] >= 10].groupby("city").agg(n=("id", "count")).sort_values("city")
print(by_city.materialize().to_arrow().to_pylist())
