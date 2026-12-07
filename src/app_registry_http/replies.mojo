# =============================================================================
# app_registry_http/replies.mojo -- the JSON bodies of the 2xx replies.
# =============================================================================
#
# A record in a reply is wrapped in the version envelope
# (docs/design/app_integration_framework.md, "The v1 wire"), its members in
# this order:
#
#   app_id, version, state, changed_by, changed_at, health (List and Get of
#   the current version only), record
#
# `changed_by` is `{"person": USER_ID}` or `{"app": NAME}`, `changed_at` and
# `health.since` are RFC 3339 in UTC with milliseconds
# (`2026-11-30T09:15:02.118Z`), and the record is `app_record`'s canonical
# form. Every 2xx JSON body starts with `environment_id`; a list body ends
# with `next_cursor`, a string or `null` exactly when no item follows.
# =============================================================================

from app_record import render_record
from app_registry import Envelope
from json import write_i64_dec, write_json_null, write_json_string
from log.pattern_layout import format_timestamp_ms

from app_registry_http.health import Health


def _ascii(mut b: List[UInt8], s: StaticString):
    b.extend(Span(s.as_bytes()))


def timestamp(us: Int64) -> String:
    """`us` microseconds since the epoch as `YYYY-MM-DDTHH:MM:SS.mmmZ`."""
    return format_timestamp_ms(us // 1000)


def _envelope_members(mut b: List[UInt8], env: Envelope, health: Optional[Health]):
    _ascii(b, '"app_id":')
    write_json_string(b, env.app_id.to_hyphenated())
    _ascii(b, ',"version":')
    write_i64_dec(b, env.version)
    _ascii(b, ',"state":')
    write_json_string(b, String(env.state()))
    _ascii(b, ',"changed_by":{')
    write_json_string(b, env.changed_by.kind)
    _ascii(b, ":")
    write_json_string(b, env.changed_by.id)
    _ascii(b, '},"changed_at":')
    write_json_string(b, timestamp(env.changed_at_us))
    if health:
        _ascii(b, ',"health":{"state":')
        write_json_string(b, health.value().state)
        _ascii(b, ',"since":')
        write_json_string(b, timestamp(health.value().since_us))
        _ascii(b, "}")
    _ascii(b, ',"record":')
    b.extend(Span(render_record(env.record).as_bytes()))


def _open(mut b: List[UInt8], environment_id: String):
    _ascii(b, '{"environment_id":')
    write_json_string(b, environment_id)


def envelope_body(environment_id: String, env: Envelope, health: Optional[Health]) -> List[UInt8]:
    """One envelope: Register, Update and Get."""
    var b = List[UInt8]()
    _open(b, environment_id)
    _ascii(b, ",")
    _envelope_members(b, env, health)
    _ascii(b, "}")
    return b^


def page_body(
    environment_id: String,
    member: StaticString,
    envelopes: List[Envelope],
    health: List[Health],
    next_cursor: Optional[String],
) -> List[UInt8]:
    """A page: List's `apps` (with `health`, one per envelope) or History's
    `versions` (`health` empty), then `next_cursor`."""
    var b = List[UInt8]()
    _open(b, environment_id)
    _ascii(b, ",")
    write_json_string(b, String(member))
    _ascii(b, ":[")
    for i in range(len(envelopes)):
        if i > 0:
            _ascii(b, ",")
        _ascii(b, "{")
        var h = Optional[Health]()
        if i < len(health):
            h = Optional[Health](health[i].copy())
        _envelope_members(b, envelopes[i], h)
        _ascii(b, "}")
    _ascii(b, '],"next_cursor":')
    if next_cursor:
        write_json_string(b, next_cursor.value())
    else:
        write_json_null(b)
    _ascii(b, "}")
    return b^
