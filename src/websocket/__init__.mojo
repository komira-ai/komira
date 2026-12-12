"""`websocket`: RFC 6455, server side. It reads only the bytes it is given:
no socket and no clock, so the caller owns the connection and its buffers.

The modules:
- `frame`: the frame codec. `decode_frame` decodes one client frame off the
  front of a receive buffer and unmasks it, refusing an RSV bit, an unmasked
  frame and a payload over `WS_MAX_PAYLOAD_BYTES`, and returns every other
  frame as it arrived (fragments and reserved opcodes too, payloads opaque).
  `encode_frame`, `encode_text`, `encode_pong`, `encode_close` and
  `encode_close_code` encode server frames unmasked with FIN set, a close's
  reason cut at a character's edge to the 123 bytes a close frame holds.
- `message`: `decode_message`, a browser's whole messages: masked, final text
  (checked UTF-8) and binary messages of at most the caller's limit, ping,
  pong and close. A fragment, a control frame over 125 bytes, an opcode not
  taken and text that is not UTF-8 are refused too, and a message over the
  limit is refused from its header.
- `handshake`: `check_upgrade`, the opening handshake's checks, and
  `compute_accept_key` (over `crypto.sha1` and `encoding.base64_encode`), with
  the readers of a request head's headers they use.

Every refusal is named: `WsRefusal` for frames and messages,
`WsUpgradeRefusal` for the handshake. No pointer type appears in the public
surface.
"""

from .frame import (
    WS_CLOSE_NORMAL,
    WS_CLOSE_PROTOCOL_ERROR,
    WS_CLOSE_TOO_BIG,
    WS_DECODE_ERROR,
    WS_DECODE_FRAME,
    WS_DECODE_NEED_MORE,
    WS_MAX_CONTROL_BYTES,
    WS_MAX_PAYLOAD_BYTES,
    WS_OP_BINARY,
    WS_OP_CLOSE,
    WS_OP_CONTINUATION,
    WS_OP_PING,
    WS_OP_PONG,
    WS_OP_TEXT,
    WsDecodeResult,
    WsFrame,
    WsRefusal,
    decode_frame,
    encode_close,
    encode_close_code,
    encode_frame,
    encode_pong,
    encode_text,
)
from .handshake import (
    WsUpgrade,
    WsUpgradeRefusal,
    check_upgrade,
    compute_accept_key,
    header_elements,
    header_value,
    is_websocket_key,
)
from .message import WsMessage, WsMessageResult, decode_message
