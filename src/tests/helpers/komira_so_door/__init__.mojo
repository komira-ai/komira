# komira_so_door: a test's client of the published libkomira. SoDoor
# (so_door.mojo) loads the library by name, holds it to the ABI version the
# test expects and runs plan bytes; stored_plan.mojo reads a plan a build
# action encoded. The rows are compared with komira_plan_harness. checks.mojo
# runs a test file's checks on libkomira and holds that each fails on a library
# of wrong answers and on one of wrong refusals.
#
#     var door = SoDoor.open(workers=2)
#     require_table_matches(answer, door.run(stored_plan("query.hex")))
#     var binding = door.arrow_binding("t.arrow")     # orc_binding the same
#     var files = door.parquet_source("dir/*.parquet", 0)
#     var refusal = door.orc_binding_refusal("no_such_file.orc")
#
#     def _check_t(library: Int) raises: ...          # opens open_door(library)
#     _check_t(LIBKOMIRA)
#     require_each_fails(["t"], [_check_t])
from .checks import (
    LIBKOMIRA,
    WRONG_ANSWERS,
    WRONG_REFUSALS,
    WRONG_ROW,
    WRONG_ROW_ABI,
    Check,
    open_door,
    require_each_fails,
)
from .so_door import (
    KOMIRA_ABI,
    REFUSED_AT_BIND,
    REFUSED_AT_DECODE,
    REFUSED_AT_EXECUTE,
    REFUSED_AT_LOWER,
    SONAME,
    STATUS_CANCELLED,
    SoDoor,
    SoRefusal,
)
from .stored_plan import plan_from_hex, stored_plan
