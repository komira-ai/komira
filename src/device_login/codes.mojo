# =============================================================================
# device_login/codes.mojo -- the codes and the refresh token a device login
#   hands out.
# =============================================================================
#
#   code            shape                                  who sees it
#   device code     64 lowercase hex characters (32 bytes) the device, to poll
#   user code       XXXX-XXXX from USER_CODE_ALPHABET      a person, to approve
#   refresh token   64 lowercase hex characters (32 bytes) the device, to renew
#
# A store keeps only `login_tokens.hash_token` of each (store.mojo).
#
# The user code is 8 characters from the 31 of USER_CODE_ALPHABET (A to Z and
# 2 to 9, without 0, O, 1, I or L, which a person misreads), with a hyphen
# after the fourth. Each character is drawn from one random byte. A byte of
# 248 or more is refused and another drawn, so the bytes kept, 0 to 247, map
# 8 to each character `byte % 31`: every character is as likely as any other
# (no modulo bias), and every one is reachable. A code is matched exactly as
# drawn, upper case and hyphen included (store.mojo).
#
# Every generator draws from a `login_tokens.TokenEntropy`, so a test pins the
# bytes and production passes the system CSPRNG. A draw of another length
# than asked raises ERR_ENTROPY_LENGTH; a failed draw raises the source's own
# error.
# =============================================================================

from crypto import hex_lower
from login_tokens import TOKEN_BYTES, TokenEntropy

from device_login.errors import ERR_ENTROPY_LENGTH

comptime USER_CODE_ALPHABET: StaticString = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
"""The characters of a user code."""
comptime USER_CODE_CHARS: Int = 8
"""The characters of a user code, the hyphen not counted."""
comptime _ALPHABET_SIZE: Int = 31
comptime _BYTE_CEILING: Int = 248
"""The first refused byte value: 248 is the largest multiple of 31 at most
256."""


def _draw[E: TokenEntropy](mut entropy: E, count: Int) raises -> List[UInt8]:
    """`count` bytes from `entropy`, or ERR_ENTROPY_LENGTH naming the two
    lengths when it returned another number."""
    var got = entropy.draw(count)
    if len(got) != count:
        raise Error(String(ERR_ENTROPY_LENGTH) + String(len(got)) + " for " + String(count))
    return got^


def _random_hex[E: TokenEntropy](mut entropy: E) raises -> String:
    var raw = _draw(entropy, TOKEN_BYTES)
    return hex_lower(Span[UInt8](raw))


def generate_device_code[E: TokenEntropy](mut entropy: E) raises -> String:
    """A new device code: 32 bytes of `entropy` as 64 lowercase hex
    characters."""
    return _random_hex(entropy)


def generate_refresh_token[E: TokenEntropy](mut entropy: E) raises -> String:
    """A new refresh token: 32 bytes of `entropy` as 64 lowercase hex
    characters."""
    return _random_hex(entropy)


def generate_user_code[E: TokenEntropy](mut entropy: E) raises -> String:
    """A new user code, `XXXX-XXXX`, one byte of `entropy` per draw. A byte
    of 248 or more is refused and drawn again."""
    var text = String(USER_CODE_ALPHABET)
    var alphabet = text.as_bytes()
    var out = String()
    var produced = 0
    while produced < USER_CODE_CHARS:
        var one = _draw(entropy, 1)
        var b = Int(one[0])
        if b >= _BYTE_CEILING:
            continue
        if produced == USER_CODE_CHARS // 2:
            out += "-"
        out += chr(Int(alphabet[b % _ALPHABET_SIZE]))
        produced += 1
    return out^
