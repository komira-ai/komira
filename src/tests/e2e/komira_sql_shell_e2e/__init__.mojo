# =============================================================================
# komira_sql_shell_e2e -- the komira-sql program as a process
# =============================================================================
#
# Test-only: the harness (harness.mojo) that starts the `komira-sql` program
# as a child process, for the tests of tests/ (each file's header says what
# it proves).
"""komira-sql as a child process."""

from .harness import (
    Ran,
    ShellProcess,
    komira_sql_path,
    libkomira_path,
    run_shell,
    shell_spec,
)
