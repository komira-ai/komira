"""The three libraries of the Python lane, each behind the same four calls:

    start(threads)                     import the library, sized by `threads`
    prepare(tables, threads, limit)    record the tables; returns what the
                                       `prepared` reply says about the library
    run(key, sql)                      the whole answer as a pyarrow Table;
                                       raises Refusal when the library has no
                                       way to answer the key (`sql` is the
                                       request's text, which no library reads)
    close()                            drop everything `prepare` made

`tables` is {name: Parquet path}. Nothing is read in `prepare`: pandas, polars
and komira read the columns a query needs from the files inside each `run`, as
DuckDB does, and cast a DECIMAL column to float64 at that read.
"""

import os

import pyarrow as pa

from lane_arrow import Refusal

NO_QUERY = "no_query"


class _QueryLibrary:
    """pandas and polars: one function per corpus key, in `queries`."""

    name = ""
    compare = "values"

    def __init__(self):
        self._queries = {}
        self._paths = None

    def prepare(self, tables, threads, memory_limit):
        self._paths = dict(tables)
        return {
            "version": self._version(),
            "threads": self._threads_text(threads),
            "memory_limit": "none ({} has no memory limit)".format(self.name),
            "compare": self.compare,
        }

    def run(self, key, sql):
        query = self._queries.get(key)
        if query is None:
            raise Refusal(NO_QUERY)
        return self._answer(query(self._inputs()))

    def close(self):
        self._paths = None


class PandasLibrary(_QueryLibrary):
    name = "pandas"

    def start(self, threads):
        import pandas

        import queries_pandas

        # pandas computes on one thread whatever `--threads` says; the
        # Parquet reader's own pools are held to one thread as well.
        pa.set_cpu_count(1)
        pa.set_io_thread_count(1)
        self._pandas = pandas
        self._queries = queries_pandas.QUERIES
        self._inputs_class = queries_pandas.Inputs

    def _version(self):
        return self._pandas.__version__

    def _threads_text(self, threads):
        return "1 (pandas runs on one thread; the Parquet reader is held to one)"

    def _inputs(self):
        return self._inputs_class(self._paths)

    def _answer(self, frame):
        return pa.Table.from_pandas(frame, preserve_index=False)


class PolarsLibrary(_QueryLibrary):
    name = "polars"

    def start(self, threads):
        # The pool is sized when polars is imported.
        os.environ["POLARS_MAX_THREADS"] = str(threads)
        import polars

        import queries_polars

        self._polars = polars
        self._queries = queries_polars.QUERIES
        self._inputs_class = queries_polars.Inputs

    def _version(self):
        return self._polars.__version__

    def _threads_text(self, threads):
        return "{} (the size of polars' thread pool)".format(self._polars.thread_pool_size())

    def _inputs(self):
        return self._inputs_class(self._paths)

    def _answer(self, lazy):
        return lazy.collect().to_arrow()


# The steps of a komira refusal that mean the engine would not take the query;
# a failure at the execute step is a failure of the run.
_REFUSING_STEPS = ("parse", "bind", "optimize", "lower")


def komira_outcome(error):
    """How the runner is told of a KomiraError raised by a query: ("refused",
    token) when the engine or the frame refused the query, ("exec_fail",
    message) when it failed while running it (out of memory, a failed read).
    A refusal of the frame that names no step and no code (an
    `UnsupportedOperation`) is `refused` as `unsupported_operation`."""
    from komira import MemoryLimitError, UnsupportedOperation

    step = (error.step or "").lower()
    code = (error.code or "").lower()
    if isinstance(error, UnsupportedOperation) and not step and not code:
        return "refused", "unsupported_operation"
    if isinstance(error, MemoryLimitError) or not (step in _REFUSING_STEPS or (not step and code)):
        return "exec_fail", str(error)
    token = ".".join(p for p in (step, code) if p)
    return "refused", "".join(c if c.isalnum() and c.isascii() or c in "_." else "_" for c in token)


class KomiraLibrary:
    """komira's Python SDK: one frame program per corpus key (queries_komira.py)
    over komira.pl, run on a Session sized by `prepare`."""

    name = "komira"
    compare = "values"

    def __init__(self):
        self._session = None
        self._scan = None

    def start(self, threads):
        import komira

        import queries_komira

        self._komira = komira
        self._queries = queries_komira.QUERIES
        self._parquet_scan = queries_komira.parquet_scan

    def prepare(self, tables, threads, memory_limit):
        self.close()
        self._session = self._komira.Session(threads=threads, memory_limit=memory_limit)
        self._scan = self._parquet_scan(self._session, dict(tables))
        return {
            "version": self._komira.__version__,
            "threads": str(threads),
            "memory_limit": "none (the engine's own)" if memory_limit is None else "{} bytes".format(memory_limit),
            "compare": self.compare,
        }

    def run(self, key, sql):
        query = self._queries.get(key)
        if query is None:
            raise Refusal(NO_QUERY)
        try:
            return query(self._scan).collect().to_arrow()
        except self._komira.KomiraError as e:
            kind, text = komira_outcome(e)
            if kind == "refused":
                raise Refusal(text) from e
            raise

    def close(self):
        if self._session is not None:
            self._session.close()
            self._session = None
            self._scan = None


LIBRARIES = {
    "komira": KomiraLibrary,
    "pandas": PandasLibrary,
    "polars": PolarsLibrary,
}
