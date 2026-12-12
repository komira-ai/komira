# =============================================================================
# sql_shell/interrupt.mojo -- Ctrl-C, counted instead of ending the process
# =============================================================================
#
# FFI-BOUNDARY: the SIGINT latch of src/komira/native/komira_mojo_run.c
# (`//src/komira:komira_mojo_run`, which this package links): a handler that
# counts each SIGINT, set while at least one ticket holds the latch, the
# action SIGINT had before put back when the last ticket is given back. Every
# call takes and returns scalars; no pointer crosses. Who owns what: a
# `SigintLatch` owns one ticket from `komira_mojo_sigint_take` and gives it
# back once, when it is dropped. A `SigintMark` owns nothing: it is a count of
# SIGINTs read at one moment (a ticket taken and given back at once, which
# changes no action while the latch is held).
#
# A process that ignores SIGINT when the latch is first taken keeps ignoring
# it: every ticket is then -1, and no SIGINT is ever counted.
"""Ctrl-C as a count: `SigintLatch` holds the process's SIGINT latch, so a
SIGINT is counted rather than ending the process, and `SigintMark` is the
count at one moment, against which later SIGINTs are counted."""

from std.ffi import external_call


def _count_now() -> Int64:
    """The SIGINTs the latch has counted so far, or -1 when SIGINT is ignored
    (a ticket taken and given back at once)."""
    var now = external_call["komira_mojo_sigint_take", Int64]()
    external_call["komira_mojo_sigint_give", NoneType](now)
    return now


@fieldwise_init
struct SigintMark(Copyable, ImplicitlyCopyable, Movable):
    """The SIGINTs counted up to one moment (-1 when SIGINT is ignored, which
    no SIGINT moves). Read it while a `SigintLatch` is held."""

    var count: Int64

    def since(self) -> Int:
        """How many SIGINTs came after this mark (0 while SIGINT is
        ignored)."""
        if self.count < 0:
            return 0
        return Int(_count_now() - self.count)


struct SigintLatch(Movable):
    """The SIGINT latch, held while this value lives: each SIGINT is counted
    and does not end the process. Movable, not Copyable: it owns one ticket,
    given back when it is dropped. Mojo drops a value after its last use, so a
    caller that reads marks after that keeps it with `_ = latch^` where the
    latch should end."""

    var _ticket: Int64

    def __init__(out self):
        """Takes the latch. The count at this moment is `start()`."""
        self._ticket = external_call["komira_mojo_sigint_take", Int64]()

    def __deinit__(deinit self):
        external_call["komira_mojo_sigint_give", NoneType](self._ticket)

    def start(self) -> SigintMark:
        """The count when the latch was taken."""
        return SigintMark(self._ticket)

    def mark(self) -> SigintMark:
        """The count now."""
        return SigintMark(_count_now())

