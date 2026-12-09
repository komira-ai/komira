# A common-task example that still runs SQL, line by line each call the
# frames-only check refuses (python/docs/tasks/BUCK,
# `refuses_example_that_calls_sql`). A comment or a string that only names
# SQL, as this one does, and a frame's own verbs are not calls of it.
import komira

sql_text = "SELECT id FROM people"
df = komira.read_csv("people.csv").sort_values("id")
with komira.Session() as s:
    s.register_csv("people", "people.csv")
    s.register_parquet("orders", "orders.parquet")
    s.register("frame", df)
    s.add_sql_binding("lookup", df)
    print(s.sql(sql_text).to_arrow().to_pylist())
