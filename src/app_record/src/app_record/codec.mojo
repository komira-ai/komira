# =============================================================================
# app_record/codec.mojo -- the strict parser, the canonical renderer, and the
#   check of a record built in code.
# =============================================================================
#
# `parse_record(text)` checks a record body in the registry's order
# (docs/design/app_integration_framework.md, "Validation order", steps 6 to
# 9) and gives the first refusal as a `RecordError`, or the record:
#
#   1. `body_too_large`: more than `RECORD_MAX_DOCUMENT_BYTES` bytes;
#   2. `invalid_json`: not one UTF-8 JSON object (the strict `json` parser,
#      nesting at most `JSON_DEFAULT_MAX_DEPTH` deep);
#   3. `duplicate_key`, the secret checks and the cloud check (scan.mojo);
#   4. the schema (schema.mojo);
#   5. the rules beyond the schema (rules.mojo).
#
# Step 10 (the record's name against the path, its environment and its
# organization against the registry's) needs the registry's own settings and
# is the registry's to run.
#
# `render_record(record)` writes the canonical form: one line of JSON with no
# white space between tokens, the members in the order of the record's table
# (`auth` and `status_url` left out when absent), nested members in the order
# of their schema, strings escaped as `json.write_json_string` escapes them.
# The canonical form of a valid record parses back to the same record, and
# renders again to the same bytes.
#
# `check_record(record)` checks a record built in code: it raises exactly what
# `parse_record` raises for the record's canonical form.
# =============================================================================

from json import (
    JSON_DEFAULT_MAX_DEPTH,
    JSON_OBJECT,
    JsonValue,
    parse_json_value,
    write_json_bool,
    write_json_string,
)

from app_record.errors import BODY_TOO_LARGE, INVALID_JSON, RecordError
from app_record.record import AppRecord
from app_record.rules import check_rules
from app_record.scan import scan_body
from app_record.schema import decode_record

# The largest record body, in bytes: the registry's limit for Register and
# Update.
comptime RECORD_MAX_DOCUMENT_BYTES: Int = 262144


def _parse_json(text: String) raises RecordError -> JsonValue:
    try:
        return parse_json_value(text, JSON_DEFAULT_MAX_DEPTH)
    except:
        raise RecordError(INVALID_JSON, String(""), "the body is not one JSON object")


def parse_record(text: String) raises RecordError -> AppRecord:
    """The record `text` holds, checked in the order of the file header; the
    first refusal is raised."""
    if text.byte_length() > RECORD_MAX_DOCUMENT_BYTES:
        raise RecordError(
            BODY_TOO_LARGE,
            String(""),
            String("the body is over ") + String(RECORD_MAX_DOCUMENT_BYTES) + " bytes",
        )
    var doc = _parse_json(text)
    if doc.kind != JSON_OBJECT:
        raise RecordError(INVALID_JSON, String(""), "the body is not one JSON object")
    scan_body(doc)
    var record = decode_record(doc)
    check_rules(record)
    return record^


def _ascii(mut buf: List[UInt8], s: StaticString):
    buf.extend(Span(s.as_bytes()))


def _member(mut buf: List[UInt8], name: StaticString, value: String, first: Bool = False):
    # `,"name":"value"`, with no comma before the first member.
    if not first:
        _ascii(buf, ",")
    write_json_string(buf, String(name))
    _ascii(buf, ":")
    write_json_string(buf, value)


def render_record(record: AppRecord) -> String:
    """The canonical form of `record` (see the file header)."""
    var buf = List[UInt8]()
    _ascii(buf, "{")
    _member(buf, "name", record.name, first=True)
    _member(buf, "environment_id", record.environment_id)
    _member(buf, "organization_id", record.organization_id)
    _member(buf, "display_name", record.display_name)
    _member(buf, "description", record.description)
    _member(buf, "url", record.url)
    _ascii(buf, ",\"owner\":{")
    if record.owner.is_team:
        _member(buf, "team", record.owner.id, first=True)
    else:
        _member(buf, "person", record.owner.id, first=True)
    _ascii(buf, "}")
    if record.auth:
        _ascii(buf, ",\"auth\":{\"credential_keys\":[")
        ref keys = record.auth.value().credential_keys
        for i in range(len(keys)):
            if i > 0:
                _ascii(buf, ",")
            _ascii(buf, "{\"kty\":\"EC\",\"crv\":\"P-256\"")
            _member(buf, "x", keys[i].x)
            _member(buf, "y", keys[i].y)
            _ascii(buf, "}")
        _ascii(buf, "]}")
    _ascii(buf, ",\"notification_kinds\":[")
    for i in range(len(record.notification_kinds)):
        ref kind = record.notification_kinds[i]
        if i > 0:
            _ascii(buf, ",")
        _ascii(buf, "{")
        _member(buf, "name", kind.name, first=True)
        _member(buf, "default_severity", kind.default_severity)
        _member(buf, "description", kind.description)
        _ascii(buf, "}")
    _ascii(buf, "]")
    _member(buf, "health_url", record.health_url)
    if record.status_url:
        _member(buf, "status_url", record.status_url.value())
    _ascii(buf, ",\"settings\":[")
    for i in range(len(record.settings)):
        ref setting = record.settings[i]
        if i > 0:
            _ascii(buf, ",")
        _ascii(buf, "{")
        _member(buf, "name", setting.name, first=True)
        _member(buf, "type", setting.type)
        _ascii(buf, ",\"required\":")
        write_json_bool(buf, setting.required)
        _member(buf, "description", setting.description)
        _ascii(buf, "}")
    _ascii(buf, "]}")
    # Every byte is ASCII punctuation or `write_json_string`'s output, which
    # copies the UTF-8 of each `String` whole.
    return String(unsafe_from_utf8=Span(buf))


def check_record(record: AppRecord) raises RecordError:
    """Raise what `parse_record` raises for the canonical form of `record`, a
    record built in code; return when it is valid."""
    _ = parse_record(render_record(record))
