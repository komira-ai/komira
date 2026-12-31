# totp

Second-factor codes for a login service: RFC 6238 time-based one-time codes
over HMAC-SHA256, the `otpauth://` URI an authenticator app reads, and
single-use recovery codes that a store keeps only as hashes. The package reads
no clock, keeps no state and does no I/O: the caller passes the time, and its
store keeps the secret and the hashes.

Every example below runs as a test when the package is built.

## Codes

A code is 6 digits, one per 30-second step: the HOTP code (RFC 4226) of the
step number `floor(unix_seconds / 30)`, computed with HMAC-SHA256.
`totp_verify` accepts the code of the current step or of one step either side,
so a code typed near the end of its step, or on a device whose clock is a
little off, still works; a code two steps away does not. The code must match
exactly: a dropped leading zero, a space or a seventh digit makes it wrong.

`totp_verify` records nothing, so a code is accepted again for as long as it is
inside the window (up to 90 seconds). A caller that must refuse a replay stores
the last step it accepted.

HMAC-SHA256, not RFC 4226's HMAC-SHA1, because `crypto` has HMAC-SHA256 and
no HMAC-SHA1. Authenticator apps compute SHA-256 codes when the URI says
`algorithm=SHA256`, which `otpauth_uri` always does.

These are RFC 6238 appendix B's SHA-256 values for its 32-byte seed. The
appendix gives 8 digits; a 6-digit code is their last six.

```mojo
from std.testing import assert_equal, assert_false, assert_true
from totp import totp_generate, totp_verify

var seed = List[UInt8]()
seed.extend(Span(String("12345678901234567890123456789012").as_bytes()))

assert_equal(totp_generate(Span(seed), Int64(59)), "119246")  # 46119246
assert_equal(totp_generate(Span(seed), Int64(1111111109)), "084774")  # 68084774

var now = Int64(1111111111)
assert_true(totp_verify(Span(seed), totp_generate(Span(seed), now), now))
assert_true(totp_verify(Span(seed), totp_generate(Span(seed), now - 30), now))
assert_true(totp_verify(Span(seed), totp_generate(Span(seed), now + 30), now))
assert_false(totp_verify(Span(seed), totp_generate(Span(seed), now + 60), now))
assert_false(totp_verify(Span(seed), "84774", now))  # the leading zero dropped
```

## Enrolling an authenticator app

`totp_secret_generate` gives 20 bytes from the system's cryptographic random
source. `totp_secret_b32` writes them as base32 without padding, the form the
app is given and the form to store; `encoding.base32_decode` turns it back
into the bytes `totp_verify` takes. `otpauth_uri` builds the URI to show as a
QR code. The label is `issuer:account`, and both are percent-encoded.

```mojo
from std.testing import assert_equal, assert_true
from encoding import base32_decode
from totp import otpauth_uri, totp_generate, totp_secret_b32, totp_secret_generate, totp_verify

var secret = totp_secret_generate()
var stored = totp_secret_b32(Span(secret))
assert_equal(stored.byte_length(), 32)

assert_equal(
    otpauth_uri("Example", "alice@example.com", "JBSWY3DPEHPK3PXP"),
    "otpauth://totp/Example%3Aalice%40example.com?secret=JBSWY3DPEHPK3PXP"
    "&issuer=Example&algorithm=SHA256&digits=6&period=30",
)

# Later: the person types the code their app shows.
var key = base32_decode(stored)
var now = Int64(1800000000)
assert_true(totp_verify(Span(key), totp_generate(Span(secret), now), now))
```

## Recovery codes

A set is 10 codes, each 10 random bytes written as 20 lower-case hex
characters. Show them to the person once and store only
`recovery_hashes_json(codes)`, a JSON array of each code's SHA-256 in hex.
`recovery_code_consume(stored, code)` gives the array without that code's
hash, which the caller writes back in place of the old one, or `None` when the
code is not in the set. So each code works once. The code is hashed exactly as
typed: upper-case hex, spaces or dashes make it a different code.
`recovery_codes_from_bytes` makes a set from 100 given bytes, for a caller that
supplies its own random source; `recovery_codes_generate` uses the system's.

```mojo
from std.testing import assert_equal, assert_false, assert_true
from totp import recovery_code_consume, recovery_codes_generate, recovery_hashes_json

var codes = recovery_codes_generate()
assert_equal(len(codes), 10)
assert_equal(codes[0].byte_length(), 20)

var stored = recovery_hashes_json(codes)
assert_true(stored.find(codes[0]).or_else(-1) < 0)  # no code in plaintext

var after = recovery_code_consume(stored, codes[0])
assert_true(Bool(after))
stored = after.value()
assert_false(Bool(recovery_code_consume(stored, codes[0])))  # used once
assert_true(Bool(recovery_code_consume(stored, codes[1])))
```

## What it does not do

It does not store anything, decide which factor a person has, or count failed
attempts; those are the store's and the service's. It has no HMAC-SHA1 codes
and no parameters other than 6 digits and 30 seconds.
