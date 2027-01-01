"""`InProcessQuery`: a frame's query running in the background, the handle
polars' `LazyFrame.collect(background=True)` returns, made here by
`LazyFrame.collect_background()`.

    from komira import col, scan_parquet

    def main() raises:
        var query = scan_parquet("trips.parquet").group_by("city").agg(col("fare").sum()).collect_background()
        var segments = query.progress()
        print(segments.done, "of", segments.total)
        print(query.fetch_blocking())

The handle owns the Session its plan runs in and the plan's run under a run
handle (libkomira ABI 1.12), on a helper thread, while the program goes on.
`progress()` reads the run's plan segments, `cancel()` stops it, `fetch()`
answers at once (nothing while the run runs) and `fetch_blocking()` waits for
the answer. A cancelled query never answers rows: its fetch raises
QUERY_CANCELLED at stage RUNTIME, even when the run had answered before the
cancel came. Dropping a handle whose answer was not fetched cancels its run
and waits for it to stop.

No SIGINT latch is taken while the handle runs, unlike `collect`: Ctrl-C does
what the program's SIGINT action does, and only `cancel()` (or dropping the
handle) stops the run.
"""

from komira_error import ARGUMENT_INVALID, KomiraError, LIBRARY_VERSION_UNSUPPORTED, Stage

from ._lib import ABI_MAJOR, PLAN_RUN_MINOR, QUERY_CANCELLED, _Running, runs_plans
from ._session import Session
from .result import Result

comptime CANCELLED: StaticString = "QUERY_CANCELLED: execute: cancel() cancelled the run"
"""The message of the KomiraError a cancelled query's fetch raises."""

comptime FETCHED: StaticString = "the query's answer was already fetched"
"""The message of the KomiraError a fetch raises once the answer was given."""

# The states of an InProcessQuery: its call has not returned; it returned and
# its thread is joined; its answer (or why it has none) was given by a fetch.
comptime _RUNNING = 0
comptime _RETURNED = 1
comptime _FETCHED = 2


@fieldwise_init
struct QueryProgress(Copyable, ImplicitlyCopyable, Movable):
    """A reading of a query's run: the plan segments it finished (`done`) and
    the segments its plan has (`total`), both 0 before the run starts."""

    var done: Int
    var total: Int


def _cancelled() -> KomiraError:
    """The KomiraError of a query `cancel()` stopped."""
    return KomiraError(Stage.RUNTIME, String(CANCELLED), code=String(QUERY_CANCELLED), step=String("execute"))


struct InProcessQuery(Movable):
    """A query running in the background: its answer, its progress and its
    cancel. Movable, not Copyable: it owns the run and the Session the run is
    in. Made by `LazyFrame.collect_background()`."""

    var _session: Session
    var _running: _Running
    var _state: Int

    def __init__(out self, var session: Session, plan: List[UInt8]) raises KomiraError:
        """Starts the plan bytes `plan` in `session`, which the query now owns.
        A library older than ABI 1.12 has no run handle: LIBRARY_VERSION_UNSUPPORTED
        at stage SETUP, before the plan is given to it."""
        if not runs_plans(session._lib):
            raise KomiraError(
                Stage.SETUP,
                String("a query handle needs komira_plan_stream_run, libkomira ABI version ") + String(ABI_MAJOR)
                + "." + String(PLAN_RUN_MINOR) + "; the library at " + session._lib.path + " is "
                + String(session._lib.version // 1000) + "." + String(session._lib.version % 1000),
                code=String(LIBRARY_VERSION_UNSUPPORTED),
            )
        self._running = _Running(session._lib, session._ctx, plan, latch=False)
        self._session = session^
        self._state = _RUNNING

    def _returned(mut self) -> Bool:
        """Whether the run's call returned, looking without waiting; the first
        time it finds that, it joins the run's thread."""
        if self._state == _RUNNING:
            if not self._running.step(self._session._lib, 0):
                return False
            self._running.finish(self._session._lib)
            self._state = _RETURNED
        return True

    def progress(mut self) -> QueryProgress:
        """The run's reading now, without waiting. Readings only grow; once the
        run answered, `done` equals `total`. After a cancel or a refusal it is
        the last reading taken before the run stopped."""
        _ = self._returned()
        return QueryProgress(self._running.seen.done, self._running.seen.total)

    def cancel(mut self):
        """Cancels the run: it stops at its next check, and the fetch raises
        QUERY_CANCELLED at stage RUNTIME, step `execute`, whatever the run
        answered. Returns at once. A second cancel, or one after the answer
        was fetched, does nothing."""
        if self._state == _FETCHED:
            return
        if not self._running.stop:
            self._running.stopped_by(self._session._lib, _cancelled())

    def fetch(mut self) raises KomiraError -> Optional[Result]:
        """The answer if the run has returned, without waiting: nothing while
        it runs. Raises why the run has no answer: the library's refusal, or
        QUERY_CANCELLED after a cancel. Once it gave the answer (or raised
        why there is none), a further fetch is ARGUMENT_INVALID."""
        if self._state == _FETCHED:
            raise KomiraError(Stage.SETUP, String(FETCHED), code=String(ARGUMENT_INVALID))
        if not self._returned():
            return None
        return self._answer()

    def fetch_blocking(mut self) raises KomiraError -> Result:
        """The answer, once the run returned: `fetch`, waiting for it."""
        if self._state == _FETCHED:
            raise KomiraError(Stage.SETUP, String(FETCHED), code=String(ARGUMENT_INVALID))
        while self._state == _RUNNING:
            if self._running.step(self._session._lib):
                self._running.finish(self._session._lib)
                self._state = _RETURNED
        return self._answer()

    def _answer(mut self) raises KomiraError -> Result:
        """After the call returned: frees the run handle and reads the answer,
        or raises why there is none (its own answer released)."""
        self._state = _FETCHED
        return Result(self._running.close(self._session._lib, self._session._ctx))

    def __deinit__(deinit self):
        # A run whose answer was not fetched is cancelled, its thread joined
        # and its handle and answer freed here, before the Session's field
        # frees the context the call ran in.
        if self._state != _FETCHED:
            if not self._running.stop:
                self._running.stopped_by(self._session._lib, _cancelled())
            if self._state == _RUNNING:
                self._running.finish(self._session._lib)
            try:
                _ = self._running.close(self._session._lib, self._session._ctx)
            except:
                pass
