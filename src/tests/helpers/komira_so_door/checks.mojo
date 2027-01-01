# =============================================================================
# komira_so_door/checks.mojo -- one check, on libkomira and on wrong libraries.
# =============================================================================
#
# A check is a function of the library it runs on: LIBKOMIRA, or the wrong-row
# stand-in in one of two modes. WRONG_ANSWERS answers every call with an answer
# that is not the one asked for; WRONG_REFUSALS refuses every call as libkomira
# refuses, at step bind, with a code and a message of its own. A test runs its
# check on libkomira; one more test of its file runs every check in both modes,
# where each must fail. So a check of a refusal has to notice an answer, and a
# refusal with another text.
# =============================================================================

from .so_door import SoDoor

comptime WRONG_ROW_ABI = 2000
"""The ABI version the stand-in `wrong_row` reports."""
comptime WRONG_ROW = "standin/wrong_row.lib"
"""Where a test's BUCK entry stages the stand-in."""

comptime LIBKOMIRA = 0
"""The published libkomira."""
comptime WRONG_ANSWERS = 1
"""The stand-in, every call answered."""
comptime WRONG_REFUSALS = 2
"""The stand-in, every call refused."""
comptime _REFUSING_WORKERS = 5
"""The worker count the stand-in refuses every call for."""

comptime Check = def(Int) thin raises -> None
"""One check, on the library it is given."""


def open_door(library: Int) raises -> SoDoor:
    """A fresh session on `library`: LIBKOMIRA, WRONG_ANSWERS or
    WRONG_REFUSALS."""
    if library == LIBKOMIRA:
        return SoDoor.open()
    var workers = _REFUSING_WORKERS if library == WRONG_REFUSALS else 0
    return SoDoor.open_at(WRONG_ROW, expected_abi=WRONG_ROW_ABI, workers=workers)


def require_each_fails(names: List[String], checks: List[Check]) raises:
    """Raises, naming them, unless every check fails on the stand-in in both
    modes. The stand-in is opened once first, so a check never counts as failed
    because it is not there."""
    if len(names) != len(checks) or len(checks) == 0:
        raise Error(
            String(len(names)) + " names for " + String(len(checks)) + " checks: name each check, at least one"
        )
    _ = open_door(WRONG_ANSWERS)
    var passed = String("")
    for i in range(len(checks)):
        try:
            checks[i](WRONG_ANSWERS)
            passed += " " + names[i] + " (wrong answers)"
        except:
            pass
        try:
            checks[i](WRONG_REFUSALS)
            passed += " " + names[i] + " (wrong refusals)"
        except:
            pass
    if passed.byte_length() > 0:
        raise Error("passed on a wrong library:" + passed)
