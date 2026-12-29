# A common-task example whose code registers a table for SQL to read
# (python/docs/tasks/BUCK, `refuses_example_that_registers_a_table`).
import komira

with komira.Session() as s:
    s.register_csv("orders", "orders.csv")
