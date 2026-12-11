# encoding

Binary-to-text encodings in pure Mojo, with no dependencies: base64 and
base64url (RFC 4648 sections 4 and 5), base32 (section 6), hex (section 8),
and PEM armor (RFC 7468); and `application/x-www-form-urlencoded`, by the
WHATWG URL Standard.

Encoders take bytes (`Span[UInt8]`) and return a `String`. Decoders take a
`String` or bytes and return `List[UInt8]`. Decoding is strict: a byte
outside the alphabet (whitespace included), misplaced or missing padding, a
length no input encodes to, or non-zero unused bits in the last symbol is
refused with a named error that gives the byte position. Decoding runs in
constant time with respect to the data; the package docstring states the
limits of that claim. The form encoding is the exception to this paragraph:
it works on `FormPair`s, its decoder is lenient and never fails, and it is
not constant time (see "Forms" below).

Every example below runs as a test when the package is built, so it cannot
go stale.

## Round trips

```mojo
from encoding import base32_decode, base32_encode, base64_decode, base64_encode, hex_decode, hex_encode
from std.testing import assert_equal

var data = "foobar".as_bytes()
assert_equal(base64_encode(data), "Zm9vYmFy")
assert_equal(base32_encode(data), "MZXW6YTBOI======")
assert_equal(hex_encode(data), "666f6f626172")

assert_equal(String(unsafe_from_utf8=base64_decode("Zm9vYmFy")), "foobar")
assert_equal(String(unsafe_from_utf8=base32_decode("MZXW6YTBOI======")), "foobar")
assert_equal(String(unsafe_from_utf8=hex_decode("666F6F626172")), "foobar")  # either case
```

## base64url, padded or not

`base64_url_encode_nopad` is the form JWTs and JWKs use (RFC 7515 section 2).
`base64_url_decode` accepts either form; `base64_url_decode_nopad` refuses
padding.

```mojo
from encoding import base64_url_decode, base64_url_decode_nopad, base64_url_encode, base64_url_encode_nopad
from std.testing import assert_equal

var key: List[UInt8] = [0xFB, 0xFF]
assert_equal(base64_url_encode(key), "-_8=")
assert_equal(base64_url_encode_nopad(key), "-_8")
assert_equal(base64_url_decode("-_8="), key)
assert_equal(base64_url_decode("-_8"), key)
assert_equal(base64_url_decode_nopad("-_8"), key)
```

## PEM

`pem_encode` wraps the base64 body at 64 symbols a line. `pem_label` reads the
label of the first block, and `pem_decode` returns its bytes only when the
label is the one you ask for.

```mojo
from encoding import LABEL_MISMATCH, PEM_LABEL_CERTIFICATE, PEM_LABEL_PRIVATE_KEY, error_kind, pem_decode, pem_encode, pem_label
from std.testing import assert_equal, assert_true

var der: List[UInt8] = [0x30, 0x03, 0x02, 0x01, 0x07]
var pem = pem_encode(PEM_LABEL_CERTIFICATE, der)
assert_equal(pem, "-----BEGIN CERTIFICATE-----\nMAMCAQc=\n-----END CERTIFICATE-----\n")
assert_equal(pem_label(pem), "CERTIFICATE")
assert_equal(pem_decode(pem, PEM_LABEL_CERTIFICATE), der)

var refused = False
try:
    _ = pem_decode(pem, PEM_LABEL_PRIVATE_KEY)
except e:
    refused = True
    assert_equal(error_kind(e), LABEL_MISMATCH)
assert_true(refused)
```

## Forms: `application/x-www-form-urlencoded`

`form_urlencoded_encode` writes `FormPair`s as the WHATWG URL Standard's
serializer does: a space is `+`, ASCII letters, digits and `*-._` are kept,
and every other byte of the UTF-8 is `%XX` in upper case. This is the query
of a URL and the body of an HTML form.

`form_urlencoded_decode` reads a query string or a form body, from a `String`
or from bytes, as the URL Standard's parser and the Rust `form_urlencoded`
crate do. It never fails: empty pieces are skipped, a repeated name is kept,
a `%` that two hex digits do not follow stays as it is, and bytes that are
not UTF-8 become U+FFFD, one for each ill-formed subsequence. It is not
constant time, and it sets no length limit; a caller that needs one sets it
on its input.

```mojo
from encoding import FormPair, form_urlencoded_decode, form_urlencoded_encode
from std.testing import assert_equal, assert_true

var pairs: List[FormPair] = [
    FormPair("redirect_uri", "https://example.com/cb"),
    FormPair("q", "a b+é"),
]
assert_equal(
    form_urlencoded_encode(pairs),
    "redirect_uri=https%3A%2F%2Fexample.com%2Fcb&q=a+b%2B%C3%A9",
)

var got = form_urlencoded_decode("q=1&&q=2&bad=%zz&utf8=%E2%82")
assert_equal(len(got), 4)
assert_true(got[0] == FormPair("q", "1"))
assert_true(got[1] == FormPair("q", "2"))
assert_true(got[2] == FormPair("bad", "%zz"))
assert_true(got[3] == FormPair("utf8", "�"))
```

## Errors

A decoder raises an `Error` whose message starts with
`encoding.<Kind>:`. `error_kind` returns the kind, or `""` for any
other error. The message names the function and the zero-based byte
position, and never contains a byte of the input, because the input is often
a key or a token and error messages end up in logs.

```mojo
from encoding import INVALID_CHARACTER, base64_decode, error_kind
from std.testing import assert_equal, assert_true

var refused = False
try:
    _ = base64_decode("Zm9v YmFy")  # a space is not in the alphabet
except e:
    refused = True
    assert_equal(error_kind(e), INVALID_CHARACTER)
    assert_equal(
        String(e),
        "encoding.InvalidCharacter: base64_decode: byte is not in the alphabet at position 4",
    )
assert_true(refused)
```

The kinds are `InvalidCharacter`, `InvalidPadding`, `InvalidLength`,
`NonCanonical` (non-zero unused bits, RFC 4648 section 3.5),
`InvalidBoundary` and `LabelMismatch` (PEM). Each is exported as a constant
(`INVALID_CHARACTER`, ...).

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `encoding`, version 0.1.0
(`mopm.toml`). The library is `src/encoding/`, its tests are `tests/`. The package has no native archive:
its one call into C, `wipe_bytes` in `codec.mojo`, zeroes decoded secret bytes through `explicit_bzero` (`memset_s`
on macOS), and both are in the C library every Mojo program links. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, where the library and its tests are |
| `mopm.lock` | what `mopm lock` writes (with no registry reachable); the package has no dependencies, so it pins the toolchain only |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses (written by hand) |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure (the branches are the compiler's IR decisions of the library's sources, `:coverage[branches]`); `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source,
a test, `mopm.toml`, `mopm.lock` or `mopm-toolchain.toml`, run `buildrules mojo sync`, commit what it
writes, and build `komira//src/encoding:lib` on the farm. (The sync writes the toolchain pins,
`mojo_pins.bzl` and `mopm_pins.bzl`, to the directory the `[cells] toolchains` line of `.buckconfig` names:
`tools/build/cells/toolchains/` here.)

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package
(`mojo-komira-ai.encoding-0.1.0-mojo1.1.0_0.conda`), which therefore exists only once the tests have passed.
Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:encoding` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). It also compiles and runs the
README's examples above (`[tests][readme]`) against `:lib`, which `:lib` does not do; the tests are not run again.
