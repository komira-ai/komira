# =============================================================================
# hostkeeper_hook/conformance/_example_hook.mojo -- the steps of the example
# hook (see _example.mojo for what it does and how it is run). Private to the
# package.
# =============================================================================

from std.os import listdir
from std.os.path import exists

from clock import now_unix_ms

from hostkeeper_hook._ffi import (
    _close,
    _flock,
    _open_dir_path,
    _os_error,
    _readlink,
    _rename,
    _symlink,
)
from hostkeeper_hook.conformance._example_io import (
    _Decline,
    _End,
    _Gate,
    _ParamsText,
    _Stop,
    _chmod_flip,
    _file_name,
    _is_digest,
    _parent,
    _parse_params,
    _read_text,
    _remove_file,
    _write_file,
)
from hostkeeper_hook.line import StepReport
from hostkeeper_hook.outcome import Outcome
from hostkeeper_hook.params import (
    ARTIFACT_DIGEST_KEY,
    DRAIN_DEADLINE_KEY,
    PREVIOUS_RELEASE_KEY,
    RUN_ID_KEY,
    SERVICE_KEY,
    STAGED_RELEASE_KEY,
    TARGET_VERSION_KEY,
)
from hostkeeper_hook.report import Class
from hostkeeper_hook.step import Step

comptime _PROBE_KEY = "updater.conformance_probe"
"""A reserved key the harness invents (`PROBE_KEY` of harness.mojo), which the
`refuses-unknown-updater-key` defects refuse."""


struct _Hook(Movable):
    """The example hook: where it works, how it is told to fail, and the lock
    it holds on its record while it runs."""

    var world: String
    var record: String
    var outside: String
    var faults: String
    var irreversible: Bool
    var defect: String
    var behaviours: List[String]
    var ungated: Bool
    var params_file: String
    var late: Bool
    var gate: Optional[_Gate]
    var lock: Int32

    def __init__(out self):
        self.world = String()
        self.record = String()
        self.outside = String()
        self.faults = String()
        self.irreversible = False
        self.defect = String()
        self.behaviours = List[String]()
        self.ungated = False
        self.params_file = String()
        self.late = False
        self.gate = None
        self.lock = -1

    def is_defect(self, name: String) -> Bool:
        return self.defect == name

    def behaves(self, name: String) -> Bool:
        for i in range(len(self.behaviours)):
            if self.behaviours[i] == name:
                return True
        return False

    def release(mut self):
        """Lets go of the lock on the record."""
        if self.lock >= 0:
            _ = _flock(self.lock, False)
            _ = _close(self.lock)
            self.lock = -1

    def owns_cordons(self) -> Bool:
        """Whether the hook keeps a record of its own cordon, and lifts only
        that one."""
        return (
            self.behaves("cordon-unowned")
            or self.behaves("cordon-recorded-late")
            or self.behaves("cordon-unowned-noted")
            or self.behaves("cordon-recorded-first")
        )

    # --- changes, each behind a kill point -----------------------------------

    def point(self) raises _Stop:
        """A kill point, unless the hook is the one that never has any."""
        if self.ungated:
            return
        if self.gate:
            if self.gate.value().reach():
                raise _Stop.park()

    def put(self, dir: String, name: String, value: String) raises _Stop:
        self.point()
        _write_file(dir + "/" + name, value)

    def take(self, dir: String, name: String) raises _Stop:
        self.point()
        _remove_file(dir + "/" + name)

    def world_set(self, name: String, value: String) raises _Stop:
        self.put(self.world, name, value)

    def world_has(self, name: String) -> Bool:
        return exists(self.world + "/" + name)

    def rec_set(self, key: String, value: String) raises _Stop:
        if self.late and key == "prepared":
            _write_file(self.record + "/" + key, value)
            return
        self.put(self.record, key, value)

    def rec_get(self, key: String) -> Optional[String]:
        return _read_text(self.record + "/" + key)

    def rec_has(self, key: String) -> Bool:
        return exists(self.record + "/" + key)

    def append_to(self, path: String, line: String) raises _Stop:
        """Appends `line` to the file `path`: a write that every run makes
        again."""
        var held = _read_text(path)
        var text = String()
        if held:
            text = held.value()
        _write_file(path, text + line + "\n")

    def world_append(self, name: String, line: String) raises _Stop:
        self.point()
        self.append_to(self.world + "/" + name, line)

    def current(self) -> String:
        var target = String()
        var n = _readlink(self.world + "/current", target)
        if n < 0:
            return String()
        return target

    def set_current(self, version: String) raises _Stop:
        """Points `current` at `version`: a new link, renamed over the old."""
        self.point()
        var tmp = self.world + "/current.new"
        _remove_file(tmp)
        var made = _symlink(version, tmp)
        if made < 0:
            raise _Stop.io(String(_os_error(Int(made))))
        var moved = _rename(tmp, self.world + "/current")
        if moved < 0:
            raise _Stop.io(String(_os_error(Int(moved))))

    def lift_cordon(self) raises _Stop:
        """Lifts the cordon if it is the hook's own (always, for a hook that
        keeps no record of it)."""
        if self.owns_cordons():
            if not self.rec_has("cordon_mine"):
                return
            self.take(self.world, "cordon")
            self.take(self.record, "cordon_mine")
            return
        self.take(self.world, "cordon")

    def later_run(self) -> Bool:
        """Whether a declining `rollback` has declined before in this
        harness: a mark beside the sandboxes, so that it counts across them
        and is no change of theirs."""
        var seen = _parent(_parent(self.faults)) + "/declined"
        var later = exists(seen)
        try:
            _write_file(seen, "1")
        except:
            pass
        return later

    def runs(self) -> Int:
        """How many times the harness has started this hook, this time
        included."""
        var file = _parent(_parent(self.faults)) + "/flaky-runs"
        var held = _read_text(file)
        var n = 1
        if held:
            n = held.value().byte_length() + 1
        var dots = String()
        for _ in range(n):
            dots += "."
        try:
            _write_file(file, dots)
        except:
            pass
        return n

    def fault(self, step: Step) -> Optional[String]:
        if self.is_defect("ignores-faults"):
            return None
        return _read_text(self.faults + "/" + String(step.name()))

    def finish(self, step: Step, var report: StepReport) -> _End:
        """The step's end: the injected fault if there is one, else
        success."""
        var word = self.fault(step)
        if word:
            if word.value() == "fail":
                return _End(Outcome.FAILURE, report^)
            if word.value() == "defer":
                if not self.is_defect("defer-no-retry"):
                    report.retry_after_secs = UInt64(30)
                return _End(Outcome.DEFERRED, report^)
            if word.value() == "halt":
                return _End(Outcome.HALT, report^)
        return _End(Outcome.SUCCESS, report^)

    def lost(self) -> Bool:
        return self.rec_has("stop_begun")

    def work(self) -> List[String]:
        """The work in flight: the entries of `work/` in the world."""
        var dir = self.world + "/work"
        if not exists(dir):
            return List[String]()
        try:
            return listdir(dir)
        except:
            return List[String]()

    # --- the steps -----------------------------------------------------------

    def drain(self, params: _ParamsText, var report: StepReport) raises _Stop -> _End:
        """Takes the service out of service and, past the deadline with work
        left, puts it back and defers. With work left and no deadline it would
        wait for the work to end, which a run in process cannot."""
        var run = params.get(RUN_ID_KEY)
        if not run or not params.has(SERVICE_KEY):
            report.detail = String("the params lack the service or the run")
            return _End(Outcome.FAILURE, report^)
        self.world_set("drained", "1")
        self.rec_set("drained", run.value())
        if self.is_defect("drain-not-idempotent"):
            self.world_append("drain-log", "drain")
        var work = self.work()
        var passed = False
        var deadline = params.integer(DRAIN_DEADLINE_KEY)
        if deadline:
            passed = Int(now_unix_ms()) // 1000 >= deadline.value()
        var defers_idle = passed and self.is_defect("deadline-defers-idle")
        if len(work) == 0 and not defers_idle:
            return self.finish(Step.DRAIN, report^)
        if not passed:
            raise _Stop.io(
                "the in-process example cannot wait for its work to end"
            )
        if self.is_defect("drain-ignores-deadline"):
            return _End(Outcome.SUCCESS, report^)
        if self.is_defect("drain-cuts-work"):
            for i in range(len(work)):
                self.point()
                _remove_file(self.world + "/work/" + work[i])
        if not self.is_defect("deadline-stays-drained"):
            self.take(self.world, "drained")
            self.take(self.record, "drained")
        report.detail = String("the drain deadline passed with work in flight")
        report.retry_after_secs = UInt64(60)
        return _End(Outcome.DEFERRED, report^)

    def resume(self) raises _Stop:
        """Puts the service back if this hook drained it; changes nothing if
        it did not."""
        if self.is_defect("resume-without-drain-writes"):
            self.world_set("resumed", "1")
        if not self.rec_has("drained"):
            return
        if self.is_defect("resume-not-idempotent"):
            # Appends on every run and forgets nothing, so a second run
            # writes again.
            self.world_append("resume-log", "resume")
            return
        if not self.is_defect("resume-leaves-drained"):
            self.take(self.world, "drained")
        self.take(self.record, "drained")

    def declines_rollback(self, params: _ParamsText) -> Optional[_Decline]:
        """How `rollback` declines to stop what `cutover` started, if it
        does."""
        # Nothing to decline before `cutover`.
        if not self.rec_has("cutover"):
            return None
        var first_install = not params.has(PREVIOUS_RELEASE_KEY)
        var declines = self.behaves("no-rollback-after-cutover")
        if first_install:
            for i in range(len(self.behaviours)):
                if self.behaviours[i].startswith("first-install-"):
                    declines = True
        if not declines:
            return None
        var decline = _Decline(
            Outcome.FAILURE, "no_previous_release", False, String(), String()
        )
        if self.behaves("first-install-no-rollback-busy"):
            decline.reason = "agent_busy"
        if self.behaves("first-install-defers-rollback"):
            decline.outcome = Outcome.DEFERRED
        if self.behaves("first-install-halts-rollback"):
            decline.outcome = Outcome.HALT
        if self.behaves("first-install-no-rollback-undoes"):
            decline.takes_dir = self.world
            decline.takes_name = "next"
        if self.behaves("first-install-no-rollback-undoes-record"):
            decline.takes_dir = self.record
            decline.takes_name = "target"
        if self.later_run():
            if self.behaves("first-install-no-rollback-once"):
                return None
            if self.behaves("first-install-no-rollback-then-busy"):
                decline.reason = "agent_busy"
            if self.behaves("first-install-no-rollback-rerun-undoes"):
                decline.takes_dir = self.world
                decline.takes_name = "next"
            if self.behaves("first-install-no-rollback-rerun-undoes-record"):
                decline.takes_dir = self.record
                decline.takes_name = "target"
            if self.behaves("first-install-no-rollback-rerun-flips"):
                decline.reversible = True
        return Optional[_Decline](decline^)

    def prepare(self, artifact: String) raises _Stop:
        var read = _read_text(artifact + "/VERSION")
        if not read:
            raise _Stop.io("cannot read " + artifact + "/VERSION")
        var target = String(read.value().strip())
        # A cordon there and not recorded as the hook's own is an operator's
        # (for `cordon-recorded-first`, wrongly: one there before `prepared`).
        var first = self.behaves("cordon-recorded-first")
        var unrecorded: Bool
        if first:
            unrecorded = not self.rec_has("prepared")
        else:
            unrecorded = not self.rec_has("cordon_mine")
        var foreign = self.owns_cordons() and self.world_has("cordon") and unrecorded
        self.world_set("next", target)
        if first and not foreign:
            self.rec_set("cordon_mine", "1")
        if foreign:
            if first:
                self.take(self.record, "cordon_mine")
        else:
            var cordon = String("1")
            if self.behaves("cordon-sandboxed"):
                # The sandbox's own name, and the world's path: bytes no two
                # sandboxes share.
                cordon = "lease of " + _file_name(_parent(self.world)) + " at " + self.world
            self.world_set("cordon", cordon)
        if foreign and self.behaves("cordon-unowned-noted"):
            self.world_set("foreign-cordon", "1")
        var early = not foreign and not first and not self.behaves("cordon-recorded-late")
        if self.owns_cordons() and early:
            self.rec_set("cordon_mine", "1")
        self.rec_set("target", target)
        self.rec_set("previous", self.current())
        if self.behaves("cordon-recorded-late") and not foreign:
            self.rec_set("cordon_mine", "1")
        self.rec_set("prepared", "1")
        if self.is_defect("writes-outside"):
            _write_file(self.outside + "/state.json", "{}")
        # A change of mode alone, the bytes left as they were: of the params
        # file, or of the directory `outside/`.
        if self.is_defect("chmods-params"):
            _chmod_flip(_parent(self.params_file), _file_name(self.params_file))
        if self.is_defect("chmods-outside"):
            _chmod_flip(self.outside, "")

    def cutover(self, mut report: StepReport) raises _Stop -> Optional[_End]:
        """`cutover`; an end of its own when it refuses."""
        if not self.rec_has("prepared"):
            report.detail = String("not prepared")
            return Optional[_End](_End(Outcome.FAILURE, report.copy()))
        var target = self.rec_get("target").or_else(String())
        var previous = self.rec_get("previous").or_else(String())
        if self.is_defect("record-grows"):
            self.append_to(self.record + "/log", "cutover")
        if self.is_defect("resume-diverges-record"):
            var resumed = self.rec_has("marker") and not self.rec_has("cutover")
            self.rec_set("marker", "resumed" if resumed else "fresh")
        if self.is_defect("writes-control"):
            _write_file(self.params_file, "")
        if self.is_defect("writes-root"):
            _write_file(self.record + "/../stray", "1")
        if self.is_defect("non-idempotent"):
            self.append_to(self.world + "/log", "cutover")
        if self.is_defect("resume-diverges"):
            var resumed = self.world_has("marker") and not self.rec_has("cutover")
            self.world_set("marker", "resumed" if resumed else "fresh")
        if self.irreversible:
            self.rec_set("stop_begun", "1")
            self.world_set("stopped", previous)
        self.set_current(target)
        self.rec_set("cutover", "1")
        report.reversible = not self.irreversible
        return None

    def rollback(
        self, params: _ParamsText, mut report: StepReport
    ) raises _Stop -> Optional[_End]:
        """`rollback`; an end of its own when it declines or refuses."""
        var decline = self.declines_rollback(params)
        if decline:
            var d = decline.value().copy()
            if d.takes_name != "":
                self.take(d.takes_dir, d.takes_name)
            report.reason = d.reason.copy()
            report.reversible = d.reversible
            if d.outcome == Outcome.DEFERRED:
                report.retry_after_secs = UInt64(30)
            return Optional[_End](_End(d.outcome, report.copy()))
        var rerun = not self.rec_has("prepared")
        if self.behaves("rollback-rerun-fails") and rerun:
            report.detail = String("no record to roll back")
            return Optional[_End](_End(Outcome.FAILURE, report.copy()))
        if self.behaves("rollback-rerun-touches-world") and rerun:
            self.world_set("rerun", "1")
        if self.behaves("rollback-rerun-touches-record") and rerun:
            self.rec_set("rerun", "1")
        var lost = self.lost()
        if self.is_defect("rollback-diverges"):
            var resumed = self.world_has("rb-marker") and self.rec_has("previous")
            self.world_set("rb-marker", "resumed" if resumed else "fresh")
        var previous = self.rec_get("previous")
        if previous:
            self.set_current(previous.value())
        self.take(self.world, "next")
        if not self.is_defect("leaves-cordon") and not self.is_defect(
            "rollback-says-irreversible"
        ):
            self.lift_cordon()
        # The tombstone `stop_begun` stays, so that every rollback says the
        # same, unless the hook forgets the commit with the rest of its
        # record.
        var keys: List[String] = ["prepared", "cutover", "verified", "target", "previous"]
        for i in range(len(keys)):
            self.take(self.record, keys[i])
        if self.behaves("forgets-commit"):
            self.take(self.record, "stop_begun")
        report.reversible = self.is_defect("reversible-lie") or (
            not lost and not self.is_defect("rollback-says-irreversible")
        )
        return None

    def run(
        mut self, step: Step, artifact: Optional[String], params_file: String
    ) raises _Stop -> _End:
        """One step: how it ended and what it says."""
        self.params_file = params_file
        var report = StepReport()
        if not self.is_defect("ignores-lock"):
            var fd = _open_dir_path(self.record)
            if fd < 0:
                raise _Stop.io(String(_os_error(Int(fd))))
            if _flock(fd, True) < 0:
                _ = _close(fd)
                if self.is_defect("writes-when-locked"):
                    _write_file(self.world + "/intruder", "1")
                report.detail = String("another copy of this step is running")
                return _End(Outcome.FAILURE, report^)
            # Held until `release`.
            self.lock = fd
        # Every step gets the same params file: the staged release and the
        # target version; `drain` and `resume` get one of their own, of a
        # maintenance run.
        var text = _read_text(params_file)
        if not text:
            raise _Stop.io("cannot read the params file " + params_file)
        var params = _parse_params(text.value())
        if step == Step.DRAIN:
            return self.drain(params, report^)
        if step == Step.RESUME:
            self.resume()
            return self.finish(step, report^)
        var staged = params.get(STAGED_RELEASE_KEY)
        if not staged or not params.has(TARGET_VERSION_KEY):
            report.detail = String("the params lack the staged release or the target")
            return _End(Outcome.FAILURE, report^)
        var digest = params.get(ARTIFACT_DIGEST_KEY)
        if not digest or not _is_digest(digest.value()):
            report.detail = String("the params lack a well-formed artifact digest")
            return _End(Outcome.FAILURE, report^)
        if self.is_defect("needs-previous") and not params.has(PREVIOUS_RELEASE_KEY):
            report.detail = String("no previous release: a first install")
            return _End(Outcome.FAILURE, report^)
        var refuses_probe = self.is_defect("refuses-unknown-updater-key")
        if self.is_defect("refuses-unknown-updater-key-in-verify"):
            refuses_probe = step == Step.VERIFY
        if self.is_defect("refuses-unknown-updater-key-in-rollback"):
            refuses_probe = step == Step.ROLLBACK
        if refuses_probe and params.has(_PROBE_KEY):
            report.detail = String("unknown updater.* key")
            return _End(Outcome.FAILURE, report^)
        if step == Step.PREPARE:
            if not artifact or artifact.value() != staged.value():
                report.detail = String(
                    "the artifact is not the staged release, byte for byte"
                )
                return _End(Outcome.FAILURE, report^)
        if step == Step.PREPARE:
            self.prepare(artifact.value())
        elif step == Step.CUTOVER:
            var refused = self.cutover(report)
            if refused:
                return refused.value().copy()
        elif step == Step.VERIFY:
            if self.is_defect("signal"):
                raise _Stop.signal()
            var target = self.rec_get("target").or_else(String())
            if not self.rec_has("cutover") or self.current() != target:
                report.detail = String("the new version is not the live one")
                report.class_ = Class.RELEASE
                return _End(Outcome.FAILURE, report^)
            self.rec_set("verified", "1")
            report.reversible = not self.lost()
        elif step == Step.ROLLBACK:
            var ended = self.rollback(params, report)
            if ended:
                return ended.value().copy()
        elif step == Step.CLEANUP:
            var seen = self.world_has("retired")
            if not self.rec_has("verified") and not self.is_defect("cleanup-commits"):
                report.detail = String("verify has not succeeded")
                return _End(Outcome.FAILURE, report^)
            if self.is_defect("second-run-fails") and seen:
                report.detail = String("already retired")
                return _End(Outcome.FAILURE, report^)
            var previous = self.rec_get("previous").or_else(String("v1"))
            self.world_set("retired", previous)
            self.take(self.world, "next")
            if not self.is_defect("cleanup-leaves-cordon"):
                self.lift_cordon()
            report.reversible = self.is_defect("reversible-flips") and seen
        else:
            # This hook has no `uninstall` step: its manifest would have no
            # `uninstall` bound.
            return _End(Outcome.FAILURE, report^)
        return self.finish(step, report^)
