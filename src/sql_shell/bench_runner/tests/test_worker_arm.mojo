# The worker arm over a worker that lives in this file: a transport that
# records every line the arm sends and answers with the lines a test scripts,
# moving a manual clock while a query "runs". No process is started, no clock
# is read and nothing sleeps.
#
# What each test proves:
# - test_prepare_sends_the_tables_and_settings_and_reads_who_the_worker_is: the
#   prepare line holds the threads, the memory limit and every table's name,
#   path and rows; the reply's lane, library, version, threads and memory limit
#   become the arm's identity and label, and `compare` `values` makes it a
#   values-only arm (`typed` does not).
# - test_a_run_with_rows_reads_the_rows_and_their_declared_types: the run line
#   holds the key, suite, id, text and `materialize`; a rows reply and its
#   rows line become the answer, decimals exact by the reported types and the
#   declared types in the comparison's names (a decimal in its canonical
#   text, `1.50` as `1.5`); an empty answer is zero rows.
# - test_a_line_in_many_pieces_is_read_whole: a reply and a rows line that
#   arrive in pieces, split inside a member, are each read as one line.
# - test_a_timed_run_reads_the_count_alone: without `materialize` the reply's
#   row count is the answer and no rows line is read.
# - test_refusals_and_failures_are_answers: a refusal with a token, a bind
#   failure and an execution failure are the three answers (the message kept
#   for the console), and a refusal token holding a slash is a fault.
# - test_close_and_prepare_again: close sends the close line once and only
#   when prepared; preparing again closes first; a run before prepare raises.
# - test_every_broken_reply_is_a_fault_naming_the_cause: a fault reply (with
#   the worker's error output), a reply that is not JSON, one without
#   `reply`, a reply of another kind, an end of output, a silence past the
#   limit, a row count that differs from the rows sent, rows that cannot be
#   read, an unknown compare, a member missing, a types member that is not a
#   list or not text, a row count not whole or negative: each raises with its
#   exact cause.
# - test_finish_expects_status_zero_and_faults_are_the_workers: the exit status
#   0 ends cleanly and any other raises with the status; the page faults are
#   the transport's; kill stops the worker.
# - test_refusal_tokens: letters, digits, `_` and `.` only, never empty.
# - test_a_values_only_arm_meets_duckdb_decimals_as_floats: in a whole run
#   over a DuckDB stand-in, a DECIMAL answer of DuckDB against the worker's
#   DOUBLE of the same value is verified and timed when the worker compares
#   by value, the files say so (comparison.txt, arm.json), and the console
#   names the arm; the same answer from a worker that compares typed is a
#   wrong answer, not timed.
# - test_values_only_rows: a decimal cell becomes the real of its value, other
#   cells are kept and the declared types are dropped.
# - test_the_in_process_arm_is_named_from_the_run: an arm that does not name
#   itself is written as the in-process arm with the run's komira version,
#   threads and memory limit.

from std.memory import ArcPointer
from std.os import makedirs
from std.pathlib import Path
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true

from bench_data import find_manifest
from bench_duckdb import (
    BenchClock,
    Cell,
    DuckDbSession,
    DuckDbTransport,
    FaultCount,
    ResultSet,
    StdoutChunk,
)
from bench_duckdb.cells import KIND_DECIMAL, KIND_FLOAT, KIND_INT
from bench_duckdb.text import slice_bytes
from bench_report import DuckDbPin
from json import parse_json_value
from runtime_paths import test_tmpdir

from bench_plan_index import TableBinding
from bench_runner import (
    ARM_BIND_FAIL,
    ARM_EXEC_FAIL,
    ARM_REFUSED,
    ARM_ROWS,
    HostFacts,
    NoCacheDropper,
    QuerySpec,
    RefusalArm,
    RunInputs,
    RunSettings,
    WorkerArm,
    arm_json,
    format_run,
    is_refusal_token,
    run_queries,
    values_only_rows,
    write_run,
)

comptime _SHA: String = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
comptime _MS: Int = 1_000_000

comptime _PREPARED_VALUES: String = (
    '{"reply":"prepared","lane":"python","library":"pandas","version":"3.0.6",'
    '"threads":"1 (pandas runs on one thread)","memory_limit":"none (pandas has no memory limit)","compare":"values"}'
)
comptime _PREPARED_TYPED: String = (
    '{"reply":"prepared","lane":"python","library":"komira","version":"0.1.0",'
    '"threads":"4","memory_limit":"16384 bytes","compare":"typed"}'
)


# --- the worker stand-in ---------------------------------------------------------


struct FakeWorker(DuckDbTransport):
    """Answers each line it is sent with the next scripted reply (one or more
    lines), read in pieces where the reply holds `<chunk>`. A reply of
    `<eof>` ends the output, `<silent>` is a wait that times out. Each piece
    read moves the clock by `cost`."""

    var sent: ArcPointer[List[String]]
    var replies: List[String]
    var queued: List[String]
    var clock: ArcPointer[Int]
    var cost: Int
    var stderr: String
    var exit_status: Int
    var killed: ArcPointer[Bool]

    def __init__(
        out self,
        sent: ArcPointer[List[String]],
        var replies: List[String],
        clock: ArcPointer[Int] = ArcPointer[Int](0),
        cost: Int = 0,
        var stderr: String = String(""),
        exit_status: Int = 0,
        killed: ArcPointer[Bool] = ArcPointer[Bool](False),
    ):
        self.sent = sent
        self.replies = replies^
        self.queued = List[String]()
        self.clock = clock
        self.cost = cost
        self.stderr = stderr^
        self.exit_status = exit_status
        self.killed = killed

    def send(mut self, text: String) raises:
        self.sent[].append(text)
        if len(self.replies) > 0:
            var reply = self.replies.pop(0)
            var pieces = reply.split("<chunk>")
            for i in range(len(pieces)):
                self.queued.append(String(pieces[i]))

    def read_stdout(mut self, max_wait_ms: Int) raises -> StdoutChunk:
        if len(self.queued) == 0:
            return StdoutChunk(String(""), True)
        var r = self.queued.pop(0)
        if r == String("<eof>"):
            return StdoutChunk(String(""), True)
        if r == String("<silent>"):
            return StdoutChunk(String(""), False, True)
        self.clock[] = self.clock[] + self.cost
        return StdoutChunk(r^, False)

    def take_stderr(mut self) raises -> String:
        var e = self.stderr.copy()
        self.stderr = String("")
        return e^

    def kill(mut self) raises:
        self.killed[] = True

    def finish(mut self) raises -> Int:
        return self.exit_status

    def child_faults(self) -> Optional[FaultCount]:
        return Optional[FaultCount](FaultCount(Int64(120), Int64(3)))


def _arm(var replies: List[String], sent: ArcPointer[List[String]]) -> WorkerArm[FakeWorker]:
    return WorkerArm[FakeWorker](FakeWorker(sent, replies^), 1000)


def _sent() -> ArcPointer[List[String]]:
    return ArcPointer[List[String]](List[String]())


def _tables() -> List[TableBinding]:
    var t = List[TableBinding]()
    t.append(TableBinding(String("lineitem"), String("/data/lineitem.parquet"), 6))
    return t^


def _query(materialized_text: String = String("select 1")) -> QuerySpec:
    return QuerySpec(String("tpch"), String("q6"), String("tpch"), materialized_text)


def _list(a: String) -> List[String]:
    var l = List[String]()
    l.append(a)
    return l^


def _list2(a: String, b: String) -> List[String]:
    var l = _list(a)
    l.append(b)
    return l^


def _list3(a: String, b: String, c: String) -> List[String]:
    var l = _list2(a, b)
    l.append(c)
    return l^


# --- the protocol ----------------------------------------------------------------


def test_prepare_sends_the_tables_and_settings_and_reads_who_the_worker_is() raises:
    var sent = _sent()
    var arm = _arm(_list(String(_PREPARED_VALUES) + "\n"), sent)
    assert_equal(arm.label(), String("worker"))
    arm.prepare(_tables(), 4, 16384)
    assert_equal(
        sent[][0],
        String(
            '{"op":"prepare","threads":4,"memory_limit_bytes":16384,'
            '"tables":[{"name":"lineitem","path":"/data/lineitem.parquet","rows":6}]}\n'
        ),
    )
    var who = arm.identity()
    assert_equal(who.lane, String("python"))
    assert_equal(who.library, String("pandas"))
    assert_equal(who.version, String("3.0.6"))
    assert_equal(who.threads, String("1 (pandas runs on one thread)"))
    assert_equal(who.memory_limit, String("none (pandas has no memory limit)"))
    assert_equal(arm.label(), String("pandas"))
    assert_true(arm.values_only())

    var typed = _arm(_list(String(_PREPARED_TYPED) + "\n"), _sent())
    typed.prepare(_tables(), 4, 16384)
    assert_false(typed.values_only())
    assert_equal(typed.identity().library, String("komira"))


def test_a_run_with_rows_reads_the_rows_and_their_declared_types() raises:
    var sent = _sent()
    var arm = _arm(
        _list3(
            String(_PREPARED_TYPED) + "\n",
            String('{"reply":"rows","row_count":2,"types":["VARCHAR","DECIMAL(15,2)","BIGINT"]}\n')
            + String('[{"k":"a","v":"1.50","n":3},{"k":"b","v":"-0.25","n":null}]\n'),
            String('{"reply":"rows","row_count":0,"types":["BIGINT"]}\n[]\n'),
        ),
        sent,
    )
    arm.prepare(_tables(), 4, 16384)
    var q = QuerySpec(String("h2o"), String("q1"), String("h2o_groupby"), String('select "x"\nfrom t'))
    var a = arm.run(q, True)
    assert_equal(
        sent[][1],
        String('{"op":"run","key":"h2o/q1","suite":"h2o","id":"q1","sql":"select \\"x\\"\\nfrom t","materialize":true}\n'),
    )
    assert_equal(a.kind, ARM_ROWS)
    assert_equal(a.row_count, Int64(2))
    assert_equal(len(a.rows.names), 3)
    assert_equal(a.rows.names[1], String("v"))
    assert_equal(a.rows.rows[0][1].kind, KIND_DECIMAL)
    assert_equal(a.rows.rows[0][1].s, String("1.5"))
    assert_equal(a.rows.rows[1][1].s, String("-0.25"))
    assert_equal(a.rows.rows[0][2].kind, KIND_INT)
    assert_true(a.rows.rows[1][2].is_null())
    assert_equal(len(a.rows.types), 3)
    assert_equal(a.rows.types[0], String("VARCHAR"))
    assert_equal(a.rows.types[1], String("DECIMAL(15,2)"))
    assert_equal(a.rows.types[2], String("BIGINT"))
    var empty = arm.run(q, True)
    assert_equal(empty.kind, ARM_ROWS)
    assert_equal(empty.rows.row_count(), 0)


def test_a_line_in_many_pieces_is_read_whole() raises:
    var arm = _arm(
        _list2(
            String(_PREPARED_VALUES) + "\n",
            String('{"reply":"rows","row_count":2,<chunk>"types":["BIGINT"]}\n[{"n":1},<chunk>{"n"<chunk>:2}]\n'),
        ),
        _sent(),
    )
    arm.prepare(_tables(), 4, 16384)
    var a = arm.run(_query(), True)
    assert_equal(a.row_count, Int64(2))
    assert_equal(a.rows.rows[1][0].i, Int64(2))


def test_a_timed_run_reads_the_count_alone() raises:
    var sent = _sent()
    var arm = _arm(
        _list3(
            String(_PREPARED_VALUES) + "\n",
            String('{"reply":"rows","row_count":7,"types":["BIGINT"]}\n'),
            String('{"reply":"rows","row_count":7,"types":["BIGINT"]}\n'),
        ),
        sent,
    )
    arm.prepare(_tables(), 4, 16384)
    var a = arm.run(_query(), False)
    assert_equal(a.kind, ARM_ROWS)
    assert_equal(a.row_count, Int64(7))
    assert_equal(a.rows.row_count(), 0)
    assert_true(sent[][1].find('"materialize":false').or_else(-1) >= 0)
    # nothing was left unread: the next reply is the next run's
    var b = arm.run(_query(), False)
    assert_equal(b.row_count, Int64(7))


def test_refusals_and_failures_are_answers() raises:
    var replies = List[String]()
    replies.append(String(_PREPARED_VALUES) + "\n")
    replies.append(String('{"reply":"refused","construct":"lower.LOWERING_JOIN_UNSERVED"}\n'))
    replies.append(String('{"reply":"bind_fail","message":"no column l_x"}\n'))
    replies.append(String('{"reply":"exec_fail","message":"MemoryError: out of memory"}\n'))
    replies.append(String('{"reply":"refused","construct":"a/b"}\n'))
    var arm = _arm(replies^, _sent())
    arm.prepare(_tables(), 4, 16384)
    var r = arm.run(_query(), True)
    assert_equal(r.kind, ARM_REFUSED)
    assert_equal(r.detail, String("lower.LOWERING_JOIN_UNSERVED"))
    var b = arm.run(_query(), True)
    assert_equal(b.kind, ARM_BIND_FAIL)
    assert_equal(b.detail, String("no column l_x"))
    var e = arm.run(_query(), True)
    assert_equal(e.kind, ARM_EXEC_FAIL)
    assert_equal(e.detail, String("MemoryError: out of memory"))
    assert_equal(arm.last_failure, String("MemoryError: out of memory"))
    with assert_raises(contains="the worker's refusal token is not letters, digits, _ and .: a/b"):
        _ = arm.run(_query(), True)


def test_close_and_prepare_again() raises:
    var sent = _sent()
    var replies = List[String]()
    replies.append(String(_PREPARED_VALUES) + "\n")
    replies.append(String('{"reply":"closed"}\n'))
    replies.append(String(_PREPARED_VALUES) + "\n")
    replies.append(String('{"reply":"closed"}\n'))
    replies.append(String(_PREPARED_VALUES) + "\n")
    var arm = _arm(replies^, sent)
    with assert_raises(contains="the worker arm runs a query before it is prepared"):
        _ = arm.run(_query(), True)
    arm.close()
    assert_equal(len(sent[]), 0)
    arm.prepare(_tables(), 4, 16384)
    arm.close()
    arm.close()
    assert_equal(sent[][1], String('{"op":"close"}\n'))
    arm.prepare(_tables(), 4, 16384)
    # preparing again first closes
    arm.prepare(_tables(), 4, 16384)
    assert_equal(len(sent[]), 5)
    assert_equal(sent[][3], String('{"op":"close"}\n'))
    assert_true(sent[][4].startswith('{"op":"prepare"'))


def _fault_of(
    var replies: List[String], run: Bool, message: String, stderr: String = String(""), prefix: Bool = False
) raises:
    """`message` is the exact text of the raise of the step after the
    prepare (or of the prepare itself when `run` is false), or its start
    with `prefix` (where the rest is the JSON reader's own text)."""
    var sent = _sent()
    var arm = WorkerArm[FakeWorker](FakeWorker(sent, replies^, stderr=stderr), 1000)
    var got = String("")
    try:
        arm.prepare(_tables(), 4, 16384)
        if run:
            _ = arm.run(_query(), True)
    except e:
        got = String(e)
    if prefix:
        assert_true(got.startswith(message), got)
    else:
        assert_equal(got, message)


def test_every_broken_reply_is_a_fault_naming_the_cause() raises:
    _fault_of(
        _list(String('{"reply":"fault","message":"prepare with 8 threads after 4"}\n')),
        False,
        String("the worker failed: prepare with 8 threads after 4\nthe worker's error output:\nTraceback ...\n"),
        String("Traceback ...\n"),
    )
    _fault_of(_list(String('{"reply":"fault"}\n')), False, String("the worker failed: "))
    _fault_of(
        _list(String("not json\n")),
        False,
        String("the worker's reply is not JSON: JsonError"),
        prefix=True,
    )
    _fault_of(_list(String('{"ok":1}\n')), False, String('the worker\'s reply has no reply member: {"ok":1}'))
    _fault_of(_list(String('{"reply":"closed"}\n')), False, String("the worker's reply is closed, not prepared"))
    _fault_of(_list(String("<eof>")), False, String("the worker ended its output before it replied"))
    _fault_of(_list(String("<silent>")), False, String("the worker wrote nothing for 1000 ms"))
    _fault_of(
        _list(String('{"reply":"prepared","lane":"python","library":"pandas","version":"1","threads":"1","memory_limit":"none","compare":"exact"}\n')),
        False,
        String("the worker's compare is exact, not typed or values"),
    )
    _fault_of(
        _list(String('{"reply":"prepared","lane":"python","version":"1","threads":"1","memory_limit":"none","compare":"typed"}\n')),
        False,
        String("the worker's prepared reply has no library"),
    )
    _fault_of(
        _list(String('{"reply":"prepared","lane":7,"library":"x","version":"1","threads":"1","memory_limit":"none","compare":"typed"}\n')),
        False,
        String("the worker's prepared reply: lane is not a string"),
    )
    _fault_of(
        _list2(String(_PREPARED_VALUES) + "\n", String('{"reply":"closed"}\n')),
        True,
        String("the worker's reply to a run is closed"),
    )
    _fault_of(
        _list2(String(_PREPARED_VALUES) + "\n", String('{"reply":"rows","row_count":2,"types":["BIGINT"]}\n[{"n":1}]\n')),
        True,
        String("the worker said 2 rows and sent 1"),
    )
    _fault_of(
        _list2(String(_PREPARED_VALUES) + "\n", String('{"reply":"rows","row_count":1,"types":["BIGINT"]}\n[{"n":[1]}]\n')),
        True,
        String("the worker's rows are not readable: "),
        prefix=True,
    )
    _fault_of(
        _list2(String(_PREPARED_VALUES) + "\n", String('{"reply":"rows","row_count":1}\n')),
        True,
        String("the worker's rows reply has no types"),
    )
    _fault_of(
        _list2(String(_PREPARED_VALUES) + "\n", String('{"reply":"rows","row_count":1,"types":"BIGINT"}\n')),
        True,
        String("the worker's rows reply: types is not a list"),
    )
    _fault_of(
        _list2(String(_PREPARED_VALUES) + "\n", String('{"reply":"rows","row_count":1,"types":[1]}\n')),
        True,
        String("the worker's rows reply: a type is not a string"),
    )
    _fault_of(
        _list2(String(_PREPARED_VALUES) + "\n", String('{"reply":"rows","row_count":1.5,"types":[]}\n')),
        True,
        String("the worker's rows reply: row_count is not a whole number"),
    )
    _fault_of(
        _list2(String(_PREPARED_VALUES) + "\n", String('{"reply":"rows","row_count":-1,"types":[]}\n')),
        True,
        String("the worker's rows reply: row_count is negative"),
    )
    _fault_of(
        _list2(String(_PREPARED_VALUES) + "\n", String('{"reply":"rows","types":[]}\n')),
        True,
        String("the worker's rows reply has no row_count"),
    )


def test_finish_expects_status_zero_and_faults_are_the_workers() raises:
    var ok = WorkerArm[FakeWorker](FakeWorker(_sent(), List[String]()), 0)
    ok.finish()
    var f = ok.faults()
    assert_true(Bool(f))
    assert_equal(f.value().minor, Int64(120))
    assert_equal(f.value().major, Int64(3))
    var killed = ArcPointer[Bool](False)
    var bad = WorkerArm[FakeWorker](
        FakeWorker(_sent(), List[String](), exit_status=1, stderr=String("boom\n"), killed=killed), 0
    )
    with assert_raises(contains="the worker exited with status 1\nthe worker's error output:\nboom"):
        bad.finish()
    bad.kill()
    assert_true(killed[])


def test_refusal_tokens() raises:
    assert_true(is_refusal_token(String("no_query")))
    assert_true(is_refusal_token(String("lower.LOWERING_JOIN_UNSERVED")))
    assert_true(is_refusal_token(String("q9")))
    assert_false(is_refusal_token(String("")))
    assert_false(is_refusal_token(String("a b")))
    assert_false(is_refusal_token(String("a/b")))
    assert_false(is_refusal_token(String("a-b")))


def test_values_only_rows() raises:
    var rs = ResultSet()
    rs.names.append(String("d"))
    rs.names.append(String("t"))
    rs.types.append(String("DECIMAL(15,2)"))
    rs.types.append(String("VARCHAR"))
    var r = List[Cell]()
    r.append(Cell.decimal(String("12.25")))
    r.append(Cell.text(String("x")))
    rs.add_row(r^)
    var r2 = List[Cell]()
    r2.append(Cell.null())
    r2.append(Cell.integer(Int64(4)))
    rs.add_row(r2^)
    var v = values_only_rows(rs)
    assert_equal(len(v.types), 0)
    assert_equal(len(v.names), 2)
    assert_equal(v.rows[0][0].kind, KIND_FLOAT)
    assert_equal(v.rows[0][0].f, 12.25)
    assert_equal(v.rows[0][1].s, String("x"))
    assert_true(v.rows[1][0].is_null())
    assert_equal(v.rows[1][1].i, Int64(4))


# --- a whole run -----------------------------------------------------------------


struct FakeDuckDb(DuckDbTransport):
    """A DuckDB that answers the settings read-back, the query `revenue` (its
    rows `json`, DESCRIBE `types`) and nothing else, each run `cost` ns."""

    var clock: ArcPointer[Int]
    var json: String
    var types: String
    var cost: Int
    var chunks: List[String]
    var advances: List[Int]
    var mode: String
    var statement: String
    var pending_cost: Int

    def __init__(out self, clock: ArcPointer[Int], var json: String, var types: String, cost: Int):
        self.clock = clock
        self.json = json^
        self.types = types^
        self.cost = cost
        self.chunks = List[String]()
        self.advances = List[Int]()
        self.mode = String("")
        self.statement = String("")
        self.pending_cost = 0

    def _statement(mut self):
        var s = self.statement.copy()
        self.statement = String("")
        if s.find(String("current_setting('threads')")).or_else(-1) >= 0:
            self.chunks.append(
                String('[{"threads":4,"memory_limit":"16.0 KiB","version":"v1.5.6","source_id":"069cc9f9b5"}]\n')
            )
            self.advances.append(0)
            return
        if s.find(String("revenue")).or_else(-1) < 0:
            return
        if s.startswith(String("DESCRIBE ")):
            if self.mode == "json":
                self.chunks.append(self.types + String("\n"))
                self.advances.append(0)
            return
        if self.mode == "json":
            self.chunks.append(self.json + String("\n"))
            self.advances.append(0)
        self.pending_cost = self.cost

    def send(mut self, text: String) raises:
        var rest = text
        while rest.byte_length() > 0:
            var nl = rest.find(String("\n")).or_else(-1)
            var line = rest
            if nl >= 0:
                line = String(rest[byte=0:nl])
                rest = slice_bytes(rest, nl + 1, rest.byte_length())
            else:
                rest = String("")
            if line.startswith(String(".mode ")):
                self.mode = String(line[byte=6 : line.byte_length()])
            elif line.startswith(String(".print ")):
                var payload = String(line[byte=7 : line.byte_length()])
                var advance = 0
                if payload.startswith(String("@@E")):
                    advance = self.pending_cost
                    self.pending_cost = 0
                self.chunks.append(payload + String("\n"))
                self.advances.append(advance)
            else:
                self.statement += line + String("\n")
                if line.endswith(String(";")):
                    self._statement()

    def read_stdout(mut self, max_wait_ms: Int) raises -> StdoutChunk:
        if len(self.chunks) == 0:
            return StdoutChunk(String(""), True)
        self.clock[] = self.clock[] + self.advances.pop(0)
        return StdoutChunk(self.chunks.pop(0), False)

    def take_stderr(mut self) raises -> String:
        return String("")

    def kill(mut self) raises:
        pass

    def finish(mut self) raises -> Int:
        return 0


comptime _DECIMAL_JSON: String = '[{"revenue":"12.34"}]'
comptime _DECIMAL_TYPES: String = (
    '[{"column_name":"revenue","column_type":"DECIMAL(15,2)","null":"YES","key":null,"default":null,"extra":null}]'
)


def _inputs() raises -> RunInputs:
    return RunInputs(
        find_manifest(String("tpch"), String("sf1")),
        String("/cache"),
        String(_SHA),
        DuckDbPin(String("1.5.6"), String(_SHA), String("PINNED")),
        HostFacts(
            String("test-class"), String("test cpu"), Int64(4), Int64(17179869184), String("linux 6.1"), String("0.0.0-test")
        ),
    )


def _worker_replies(prepared: String) -> List[String]:
    """The prepare, the check run with rows, then the timed runs (2 sweeps x 3
    reps) and the close."""
    var l = List[String]()
    l.append(prepared + "\n")
    l.append(String('{"reply":"rows","row_count":1,"types":["DOUBLE"]}\n[{"revenue":12.34}]\n'))
    for _ in range(6):
        l.append(String('{"reply":"rows","row_count":1,"types":["DOUBLE"]}\n'))
    l.append(String('{"reply":"closed"}\n'))
    return l^


def test_a_values_only_arm_meets_duckdb_decimals_as_floats() raises:
    var clock = ArcPointer[Int](1000)
    var session = DuckDbSession[FakeDuckDb](
        FakeDuckDb(clock, String(_DECIMAL_JSON), String(_DECIMAL_TYPES), 2 * _MS), BenchClock.manual(clock)
    )
    var arm = WorkerArm[FakeWorker](FakeWorker(_sent(), _worker_replies(String(_PREPARED_VALUES)), clock, 3 * _MS), 0)
    var none = NoCacheDropper()
    var queries = List[QuerySpec]()
    queries.append(QuerySpec(String("tpch"), String("q6"), String("tpch"), String("select revenue from lineitem")))
    var out = run_queries(session, arm, none, BenchClock.manual(clock), queries, _inputs(), RunSettings(4, 16384, 2, 3, 0, 3, 1.0))
    arm.close()
    assert_true(out.values_only)
    assert_equal(out.outcomes[0].stage, String("EXEC_OK"))
    assert_true(out.outcomes[0].timed)
    assert_equal(out.arm.library, String("pandas"))
    assert_equal(
        arm_json(out.arm, out.values_only),
        String(
            '{"lane":"python","library":"pandas","version":"3.0.6","threads":"1 (pandas runs on one thread)",'
            '"memory_limit":"none (pandas has no memory limit)","compare":"values"}\n'
        ),
    )
    var report = format_run(out)
    assert_true(
        report.startswith(
            String("arm python pandas 3.0.6 | threads 1 (pandas runs on one thread) | memory limit none (pandas has no memory limit)\n")
        )
    )
    assert_true(report.find(String("; decimals as floats, declared types not compared\n")).or_else(-1) >= 0)
    var dir = test_tmpdir() + String("/worker_arm_run")
    makedirs(dir, exist_ok=True)
    write_run(out, dir)
    var comparison = Path(dir + String("/comparison.txt")).read_text()
    assert_true(comparison.find(String("decimals compared as floats; declared column types not compared\n")).or_else(-1) >= 0)
    assert_false(comparison.find(String("exact declared column types")).or_else(-1) >= 0)
    var written = parse_json_value(Path(dir + String("/arm.json")).read_text())
    assert_equal(written.get(String("compare")).as_string(), String("values"))

    # the same answer from a worker that compares typed: DOUBLE against
    # DuckDB's DECIMAL is a wrong answer, and nothing is timed
    var clock2 = ArcPointer[Int](1000)
    var session2 = DuckDbSession[FakeDuckDb](
        FakeDuckDb(clock2, String(_DECIMAL_JSON), String(_DECIMAL_TYPES), 2 * _MS), BenchClock.manual(clock2)
    )
    var typed = WorkerArm[FakeWorker](FakeWorker(_sent(), _worker_replies(String(_PREPARED_TYPED)), clock2, 3 * _MS), 0)
    var out2 = run_queries(session2, typed, none, BenchClock.manual(clock2), queries, _inputs(), RunSettings(4, 16384, 2, 3, 0, 3, 1.0))
    assert_false(out2.values_only)
    assert_equal(out2.outcomes[0].stage, String("EXEC_FAIL"))
    assert_false(out2.outcomes[0].timed)


def test_the_in_process_arm_is_named_from_the_run() raises:
    var clock = ArcPointer[Int](1000)
    var session = DuckDbSession[FakeDuckDb](
        FakeDuckDb(clock, String(_DECIMAL_JSON), String(_DECIMAL_TYPES), 2 * _MS), BenchClock.manual(clock)
    )
    var arm = RefusalArm()
    var none = NoCacheDropper()
    var queries = List[QuerySpec]()
    queries.append(QuerySpec(String("tpch"), String("q6"), String("tpch"), String("select revenue from lineitem")))
    var out = run_queries(session, arm, none, BenchClock.manual(clock), queries, _inputs(), RunSettings(4, 16384, 2, 3, 0, 3, 1.0))
    assert_false(out.values_only)
    assert_equal(
        arm_json(out.arm, out.values_only),
        String('{"lane":"in_process","library":"refusal","version":"0.0.0-test","threads":"4","memory_limit":"16384 bytes","compare":"typed"}\n'),
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
