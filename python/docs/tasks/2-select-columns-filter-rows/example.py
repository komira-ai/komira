from pathlib import Path

import komira

Path("orders.csv").write_text(
    "order_id,customer,region,amount\n"
    "1,Ana,east,120\n"
    "2,Bo,west,80\n"
    "3,Ana,east,45\n"
    "4,Cy,north,200\n"
    "5,Bo,west,150\n"
)

# pandas-shaped: a boolean Series picks rows, a list of names picks columns.
df = komira.read_csv("orders.csv")
big = df[df["amount"] > 100][["order_id", "customer", "amount"]]
print(big.sort_values("order_id").materialize().to_arrow().to_pylist())

# Several conditions, and a list of allowed values with isin.
east_or_north = df[(df["amount"] >= 45) & df["region"].isin(["east", "north"])]
print(east_or_north[["order_id", "region"]].sort_values("order_id").materialize().to_arrow().to_pylist())

# The columns can be picked first: the condition reads a column of that frame.
picked = df[["order_id", "customer", "amount"]]
big = picked[picked["amount"] > 100]
print(big.sort_values("order_id").materialize().to_arrow().to_pylist())

west_big = df[(df["region"] == "west") & (df["amount"] > 100)][["order_id"]]
print(west_big.materialize().to_arrow().to_pylist())
