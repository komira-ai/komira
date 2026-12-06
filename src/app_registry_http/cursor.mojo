# =============================================================================
# app_registry_http/cursor.mojo -- the opaque page cursor of List and History.
# =============================================================================
#
# A cursor is base64url (no padding) of `v1|<call>|<filter>|<issued>|<after>`:
#
#   call    `list` or `versions`
#   filter  List: `retired` or `active` (its include_retired); History: the
#           app's name
#   issued  the second the page was served (Unix time)
#   after   List: the last name of the page; History: its last version
#
# A cursor is good for 24 hours and for the one call and filters that issued
# it; anything else (another call or filter, an expired or future issue
# time, a text that does not decode to this shape) is invalid_cursor
# (docs/design/app_integration_framework.md, "Lists are paged"). Paging is by
# a key that never changes (the name, the version), so a page never repeats
# or skips an item that existed when the first page was read.
#
# The cursor is not signed. A caller that forges one chooses where its page
# starts, which a caller allowed to read the list can learn anyway; it cannot
# reach another call, filter or app, since those are checked.
# =============================================================================

from encoding import base64_url_decode_nopad, base64_url_encode_nopad

from app_registry_http.request import is_app_name
from app_registry_http.wire_error import INVALID_CURSOR, WireError

comptime CURSOR_LIFETIME_S: Int64 = 86400
comptime CURSOR_LIST: StaticString = "list"
comptime CURSOR_VERSIONS: StaticString = "versions"
comptime FILTER_ACTIVE: StaticString = "active"
comptime FILTER_RETIRED: StaticString = "retired"


def encode_cursor(call: StaticString, filter: String, issued_s: Int64, after: String) -> String:
    """The cursor of the page after `after`."""
    var text = String("v1|") + call + "|" + filter + "|" + String(issued_s) + "|" + after
    return base64_url_encode_nopad(text.as_bytes())


def _invalid() -> WireError:
    return WireError(
        INVALID_CURSOR,
        String("the cursor is expired or was not issued by this call with these filters"),
        param=String("cursor"),
    )


def _digits(s: String) -> Bool:
    """True when `s` is `[1-9][0-9]*` of at most 18 digits."""
    var b = s.as_bytes()
    if len(b) == 0 or len(b) > 18 or b[0] == UInt8(ord("0")):
        return False
    for i in range(len(b)):
        if b[i] < UInt8(ord("0")) or b[i] > UInt8(ord("9")):
            return False
    return True


def _value(digits: String) -> Int64:
    """The value of a text `_digits` passed."""
    var b = digits.as_bytes()
    var v = Int64(0)
    for i in range(len(b)):
        v = v * 10 + Int64(b[i] - UInt8(ord("0")))
    return v


def _split(text: String) -> List[String]:
    var out = List[String]()
    var b = text.as_bytes()
    var start = 0
    for i in range(len(b)):
        if b[i] == UInt8(ord("|")):
            out.append(String(text[byte=start:i]))
            start = i + 1
    out.append(String(text[byte=start : len(b)]))
    return out^


def decode_cursor(cursor: String, call: StaticString, filter: String, now_s: Int64) raises WireError -> String:
    """The `after` of a cursor this call with this filter issued in the last
    24 hours, or invalid_cursor. List's `after` is an app name and History's
    a version of at least 1."""
    var text: String
    try:
        var bytes = base64_url_decode_nopad(cursor)
        text = String(from_utf8=Span(bytes))
    except:
        raise _invalid()
    var parts = _split(text)
    if len(parts) != 5 or parts[0] != "v1" or parts[1] != call or parts[2] != filter or not _digits(parts[3]):
        raise _invalid()
    var issued = _value(parts[3])
    if issued > now_s or now_s - issued > CURSOR_LIFETIME_S:
        raise _invalid()
    ref after = parts[4]
    if call == CURSOR_LIST:
        if not is_app_name(after):
            raise _invalid()
    elif not _digits(after):
        raise _invalid()
    return after.copy()
