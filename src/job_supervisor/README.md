# job_supervisor

A generic job supervisor. It runs one job (a local binary, or one fetched from
an object store), sends a heartbeat with the
job's phase while it runs, stops the job when a heartbeat reply asks it to
cancel, and when the job exits classifies the result (COMPLETED, FAILED or
CANCELLED). With a log store it streams the job's output there in chunks as it
runs, and at the end writes `logs.txt` and, for a FAILED job, a
`crash_report.json` with the exit code or signal and the last lines of stderr.

The embedding binary supplies:

- the configuration, `JobSupervisorConfig.from_args` (command-line flags; no
  environment variable is read);
- a `HeartbeatReporter`, where heartbeats go. `HttpHeartbeatReporter[A]`
  sends one HTTP POST per beat to `--heartbeat-url` (the
  `komira.job_report.v1` protobuf messages), authenticated by a
  `HeartbeatAuth` conformer `A` (`NoHeartbeatAuth` ships);
- optionally, a binary store and a log store: any objectstore
  `ConditionalWriteStore`. `make_s3_store` and `run_job_supervisor_on_s3`
  build S3 or S3-compatible ones from flags; a store sends its requests on a
  reactor of the caller's runtime `RT`, from a factory passed to
  `make_s3_store`.

Every call that sends a heartbeat (`run_job_supervisor` and its variants,
`JobSupervisor.do_heartbeat`, `HeartbeatReporter.report`) is generic over
`[RT: Runtime]` and takes the reactor of the caller's runtime; pass `RT`
explicitly. The package never builds a runtime. A synchronous program builds a
`BlockingRuntime` and passes its reactor, as the examples below do.

`run_job_supervisor` reads the monotonic clock and waits a second between
its checks on the system clock. `run_job_supervisor_with_clock` takes any
`LoopClock` instead: `ManualLoopClock` moves only when the loop waits, by the
time waited, so a test counts the loop's waits and instants and a run of any
length takes no time. `JobSupervisor.set_test_clock` puts the supervisor's own
readings (the spawn instant, the stream's flush interval, the terminal beat's
retry budget and waits) on the same manual clock.

A fetched binary is checked against a SHA-256 digest only when one is known:
the `--binary-sha256` flag when given, otherwise the first segment of the
object key that is 64 lowercase hex characters (a content-addressed layout
such as `<sha256>/binary`). A key with neither is fetched and run
unverified; pass `--binary-sha256` when the key does not carry the digest.

## The entrypoint binary

`job_supervisor_main` runs the supervisor as a container entrypoint
(`run_entrypoint`, entrypoint.mojo). It takes exactly these flags and refuses
any other: `--job-name`, `--instance-name`, `--heartbeat-url` (https only),
one of `--heartbeat-credential-file` (a bearer token re-read from the file for
every beat) and `--heartbeat-credential-env` (a bearer token read once from
the named environment variable, which is then removed so the job never
inherits it), `--heartbeat-interval-secs`, `--max-runtime-secs` (required;
past it the job is stopped and reported FAILED with a timeout message),
`--log-prefix=gs://BUCKET/PREFIX` (the logs go to Google Cloud Storage, with
Application Default Credentials) and `--job-binary` (a name without a `/` is
looked up on `PATH`). Everything after the first bare `--` is the job's
arguments, verbatim. It exits 0 when the job COMPLETED, 1 when it FAILED or
was CANCELLED, and 2 when the start was refused.

Process handling (pipes, pids, signals) is supervisor's. The
supervisor is built to be a container's PID 1:

- the job leads its own process group, so every stop (a cancel reply, the
  maximum runtime, a stop signal) sends SIGTERM to the job and every
  descendant still in that group, waits up to 5 s for the group to empty,
  then sends SIGKILL to what is left;
- a SIGTERM or SIGINT sent to the supervisor (a platform stopping the
  container) is caught, forwarded to the job's group as the same signal, and
  the job is reported CANCELLED; one that arrives before the job is started
  (during the fetch or the first heartbeat) cancels it without starting it;
- descendants orphaned by the job are re-parented to the supervisor (PID 1
  receives them; elsewhere on Linux it becomes a child subreaper) and
  collected, so none stays a zombie. The supervisor assumes it owns every
  child of its process;
- the job starts with every signal at its default action, not with the
  ignored SIGPIPE the supervisor's TLS connections leave behind;
- the terminal heartbeat is sent again after a failure that may pass (no
  reply, 408, 429, 5xx, an unreadable credential), with a growing delay,
  for at most 8 sends within 15 s; a 4xx is not repeated.

## Examples

Flags in, a checked configuration out:

```mojo module
from std.testing import assert_equal, assert_true, assert_false
from job_supervisor import JobSupervisorConfig


def main() raises:
    var args: List[String] = [
        "--job-name=nightly-report",
        "--job-binary=/opt/job/run",
        "--heartbeat-url=https://heartbeat.example.com/beat",
        "--job-arg=--date",
        "--job-arg=2026-10-04",
        "--heartbeat-interval-secs=15",
    ]
    var c = JobSupervisorConfig.from_args(args)
    assert_equal(c.job_name, "nightly-report")
    assert_equal(len(c.job_argv), 2)
    assert_equal(c.heartbeat_interval_secs, 15)
    assert_false(c.uses_binary_store())        # no --binary-key: run the local binary
    assert_equal(c.log_prefix, "nightly-report")  # the default prefix is the job name

    var missing: List[String] = ["--job-binary=/opt/job/run", "--heartbeat-url=https://heartbeat.example.com/beat"]
    var message = String()
    try:
        _ = JobSupervisorConfig.from_args(missing)
    except e:
        message = String(e)
    assert_true("--job-name" in message)
```

Run a short job to its end, with a reporter that records each heartbeat's
phase and an in-memory log store:

```mojo module
from std.testing import assert_equal, assert_true
from std.memory import ArcPointer
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from job_supervisor import HeartbeatOutcome, HeartbeatReporter, JobSupervisorConfig
from job_supervisor import JobSupervisorPhase, SupervisorHeartbeat, run_job_supervisor
from objectstore import Path, SharedInMemoryConditionalStore


struct RecordingReporter(HeartbeatReporter):
    var phases: ArcPointer[List[String]]

    def __init__(out self, phases: ArcPointer[List[String]]):
        self.phases = phases

    def report[
        RT: Runtime
    ](
        mut self, hb: SupervisorHeartbeat, mut reactor: Reactor[RT.Sink]
    ) -> HeartbeatOutcome:
        self.phases[].append(String(hb.phase.wire_str()))
        return HeartbeatOutcome(True, False, 200)  # delivered, no cancel


def text_of(store: SharedInMemoryConditionalStore, key: String) raises -> String:
    return String(unsafe_from_utf8=Span(store.get(Path.parse(key))))


def main() raises:
    var job_argv: List[String] = ["-c", "echo working; echo done; exit 0"]
    var config = JobSupervisorConfig(
        "readme-job", "instance-1", "/bin/sh", job_argv^,
        "https://heartbeat.example.com/beat", log_prefix="logs/readme-job",
    )
    var phases = ArcPointer[List[String]](List[String]())
    var logs = SharedInMemoryConditionalStore()
    var reader = logs.clone()  # a clone shares the objects
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var phase = run_job_supervisor[
        BlockingRuntime[NoopSink], RecordingReporter, SharedInMemoryConditionalStore
    ](config^, RecordingReporter(phases), None, Optional(logs^), reactor)
    assert_true(phase == JobSupervisorPhase.completed())
    assert_equal(phases[][0], "RUNNING")
    assert_equal(phases[][len(phases[]) - 1], "COMPLETED")
    assert_true("working\ndone" in text_of(reader, "logs/readme-job/logs.txt"))
```

A job that exits non-zero is FAILED, and its crash report is written next to
its logs (the program declares the `RecordingReporter` and `text_of` of the
example above again, so it runs on its own):

```mojo module
from std.testing import assert_true
from std.memory import ArcPointer
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from job_supervisor import HeartbeatOutcome, HeartbeatReporter, JobSupervisorConfig
from job_supervisor import JobSupervisorPhase, SupervisorHeartbeat, run_job_supervisor
from objectstore import Path, SharedInMemoryConditionalStore


struct RecordingReporter(HeartbeatReporter):
    var phases: ArcPointer[List[String]]

    def __init__(out self, phases: ArcPointer[List[String]]):
        self.phases = phases

    def report[
        RT: Runtime
    ](
        mut self, hb: SupervisorHeartbeat, mut reactor: Reactor[RT.Sink]
    ) -> HeartbeatOutcome:
        self.phases[].append(String(hb.phase.wire_str()))
        return HeartbeatOutcome(True, False, 200)  # delivered, no cancel


def text_of(store: SharedInMemoryConditionalStore, key: String) raises -> String:
    return String(unsafe_from_utf8=Span(store.get(Path.parse(key))))


def main() raises:
    var job_argv: List[String] = ["-c", "echo boom >&2; exit 3"]
    var config = JobSupervisorConfig(
        "failing-job", "instance-1", "/bin/sh", job_argv^,
        "https://heartbeat.example.com/beat", log_prefix="logs/failing-job",
    )
    var logs = SharedInMemoryConditionalStore()
    var reader = logs.clone()
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var phase = run_job_supervisor[
        BlockingRuntime[NoopSink], RecordingReporter, SharedInMemoryConditionalStore
    ](
        config^,
        RecordingReporter(ArcPointer[List[String]](List[String]())),
        None,
        Optional(logs^),
        reactor,
    )
    assert_true(phase == JobSupervisorPhase.failed())
    var report = text_of(reader, "logs/failing-job/crash_report.json")
    assert_true('"exit_code":3' in report)
    assert_true("boom" in report)
```

One step at a time, and on a manual clock: each method that sends a beat takes
the runtime `RT` and the reactor of the caller's runtime. `do_heartbeat` sends
one RUNNING beat, `finalize_heartbeat` the terminal one, and
`run_job_supervisor_with_clock` runs the whole loop with any `LoopClock`, here
a `ManualLoopClock`:

```mojo module
from std.testing import assert_equal, assert_true
from std.memory import ArcPointer
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from job_supervisor import HeartbeatOutcome, HeartbeatReporter, JobSupervisor
from job_supervisor import JobSupervisorConfig, JobSupervisorPhase, SupervisorHeartbeat
from job_supervisor import ManualLoopClock, run_job_supervisor_with_clock
from objectstore import InMemoryConditionalStore

comptime BlockingRT = BlockingRuntime[NoopSink]


struct RecordingReporter(HeartbeatReporter):
    var phases: ArcPointer[List[String]]

    def __init__(out self, phases: ArcPointer[List[String]]):
        self.phases = phases

    def report[
        RT: Runtime
    ](
        mut self, hb: SupervisorHeartbeat, mut reactor: Reactor[RT.Sink]
    ) -> HeartbeatOutcome:
        self.phases[].append(String(hb.phase.wire_str()))
        return HeartbeatOutcome(True, False, 200)  # delivered, no cancel


def config(script: String) -> JobSupervisorConfig:
    var job_argv: List[String] = ["-c", script]
    return JobSupervisorConfig(
        "stepped-job", "instance-1", "/bin/sh", job_argv^,
        "https://heartbeat.example.com/beat",
    )


def main() raises:
    var rt = BlockingRT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()

    var phases = ArcPointer[List[String]](List[String]())
    var steps = JobSupervisor[RecordingReporter, InMemoryConditionalStore](
        config("exit 0"), RecordingReporter(phases), None
    )
    assert_true(steps.do_heartbeat[BlockingRT](reactor).ok)
    assert_true(steps.finalize_heartbeat[BlockingRT](reactor).ok)
    assert_equal(len(phases[]), 2)  # one beat per call

    var clock = ManualLoopClock(ArcPointer[Int](0))
    var run_phases = ArcPointer[List[String]](List[String]())
    var phase = run_job_supervisor_with_clock[
        BlockingRT, RecordingReporter, InMemoryConditionalStore, ManualLoopClock
    ](config("exit 0"), RecordingReporter(run_phases), None, None, clock, reactor)
    assert_true(phase == JobSupervisorPhase.completed())
    assert_equal(run_phases[][len(run_phases[]) - 1], "COMPLETED")
```

`HttpHeartbeatReporter` sends each beat over the reactor it is handed. A beat
that cannot be delivered is an outcome, never a raise: here nothing listens on
the port, so the beat fails with status 0 ("never connected"):

```mojo module
from std.testing import assert_equal, assert_false
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from job_supervisor import HttpHeartbeatReporter, JobSupervisorPhase
from job_supervisor import NoHeartbeatAuth, SupervisorHeartbeat


def main() raises:
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var reporter = HttpHeartbeatReporter[NoHeartbeatAuth](
        "http://127.0.0.1:1/beat", NoHeartbeatAuth()
    )
    var beat = SupervisorHeartbeat(
        "job-1", JobSupervisorPhase.running(), "instance-1", None, None, None
    )
    var outcome = reporter.report[BlockingRuntime[NoopSink]](beat, reactor)
    assert_false(outcome.ok)
    assert_equal(outcome.status, 0)
```

`run_entrypoint` is the whole `job_supervisor_main` program after the program
has built its runtime: it takes the arguments and the reactor, and returns the
exit status. A start it refuses is 2, with the refusal on stderr:

```mojo module
from std.testing import assert_equal
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from job_supervisor import run_entrypoint


def main() raises:
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var args: List[String] = ["--no-such-flag=1"]
    assert_equal(run_entrypoint[BlockingRuntime[NoopSink]](args, reactor), 2)
```

The entrypoint's flags: the log prefix names the bucket and the key prefix,
and every word after `--` belongs to the job, one that looks like a flag
included:

```mojo module
from std.testing import assert_equal
from job_supervisor import EntrypointConfig


def main() raises:
    var flags: List[String] = [
        "--job-name=run-1",
        "--heartbeat-url=https://heartbeat.example.com/beat",
        "--heartbeat-credential-file=/var/run/creds/token",
        "--max-runtime-secs=3600",
        "--log-prefix=gs://job-logs/runs/run-1",
        "--job-binary=/opt/job/run",
        "--",
        "--verbose",
    ]
    var entry = EntrypointConfig.from_args(flags)
    assert_equal(entry.log.bucket, "job-logs")
    assert_equal(entry.job.log_prefix, "runs/run-1")
    assert_equal(entry.job.max_runtime_secs, 3600)
    assert_equal(entry.job.job_argv[0], "--verbose")
```
