# =============================================================================
# password/password_hash.mojo: the stored form of a password, PBKDF2-HMAC-SHA256.
# =============================================================================
#
# A password is stored as one text value,
# `pbkdf2_sha256$<iterations>$<salt hex>$<derived key hex>`, which carries
# everything a check needs: the iteration count, the 16-byte salt and the
# 32-byte derived key (RFC 8018 section 5.2, dkLen 32). The plaintext is never
# stored. Because the count is read from the stored value, raising
# PBKDF2_ITERATIONS later still verifies a hash written at the old count, at
# the old cost.
#
# `verify` compares the derived keys in constant time, and a stored value
# that does not parse is a failed check (False), never an error: a corrupt
# row must answer like a wrong password.
#
# The surface is `String` and `Bool` in and out; no pointer crosses it.
# =============================================================================

from crypto import constant_time_eq_32, pbkdf2_hmac_sha256_32, system_entropy
from encoding import hex_decode, hex_encode


comptime PBKDF2_ITERATIONS: Int = 600_000
"""The iteration count `PasswordHash.create` writes."""

comptime SALT_BYTES: Int = 16
"""The salt width: 16 random bytes per hash."""

comptime DERIVED_KEY_BYTES: Int = 32
"""The derived key width: one HMAC-SHA256 block."""

comptime _SCHEME: StaticString = "pbkdf2_sha256"

# The longest iteration field read: 18 decimal digits always fit an Int, so a
# longer field is malformed rather than a number that wrapped.
comptime _MAX_ITERATION_DIGITS: Int = 18

comptime _DOLLAR: UInt8 = 0x24
comptime _DIGIT_0: UInt8 = 0x30
comptime _DIGIT_9: UInt8 = 0x39


struct PasswordHash(Copyable, Movable):
    """A stored password: `pbkdf2_sha256$<iterations>$<salt hex>$<key hex>`.

    `create` hashes a new password with a fresh salt (at sign-up and at a
    password change). `from_encoded` wraps a stored value as it was read
    back, and `verify` checks a presented password against it. `as_str` is
    the value to store. `dummy` is the fixed value a sign-in checks an
    unknown email against, so that an unknown email costs the same work as a
    wrong password."""

    var _encoded: String

    def __init__(out self, *, var encoded: String):
        """The constructor `create`, `from_encoded` and `dummy` share; callers
        use those."""
        self._encoded = encoded^

    @staticmethod
    def create(plaintext: String) raises -> PasswordHash:
        """Hash `plaintext` (its UTF-8 bytes, as given: no normalization) with
        a fresh salt from the system entropy source at PBKDF2_ITERATIONS.
        Raises only when the entropy source fails."""
        var salt = Array[UInt8, SALT_BYTES](fill=UInt8(0))
        system_entropy(Span[UInt8](salt))
        var key = pbkdf2_hmac_sha256_32(
            plaintext.as_bytes(), Span[UInt8](salt), PBKDF2_ITERATIONS
        )
        return PasswordHash(
            encoded=_encode(PBKDF2_ITERATIONS, Span[UInt8](salt), key)
        )

    @staticmethod
    def from_encoded(var encoded: String) -> PasswordHash:
        """Wrap a stored value as read back. Nothing is checked here: a value
        that does not parse fails `verify`."""
        return PasswordHash(encoded=encoded^)

    @staticmethod
    def dummy() -> PasswordHash:
        """A fixed, well-formed value at PBKDF2_ITERATIONS: an all-zero salt
        and an all-zero derived key. Verifying any password against it runs
        the full derivation and answers False, as for a wrong password. No
        account stores it."""
        var salt = Array[UInt8, SALT_BYTES](fill=UInt8(0))
        var key = Array[UInt8, DERIVED_KEY_BYTES](fill=UInt8(0))
        return PasswordHash(
            encoded=_encode(PBKDF2_ITERATIONS, Span[UInt8](salt), key)
        )

    def verify(self, plaintext: String) -> Bool:
        """True iff `plaintext` derives this value's key at this value's salt
        and iteration count. The keys are compared in constant time. A value
        that does not parse answers False without deriving anything."""
        var parsed = _parse(self._encoded)
        if not parsed:
            return False
        ref p = parsed.value()
        var computed = pbkdf2_hmac_sha256_32(
            plaintext.as_bytes(), Span[UInt8](p.salt), p.iterations
        )
        return constant_time_eq_32(p.key, computed)

    def as_str(self) -> String:
        """The value to store."""
        return self._encoded


struct _Parsed(Copyable, Movable):
    var iterations: Int
    var salt: List[UInt8]
    var key: Array[UInt8, DERIVED_KEY_BYTES]

    def __init__(
        out self,
        iterations: Int,
        var salt: List[UInt8],
        key: Array[UInt8, DERIVED_KEY_BYTES],
    ):
        self.iterations = iterations
        self.salt = salt^
        self.key = key.copy()


def _encode(
    iterations: Int,
    salt: Span[UInt8, _],
    key: Array[UInt8, DERIVED_KEY_BYTES],
) -> String:
    var out = String(_SCHEME)
    out += "$"
    out += String(iterations)
    out += "$"
    out += hex_encode(salt)
    out += "$"
    out += hex_encode(Span[UInt8](key))
    return out^


def _parse(encoded: String) -> Optional[_Parsed]:
    """The parts of `encoded`, or None when it is not exactly the scheme, a
    positive decimal iteration count, SALT_BYTES of hex and
    DERIVED_KEY_BYTES of hex (either case), separated by `$`."""
    var b = encoded.as_bytes()
    var n = len(b)
    # The three separators, in order; a fourth makes the value malformed.
    var cuts = List[Int]()
    for i in range(n):
        if b[i] == _DOLLAR:
            cuts.append(i)
    if len(cuts) != 3:
        return None
    if not _bytes_equal(b[0 : cuts[0]], _SCHEME.as_bytes()):
        return None
    var iterations = _parse_iterations(b[cuts[0] + 1 : cuts[1]])
    if iterations < 1:
        return None
    var salt = _decode_hex(b[cuts[1] + 1 : cuts[2]], SALT_BYTES)
    if not salt:
        return None
    var key_bytes = _decode_hex(b[cuts[2] + 1 : n], DERIVED_KEY_BYTES)
    if not key_bytes:
        return None
    var key = Array[UInt8, DERIVED_KEY_BYTES](fill=UInt8(0))
    ref kb = key_bytes.value()
    for i in range(DERIVED_KEY_BYTES):
        key[i] = kb[i]
    return _Parsed(iterations, salt.take(), key)


def _bytes_equal(a: Span[UInt8, _], b: Span[UInt8, _]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def _parse_iterations(field: Span[UInt8, _]) -> Int:
    """The decimal value of `field`, or 0 when it is empty, holds anything but
    ASCII digits, or is longer than _MAX_ITERATION_DIGITS."""
    var n = len(field)
    if n == 0:
        return 0
    if n > _MAX_ITERATION_DIGITS:
        return 0
    var value = 0
    for i in range(n):
        var c = field[i]
        if c < _DIGIT_0:
            return 0
        if c > _DIGIT_9:
            return 0
        value = value * 10 + Int(c - _DIGIT_0)
    return value


def _decode_hex(field: Span[UInt8, _], width: Int) -> Optional[List[UInt8]]:
    """The bytes `field` spells in hex, or None unless it is exactly `width`
    bytes of hex digits."""
    if len(field) != 2 * width:
        return None
    try:
        return hex_decode(field)
    except:
        return None
