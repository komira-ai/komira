# =============================================================================
# totp.mojo — RFC 6238 time-based one-time codes over HMAC-SHA256, the secret
# and the `otpauth://` provisioning URI.
# =============================================================================
#
# A code is HOTP (RFC 4226) at the counter `floor(unix_seconds / 30)`:
# HMAC-SHA256(secret, the counter as 8 big-endian bytes) gives a 32-byte MAC;
# the low 4 bits of its last byte pick an offset; the 31-bit big-endian integer
# at that offset, modulo 10^6, is the code, zero-padded to 6 digits.
#
# HMAC-SHA256, not the RFC 4226 default HMAC-SHA1: `crypto` has HMAC-SHA256
# and no HMAC-SHA1, and authenticator apps honour `algorithm=SHA256` in the
# URI. The URI advertises exactly these parameters, so an app that reads it
# computes the same codes.
#
# `totp_verify` accepts the code of the current step or of one step either
# side, and nothing further. It records nothing: a code is accepted again
# anywhere inside its window. Time is the caller's `unix_seconds`; nothing here
# reads a clock.
# =============================================================================

from crypto import constant_time_eq_n, hmac_sha256, system_entropy
from encoding import base32_encode_nopad


comptime TOTP_DIGITS: Int = 6
"""The number of decimal digits in a code."""

comptime TOTP_STEP_SECONDS: Int64 = 30
"""The length of one time step."""

comptime TOTP_SKEW_STEPS: Int64 = 1
"""How many steps before and after the current one `totp_verify` accepts."""

comptime TOTP_SECRET_BYTES: Int = 20
"""The length of a secret `totp_secret_generate` makes (160 bits, the length
RFC 4226 section 4 recommends)."""


def _counter_bytes(counter: Int64) -> List[UInt8]:
    """The counter as 8 big-endian bytes, the HMAC message (RFC 4226 section
    5.1)."""
    var out = List[UInt8](length=8, fill=UInt8(0))
    var c = counter
    for i in range(8):
        out[7 - i] = UInt8(Int(c & Int64(0xFF)))
        c = c >> Int64(8)
    return out^


def _code_for_counter(secret: Span[UInt8, _], counter: Int64) -> String:
    """The zero-padded `TOTP_DIGITS`-digit HOTP code of `secret` at
    `counter`, over HMAC-SHA256 (RFC 4226 section 5.3 truncation)."""
    var message = _counter_bytes(counter)
    var mac = hmac_sha256(secret, Span(message))
    var offset = Int(mac[31] & UInt8(0x0F))
    var bin_code = (UInt32(Int(mac[offset])) & UInt32(0x7F)) << UInt32(24)
    bin_code = bin_code | (UInt32(Int(mac[offset + 1])) << UInt32(16))
    bin_code = bin_code | (UInt32(Int(mac[offset + 2])) << UInt32(8))
    bin_code = bin_code | UInt32(Int(mac[offset + 3]))
    var modulus: UInt32 = 1
    for _ in range(TOTP_DIGITS):
        modulus = modulus * UInt32(10)
    var digits = String(bin_code % modulus)
    var out = String()
    for _ in range(TOTP_DIGITS - digits.byte_length()):
        out += "0"
    out += digits
    return out^


def totp_generate(secret: Span[UInt8, _], unix_seconds: Int64) -> String:
    """The `TOTP_DIGITS`-digit code of `secret` at `unix_seconds`: the code of
    the counter `floor(unix_seconds / TOTP_STEP_SECONDS)`. The secret is the
    raw key bytes, of any length (HMAC hashes a key longer than 64 bytes)."""
    return _code_for_counter(secret, unix_seconds // TOTP_STEP_SECONDS)


def totp_verify(
    secret: Span[UInt8, _], code: String, unix_seconds: Int64
) -> Bool:
    """True when `code` is the code of `secret` at the step of `unix_seconds`
    or at up to `TOTP_SKEW_STEPS` steps before or after it. A step before
    counter 0 is never tried. The code must match exactly: a space, a sign or
    a missing leading zero makes it wrong. Every step of the window is
    compared, whether or not an earlier one matched."""
    var base = unix_seconds // TOTP_STEP_SECONDS
    var matched = False
    var d = -TOTP_SKEW_STEPS
    while d <= TOTP_SKEW_STEPS:
        var counter = base + d
        if counter >= 0:
            var expected = _code_for_counter(secret, counter)
            if constant_time_eq_n(expected.as_bytes(), code.as_bytes()):
                matched = True
        d += 1
    return matched


def totp_secret_generate() raises -> List[UInt8]:
    """A new secret: `TOTP_SECRET_BYTES` bytes from the system's
    cryptographic random source. Raises when that source fails."""
    var out = List[UInt8](length=TOTP_SECRET_BYTES, fill=UInt8(0))
    system_entropy(Span(out))
    return out^


def totp_secret_b32(secret: Span[UInt8, _]) -> String:
    """The secret as base32 without padding (RFC 4648 section 6, upper case):
    the form an authenticator app is given and the form a store keeps.
    `encoding.base32_decode` turns it back into bytes."""
    return base32_encode_nopad(secret)


def otpauth_uri(issuer: String, account: String, secret_b32: String) -> String:
    """The provisioning URI an authenticator app reads:
    `otpauth://totp/<issuer>%3A<account>?secret=<secret_b32>&issuer=<issuer>&algorithm=SHA256&digits=6&period=30`.
    The issuer and the account are percent-encoded byte by byte (every byte
    outside the RFC 3986 unreserved set becomes `%XX` in upper case);
    `secret_b32` is written as given."""
    var out = String("otpauth://totp/")
    out += _percent_encode(issuer)
    out += "%3A"
    out += _percent_encode(account)
    out += "?secret="
    out += secret_b32
    out += "&issuer="
    out += _percent_encode(issuer)
    out += "&algorithm=SHA256&digits="
    out += String(TOTP_DIGITS)
    out += "&period="
    out += String(TOTP_STEP_SECONDS)
    return out^


def _is_unreserved(c: UInt8) -> Bool:
    """RFC 3986 section 2.3: `A-Z a-z 0-9 - . _ ~`."""
    return (
        (c >= UInt8(ord("A")) and c <= UInt8(ord("Z")))
        or (c >= UInt8(ord("a")) and c <= UInt8(ord("z")))
        or (c >= UInt8(ord("0")) and c <= UInt8(ord("9")))
        or c == UInt8(ord("-"))
        or c == UInt8(ord("."))
        or c == UInt8(ord("_"))
        or c == UInt8(ord("~"))
    )


def _percent_encode(s: String) -> String:
    """Every byte of `s` outside the unreserved set as `%XX`, upper-case
    hex."""
    comptime hex_digits: StaticString = "0123456789ABCDEF"
    var out = String()
    var b = s.as_bytes()
    for i in range(len(b)):
        var c = b[i]
        if _is_unreserved(c):
            out += chr(Int(c))
        else:
            out += "%"
            out += chr(Int(hex_digits.as_bytes()[Int(c) >> 4]))
            out += chr(Int(hex_digits.as_bytes()[Int(c) & 0x0F]))
    return out^
