"""python/examples/analysis_job.py run from the installed komira wheel, and
every answer it computes held to DuckDB's, run live, for the SQL that means the
same (python/BUCK,
`analysis_job_test`).

    <prefix>/bin/python3.13 -I test_analysis_job.py --site <dir>
        [--host-lib <lib>]... --example <analysis_job.py>

Run by wheel_install_run.py, which installed komira, pyarrow and duckdb into
`--site` and starts this from an empty working directory. In order:

- `import komira` is the package installed in `--site`;
- the job runs through komira: its per-region top two, its overall top three
  and the Parquet file it wrote each equal DuckDB's answer to the same query
  over the same files, row for row and column for column (names, order and
  values), and the answers are not empty;
- the same job with the join on the wrong key (the order's own id in place of
  its customer) gives komira an answer that is not DuckDB's for the right
  key, so the comparison fails on a defect in the join.

The SQL here is DuckDB's alone: the example is a frame program and runs no SQL.

Any failure raises; its last traceback line is what a failing run names.
"""

import ctypes
import importlib.util
import os
import subprocess
import sys
import tempfile

_VALUED = ("--site", "--example")


def parse(argv):
    opts = {"host_lib": []}
    i = 0
    while i < len(argv):
        flag = argv[i]
        if i + 1 >= len(argv):
            raise SystemExit("test_analysis_job: flag {} needs a value".format(flag))
        if flag == "--host-lib":
            opts["host_lib"].append(argv[i + 1])
        elif flag in _VALUED:
            opts[flag[2:]] = argv[i + 1]
        else:
            raise SystemExit("test_analysis_job: unknown flag {}".format(flag))
        i += 2
    for flag in _VALUED:
        if flag[2:] not in opts:
            raise SystemExit("test_analysis_job: {} is required".format(flag))
    return opts


def load_example(path):
    spec = importlib.util.spec_from_file_location("analysis_job", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


# DuckDB's text of the job: the orders (the Parquet view `orders`) joined to the
# customers (the CSV file) on the customer, orders with quantity 0 dropped,
# summed per customer, each customer's place among its region's customers by
# total and the region's running total down that order.
SPEND_CTES = (
    "cust AS (SELECT id, name, region FROM read_csv('{customers}')), "
    "sums AS (SELECT c.region AS region, c.name AS customer, count(*) AS n_orders, sum(o.amount_cents) AS sum_cents "
    "FROM orders o JOIN cust c ON o.customer_id = c.id WHERE o.quantity > 0 GROUP BY c.region, c.name), "
    "spend AS (SELECT region, customer, n_orders, CAST(sum_cents AS BIGINT) AS total_cents FROM sums)"
)

# The top two customers of each region.
TOP_PER_REGION = (
    "WITH " + SPEND_CTES + ", ranked AS (SELECT region, customer, n_orders, total_cents, "
    "row_number() OVER (PARTITION BY region ORDER BY total_cents DESC, customer) AS place, "
    "sum(total_cents) OVER (PARTITION BY region ORDER BY total_cents DESC, customer) AS running_total FROM spend) "
    "SELECT region, customer, n_orders, total_cents, place, running_total "
    "FROM ranked WHERE place <= 2 ORDER BY region, place"
)

# The three customers that spent the most, over all regions.
TOP_OVERALL = (
    "WITH " + SPEND_CTES + " "
    "SELECT customer, region, total_cents FROM spend ORDER BY total_cents DESC, customer LIMIT 3"
)


def duckdb_rows(con, query):
    """DuckDB's answer to `query` as a list of dicts in its column order."""
    cursor = con.execute(query)
    names = [d[0] for d in cursor.description]
    return [dict(zip(names, row)) for row in cursor.fetchall()]


def same(got, want):
    """Whether two answers are the same rows: the same columns in the same
    order, and the same values in the same row order."""
    return [list(r.items()) for r in got] == [list(r.items()) for r in want]


_LAUNCH = (
    "import ctypes, runpy, sys\n"
    "for lib in sys.argv[1].split('\\n'):\n"
    "    if lib:\n"
    "        ctypes.CDLL(lib, mode=ctypes.RTLD_GLOBAL)\n"
    "sys.argv = sys.argv[2:]\n"
    "runpy.run_path(sys.argv[0], run_name='__main__')\n"
)


def run_command(opts, *args):
    """Runs the example as `python analysis_job.py <args>` in a child of this
    interpreter (isolated mode, as the installed environment is); the host
    libraries the build workers lack are opened first, as this process did."""
    cmd = [sys.executable, "-I", "-c", _LAUNCH, "\n".join(opts["host_lib"]), opts["example"], *args]
    return subprocess.run(cmd, cwd=os.getcwd(), env=dict(os.environ), capture_output=True, text=True)


def check(label, got, want):
    assert want, "{}: DuckDB's answer is empty, so it proves nothing".format(label)
    assert same(got, want), "{}: komira answers {}, DuckDB answers {}".format(label, got, want)


def main(argv):
    opts = parse(argv)
    for lib in opts["host_lib"]:
        ctypes.CDLL(lib, mode=ctypes.RTLD_GLOBAL)

    site = os.path.realpath(opts["site"])
    import komira

    init = os.path.realpath(komira.__file__)
    assert init == os.path.join(site, "komira", "__init__.py"), "komira was imported from {}, not from {}".format(init, site)

    import duckdb
    import pyarrow.parquet as pq

    job = load_example(opts["example"])
    with tempfile.TemporaryDirectory(dir=os.getcwd()) as directory:
        answer = job.run(directory)
        orders = os.path.join(directory, "orders.parquet")
        customers = os.path.join(directory, "customers.csv")

        con = duckdb.connect()
        con.execute("CREATE VIEW orders AS SELECT * FROM read_parquet('{}')".format(orders))
        per_region = duckdb_rows(con, TOP_PER_REGION.format(customers=customers))
        overall = duckdb_rows(con, TOP_OVERALL.format(customers=customers))

        check("the top two of each region", answer["per_region"], per_region)
        check("the top three overall", answer["overall"], overall)
        check("the Parquet file the job wrote", answer["written"], per_region)
        assert len(per_region) == 2 * len(job.REGIONS), "expected two customers of each of {} regions, got {} rows".format(
            len(job.REGIONS), len(per_region)
        )
        assert len(overall) == 3, "expected three customers overall, got {}".format(len(overall))

        # The command a user runs.
        shown = os.path.join(directory, "command")
        os.mkdir(shown)
        done = run_command(opts, shown)
        assert done.returncode == 0, "analysis_job.py exited {}: {}".format(done.returncode, done.stderr)
        assert done.stderr == "", "analysis_job.py wrote to stderr: {}".format(done.stderr)
        shown_con = duckdb.connect()
        shown_con.execute("CREATE VIEW orders AS SELECT * FROM read_parquet('{}')".format(os.path.join(shown, "orders.parquet")))
        shown_customers = os.path.join(shown, "customers.csv")
        want_per_region = duckdb_rows(shown_con, TOP_PER_REGION.format(customers=shown_customers))
        want_overall = duckdb_rows(shown_con, TOP_OVERALL.format(customers=shown_customers))
        want_out = (
            ["top two customers of each region:"]
            + [str(r) for r in want_per_region]
            + ["top three customers overall:"]
            + [str(r) for r in want_overall]
        )
        assert done.stdout.splitlines() == want_out, "analysis_job.py printed {!r}, DuckDB's rows give {!r}".format(
            done.stdout.splitlines(), want_out
        )
        written = pq.read_table(os.path.join(shown, "top_customers.parquet")).to_pylist()
        check("the Parquet file the command wrote", written, want_per_region)
        for args in ((), (shown, shown)):
            bad = run_command(opts, *args)
            assert bad.returncode != 0, "analysis_job.py with {} arguments exited 0".format(len(args))
            assert bad.stdout == "", "analysis_job.py with {} arguments printed {!r}".format(len(args), bad.stdout)
            assert "usage: analysis_job.py <directory>" in bad.stderr, "its usage line is missing from {!r}".format(bad.stderr)

        # The same job with the join on the wrong key must not equal DuckDB's
        # answer for the right one.
        with komira.Session() as s:
            o = komira.read_parquet(orders, session=s)
            c = komira.read_csv(customers, session=s)
            got = job.top_per_region(o, c, order_key="order_id").materialize().to_arrow().to_pylist()
        assert not same(got, per_region), "a join on the wrong key still equals DuckDB's answer: {}".format(got)


if __name__ == "__main__":
    main(sys.argv[1:])
