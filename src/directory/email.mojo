# =============================================================================
# directory/email.mojo -- the email normalizer.
# =============================================================================
#
# `normalize_email` trims ASCII whitespace (space, tab, line feed, carriage
# return) from both ends and folds `A`-`Z` to `a`-`z`. Nothing else changes:
# every other byte, non-ASCII ones included, is kept as it was.
#
# It is the key for email codes, invites, the verification marker and the
# rate-limit key. The user rows of this package do not use it: sign-in and the
# duplicate check at sign-up match the email exactly as it is stored.
# =============================================================================


def _is_space(b: UInt8) -> Bool:
    """Space, tab, line feed or carriage return."""
    return b == UInt8(32) or b == UInt8(9) or b == UInt8(10) or b == UInt8(13)


def normalize_email(email: String) -> String:
    """`email` with ASCII whitespace trimmed from both ends and `A`-`Z`
    folded to `a`-`z`; every other byte unchanged."""
    var b = email.as_bytes()
    var n = len(b)
    var lo = 0
    while lo < n and _is_space(b[lo]):
        lo += 1
    var hi = n
    while hi > lo and _is_space(b[hi - 1]):
        hi -= 1
    # The trimmed bytes are single-byte characters, so `lo` and `hi` fall on
    # character boundaries; a character of more than one byte is copied whole.
    var out = String()
    var at = 0
    for c in email.codepoint_slices():
        var width = c.byte_length()
        if at >= lo and at < hi:
            var first = c.as_bytes()[0]
            if width == 1 and first >= UInt8(65) and first <= UInt8(90):
                out += chr(Int(first) + 32)
            else:
                out += String(c)
        at += width
    return out^
