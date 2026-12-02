"""What the lane tests share: their command line, the worker as a child
process, and the tiny reference's files.

The tests run in the lane's own environment, the wheels installed by
`wheel_install_test` into an empty prefix (python/bench_lane/BUCK), and start
the worker the way the runner does, as a child interpreter in isolated mode
(`-I`); the host libraries the build workers lack are opened first, as the
test process opened them (`--host-lib`).
"""

import json
import os
import subprocess
import sys
import tempfile

_LAUNCH = (
    "import ctypes, runpy, sys\n"
    "for lib in sys.argv[1].split('\\n'):\n"
    "    if lib:\n"
    "        ctypes.CDLL(lib, mode=ctypes.RTLD_GLOBAL)\n"
    "sys.argv = sys.argv[2:]\n"
    "runpy.run_path(sys.argv[0], run_name='__main__')\n"
)

TPCH_TABLES = ("region", "nation", "part", "supplier", "partsupp", "customer", "orders", "lineitem")
H2O_JOIN_TABLES = ("x", "small", "medium", "big")


def parse_args(argv, valued=()):
    """{flag without dashes: value} of the test's command line: `--site` and
    `--host-lib` (given by wheel_install_run.py, `host-lib` a list) and the
    `valued` flags; exits on any other."""
    opts = {"host-lib": []}
    i = 0
    while i < len(argv):
        flag = argv[i]
        if flag not in ("--site", "--host-lib", *valued) or i + 1 >= len(argv):
            raise SystemExit("unknown flag or missing value: {}".format(flag))
        if flag == "--host-lib":
            opts["host-lib"].append(argv[i + 1])
        else:
            opts[flag[2:]] = argv[i + 1]
        i += 2
    for flag in valued:
        if flag[2:] not in opts:
            raise SystemExit("{} is required".format(flag))
    return opts


def table_paths(reference, dataset):
    """{table name: Parquet path} of one dataset of the tiny reference:
    `tpch`, `h2o_groupby` or `h2o_join`."""
    names = {"tpch": TPCH_TABLES, "h2o_groupby": ("x",), "h2o_join": H2O_JOIN_TABLES}[dataset]
    return {n: os.path.join(reference, dataset, n + ".parquet") for n in names}


def dataset_of(key):
    """The dataset a corpus key runs over."""
    if key.startswith("tpch/"):
        return "tpch"
    return "h2o_join" if key.startswith("h2o/j") else "h2o_groupby"


def prepare_request(tables, threads, memory_limit_bytes=None):
    """The `prepare` request for {name: path}."""
    request = {"op": "prepare", "threads": threads, "tables": [{"name": n, "path": p, "rows": 0} for n, p in sorted(tables.items())]}
    if memory_limit_bytes is not None:
        request["memory_limit_bytes"] = memory_limit_bytes
    return request


def run_request(key, sql, materialize):
    """The `run` request for a corpus key."""
    suite, _, query_id = key.partition("/")
    return {"op": "run", "key": key, "suite": suite, "id": query_id, "sql": sql, "materialize": materialize}


class Worker:
    """lane_worker.py as a child process of this interpreter."""

    def __init__(self, lane_dir, host_libs, *args):
        self._stderr = tempfile.TemporaryFile()
        cmd = [sys.executable, "-I", "-c", _LAUNCH, "\n".join(host_libs), os.path.join(lane_dir, "lane_worker.py"), *args]
        self._process = subprocess.Popen(
            cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self._stderr, env=dict(os.environ)
        )

    def send_line(self, text):
        """Writes `text` and a newline to the worker's stdin."""
        self._process.stdin.write(text.encode("utf-8") + b"\n")
        self._process.stdin.flush()

    def read_line(self):
        """The next line of the worker's stdout, or None at its end."""
        line = self._process.stdout.readline()
        return line.decode("utf-8").rstrip("\n") if line else None

    def request(self, obj):
        """Sends `obj` as one request line; returns the reply's object."""
        self.send_line(json.dumps(obj))
        return json.loads(self.read_line())

    def run(self, key, sql, materialize=False):
        """(reply, rows): the reply of a `run` and, for a `rows` reply with
        `materialize`, the rows line parsed as a list of dicts."""
        reply = self.request(run_request(key, sql, materialize))
        rows = None
        if reply["reply"] == "rows" and materialize:
            rows = json.loads(self.read_line())
        return reply, rows

    def finish(self):
        """Closes stdin and returns (exit status, the rest of stdout, what the
        worker wrote to stderr)."""
        self._process.stdin.close()
        rest = self._process.stdout.read().decode("utf-8")
        status = self._process.wait()
        self._process.stdout.close()
        self._stderr.seek(0)
        text = self._stderr.read().decode("utf-8", errors="replace")
        self._stderr.close()
        return status, rest, text
