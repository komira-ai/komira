# komira_so_door: a test's client of the published libkomira. SoDoor
# (so_door.mojo) loads the library by name, holds it to the ABI version the
# test expects and runs plan bytes; stored_plan.mojo reads a plan a build
# action encoded. The rows are compared with komira_plan_harness.
#
#     var door = SoDoor.open(workers=2)
#     require_table_matches(answer, door.run(stored_plan("query.hex")))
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
