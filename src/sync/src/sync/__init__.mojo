# =============================================================================
# sync -- a small mutual-exclusion lock and a signal with a timed wait, for
# plain (non-async) code
# =============================================================================
#
# `SpinMutex` guards state that several OS threads reach through one shared
# handle (an `ArcPointer`), where the critical section is short and may do
# blocking work once in a while (a credential refresh over the network). A
# waiter spins, yields its time slice, then sleeps in short steps, so a long
# critical section does not burn a core per waiter.
#
# `Condvar` is a signal one thread gives and another waits for, with a time
# limit read from a `Clock` (the `clock` package), so a test drives the limit
# with a `ManualClock`. A signal given before the wait is kept for it.
#
#     from sync import Condvar, SpinMutex
# =============================================================================

from .condvar import Condvar
from .spin_mutex import SpinMutex
