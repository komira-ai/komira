# =============================================================================
# recovery_codes.mojo — single-use recovery codes: making them, hashing them,
# and consuming one from the stored set.
# =============================================================================
#
# A set is `RECOVERY_CODE_COUNT` codes, each `RECOVERY_CODE_BYTES` random bytes
# written as lower-case hex (20 characters). The codes are shown to the person
# once; a store keeps only their hashes, as the JSON array of lower-case hex
# SHA-256 digests that `recovery_hashes_json` writes. `recovery_code_consume`
# takes that array and a presented code and gives the array without the code's
# hash, so a code works once. A presented code is hashed exactly as typed:
# upper-case hex, spaces or dashes make it a different code.
#
# The array is read by a scan for double-quoted tokens, which is exact for what
# `recovery_hashes_json` writes (hex digits only, never a quote or a backslash).
# Text that is not such an array is read as the quoted tokens it holds, and
# text with none as the empty set; nothing here raises on it.
# =============================================================================

from crypto import (
    constant_time_eq_n,
    hex_lower,
    hex_lower_array_32,
    sha256_string,
    system_entropy,
)


comptime RECOVERY_CODE_COUNT: Int = 10
"""How many codes one set holds."""

comptime RECOVERY_CODE_BYTES: Int = 10
"""The random bytes of one code; its text is twice as many hex characters."""


def recovery_codes_from_bytes(entropy: Span[UInt8, _]) raises -> List[String]:
    """The `RECOVERY_CODE_COUNT` codes made from `entropy`, read
    `RECOVERY_CODE_BYTES` bytes per code in order. Raises unless `entropy`
    holds exactly `RECOVERY_CODE_COUNT * RECOVERY_CODE_BYTES` bytes. This is
    `recovery_codes_generate` with the random bytes supplied by the caller."""
    comptime want = RECOVERY_CODE_COUNT * RECOVERY_CODE_BYTES
    if len(entropy) != want:
        raise Error(
            String("recovery codes need exactly ")
            + String(want)
            + " random bytes, got "
            + String(len(entropy))
        )
    var out = List[String]()
    for i in range(RECOVERY_CODE_COUNT):
        var start = i * RECOVERY_CODE_BYTES
        out.append(hex_lower(entropy[start : start + RECOVERY_CODE_BYTES]))
    return out^


def recovery_codes_generate() raises -> List[String]:
    """A new set of `RECOVERY_CODE_COUNT` codes from the system's
    cryptographic random source. Raises when that source fails."""
    var entropy = List[UInt8](
        length=RECOVERY_CODE_COUNT * RECOVERY_CODE_BYTES, fill=UInt8(0)
    )
    system_entropy(Span(entropy))
    return recovery_codes_from_bytes(Span(entropy))


def recovery_code_hash(code: String) -> String:
    """The stored form of one code: the lower-case hex SHA-256 of its UTF-8
    bytes, exactly as given."""
    return hex_lower_array_32(sha256_string(code))


def _hash_array(hashes: List[String]) -> String:
    """`hashes` as a JSON array of strings. The values are hex digits, so
    nothing needs escaping."""
    var out = String("[")
    for i in range(len(hashes)):
        if i > 0:
            out += ","
        out += '"'
        out += hashes[i]
        out += '"'
    out += "]"
    return out^


def recovery_hashes_json(codes: List[String]) -> String:
    """The stored form of a set: the JSON array of `recovery_code_hash` of
    each code, in the order given, for example `["<64 hex>","<64 hex>"]`. An
    empty list gives `[]`."""
    var hashes = List[String]()
    for i in range(len(codes)):
        hashes.append(recovery_code_hash(codes[i]))
    return _hash_array(hashes)


def _parse_hash_array(hashes_json: String) -> List[String]:
    """The double-quoted tokens of `hashes_json`, in order (see the module
    header for what that reads from other text)."""
    var out = List[String]()
    var b = hashes_json.as_bytes()
    var in_str = False
    var cur = String()
    for i in range(len(b)):
        var c = b[i]
        if c == UInt8(ord('"')):
            if in_str:
                out.append(cur)
            cur = String()
            in_str = not in_str
        elif in_str:
            cur += chr(Int(c))
    return out^


def recovery_code_consume(
    hashes_json: String, code: String
) -> Optional[String]:
    """When the hash of `code` is in the stored array `hashes_json`, the array
    with that one entry removed (the others kept in order), for the caller to
    store in its place; otherwise `None`. A hash stored twice is removed once
    per call. The comparison with each stored hash has no early exit."""
    var target = recovery_code_hash(code)
    var hashes = _parse_hash_array(hashes_json)
    var found = False
    var remaining = List[String]()
    for i in range(len(hashes)):
        var same = constant_time_eq_n(hashes[i].as_bytes(), target.as_bytes())
        if same and not found:
            found = True
        else:
            remaining.append(hashes[i])
    if not found:
        return None
    return _hash_array(remaining)
