import sqlite3
from pathlib import Path

import komira

# The table already holds two events; id is its primary key.
db = sqlite3.connect("events.db")
db.execute("CREATE TABLE events (id INTEGER PRIMARY KEY, name TEXT, ms INTEGER)")
db.executemany("INSERT INTO events VALUES (?, ?, ?)", [(1, "ana", 120), (2, "bo", 40)])
db.commit()

# The new rows arrive as a CSV file and become a frame.
Path("new_events.csv").write_text("id,name,ms\n3,cy,75\n4,di,30\n")
new = komira.read_csv("new_events.csv")

# if_exists="append" adds the frame's rows to the existing table.
print(new.to_sql("events", "sqlite:///events.db", if_exists="append", index=False), "rows appended")
for row in db.execute("SELECT * FROM events ORDER BY id"):
    print(row)

# A row the table refuses fails the whole write: id 4 is taken, so id 5,
# which comes after it in the frame, is not added either.
Path("late_events.csv").write_text("id,name,ms\n4,eve,10\n5,fay,20\n")
late = komira.read_csv("late_events.csv")
try:
    late.to_sql("events", "sqlite:///events.db", if_exists="append", index=False)
except komira.DatabaseError as e:
    print("refused:", e.code)
print(db.execute("SELECT count(*) FROM events").fetchone(), "rows after the refused write")
db.close()
