# unicode_norm

Unicode normalisation: NFKC, Unicode Normalization Form KC (UAX #15).

`nfkc(text)` gives the NFKC form of a text as UTF-8. It is byte for byte what
the Rust crate unicode-normalization 0.1.26 gives (`str::nfkc`), over that
crate's tables, which are Unicode 18.0.0's. Two texts that are the same
characters typed different ways have one NFKC form: an accent typed as one
precomposed letter or as a letter and a combining mark, a compatibility
character (a fullwidth letter, a ligature, a circled digit) or its plain form,
combining marks in either order. A login normalises a password with it before
the password is hashed, compared or measured, so the same password typed two
ways is one password.

NFKC does not fold case or remove accents: `Password` and `password`, or `é`
and `e`, stay different.

The package is pure: it reads no file, opens no connection and reads no clock.
Its tables are compiled in and searched in place; nothing is built or kept
between calls.

Every example below runs as a test when the package is built.

## Normalise a password

```mojo
from std.testing import assert_equal, assert_not_equal
from unicode_norm import nfkc

# "é" typed as one code point (U+00E9) and as "e" + U+0301 COMBINING ACUTE
# ACCENT: one form, the composed one.
var composed = nfkc("caf" + chr(0xE9))
var decomposed = nfkc("cafe" + chr(0x301))
assert_equal(composed, decomposed)
assert_equal(composed, "caf" + chr(0xE9))

# Compatibility characters take their plain form: fullwidth "ｐａｓｓ"
# (U+FF50 U+FF41 U+FF53 U+FF53) and the "fi" ligature U+FB01.
assert_equal(nfkc(chr(0xFF50) + chr(0xFF41) + chr(0xFF53) + chr(0xFF53)), "pass")
assert_equal(nfkc(chr(0xFB01) + "ne"), "fine")

# Case and accents are kept.
assert_not_equal(nfkc("Password"), nfkc("password"))
```

## Conformance

`tests/test_normalization_test_file.mojo` reads Unicode 18.0.0's
`NormalizationTest.txt`, pinned by sha256 and size in `third_party/unicode`:
the NFKC of each of the five columns of every line is the fourth column, and
every code point the file's part 1 does not list is its own NFKC. A later
Unicode version moves that pin and the tables together, from the tables of the
crate release that moves to it.

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/unicode_norm`, version 0.1.0 (`mopm.toml`). The library is `src/unicode_norm/`, its tests are `tests/`. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_held` | the coverage metrics this package holds at the 99% target, one per line (`line`, `branch`), read by the coverage gate |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package, run `buildrules mojo sync`, commit what it writes, and build `komira//src/unicode_norm:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.unicode_norm-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:unicode_norm` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
