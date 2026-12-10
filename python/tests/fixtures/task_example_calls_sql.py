# A common-task example whose code calls SQL (python/docs/tasks/BUCK,
# `refuses_example_that_calls_sql`). A call named in a comment, s.sql("SELECT 1"),
# or in a string is not a call; the one on line 7 is.
import komira

text = "s.register_csv('t', 't.csv')"
komira.Session().sql("SELECT 1")
