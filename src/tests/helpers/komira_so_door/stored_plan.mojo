# =============================================================================
# komira_so_door/stored_plan.mojo -- a plan stored as hex text, as bytes.
# =============================================================================
#
# The hex is what `proto_encode` (tools/build/mojo/proto_fixture.bzl) writes
# for a plan kept as protobuf text: hex digits, two a byte, with spaces, tabs
# and line breaks anywhere.
# =============================================================================


def _nibble(c: UInt8) -> Optional[UInt8]:
    if c >= 48 and c <= 57:
        return c - 48
    if c >= 97 and c <= 102:
        return c - 87
    if c >= 65 and c <= 70:
        return c - 55
    return None


def plan_from_hex(text: String) raises -> List[UInt8]:
    """The bytes `text` spells. SO_DOOR_PLAN_NOT_HEX for a character that is
    neither a hex digit nor white space, an odd number of digits, or none."""
    var out = List[UInt8]()
    var digits = 0
    var b = text.as_bytes()
    for i in range(len(b)):
        var c = b[i]
        if c == 32 or c == 9 or c == 10 or c == 13:
            continue
        var v = _nibble(c)
        if not v:
            raise Error(
                String("SO_DOOR_PLAN_NOT_HEX: byte ") + String(Int(c)) + " at offset " + String(i)
                + " is no hex digit"
            )
        if digits % 2 == 0:
            out.append(v.value() << 4)
        else:
            out[len(out) - 1] |= v.value()
        digits += 1
    if digits == 0 or digits % 2 != 0:
        raise Error(
            String("SO_DOOR_PLAN_NOT_HEX: ") + String(digits)
            + " hex digit(s); a plan is an even count, at least 2"
        )
    return out^


def stored_plan(path: String) raises -> List[UInt8]:
    """The plan in the hex file at `path`."""
    var text: String
    with open(path, "r") as f:
        text = f.read()
    return plan_from_hex(text)
