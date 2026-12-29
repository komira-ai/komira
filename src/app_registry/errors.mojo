# =============================================================================
# app_registry/errors.mojo -- `RegistryError` and the codes a store raises.
# =============================================================================
#
# Every refusal of a store is a `RegistryError` whose `code` is one of the
# registry's error codes (docs/design/app_integration_framework.md,
# "Errors"), so the wire maps it to its status without reading the message:
#
#   app_not_found      404  no record has the (environment_id, name) key
#   version_not_found  404  the record has no such version
#   app_retired        409  an Update of a retired app
#   name_retired       409  a Register of a retired name
#   name_taken         409  a Register of an active name with another record
#   version_conflict   409  an Update whose base_version is older and whose
#                           record differs; `current_version` is set
#   immutable_field    400  an Update that changes organization_id
#   invalid_value      400  a base_version under 1 or above the current one,
#                           or what `app_record.check_record` refuses (with
#                           that check's own code and pointer)
#   invalid_param      400  a page limit outside 1 to 200, a version under 1
#   invalid_cursor     400  a version cursor under 0
#   internal           500  an app id that another app already has
#   unavailable        503  the store could not be read or written, or
#                           another writer kept moving the record
#
# `field` is the RFC 6901 JSON Pointer of the request member at fault and
# `param` the query parameter at fault; each is empty when there is none. The
# message never repeats a submitted value.
# =============================================================================

from app_record import RecordError

comptime APP_NOT_FOUND: StaticString = "app_not_found"
comptime APP_RETIRED: StaticString = "app_retired"
comptime IMMUTABLE_FIELD: StaticString = "immutable_field"
comptime INTERNAL: StaticString = "internal"
comptime INVALID_CURSOR: StaticString = "invalid_cursor"
comptime INVALID_PARAM: StaticString = "invalid_param"
comptime INVALID_VALUE: StaticString = "invalid_value"
comptime NAME_RETIRED: StaticString = "name_retired"
comptime NAME_TAKEN: StaticString = "name_taken"
comptime UNAVAILABLE: StaticString = "unavailable"
comptime VERSION_CONFLICT: StaticString = "version_conflict"
comptime VERSION_NOT_FOUND: StaticString = "version_not_found"


struct RegistryError(Copyable, Movable, Writable):
    """Why a store refused a call: the error `code`, the JSON Pointer `field`
    and the query `param` at fault (each empty when there is none),
    `current_version` with `version_conflict` only, and a `message` for a
    person. It writes `<code>: <message>`."""

    var code: String
    var field: String
    var param: String
    var current_version: Optional[Int64]
    var message: String

    def __init__(
        out self,
        code: StaticString,
        var message: String,
        *,
        var field: String = String(""),
        var param: String = String(""),
        current_version: Optional[Int64] = None,
    ):
        self.code = String(code)
        self.field = field^
        self.param = param^
        self.current_version = current_version
        self.message = message^

    @staticmethod
    def from_record(e: RecordError, prefix: StaticString) -> RegistryError:
        """The refusal `app_record` raised, with its pointer under `prefix`
        (`/record` for an Update body, empty for a Register body)."""
        var out = RegistryError(StaticString("invalid_value"), e.message.copy(), field=String(prefix) + e.field)
        out.code = e.code.copy()
        return out^

    @staticmethod
    def store_failed(cause: String) -> RegistryError:
        """The store could not be read or written; `cause` is the backend's
        text, which holds no submitted value."""
        return RegistryError(UNAVAILABLE, String("the registry's store failed: ") + cause)

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.code, ": ", self.message)
