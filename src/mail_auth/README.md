# mail_auth

Credential checks for a mail server (SMTP AUTH, RFC 4954, and IMAP LOGIN): a
trait that answers "is this password right for this user", a test/dev fixture
implementation of it, the decoders for the SASL PLAIN (RFC 4616) and LOGIN
payloads a client sends, and the cap on the line a client sends back after a
`334` challenge. The package does no I/O and keeps no clock; the server that
owns the connection calls it after the connection is on TLS.

Every example below runs as a test when the package is built.

## Verify a credential

A server holds anything that conforms to `MailAuthVerifier`. `TestAuthVerifier`
is a fixture for tests and local development. It stores unsalted SHA-256
digests, which are not a password hash, so it must not hold real credentials,
and no server wires it by default. A production verifier is a separate
`MailAuthVerifier` implementation over a slow, salted hash (argon2id or
scrypt), which this package does not provide yet.

The fixture still avoids timing leaks: it compares the digest of what the
client sent with `constant_time_eq_32`, so the comparison takes the same time
wherever the bytes first differ, and a prefix or a longer password is refused
like any other wrong one. An unknown user takes the same comparison, against
a decoy digest. A username is compared with `==`.

```mojo module
from mail_auth import TestAuthVerifier, MailAuthVerifier
from std.testing import assert_false, assert_true


def main() raises:
    var users = TestAuthVerifier()
    users.add_user("alice", "correct horse")
    assert_true(users.verify("alice", "correct horse"))
    assert_false(users.verify("alice", "correct hors"))  # a prefix
    assert_false(users.verify("alice", "correct horse!"))  # a longer password
    assert_false(users.verify("carol", "correct horse"))  # an unknown user
```

An implementation of the trait must not log the password; the Bool is the
only value that leaves `verify`.

## Decode a PLAIN or LOGIN reply

`decode_sasl_plain` takes the base64 text after `AUTH PLAIN` (or the
continuation line) and gives `SaslCredentials` (`authcid`, `password`) or
`None`. It refuses non-canonical base64, anything but exactly three
NUL-separated fields (an extra NUL is refused, not folded into the password),
an empty authcid or password, an authzid that is not empty and differs from
the authcid, and bytes that are not UTF-8. `SaslCredentials` has no printable
form.

The RFC 4954 empty initial response `=` is None, the same as the empty string
and any bad payload. The server treats `AUTH PLAIN =` and a bare `AUTH PLAIN`
as "send an empty `334` challenge" and passes the next line in; it does not
pass `=` to the decoder. The username is not checked for CR, LF or other
control characters, so do not log it raw.

```mojo module
from encoding import base64_encode
from mail_auth import decode_sasl_plain, decode_sasl_login
from std.testing import assert_equal, assert_false, assert_true


def main() raises:
    var raw = String("\0alice\0s3cret")
    var c = decode_sasl_plain(base64_encode(raw.as_bytes()))
    assert_equal(c.value().authcid, "alice")
    assert_equal(c.value().password, "s3cret")

    var other = String("bob\0alice\0s3cret")  # authzid differs from authcid
    assert_false(Bool(decode_sasl_plain(base64_encode(other.as_bytes()))))

    var l = decode_sasl_login(
        base64_encode(String("alice").as_bytes()),
        base64_encode(String("s3cret").as_bytes()),
    )
    assert_true(Bool(l))
```

`decode_sasl_login_value` decodes one reply (refusing non-canonical base64,
an empty value, a NUL and invalid UTF-8); `decode_sasl_login` decodes both and
gives `SaslCredentials`. A server sends `SASL_LOGIN_USERNAME_CHALLENGE` and
`SASL_LOGIN_PASSWORD_CHALLENGE` after `334 `.

## The continuation-line cap

RFC 4954 section 4 calls 12288 octets a sufficient line length and has a
server answer a line over its own buffer with `500` (enhanced status `5.5.6`).
`MAX_SASL_LINE_BYTES` is that number, counted without the CRLF (our choice; the
RFC does not say), and `sasl_line_within_cap(length)` is
true for a length from 0 to the cap (CRLF excluded). A server checks the
length of the line before it decodes it and answers a longer one with
`500 5.5.6`; the decoders also return None for a longer payload.

```mojo module
from mail_auth import MAX_SASL_LINE_BYTES, sasl_line_within_cap
from std.testing import assert_false, assert_true


def main() raises:
    assert_true(sasl_line_within_cap(MAX_SASL_LINE_BYTES))
    assert_false(sasl_line_within_cap(MAX_SASL_LINE_BYTES + 1))
```

## Limits

- No production verifier (no argon2id or scrypt one yet), no SCRAM, no OAUTHBEARER.
- No SASLprep (RFC 4013) normalisation of the username or password.
- The decoded byte buffers that held a password are not wiped.
- The fixture table is plaintext-derived data held in process memory; there
  is no persistence and no lockout or rate limit.

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/mail_auth`, version 0.1.0 (`mopm.toml`). The library is `src/mail_auth/`, its tests are `tests/`. It depends on crypto and encoding, sibling directories (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.crypto >=0.1,<0.2` and `mojo-komira-ai.encoding >=0.1,<0.2` as dependencies and holds none of those packages' files: installing `mail_auth` installs them with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/mail_auth:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.mail_auth-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:mail_auth` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
