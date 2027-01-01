# =============================================================================
# komira_so_session/so_session.mojo -- a session on libkomira with its
# bindings and credentials, for tests.
# =============================================================================
#
# `SoSession` is a `SoDoor` (its plans, run handles and path calls, `door`)
# and the rest of libkomira's calls on the same context: the CSV binding of a
# file, a plan rendered as text, credentials added, set and sealed, a source
# bound by name and its bytes read back, and the UDF runtime set. Everything
# takes
# and returns values; the C calls are komira_plan_harness/door_ffi.mojo's.
#
# Every call is looked up when it is made: a library without it is
# SO_DOOR_MISSING_CALL there. A call libkomira refuses raises SO_DOOR_REFUSED
# with the refusal (status, step, code and message, `SoRefusal`); each
# `*_refusal` method gives those fields instead, and is SO_DOOR_ANSWERED when
# the call succeeded. The refusal is read from the context right after the
# call, before any other call on it.
# =============================================================================

from komira_plan_harness.door_ffi import (
    DOOR_OK,
    PathAnswer,
    credential_add,
    credential_seal,
    credential_set,
    csv_binding,
    csv_binding_with_skip,
    plan_render,
    source_call,
    udf_runtime_set,
)
from komira_so_door import SoDoor, SoRefusal


comptime KOMIRA_BIND_SESSION: Int32 = 1
"""The one scope libkomira binds a credential or a source in (komira.tsv)."""

comptime COMMA = UInt8(ord(","))
"""The separator `csv_binding` takes when none is given."""


def _flag(value: Bool) -> Int32:
    return Int32(1) if value else Int32(0)


def _utf8(value: String) -> List[UInt8]:
    var out = List[UInt8](capacity=value.byte_length())
    out.extend(value.as_bytes())
    return out^


struct SoSession(Movable):
    """One session on libkomira. Not Copyable: it owns the context, which is
    freed with it."""

    var door: SoDoor
    """The plans, run handles and path calls of the same context."""

    def __init__(out self, var door: SoDoor):
        self.door = door^

    @staticmethod
    def open(*, workers: Int = 0, memory_budget_bytes: Int = 0) raises -> SoSession:
        """A session on the libkomira the build made (`SoDoor.open`)."""
        return SoSession(SoDoor.open(workers=workers, memory_budget_bytes=memory_budget_bytes))

    def _need(self, symbol: String) raises:
        if not self.door._s.has_symbol(symbol):
            raise Error(String("SO_DOOR_MISSING_CALL: ") + self.door.path + " has no " + symbol)

    def _ok(self, rc: Int32) raises:
        """Raises SO_DOOR_REFUSED with the refusal unless `rc` is DOOR_OK."""
        if rc != DOOR_OK:
            raise Error(String("SO_DOOR_REFUSED: ") + String(self.door._last_refusal(rc)))

    def _refused(self, rc: Int32, what: String) raises -> SoRefusal:
        """The refusal of a call that answered `rc`; SO_DOOR_ANSWERED when it
        succeeded."""
        if rc == DOOR_OK:
            raise Error(String("SO_DOOR_ANSWERED: ") + what + " was expected to be refused and succeeded")
        return self.door._last_refusal(rc)

    # --- the last error -------------------------------------------------------

    def last_error(self) raises -> SoRefusal:
        """The context's last error as it stands (status 0): its step, code
        and message; all empty (step 0) when the last call succeeded."""
        return self.door._last_refusal(DOOR_OK)

    # --- bindings and text ----------------------------------------------------

    def _bytes(self, var answer: PathAnswer) raises -> List[UInt8]:
        self._ok(answer.status)
        return answer.bytes.copy()

    def _bytes_refused(self, var answer: PathAnswer, what: String) raises -> SoRefusal:
        if answer.status == DOOR_OK:
            raise Error(
                String("SO_DOOR_ANSWERED: ") + what + " was expected to be refused and answered "
                + String(len(answer.bytes)) + " byte(s)"
            )
        return self.door._last_refusal(answer.status)

    def _csv_binding(mut self, path: String, separator: UInt8, has_header: Bool, all_varchar: Bool) raises -> PathAnswer:
        self._need("komira_csv_binding")
        return csv_binding(self.door._s, path, separator, _flag(has_header), _flag(all_varchar))

    def csv_binding(
        mut self, path: String, separator: UInt8 = COMMA, has_header: Bool = True, all_varchar: Bool = False
    ) raises -> List[UInt8]:
        """komira_csv_binding: the `WireScanBinding` bytes of the CSV file or
        files `path` names."""
        return self._bytes(self._csv_binding(path, separator, has_header, all_varchar))

    def csv_binding_refusal(
        mut self, path: String, separator: UInt8 = COMMA, has_header: Bool = True, all_varchar: Bool = False
    ) raises -> SoRefusal:
        return self._bytes_refused(
            self._csv_binding(path, separator, has_header, all_varchar), String("csv_binding ") + path
        )

    def _csv_binding_with_skip(
        mut self, path: String, skip: Int, separator: UInt8, has_header: Bool, all_varchar: Bool
    ) raises -> PathAnswer:
        self._need("komira_csv_binding_with_skip")
        return csv_binding_with_skip(self.door._s, path, separator, _flag(has_header), _flag(all_varchar), Int64(skip))

    def csv_binding_with_skip(
        mut self,
        path: String,
        skip: Int,
        separator: UInt8 = COMMA,
        has_header: Bool = True,
        all_varchar: Bool = False,
    ) raises -> List[UInt8]:
        """komira_csv_binding_with_skip: `csv_binding` of a file whose first
        `skip` lines are skipped before the header."""
        return self._bytes(self._csv_binding_with_skip(path, skip, separator, has_header, all_varchar))

    def _path[symbol: StaticString](mut self, path: String) raises -> PathAnswer:
        self._need(String(symbol))
        return self.door._s.path_bytes[symbol](path)

    def json_binding(mut self, path: String) raises -> List[UInt8]:
        """komira_json_binding: the `WireScanBinding` bytes of the JSON file
        or files `path` names."""
        return self._bytes(self._path["komira_json_binding"](path))

    def json_binding_refusal(mut self, path: String) raises -> SoRefusal:
        return self._bytes_refused(self._path["komira_json_binding"](path), String("json_binding ") + path)

    def parquet_schema_refusal(mut self, path: String) raises -> SoRefusal:
        """Why libkomira refuses `path` as a Parquet file (komira_parquet_schema)."""
        return self._bytes_refused(self._path["komira_parquet_schema"](path), String("parquet_schema ") + path)

    def _plan_render(mut self, plan: List[UInt8]) raises -> PathAnswer:
        self._need("komira_plan_render")
        return plan_render(self.door._s, plan)

    def plan_render(mut self, plan: List[UInt8]) raises -> String:
        """komira_plan_render: the text of the plan `plan`."""
        return String(from_utf8_lossy=Span(self._bytes(self._plan_render(plan))))

    def plan_render_refusal(mut self, plan: List[UInt8]) raises -> SoRefusal:
        return self._bytes_refused(self._plan_render(plan), String("plan_render"))

    # --- credentials ----------------------------------------------------------

    def _credential_add(mut self, kind: Int32, name: String) raises -> Tuple[Int32, Int32]:
        self._need("komira_credential_add")
        return credential_add(self.door._s, kind, name)

    def credential_add(mut self, kind: Int32, name: String) raises -> Int32:
        """komira_credential_add: the id of a credential of `kind`
        (`KOMIRA_CRED_*`) named `name`."""
        var answer = self._credential_add(kind, name)
        self._ok(answer[0])
        return answer[1]

    def _credential_set(mut self, id: Int32, field: Int32, value: String) raises -> Int32:
        self._need("komira_credential_set")
        return credential_set(self.door._s, id, field, _utf8(value))

    def credential_set(mut self, id: Int32, field: Int32, value: String) raises:
        """komira_credential_set: field `field` (`KOMIRA_FIELD_*`) of
        credential `id` set to the bytes of `value`."""
        self._ok(self._credential_set(id, field, value))

    def _credential_seal(mut self, id: Int32, scope: Int32) raises -> Int32:
        self._need("komira_credential_seal")
        return credential_seal(self.door._s, id, scope)

    def credential_seal(mut self, id: Int32, scope: Int32 = KOMIRA_BIND_SESSION) raises:
        """komira_credential_seal: credential `id` sealed in `scope`."""
        self._ok(self._credential_seal(id, scope))

    # --- sources --------------------------------------------------------------

    def _source[symbol: StaticString](mut self, name: String, source: List[UInt8], scope: Int32) raises -> Int32:
        self._need(String(symbol))
        return source_call[symbol](self.door._s, name, source, scope)

    def bind_source(mut self, name: String, source: List[UInt8], scope: Int32 = KOMIRA_BIND_SESSION) raises:
        """komira_bind_source: the source `name` bound to the `WireBoundSource`
        bytes `source`."""
        self._ok(self._source["komira_bind_source"](name, source, scope))

    def bind_source_refusal(
        mut self, name: String, source: List[UInt8], scope: Int32 = KOMIRA_BIND_SESSION
    ) raises -> SoRefusal:
        return self._refused(
            self._source["komira_bind_source"](name, source, scope), String("bind_source ") + name
        )

    def bound_source(mut self, name: String) raises -> List[UInt8]:
        """komira_bound_source: the `WireParquetSource` bytes of the source the
        session binds as `name`."""
        return self._bytes(self._path["komira_bound_source"](name))

    def bound_source_refusal(mut self, name: String) raises -> SoRefusal:
        return self._bytes_refused(self._path["komira_bound_source"](name), String("bound_source ") + name)

    # --- UDFs -----------------------------------------------------------------

    def _udf_runtime_set(mut self, library: String, code_root: String, deadline_ms: Int, options: String) raises -> Int32:
        self._need("komira_udf_runtime_set")
        return udf_runtime_set(self.door._s, library, code_root, Int64(deadline_ms), _utf8(options))

    def udf_runtime_set(mut self, library: String, code_root: String, deadline_ms: Int, options: String) raises:
        """komira_udf_runtime_set: the UDF runtime at `library`, opened now
        with `code_root`, a call deadline and its options text."""
        self._ok(self._udf_runtime_set(library, code_root, deadline_ms, options))

    def udf_runtime_set_refusal(
        mut self, library: String, code_root: String, deadline_ms: Int, options: String
    ) raises -> SoRefusal:
        return self._refused(
            self._udf_runtime_set(library, code_root, deadline_ms, options), String("udf_runtime_set ") + library
        )
