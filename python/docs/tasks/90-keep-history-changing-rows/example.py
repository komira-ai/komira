import sqlite3
from pathlib import Path

import komira
from komira import pl

# A log of daily snapshots: the tier each customer was on, as the day's
# export saw it (days are YYYYMMDD integers). A customer who has not changed
# tier appears again with the same tier.
Path("snapshots.csv").write_text(
    "customer,tier,day_key\n"
    "1,1,20260901\n"
    "1,1,20260902\n"
    "1,2,20260903\n"
    "1,2,20260904\n"
    "1,3,20260905\n"
    "2,1,20260901\n"
    "2,1,20260903\n"
    "3,2,20260902\n"
    "3,1,20260904\n"
)

# Each tier a customer was on becomes one row with the day it began and the
# day the next one began (NULL while it is the current one). lag() finds the
# days the tier changed; the WHERE keeps only those, and lead() then reads
# the start of the next kept row.
HISTORY = """
SELECT customer, tier, day_key AS valid_from,
       lead(day_key) OVER (PARTITION BY customer ORDER BY day_key) AS valid_to
FROM (
    SELECT customer, tier, day_key,
           lag(tier) OVER (PARTITION BY customer ORDER BY day_key) AS prev_tier
    FROM snapshots
) AS s
WHERE prev_tier IS NULL OR prev_tier <> tier
ORDER BY customer, valid_from
"""

with komira.Session() as s:
    s.register_csv("snapshots", "snapshots.csv")
    history = s.sql(HISTORY).to_arrow().to_pylist()

# pandas-shaped: groupby shift reads each customer's previous tier on the frame
# sorted by customer and day; the filter keeps the days the tier changed, and
# shift(-1) over the kept rows reads the start of the next version.
versions = [(h["customer"], h["tier"], h["valid_from"], h["valid_to"]) for h in history]
df = komira.read_csv("snapshots.csv").sort_values(["customer", "day_key"])
df["prev_tier"] = df.groupby("customer")["tier"].shift()
changed = df[df["prev_tier"].isna() | (df["prev_tier"] != df["tier"])]
changed["valid_to"] = changed.groupby("customer")["day_key"].shift(-1)
rows = changed[["customer", "tier", "day_key", "valid_to"]].materialize().to_arrow().to_pylist()
assert [(r["customer"], r["tier"], r["day_key"], r["valid_to"]) for r in rows] == versions

# polars-shaped: the same lag, filter and lead with shift over each customer.
lf = pl.scan_csv("snapshots.csv").sort("customer", "day_key")
lf = lf.with_columns(pl.col("tier").shift().over("customer").alias("prev_tier"))
lf = lf.filter(pl.col("prev_tier").is_null() | (pl.col("prev_tier") != pl.col("tier")))
lf = lf.with_columns(pl.col("day_key").shift(-1).over("customer").alias("valid_to"))
rows = lf.select("customer", "tier", "day_key", "valid_to").collect().to_arrow().to_pylist()
assert [(r["customer"], r["tier"], r["day_key"], r["valid_to"]) for r in rows] == versions

# komira hands back Arrow; sqlite3 stores the history table.
db = sqlite3.connect("history.db")
db.execute("CREATE TABLE tier_history (customer INTEGER, tier INTEGER, valid_from INTEGER, valid_to INTEGER)")
db.executemany("INSERT INTO tier_history VALUES (:customer, :tier, :valid_from, :valid_to)", history)
db.commit()

# komira reads the history table back from the database file.
history_back = komira.read_sql_table("tier_history", "sqlite:///history.db")
for row in history_back.sort_values(["customer", "valid_from"]).materialize().to_arrow().to_pylist():
    print(row)
print("current:", db.execute("SELECT customer, tier FROM tier_history WHERE valid_to IS NULL ORDER BY customer").fetchall())
as_of = 20260903
print("as of", as_of, db.execute(
    "SELECT customer, tier FROM tier_history"
    " WHERE valid_from <= :d AND (valid_to IS NULL OR :d < valid_to) ORDER BY customer",
    {"d": as_of},
).fetchall())
db.close()
