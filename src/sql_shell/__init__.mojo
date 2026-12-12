# =============================================================================
# sql_shell -- the SQL shell's library: SQL text to plan bytes to the plan door
# =============================================================================
#
# `SqlShell` owns a table catalog and the Parquet footers the binder reads,
# turns one SQL statement into `komira.plan.v1` plan bytes in this process
# (`plan_statement`: parse, bind, encode) and runs them through libkomira's
# plan door, loaded at run time (`_libkomira`, the one module that holds a
# foreign pointer). Every refusal is a `ShellRefusal`: the step and the
# message libkomira's SQL call gives today, `<step>: <reason>`. `run_cli` is
# the `komira-sql` program (cli.mojo): its flags, the REPL, `-c` and `-f`, the
# output formats (output.mojo), Ctrl-C (interrupt.mojo) and the exit status.
"""The SQL shell's library: a table catalog and its Parquet footers, SQL text
bound and encoded as plan bytes in process, and libkomira's plan door, loaded
at run time, to run them; and `run_cli`, what the `komira-sql` program does."""

from ._libkomira import (
    LIBKOMIRA_CONTEXT_NOT_CREATED,
    LIBKOMIRA_NOT_LOADED,
    LIBKOMIRA_VERSION_UNSUPPORTED,
    RESULT_NOT_READ,
)
from .cli import (
    EXIT_FAILED,
    EXIT_INTERRUPTED,
    EXIT_OK,
    EXIT_USAGE,
    CliOptions,
    ShellStreams,
    parse_args,
    refusal_text,
    run_cli,
)
from .interrupt import SigintLatch, SigintMark
from .output import (
    FORMAT_ARROW,
    FORMAT_CSV,
    FORMAT_TABLE,
    OUTPUT_TYPE_UNSUPPORTED,
    arrow_stream,
    format_csv,
    format_table,
)
from .refusal import (
    STEP_BIND,
    STEP_EXECUTE,
    STEP_LOWER,
    STEP_OPTIMIZE,
    STEP_PARSE,
    ShellRefusal,
    error_code,
)
from .script import ScriptStatement, SplitScript, split_script
from .shell import SqlShell
from .statement import (
    COPY_CSV_OPTIONS_UNSERVED,
    COPY_PARTITION_BY_UNSERVED,
    TABLE_ALREADY_EXISTS,
    ShellPlan,
    plan_statement,
)
