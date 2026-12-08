"""A `datetime.timedelta` as a count of a duration column's ticks.

A duration column holds an integer count of one unit (`duration_s`,
`duration_ms`, `duration_us` or `duration_ns`), and the engine compares it with
an integer literal of those ticks. `duration_ticks` is the one conversion the
pandas-shaped frame (komira/_series.py) and komira.pl share: exact, and
refused by name for a timedelta that is not a whole number of the column's
ticks.
"""

from __future__ import annotations

import datetime

from ._errors import UnsupportedOperation

__all__ = ["duration_ticks"]

# The microseconds in one tick of each duration type, and the tick's name; a
# nanosecond is a thousandth of a microsecond, so its count is a multiple.
_MICROSECONDS = {
    "duration_s": (1_000_000, "seconds"),
    "duration_ms": (1_000, "milliseconds"),
    "duration_us": (1, "microseconds"),
}


def duration_ticks(dtype: str, value: datetime.timedelta, what: str) -> int:
    """`value` as an integer of the ticks of the duration type `dtype`
    (`duration_s`, `duration_ms`, `duration_us` or `duration_ns`).

    A timedelta holds whole microseconds, so a `duration_ns` count is the
    microseconds times 1000, and a coarser type refuses a timedelta that is not
    a whole number of its ticks with an `UnsupportedOperation` naming `what`
    (`"Series"` or `"column"`)."""
    micros = (value.days * 86_400 + value.seconds) * 1_000_000 + value.microseconds
    if dtype == "duration_ns":
        return micros * 1_000
    per_tick, unit = _MICROSECONDS[dtype]
    ticks, rest = divmod(micros, per_tick)
    if rest:
        raise UnsupportedOperation(
            f"a {dtype} {what} is compared in {unit}, and {value!r} is not a whole number of them: "
            f"use a timedelta of whole {unit}"
        )
    return ticks
