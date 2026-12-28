import sqlite3

import komira

db = sqlite3.connect("library.db")
db.execute("CREATE TABLE authors (id INTEGER, name TEXT)")
db.execute("CREATE TABLE books (id INTEGER, author_id INTEGER, title TEXT, pages INTEGER)")
db.executemany("INSERT INTO authors VALUES (?, ?)", [(1, "Ada"), (2, "Bo")])
db.executemany(
    "INSERT INTO books VALUES (?, ?, ?, ?)",
    [(1, 1, "Notes", 120), (2, 1, "Engines", 340), (3, 2, "Trees", 210), (4, 2, "Maps", 90), (5, 1, "Loops", 210)],
)
db.commit()
db.close()

# The query is SQLite's own SQL, run by SQLite against the file: a join, a
# filter with a bound value, and an order.
QUERY = """
SELECT b.title AS title, a.name AS author, b.pages AS pages
FROM books AS b JOIN authors AS a ON a.id = b.author_id
WHERE b.pages > ?
ORDER BY b.pages DESC, b.title
"""
longer = komira.read_sql_query(QUERY, "sqlite:///library.db", params=[100])
for row in longer.materialize().to_arrow().to_pylist():
    print(row)

# What comes back is a frame, so komira's verbs apply to it.
ada = longer[longer["author"] == "Ada"]
print(ada.sort_values("title").materialize().to_arrow().to_pylist())
