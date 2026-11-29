# password

The stored form of a password and the policy a new password must meet. A
password is stored as one text value,
`pbkdf2_sha256$<iterations>$<salt hex>$<derived key hex>`: PBKDF2-HMAC-SHA256
(RFC 8018) with 600,000 rounds, a 16-byte random salt and a 32-byte derived
key. The plaintext is never stored. The package does no I/O; the salt comes
from the system entropy source.

Every example below runs as a test when the package is built.

## Hash and verify

`PasswordHash.create` hashes a new password with a fresh salt; `as_str` is the
value to store. At sign-in, `PasswordHash.from_encoded` wraps the stored value
and `verify` checks the presented password, comparing the derived keys in
constant time. The password is hashed as its UTF-8 bytes, as given: nothing is
trimmed or normalized.

```mojo
from password import PasswordHash
from std.testing import assert_false, assert_true

var stored = PasswordHash.create("correct horse battery staple").as_str()
var h = PasswordHash.from_encoded(stored)
assert_true(h.verify("correct horse battery staple"))
assert_false(h.verify("correct horse battery stapler"))
assert_true(stored.startswith("pbkdf2_sha256$600000$"))
```

The iteration count is read from the stored value, so raising
`PBKDF2_ITERATIONS` later still verifies a hash written at the old count, at
the old cost. A stored value that does not parse (another scheme, a field
missing or extra, an iteration count that is not a positive decimal number of
at most 18 digits, a salt or key of the wrong width or with a non-hex digit)
fails `verify`, answering False as a wrong password does. It never raises, so
a corrupt row is a failed sign-in and not a server error. Hex digits are read
in either case.

```mojo
from password import PasswordHash
from std.testing import assert_false

assert_false(PasswordHash.from_encoded("").verify(""))
assert_false(PasswordHash.from_encoded("pbkdf2_sha256$0$00$00").verify(""))
```

`PasswordHash.dummy()` is a fixed, well-formed value at the production
iteration count that no password matches. A sign-in that finds no account for
an email verifies the presented password against it, so an unknown email costs
the same work as a wrong password and the two cannot be told apart by timing.

## The policy

`check_password` answers whether a new password is acceptable, as a
`PasswordCheck`: `ok`, and when it is False the message to show. A password
must have at least `MIN_PASSWORD_LEN` (10) characters, counted in Unicode code
points, not UTF-8 bytes: five CJK characters are 15 bytes and are still five
characters. It must also not equal, ignoring ASCII case, any of twenty common
passwords that would pass the length floor (`password12`, `1234567890`,
`qwertyuiop` and the others in `password_policy.mojo`). Only equality is
refused, and case is folded for A to Z only.

```mojo
from password import check_password
from std.testing import assert_equal, assert_false, assert_true

assert_true(check_password("tangerine-lamp-44").ok)

var short = check_password("パスワード")
assert_false(short.ok)
assert_equal(short.message, "password must be at least 10 characters")

var common = check_password("QwertyUiop")
assert_false(common.ok)
assert_equal(
    common.message, "password is too common — choose a less-guessable password"
)
```

The length is checked first, so a short password gets the too-short message
whatever else it is.
