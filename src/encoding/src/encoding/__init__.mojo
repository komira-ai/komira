"""Binary-to-text encodings: base64, base64url, base32, hex, and PEM armor;
and `application/x-www-form-urlencoded`.

Pure Mojo, no dependencies. Every function takes and returns safe types:
`Span[UInt8]` (or `String`, or `List[FormPair]`) in, `String`,
`List[UInt8]` or `List[FormPair]` out.

| scheme | encode | decode |
|---|---|---|
| base64 (RFC 4648 section 4) | `base64_encode` (padded) | `base64_decode` (padding required) |
| base64url (RFC 4648 section 5) | `base64_url_encode` (padded), `base64_url_encode_nopad` (RFC 7515 section 2) | `base64_url_decode` (padded or not), `base64_url_decode_nopad` (padding rejected) |
| base32 (RFC 4648 section 6) | `base32_encode` (padded), `base32_encode_nopad` | `base32_decode` (either case, padded or not) |
| hex (RFC 4648 section 8) | `hex_encode` (lower case) | `hex_decode` (either case) |
| PEM (RFC 7468) | `pem_encode` (64-symbol lines) | `pem_decode` (first block, label required), `pem_label` |
| `application/x-www-form-urlencoded` (WHATWG URL Standard, section 5) | `form_urlencoded_encode` (`FormPair`s to text) | `form_urlencoded_decode` (lenient: never fails) |

PEM is armor around strict base64: `pem.mojo` states which whitespace and
surrounding text it accepts (RFC 7468 section 3 lax body, boundaries on
lines of their own, BEGIN and END labels equal) and refuses the rest with
`InvalidBoundary` or `LabelMismatch`, or the base64 error of the body, each
with a position in the PEM text and no byte of it.

The form encoding is the exception to what follows: `form_urlencoded.mojo`
decodes as the URL Standard and the Rust `form_urlencoded` crate do, keeping
a `%` that two hex digits do not follow and writing U+FFFD for bytes that are
not UTF-8, and it is not constant time.

Every other decoder is strict. It rejects, with a named error giving the
byte position (see `errors.mojo`): any byte outside the alphabet, INCLUDING
whitespace and line breaks (RFC 4648 section 3.3); `=` anywhere but the trailing padding; padding
that is missing where required, present where not allowed, or incomplete; a
symbol count no input encodes to; and non-zero unused bits in the last symbol
(RFC 4648 section 3.5), so every accepted input is the unique canonical encoding of
its output. Nothing is ever skipped. An error message never contains input
bytes.

Constant time, for every scheme but the form encoding. Decoding (and
encoding) does no table lookup and no branch on
the data: symbols map to values by arithmetic range checks, the way
BoringSSL's constant-time base64 decoder does, and validity is accumulated
into a mask that is tested once, after the whole input has been processed.
What the timing may reveal: the input length, the number of trailing `=`
(fixed by the length for valid input), the output length, and, for invalid
input, that it was invalid and where the first invalid byte is (the error
says so anyway). Limits: the guarantee is about this source code. The
compiler may in principle turn a mask select into a branch (there is no
value barrier in Mojo to prevent it), and the output buffer and its growth
are ordinary heap memory (a decoder that fails wipes the bytes it had
decoded through libc's `explicit_bzero`, `memset_s` on macOS, before the
error is raised, and `pem_decode` wipes its scratch copy of the base64 body
on every way out; the buffer a successful decode returns belongs to the
caller, who wipes it). Treat it as BoringSSL-level hygiene for keys and tokens, not as a
verified constant-time implementation.
"""

from .base64 import (
    base64_encode,
    base64_decode,
    base64_url_encode,
    base64_url_encode_nopad,
    base64_url_decode,
    base64_url_decode_nopad,
)
from .base32 import base32_encode, base32_encode_nopad, base32_decode
from .hex import hex_encode, hex_decode
from .pem import (
    pem_encode,
    pem_decode,
    pem_label,
    PEM_LABEL_CERTIFICATE,
    PEM_LABEL_PRIVATE_KEY,
    PEM_LABEL_ENCRYPTED_PRIVATE_KEY,
    PEM_LABEL_PUBLIC_KEY,
    PEM_LINE_SYMBOLS,
)
from .form_urlencoded import (
    FormPair,
    form_urlencoded_decode,
    form_urlencoded_encode,
)
from .errors import (
    INVALID_CHARACTER,
    INVALID_PADDING,
    INVALID_LENGTH,
    NON_CANONICAL,
    INVALID_BOUNDARY,
    LABEL_MISMATCH,
    error_kind,
)
