# login_tokens

Opaque bearer tokens for a login service, the one hash a store keeps of each,
and the 6-digit codes a person types from an email.

- `SessionToken`, `ApiKeyToken` and `InviteToken` are 32 random bytes written
  as 64 lowercase hex characters, behind a class prefix: none for a session,
  `ak_` (`API_KEY_PREFIX`) for an API key, `oi_` (`INVITE_PREFIX`) for an
  invite. `generate(entropy)` makes one; `as_str()` is the plaintext, handed to
  the caller once and never stored; `hashed()` is what a store keeps.
- `hash_token(token)` is that hash: the SHA-256 of the whole string, prefix
  included, as 64 lowercase hex characters. A store looks a presented bearer up
  by it. A stored hash is never a usable credential (presenting it looks up the
  hash of the hash), and the same bytes under two classes hash to two values,
  so the classes' hash spaces stay apart.
- `is_api_key(bearer)` is true when the bearer starts with `ak_`
  (case-sensitive), so a caller picks the store by the prefix alone, before any
  read.
- `generate_email_code(entropy)` is 6 decimal digits (`EMAIL_CODE_DIGITS`),
  leading zeros kept. Each digit is one random byte `b` as `b % 10`; a byte of
  250 or more is drawn again, so every digit comes from exactly 25 of the 250
  bytes kept and there is no modulo bias.
- Every generator draws from a `TokenEntropy`, a one-method trait
  (`draw(count)` returns exactly `count` random bytes). `SystemTokenEntropy` is
  the system CSPRNG (`crypto.system_entropy`); a test passes its own, to pin the
  bytes. A draw of another length is refused with
  `LoginTokenError: entropy returned N bytes, wanted M`, and a failed draw
  raises its own error; neither makes a token or a code.

The token types are not `Writable`: the plaintext is read only through
`as_str()`. The package stores nothing and reads no clock: binding an email
code to an email and a purpose, lifetimes and single use belong to the stores
that keep the hashes.

## Examples

A session token from the system CSPRNG, and what the store keeps of it:

```mojo module
from std.testing import assert_equal, assert_true
from login_tokens import SessionToken, SystemTokenEntropy, hash_token


def main() raises:
    var entropy = SystemTokenEntropy()
    var token = SessionToken.generate(entropy)
    assert_equal(token.as_str().byte_length(), 64)

    var stored = token.hashed()
    assert_true(stored != token.as_str())
    # A presented bearer is looked up by the same hash.
    assert_equal(hash_token(token.as_str()), stored)
    # The stored hash presented as a bearer finds nothing.
    assert_true(hash_token(stored) != stored)
```

An API key and an invite token are prefixed, the prefix is hashed with the
body, and the prefix alone routes a bearer:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from login_tokens import (
    API_KEY_PREFIX,
    INVITE_PREFIX,
    ApiKeyToken,
    InviteToken,
    SessionToken,
    SystemTokenEntropy,
    hash_token,
    is_api_key,
)


def main() raises:
    var entropy = SystemTokenEntropy()
    var key = ApiKeyToken.generate(entropy)
    assert_true(key.as_str().startswith(API_KEY_PREFIX))
    assert_equal(key.hashed(), hash_token(key.as_str()))
    assert_true(is_api_key(key.as_str()))

    var invite = InviteToken.generate(entropy)
    assert_true(invite.as_str().startswith(INVITE_PREFIX))
    assert_false(is_api_key(invite.as_str()))
    assert_false(is_api_key(SessionToken.generate(entropy).as_str()))
```

An email code from pinned bytes: 250 and 255 are drawn again, and `b % 10` of
each byte kept is a digit:

```mojo module
from std.testing import assert_equal
from login_tokens import TokenEntropy, generate_email_code


struct Pinned(TokenEntropy):
    var bytes: List[UInt8]
    var next: Int

    def __init__(out self, var bytes: List[UInt8]):
        self.bytes = bytes^
        self.next = 0

    def draw(mut self, count: Int) raises -> List[UInt8]:
        var out = List[UInt8]()
        for _ in range(count):
            out.append(self.bytes[self.next])
            self.next += 1
        return out^


def main() raises:
    var bytes: List[UInt8] = [250, 0, 13, 255, 249, 100, 37, 42]
    var entropy = Pinned(bytes^)
    assert_equal(generate_email_code(entropy), "039072")
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/login_tokens`, version 0.1.0 (`mopm.toml`). The library is `src/login_tokens/`, its tests are `tests/`. It depends on crypto, a sibling directory (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.crypto >=0.1,<0.2` as a dependency and holds none of that package's files: installing `login_tokens` installs it with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure; `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/login_tokens:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.login_tokens-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:login_tokens` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
