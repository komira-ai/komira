# =============================================================================
# email_code/hash.mojo -- the one hash a store keeps of an email code.
# =============================================================================
#
# `email_code_hash` is HMAC-SHA-256, keyed by a `CodeHashKey`, of
# `<normalized email>|<purpose ordinal>|<code>`, as 64 lowercase hex
# characters, with the email normalized by `directory.normalize_email`. The
# same six digits for another email or another purpose hash to another value,
# so a code is bound to both by the key it is looked up by. Issuing and
# redeeming both call this one function, so the two hashes cannot drift apart.
#
# The key is a server-side secret the store is built with. A code has only a
# million values, so without the key anyone who reads the table could try
# them all against a stored hash in moments; with it, the stored hash says
# nothing about the code. Changing the key makes every stored code unusable.
# =============================================================================

from crypto import hex_lower_array_32, hmac_sha256
from directory import normalize_email

from email_code.errors import ERR_SHORT_KEY
from email_code.purpose import EmailCodePurpose

# The fewest bytes a CodeHashKey holds: the HMAC-SHA-256 output size.
comptime CODE_HASH_KEY_MIN_BYTES: Int = 32


struct CodeHashKey(Copyable, Movable):
    """The secret HMAC key of the code hashes: at least
    CODE_HASH_KEY_MIN_BYTES random bytes, kept by the service as a secret."""

    var _bytes: List[UInt8]

    def __init__(out self, var bytes: List[UInt8]) raises:
        """Raises ERR_SHORT_KEY for fewer than CODE_HASH_KEY_MIN_BYTES
        bytes."""
        if len(bytes) < CODE_HASH_KEY_MIN_BYTES:
            raise Error(String(ERR_SHORT_KEY))
        self._bytes = bytes^

    def mac_hex(self, material: String) -> String:
        """HMAC-SHA-256 of `material` under this key, as lowercase hex."""
        return hex_lower_array_32(hmac_sha256(Span(self._bytes), material.as_bytes()))


def email_code_hash(key: CodeHashKey, email: String, purpose: EmailCodePurpose, code: String) -> String:
    """HMAC-SHA-256 under `key` of `<normalize_email(email)>|<purpose
    ordinal>|<code>`, as lowercase hex."""
    return key.mac_hex(normalize_email(email) + "|" + String(purpose.ordinal()) + "|" + code)
