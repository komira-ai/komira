# =============================================================================
# app_record/errors.mojo -- the refusal codes and `RecordError`.
# =============================================================================
#
# Every refusal is a `RecordError`: the stable lowercase `code` of the
# registry's error table (docs/design/app_integration_framework.md, "Errors"),
# the RFC 6901 JSON Pointer `field` of the member at fault (empty for the whole
# document), and an English `message` for a person. The message names the
# pointer and never repeats a submitted value, so it can be logged and shown.
# =============================================================================

# The body is over `RECORD_MAX_DOCUMENT_BYTES`.
comptime BODY_TOO_LARGE: StaticString = "body_too_large"
# The registry's own word for a record that names a cloud provider or a cloud
# account (app_record/words.mojo holds the words).
comptime CLOUD_FIELD_REFUSED: StaticString = "cloud_field_refused"
# Two credential keys, kinds or settings are the same.
comptime DUPLICATE_ENTRY: StaticString = "duplicate_entry"
# An object names a member twice.
comptime DUPLICATE_KEY: StaticString = "duplicate_key"
# The body is not one UTF-8 JSON object.
comptime INVALID_JSON: StaticString = "invalid_json"
# A member has the wrong type, breaks its grammar or limits, or breaks a
# cross-member rule.
comptime INVALID_VALUE: StaticString = "invalid_value"
# A required member is absent.
comptime MISSING_FIELD: StaticString = "missing_field"
# A record without `auth` declares notification kinds.
comptime POINTER_ONLY_FIELD: StaticString = "pointer_only_field"
# A kind named `health`.
comptime RESERVED_KIND: StaticString = "reserved_kind"
# A setting named after a flag of the framework library or of `http_auth`.
comptime RESERVED_SETTING: StaticString = "reserved_setting"
# An undefined member with a secret-looking name, or a private member `d` in a
# credential key.
comptime SECRET_FIELD_REFUSED: StaticString = "secret_field_refused"
# A secret-looking setting that is not a `secret_ref`, or a `secret_ref` whose
# name does not end in `_ref`.
comptime SECRET_SETTING_NOT_REF: StaticString = "secret_setting_not_ref"
# A string that looks like a credential.
comptime SECRET_VALUE_REFUSED: StaticString = "secret_value_refused"
# A setting declaration carries a value.
comptime SETTING_VALUE_REFUSED: StaticString = "setting_value_refused"
# A member the record does not define.
comptime UNKNOWN_FIELD: StaticString = "unknown_field"


struct RecordError(Copyable, Movable, Writable):
    """Why a record was refused: the error `code`, the JSON Pointer `field` of
    the member at fault (empty when the fault is the whole document) and a
    `message` for a person that never holds a submitted value. It writes
    `<code> at <field>: <message>` (`<code>: <message>` with no field)."""

    var code: String
    var field: String
    var message: String

    def __init__(out self, code: StaticString, var field: String, var message: String):
        self.code = String(code)
        self.field = field^
        self.message = message^

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.code)
        if self.field.byte_length() > 0:
            writer.write(" at ", self.field)
        writer.write(": ", self.message)


def pointer_append(base: String, member: String) -> String:
    """The JSON Pointer of `member` inside the object or array at `base`
    (RFC 6901: `~` is written `~0` and `/` is written `~1`)."""
    var out = List[UInt8]()
    out.extend(Span(base.as_bytes()))
    out.append(UInt8(ord("/")))
    var b = member.as_bytes()
    for i in range(len(b)):
        if b[i] == UInt8(ord("~")):
            out.append(UInt8(ord("~")))
            out.append(UInt8(ord("0")))
        elif b[i] == UInt8(ord("/")):
            out.append(UInt8(ord("~")))
            out.append(UInt8(ord("1")))
        else:
            out.append(b[i])
    # Only ASCII bytes were added or replaced, so the UTF-8 of `base` and
    # `member` stays well formed.
    return String(unsafe_from_utf8=Span(out))


def pointer_index(base: String, index: Int) -> String:
    """The JSON Pointer of item `index` of the array at `base`."""
    return base + "/" + String(index)
