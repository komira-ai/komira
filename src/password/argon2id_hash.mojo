# =============================================================================
# password/argon2id_hash.mojo: the stored form of a password, Argon2id in a
# PHC string.
# =============================================================================
#
# A password is stored as one text value,
# `$argon2id$v=19$m=<KiB>,t=<passes>,p=<lanes>$<salt>$<tag>`, the PHC string
# format the Rust `argon2` crate writes: the salt and the tag in base64 with
# the standard alphabet and no padding. The value carries everything a check
# needs (the cost, the salt and the tag), so a hash made under any cost is
# checked at its own cost. The plaintext is never stored. The computation is
# `crypto`'s Argon2id (libsodium's Argon2, RFC 9106, version 0x13); this
# module writes and reads the text only.
#
# `create` writes a 16-byte salt from the system entropy source and a 32-byte
# tag, under the cost the caller gives. `verify` reads the cost, salt and tag
# from the stored value and computes the tag again at that cost. A stored
# value is read only when it is exactly the form above: the algorithm
# `argon2id`, the version 19, the three costs in the order m, t, p as decimal
# numbers without a leading zero, a salt of at most 64 bytes and a tag of 16
# to 64 bytes in canonical unpadded base64. A cost is read only from 1 to
# ARGON2ID_MAX_ITERATIONS passes, 1 to ARGON2ID_MAX_PARALLELISM lanes and
# 8 KiB a lane to ARGON2ID_MAX_MEMORY_KIB, so a row can neither ask for a
# computation the algorithm refuses nor make a check cost more than that;
# `create` refuses to write a cost `verify` would not read. A salt under 8
# bytes is read, and fails `verify`: libsodium refuses it.
#
# A password longer than MAX_PASSWORD_BYTES is refused before any work, as
# for the PBKDF2 form. `verify` compares the tags in constant time, and a
# stored value that does not parse is a failed check (False), never an
# error.
#
# The surface is `String`, `Bool`, `Int` and `Argon2idCost` in and out; no
# pointer crosses it.
# =============================================================================

from crypto import argon2id, constant_time_eq_n, system_entropy
from encoding import base64_decode, base64_encode

from .password_hash import MAX_PASSWORD_BYTES, _bytes_equal


comptime ARGON2ID_SALT_BYTES: Int = 16
"""The salt width `Argon2idHash.create` writes: 16 random bytes."""

comptime ARGON2ID_TAG_BYTES: Int = 32
"""The tag width `Argon2idHash.create` writes."""

comptime ARGON2ID_MAX_MEMORY_KIB: Int = 262_144
"""The most memory, in KiB (256 MiB), a stored cost may state."""

comptime ARGON2ID_MAX_ITERATIONS: Int = 16
"""The most passes a stored cost may state."""

comptime ARGON2ID_MAX_PARALLELISM: Int = 16
"""The most lanes a stored cost may state."""

# The salt and tag widths a stored value may state: libsodium writes a tag of
# 16 bytes at the least; 64 bytes is the most the PHC string format gives
# either. The salt has no floor here: libsodium refuses one under 8 bytes,
# which fails `verify`.
comptime _MIN_SALT_BYTES: Int = 0
comptime _MIN_TAG_BYTES: Int = 16
comptime _MAX_FIELD_BYTES: Int = 64

# Argon2 takes 8 KiB a lane at the least.
comptime _MIN_KIB_PER_LANE: Int = 8

# The longest cost field read: 10 decimal digits hold every uint32.
comptime _MAX_COST_DIGITS: Int = 10

comptime _ALGORITHM: StaticString = "argon2id"
comptime _VERSION: StaticString = "v=19"

comptime _DOLLAR: UInt8 = 0x24
comptime _COMMA: UInt8 = 0x2C
comptime _EQUALS: UInt8 = 0x3D
comptime _DIGIT_0: UInt8 = 0x30
comptime _DIGIT_9: UInt8 = 0x39
comptime _LETTER_M: UInt8 = 0x6D
comptime _LETTER_P: UInt8 = 0x70
comptime _LETTER_T: UInt8 = 0x74


@fieldwise_init
struct Argon2idCost(Copyable, Movable):
    """The cost of one Argon2id hash: `memory_kib` KiB, `iterations` passes,
    `parallelism` lanes (the PHC string's m, t and p)."""

    var memory_kib: Int
    var iterations: Int
    var parallelism: Int


struct Argon2idHash(Copyable, Movable):
    """A stored password:
    `$argon2id$v=19$m=<KiB>,t=<passes>,p=<lanes>$<salt>$<tag>`.

    `create` hashes a new password with a fresh salt under a cost.
    `from_encoded` wraps a stored value as it was read back (also one the
    Rust `argon2` crate wrote), `verify` checks a presented password against it
    at the value's own cost, and `cost` reads that cost back. `as_str` is the
    value to store."""

    var _encoded: String

    def __init__(out self, *, var encoded: String):
        """The constructor `create` and `from_encoded` share; callers use
        those."""
        self._encoded = encoded^

    @staticmethod
    def create(plaintext: String, cost: Argon2idCost) raises -> Argon2idHash:
        """Hash `plaintext` (its UTF-8 bytes, as given: no normalization)
        with a fresh ARGON2ID_SALT_BYTES salt from the system entropy source
        into an ARGON2ID_TAG_BYTES tag, at `cost`. Raises, before any work,
        when `plaintext` is longer than MAX_PASSWORD_BYTES and when `cost` is
        outside what `verify` reads (the value would never verify); raises
        when the entropy source fails."""
        if plaintext.byte_length() > MAX_PASSWORD_BYTES:
            raise Error(
                "Argon2idHash.create: the password is longer than "
                + String(MAX_PASSWORD_BYTES)
                + " bytes"
            )
        if not _readable_cost(cost):
            raise Error(
                "Argon2idHash.create: the cost "
                + _cost_text(cost)
                + " is outside what verify reads"
            )
        var salt = List[UInt8](length=ARGON2ID_SALT_BYTES, fill=UInt8(0))
        system_entropy(Span[UInt8](salt))
        var tag = _tag(plaintext, Span[UInt8](salt), cost, ARGON2ID_TAG_BYTES)
        var out = String("$")
        out += _ALGORITHM
        out += "$"
        out += _VERSION
        out += "$"
        out += _cost_text(cost)
        out += "$"
        out += _b64_nopad(Span[UInt8](salt))
        out += "$"
        out += _b64_nopad(Span[UInt8](tag))
        return Argon2idHash(encoded=out^)

    @staticmethod
    def from_encoded(var encoded: String) -> Argon2idHash:
        """Wrap a stored value as read back. Nothing is checked here: a value
        that does not parse fails `verify` and has no `cost`."""
        return Argon2idHash(encoded=encoded^)

    def verify(self, plaintext: String) -> Bool:
        """True iff `plaintext` gives this value's tag at this value's salt
        and cost. The tags are compared in constant time. A password longer
        than MAX_PASSWORD_BYTES, and a value that does not parse, answer
        False without computing anything."""
        if plaintext.byte_length() > MAX_PASSWORD_BYTES:
            return False
        var parsed = _parse(self._encoded)
        if not parsed:
            return False
        ref p = parsed.value()
        try:
            var tag = _tag(plaintext, Span[UInt8](p.salt), p.cost, len(p.tag))
            return constant_time_eq_n(Span[UInt8](tag), Span[UInt8](p.tag))
        except:
            # libsodium refused the input (a salt under 8 bytes) or could
            # not allocate the cost's memory: a failed check.
            return False

    def cost(self) -> Optional[Argon2idCost]:
        """The cost this value states, or None when it does not parse."""
        var parsed = _parse(self._encoded)
        if not parsed:
            return None
        return parsed.value().cost.copy()

    def as_str(self) -> String:
        """The value to store."""
        return self._encoded


struct _Parsed(Copyable, Movable):
    var cost: Argon2idCost
    var salt: List[UInt8]
    var tag: List[UInt8]

    def __init__(
        out self, cost: Argon2idCost, var salt: List[UInt8], var tag: List[UInt8]
    ):
        self.cost = cost.copy()
        self.salt = salt^
        self.tag = tag^


def _readable_cost(cost: Argon2idCost) -> Bool:
    """Whether `verify` reads `cost`: 1 to ARGON2ID_MAX_PARALLELISM lanes, 1
    to ARGON2ID_MAX_ITERATIONS passes, 8 KiB a lane to
    ARGON2ID_MAX_MEMORY_KIB."""
    if cost.parallelism < 1 or cost.parallelism > ARGON2ID_MAX_PARALLELISM:
        return False
    if cost.iterations < 1 or cost.iterations > ARGON2ID_MAX_ITERATIONS:
        return False
    if cost.memory_kib < _MIN_KIB_PER_LANE * cost.parallelism:
        return False
    return cost.memory_kib <= ARGON2ID_MAX_MEMORY_KIB


def _cost_text(cost: Argon2idCost) -> String:
    return (
        String("m=")
        + String(cost.memory_kib)
        + ",t="
        + String(cost.iterations)
        + ",p="
        + String(cost.parallelism)
    )


def _tag(
    plaintext: String, salt: Span[UInt8, _], cost: Argon2idCost, tag_bytes: Int
) raises -> List[UInt8]:
    # Two lists: one value may not be passed to two mutable spans.
    var no_secret = List[UInt8]()
    var no_ad = List[UInt8]()
    return argon2id(
        plaintext.as_bytes(),
        salt,
        iterations=cost.iterations,
        memory_kib=cost.memory_kib,
        parallelism=cost.parallelism,
        tag_bytes=tag_bytes,
        secret=Span[UInt8](no_secret),
        associated_data=Span[UInt8](no_ad),
    )


def _b64_nopad(data: Span[UInt8, _]) -> String:
    """Standard base64 of `data` without its `=` padding (the PHC string's
    B64)."""
    var padded = base64_encode(data)
    var b = padded.as_bytes()
    var out = String("")
    for i in range(len(b)):
        if b[i] == _EQUALS:
            break
        out += chr(Int(b[i]))
    return out^


def _b64_decode(
    field: Span[UInt8, _], min_bytes: Int, max_bytes: Int
) -> Optional[List[UInt8]]:
    """The bytes `field` spells in canonical unpadded standard base64, or
    None when it is not that or decodes to fewer than `min_bytes` or more
    than `max_bytes` bytes."""
    var n = len(field)
    # An unpadded length of 1 more than a multiple of 4 holds no whole byte.
    if n % 4 == 1:
        return None
    var padded = List[UInt8](capacity=n + 2)
    for i in range(n):
        if field[i] == _EQUALS:
            return None
        padded.append(field[i])
    while len(padded) % 4 != 0:
        padded.append(_EQUALS)
    var decoded: List[UInt8]
    try:
        decoded = base64_decode(Span[UInt8](padded))
    except:
        return None
    if len(decoded) < min_bytes or len(decoded) > max_bytes:
        return None
    return decoded^


def _decimal(field: Span[UInt8, _]) -> Int:
    """The decimal value of `field`, or -1 when it is empty, longer than
    _MAX_COST_DIGITS, has a leading zero or holds anything but ASCII
    digits."""
    var n = len(field)
    if n == 0 or n > _MAX_COST_DIGITS:
        return -1
    if n > 1 and field[0] == _DIGIT_0:
        return -1
    var value = 0
    for i in range(n):
        var c = field[i]
        if c < _DIGIT_0 or c > _DIGIT_9:
            return -1
        value = value * 10 + Int(c - _DIGIT_0)
    return value


def _cost_value(field: Span[UInt8, _], letter: UInt8) -> Int:
    """The number of `<letter>=<decimal>`, or -1 when `field` is not that."""
    if len(field) < 2 or field[0] != letter or field[1] != _EQUALS:
        return -1
    return _decimal(field[2 : len(field)])


def _parse_cost(field: Span[UInt8, _]) -> Optional[Argon2idCost]:
    """The cost `m=<KiB>,t=<passes>,p=<lanes>` states, in that order, or None
    when `field` is not that or the cost is not one `verify` reads."""
    var cuts = List[Int]()
    for i in range(len(field)):
        if field[i] == _COMMA:
            cuts.append(i)
    if len(cuts) != 2:
        return None
    var cost = Argon2idCost(
        memory_kib=_cost_value(field[0 : cuts[0]], _LETTER_M),
        iterations=_cost_value(field[cuts[0] + 1 : cuts[1]], _LETTER_T),
        parallelism=_cost_value(field[cuts[1] + 1 : len(field)], _LETTER_P),
    )
    if not _readable_cost(cost):
        return None
    return cost^


def _parse(encoded: String) -> Optional[_Parsed]:
    """The parts of `encoded`, or None when it is not exactly
    `$argon2id$v=19$<cost>$<salt>$<tag>` with a cost `verify` reads, a salt
    of at most 64 bytes and a tag of 16 to 64 bytes."""
    var b = encoded.as_bytes()
    var n = len(b)
    # The five separators, in order, the first at the start.
    var cuts = List[Int]()
    for i in range(n):
        if b[i] == _DOLLAR:
            cuts.append(i)
    if len(cuts) != 5 or cuts[0] != 0:
        return None
    if not _bytes_equal(b[1 : cuts[1]], _ALGORITHM.as_bytes()):
        return None
    if not _bytes_equal(b[cuts[1] + 1 : cuts[2]], _VERSION.as_bytes()):
        return None
    var cost = _parse_cost(b[cuts[2] + 1 : cuts[3]])
    if not cost:
        return None
    var salt = _b64_decode(
        b[cuts[3] + 1 : cuts[4]], _MIN_SALT_BYTES, _MAX_FIELD_BYTES
    )
    if not salt:
        return None
    var tag = _b64_decode(b[cuts[4] + 1 : n], _MIN_TAG_BYTES, _MAX_FIELD_BYTES)
    if not tag:
        return None
    return _Parsed(cost.value(), salt.take(), tag.take())
