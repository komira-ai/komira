# A library of a lane as the runner's arm: pandas, polars or the komira SDK of
# a lane's language, serving queries in a worker process of its own (the
# Python lane in python/bench_lane, the TypeScript lane in node/bench_lane).
# The runner starts the worker (`--worker` and `--worker-arg`) and speaks to
# it over its stdin and stdout, one line of JSON each way; its stderr is read
# only for the text of a fault.
#
#   prepare  {"op":"prepare","threads":N,"memory_limit_bytes":N,"tables":[{"name","path","rows"}]}
#            -> {"reply":"prepared","lane","library","version","threads","memory_limit","compare"}
#            `compare` is `typed` (the answer's declared column types are the
#            SQL's, decimals exact) or `values` (the library holds decimal
#            columns as floats: `values_only`). Preparing again first closes.
#   run      {"op":"run","key","suite","id","sql","materialize":B}
#            -> {"reply":"rows","row_count":N,"types":[...]} and, with
#               `materialize`, one more line: the rows as one JSON array of
#               objects, in the form DuckDB's JSON mode prints
#               (`parse_json_rows` reads both), the types being DuckDB's names
#            -> {"reply":"refused","construct":T}  (T: letters, digits, `_`, `.`)
#            -> {"reply":"bind_fail","message":M} or {"reply":"exec_fail","message":M}
#   close    {"op":"close"} -> {"reply":"closed"}; the process stays up
#   any      -> {"reply":"fault","message":M}: a fault of the worker
#
# A fault, a reply that is not JSON or not one of these, an end of output and
# a silence longer than `max_silence_ms` (0: no limit) are raises: they end the
# run. `finish` ends the worker by closing its stdin and expects exit status 0.
# The runner times `run` with its own clock around the request and the reply;
# a timed run asks for no rows, so its reply is one short line. The page
# faults are the worker process's (`child_faults` of the transport).

from bench_duckdb import DuckDbTransport, FaultCount, ResultSet, duckdb_declared_type, parse_json_rows
from json import JsonValue, parse_json_value
from bench_plan_index import TableBinding

from .arm import ArmAnswer, ArmIdentity, EngineArm
from .query import QuerySpec

comptime COMPARE_TYPED: String = "typed"
comptime COMPARE_VALUES: String = "values"


def _is_token_byte(c: UInt8) -> Bool:
    return (
        (c >= 0x61 and c <= 0x7A)
        or (c >= 0x41 and c <= 0x5A)
        or (c >= 0x30 and c <= 0x39)
        or c == 0x5F
        or c == 0x2E
    )


def is_refusal_token(text: String) -> Bool:
    """Whether `text` is a refusal token a worker may name: one or more
    letters, digits, `_` and `.`, and nothing else (so never a path)."""
    var b = text.as_bytes()
    if len(b) == 0:
        return False
    for i in range(len(b)):
        if not _is_token_byte(b[i]):
            return False
    return True


def prepare_request(tables: List[TableBinding], threads: Int, memory_limit_bytes: Int) raises -> String:
    """The `prepare` line (without its newline)."""
    var o = JsonValue.empty_object()
    o.set_member(String("op"), JsonValue.from_string(String("prepare")))
    o.set_member(String("threads"), JsonValue.from_i64(Int64(threads)))
    o.set_member(String("memory_limit_bytes"), JsonValue.from_i64(Int64(memory_limit_bytes)))
    var list = JsonValue.empty_array()
    for i in range(len(tables)):
        var t = JsonValue.empty_object()
        t.set_member(String("name"), JsonValue.from_string(tables[i].name.copy()))
        t.set_member(String("path"), JsonValue.from_string(tables[i].path.copy()))
        t.set_member(String("rows"), JsonValue.from_i64(Int64(tables[i].rows)))
        list.push(t^)
    o.set_member(String("tables"), list^)
    return o.serialize()


def run_request(query: QuerySpec, materialize: Bool) raises -> String:
    """The `run` line (without its newline)."""
    var o = JsonValue.empty_object()
    o.set_member(String("op"), JsonValue.from_string(String("run")))
    o.set_member(String("key"), JsonValue.from_string(query.key()))
    o.set_member(String("suite"), JsonValue.from_string(query.suite.copy()))
    o.set_member(String("id"), JsonValue.from_string(query.id.copy()))
    o.set_member(String("sql"), JsonValue.from_string(query.text.copy()))
    o.set_member(String("materialize"), JsonValue.from_bool(materialize))
    return o.serialize()


def _text_member(o: JsonValue, key: String, what: String) raises -> String:
    if not o.has(key):
        raise Error("the worker's " + what + " reply has no " + key)
    var v = o.get(key)
    if not v.is_string():
        raise Error("the worker's " + what + " reply: " + key + " is not a string")
    return v.as_string()


def _int_member(o: JsonValue, key: String, what: String) raises -> Int64:
    if not o.has(key):
        raise Error("the worker's " + what + " reply has no " + key)
    var v = o.get(key)
    if not v.is_integral_number():
        raise Error("the worker's " + what + " reply: " + key + " is not a whole number")
    var n = v.as_int64()
    if n < 0:
        raise Error("the worker's " + what + " reply: " + key + " is negative")
    return n


def _types_member(o: JsonValue) raises -> List[String]:
    if not o.has(String("types")):
        raise Error("the worker's rows reply has no types")
    var v = o.get(String("types"))
    if not v.is_array():
        raise Error("the worker's rows reply: types is not a list")
    var out = List[String]()
    for i in range(v.array_len()):
        var t = v.element_at(i)
        if not t.is_string():
            raise Error("the worker's rows reply: a type is not a string")
        out.append(t.as_string())
    return out^


struct WorkerArm[T: DuckDbTransport](EngineArm):
    """A worker process, over the transport `T`, as the arm. `last_failure`
    is the message of the last bind or execution failure the worker
    reported, for the console."""

    var _t: Self.T
    var _max_silence_ms: Int
    var _pending: String
    var _scanned: Int
    """How many leading bytes of `_pending` are known to hold no newline, so a
    long line arriving in many chunks is scanned once, not once per chunk."""
    var _identity: ArmIdentity
    var _values_only: Bool
    var _prepared: Bool
    var last_failure: String

    def __init__(out self, var transport: Self.T, max_silence_ms: Int):
        self._t = transport^
        self._max_silence_ms = max_silence_ms
        self._pending = String("")
        self._scanned = 0
        self._identity = ArmIdentity(String("worker"), String("worker"), String(""), String(""), String(""))
        self._values_only = False
        self._prepared = False
        self.last_failure = String("")

    def _fault(mut self, var message: String) raises -> Error:
        var err = self._t.take_stderr()
        if err.byte_length() > 0:
            message += String("\nthe worker's error output:\n") + err
        return Error(message^)

    def _line(mut self) raises -> String:
        """The next line of the worker's output, without its newline."""
        while True:
            var at = self._pending.find("\n", self._scanned).or_else(-1)
            if at >= 0:
                self._scanned = 0
                var line = String(self._pending[byte=0:at])
                var rest = String(self._pending[byte = at + 1 : self._pending.byte_length()])
                self._pending = rest^
                return line^
            var chunk = self._t.read_stdout(self._max_silence_ms)
            if chunk.timed_out:
                var fault = self._fault(
                    String("the worker wrote nothing for ") + String(self._max_silence_ms) + String(" ms")
                )
                raise fault^
            if chunk.eof and chunk.text.byte_length() == 0:
                var fault = self._fault(String("the worker ended its output before it replied"))
                raise fault^
            self._scanned = self._pending.byte_length()
            self._pending += chunk.text

    def _reply(mut self, request: String, want: String) raises -> JsonValue:
        """Send `request`, read the reply line, and return it once it is an
        object whose `reply` is `want`, or one of the outcomes of a run when
        `want` is `run`."""
        self._t.send(request + String("\n"))
        var line = self._line()
        var o: JsonValue
        try:
            o = parse_json_value(line)
        except e:
            var fault = self._fault(String("the worker's reply is not JSON: ") + String(e))
            raise fault^
        if not o.is_object() or not o.has(String("reply")) or not o.get(String("reply")).is_string():
            var fault = self._fault(String("the worker's reply has no reply member: ") + line)
            raise fault^
        var kind = o.get(String("reply")).as_string()
        if kind == String("fault"):
            var message = String("")
            if o.has(String("message")) and o.get(String("message")).is_string():
                message = o.get(String("message")).as_string()
            var fault = self._fault(String("the worker failed: ") + message)
            raise fault^
        if want == String("run"):
            if kind != String("rows") and kind != String("refused") and kind != String("bind_fail") and kind != String("exec_fail"):
                var fault = self._fault(String("the worker's reply to a run is ") + kind)
                raise fault^
        elif kind != want:
            var fault = self._fault(String("the worker's reply is ") + kind + String(", not ") + want)
            raise fault^
        return o^

    def label(self) -> String:
        return self._identity.library.copy()

    def identity(self) -> ArmIdentity:
        return self._identity.copy()

    def values_only(self) -> Bool:
        return self._values_only

    def prepare(mut self, tables: List[TableBinding], threads: Int, memory_limit_bytes: Int) raises:
        if self._prepared:
            self.close()
        var o = self._reply(prepare_request(tables, threads, memory_limit_bytes), String("prepared"))
        var what = String("prepared")
        var compare = _text_member(o, String("compare"), what)
        if compare != String(COMPARE_TYPED) and compare != String(COMPARE_VALUES):
            var fault = self._fault(String("the worker's compare is ") + compare + String(", not typed or values"))
            raise fault^
        self._identity = ArmIdentity(
            _text_member(o, String("lane"), what),
            _text_member(o, String("library"), what),
            _text_member(o, String("version"), what),
            _text_member(o, String("threads"), what),
            _text_member(o, String("memory_limit"), what),
        )
        self._values_only = compare == String(COMPARE_VALUES)
        self._prepared = True

    def run(mut self, query: QuerySpec, materialize: Bool) raises -> ArmAnswer:
        if not self._prepared:
            raise Error("the worker arm runs a query before it is prepared")
        var o = self._reply(run_request(query, materialize), String("run"))
        var kind = o.get(String("reply")).as_string()
        if kind == String("refused"):
            var token = _text_member(o, String("construct"), kind)
            if not is_refusal_token(token):
                var fault = self._fault(String("the worker's refusal token is not letters, digits, _ and .: ") + token)
                raise fault^
            return ArmAnswer.refused(token^)
        if kind == String("bind_fail") or kind == String("exec_fail"):
            var message = _text_member(o, String("message"), kind)
            self.last_failure = message.copy()
            if kind == String("bind_fail"):
                return ArmAnswer.bind_failed(message^)
            return ArmAnswer.exec_failed(message^)
        var count = _int_member(o, String("row_count"), kind)
        var types = _types_member(o)
        if not materialize:
            return ArmAnswer.counted(count)
        var rows: ResultSet
        try:
            rows = parse_json_rows(self._line(), types)
        except e:
            var fault = self._fault(String("the worker's rows are not readable: ") + String(e))
            raise fault^
        if Int64(rows.row_count()) != count:
            var fault = self._fault(
                String("the worker said ") + String(count) + String(" rows and sent ") + String(rows.row_count())
            )
            raise fault^
        var declared = List[String]()
        for i in range(len(types)):
            declared.append(duckdb_declared_type(types[i]))
        rows.types = declared^
        return ArmAnswer.with_rows(rows^)

    def close(mut self) raises:
        if not self._prepared:
            return
        _ = self._reply(String("{\"op\":\"close\"}"), String("closed"))
        self._prepared = False

    def faults(self) -> Optional[FaultCount]:
        return self._t.child_faults()

    def finish(mut self) raises:
        """End the worker: close its stdin and wait for it. Raises when it
        exits with a status other than 0."""
        var status = self._t.finish()
        if status != 0:
            var fault = self._fault(String("the worker exited with status ") + String(status))
            raise fault^

    def kill(mut self) raises:
        """Stop the worker now (a fault of the run)."""
        self._t.kill()
