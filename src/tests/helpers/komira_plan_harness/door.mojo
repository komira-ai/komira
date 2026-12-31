# =============================================================================
# komira_plan_harness/door.mojo -- a plan door, behind a safe API.
# =============================================================================
#
# A plan door is a shared library that executes a serialized plan
# (`komira.plan.v1.WirePlanEnvelope` bytes) and returns the result. This file
# dlopens one, whose path is given on the command line (`--plan-door=<path>`,
# door_path_from_args), through door_ffi.mojo, which makes the C calls and says
# who owns each pointer. Everything here takes and returns values: plan bytes in,
# a arrow Table (or an Arrow IPC byte list) out, a named error on any
# refusal or protocol fault. No pointer type appears in a public signature.
#
# The C ABI this file speaks (PLAN_DOOR_ABI_VERSION):
#
#   int32_t komira_abi_version(void)                    never fails
#   void   *komira_ctx_new(void)                        NULL if no engine
#   void    komira_ctx_free(void *ctx)                  NULL is a no-op
#   const char *komira_last_error(void *ctx)            "" when none
#   int32_t komira_plan_stream(void *ctx, const uint8_t *plan, uint64_t len,
#                              struct ArrowArrayStream *out)          Door A
#   int32_t komira_plan_bytes(void *ctx, const uint8_t *plan, uint64_t len,
#                             uint8_t *out, uint64_t cap, uint64_t *out_len)
#                                                                     Door B
#
# Return codes: DOOR_OK 0, DOOR_ERR_NULL_CTX -1, DOOR_ERR_NULL_ARG -2,
# DOOR_ERR_ENGINE -3 (a refusal: komira_last_error then begins
# `PLAN_ENDPOINT_<NAME>(<code>): `), DOOR_ERR_BUFFER_TOO_SMALL -4 (Door B's
# probe: `*out_len` holds the length needed). The plan's length is an
# argument because protobuf bytes hold NULs; so does Door B's output.
#
# The order of a session: open the library, call komira_abi_version and
# refuse a mismatch (PLAN_DOOR_ABI_MISMATCH) before any other symbol is
# bound, check every symbol resolves, then komira_ctx_new.
#
# Door A. The library fills a caller-owned ArrowArrayStream; the caller owns
# the stream from then on and releases it exactly once (Arrow C Stream
# Interface). door_ffi.mojo drains it with arrow_ipc's
# drain_record_batch_stream, which copies every buffer and calls the
# stream's own release callback, then checks that the callback marked the
# struct released (PLAN_DOOR_STREAM_NOT_RELEASED otherwise).
#
# Door B. A probe (`out` NULL, `cap` 0) returns DOOR_ERR_BUFFER_TOO_SMALL
# with the length; the fill call with a buffer of exactly that length must
# return DOOR_OK and report the SAME length (PLAN_DOOR_LENGTH_MISMATCH
# otherwise). Eight guard bytes past `cap` must be left as written
# (PLAN_DOOR_OVERRUN otherwise).
#
# DOOR_OK from Door A must come with every slot of `*out` written and its
# release set: PLAN_DOOR_OUT_NOT_WRITTEN and
# PLAN_DOOR_STREAM_RELEASED_ON_RETURN otherwise, raised before any callback
# is called.
#
# A refusal (DOOR_ERR_ENGINE, from Door A, or from Door B's probe or fill)
# must leave `*out` (Door A) and `*out_len` (Door B) as the caller wrote
# them: both are pre-filled with a sentinel, and a changed byte is
# PLAN_DOOR_OUT_TOUCHED_ON_REFUSAL. An empty plan is PLAN_DOOR_EMPTY_PLAN,
# refused before any call. The refusal itself
# is PLAN_DOOR_REFUSED: <the library's last_error text>; parse_endpoint_refusal
# reads the name and the code back out of it.
# =============================================================================

from arrow.table import Table

from .door_ffi import (
    DOOR_ERR_BUFFER_TOO_SMALL,
    DOOR_ERR_ENGINE,
    DOOR_OK,
    FILL_STEP,
    PROBE_STEP,
    UNWRITTEN,
    DoorLibrary,
    DoorSession,
    bad_return,
)
from .door_ipc import decode_ipc_stream

comptime PLAN_DOOR_ABI_VERSION: Int32 = 1
"""The version of the door ABI this harness speaks (the table above)."""

comptime PLAN_DOOR_FLAG = "--plan-door"
"""The flag naming the plan-door library: `--plan-door=<path>`."""

comptime _MAX_RESULT = 1 << 34


def door_path_from_args(args: List[String]) raises -> String:
    """The path given as `--plan-door=<path>` or `--plan-door <path>`.
    Raises PLAN_DOOR_FLAG_MISSING when neither is there or the value is
    empty, and PLAN_DOOR_FLAG_BAD_VALUE when the value starts with `--` (the
    next flag taken for the path)."""
    var prefix = String(PLAN_DOOR_FLAG) + "="
    for i in range(len(args)):
        var v = String("")
        if args[i].startswith(prefix):
            v = String(args[i][byte = prefix.byte_length() :])
        elif args[i] == PLAN_DOOR_FLAG and i + 1 < len(args):
            v = args[i + 1].copy()
        else:
            continue
        if v.startswith("--"):
            raise Error(
                String("PLAN_DOOR_FLAG_BAD_VALUE: ") + PLAN_DOOR_FLAG
                + " takes a path, not the flag `" + v + "`"
            )
        if v.byte_length() > 0:
            return v^
    raise Error(
        String("PLAN_DOOR_FLAG_MISSING: no ") + PLAN_DOOR_FLAG + "=<path> argument"
    )


@fieldwise_init
struct EndpointRefusal(Copyable, Movable, Writable):
    """A refusal's `PLAN_ENDPOINT_<NAME>(<code>): <detail>` text, read back."""

    var name: String
    var code: Int
    var detail: String

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.name, "(", self.code, "): ", self.detail)


def _digits_value(s: String) raises -> Int:
    var b = s.as_bytes()
    if len(b) == 0 or len(b) > 9:
        raise Error("not a code")
    var v = 0
    for i in range(len(b)):
        if b[i] < 48 or b[i] > 57:
            raise Error("not a code")
        v = v * 10 + Int(b[i] - 48)
    return v


def parse_endpoint_refusal(text: String) raises -> EndpointRefusal:
    """Read `[PLAN_DOOR_REFUSED: ]PLAN_ENDPOINT_<NAME>(<code>): <detail>`.
    Raises PLAN_DOOR_REFUSAL_UNREADABLE when the text has another shape."""
    var lead = String("PLAN_DOOR_REFUSED: ")
    var s = String(text[byte = lead.byte_length() :]) if text.startswith(lead) else text.copy()
    var unreadable = Error(
        String("PLAN_DOOR_REFUSAL_UNREADABLE: not PLAN_ENDPOINT_<NAME>(<code>): ") + text
    )
    if not s.startswith("PLAN_ENDPOINT_"):
        raise unreadable
    var open = s.find("(").or_else(-1)
    var close = s.find("): ").or_else(-1)
    if open < 0 or close < open:
        raise unreadable
    var name = String(s[byte=:open])
    var code: Int
    try:
        code = _digits_value(String(s[byte = open + 1 : close]))
    except:
        raise unreadable
    var nb = name.as_bytes()
    for i in range(len(nb)):
        var c = nb[i]
        if not ((c >= 65 and c <= 90) or (c >= 48 and c <= 57) or c == 95):
            raise unreadable
    return EndpointRefusal(name^, code, String(s[byte = close + 3 :]))


def _door_symbols() -> List[String]:
    return [
        "komira_abi_version",
        "komira_ctx_new",
        "komira_ctx_free",
        "komira_last_error",
        "komira_plan_stream",
        "komira_plan_bytes",
    ]


struct PlanDoor(Movable):
    """One session on a plan-door library: the handshake done, a context
    open. Not Copyable: it owns the context, which its destructor frees."""

    var _s: DoorSession
    var path: String
    var abi_version: Int32

    def __init__(out self, var session: DoorSession, var path: String, abi_version: Int32):
        self._s = session^
        self.path = path^
        self.abi_version = abi_version

    @staticmethod
    def open(path: String, expected_abi: Int32 = PLAN_DOOR_ABI_VERSION) raises -> PlanDoor:
        """dlopen `path`, check its ABI version against `expected_abi`, check
        the six door symbols, open a context. Raises PLAN_DOOR_OPEN_FAILED,
        PLAN_DOOR_ABI_MISMATCH, PLAN_DOOR_MISSING_SYMBOL or
        PLAN_DOOR_CTX_NEW_FAILED. komira_abi_version is the first and, on a
        mismatch, the only symbol called."""
        var lib: DoorLibrary
        try:
            lib = DoorLibrary(path)
        except e:
            raise Error(String("PLAN_DOOR_OPEN_FAILED: ") + path + ": " + String(e))
        if not lib.has_symbol("komira_abi_version"):
            raise Error(
                String("PLAN_DOOR_MISSING_SYMBOL: ") + path + " has no komira_abi_version"
            )
        var version = lib.abi_version()
        if version != expected_abi:
            raise Error(
                String("PLAN_DOOR_ABI_MISMATCH: ") + path + " reports door ABI "
                + String(Int(version)) + ", the harness speaks "
                + String(Int(expected_abi))
            )
        var missing = lib.first_missing(_door_symbols())
        if missing:
            raise Error(
                String("PLAN_DOOR_MISSING_SYMBOL: ") + path + " has no " + missing.value()
            )
        var session: DoorSession
        try:
            session = DoorSession(lib)
        except e:
            raise Error(String("PLAN_DOOR_CTX_NEW_FAILED: ") + path + ": " + String(e))
        return PlanDoor(session^, path.copy(), version)

    def last_error(self) -> String:
        """The library's last error text for this session ("" when none)."""
        return self._s.last_error_text()

    def instrument[symbol: StaticString](self) raises -> Int64:
        """Call `int64_t <symbol>(void *ctx)`: a counter a test library
        exports beside the door symbols (a stub's release count, say). A
        library without the symbol is PLAN_DOOR_MISSING_SYMBOL, not a crash."""
        if not self._s.has_symbol(String(symbol)):
            raise Error(String("PLAN_DOOR_MISSING_SYMBOL: ") + self.path + " has no " + String(symbol))
        return self._s.counter[symbol]()

    def has_symbol(self, name: String) -> Bool:
        return self._s.has_symbol(name)

    def _refused(self) -> Error:
        return Error(String("PLAN_DOOR_REFUSED: ") + self.last_error())

    def plan_stream(mut self, plan: List[UInt8]) raises -> Table:
        """Door A: execute `plan`, drain the Arrow C stream it returns into a
        Table (every buffer copied), the stream released exactly once.
        Raises PLAN_DOOR_EMPTY_PLAN for an empty plan, before any call."""
        var answer = self._s.plan_stream(plan)
        if answer.status == DOOR_ERR_ENGINE:
            raise self._refused()
        if answer.status != DOOR_OK:
            raise bad_return("komira_plan_stream", answer.status, "for a non-NULL plan and out_stream")
        return answer.table.take()

    def plan_ipc_bytes(mut self, plan: List[UInt8]) raises -> List[UInt8]:
        """Door B: execute `plan` through the probe-then-fill protocol and
        return the Arrow IPC stream bytes it fills. Raises
        PLAN_DOOR_EMPTY_PLAN for an empty plan, before any call."""
        var probe = self._s.plan_bytes(plan, None)
        var rc = probe.status
        var reported = probe.out_len
        if rc == DOOR_ERR_ENGINE:
            if reported != UNWRITTEN:
                raise Error(
                    "PLAN_DOOR_OUT_TOUCHED_ON_REFUSAL: komira_plan_bytes refused the probe"
                    " and wrote out_len = " + String(reported)
                )
            raise self._refused()
        if rc != DOOR_ERR_BUFFER_TOO_SMALL:
            raise bad_return("komira_plan_bytes", rc, String(PROBE_STEP))
        if reported == UNWRITTEN or reported > UInt64(_MAX_RESULT):
            raise Error(
                "PLAN_DOOR_LENGTH_MISMATCH: the probe reported out_len = " + String(reported)
            )
        var need = Int(reported)
        var fill = self._s.plan_bytes(plan, need)
        var rc2 = fill.status
        var filled = fill.out_len
        if fill.overran:
            raise Error(
                String("PLAN_DOOR_OVERRUN: komira_plan_bytes wrote past cap = ") + String(need)
            )
        if rc2 == DOOR_ERR_ENGINE:
            if filled != UNWRITTEN:
                raise Error(
                    "PLAN_DOOR_OUT_TOUCHED_ON_REFUSAL: komira_plan_bytes refused the fill"
                    " and wrote out_len = " + String(filled)
                )
            raise self._refused()
        if rc2 != DOOR_OK:
            raise bad_return("komira_plan_bytes", rc2, String(FILL_STEP))
        if filled != UInt64(need):
            raise Error(
                String("PLAN_DOOR_LENGTH_MISMATCH: the probe reported ") + String(need)
                + " bytes, the fill reported " + String(filled)
            )
        return fill.bytes.copy()

    def plan_bytes(mut self, plan: List[UInt8]) raises -> Table:
        """Door B, decoded: the Table its Arrow IPC stream holds."""
        return decode_ipc_stream(self.plan_ipc_bytes(plan))
