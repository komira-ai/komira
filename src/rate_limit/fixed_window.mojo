# =============================================================================
# fixed_window.mojo — one fixed-window budget and the bounded in-memory limiter
#   that holds a counter per key against it.
# =============================================================================
#
# A key's window opens at the first request that finds no open window for it,
# and lasts `window_us` microseconds from that instant: a request at
# `start + window_us` or later opens a fresh window. Inside a window the first
# `limit` requests are allowed and every later one is refused. A refused
# request is not counted and does not move the window's start, so a caller
# that keeps sending cannot keep its own window open.
#
# Time. The caller passes `now_us`, microseconds of a monotonic clock (for
# example `clock.now_ns() // 1000`), so the limiter reads no clock and a test
# drives the windows directly. The limiter uses the latest instant it has been
# given: a `now_us` earlier than one already seen counts as that one, so time
# never runs backwards inside it.
#
# Bounded memory. Keys are chosen by whoever sends the requests, so the table
# is bounded by construction:
#   * a key longer than `max_key_bytes` is refused and never stored;
#   * a key whose window has ended is dropped before any request is charged;
#   * at most `max_keys` keys are held: a new key that finds the table full
#     first drops the key whose window opened earliest (its counter is lost,
#     so that key starts from a whole budget when it comes back).
# Windows all have the same length, so the order the windows opened in is the
# order they end in: a queue in that order makes each drop O(1) amortized.
#
# The limiter is plain owned state with no lock: the owner serializes its
# calls. `allow` cannot fail.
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


struct _Opened(Copyable, Movable):
    """A window in the queue: its key and the instant it began."""

    var key: String
    var start_us: Int64

    def __init__(out self, key: String, start_us: Int64):
        self.key = key
        self.start_us = start_us


struct FixedWindowLimiter(Movable):
    """A bounded in-memory counter per key against one `FixedWindow` budget."""

    var _window: FixedWindow
    var _max_keys: Int
    var _max_key_bytes: Int
    var _counters: Dict[String, _Counter]
    # Every held key once, in the order its window opened, from `_head` on.
    var _order: List[_Opened]
    var _head: Int
    var _latest_us: Int64

    def __init__(
        out self, window: FixedWindow, max_keys: Int, max_key_bytes: Int
    ) raises:
        """Raises `RateLimitError: max_keys must be at least 1` or
        `RateLimitError: max_key_bytes must be at least 1`."""
        if max_keys < 1:
            raise Error("RateLimitError: max_keys must be at least 1")
        if max_key_bytes < 1:
            raise Error("RateLimitError: max_key_bytes must be at least 1")
        self._window = window
        self._max_keys = max_keys
        self._max_key_bytes = max_key_bytes
        self._counters = Dict[String, _Counter]()
        self._order = List[_Opened]()
        self._head = 0
        self._latest_us = Int64.MIN

    def window(self) -> FixedWindow:
        """The budget this limiter holds every key to."""
        return self._window

    def max_keys(self) -> Int:
        """The most keys held at once."""
        return self._max_keys

    def max_key_bytes(self) -> Int:
        """The longest key, in bytes, that is counted; a longer one is
        refused."""
        return self._max_key_bytes

    def held_keys(self) -> Int:
        """How many keys have a counter now (at most `max_keys()`)."""
        return len(self._counters)

    def allow(mut self, key: String, now_us: Int64) -> Bool:
        """Charge one request of `key` at `now_us`. True when it is inside the
        budget, and then it is counted; False when the key's open window has
        already allowed `limit()` requests, or when the key is longer than
        `max_key_bytes()`, and then nothing is stored."""
        if len(key.as_bytes()) > self._max_key_bytes:
            return False
        if now_us > self._latest_us:
            self._latest_us = now_us
        var now = self._latest_us
        # Drop every window that has ended. After this, a key that is still
        # held has an open window.
        while (
            self._head < len(self._order)
            and now - self._order[self._head].start_us >= self._window.window_us()
        ):
            self._drop_oldest()
        var found = self._counters.get(key)
        if found:
            var counter = found.value()
            if counter.count >= self._window.limit():
                return False
            self._counters[key] = _Counter(counter.count + 1, counter.start_us)
            return True
        if len(self._counters) >= self._max_keys:
            self._drop_oldest()
        # This request opens the key's window. A budget allows at least one
        # request (FixedWindow).
        self._counters[key] = _Counter(1, now)
        self._order.append(_Opened(key, now))
        return True

    def _drop_oldest(mut self):
        """Drop the key whose window opened earliest. Called only when the
        queue holds one (`_head < len(_order)`)."""
        var key = self._order[self._head].key
        # The key is held: each held key is in the queue exactly once, and a
        # key leaves the table only here.
        _ = self._counters.pop(key, _Counter(0, 0))
        self._head += 1
        # Reclaim the dropped front once it is half of the queue, so the queue
        # never holds more than twice the held keys.
        if self._head * 2 >= len(self._order):
            var rest = List[_Opened](capacity=len(self._order) - self._head)
            for i in range(self._head, len(self._order)):
                rest.append(self._order[i].copy())
            self._order = rest^
            self._head = 0
