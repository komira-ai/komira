# =============================================================================
# sql_shell -- the SQL shell's library: SQL text to plan bytes to the plan door
# =============================================================================
#
# `SqlShell` owns a table catalog and the Parquet footers the binder reads,
# turns one SQL statement into `komira.plan.v1` plan bytes in this process
# (`plan_statement`: parse, bind, encode) and runs them through libkomira's
# plan door, loaded at run time (`_libkomira`, the one module that holds a
# foreign pointer). Every refusal is a `ShellRefusal`: the step and the
# message libkomira's SQL call gives today, `<step>: <reason>`.
"""The SQL shell's library: a table catalog and its Parquet footers, SQL text
bound and encoded as plan bytes in process, and libkomira's plan door, loaded
at run time, to run them."""

from ._libkomira import (
    LIBKOMIRA_CONTEXT_NOT_CREATED,
    LIBKOMIRA_NOT_LOADED,
    LIBKOMIRA_VERSION_UNSUPPORTED,
    RESULT_NOT_READ,
)
from .refusal import (
    STEP_BIND,
    STEP_EXECUTE,
    STEP_LOWER,
    STEP_OPTIMIZE,
    STEP_PARSE,
    ShellRefusal,
)
from .shell import SqlShell
from .statement import (
    COPY_CSV_OPTIONS_UNSERVED,
    COPY_PARTITION_BY_UNSERVED,
    ShellPlan,
    plan_statement,
)
