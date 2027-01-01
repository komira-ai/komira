# password

The stored forms of a password and the policy a new password must meet. A
password is stored as one text value: Argon2id in a PHC string (below), or
`pbkdf2_sha256$<iterations>$<salt hex>$<derived key hex>`: PBKDF2-HMAC-SHA256
(RFC 8018) with 600,000 rounds, a 16-byte random salt and a 32-byte derived
key. The plaintext is never stored. The package does no I/O; the salts come
from the system entropy source.

Every example below runs as a test when the package is built.

## Hash and verify

`PasswordHash.create` hashes a new password with a fresh salt; `as_str` is the
value to store. At sign-in, `PasswordHash.from_encoded` wraps the stored value
and `verify` checks the presented password, comparing the derived keys in
constant time. The password is hashed as its UTF-8 bytes, as given: nothing is
trimmed or normalized.

```mojo module
from password import PasswordHash
from std.testing import assert_false, assert_true


def main() raises:
    var stored = PasswordHash.create("correct horse battery staple").as_str()
    var h = PasswordHash.from_encoded(stored)
    assert_true(h.verify("correct horse battery staple"))
    assert_false(h.verify("correct horse battery stapler"))
    assert_true(stored.startswith("pbkdf2_sha256$600000$"))
```

The iteration count is read from the stored value, so raising
`PBKDF2_ITERATIONS` later still verifies a hash written at the old count, at
the old cost. Only a count from `MIN_STORED_ITERATIONS` (600,000) to
`MAX_STORED_ITERATIONS` (10,000,000) is read, so a row can neither make a check
nearly free nor make it cost more than that. `PBKDF2_ITERATIONS` is held inside
that range at compile time: a count outside it would make `create` write values
`verify` refuses, so any program that calls `create` or `dummy`, the package's
own tests among them, fails to compile with one. A stored value that does not
parse (another scheme, a field missing or extra, an iteration count outside
that range or not a decimal number, a salt or key of the wrong width or with a
non-hex digit) fails `verify`, answering False as a wrong password does. It never raises, so
a corrupt row is a failed sign-in and not a server error. Hex digits are read
in either case.

```mojo module
from password import PasswordHash
from std.testing import assert_false


def main() raises:
    assert_false(PasswordHash.from_encoded("").verify(""))
    assert_false(PasswordHash.from_encoded("pbkdf2_sha256$0$00$00").verify(""))
```

A password longer than `MAX_PASSWORD_BYTES` (1024 UTF-8 bytes) is refused
before any work: `create` raises and `verify` answers False, so no request can
choose how much a check costs. A password longer than 64 bytes is hashed once
before the derivation, which gives the key HMAC would use (RFC 2104) without
hashing it again on every round.

```mojo module
from password import MAX_PASSWORD_BYTES, PasswordHash
from std.testing import assert_false


def main() raises:
    var too_long = String("")
    for _ in range(MAX_PASSWORD_BYTES + 1):
        too_long += "a"
    assert_false(PasswordHash.dummy().verify(too_long))
```

`PasswordHash.dummy()` is a fixed, well-formed value at the production
iteration count that no password matches. A sign-in that finds no account for
an email verifies the presented password against it, so an unknown email costs
the same work as a wrong password and the two cannot be told apart by timing.
The dummy is written at `PBKDF2_ITERATIONS`. If that count is raised later,
rows written at the old, lower count verify faster than the dummy, so an
unknown email becomes slower than a wrong password for those accounts and the
timing tells them apart again until the old rows are rehashed at the new count.

## Argon2id: the PHC string

`Argon2idHash` is the second stored form, beside `PasswordHash`: Argon2id
(RFC 9106, version 0x13) in a PHC string,
`$argon2id$v=19$m=<KiB>,t=<passes>,p=<lanes>$<salt>$<tag>`, the form the Rust
`argon2` crate writes, with the salt and the tag in base64 without padding.
The computation is `crypto`'s `argon2id` (libsodium's Argon2); this package
writes and reads the text. `create` hashes a new password under an
`Argon2idCost` with a fresh 16-byte salt and a 32-byte tag. `verify` reads the
cost, the salt and the tag from the stored value and computes the tag again at
that cost, so a value written under any cost verifies, and `cost` gives that
cost back (to tell a value written under a weaker cost than today's). The tags
are compared in constant time.

```mojo module
from password import Argon2idCost, Argon2idHash
from std.testing import assert_equal, assert_false, assert_true


def main() raises:
    var cost = Argon2idCost(memory_kib=64, iterations=1, parallelism=1)
    var stored = Argon2idHash.create("correct horse battery staple", cost).as_str()
    assert_true(stored.startswith("$argon2id$v=19$m=64,t=1,p=1$"))
    var h = Argon2idHash.from_encoded(stored)
    assert_true(h.verify("correct horse battery staple"))
    assert_false(h.verify("correct horse battery stapler"))
    assert_equal(h.cost().value().memory_kib, 64)
```

A value the Rust `argon2` crate wrote verifies as it is, with one lane or
more:

```mojo module
from password import Argon2idHash
from std.testing import assert_true


def main() raises:
    var h = Argon2idHash.from_encoded(
        "$argon2id$v=19$m=64,t=3,p=2$Ns9JtxZ0JjtiK4yYXzqqmg"
        "$FW0F1UjRCCycEpItbpRBiPhuLwlLGIgZTKAsYLQmQFw"
    )
    assert_true(h.verify("tangerine-lamp-44"))
```

A stored value is read only when it is exactly that form: the algorithm
`argon2id`, the version 19, the costs in the order m, t, p as decimal numbers
without a leading zero, a salt of at most 64 bytes and a tag of 16 to 64 bytes
in canonical base64 without padding. A cost is read from 1 to
`ARGON2ID_MAX_ITERATIONS` (16) passes, 1 to `ARGON2ID_MAX_PARALLELISM` (16)
lanes and 8 KiB a lane to `ARGON2ID_MAX_MEMORY_KIB` (262,144 KiB), so a row can
neither ask for a computation the algorithm refuses nor make a check cost more
than that; `create` raises for a cost outside that range rather than write a
value `verify` would refuse. A value that does not parse, and one with a salt
under 8 bytes (libsodium refuses it), fails `verify`, answering False as a
wrong password does, and has no `cost`
when it does not parse. A password longer than `MAX_PASSWORD_BYTES` is refused
before any work, as for `PasswordHash`.

```mojo module
from password import (
    ARGON2ID_MAX_ITERATIONS,
    ARGON2ID_MAX_MEMORY_KIB,
    ARGON2ID_MAX_PARALLELISM,
    ARGON2ID_SALT_BYTES,
    ARGON2ID_TAG_BYTES,
    Argon2idCost,
    Argon2idHash,
)
from std.testing import assert_equal, assert_false, assert_raises


def main() raises:
    var h = Argon2idHash.from_encoded(
        "$argon2id$v=19$m=64,t=0,p=1$AAAAAAAAAAA$AAAAAAAAAAAAAAAAAAAAAA"
    )
    assert_false(h.verify(""))
    assert_false(Bool(h.cost()))

    var too_much = Argon2idCost(
        memory_kib=ARGON2ID_MAX_MEMORY_KIB,
        iterations=ARGON2ID_MAX_ITERATIONS + 1,
        parallelism=ARGON2ID_MAX_PARALLELISM,
    )
    with assert_raises():
        _ = Argon2idHash.create("correct horse battery staple", too_much)
    assert_equal(ARGON2ID_SALT_BYTES, 16)
    assert_equal(ARGON2ID_TAG_BYTES, 32)
```

## The policy

`check_password` answers whether a new password is acceptable, as a
`PasswordCheck`: `ok`, and when it is False the message to show. A password
must have at least `MIN_PASSWORD_LEN` (10) and at most `MAX_PASSWORD_LEN` (256)
characters, counted in Unicode code points, not UTF-8 bytes: five CJK
characters are 15 bytes and are still five characters. 256 code points are at
most 1024 bytes, so every password the policy accepts can be hashed. It must also not equal, ignoring ASCII case, any of twenty common
passwords that would pass the length floor (`password12`, `1234567890`,
`qwertyuiop` and the others in `password_policy.mojo`). Only equality is
refused, and case is folded for A to Z only.

```mojo module
from password import check_password
from std.testing import assert_equal, assert_false, assert_true


def main() raises:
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

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/password`, version 0.1.0 (`mopm.toml`). The library is `src/password/`, its tests are `tests/`. It depends on crypto and encoding, sibling directories (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.crypto >=0.1,<0.2` and `mojo-komira-ai.encoding >=0.1,<0.2` as dependencies and holds none of those packages' files: installing `password` installs them with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure; `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/password:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.password-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:password` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
