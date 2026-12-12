# =============================================================================
# src/relay/relay_signal.mojo
#   The signal frame the relay writes for `publish` and `send`, and the
#   grammar of its `ref` and `cursor`.
# =============================================================================
#
# A signal marks a view stale and carries nothing else
# (docs/design/environment_relay.md, section 6.2). It is one TEXT frame whose
# payload is
#
#   {"type":"stale","share":"<share>","ref":"<ref>","cursor":"<cursor>"}
#
# with the members in this order and no whitespace; `share` is absent for
# `send` and `cursor` when the caller gave none. `ref` is 1 to 256 bytes and
# `cursor` 1 to 128 bytes of `[A-Za-z0-9._~:/-]`, and a share id is of the
# same alphabet, so no byte needs a JSON escape and the bytes for given
# inputs are fixed. No call takes a free payload, so nothing but these
# fields can reach a socket through a signal.
# =============================================================================

from websocket import encode_text


comptime SIGNAL_REF_MAX_BYTES: Int = 256
comptime SIGNAL_CURSOR_MAX_BYTES: Int = 128


def _is_signal_byte(c: UInt8) -> Bool:
    # ALPHA / DIGIT / "." / "_" / "~" / ":" / "/" / "-"
    return (
        (c >= UInt8(0x41) and c <= UInt8(0x5A))
        or (c >= UInt8(0x61) and c <= UInt8(0x7A))
        or (c >= UInt8(0x30) and c <= UInt8(0x39))
        or c == UInt8(0x2E)
        or c == UInt8(0x5F)
        or c == UInt8(0x7E)
        or c == UInt8(0x3A)
        or c == UInt8(0x2F)
        or c == UInt8(0x2D)
    )


def _in_alphabet(s: String, max_bytes: Int) -> Bool:
    var b = s.as_bytes()
    if len(b) == 0 or len(b) > max_bytes:
        return False
    for i in range(len(b)):
        if not _is_signal_byte(b[i]):
            return False
    return True


def is_signal_ref(s: String) -> Bool:
    """1 to 256 bytes of `[A-Za-z0-9._~:/-]`."""
    return _in_alphabet(s, SIGNAL_REF_MAX_BYTES)


def is_signal_cursor(s: String) -> Bool:
    """1 to 128 bytes of `[A-Za-z0-9._~:/-]`."""
    return _in_alphabet(s, SIGNAL_CURSOR_MAX_BYTES)


def signal_text(
    share: Optional[String], ref_name: String, cursor: Optional[String]
) -> String:
    """The signal's JSON text. The caller has checked `share` (a share id),
    `ref_name` and `cursor` against their grammars, so nothing is escaped."""
    var s = String('{"type":"stale"')
    if share:
        s += String(',"share":"') + share.value() + '"'
    s += String(',"ref":"') + ref_name + '"'
    if cursor:
        s += String(',"cursor":"') + cursor.value() + '"'
    s += "}"
    return s^


def signal_frame(
    share: Optional[String], ref_name: String, cursor: Optional[String]
) -> List[UInt8]:
    """The signal as one unmasked TEXT frame with FIN set."""
    var text = signal_text(share, ref_name, cursor)
    return encode_text(Span[UInt8](text.as_bytes()))
