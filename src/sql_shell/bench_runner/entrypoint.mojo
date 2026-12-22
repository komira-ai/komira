# The benchmark program, from its arguments to its exit status. It runs one
# query of one suite on the pinned DuckDB and the komira arm, writes the
# results (output.mojo) and prints the report.
#
# The arm is `StoredPlanArm` (stored_plan_arm.mojo) over the directory of plans
# `--plans` names, which the komira arm requires: the plan made for the query
# at build time is what the engine runs, and the query text goes to DuckDB
# alone. A run with no `--plans` is a bad command line (exit status 2).
# With `--worker` it is a `WorkerArm` (worker_arm.mojo) instead: the program
# `--worker`, started with the `--worker-arg` words and no shell, is a lane's
# worker serving one library (pandas, polars, the komira Python or TypeScript
# SDK); it is ended when the run ends. A query the arm refuses is listed as
# unserved and not timed. `RefusalArm` (arm.mojo) is the arm that refuses
# everything, kept for tests of the runner.
#
# The query text is a file (`--sql-file`), read as it is with the trailing
# newlines and spaces removed, so the digest in the result is that of the text
# both engines receive. The dataset is checked against its manifest first; the
# lock of the dataset (`<cache-dir>/locks/`) is read if it is there and
# verified, or written from this check if it is not, and its fingerprint goes
# into the result.
#
# Exit status: 0 only when every query ran and its values matched (the report
# package's rule), 1 otherwise, 2 for a fault of the run or of its arguments.

from std.os.path import exists
from std.pathlib import Path

from bench_data import (
    DatasetManifest,
    DatasetLock,
    find_manifest,
    lock_file_path,
    lock_from_report,
    read_lock_file,
    verify_against_lock,
    verify_dataset,
    write_lock_file,
)
from bench_duckdb import BenchClock, DuckDbSession, ProcessTransport, check_duckdb_file, open_pinned
from bench_report import DuckDbPin, exit_code, summarize

from .arm import EngineArm
from .cache import CacheDropper, NoCacheDropper, ProcDropCaches
from .flags import RunFlags, parse_flags, plans_dir_of, usage
from .stored_plan_arm import StoredPlanArm
from .worker_arm import WorkerArm
from .output import console_text, write_run
from .query import QuerySpec
from .runner import RunOutput, run_queries
from .settings import HostFacts, RunInputs, RunSettings


def trim_query_text(text: String) -> String:
    """`text` without its trailing newlines, carriage returns, spaces and tabs."""
    var b = text.as_bytes()
    var n = len(b)
    while n > 0 and (b[n - 1] == 0x0A or b[n - 1] == 0x0D or b[n - 1] == 0x20 or b[n - 1] == 0x09):
        n -= 1
    return String(text[byte=0:n])


def lock_fingerprint(manifest: DatasetManifest, cache_dir: String) raises -> String:
    """The fingerprint of the dataset lock under `cache_dir`. A lock that is
    there must verify against the files; one that is not is written from a
    verification of the files now. Raises with the verifier's report when the
    files are not usable."""
    var path = lock_file_path(cache_dir, manifest.name, manifest.scale)
    if exists(path):
        var lock = read_lock_file(cache_dir, manifest.name, manifest.scale)
        var checked = verify_against_lock(lock, cache_dir)
        if not checked.is_verified():
            raise Error("the files differ from the lock " + path + "\n" + checked.render())
        return lock.fingerprint()
    var report = verify_dataset(manifest, cache_dir)
    if not report.is_usable():
        raise Error("the dataset is not usable\n" + report.render())
    var lock = lock_from_report(manifest, report)
    write_lock_file(cache_dir, lock)
    return lock.fingerprint()


def run_status(run: RunOutput) raises -> Int:
    """0 only when every query ran and its values matched, 1 otherwise."""
    return exit_code(summarize(run.warm))


def _drive[
    D: CacheDropper, A: EngineArm
](
    mut dropper: D,
    mut arm: A,
    f: RunFlags,
    manifest: DatasetManifest,
    query: QuerySpec,
    pin: DuckDbPin,
    lock_sha256: String,
) raises -> Int:
    var session = open_pinned(f.duckdb_path, f.duckdb_version, f.max_silence_ms)
    var settings = RunSettings(
        f.threads, f.memory_limit_bytes, f.warm_sweeps, f.warm_reps, f.cold_sweeps, f.cold_reps, f.pass_max
    )
    var inputs = RunInputs(
        manifest.copy(),
        f.cache_dir.copy(),
        lock_sha256.copy(),
        pin.copy(),
        HostFacts(
            f.hostclass.copy(),
            f.cpu_model.copy(),
            Int64(f.cores),
            Int64(f.mem_total_bytes),
            f.os.copy(),
            f.komira_version.copy(),
        ),
    )
    var queries = List[QuerySpec]()
    queries.append(query.copy())
    var status = 0
    try:
        var out = run_queries(session, arm, dropper, BenchClock.system(), queries, inputs, settings)
        write_run(out, f.out_dir)
        print(console_text(out, f.js_measure_result))
        status = run_status(out)
    except e:
        session.kill()
        try:
            arm.close()
        except ignored:
            pass
        raise e^
    # the run succeeded: a failing close is a fault of the run, and the
    # session is already closed, so it is not killed
    _ = session.close()
    arm.close()
    return status


def _run(args: List[String]) raises -> Int:
    var f = parse_flags(args)
    if f.worker.byte_length() == 0:
        _ = plans_dir_of(f)
    var manifest = find_manifest(f.dataset, f.scale)
    var text = trim_query_text(Path(f.sql_file).read_text())
    var query = QuerySpec(f.suite.copy(), f.query_id.copy(), manifest.name.copy(), text^, f.order_keys.copy())
    query.validate()
    var check = check_duckdb_file(f.duckdb_path, f.duckdb_version)
    if not check.is_pinned():
        raise Error(check.describe())
    var pin = DuckDbPin(check.version.copy(), check.sha256.copy(), String("PINNED"))
    var lock_sha256 = lock_fingerprint(manifest, f.cache_dir)
    if f.worker.byte_length() > 0:
        var worker = WorkerArm[ProcessTransport](ProcessTransport(f.worker, f.worker_args), f.max_silence_ms)
        var status: Int
        try:
            status = _with_dropper(worker, f, manifest, query, pin, lock_sha256)
        except e:
            worker.kill()
            raise e^
        worker.finish()
        return status
    var arm = StoredPlanArm(plans_dir_of(f))
    return _with_dropper(arm, f, manifest, query, pin, lock_sha256)


def _with_dropper[
    A: EngineArm
](mut arm: A, f: RunFlags, manifest: DatasetManifest, query: QuerySpec, pin: DuckDbPin, lock_sha256: String) raises -> Int:
    if f.drop_caches_file.byte_length() > 0:
        var dropper = ProcDropCaches(f.drop_caches_file.copy())
        return _drive(dropper, arm, f, manifest, query, pin, lock_sha256)
    var none = NoCacheDropper()
    return _drive(none, arm, f, manifest, query, pin, lock_sha256)


def run_entrypoint(args: List[String]) -> Int:
    """Run the program over `args` (without the program name); the exit
    status. Prints the report, or the error and the usage."""
    try:
        return _run(args)
    except e:
        print("error: " + String(e))
        print(usage())
        return 2
