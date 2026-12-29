# =============================================================================
# app_record/scan.mojo -- the checks that run over the whole parsed body before
#   the schema: duplicate keys, the secret checks and the cloud check.
# =============================================================================
#
# Each check is one pass over the body in document order, and the passes run
# in this order (docs/design/app_integration_framework.md, "Validation
# order", steps 6 and 7):
#
#   1. `duplicate_key`: an object names a member twice; `field` is the second.
#   2. `secret_field_refused`: a member with a secret-looking name that the
#      schema does not define for the object it is in (app_record/words.mojo),
#      or a member `d` (a private key) in an item of `/auth/credential_keys`.
#   3. `setting_value_refused`: a member `value`, `values`, `default` or
#      `example` in an item of `/settings`.
#   4. `secret_value_refused`: a string value, at any depth, that looks like a
#      credential (`looks_like_credential`, app_record/text.mojo).
#   5. `cloud_field_refused`: a member whose name is cloud-looking, at any
#      depth, or an app, kind or setting `name` whose value is.
#
# Which members the schema defines depends on where an object is: the root,
# `/owner`, `/auth`, an item of `/auth/credential_keys`, of
# `/notification_kinds` or of `/settings`. An object anywhere else (inside an
# unknown member, say) defines none, so every secret-looking name in it is
# refused.
# =============================================================================

from std.collections import Set

from json import JSON_ARRAY, JSON_OBJECT, JSON_STRING, JsonValue

from app_record.errors import (
    CLOUD_FIELD_REFUSED,
    DUPLICATE_KEY,
    RecordError,
    SECRET_FIELD_REFUSED,
    SECRET_VALUE_REFUSED,
    SETTING_VALUE_REFUSED,
    pointer_append,
    pointer_index,
)
from app_record.text import looks_like_credential
from app_record.words import is_cloud_looking, is_secret_looking

# Where a value sits in the record's schema.
comptime _AT_NONE: Int = 0
comptime _AT_ROOT: Int = 1
comptime _AT_OWNER: Int = 2
comptime _AT_AUTH: Int = 3
comptime _AT_KEY: Int = 4
comptime _AT_KIND: Int = 5
comptime _AT_SETTING: Int = 6
comptime _AT_KEYS: Int = 7
comptime _AT_KINDS: Int = 8
comptime _AT_SETTINGS: Int = 9

# The passes.
comptime _PASS_DUPLICATE: Int = 1
comptime _PASS_SECRET_FIELD: Int = 2
comptime _PASS_SETTING_VALUE: Int = 3
comptime _PASS_SECRET_VALUE: Int = 4
comptime _PASS_CLOUD: Int = 5


def _defined(at: Int) -> List[String]:
    var out = List[String]()
    if at == _AT_ROOT:
        out.append(String("name"))
        out.append(String("environment_id"))
        out.append(String("organization_id"))
        out.append(String("display_name"))
        out.append(String("description"))
        out.append(String("url"))
        out.append(String("owner"))
        out.append(String("auth"))
        out.append(String("notification_kinds"))
        out.append(String("health_url"))
        out.append(String("status_url"))
        out.append(String("settings"))
    elif at == _AT_OWNER:
        out.append(String("person"))
        out.append(String("team"))
    elif at == _AT_AUTH:
        out.append(String("credential_keys"))
    elif at == _AT_KEY:
        out.append(String("kty"))
        out.append(String("crv"))
        out.append(String("x"))
        out.append(String("y"))
    elif at == _AT_KIND:
        out.append(String("name"))
        out.append(String("default_severity"))
        out.append(String("description"))
    elif at == _AT_SETTING:
        out.append(String("name"))
        out.append(String("type"))
        out.append(String("required"))
        out.append(String("description"))
    return out^


def _member_at(at: Int, name: String) -> Int:
    # Where the value of member `name` of an object at `at` sits.
    if at == _AT_ROOT:
        if name == "owner":
            return _AT_OWNER
        if name == "auth":
            return _AT_AUTH
        if name == "notification_kinds":
            return _AT_KINDS
        if name == "settings":
            return _AT_SETTINGS
    if at == _AT_AUTH and name == "credential_keys":
        return _AT_KEYS
    return _AT_NONE


def _item_at(at: Int) -> Int:
    # Where an item of an array at `at` sits.
    if at == _AT_KEYS:
        return _AT_KEY
    if at == _AT_KINDS:
        return _AT_KIND
    if at == _AT_SETTINGS:
        return _AT_SETTING
    return _AT_NONE


def _in(names: List[String], name: String) -> Bool:
    for i in range(len(names)):
        if names[i] == name:
            return True
    return False


def _is_setting_value(name: String) -> Bool:
    return name == "value" or name == "values" or name == "default" or name == "example"


def _names_a_name(at: Int, name: String) -> Bool:
    # The members whose string value is an app, kind or setting name.
    return name == "name" and (at == _AT_ROOT or at == _AT_KIND or at == _AT_SETTING)


def _check_member(
    pass_id: Int, at: Int, name: String, value: JsonValue, ptr: String
) raises RecordError:
    # One member's name (and, for the cloud pass, a name-valued string), in
    # one pass.
    if pass_id == _PASS_SECRET_FIELD:
        if at == _AT_KEY and name == "d":
            raise RecordError(
                SECRET_FIELD_REFUSED,
                ptr,
                "a credential key holds a private member; send the public key only",
            )
        if is_secret_looking(name) and not _in(_defined(at), name):
            raise RecordError(
                SECRET_FIELD_REFUSED,
                ptr,
                "the member's name looks like a secret, and the record defines no such member",
            )
    elif pass_id == _PASS_SETTING_VALUE:
        if at == _AT_SETTING and _is_setting_value(name):
            raise RecordError(
                SETTING_VALUE_REFUSED,
                ptr,
                "a setting declaration carries no value; pass values as flags when the app starts",
            )
    elif pass_id == _PASS_CLOUD:
        if is_cloud_looking(name):
            raise RecordError(
                CLOUD_FIELD_REFUSED,
                ptr,
                "the member's name names a cloud provider or a cloud account; a record says where an app is, not how it was deployed",
            )
        if _names_a_name(at, name) and value.kind == JSON_STRING and is_cloud_looking(value.text):
            raise RecordError(
                CLOUD_FIELD_REFUSED,
                ptr,
                "the name names a cloud provider or a cloud account; a record says where an app is, not how it was deployed",
            )


def _walk(pass_id: Int, v: JsonValue, at: Int, ptr: String) raises RecordError:
    if v.kind == JSON_STRING:
        if pass_id == _PASS_SECRET_VALUE and looks_like_credential(v.text):
            raise RecordError(
                SECRET_VALUE_REFUSED,
                ptr,
                "the member holds a value that looks like a credential; pass credentials as a secret_ref setting",
            )
        return
    if v.kind == JSON_ARRAY:
        for i in range(len(v.children)):
            _walk(pass_id, v.children[i], _item_at(at), pointer_index(ptr, i))
        return
    if v.kind != JSON_OBJECT:
        return
    var seen = Set[String]()
    for i in range(len(v.obj_keys)):
        ref name = v.obj_keys[i]
        var member_ptr = pointer_append(ptr, name)
        if pass_id == _PASS_DUPLICATE:
            if name in seen:
                raise RecordError(
                    DUPLICATE_KEY,
                    member_ptr,
                    "the object names this member twice",
                )
            seen.add(name)
        else:
            _check_member(pass_id, at, name, v.children[i], member_ptr)
        _walk(pass_id, v.children[i], _member_at(at, name), member_ptr)


def scan_body(doc: JsonValue) raises RecordError:
    """Run the five passes of the file header over `doc`, the parsed body (an
    object), and raise the first refusal."""
    _walk(_PASS_DUPLICATE, doc, _AT_ROOT, String(""))
    _walk(_PASS_SECRET_FIELD, doc, _AT_ROOT, String(""))
    _walk(_PASS_SETTING_VALUE, doc, _AT_ROOT, String(""))
    _walk(_PASS_SECRET_VALUE, doc, _AT_ROOT, String(""))
    _walk(_PASS_CLOUD, doc, _AT_ROOT, String(""))
