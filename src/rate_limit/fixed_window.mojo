# =============================================================================
# fixed_window.mojo — one fixed-window budget and the in-memory limiter that
#   holds a counter per key against it.
# =============================================================================
#
# A key's window opens at the first request that finds no open window for it,
# and lasts `window_us` microseconds from that instant: a request at
# `start + window_us` or later opens a fresh window. Inside a window the first
# `limit` requests are allowed and every later one is refused. A refused
# request is not counted and does not move the window's start, so a caller
# that keeps sending cannot keep its own window open: the window that refused
# it still ends `window_us` after it began.
#
# The caller passes the time (`now_us`, microseconds), so the limiter reads no
# clock. A `now_us` before the window's start (a wall clock stepped back) is
# inside the current window. The limiter keeps one counter per key it has
# seen and never drops one. Keys are compared byte for byte; the limiter does
# not normalize them.
#
# The limiter is plain owned state with no lock: the owner serializes its
# calls (one limiter per serving thread, or one behind the owner's own lock).
# `allow` cannot fail, so there is no internal fault for a caller to handle.
# =============================================================================


struct FixedWindow(ImplicitlyCopyable, Movable):
    """A fixed-window budget: at most `limit()` requests per `window_us()`
    microseconds. Checked when built, so a budget that would refuse every
    request (a limit below 1) or allow every request (a window below 1
    microsecond) cannot exist."""

    var _limit: Int
    var _window_us: Int64

    def __init__(out self, limit: Int, window_us: Int64) raises:
        """Raises `RateLimitError: the limit must be at least 1` or
        `RateLimitError: the window must be at least 1 microsecond`."""
        if limit < 1:
            raise Error("RateLimitError: the limit must be at least 1")
        if window_us < 1:
            raise Error(
                "RateLimitError: the window must be at least 1 microsecond"
            )
        self._limit = limit
        self._window_us = window_us

    def limit(self) -> Int:
        """The most requests allowed in one window."""
        return self._limit

    def window_us(self) -> Int64:
        """The length of one window, in microseconds."""
        return self._window_us


struct _Counter(ImplicitlyCopyable, Movable):
    """One key's open window: the requests allowed in it so far and the instant
    it began."""

    var count: Int
    var start_us: Int64

    def __init__(out self, count: Int, start_us: Int64):
        self.count = count
        self.start_us = start_us


struct FixedWindowLimiter(Movable):
    """An in-memory counter per key against one `FixedWindow` budget."""

    var _window: FixedWindow
    var _counters: Dict[String, _Counter]

    def __init__(out self, window: FixedWindow):
        self._window = window
        self._counters = Dict[String, _Counter]()

    def window(self) -> FixedWindow:
        """The budget this limiter holds every key to."""
        return self._window

    def allow(mut self, key: String, now_us: Int64) -> Bool:
        """Charge one request of `key` at `now_us`. True when it is inside the
        budget, and then it is counted; False when the key's open window has
        already allowed `limit()` requests, and then nothing changes."""
        var found = self._counters.get(key)
        if found:
            var counter = found.value()
            if now_us - counter.start_us < self._window.window_us():
                if counter.count >= self._window.limit():
                    return False
                self._counters[key] = _Counter(counter.count + 1, counter.start_us)
                return True
        # No window is open for the key, or its window has ended: this request
        # opens one. A budget allows at least one request (FixedWindow).
        self._counters[key] = _Counter(1, now_us)
        return True
