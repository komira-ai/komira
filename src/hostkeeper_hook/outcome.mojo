# =============================================================================
# hostkeeper_hook/outcome.mojo -- how a step ended, as the updater reads it.
# =============================================================================
#
# These are the updater's exit codes of a step. A service may give the same
# numbers other meanings elsewhere (jobscheduler's agent has a readiness
# check that exits 75 and 76 too); the sets share numbers and nothing else.
# =============================================================================


@fieldwise_init
struct Outcome(Equatable, ImplicitlyCopyable, Writable):
    """How a step ended: the status it exits with (`code`)."""

    var _value: Int

    comptime SUCCESS = Outcome(0)
    """Exit 0."""
    comptime FAILURE = Outcome(1)
    """Exit 1."""
    comptime DEFERRED = Outcome(75)
    """Exit 75: the host is busy or not ready, nothing irreversible happened,
    try later."""
    comptime HALT = Outcome(76)
    """Exit 76: no version can repair this; acting further would make it
    worse."""

    @staticmethod
    def from_code(code: Int) -> Optional[Outcome]:
        """The outcome of one of the four codes of the contract, `None` for
        any other code."""
        if code == 0:
            return Outcome.SUCCESS
        if code == 1:
            return Outcome.FAILURE
        if code == 75:
            return Outcome.DEFERRED
        if code == 76:
            return Outcome.HALT
        return None

    @staticmethod
    def from_exit(code: Optional[Int]) -> Outcome:
        """How the updater reads a step's end: the four codes by their
        meaning; any other code, and a step with no code (killed by its
        timeout or by a signal), is a failure."""
        if code:
            var known = Outcome.from_code(code.value())
            if known:
                return known.value()
        return Outcome.FAILURE

    def code(self) -> Int:
        """The status a step exits with: 0, 1, 75 or 76."""
        return self._value

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("success")
        elif self._value == 1:
            writer.write("failure")
        elif self._value == 75:
            writer.write("deferred")
        else:
            writer.write("halt")
