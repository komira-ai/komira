# =============================================================================
# hostkeeper_hook tests: what the updater runs next.
# =============================================================================
#
# What these tests hold, ported from `crates/hostkeeper-hook/tests/` of
# komira-ai/hostkeeper (each test names its Rust test and file):
#   * the exit codes read as outcomes (`Outcome.from_code`, `from_exit`);
#   * every cell of the table of the contract, row by row, with the phase the
#     updater assigns (`next`);
#   * the two rules that hold in every context: a halt runs nothing further,
#     and `cleanup` is rolled back only when it failed, stated
#     `reversible: true` and nothing had committed;
#   * a rollback deferred by a busy package manager ends deferred;
#   * the three steps the updater runs alone (`uninstall`, `drain`,
#     `resume`): their words and their own verdicts;
#   * what `Context.observe` remembers.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from hostkeeper_hook.line import (
    REASON_PACKAGE_MANAGER_BUSY,
    StepReport,
)
from hostkeeper_hook.next import (
    Context,
    Next,
    NextKind,
    Phase,
    Verdict,
    VerdictKind,
    next,
)
from hostkeeper_hook.outcome import Outcome
from hostkeeper_hook.report import Class, is_reason_token
from hostkeeper_hook.step import Step


def _secs(n: Int) -> Optional[UInt64]:
    return Optional[UInt64](UInt64(n))


def _no_secs() -> Optional[UInt64]:
    return Optional[UInt64]()


def _report(
    class_: Class, reversible: Bool, retry: Optional[UInt64]
) -> StepReport:
    """A report with `reversible` set and not stated, as the Rust test's
    `report` builds it from `Report::default()`."""
    var report = StepReport()
    report.class_ = class_
    report.reversible = reversible
    report.retry_after_secs = retry
    return report^


def _stated(class_: Class, reversible: Bool) -> StepReport:
    """A report whose line stated `reversible`."""
    var report = StepReport()
    report.class_ = class_
    report.reversible = reversible
    report.reversible_stated = True
    return report^


def _failed(phase: Phase, class_: Class) -> Verdict:
    return Verdict.failed(phase, class_)


def _rollback_then(then: Verdict) -> Next:
    return Next.rollback(then)


def _ctx(committed: Bool, retries_left: Bool, deadline: Bool) -> Context:
    var ctx = Context()
    ctx.committed = committed
    ctx.retries_left = retries_left
    ctx.verify_deadline_passed = deadline
    return ctx^


def _all_eight() -> List[Step]:
    return [
        Step.PREPARE,
        Step.CUTOVER,
        Step.VERIFY,
        Step.ROLLBACK,
        Step.CLEANUP,
        Step.UNINSTALL,
        Step.DRAIN,
        Step.RESUME,
    ]


def _four_outcomes() -> List[Outcome]:
    return [Outcome.SUCCESS, Outcome.FAILURE, Outcome.DEFERRED, Outcome.HALT]


# --- the exit codes ----------------------------------------------------------


# contract.rs `exit_codes_map_to_outcomes`
def test_exit_codes_map_to_outcomes() raises:
    var codes: List[Int] = [0, 1, 75, 76]
    var outcomes = _four_outcomes()
    for i in range(4):
        var read = Outcome.from_code(codes[i])
        assert_true(Bool(read))
        assert_true(read.value() == outcomes[i])
        assert_true(Outcome.from_exit(Optional[Int](codes[i])) == outcomes[i])
        assert_equal(outcomes[i].code(), codes[i])
    var others: List[Int] = [2, 74, 77, 101, 127, 137, -1]
    for other in others:
        assert_false(Bool(Outcome.from_code(other)))
        assert_true(Outcome.from_exit(Optional[Int](other)) == Outcome.FAILURE)
    assert_true(Outcome.from_exit(Optional[Int]()) == Outcome.FAILURE)


# --- the table, row by row ---------------------------------------------------


# contract.rs `the_prepare_row`
def test_the_prepare_row() raises:
    var clean = Context()
    var plain = StepReport()
    assert_equal(
        next(Step.PREPARE, Outcome.SUCCESS, plain, clean),
        Next.run(Step.CUTOVER),
    )
    # failure: rollback, then Failed(before_commit)
    assert_equal(
        next(Step.PREPARE, Outcome.FAILURE, plain, clean),
        _rollback_then(_failed(Phase.BEFORE_COMMIT, Class.RELEASE)),
    )
    # ... or after_commit if a step reported reversible: false (this one, or
    # an earlier one)
    assert_equal(
        next(
            Step.PREPARE,
            Outcome.FAILURE,
            _report(Class.ENVIRONMENT, False, _no_secs()),
            clean,
        ),
        _rollback_then(_failed(Phase.AFTER_COMMIT, Class.ENVIRONMENT)),
    )
    assert_equal(
        next(
            Step.PREPARE, Outcome.FAILURE, plain, _ctx(True, False, False)
        ),
        _rollback_then(_failed(Phase.AFTER_COMMIT, Class.RELEASE)),
    )
    # deferred: rollback, then Deferred with the hook's backoff
    assert_equal(
        next(
            Step.PREPARE,
            Outcome.DEFERRED,
            _report(Class.RELEASE, True, _secs(300)),
            clean,
        ),
        _rollback_then(Verdict.deferred(_secs(300))),
    )
    assert_equal(
        next(Step.PREPARE, Outcome.DEFERRED, plain, clean),
        _rollback_then(Verdict.deferred(_no_secs())),
    )
    assert_equal(
        next(Step.PREPARE, Outcome.HALT, plain, clean),
        Next.report(Verdict.halt()),
    )


# contract.rs `the_cutover_row`
def test_the_cutover_row() raises:
    var clean = Context()
    var plain = StepReport()
    assert_equal(
        next(Step.CUTOVER, Outcome.SUCCESS, plain, clean),
        Next.run(Step.VERIFY),
    )
    # a cutover that reports reversible: false and succeeds is the commit:
    # verify still runs
    assert_equal(
        next(
            Step.CUTOVER,
            Outcome.SUCCESS,
            _report(Class.RELEASE, False, _no_secs()),
            clean,
        ),
        Next.run(Step.VERIFY),
    )
    assert_equal(
        next(Step.CUTOVER, Outcome.FAILURE, plain, clean),
        _rollback_then(_failed(Phase.BEFORE_COMMIT, Class.RELEASE)),
    )
    assert_equal(
        next(
            Step.CUTOVER,
            Outcome.FAILURE,
            _report(Class.RELEASE, False, _no_secs()),
            clean,
        ),
        _rollback_then(_failed(Phase.AFTER_COMMIT, Class.RELEASE)),
    )
    assert_equal(
        next(
            Step.CUTOVER,
            Outcome.DEFERRED,
            _report(Class.RELEASE, True, _secs(60)),
            clean,
        ),
        _rollback_then(Verdict.deferred(_secs(60))),
    )
    # a deferral after something irreversible is not valid: a failure after
    # the commit
    assert_equal(
        next(
            Step.CUTOVER,
            Outcome.DEFERRED,
            _report(Class.RELEASE, False, _secs(60)),
            clean,
        ),
        _rollback_then(_failed(Phase.AFTER_COMMIT, Class.RELEASE)),
    )
    assert_equal(
        next(
            Step.CUTOVER, Outcome.DEFERRED, plain, _ctx(True, False, False)
        ),
        _rollback_then(_failed(Phase.AFTER_COMMIT, Class.RELEASE)),
    )
    assert_equal(
        next(Step.CUTOVER, Outcome.HALT, plain, clean),
        Next.report(Verdict.halt()),
    )


# contract.rs `the_verify_row`
def test_the_verify_row() raises:
    var clean = Context()
    var plain = StepReport()
    assert_equal(
        next(Step.VERIFY, Outcome.SUCCESS, plain, clean),
        Next.run(Step.CLEANUP),
    )
    # failure: rollback, then Failed with the hook's class, at the gate
    # before the commit
    assert_equal(
        next(Step.VERIFY, Outcome.FAILURE, plain, clean),
        _rollback_then(_failed(Phase.GATE_RELEASE, Class.RELEASE)),
    )
    assert_equal(
        next(
            Step.VERIFY,
            Outcome.FAILURE,
            _report(Class.ENVIRONMENT, True, _no_secs()),
            clean,
        ),
        _rollback_then(_failed(Phase.GATE_ENVIRONMENT, Class.ENVIRONMENT)),
    )
    # ... and after the commit whatever the class
    assert_equal(
        next(
            Step.VERIFY,
            Outcome.FAILURE,
            _report(Class.ENVIRONMENT, True, _no_secs()),
            _ctx(True, False, False),
        ),
        _rollback_then(_failed(Phase.AFTER_COMMIT, Class.ENVIRONMENT)),
    )
    # deferred: verify again with the hook's backoff until the deadline
    assert_equal(
        next(
            Step.VERIFY,
            Outcome.DEFERRED,
            _report(Class.RELEASE, True, _secs(5)),
            clean,
        ),
        Next.again(Step.VERIFY, _secs(5)),
    )
    assert_equal(
        next(Step.VERIFY, Outcome.DEFERRED, plain, clean),
        Next.again(Step.VERIFY, _no_secs()),
    )
    # ... then rollback, as for a failure
    assert_equal(
        next(
            Step.VERIFY, Outcome.DEFERRED, plain, _ctx(False, False, True)
        ),
        _rollback_then(_failed(Phase.GATE_RELEASE, Class.RELEASE)),
    )
    assert_equal(
        next(
            Step.VERIFY,
            Outcome.DEFERRED,
            _report(Class.ENVIRONMENT, True, _secs(5)),
            _ctx(False, False, True),
        ),
        _rollback_then(_failed(Phase.GATE_ENVIRONMENT, Class.ENVIRONMENT)),
    )
    assert_equal(
        next(Step.VERIFY, Outcome.DEFERRED, plain, _ctx(True, False, True)),
        _rollback_then(_failed(Phase.AFTER_COMMIT, Class.RELEASE)),
    )
    assert_equal(
        next(Step.VERIFY, Outcome.HALT, plain, clean),
        Next.report(Verdict.halt()),
    )


# contract.rs `the_rollback_row`
def test_the_rollback_row() raises:
    var plain = StepReport()
    # success: report the original Failed or Deferred
    var thens = List[Verdict]()
    thens.append(_failed(Phase.BEFORE_COMMIT, Class.RELEASE))
    thens.append(_failed(Phase.GATE_ENVIRONMENT, Class.ENVIRONMENT))
    thens.append(Verdict.deferred(_secs(9)))
    for then in thens:
        var with_then = Context()
        with_then.then = Optional[Verdict](then.copy())
        assert_equal(
            next(Step.ROLLBACK, Outcome.SUCCESS, plain, with_then),
            Next.report(then),
        )
    # a rollback the updater started itself, with no verdict recorded: a
    # failure
    assert_equal(
        next(Step.ROLLBACK, Outcome.SUCCESS, plain, Context()),
        Next.report(_failed(Phase.BEFORE_COMMIT, Class.RELEASE)),
    )
    assert_equal(
        next(Step.ROLLBACK, Outcome.SUCCESS, plain, _ctx(True, False, False)),
        Next.report(_failed(Phase.AFTER_COMMIT, Class.RELEASE)),
    )
    # failure before the commit: halt, a host nothing automatic can repair
    assert_equal(
        next(Step.ROLLBACK, Outcome.FAILURE, plain, Context()),
        Next.report(Verdict.halt()),
    )
    # after the commit: exit 1 with reversible: false is Failed(after_commit)
    assert_equal(
        next(
            Step.ROLLBACK,
            Outcome.FAILURE,
            _report(Class.ENVIRONMENT, False, _no_secs()),
            _ctx(True, False, False),
        ),
        Next.report(_failed(Phase.AFTER_COMMIT, Class.ENVIRONMENT)),
    )
    # ... but exit 1 with no line, or reversible: true, cannot be repaired:
    # halt
    assert_equal(
        next(Step.ROLLBACK, Outcome.FAILURE, plain, _ctx(True, False, False)),
        Next.report(Verdict.halt()),
    )
    assert_equal(
        next(
            Step.ROLLBACK,
            Outcome.FAILURE,
            _report(Class.RELEASE, True, _no_secs()),
            _ctx(True, True, False),
        ),
        Next.report(Verdict.halt()),
    )
    # deferred: rollback again within its bound, then as for failure
    assert_equal(
        next(
            Step.ROLLBACK,
            Outcome.DEFERRED,
            _report(Class.RELEASE, True, _secs(3)),
            _ctx(False, True, False),
        ),
        Next.again(Step.ROLLBACK, _secs(3)),
    )
    assert_equal(
        next(
            Step.ROLLBACK, Outcome.DEFERRED, plain, _ctx(False, False, False)
        ),
        Next.report(Verdict.halt()),
    )
    assert_equal(
        next(
            Step.ROLLBACK,
            Outcome.DEFERRED,
            _report(Class.RELEASE, False, _secs(3)),
            _ctx(True, False, False),
        ),
        Next.report(_failed(Phase.AFTER_COMMIT, Class.RELEASE)),
    )
    assert_equal(
        next(Step.ROLLBACK, Outcome.HALT, plain, _ctx(True, True, False)),
        Next.report(Verdict.halt()),
    )


# contract.rs `the_cleanup_row`
def test_the_cleanup_row() raises:
    var plain = StepReport()
    # success: Succeeded with promotion_pending from the last verify
    for pending in [False, True]:
        var c = Context()
        c.promotion_pending = pending
        assert_equal(
            next(Step.CLEANUP, Outcome.SUCCESS, plain, c),
            Next.report(Verdict.succeeded(pending)),
        )
    # failure: cleanup again while retries last, then Failed(after_commit);
    # never rollback
    assert_equal(
        next(Step.CLEANUP, Outcome.FAILURE, plain, _ctx(True, True, False)),
        Next.again(Step.CLEANUP, _no_secs()),
    )
    assert_equal(
        next(
            Step.CLEANUP,
            Outcome.FAILURE,
            _report(Class.ENVIRONMENT, False, _no_secs()),
            _ctx(True, False, False),
        ),
        Next.report(_failed(Phase.AFTER_COMMIT, Class.ENVIRONMENT)),
    )
    # deferred: later, within the same retries
    assert_equal(
        next(
            Step.CLEANUP,
            Outcome.DEFERRED,
            _report(Class.RELEASE, False, _secs(40)),
            _ctx(True, True, False),
        ),
        Next.again(Step.CLEANUP, _secs(40)),
    )
    assert_equal(
        next(
            Step.CLEANUP, Outcome.DEFERRED, plain, _ctx(True, False, False)
        ),
        Next.report(_failed(Phase.AFTER_COMMIT, Class.RELEASE)),
    )
    assert_equal(
        next(Step.CLEANUP, Outcome.HALT, plain, _ctx(True, True, False)),
        Next.report(Verdict.halt()),
    )


# contract.rs `a_halt_runs_nothing_and_cleanup_is_rolled_back_only_when_it_states_reversible_true`
def test_a_halt_runs_nothing_and_cleanup_is_rolled_back_only_when_it_states_reversible_true() raises:
    var reports = List[StepReport]()
    reports.append(StepReport())
    reports.append(_report(Class.ENVIRONMENT, False, _secs(1)))
    reports.append(_report(Class.RELEASE, True, _no_secs()))
    reports.append(_stated(Class.RELEASE, True))
    reports.append(_stated(Class.ENVIRONMENT, False))
    var steps = _all_eight()
    var outcomes = _four_outcomes()
    for step in steps:
        for outcome in outcomes:
            for report in reports:
                for bits in range(16):
                    var c = Context()
                    c.committed = (bits & 1) != 0
                    c.promotion_pending = (bits & 2) != 0
                    c.verify_deadline_passed = (bits & 4) != 0
                    c.retries_left = (bits & 8) != 0
                    var got = next(step, outcome, report, c)
                    var context = String(step, " ", outcome, " ", c, " ", report)
                    if outcome == Outcome.HALT:
                        assert_equal(got, Next.report(Verdict.halt()), context)
                    if step == Step.CLEANUP:
                        var rolls_back = (
                            outcome == Outcome.FAILURE
                            and report.reversible_stated
                            and report.reversible
                            and not c.committed
                        )
                        assert_equal(
                            got.kind == NextKind.ROLLBACK, rolls_back, context
                        )


# contract.rs `a_failed_cleanup_that_states_reversible_true_is_rolled_back`
def test_a_failed_cleanup_that_states_reversible_true_is_rolled_back() raises:
    assert_equal(
        next(
            Step.CLEANUP,
            Outcome.FAILURE,
            _stated(Class.RELEASE, True),
            _ctx(False, True, False),
        ),
        _rollback_then(_failed(Phase.BEFORE_COMMIT, Class.RELEASE)),
    )
    assert_equal(
        next(
            Step.CLEANUP,
            Outcome.FAILURE,
            _stated(Class.ENVIRONMENT, True),
            _ctx(False, False, False),
        ),
        _rollback_then(_failed(Phase.BEFORE_COMMIT, Class.ENVIRONMENT)),
    )


# contract.rs `a_cleanup_rolled_back_and_repaired_is_failed_before_the_commit_and_not_counted`
def test_a_cleanup_rolled_back_and_repaired_is_failed_before_the_commit_and_not_counted() raises:
    var classes: List[Class] = [Class.RELEASE, Class.ENVIRONMENT]
    for class_ in classes:
        var first = next(
            Step.CLEANUP,
            Outcome.FAILURE,
            _stated(class_, True),
            _ctx(False, True, False),
        )
        assert_true(first.kind == NextKind.ROLLBACK, "a rollback was expected")
        var after = Context()
        after.then = Optional[Verdict](first.verdict.copy())
        var result = next(Step.ROLLBACK, Outcome.SUCCESS, StepReport(), after)
        assert_equal(
            result, Next.report(_failed(Phase.BEFORE_COMMIT, class_))
        )
        # not a phase the coordinator counts toward `rollback_after_failed`
        assert_true(result.verdict.phase != Phase.AFTER_COMMIT)
        assert_true(result.verdict.phase != Phase.GATE_RELEASE)


# contract.rs `a_cleanup_rolled_back_whose_rollback_fails_is_a_halt`
def test_a_cleanup_rolled_back_whose_rollback_fails_is_a_halt() raises:
    var first = next(
        Step.CLEANUP,
        Outcome.FAILURE,
        _stated(Class.RELEASE, True),
        _ctx(False, True, False),
    )
    assert_true(first.kind == NextKind.ROLLBACK, "a rollback was expected")
    var after = Context()
    after.then = Optional[Verdict](first.verdict.copy())
    assert_equal(
        next(Step.ROLLBACK, Outcome.FAILURE, StepReport(), after),
        Next.report(Verdict.halt()),
    )


# contract.rs `a_failed_cleanup_that_states_reversible_false_is_retried_then_failed_after_the_commit`
def test_a_failed_cleanup_that_states_reversible_false_is_retried_then_failed_after_the_commit() raises:
    assert_equal(
        next(
            Step.CLEANUP,
            Outcome.FAILURE,
            _stated(Class.RELEASE, False),
            _ctx(False, True, False),
        ),
        Next.again(Step.CLEANUP, _no_secs()),
    )
    assert_equal(
        next(
            Step.CLEANUP,
            Outcome.FAILURE,
            _stated(Class.ENVIRONMENT, False),
            _ctx(False, False, False),
        ),
        Next.report(_failed(Phase.AFTER_COMMIT, Class.ENVIRONMENT)),
    )


# contract.rs `a_failed_cleanup_that_leaves_reversible_out_is_never_rolled_back`
def test_a_failed_cleanup_that_leaves_reversible_out_is_never_rolled_back() raises:
    var absent: StepReport
    try:
        absent = StepReport.from_stdout('{"class":"release"}')
    except e:
        raise Error(String(e))
    assert_true(absent.reversible and not absent.reversible_stated)
    var reports = List[StepReport]()
    reports.append(StepReport())
    reports.append(absent^)
    for report in reports:
        assert_equal(
            next(Step.CLEANUP, Outcome.FAILURE, report, _ctx(False, True, False)),
            Next.again(Step.CLEANUP, _no_secs()),
        )
        assert_equal(
            next(
                Step.CLEANUP, Outcome.FAILURE, report, _ctx(False, False, False)
            ),
            Next.report(_failed(Phase.AFTER_COMMIT, Class.RELEASE)),
        )


# contract.rs `a_rollback_that_reports_the_commit_itself_is_failed_after_the_commit`
def test_a_rollback_that_reports_the_commit_itself_is_failed_after_the_commit() raises:
    assert_equal(
        next(
            Step.ROLLBACK,
            Outcome.FAILURE,
            _report(Class.RELEASE, False, _no_secs()),
            Context(),
        ),
        Next.report(_failed(Phase.AFTER_COMMIT, Class.RELEASE)),
    )
    assert_equal(
        next(
            Step.ROLLBACK,
            Outcome.FAILURE,
            _report(Class.RELEASE, True, _no_secs()),
            Context(),
        ),
        Next.report(Verdict.halt()),
    )


# contract.rs `the_context_remembers_the_commit_and_the_pending_promotion`
def test_the_context_remembers_the_commit_and_the_pending_promotion() raises:
    var c = Context()
    c.observe(Step.PREPARE, StepReport())
    assert_true(not c.committed and not c.promotion_pending)
    var pending = StepReport()
    pending.promotion_pending = True
    c.observe(Step.VERIFY, pending)
    assert_true(c.promotion_pending and not c.committed)
    # the last verify decides, and a later step's own flag does not
    c.observe(Step.CLEANUP, StepReport())
    assert_true(c.promotion_pending)
    c.observe(Step.VERIFY, StepReport())
    assert_true(not c.promotion_pending)
    c.observe(Step.CUTOVER, _report(Class.RELEASE, False, _no_secs()))
    assert_true(c.committed)
    # a commit is not undone by a later step that says nothing
    c.observe(Step.VERIFY, StepReport())
    assert_true(c.committed)


# --- a rollback deferred by a busy package manager ---------------------------


def _busy() raises -> StepReport:
    """The last line the daemon's installer ends a rollback with when the
    package manager's lock stayed held: exit 75, `environment`,
    `package_manager_busy`, retry after 60 seconds."""
    try:
        return StepReport.parse_line(
            '{"class":"environment","reason":"package_manager_busy","detail":"the'
            " package manager's lock was held for 300s of 300s (dpkg): dpkg:"
            " error: dpkg frontend lock was locked by another process with pid"
            ' 2058171","retry_after_secs":60}'
        )
    except e:
        raise Error(String(e))


def _spent(committed: Bool) -> Context:
    """A context whose retries are spent, `committed` as given."""
    var ctx = Context()
    ctx.committed = committed
    ctx.then = Optional[Verdict](_failed(Phase.BEFORE_COMMIT, Class.RELEASE))
    return ctx^


# busy_rollback.rs `the_reason_is_the_installers_token`
def test_the_reason_is_the_installers_token() raises:
    assert_equal(REASON_PACKAGE_MANAGER_BUSY, "package_manager_busy")
    assert_true(is_reason_token(REASON_PACKAGE_MANAGER_BUSY))
    var busy = _busy()
    assert_true(Bool(busy.reason))
    assert_equal(busy.reason.value(), REASON_PACKAGE_MANAGER_BUSY)
    assert_true(busy.class_ == Class.ENVIRONMENT)


# busy_rollback.rs `a_rollback_deferred_by_a_busy_package_manager_ends_deferred_not_in_a_halt`
def test_a_rollback_deferred_by_a_busy_package_manager_ends_deferred_not_in_a_halt() raises:
    assert_equal(
        next(Step.ROLLBACK, Outcome.DEFERRED, _busy(), _spent(False)),
        Next.report(Verdict.deferred(_secs(60))),
    )
    var no_wait = _busy()
    no_wait.retry_after_secs = None
    assert_equal(
        next(Step.ROLLBACK, Outcome.DEFERRED, no_wait, Context()),
        Next.report(Verdict.deferred(_no_secs())),
    )


# busy_rollback.rs `a_busy_rollback_is_run_again_while_retries_are_left`
def test_a_busy_rollback_is_run_again_while_retries_are_left() raises:
    var left = _spent(False)
    left.retries_left = True
    assert_equal(
        next(Step.ROLLBACK, Outcome.DEFERRED, _busy(), left),
        Next.again(Step.ROLLBACK, _secs(60)),
    )


# busy_rollback.rs `every_other_spent_rollback_keeps_its_row`
def test_every_other_spent_rollback_keeps_its_row() raises:
    assert_equal(
        next(Step.ROLLBACK, Outcome.DEFERRED, _busy(), _spent(True)),
        Next.report(Verdict.halt()),
    )
    var committing = _busy()
    committing.reversible = False
    committing.reversible_stated = True
    assert_equal(
        next(Step.ROLLBACK, Outcome.DEFERRED, committing, _spent(False)),
        Next.report(_failed(Phase.AFTER_COMMIT, Class.ENVIRONMENT)),
    )
    assert_equal(
        next(Step.ROLLBACK, Outcome.FAILURE, _busy(), _spent(False)),
        Next.report(Verdict.halt()),
    )
    # a rollback deferred for any other reason is still a halt once its
    # retries are spent
    var other = _busy()
    other.reason = Optional[String]("leases_live")
    assert_equal(
        next(Step.ROLLBACK, Outcome.DEFERRED, other, _spent(False)),
        Next.report(Verdict.halt()),
    )
    var none = _busy()
    none.reason = None
    assert_equal(
        next(Step.ROLLBACK, Outcome.DEFERRED, none, _spent(False)),
        Next.report(Verdict.halt()),
    )


# --- the steps the updater runs alone -----------------------------------------


# uninstall_step.rs `uninstall_step_is_parsed_and_listed_in_the_contract` and
# maintenance_steps.rs `drain_and_resume_are_words_of_the_contract_outside_the_five_steps`
# (the words and the list of the five; the command line is the Rust crate's)
def test_the_three_alone_steps_have_their_words_outside_the_five() raises:
    var five = Step.all()
    assert_equal(len(five), 5)
    var words: List[String] = [
        "prepare",
        "cutover",
        "verify",
        "rollback",
        "cleanup",
    ]
    for i in range(5):
        assert_equal(String(five[i].name()), words[i])
    var alone: List[Step] = [Step.UNINSTALL, Step.DRAIN, Step.RESUME]
    var alone_words: List[String] = ["uninstall", "drain", "resume"]
    for i in range(3):
        assert_equal(String(alone[i].name()), alone_words[i])
        assert_equal(String(alone[i]), alone_words[i])
        for step in five:
            assert_true(step != alone[i])


def _alone_cases() -> List[Verdict]:
    """What each outcome of an alone step reports, for the report of
    `environment` with a retry of 120 seconds, in the order success,
    failure, deferred, halt."""
    var cases = List[Verdict]()
    cases.append(Verdict.succeeded(False))
    cases.append(_failed(Phase.BEFORE_COMMIT, Class.ENVIRONMENT))
    cases.append(Verdict.deferred(_secs(120)))
    cases.append(Verdict.halt())
    return cases^


# uninstall_step.rs `uninstall_step_is_parsed_and_listed_in_the_contract`
# (the outcomes) and maintenance_steps.rs
# `drain_and_resume_report_their_own_verdict`
def test_uninstall_drain_and_resume_report_their_own_verdict() raises:
    var report = StepReport()
    report.class_ = Class.ENVIRONMENT
    report.retry_after_secs = _secs(120)
    var ctx = Context()
    var cases = _alone_cases()
    var outcomes = _four_outcomes()
    var alone: List[Step] = [Step.UNINSTALL, Step.DRAIN, Step.RESUME]
    for step in alone:
        for i in range(4):
            var got = next(step, outcomes[i], report, ctx)
            assert_equal(got, Next.report(cases[i]), String(step, " ", outcomes[i]))
            assert_true(got.kind == NextKind.REPORT)


# the alone steps read nothing of the context: a commit, a pending promotion
# and a verdict recorded for a rollback change nothing
def test_an_alone_step_ignores_the_context_of_an_update() raises:
    var report = StepReport()
    var ctx = _ctx(True, True, True)
    ctx.promotion_pending = True
    ctx.then = Optional[Verdict](Verdict.halt())
    var alone: List[Step] = [Step.UNINSTALL, Step.DRAIN, Step.RESUME]
    for step in alone:
        assert_equal(
            next(step, Outcome.SUCCESS, report, ctx),
            Next.report(Verdict.succeeded(False)),
        )
        assert_equal(
            next(step, Outcome.FAILURE, report, ctx),
            Next.report(_failed(Phase.BEFORE_COMMIT, Class.RELEASE)),
        )


# the words of the phases and verdicts, and the Debug text of a verdict
def test_a_verdict_writes_as_rusts_debug_does() raises:
    assert_equal(
        String(Verdict.succeeded(False)),
        "Succeeded { promotion_pending: false }",
    )
    assert_equal(
        String(_failed(Phase.BEFORE_COMMIT, Class.RELEASE)),
        "Failed { phase: BeforeCommit, class: Release }",
    )
    assert_equal(
        String(Verdict.deferred(_secs(30))),
        "Deferred { retry_after_secs: Some(30) }",
    )
    assert_equal(
        String(Verdict.deferred(_no_secs())),
        "Deferred { retry_after_secs: None }",
    )
    assert_equal(String(Verdict.halt()), "Halt")
    assert_equal(String(Phase.GATE_ENVIRONMENT), "gate_environment")
    assert_equal(String(Phase.AFTER_COMMIT), "after_commit")
    assert_true(Verdict.halt().kind == VerdictKind.HALT)


def test_every_phase_writes_its_word() raises:
    assert_equal(String(Phase.BEFORE_COMMIT), "before_commit")
    assert_equal(String(Phase.GATE_RELEASE), "gate_release")
    assert_equal(String(Phase.GATE_ENVIRONMENT), "gate_environment")
    assert_equal(String(Phase.AFTER_COMMIT), "after_commit")
    assert_equal(String(Phase.HALT), "halt")


def test_a_failed_verdict_writes_every_phase_and_class_as_rusts_debug_does() raises:
    assert_equal(
        String(_failed(Phase.GATE_RELEASE, Class.RELEASE)),
        "Failed { phase: GateRelease, class: Release }",
    )
    assert_equal(
        String(_failed(Phase.GATE_ENVIRONMENT, Class.ENVIRONMENT)),
        "Failed { phase: GateEnvironment, class: Environment }",
    )
    assert_equal(
        String(_failed(Phase.AFTER_COMMIT, Class.RELEASE)),
        "Failed { phase: AfterCommit, class: Release }",
    )
    assert_equal(
        String(_failed(Phase.HALT, Class.RELEASE)),
        "Failed { phase: Halt, class: Release }",
    )
    assert_equal(
        String(Verdict.succeeded(True)),
        "Succeeded { promotion_pending: true }",
    )


def test_a_verdict_is_equal_only_when_every_field_is() raises:
    var base = _failed(Phase.GATE_RELEASE, Class.RELEASE)
    assert_true(base == _failed(Phase.GATE_RELEASE, Class.RELEASE))
    assert_false(base == Verdict.halt())
    assert_false(Verdict.succeeded(True) == Verdict.succeeded(False))
    assert_false(base == _failed(Phase.AFTER_COMMIT, Class.RELEASE))
    assert_false(base == _failed(Phase.GATE_RELEASE, Class.ENVIRONMENT))
    assert_false(Verdict.deferred(_secs(1)) == Verdict.deferred(_secs(2)))
    assert_false(Verdict.deferred(_secs(1)) == Verdict.deferred(_no_secs()))
    assert_false(Verdict.deferred(_no_secs()) == Verdict.deferred(_secs(1)))
    assert_true(Verdict.deferred(_secs(1)) == Verdict.deferred(_secs(1)))


def test_a_next_writes_every_kind_as_rusts_debug_does() raises:
    assert_equal(String(Next.run(Step.CUTOVER)), "Run(Cutover)")
    assert_equal(
        String(Next.again(Step.VERIFY, _secs(5))),
        "Again { step: Verify, after_secs: Some(5) }",
    )
    assert_equal(
        String(Next.again(Step.ROLLBACK, _no_secs())),
        "Again { step: Rollback, after_secs: None }",
    )
    assert_equal(
        String(Next.rollback(Verdict.halt())), "Rollback { then: Halt }"
    )
    assert_equal(String(Next.report(Verdict.halt())), "Report(Halt)")


def test_every_step_writes_its_name_in_a_next() raises:
    var steps = _all_eight()
    var names: List[String] = [
        "Prepare",
        "Cutover",
        "Verify",
        "Rollback",
        "Cleanup",
        "Uninstall",
        "Drain",
        "Resume",
    ]
    for i in range(len(steps)):
        assert_equal(String(Next.run(steps[i])), "Run(" + names[i] + ")")


def test_a_next_is_equal_only_when_every_field_is() raises:
    var base = Next.again(Step.VERIFY, _secs(5))
    assert_true(base == Next.again(Step.VERIFY, _secs(5)))
    assert_false(base == Next.report(Verdict.halt()))
    assert_false(base == Next.again(Step.CLEANUP, _secs(5)))
    assert_false(base == Next.again(Step.VERIFY, _secs(6)))
    assert_false(base == Next.again(Step.VERIFY, _no_secs()))
    assert_false(Next.again(Step.VERIFY, _no_secs()) == base)
    assert_false(
        Next.report(Verdict.halt()) == Next.report(Verdict.succeeded(False))
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
