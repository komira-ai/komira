"""The worker of the Python lane: times one library for the benchmark runner.

    <python> -I python/bench_lane/lane_worker.py --library <pandas|polars|komira> --threads <N>

The runner (src/sql_shell/bench_runner) starts it once and talks to it over stdin and
stdout, one line of JSON each way, for one library and one whole run. The
protocol, and what each library is given, is README.md of this directory and
the lane contract it follows:

    {"op":"prepare","threads":N,"memory_limit_bytes":B,"tables":[{"name":..,"path":..,"rows":..}]}
        -> {"reply":"prepared","lane":"python","library":..,"version":..,
            "threads":..,"memory_limit":..,"compare":"values"|"typed"}
    {"op":"run","key":"tpch/q1","suite":..,"id":..,"sql":..,"materialize":bool}
        -> {"reply":"rows","row_count":N,"types":[..]}, and, when
           `materialize` is true, one more line: the rows as one JSON array of
           objects
        -> {"reply":"refused","construct":"<token>"}
        -> {"reply":"exec_fail","message":".."}
    {"op":"close"} -> {"reply":"closed"}

Anything the worker cannot do as asked is answered by
`{"reply":"fault","message":".."}` and exit status 1: a line that is not a JSON
object, an unknown op or a missing or mistyped field, a `prepare` with other
`threads` than `--threads`, a `run` before `prepare`, a library that fails
to prepare. The end of stdin ends the worker with status 0.

Only replies are written to stdout: the worker's own file descriptor 1 is
moved to stderr, so what a library prints cannot reach the runner.
"""

import json
import os
import sys

_HERE = os.path.dirname(os.path.realpath(__file__))
# `python -I` puts no script directory on the path.
if _HERE not in sys.path:
    sys.path.insert(0, _HERE)

import lane_arrow  # noqa: E402
import lane_libraries  # noqa: E402

LANE = "python"


class Fault(Exception):
    """The worker cannot do what it was asked."""


def parse_args(argv):
    """(library, threads) of the command line; raises Fault."""
    library = None
    threads = None
    i = 0
    while i < len(argv):
        flag = argv[i]
        if flag not in ("--library", "--threads") or i + 1 >= len(argv):
            raise Fault("usage: lane_worker.py --library <{}> --threads <N>".format("|".join(sorted(lane_libraries.LIBRARIES))))
        value = argv[i + 1]
        if flag == "--library":
            library = value
        else:
            if not value.isascii() or not value.isdigit() or int(value) < 1:
                raise Fault("--threads must be a positive integer, got {!r}".format(value))
            threads = int(value)
        i += 2
    if library not in lane_libraries.LIBRARIES:
        raise Fault("--library must be one of {}, got {!r}".format(sorted(lane_libraries.LIBRARIES), library))
    if threads is None:
        raise Fault("--threads is required")
    return library, threads


def _field(request, name, kind, required=True, default=None):
    """The `name` of a request, of type `kind` (a bool is not an int)."""
    if name not in request or request[name] is None:
        if required:
            raise Fault("{} request has no {}".format(request.get("op"), name))
        return default
    value = request[name]
    if not isinstance(value, kind) or (kind is int and isinstance(value, bool)):
        raise Fault("{} request: {} must be {}".format(request.get("op"), name, kind.__name__))
    return value


class Worker:
    """The protocol over one library."""

    def __init__(self, library_name, threads):
        self._library_name = library_name
        self._threads = threads
        self._library = lane_libraries.LIBRARIES[library_name]()
        self._library.start(threads)
        self._prepared = False

    def handle(self, line):
        """The reply lines to write for one request line; raises Fault."""
        try:
            request = json.loads(line)
        except ValueError as e:
            raise Fault("the request is not JSON: {}".format(e)) from e
        if not isinstance(request, dict):
            raise Fault("the request is not a JSON object")
        op = request.get("op")
        if op == "prepare":
            return [self._prepare(request)]
        if op == "run":
            return self._run(request)
        if op == "close":
            self._library.close()
            self._prepared = False
            return [_reply({"reply": "closed"})]
        raise Fault("unknown op {!r}".format(op))

    def close(self):
        self._library.close()

    def _prepare(self, request):
        threads = _field(request, "threads", int)
        if threads != self._threads:
            raise Fault("prepare asks for {} threads, and this worker was started with --threads {}".format(threads, self._threads))
        limit = _field(request, "memory_limit_bytes", int, required=False)
        if limit is not None and limit < 1:
            limit = None
        tables = {}
        for entry in _field(request, "tables", list):
            if not isinstance(entry, dict) or not isinstance(entry.get("name"), str) or not isinstance(entry.get("path"), str):
                raise Fault("prepare request: each table needs a name and a path")
            tables[entry["name"]] = entry["path"]
        try:
            about = self._library.prepare(tables, threads, limit)
        except Exception as e:
            raise Fault("{} could not prepare: {}: {}".format(self._library_name, type(e).__name__, e)) from e
        self._prepared = True
        return _reply(
            {
                "reply": "prepared",
                "lane": LANE,
                "library": self._library_name,
                "version": about["version"],
                "threads": about["threads"],
                "memory_limit": about["memory_limit"],
                "compare": about["compare"],
            }
        )

    def _run(self, request):
        key = _field(request, "key", str)
        sql = _field(request, "sql", str, required=self._library_name == "komira", default="")
        materialize = _field(request, "materialize", bool, required=False, default=False)
        if not self._prepared:
            raise Fault("run before prepare")
        try:
            table = self._library.run(key, sql)
            types = lane_arrow.types_of(table)
            rows = lane_arrow.rows_text(table) if materialize else None
        except lane_arrow.Refusal as e:
            return [_reply({"reply": "refused", "construct": e.construct})]
        except Exception as e:  # the library raised: the run failed, the worker did not
            return [_reply({"reply": "exec_fail", "message": "{}: {}".format(type(e).__name__, e)})]
        out = [_reply({"reply": "rows", "row_count": table.num_rows, "types": types})]
        if rows is not None:
            out.append(rows)
        return out


def _reply(obj):
    return json.dumps(obj, separators=(",", ":"), ensure_ascii=False)


def serve(worker, lines, out):
    """Answers each request line of `lines` on `out`, a text file; returns the
    exit status: 0 at the end of the input, 1 after a fault."""
    for line in lines:
        try:
            replies = worker.handle(line)
        except Fault as e:
            out.write(_reply({"reply": "fault", "message": str(e)}) + "\n")
            out.flush()
            return 1
        except Exception as e:  # a crash while serving
            out.write(_reply({"reply": "fault", "message": "{}: {}".format(type(e).__name__, e)}) + "\n")
            out.flush()
            return 1
        for text in replies:
            out.write(text + "\n")
        out.flush()
    return 0


def main(argv):
    # Replies go to the original stdout; everything else written to file
    # descriptor 1 lands on stderr.
    reply_fd = os.dup(1)
    os.dup2(2, 1)
    out = os.fdopen(reply_fd, "w", encoding="utf-8", newline="\n")
    sys.stdout = sys.stderr
    try:
        library, threads = parse_args(argv)
        worker = Worker(library, threads)
    except Exception as e:  # a Fault, or a library that cannot be imported
        message = str(e) if isinstance(e, Fault) else "cannot start: {}: {}".format(type(e).__name__, e)
        out.write(_reply({"reply": "fault", "message": message}) + "\n")
        out.flush()
        return 1
    try:
        stdin = open(0, encoding="utf-8", newline="\n", closefd=False)
        return serve(worker, stdin, out)
    finally:
        worker.close()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
