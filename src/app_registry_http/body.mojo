# =============================================================================
# app_registry_http/body.mojo -- the bodies the wire reads beyond a bare
#   record: Update's `{"base_version", "record"}`, Report health's
#   `{"state", "detail"}`, and the empty body of every other call.
# =============================================================================
#
# A Register body is a bare record, and `app_record.parse_record` checks it in
# the design's order (docs/design/app_integration_framework.md, "Validation
# order", steps 6 to 9). The bodies here are checked in the same order:
#
#   6. JSON: one UTF-8 JSON object (invalid_json), no key twice in any object
#      (duplicate_key, `field` the second);
#   7. one pass over the whole body in document order for each of
#      secret_field_refused, setting_value_refused, secret_value_refused and
#      cloud_field_refused;
#   8. the call's schema: first the unknown members of the root (in body
#      order), then its missing required members, then each present member;
#   9. the rules beyond the schema (Report health's Text rules).
#
# In an Update body the record is one member, `/record`. When it is an object,
# its own refusals are `parse_record`'s, with their pointer under `/record`
# (a record of another type is walked like any other member); a pass over the whole
# body meets the members before `record` first, then the record, then the
# members after it, so the first refusal of each pass is the one in document
# order. No member but `record` defines anything, so a secret-looking name
# anywhere else is secret_field_refused, and a body that takes no member
# refuses any member as unknown_field.
# =============================================================================

from std.collections import Set

from app_record import AppRecord, RecordError, parse_record
from app_record.nfc import NfcCheck
from app_record.text import code_point_count, code_points, is_control, is_white_space, looks_like_credential
from app_record.words import is_cloud_looking, is_secret_looking
from app_record.errors import pointer_append, pointer_index
from json import JSON_ARRAY, JSON_OBJECT, JSON_STRING, JsonValue, parse_json_bytes

from app_registry_http.wire_error import (
    INVALID_JSON,
    INVALID_VALUE,
    MISSING_FIELD,
    UNKNOWN_FIELD,
    WireError,
)

comptime DUPLICATE_KEY: StaticString = "duplicate_key"
comptime SECRET_FIELD_REFUSED: StaticString = "secret_field_refused"
comptime SECRET_VALUE_REFUSED: StaticString = "secret_value_refused"
comptime CLOUD_FIELD_REFUSED: StaticString = "cloud_field_refused"

# The passes of step 7, in order, after the duplicate pass of step 6. A body
# here can break setting_value_refused only inside its record, so that pass
# has no check of its own.
comptime _PASS_DUPLICATE: Int = 0
comptime _PASS_SECRET_FIELD: Int = 1
comptime _PASS_SETTING_VALUE: Int = 2
comptime _PASS_SECRET_VALUE: Int = 3
comptime _PASS_CLOUD: Int = 4

# Report health.
comptime HEALTH_UP: StaticString = "up"
comptime HEALTH_DEGRADED: StaticString = "degraded"
comptime HEALTH_DOWN: StaticString = "down"
comptime DETAIL_MAX_CODE_POINTS: Int = 500


def _pass_code(pass_id: Int) -> StaticString:
    if pass_id == _PASS_DUPLICATE:
        return DUPLICATE_KEY
    if pass_id == _PASS_SECRET_FIELD:
        return SECRET_FIELD_REFUSED
    if pass_id == _PASS_SETTING_VALUE:
        return "setting_value_refused"
    if pass_id == _PASS_SECRET_VALUE:
        return SECRET_VALUE_REFUSED
    return CLOUD_FIELD_REFUSED


def _member_refusal(pass_id: Int, name: String, ptr: String) -> Optional[WireError]:
    # One member's name in one pass, where the body defines no such member.
    if pass_id == _PASS_SECRET_FIELD and is_secret_looking(name):
        return Optional[WireError](
            WireError(
                SECRET_FIELD_REFUSED,
                String("the member's name looks like a secret, and the call defines no such member"),
                field=ptr.copy(),
            )
        )
    if pass_id == _PASS_CLOUD and is_cloud_looking(name):
        return Optional[WireError](
            WireError(
                CLOUD_FIELD_REFUSED,
                String("the member's name names a cloud provider or a cloud account"),
                field=ptr.copy(),
            )
        )
    return Optional[WireError]()


def _walk(pass_id: Int, v: JsonValue, ptr: String) raises WireError:
    """One pass over `v`, a value in which no member is defined."""
    if v.kind == JSON_STRING:
        if pass_id == _PASS_SECRET_VALUE and looks_like_credential(v.text):
            raise WireError(
                SECRET_VALUE_REFUSED,
                String("the member holds a value that looks like a credential"),
                field=ptr.copy(),
            )
        return
    if v.kind == JSON_ARRAY:
        for i in range(len(v.children)):
            _walk(pass_id, v.children[i], pointer_index(ptr, i))
        return
    if v.kind != JSON_OBJECT:
        return
    var seen = Set[String]()
    for i in range(len(v.obj_keys)):
        ref name = v.obj_keys[i]
        var member_ptr = pointer_append(ptr, name)
        if pass_id == _PASS_DUPLICATE:
            if name in seen:
                raise WireError(DUPLICATE_KEY, String("the object names this member twice"), field=member_ptr^)
            seen.add(name)
        else:
            var refusal = _member_refusal(pass_id, name, member_ptr)
            if refusal:
                raise refusal.take()
        _walk(pass_id, v.children[i], member_ptr)


def _is_defined(defined: List[String], name: String) -> Bool:
    for i in range(len(defined)):
        if defined[i] == name:
            return True
    return False


def _root_members(
    pass_id: Int, doc: JsonValue, defined: List[String], start: Int, end: Int, mut seen: Set[String]
) raises WireError:
    """One pass over the root's members `start` to `end` (not the record):
    a defined member's name passes, its value is walked."""
    for i in range(start, end):
        ref name = doc.obj_keys[i]
        var ptr = pointer_append(String(""), name)
        if pass_id == _PASS_DUPLICATE:
            if name in seen:
                raise WireError(DUPLICATE_KEY, String("the object names this member twice"), field=ptr^)
            seen.add(name)
        elif not _is_defined(defined, name):
            var refusal = _member_refusal(pass_id, name, ptr)
            if refusal:
                raise refusal.take()
        _walk(pass_id, doc.children[i], ptr)


def parse_body_object(body: List[UInt8]) raises WireError -> JsonValue:
    """`body` as one JSON object, or invalid_json."""
    try:
        var doc = parse_json_bytes(body)
        if doc.kind == JSON_OBJECT:
            return doc^
    except:
        pass
    raise WireError(INVALID_JSON, String("the body is not one UTF-8 JSON object"))


def scan_root(doc: JsonValue, defined: List[String], record_at: Int, record_error: Optional[RecordError]) raises WireError:
    """Steps 6 and 7 over `doc`: each pass over the root's members before the
    record (`record_at`, -1 when there is none), then the record's own
    refusal when it is of this pass, then the members after it."""
    var end = len(doc.obj_keys)
    var split = end if record_at < 0 else record_at
    for pass_id in range(_PASS_DUPLICATE, _PASS_CLOUD + 1):
        var seen = Set[String]()
        _root_members(pass_id, doc, defined, 0, split, seen)
        if record_at >= 0:
            if record_error and record_error.value().code == _pass_code(pass_id):
                raise WireError.from_record(record_error.value(), "/record")
            seen.add(doc.obj_keys[record_at])
            _root_members(pass_id, doc, defined, record_at + 1, end, seen)


def _first_unknown(doc: JsonValue, defined: List[String]) -> Int:
    for i in range(len(doc.obj_keys)):
        if not _is_defined(defined, doc.obj_keys[i]):
            return i
    return -1


def _index(doc: JsonValue, name: String) -> Int:
    for i in range(len(doc.obj_keys)):
        if doc.obj_keys[i] == name:
            return i
    return -1


def check_empty_body(body: List[UInt8]) raises WireError:
    """A call that takes no body: an empty body or `{}`. Any member is
    unknown_field, after steps 6 and 7."""
    if len(body) == 0:
        return
    var doc = parse_body_object(body)
    var none = List[String]()
    scan_root(doc, none, -1, Optional[RecordError]())
    if len(doc.obj_keys) > 0:
        raise WireError(
            UNKNOWN_FIELD,
            String("this call takes no body"),
            field=pointer_append(String(""), doc.obj_keys[0]),
        )


@fieldwise_init
struct UpdateBody(Movable):
    """A checked Update body."""

    var base_version: Int64
    var record: AppRecord


def _record_text(v: JsonValue) -> String:
    return v.serialize()


def parse_update_body(body: List[UInt8]) raises WireError -> UpdateBody:
    """An Update body, checked in the order of the module header: the
    record's own refusals carry their pointer under `/record`."""
    var doc = parse_body_object(body)
    var defined = List[String]()
    defined.append(String("base_version"))
    defined.append(String("record"))
    var record_at = _index(doc, String("record"))
    var record_error = Optional[RecordError]()
    var record = Optional[AppRecord]()
    if record_at >= 0 and doc.children[record_at].kind == JSON_OBJECT:
        try:
            record = Optional[AppRecord](parse_record(_record_text(doc.children[record_at])))
        except e:
            record_error = Optional[RecordError](e.copy())
        scan_root(doc, defined, record_at, record_error)
    else:
        # A record that is not an object is a value like any other: the
        # passes walk it before the schema refuses its type.
        scan_root(doc, defined, -1, record_error)
    # Step 8: unknown members, then missing ones in the order of the table,
    # then each present member in that order.
    var unknown = _first_unknown(doc, defined)
    if unknown >= 0:
        raise WireError(
            UNKNOWN_FIELD,
            String("the body has a member Update does not define"),
            field=pointer_append(String(""), doc.obj_keys[unknown]),
        )
    var base_at = _index(doc, String("base_version"))
    if base_at < 0:
        raise WireError(MISSING_FIELD, String("the body has no base_version"), field=String("/base_version"))
    if record_at < 0:
        raise WireError(MISSING_FIELD, String("the body has no record"), field=String("/record"))
    var base_version = Int64(0)
    ref base = doc.children[base_at]
    var integral = base.is_number() and base.is_integral_number()
    if integral:
        try:
            base_version = base.as_int64()
        except:
            integral = False
    if not integral or base_version < 1:
        raise WireError(
            INVALID_VALUE,
            String("base_version must be an integer of at least 1"),
            field=String("/base_version"),
        )
    if not record:
        if record_error:
            raise WireError.from_record(record_error.value(), "/record")
        raise WireError(INVALID_VALUE, String("record must be an object"), field=String("/record"))
    return UpdateBody(base_version=base_version, record=record.take())


@fieldwise_init
struct HealthBody(Copyable, Movable):
    """A checked Report health body: the state and the optional detail."""

    var state: String
    var detail: Optional[String]


def _detail_refusal(detail: String) -> Optional[String]:
    # The Text rules of a one-line member, and its length: None when it
    # passes, else why it does not.
    var n = code_point_count(detail)
    if n < 1 or n > DETAIL_MAX_CODE_POINTS:
        return Optional[String](String("detail must be 1 to 500 code points"))
    var cps = code_points(detail)
    for i in range(len(cps)):
        if is_control(cps[i]) or cps[i] == 0x2028 or cps[i] == 0x2029:
            return Optional[String](String("detail must be one line with no control character"))
    if is_white_space(cps[0]) or is_white_space(cps[len(cps) - 1]):
        return Optional[String](String("detail must not start or end with white space"))
    var nfc = NfcCheck()
    if not nfc.is_nfc(detail):
        return Optional[String](String("detail must be in Unicode Normalization Form C"))
    return Optional[String]()


def parse_health_body(body: List[UInt8]) raises WireError -> HealthBody:
    """A Report health body: `state` (`up`, `degraded` or `down`, required)
    and `detail` (one line of 1 to 500 code points, optional)."""
    var doc = parse_body_object(body)
    var defined = List[String]()
    defined.append(String("state"))
    defined.append(String("detail"))
    scan_root(doc, defined, -1, Optional[RecordError]())
    var unknown = _first_unknown(doc, defined)
    if unknown >= 0:
        raise WireError(
            UNKNOWN_FIELD,
            String("the body has a member Report health does not define"),
            field=pointer_append(String(""), doc.obj_keys[unknown]),
        )
    var state_at = _index(doc, String("state"))
    if state_at < 0:
        raise WireError(MISSING_FIELD, String("the body has no state"), field=String("/state"))
    ref state = doc.children[state_at]
    if state.kind != JSON_STRING or not (
        state.text == HEALTH_UP or state.text == HEALTH_DEGRADED or state.text == HEALTH_DOWN
    ):
        raise WireError(INVALID_VALUE, String("state must be up, degraded or down"), field=String("/state"))
    var detail = Optional[String]()
    var detail_at = _index(doc, String("detail"))
    if detail_at >= 0:
        ref d = doc.children[detail_at]
        if d.kind != JSON_STRING:
            raise WireError(INVALID_VALUE, String("detail must be a string"), field=String("/detail"))
        var why = _detail_refusal(d.text)
        if why:
            raise WireError(INVALID_VALUE, why.take(), field=String("/detail"))
        detail = Optional[String](d.text.copy())
    return HealthBody(state=state.text.copy(), detail=detail^)
