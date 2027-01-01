# websocket

RFC 6455 on the server side: the opening handshake's checks and its accept
key, the frames a browser sends, and the frames a server answers with. It
reads only the bytes it is given: it opens no socket and reads no clock, so
the caller owns the connection, its receive buffer and its limits.

- `check_upgrade(head)` checks a request head (the request line and the
  header lines, CRLF-ended): `Upgrade` has the token `websocket`,
  `Connection` the token `upgrade` (both among others, in any case), the first
  `Sec-WebSocket-Version` is `13` and the first `Sec-WebSocket-Key` is 16
  bytes in base64. It returns a `WsUpgrade` whose `accept_key` is the
  `Sec-WebSocket-Accept` to answer with, or whose `refusal` names the first
  check that failed, in that order: `WsUpgradeRefusal.NO_UPGRADE`,
  `NO_CONNECTION_UPGRADE`, `BAD_VERSION`, `BAD_KEY`. The method and the path
  are the router's. `compute_accept_key(key)` is RFC 6455 section 4.2.2 over
  `crypto`'s SHA-1 and `encoding`'s base64; `header_value(head, name)`,
  `header_elements(value)` and `is_websocket_key(key)` are the readers the
  check uses.
- `decode_message(buf, limit)` reads a browser's message off the front of a
  receive buffer: masked, final text and binary messages of at most `limit`
  payload bytes, ping (answer it with `encode_pong` of its payload), pong
  (drop it) and close. A `WsMessageResult` says `WS_DECODE_FRAME` with the
  `message` and the bytes it `consumed`, `WS_DECODE_NEED_MORE`, or
  `WS_DECODE_ERROR` with a `WsRefusal`: `RESERVED_BIT`, `UNMASKED`,
  `FRAGMENTED` (a frame that is not final, or a continuation),
  `CONTROL_TOO_LONG` (over 125 bytes), `TOO_BIG` (over the limit, refused from
  the header before any payload arrives), `OPCODE_NOT_TAKEN`, or `NOT_UTF8`
  (a text message that is not UTF-8). A text message's body is its `text`;
  every other kind's is its `payload`.
- `decode_frame(buf)` decodes one client frame and unmasks it, refusing an
  RSV bit (`RESERVED_BIT`), an unmasked frame (`UNMASKED`) and a payload over
  `WS_MAX_PAYLOAD_BYTES`, 16 MiB (`TOO_BIG`). It returns every other frame as
  it arrived: fragments and reserved opcodes too, and payloads as opaque
  bytes. A relay that forwards frames uses it; a server that reads messages
  uses `decode_message`.
- `encode_frame(opcode, payload)`, `encode_text`, `encode_pong`,
  `encode_close()` and `encode_close_code(code, reason)` encode server frames:
  final, unmasked, the length in its shortest form. A close's reason is cut
  at a character's edge to the 123 bytes a close frame holds.
  `WS_CLOSE_NORMAL` (1000), `WS_CLOSE_PROTOCOL_ERROR` (1002) and
  `WS_CLOSE_TOO_BIG` (1009) are the statuses for a refusal's close.

No extension is negotiated, so no compressed frame is taken. Fragmented
messages are not reassembled. No pointer type appears in the public surface.

## Examples

An upgrade request checked, and answered with the accept key of RFC 6455's
example key:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from websocket import WsUpgradeRefusal, check_upgrade, compute_accept_key

var head = String(
    "GET /terminal HTTP/1.1\r\nHost: example.test\r\nUpgrade: websocket\r\n"
    "Connection: keep-alive, Upgrade\r\nSec-WebSocket-Version: 13\r\n"
    "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"
)
var upgrade = check_upgrade(head)
assert_true(not upgrade.refusal)
assert_equal(upgrade.accept_key, "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
assert_equal(upgrade.accept_key, compute_accept_key("dGhlIHNhbXBsZSBub25jZQ=="))

var old = check_upgrade(head.replace("Version: 13", "Version: 8"))
assert_true(old.refusal.value() == WsUpgradeRefusal.BAD_VERSION)
```

A browser's text message read (RFC 6455 section 5.7's masked "Hello"), a
message over the limit refused by name from its header alone, and the close
a server answers with:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from websocket import (
    WS_CLOSE_TOO_BIG, WS_DECODE_ERROR, WS_DECODE_FRAME, WS_OP_TEXT, WsRefusal,
    decode_message, encode_close_code,
)

var wire: List[UInt8] = [0x81, 0x85, 0x37, 0xFA, 0x21, 0x3D, 0x7F, 0x9F, 0x4D, 0x51, 0x58]
var read = decode_message(Span[UInt8](wire), 1024)
assert_equal(read.state, WS_DECODE_FRAME)
assert_equal(read.consumed, 11)
assert_equal(read.message.kind, WS_OP_TEXT)
assert_equal(read.message.text, "Hello")

# A binary message of 2000 bytes: its first two bytes say so, and that is enough.
var header: List[UInt8] = [0x82, 0x80 | 126, 0x07, 0xD0]
var big = decode_message(Span[UInt8](header), 1024)
assert_equal(big.state, WS_DECODE_ERROR)
assert_true(big.refusal.value() == WsRefusal.TOO_BIG)
assert_equal(String(big.refusal.value()), "TOO_BIG")

var close = encode_close_code(WS_CLOSE_TOO_BIG, "too big")
var want: List[UInt8] = [0x88, 0x09, 0x03, 0xF1, 0x74, 0x6F, 0x6F, 0x20, 0x62, 0x69, 0x67]
assert_true(close == want)
```

A relay's frame: decoded as it arrived, its payload opaque, and sent on as an
unmasked server frame:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from websocket import WS_DECODE_FRAME, WS_OP_TEXT, decode_frame, encode_frame, encode_pong

var wire: List[UInt8] = [0x81, 0x85, 0x37, 0xFA, 0x21, 0x3D, 0x7F, 0x9F, 0x4D, 0x51, 0x58]
var decoded = decode_frame(Span[UInt8](wire))
assert_equal(decoded.state, WS_DECODE_FRAME)
assert_true(decoded.frame.fin and decoded.frame.is_data())
var out = encode_frame(WS_OP_TEXT, Span[UInt8](decoded.frame.payload))
var hello: List[UInt8] = [0x81, 0x05, 0x48, 0x65, 0x6C, 0x6C, 0x6F]
assert_true(out == hello)
var pong: List[UInt8] = [0x8A, 0x05, 0x48, 0x65, 0x6C, 0x6C, 0x6F]
assert_true(encode_pong(Span[UInt8](decoded.frame.payload)) == pong)
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/websocket`, version 0.1.0 (`mopm.toml`). The library is `src/websocket/`, its tests are `tests/`. It depends on crypto and encoding, sibling directories (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.crypto >=0.1,<0.2` and `mojo-komira-ai.encoding >=0.1,<0.2` as dependencies and holds none of those packages' files: installing `websocket` installs them with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/websocket:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.websocket-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:websocket` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
