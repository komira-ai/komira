# =============================================================================
# app_record/schema.mojo -- the record's JSON schema, checked in the
#   registry's order, giving an `AppRecord`.
# =============================================================================
#
# The schema is docs/design/app_integration_framework.md, "The JSON schema",
# and its failures map to codes as "Errors from the schema" says:
# `additionalProperties` to `unknown_field` at the unknown member, `required`
# to `missing_field` at the absent member, `uniqueItems` to `duplicate_entry`
# at the second of two equal items, and every other keyword (`type`, `enum`,
# `const`, `pattern`, `minLength`, `maxLength`, `maxItems`, and `oneOf` of
# `owner`) to `invalid_value` at the member.
#
# The order is step 8 of "Validation order": object by object from the root;
# in each object first its unknown members (in body order), then its missing
# required members (in the order of its table), then each present member in
# the order of its table, an object member or array item checked fully before
# the next. Within one array member: its type, `maxItems`, each item, then
# `uniqueItems`.
# =============================================================================

from json import JSON_ARRAY, JSON_BOOL, JSON_OBJECT, JSON_STRING, JsonValue

from app_record.errors import (
    DUPLICATE_ENTRY,
    INVALID_VALUE,
    MISSING_FIELD,
    RecordError,
    UNKNOWN_FIELD,
    pointer_append,
    pointer_index,
)
from app_record.record import (
    AppRecord,
    Auth,
    CredentialKey,
    NotificationKind,
    Owner,
    RECORD_MAX_CREDENTIAL_KEYS,
    RECORD_MAX_NOTIFICATION_KINDS,
    RECORD_MAX_SETTINGS,
    SEVERITY_CRITICAL,
    SEVERITY_ERROR,
    SEVERITY_INFO,
    SEVERITY_WARNING,
    SETTING_BOOLEAN,
    SETTING_DURATION,
    SETTING_INTEGER,
    SETTING_SECRET_REF,
    SETTING_STRING,
    SETTING_URL,
    SettingDeclaration,
)
from app_record.text import (
    code_point_count,
    is_https_url,
    is_joined_name,
    is_key_coordinate,
    is_uuid,
)


def _index(obj: JsonValue, name: String) -> Int:
    for i in range(len(obj.obj_keys)):
        if obj.obj_keys[i] == name:
            return i
    return -1


def _check_members(
    obj: JsonValue,
    ptr: String,
    table: List[String],
    required: List[String],
) raises RecordError:
    # Unknown members in body order, then missing ones in table order.
    for i in range(len(obj.obj_keys)):
        var known = False
        for j in range(len(table)):
            if obj.obj_keys[i] == table[j]:
                known = True
                break
        if not known:
            raise RecordError(
                UNKNOWN_FIELD,
                pointer_append(ptr, obj.obj_keys[i]),
                "the record defines no such member here",
            )
    for j in range(len(required)):
        if _index(obj, required[j]) < 0:
            raise RecordError(
                MISSING_FIELD,
                pointer_append(ptr, required[j]),
                "a required member is absent",
            )


def _invalid(ptr: String, why: String) -> RecordError:
    return RecordError(INVALID_VALUE, ptr, why)


def _object(v: JsonValue, ptr: String) raises RecordError:
    if v.kind != JSON_OBJECT:
        raise _invalid(ptr, "the member must be an object")


def _string(
    v: JsonValue, ptr: String, min_len: Int, max_len: Int
) raises RecordError -> String:
    # A string of `min_len` to `max_len` code points.
    if v.kind != JSON_STRING:
        raise _invalid(ptr, "the member must be a string")
    var n = code_point_count(v.text)
    if n < min_len or n > max_len:
        raise _invalid(
            ptr,
            String("the member must be ")
            + String(min_len)
            + " to "
            + String(max_len)
            + " characters long",
        )
    return v.text.copy()


def _joined_name(
    v: JsonValue, ptr: String, min_len: Int, max_len: Int, separator: Int
) raises RecordError -> String:
    var s = _string(v, ptr, min_len, max_len)
    if not is_joined_name(s, separator):
        raise _invalid(
            ptr,
            String("the name must be lowercase ASCII letters and digits, single `")
            + chr(separator)
            + "` between them, starting with a letter",
        )
    return s^


def _uuid(v: JsonValue, ptr: String) raises RecordError -> String:
    if v.kind != JSON_STRING or not is_uuid(v.text):
        raise _invalid(ptr, "the member must be a hyphenated lowercase UUID")
    return v.text.copy()


def _https_url(v: JsonValue, ptr: String) raises RecordError -> String:
    if v.kind != JSON_STRING or not is_https_url(v.text):
        raise _invalid(
            ptr,
            "the member must be an https URL with a DNS host, at most 2048 characters",
        )
    return v.text.copy()


def _one_of(
    v: JsonValue, ptr: String, var values: List[String], what: String
) raises RecordError -> String:
    if v.kind == JSON_STRING:
        for i in range(len(values)):
            if v.text == values[i]:
                return v.text.copy()
    raise _invalid(ptr, String("the member must be ") + what)


def _owner(v: JsonValue, ptr: String) raises RecordError -> Owner:
    # `oneOf` of `{"person": UUID}` and `{"team": UUID}`: anything else is
    # `invalid_value` at `/owner`, whatever is wrong inside it.
    var why = String("the owner must be exactly one of {\"person\": UUID} or {\"team\": UUID}")
    if v.kind != JSON_OBJECT or len(v.obj_keys) != 1:
        raise _invalid(ptr, why)
    ref key = v.obj_keys[0]
    ref id = v.children[0]
    if (key != "person" and key != "team") or id.kind != JSON_STRING or not is_uuid(id.text):
        raise _invalid(ptr, why)
    if key == "team":
        return Owner.team(id.text.copy())
    return Owner.person(id.text.copy())


def _array(v: JsonValue, ptr: String, max_items: Int) raises RecordError:
    if v.kind != JSON_ARRAY:
        raise _invalid(ptr, "the member must be an array")
    if len(v.children) > max_items:
        raise _invalid(
            ptr, String("the array holds at most ") + String(max_items) + " items"
        )


def _key(v: JsonValue, ptr: String) raises RecordError -> CredentialKey:
    _object(v, ptr)
    var table = List[String]()
    table.append(String("kty"))
    table.append(String("crv"))
    table.append(String("x"))
    table.append(String("y"))
    _check_members(v, ptr, table, table)
    ref kty = v.children[_index(v, "kty")]
    if kty.kind != JSON_STRING or kty.text != "EC":
        raise _invalid(pointer_append(ptr, "kty"), "the key type must be \"EC\"")
    ref crv = v.children[_index(v, "crv")]
    if crv.kind != JSON_STRING or crv.text != "P-256":
        raise _invalid(pointer_append(ptr, "crv"), "the curve must be \"P-256\"")
    var coords = List[String]()
    var coord_names = List[String]()
    coord_names.append(String("x"))
    coord_names.append(String("y"))
    for k in range(len(coord_names)):
        ref name = coord_names[k]
        ref c = v.children[_index(v, name)]
        if c.kind != JSON_STRING or not is_key_coordinate(c.text):
            raise _invalid(
                pointer_append(ptr, name),
                "a coordinate must be 43 base64url characters",
            )
        coords.append(c.text.copy())
    return CredentialKey(x=coords[0].copy(), y=coords[1].copy())


def _auth(v: JsonValue, ptr: String) raises RecordError -> Auth:
    _object(v, ptr)
    var table = List[String]()
    table.append(String("credential_keys"))
    _check_members(v, ptr, table, table)
    var keys_ptr = pointer_append(ptr, "credential_keys")
    ref arr = v.children[_index(v, "credential_keys")]
    _array(arr, keys_ptr, RECORD_MAX_CREDENTIAL_KEYS)
    var keys = List[CredentialKey]()
    for i in range(len(arr.children)):
        keys.append(_key(arr.children[i], pointer_index(keys_ptr, i)))
    for j in range(len(keys)):
        for i in range(j):
            if keys[i] == keys[j]:
                raise RecordError(
                    DUPLICATE_ENTRY,
                    pointer_index(keys_ptr, j),
                    "the same credential key is listed twice",
                )
    return Auth(credential_keys=keys^)


def _severities() -> List[String]:
    var out = List[String]()
    out.append(String(SEVERITY_INFO))
    out.append(String(SEVERITY_WARNING))
    out.append(String(SEVERITY_ERROR))
    out.append(String(SEVERITY_CRITICAL))
    return out^


def _setting_types() -> List[String]:
    var out = List[String]()
    out.append(String(SETTING_STRING))
    out.append(String(SETTING_INTEGER))
    out.append(String(SETTING_BOOLEAN))
    out.append(String(SETTING_DURATION))
    out.append(String(SETTING_URL))
    out.append(String(SETTING_SECRET_REF))
    return out^


def _kind(v: JsonValue, ptr: String) raises RecordError -> NotificationKind:
    _object(v, ptr)
    var table = List[String]()
    table.append(String("name"))
    table.append(String("default_severity"))
    table.append(String("description"))
    _check_members(v, ptr, table, table)
    var name = _joined_name(
        v.children[_index(v, "name")], pointer_append(ptr, "name"), 1, 63, ord("_")
    )
    var severity = _one_of(
        v.children[_index(v, "default_severity")],
        pointer_append(ptr, "default_severity"),
        _severities(),
        "one of info, warning, error, critical",
    )
    var description = _string(
        v.children[_index(v, "description")], pointer_append(ptr, "description"), 1, 200
    )
    return NotificationKind(
        name=name^, default_severity=severity^, description=description^
    )


def _setting(v: JsonValue, ptr: String) raises RecordError -> SettingDeclaration:
    _object(v, ptr)
    var table = List[String]()
    table.append(String("name"))
    table.append(String("type"))
    table.append(String("required"))
    table.append(String("description"))
    _check_members(v, ptr, table, table)
    var name = _joined_name(
        v.children[_index(v, "name")], pointer_append(ptr, "name"), 1, 64, ord("_")
    )
    var type = _one_of(
        v.children[_index(v, "type")],
        pointer_append(ptr, "type"),
        _setting_types(),
        "one of string, integer, boolean, duration, url, secret_ref",
    )
    ref required = v.children[_index(v, "required")]
    if required.kind != JSON_BOOL:
        raise _invalid(pointer_append(ptr, "required"), "the member must be true or false")
    var description = _string(
        v.children[_index(v, "description")], pointer_append(ptr, "description"), 1, 200
    )
    return SettingDeclaration(
        name=name^, type=type^, required=required.bool_val, description=description^
    )


def decode_record(doc: JsonValue) raises RecordError -> AppRecord:
    """Check `doc`, the parsed body (an object), against the record's schema
    in the order of the file header, and give the record it holds."""
    var table = List[String]()
    table.append(String("name"))
    table.append(String("environment_id"))
    table.append(String("organization_id"))
    table.append(String("display_name"))
    table.append(String("description"))
    table.append(String("url"))
    table.append(String("owner"))
    table.append(String("auth"))
    table.append(String("notification_kinds"))
    table.append(String("health_url"))
    table.append(String("status_url"))
    table.append(String("settings"))
    var required = List[String]()
    for i in range(len(table)):
        if table[i] != "auth" and table[i] != "status_url":
            required.append(table[i].copy())
    var root = String("")
    _check_members(doc, root, table, required)

    var name = _joined_name(
        doc.children[_index(doc, "name")], "/name", 2, 40, ord("-")
    )
    var environment_id = _joined_name(
        doc.children[_index(doc, "environment_id")], "/environment_id", 2, 32, ord("-")
    )
    var organization_id = _uuid(doc.children[_index(doc, "organization_id")], "/organization_id")
    var display_name = _string(doc.children[_index(doc, "display_name")], "/display_name", 1, 64)
    var description = _string(doc.children[_index(doc, "description")], "/description", 0, 500)
    var url = _https_url(doc.children[_index(doc, "url")], "/url")
    var owner = _owner(doc.children[_index(doc, "owner")], "/owner")
    var auth = Optional[Auth]()
    var auth_at = _index(doc, "auth")
    if auth_at >= 0:
        auth = Optional[Auth](_auth(doc.children[auth_at], "/auth"))
    ref kinds_json = doc.children[_index(doc, "notification_kinds")]
    _array(kinds_json, "/notification_kinds", RECORD_MAX_NOTIFICATION_KINDS)
    var kinds = List[NotificationKind]()
    for i in range(len(kinds_json.children)):
        kinds.append(_kind(kinds_json.children[i], pointer_index("/notification_kinds", i)))
    var health_url = _https_url(doc.children[_index(doc, "health_url")], "/health_url")
    var status_url = Optional[String]()
    var status_at = _index(doc, "status_url")
    if status_at >= 0:
        status_url = Optional[String](_https_url(doc.children[status_at], "/status_url"))
    ref settings_json = doc.children[_index(doc, "settings")]
    _array(settings_json, "/settings", RECORD_MAX_SETTINGS)
    var settings = List[SettingDeclaration]()
    for i in range(len(settings_json.children)):
        settings.append(_setting(settings_json.children[i], pointer_index("/settings", i)))
    return AppRecord(
        name=name^,
        environment_id=environment_id^,
        organization_id=organization_id^,
        display_name=display_name^,
        description=description^,
        url=url^,
        owner=owner^,
        auth=auth^,
        notification_kinds=kinds^,
        health_url=health_url^,
        status_url=status_url^,
        settings=settings^,
    )
