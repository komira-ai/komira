# komira_sql_door: SQL text run by the published libkomira, for tests. SqlDoor
# (sql_door.mojo) binds the text in the test's own process and runs the plan
# bytes through komira_so_door's SoDoor. No engine code is imported.
#
#     var door = SqlDoor.open(workers=2)
#     door.register_parquet("t", data_path("t.parquet"))
#     var batch = door.ask("SELECT k FROM t ORDER BY k").only_batch()
from .sql_door import (
    STEP_BIND,
    STEP_ENCODE,
    STEP_PARSE,
    STEP_RUN,
    SqlAnswer,
    SqlDoor,
    only_batch,
    open_sql_door,
    open_wrong_row,
)
