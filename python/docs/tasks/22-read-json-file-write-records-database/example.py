import json
import sqlite3
from pathlib import Path

import komira

# A JSON Lines file: one object per line. A key a record lacks reads as missing.
events = [
    {"id": 1, "name": "ana", "kind": "click", "ms": 120},
    {"id": 2, "name": "bo", "kind": "view", "ms": 40},
    {"id": 3, "name": "ana", "kind": "view", "ms": 75},
    {"id": 4, "name": "cy", "kind": "click"},
]
Path("events.jsonl").write_text("".join(json.dumps(e) + "\n" for e in events))

df = komira.read_json("events.jsonl", lines=True).sort_values("id")
per_name = df.groupby("name").agg(events=("id", "count"), slowest=("ms", "max")).sort_values("name")

# to_sql writes each frame's rows to a table of the SQLite file and returns
# the number of rows written. Each write is one transaction.
print(df.to_sql("events", "sqlite:///events.db", index=False), per_name.to_sql("per_name", "sqlite:///events.db", index=False))

# Read the tables back with the standard library's sqlite3.
db = sqlite3.connect("events.db")
for row in db.execute("SELECT * FROM events ORDER BY id"):
    print(row)
for row in db.execute("SELECT * FROM per_name ORDER BY name"):
    print(row)
db.close()
