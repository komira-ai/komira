# =============================================================================
# komira_objectstore_conformance/violation.mojo -- the cases, what a case
#   reports when a store breaks the contract, and the report of a run.
# =============================================================================
#
# A case stops at the first broken rule and raises it as a `Violation`: the
# case, the call, the key (with the range, for a ranged read) and what was
# wanted and got, as one line:
#
#   <case>: <call> of <key>: wanted <want>, got <got>
#
# A run (`run_suite`) gives a `Report`: one outcome per case, in case order,
# written one line each, `PASS <case>` or `FAIL <violation>`.
# =============================================================================


# The cases, in the order a run runs them. The numbers are the suite's own
# (no wire or file holds them); `case_name` is the text a run prints.
comptime CASE_CLAIMS = UInt8(1)
comptime CASE_CREATE_ONLY = UInt8(2)
comptime CASE_IDENTICAL_PUT = UInt8(3)
comptime CASE_CREATE_RACE = UInt8(4)
comptime CASE_STREAMED = UInt8(5)
comptime CASE_RANGE = UInt8(6)
comptime CASE_HEAD = UInt8(7)
comptime CASE_DELETE = UInt8(8)
comptime CASE_LIST = UInt8(9)
comptime CASE_PAGES = UInt8(10)
comptime CASE_LAST = CASE_PAGES
"""The highest case number: the cases are 1 to `CASE_LAST`."""


def case_name(case_id: UInt8) -> String:
    """The case's name, which is also the name of its prefix under a run's
    root; `unknown case <n>` for a number that is no case."""
    if case_id == CASE_CLAIMS:
        return "claims"
    if case_id == CASE_CREATE_ONLY:
        return "create-only"
    if case_id == CASE_IDENTICAL_PUT:
        return "identical-put"
    if case_id == CASE_CREATE_RACE:
        return "create-race"
    if case_id == CASE_STREAMED:
        return "streamed"
    if case_id == CASE_RANGE:
        return "range"
    if case_id == CASE_HEAD:
        return "head"
    if case_id == CASE_DELETE:
        return "delete"
    if case_id == CASE_LIST:
        return "list"
    if case_id == CASE_PAGES:
        return "pages"
    return String("unknown case ") + String(case_id)


@fieldwise_init
struct Violation(Copyable, Movable, Writable, Deinitable):
    """How a store broke the contract, where a case first found it."""

    var case_id: UInt8
    """The case that found it."""
    var call: String
    """The store call, by its verb (`conditional_put`, `get_stream`, ...)."""
    var key: String
    """The key it was made on (the prefix of a listing), with the range of a
    ranged read in HTTP form (`bytes=0-999`)."""
    var want: String
    """What the contract wants of the call."""
    var got: String
    """What the store did."""

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            case_name(self.case_id), ": ", self.call, " of ", self.key, ": wanted ",
            self.want, ", got ", self.got,
        )


@fieldwise_init
struct IdenticalPut(Copyable, ImplicitlyCopyable, Movable, Deinitable):
    """What a store answers to a create of the bytes a key already holds.

    Either way the key keeps its bytes. An object store with conditional
    writes refuses every create of a used key (`refused()`); a store that
    lets a writer retry a create whose answer it lost answers an identical
    one with success (`accepted()`). Build it with those two."""

    var _accepted: Bool

    @staticmethod
    def accepted() -> IdenticalPut:
        """The create succeeds and changes nothing."""
        return IdenticalPut(True)

    @staticmethod
    def refused() -> IdenticalPut:
        """The create is refused as a create of a used key."""
        return IdenticalPut(False)

    def accepts(self) -> Bool:
        """True for `accepted()`."""
        return self._accepted


@fieldwise_init
struct Outcome(Copyable, Movable, Deinitable):
    """What one case of a run found."""

    var case_id: UInt8
    """The case."""
    var violation: Optional[Violation]
    """None if the case and its clean-up passed; else the first violation
    the case found, or, if it found none, the one its clean-up found."""


struct Report(Movable, Writable, Deinitable):
    """What a run found, case by case in case order."""

    var outcomes: List[Outcome]

    def __init__(out self):
        self.outcomes = List[Outcome]()

    def passed(self) -> Bool:
        """True iff every case passed."""
        for i in range(len(self.outcomes)):
            if self.outcomes[i].violation:
                return False
        return True

    def failed_cases(self) -> List[String]:
        """The names of the cases that failed, in case order."""
        var out = List[String]()
        for i in range(len(self.outcomes)):
            if self.outcomes[i].violation:
                out.append(case_name(self.outcomes[i].case_id))
        return out^

    def write_to(self, mut writer: Some[Writer]):
        """One line per case: `PASS <case>` or `FAIL <violation>`."""
        for i in range(len(self.outcomes)):
            ref o = self.outcomes[i]
            if o.violation:
                writer.write("FAIL ", o.violation.value(), "\n")
            else:
                writer.write("PASS ", case_name(o.case_id), "\n")
