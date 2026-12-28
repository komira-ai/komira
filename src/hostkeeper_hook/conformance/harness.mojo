# =============================================================================
# hostkeeper_hook/conformance/harness.mojo -- the conformance harness: runs a
# service's real hook against a fake service and checks that it keeps the
# contract.
# =============================================================================
#
# The hook is any executable: the harness is given its path and `hook_args`,
# starts it as the updater would (`<executable> <hook_args> <step>
# [<artifact>] --params <file>`, an empty environment but what the fake
# service names, standard input empty, a process group of its own) and judges
# what it does from outside. The start is the caller's `HookRunner`.
#
# A service's test implements `FakeService` (the world its hook acts on, in a
# directory) and calls `check`. The checks:
#
#  1. Well-formed ends. Every run exits 0, 1, 75 or 76, never by a signal, and
#     writes the JSON last line (strictly read); 75 carries `retry_after_secs`.
#  2. Run twice. Each step of a successful update, and `rollback`, run twice in
#     a row: the second run ends the same way and leaves the world as the
#     first left it.
#  3. Nothing outside the record. No run changes the staged release or
#     `outside/`, the permissions of an entry there included.
#  4. Rollback tells the truth. After `cutover`, a `rollback` that says it was
#     reversible (the default) leaves the world as it was before `prepare`,
#     with nothing of the update left behind; `cleanup` after a rollback
#     changes nothing.
#  5. Crash-resume. The hook is killed at every kill point its fake service
#     reaches, and at every step boundary the step is run again after it
#     finished; running on from there reaches the world an uninterrupted run
#     reaches.
#  6. The sequences. The updater's own next-step table (`next`) is driven
#     through success, and through a failure, a deferral and a halt at each
#     step, with faults the fake service injects: the hook ends each step as
#     injected, and a deferral leaves the world as it was.
#  7. Unknown reserved keys. A params file with an `updater.*` key the hook
#     does not know is no reason for any step of an update to refuse.
#  8. One at a time. With an exclusive lock held on the record directory,
#     every step refuses (exit 1) and changes nothing.
#  9. Drain and resume, for a hook that has them (`with_drain`; see
#     drain.mojo).
#
# The params file is written once per sandbox and given to every step: the
# staged release (byte for byte the argument of `prepare`), the target and the
# previous version, the promotion ceiling and the fake's own table.
#
# Nothing here waits for a time. Allowances (`with_allowances`) are in
# allow.mojo.
#
# Port of `conformance/mod.rs` and `drain.rs`; the kill-point protocol is
# sandbox.mojo's, and the record lock is held with the package's own `_flock`.
# =============================================================================

from hostkeeper_hook._ffi import _close, _flock, _open_dir_path, _os_error
from hostkeeper_hook.conformance.allow import Allowances
from hostkeeper_hook.conformance.drain import (
    DEADLINE_SCENARIO,
    DRAIN_PARAMS,
    DRAIN_SCENARIO,
    PASSED_DEADLINE,
    _cut_work,
    _drain_params,
)
from hostkeeper_hook.conformance.sandbox import (
    COUNT_FILE,
    GATE_DIR_VAR,
    KILL_AT_VAR,
    Sandbox,
    Tree,
    _changed_with_modes,
    changes,
)
from hostkeeper_hook.conformance.types import (
    FakeService,
    Fault,
    HookCommand,
    HookRunner,
    Injection,
    Scenarios,
    StepRun,
    Summary,
    Trace,
)
from hostkeeper_hook.conformance.support import (
    Done,
    Measured,
    Run,
    _guarded,
    _one,
    _require,
    _rollback_path,
    _scenario_name,
    _size,
    _slice,
    _snap,
    _state,
    _success_path,
    _two,
    _world,
    _write,
)
from hostkeeper_hook.conformance.violation import Violation
from hostkeeper_hook.line import StepReport
from hostkeeper_hook.next import Context, NextKind, Verdict, VerdictKind, next
from hostkeeper_hook.outcome import Outcome
from hostkeeper_hook.params import (
    ARTIFACT_DIGEST_KEY,
    PREVIOUS_RELEASE_KEY,
    PREVIOUS_VERSION_KEY,
    STAGED_RELEASE_KEY,
    TARGET_VERSION_KEY,
    Scalar,
)
from hostkeeper_hook.step import Step

comptime RETRIES = 2
"""How many times the harness lets `verify` be deferred, and `cleanup` and
`rollback` be retried, before it says the deadline has passed or the retries
are used up. Counts, not times."""

comptime PROBE_KEY = "updater.conformance_probe"
"""A reserved key the harness invents, to see that a hook ignores what it does
not know."""

comptime ARTIFACT_DIGEST = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
"""The artifact digest the harness puts in the params file: a fixed identity of
the right shape (the harness stages no real tree to hash)."""

comptime TARGET_VERSION = "2.0.0"
"""The target version the harness puts in the params file."""

comptime PREVIOUS_VERSION = "1.0.0"
"""The previous version the harness puts in the params file."""

comptime CEILING_SECS = 3600
"""The seconds the harness puts in the reserved ceiling of the params file."""


struct Conformance[F: FakeService, R: HookRunner](Movable):
    """The harness: a hook, a fake service, the way to run the hook and a
    directory to make sandboxes in."""

    var hook: HookCommand
    var fake: Self.F
    var runner: Self.R
    var base: String
    var sandboxes: Int
    var first_install: Bool
    var allow: Allowances
    var drains: Bool

    def __init__(
        out self,
        var hook: HookCommand,
        var fake: Self.F,
        var runner: Self.R,
        base: String,
    ):
        """A harness for `hook`, which makes its sandboxes under `base` (a
        directory of the caller's, which the harness fills and does not
        remove)."""
        self.hook = hook^
        self.fake = fake^
        self.runner = runner^
        self.base = base
        self.sandboxes = 0
        self.first_install = False
        self.allow = Allowances()
        self.drains = False

    def with_drain(var self) -> Self:
        """Runs check 9 (drain.mojo) in `check_all` too: for a hook whose
        manifest names `[hook] drain` and `[hook] resume` as `drain` and
        `resume`. Without it, the harness runs neither step."""
        self.drains = True
        return self^

    def with_allowances(var self, var allow: Allowances) -> Self:
        """Accepts the behaviours `allow` declares (see `Allowances`); without
        it, none. The first-install allowance covers the first-install
        `rollback` of `idempotence` only: combined with `with_first_install`,
        `check_all` still refuses a declined rollback in crash-resume and in
        the sequences."""
        self.allow = allow^
        return self^

    def with_first_install(var self) -> Self:
        """Runs the checks as a first install: the params file has neither
        previous release nor previous version. The default is an update,
        which has both."""
        self.first_install = True
        return self^

    def check_all(mut self) raises Violation -> Summary:
        """All the checks of the header; check 9 only with `with_drain`."""
        self.idempotence()
        var kill_points = self.crash_resume()
        var runs = self.scenarios()
        if self.drains:
            var drained = self.drain_resume()
            for i in range(len(drained.ran)):
                runs.ran.append(drained.ran[i])
            for i in range(len(drained.skipped)):
                runs.skipped.append(drained.skipped[i])
        self.tolerates_unknown_updater_keys()
        self.exclusive_record()
        # The same update as a first install: no previous release or version
        # in the params.
        self.first_install = True
        var failure: Optional[Violation] = None
        try:
            self.idempotence()
        except e:
            failure = Optional[Violation](e.copy())
        self.first_install = False
        if failure:
            raise failure.value().copy()
        return Summary(kill_points, runs.ran.copy(), runs.skipped.copy())

    # --- the sandbox and what is run in it -----------------------------------

    def fresh(mut self) raises Violation -> Sandbox:
        """A new sandbox, initialised by the fake, with the params file
        written."""
        self.sandboxes += 1
        var sandbox: Sandbox
        try:
            sandbox = Sandbox.create(self.base + "/run-" + String(self.sandboxes))
        except e:
            raise Violation.io_error(String(e))
        try:
            self.fake.init(sandbox)
        except e:
            raise Violation.io_error(String(e))
        self.write_params(sandbox, False)
        return sandbox^

    def write_params(self, sandbox: Sandbox, probe: Bool) raises Violation:
        """One file for the whole update, the same for every step, as the
        updater writes it. With `probe`, one `updater.*` key no hook knows."""
        var params = self.fake.params().with_promotion_ceiling_secs(
            UInt64(CEILING_SECS)
        )
        params.insert(STAGED_RELEASE_KEY, Scalar.text(sandbox.artifact()))
        params.insert(TARGET_VERSION_KEY, Scalar.text(String(TARGET_VERSION)))
        params.insert(ARTIFACT_DIGEST_KEY, Scalar.text(String(ARTIFACT_DIGEST)))
        if not self.first_install:
            # An update has both, and the previous release is a real tree.
            _write(sandbox.previous() + "/VERSION", String(PREVIOUS_VERSION))
            params.insert(PREVIOUS_RELEASE_KEY, Scalar.text(sandbox.previous()))
            params.insert(
                PREVIOUS_VERSION_KEY, Scalar.text(String(PREVIOUS_VERSION))
            )
        if probe:
            params.insert(PROBE_KEY, Scalar.text(String("x")))
        _write(sandbox.control() + "/params.toml", params.to_toml())

    def exec_at(
        mut self, sandbox: Sandbox, step: Step, kill_at: Int
    ) raises Violation -> Run:
        """Runs `step` once and checks only that it left the artifact and
        `outside/` alone; `kill_at` above zero stops it at that kill point."""
        var file = String("params.toml")
        if step == Step.DRAIN or step == Step.RESUME:
            file = String(DRAIN_PARAMS)
        var args = self.hook.hook_args.copy()
        args.append(String(step.name()))
        if step == Step.PREPARE:
            args.append(sandbox.artifact())
        args.append("--params")
        args.append(sandbox.control() + "/" + file)
        var before = _guarded(sandbox)
        var run = self._run_step(sandbox, args, kill_at)
        var moved = _changed_with_modes(before, _guarded(sandbox))
        if len(moved) > 0:
            raise Violation.wrote_outside(step, moved^)
        return run^

    def _run_step(
        mut self, sandbox: Sandbox, args: List[String], kill_at: Int
    ) raises Violation -> Run:
        """One run of the hook: the kill-point count file emptied first, the
        fake's environment and the two kill-point variables, the sandbox as
        the working directory; the count file's size afterwards is the kill
        points reached."""
        var count = sandbox.control() + "/" + COUNT_FILE
        _write(count, "")
        var env = self.fake.env(sandbox)
        env.append(String(GATE_DIR_VAR) + "=" + sandbox.control())
        env.append(String(KILL_AT_VAR) + "=" + String(kill_at))
        var ran: StepRun
        try:
            ran = self.runner.run(self.hook.executable, args, env, sandbox.root())
        except e:
            raise Violation.io_error(String(e))
        return Run(ran, _size(count))

    def exec(mut self, sandbox: Sandbox, step: Step) raises Violation -> Done:
        """Runs `step` and reads how it ended, refusing an end the contract
        does not allow."""
        var run = self.exec_at(sandbox, step, 0)
        if not run.code:
            raise Violation.died_by_signal(step)
        var code = run.code.value()
        var known = Outcome.from_code(code)
        if not known:
            raise Violation.unknown_exit(step, code, run.stderr)
        var outcome = known.value()
        var report: StepReport
        try:
            report = StepReport.from_stdout(run.stdout)
        except error:
            raise Violation.line(step, error.copy(), run.stderr)
        if outcome == Outcome.DEFERRED and not report.retry_after_secs:
            raise Violation.deferred_without_retry_after(step)
        return Done(outcome, report^, run^)

    def exec_ok(mut self, sandbox: Sandbox, step: Step) raises Violation -> Done:
        """Runs `step` and requires success."""
        var done = self.exec(sandbox, step)
        _require(step, Outcome.SUCCESS, done.outcome)
        return done^

    def twice(mut self, sandbox: Sandbox, step: Step) raises Violation -> Done:
        """Runs `step` twice in a row and requires the second to be a no-op.
        Returns the first."""
        var first = self.exec_ok(sandbox, step)
        return self.again(sandbox, step, first^)

    def again(
        mut self, sandbox: Sandbox, step: Step, var first: Done
    ) raises Violation -> Done:
        """Runs `step` again after `first` and requires the same end and no
        change."""
        var before = _state(sandbox)
        var second = self.exec(sandbox, step)
        if not (second.outcome == first.outcome):
            raise Violation.rerun_outcome_changed(
                step, first.outcome, second.outcome
            )
        if second.report.reversible != first.report.reversible:
            var allowed = step == Step.ROLLBACK and self.allow.rollback_reversible_rise(
                first.report.reversible, second.report.reversible
            )
            if not allowed:
                raise Violation.rerun_reversible_changed(
                    step, first.report.reversible, second.report.reversible
                )
        var moved = changes(before, _state(sandbox))
        if len(moved) > 0:
            raise Violation.not_idempotent(step, moved^)
        return first^

    def finished(self, sandbox: Sandbox) raises Violation:
        """After a successful `cleanup`: nothing of the update left."""
        var left: List[String]
        try:
            left = self.fake.residue(sandbox)
        except e:
            raise Violation.io_error(String(e))
        if len(left) > 0:
            raise Violation.residue_left(Step.CLEANUP, left^)

    def rolled_back(
        self, sandbox: Sandbox, start: Tree, report: StepReport
    ) raises Violation:
        """After a successful `rollback`: if it said it was reversible, the
        world is as it was at `start` and nothing of the update is left."""
        if not report.reversible:
            return
        var left: List[String]
        try:
            left = self.fake.residue(sandbox)
        except e:
            raise Violation.io_error(String(e))
        if len(left) > 0:
            raise Violation.residue_left(Step.ROLLBACK, left^)
        var moved = changes(start, _world(sandbox))
        if len(moved) > 0:
            raise Violation.rollback_claims_reversible(moved^)

    # --- checks 1 to 4 -------------------------------------------------------

    def idempotence(mut self) raises Violation:
        """Each step of a successful update run twice, then the same for
        `rollback` after `cutover`, then `cleanup` after the rollback."""
        var sandbox = self.fresh()
        var path = _success_path()
        for i in range(len(path)):
            _ = self.twice(sandbox, path[i])
        self.finished(sandbox)

        var second = self.fresh()
        var start = _world(second)
        _ = self.exec_ok(second, Step.PREPARE)
        _ = self.exec_ok(second, Step.CUTOVER)
        var cut_over = _state(second)
        var first = self.exec(second, Step.ROLLBACK)
        if self.declined(first):
            self.declined_twice(second, cut_over, first)
        else:
            _require(Step.ROLLBACK, Outcome.SUCCESS, first.outcome)
            var rolled = self.again(second, Step.ROLLBACK, first^)
            self.rolled_back(second, start, rolled.report)
        # The hook must not finish an update that was rolled back.
        var before = _world(second)
        _ = self.exec(second, Step.CLEANUP)
        var moved = changes(before, _world(second))
        if len(moved) > 0:
            raise Violation.cleanup_committed(moved^)

    def declined(self, done: Done) -> Bool:
        """Whether a `rollback` that ended as `done` declined to roll back a
        first install (`Allowances.first_install_rollback_may_fail`)."""
        return self.allow.rollback_may_fail(
            self.first_install, done.outcome, done.report
        )

    def declined_twice(
        mut self, sandbox: Sandbox, cut_over: Tree, first: Done
    ) raises Violation:
        """After a `rollback` that declined (`first`): it changed nothing since
        `cut_over`, and run again it fails the same way, with the same reason
        and the same `reversible` (which decides between `Failed(after_commit)`
        and `halt` after a failed rollback), and changes nothing."""
        var moved = changes(cut_over, _state(sandbox))
        if len(moved) > 0:
            raise Violation.declined_rollback_changed(moved^)
        var second = self.exec(sandbox, Step.ROLLBACK)
        if not (second.outcome == first.outcome):
            raise Violation.rerun_outcome_changed(
                Step.ROLLBACK, first.outcome, second.outcome
            )
        if not _same_reason(first.report.reason, second.report.reason):
            raise Violation.rerun_reason_changed(
                Step.ROLLBACK,
                first.report.reason.copy(),
                second.report.reason.copy(),
            )
        if second.report.reversible != first.report.reversible:
            raise Violation.rerun_reversible_changed(
                Step.ROLLBACK, first.report.reversible, second.report.reversible
            )
        moved = changes(cut_over, _state(sandbox))
        if len(moved) > 0:
            raise Violation.not_idempotent(Step.ROLLBACK, moved^)

    # --- check 5 -------------------------------------------------------------

    def measured(mut self, sandbox: Sandbox, step: Step) raises Violation -> Measured:
        """Runs `step`, requires success, and returns its kill points and
        whether it changed the world or the record."""
        var before = _state(sandbox)
        var done = self.exec_ok(sandbox, step)
        var moved = changes(before, _state(sandbox))
        return Measured(step, done.run.gates, len(moved) > 0)

    def crash_resume(mut self) raises Violation -> Int:
        """Stops each step at each of its kill points, and runs each step
        again after it finished; in both cases runs on to the end and compares
        the world with an uninterrupted run's. Returns the number of kill
        points."""
        var sandbox = self.fresh()
        var path = _success_path()
        var points = List[Measured]()
        for i in range(len(path)):
            points.append(self.measured(sandbox, path[i]))
        self.finished(sandbox)
        var want = _state(sandbox)
        # The rollback path of the same update.
        var rolled = self.fresh()
        var before_rollback = _rollback_path()
        for i in range(len(before_rollback)):
            _ = self.exec_ok(rolled, before_rollback[i])
        points.append(self.measured(rolled, Step.ROLLBACK))
        var rollback_want = _state(rolled)

        var total = 0
        for i in range(len(points)):
            total += points[i].gates
        if total == 0:
            raise Violation.no_kill_points()
        # A step that changed things and reached no kill point, even when
        # others did.
        for i in range(len(points)):
            if points[i].gates == 0 and points[i].changed:
                raise Violation.step_without_kill_points(points[i].step)
        for index in range(len(path)):
            self.resume_each(
                _slice(path, 0, index),
                _slice(path, index, len(path)),
                points[index].gates,
                want,
            )
        var only_rollback = List[Step]()
        only_rollback.append(Step.ROLLBACK)
        self.resume_each(
            before_rollback, only_rollback, points[len(path)].gates, rollback_want
        )
        return total

    def resume_each(
        mut self,
        before: List[Step],
        rest: List[Step],
        gates: Int,
        want: Tree,
    ) raises Violation:
        """`resume` after the first of `rest` finished, then stopped at each of
        its `gates` kill points in order, each given the state the kill point
        before it left."""
        _ = self.resume(before, rest, 0, want, None)
        var previous: Optional[Tree] = None
        for kill_at in range(1, gates + 1):
            var at_kill = self.resume(before, rest, kill_at, want, previous)
            previous = Optional[Tree](at_kill^)

    def resume(
        mut self,
        before: List[Step],
        rest: List[Step],
        kill_at: Int,
        want: Tree,
        previous: Optional[Tree],
    ) raises Violation -> Tree:
        """Runs `before`, then the first of `rest` stopped at kill point
        `kill_at` (or, for `0`, to its end), then all of `rest`; the state
        must be `want`, but for a cordon left to lapse when the kill is in its
        window (`Allowances.lapsing_cordon`), judged against `previous`, the
        state the kill point before this one left (`None`: the step's start).
        Returns the state at the kill. The window is judged on which paths
        exist, since `previous` comes from another sandbox."""
        var sandbox = self.fresh()
        for i in range(len(before)):
            _ = self.exec_ok(sandbox, before[i])
        var start = _state(sandbox)
        var step = rest[0]
        if kill_at == 0:
            _ = self.exec_ok(sandbox, step)
        else:
            var run = self.exec_at(sandbox, step, kill_at)
            if not run.parked:
                raise Violation.kill_point_vanished(step, kill_at)
        var at_kill = _state(sandbox)
        for i in range(len(rest)):
            _ = self.exec_ok(sandbox, rest[i])
        var got = _state(sandbox)
        var window = False
        if kill_at > 0:
            if previous:
                window = self.allow.in_cordon_window(previous.value(), at_kill)
            else:
                window = self.allow.in_cordon_window(start, at_kill)
        var moved: List[String]
        if window:
            var pair = self.allow.without_lapsed(want, got)
            moved = changes(pair.want, pair.got)
        else:
            moved = changes(want, got)
        if len(moved) > 0:
            raise Violation.crash_resume_diverges(step, kill_at, moved^)
        return at_kill^

    # --- check 6 -------------------------------------------------------------

    def scenarios(mut self) raises Violation -> Scenarios:
        """Success, then a failure, a deferral and a halt at each of the four
        steps, and a few failures of `rollback` itself. Returns the scenarios
        run and those the fake cannot make."""
        var lists = List[List[Injection]]()
        lists.append(List[Injection]())
        var path = _success_path()
        for i in range(len(path)):
            lists.append(_one(path[i], Fault.FAIL))
            lists.append(_one(path[i], Fault.DEFER))
            lists.append(_one(path[i], Fault.HALT))
        lists.append(_two(Step.CUTOVER, Fault.FAIL, Step.ROLLBACK, Fault.FAIL))
        lists.append(_two(Step.CUTOVER, Fault.FAIL, Step.ROLLBACK, Fault.DEFER))
        lists.append(_two(Step.VERIFY, Fault.FAIL, Step.ROLLBACK, Fault.FAIL))
        var out = Scenarios()
        for i in range(len(lists)):
            var name = _scenario_name(lists[i])
            if self.scenario(lists[i]):
                out.ran.append(name^)
            else:
                out.skipped.append(name^)
        return out^

    def scenario(
        mut self, faults: List[Injection]
    ) raises Violation -> Optional[Trace]:
        """Drives the updater's table with these faults injected: `None` if
        the fake cannot make one of them."""
        var sandbox = self.fresh()
        for i in range(len(faults)):
            var made: Bool
            try:
                made = self.fake.inject(sandbox, faults[i].step, faults[i].fault)
            except e:
                raise Violation.io_error(String(e))
            if not made:
                return None
        var start = _world(sandbox)
        var ctx = Context()
        var step = Step.PREPARE
        var steps = List[Step]()
        var outcomes = List[Outcome]()
        var tried_steps = List[Step]()
        var tried_counts = List[Int]()
        var result: Optional[Trace] = None
        var running = True
        while running:
            var done = self.exec(sandbox, step)
            var wanted = Outcome.SUCCESS
            for i in range(len(faults)):
                if faults[i].step == step:
                    wanted = faults[i].fault.outcome()
                    break
            _require(step, wanted, done.outcome)
            steps.append(step)
            outcomes.append(done.outcome)
            if step == Step.ROLLBACK and done.outcome == Outcome.SUCCESS:
                self.rolled_back(sandbox, start, done.report)
            ctx.observe(step, done.report)
            var tried = 0
            var seen = -1
            for i in range(len(tried_steps)):
                if tried_steps[i] == step:
                    seen = i
            if seen < 0:
                tried_steps.append(step)
                tried_counts.append(1)
                tried = 1
            else:
                tried_counts[seen] += 1
                tried = tried_counts[seen]
            ctx.retries_left = tried <= RETRIES
            ctx.verify_deadline_passed = tried > RETRIES
            var move = next(step, done.outcome, done.report, ctx)
            if move.kind == NextKind.RUN or move.kind == NextKind.AGAIN:
                step = move.step
            elif move.kind == NextKind.ROLLBACK:
                ctx.then = Optional[Verdict](move.verdict.copy())
                step = Step.ROLLBACK
            else:
                self.concluded(sandbox, start, move.verdict)
                result = Optional[Trace](
                    Trace(steps.copy(), outcomes.copy(), move.verdict.copy())
                )
                running = False
        return result^

    def concluded(
        self, sandbox: Sandbox, start: Tree, verdict: Verdict
    ) raises Violation:
        """A deferral leaves the world as it was."""
        if verdict.kind == VerdictKind.DEFERRED:
            var moved = changes(start, _world(sandbox))
            if len(moved) > 0:
                raise Violation.deferred_left_state(moved^)

    # --- checks 7 and 8 ------------------------------------------------------

    def tolerates_unknown_updater_keys(mut self) raises Violation:
        """A params file with one more `updater.*` key than the hook knows is
        no reason to refuse: the updater may add reserved keys without
        breaking an older hook. Every step of an update reads that one file,
        so each runs with the key: the successful update, and `rollback` after
        `cutover` (a rollback that declines a first install, as allowed, is no
        refusal)."""
        var rolled_back = List[Step]()
        rolled_back.append(Step.PREPARE)
        rolled_back.append(Step.CUTOVER)
        rolled_back.append(Step.ROLLBACK)
        var paths = List[List[Step]]()
        paths.append(_success_path())
        paths.append(rolled_back^)
        for p in range(len(paths)):
            var sandbox = self.fresh()
            self.write_params(sandbox, True)
            for i in range(len(paths[p])):
                var step = paths[p][i]
                var done = self.exec(sandbox, step)
                var declined = step == Step.ROLLBACK and self.declined(done)
                if not (done.outcome == Outcome.SUCCESS) and not declined:
                    raise Violation.refused_updater_key(step, done.outcome)

    def exclusive_record(mut self) raises Violation:
        """With an exclusive lock held on the record directory, each step
        refuses and changes nothing; once the lock is released, a step runs."""
        var sandbox = self.fresh()
        var held = _open_dir_path(sandbox.record())
        if held < 0:
            raise Violation.io_error(String(_os_error(Int(held))))
        var locked = _flock(held, True)
        if locked < 0:
            _ = _close(held)
            raise Violation.io_error(String(_os_error(Int(locked))))
        var failure: Optional[Violation] = None
        try:
            self.locked_steps(sandbox)
        except e:
            failure = Optional[Violation](e.copy())
        _ = _flock(held, False)
        _ = _close(held)
        if failure:
            raise failure.value().copy()
        _ = self.exec_ok(sandbox, Step.PREPARE)

    def locked_steps(mut self, sandbox: Sandbox) raises Violation:
        """Each of the five steps run while the record is locked."""
        var world = _world(sandbox)
        var record = _snap(sandbox.record())
        var steps = Step.all()
        for i in range(len(steps)):
            var step = steps[i]
            var done = self.exec(sandbox, step)
            var moved = changes(world, _world(sandbox))
            var in_record = changes(record, _snap(sandbox.record()))
            for j in range(len(in_record)):
                moved.append(in_record[j])
            if not (done.outcome == Outcome.FAILURE) or len(moved) > 0:
                raise Violation.ran_while_locked(step, done.outcome, moved^)

    # --- check 9 -------------------------------------------------------------

    def write_drain_params(
        self, sandbox: Sandbox, deadline: Optional[Int64]
    ) raises Violation:
        """The params file of `drain` and `resume`: the fake's own table, the
        service and the run, and the deadline if there is one."""
        var params = _drain_params(self.fake.params(), deadline)
        _write(sandbox.control() + "/" + DRAIN_PARAMS, params.to_toml())

    def drain_resume(mut self) raises Violation -> Scenarios:
        """Check 9: `resume` alone, `drain` and `resume` each twice, and, if
        the fake can put work in flight, a `drain` past its deadline. Returns
        the scenarios run and those the fake cannot make."""
        self.resume_without_drain()
        self.drain_then_resume()
        var out = Scenarios()
        out.ran.append(String(DRAIN_SCENARIO))
        if self.drain_past_deadline():
            out.ran.append(String(DEADLINE_SCENARIO))
        else:
            out.skipped.append(String(DEADLINE_SCENARIO))
        return out^

    def resume_without_drain(mut self) raises Violation:
        """`resume` with no `drain` before it succeeds and changes neither the
        world nor the record: the updater runs it for every service it may
        have drained, and a service it never drained is left as it was."""
        var sandbox = self.fresh()
        self.write_drain_params(sandbox, None)
        var start = _state(sandbox)
        _ = self.exec_ok(sandbox, Step.RESUME)
        var moved = changes(start, _state(sandbox))
        if len(moved) > 0:
            raise Violation.resume_without_drain_changed(moved^)

    def drain_then_resume(mut self) raises Violation:
        """`drain` twice, then `resume` twice, with no work in flight: each
        second run ends as the first and changes nothing, and after the
        `resume` the world is as it was before the `drain`. With no deadline,
        and again with a passed one: a deadline only matters while work is
        left, so a `drain` with nothing to wait for succeeds."""
        self.drain_then_resume_with(None)
        self.drain_then_resume_with(Optional[Int64](PASSED_DEADLINE))

    def drain_then_resume_with(
        mut self, deadline: Optional[Int64]
    ) raises Violation:
        var sandbox = self.fresh()
        self.write_drain_params(sandbox, deadline)
        var start = _world(sandbox)
        _ = self.twice(sandbox, Step.DRAIN)
        _ = self.twice(sandbox, Step.RESUME)
        var moved = changes(start, _world(sandbox))
        if len(moved) > 0:
            raise Violation.resume_left_drained(moved^)

    def drain_past_deadline(mut self) raises Violation -> Bool:
        """With work in flight that does not end and a deadline that has
        passed, `drain` exits 75, leaves the work as it was and the service
        resumed (the world as before it), and run again ends the same and
        changes nothing; a `resume` after it succeeds and changes nothing in
        the world. `False` if the fake cannot put work in flight."""
        var sandbox = self.fresh()
        var idle = _world(sandbox)
        var started: Bool
        try:
            started = self.fake.start_work(sandbox)
        except e:
            raise Violation.io_error(String(e))
        if not started:
            return False
        var busy = _world(sandbox)
        self.write_drain_params(sandbox, Optional[Int64](PASSED_DEADLINE))
        var first = self.exec(sandbox, Step.DRAIN)
        var after = _world(sandbox)
        # The work: what `start_work` added or changed. Each piece must be as
        # it was.
        var cut = _cut_work(idle, busy, after)
        if len(cut) > 0:
            raise Violation.drain_cut_work(cut^)
        if first.outcome == Outcome.SUCCESS:
            raise Violation.drain_missed_deadline()
        _require(Step.DRAIN, Outcome.DEFERRED, first.outcome)
        var left = changes(busy, after)
        if len(left) > 0:
            raise Violation.deferred_drain_not_resumed(left^)
        _ = self.again(sandbox, Step.DRAIN, first^)
        # The updater runs `resume` after a deferred drain too.
        _ = self.exec_ok(sandbox, Step.RESUME)
        return True


def check[
    F: FakeService, R: HookRunner
](
    var hook: HookCommand, var fake: F, var runner: R, base: String
) raises Violation -> Summary:
    """Runs every check on `hook` against `fake`, in sandboxes made under
    `base` (a directory of the caller's, which the harness fills and does not
    remove)."""
    var harness = Conformance[F, R](hook^, fake^, runner^, base)
    return harness.check_all()


def _same_reason(first: Optional[String], second: Optional[String]) -> Bool:
    """Whether two reasons are the same, both absent included."""
    if not first:
        return not second
    if not second:
        return False
    return first.value() == second.value()
