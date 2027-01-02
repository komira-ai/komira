# =============================================================================
# komira_sql_install_e2e -- komira-sql installed from its release artifacts
# =============================================================================
#
# Test-only: the runner of a page's ```console blocks (page.mojo), which the
# tests of tests/ use to run the installed program (each file's header says
# what it proves).
"""komira-sql installed from its release artifacts, and its page's console
blocks run against it."""

from .page import (
    PageCommand,
    Ran,
    RUN,
    SHOW_FILE,
    STATUS,
    WRITE_FILE,
    parse_page,
    run_page,
    run_program,
    split_words,
)
