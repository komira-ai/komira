# =============================================================================
# login_tokens/token.mojo — opaque bearer tokens: sessions, API keys and invites,
# and the one SHA-256 hash a store keeps of each.
# =============================================================================
#
# A token is 32 random bytes written as 64 lowercase hex characters, behind a
# class prefix:
#
#   class          prefix   wire shape
#   session        none     <64 hex>
#   API key        `ak_`    ak_<64 hex>
#   invite         `oi_`    oi_<64 hex>
#
# The plaintext is handed to the caller once, when the token is made, and never
# stored. A store keeps `hash_token(token)`: the SHA-256 of the whole string,
# prefix included, as 64 lowercase hex characters, and looks a presented bearer
# up by the same hash. So a read of the stored hashes never yields a usable
# credential (presenting a stored hash looks up the hash of the hash), and since
# the prefix is hashed with the body, the same 32 bytes under two classes hash to
# two different values: the hash spaces of the classes stay apart.
#
# 256 random bits leave no brute-force or birthday surface, so the hash is one
# SHA-256, not a password hash.
#
# The token types are not `Writable` or `Stringable`: the plaintext is read only
# through `as_str()`, so it does not reach a log line by accident.
# =============================================================================

from crypto import hex_lower, hex_lower_array_32, sha256

from login_tokens.entropy import TokenEntropy, _draw_exactly


comptime TOKEN_BYTES: Int = 32
"""The random bytes in every token's body."""
comptime TOKEN_HEX_CHARS: Int = 64
"""The length of a token's body: two lowercase hex characters per byte."""
comptime API_KEY_PREFIX: StaticString = "ak_"
"""The prefix of an API key. A bearer that starts with it is an API key; any
other bearer is a session token."""
comptime INVITE_PREFIX: StaticString = "oi_"
"""The prefix of an invite token."""


def hash_token(token: String) -> String:
    """The SHA-256 of the bytes of `token`, as 64 lowercase hex characters. The
    one hash for every class: what a store keeps when a token is made, and what
    it looks a presented bearer up by."""
    return hex_lower_array_32(sha256(token.as_bytes()))


def is_api_key(bearer: String) -> Bool:
    """True when `bearer` starts with `ak_`, so a caller picks the store by the
    prefix alone, before any read. Case-sensitive: `AK_` is not the prefix."""
    return bearer.startswith(API_KEY_PREFIX)


def _random_body[E: TokenEntropy](mut entropy: E) raises -> String:
    """32 bytes from `entropy` as 64 lowercase hex characters."""
    var raw = _draw_exactly(entropy, TOKEN_BYTES)
    return hex_lower(Span[UInt8](raw))


struct SessionToken(Copyable, Movable):
    """A session bearer token: 64 lowercase hex characters, no prefix."""

    var _token: String

    def __init__(out self, *, var plaintext: String):
        """Wraps a token made by `generate`, for example one read back from the
        reply it was sent in. Nothing is checked: a presented bearer is looked
        up through `hash_token`, and an unknown one finds nothing."""
        self._token = plaintext^

    @staticmethod
    def generate[E: TokenEntropy](mut entropy: E) raises -> SessionToken:
        """A new token from 32 bytes of `entropy`."""
        return SessionToken(plaintext=_random_body(entropy))

    def as_str(self) -> String:
        """The plaintext bearer, to hand to the caller once."""
        return self._token

    def hashed(self) -> String:
        """`hash_token` of the plaintext: the value a store keeps."""
        return hash_token(self._token)


struct ApiKeyToken(Copyable, Movable):
    """An API key: `ak_` and 64 lowercase hex characters."""

    var _token: String

    def __init__(out self, *, var plaintext: String):
        """Wraps a key made by `generate`. Nothing is checked, as for
        `SessionToken`."""
        self._token = plaintext^

    @staticmethod
    def generate[E: TokenEntropy](mut entropy: E) raises -> ApiKeyToken:
        """A new key: `ak_` and 32 bytes of `entropy` in hex."""
        return ApiKeyToken(plaintext=String(API_KEY_PREFIX) + _random_body(entropy))

    def as_str(self) -> String:
        """The plaintext key, prefix included, to hand to the caller once."""
        return self._token

    def hashed(self) -> String:
        """`hash_token` of the whole plaintext, prefix included."""
        return hash_token(self._token)


struct InviteToken(Copyable, Movable):
    """An invite token: `oi_` and 64 lowercase hex characters."""

    var _token: String

    def __init__(out self, *, var plaintext: String):
        """Wraps a token made by `generate`. Nothing is checked, as for
        `SessionToken`."""
        self._token = plaintext^

    @staticmethod
    def generate[E: TokenEntropy](mut entropy: E) raises -> InviteToken:
        """A new invite token: `oi_` and 32 bytes of `entropy` in hex."""
        return InviteToken(plaintext=String(INVITE_PREFIX) + _random_body(entropy))

    def as_str(self) -> String:
        """The plaintext token, prefix included, to hand to the inviter once."""
        return self._token

    def hashed(self) -> String:
        """`hash_token` of the whole plaintext, prefix included."""
        return hash_token(self._token)
