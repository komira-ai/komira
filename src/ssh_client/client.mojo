# =============================================================================
# ssh_client/client.mojo — one SSH connection to a host's `sshd`, from the
# identification line to an open shell, over bytes the caller carries.
# =============================================================================
#
# `SshClient` does no I/O. The caller hands it what the server sent
# (`receive`) and writes out what it gives (`outgoing`): the same client
# runs over a tunnel, a socket or a captured session. In order, it:
#
#   1. sends its identification and its KEXINIT, and reads the server's
#      identification (lines before it are passed over) and KEXINIT, refused
#      by name when it offers none of the one key exchange, host key type,
#      cipher or compression the client speaks (kex.mojo);
#   2. sends its X25519 value, and reads the server's reply: the host's
#      signature over the exchange hash must verify, and the host key's
#      `SHA256:` fingerprint must be one of the pins, before anything past
#      the key exchange is sent;
#   3. after NEWKEYS each way, asks for `ssh-userauth` and logs in as the
#      login's user with its certificate (`publickey`, signed over the session
#      id at once, with no query first);
#   4. opens one session channel, asks for a pty (`xterm-256color`, the size
#      given, no terminal modes) and a shell, each with a reply wanted.
#
# The shell is then open: `send` carries the operator's input within the
# host's window, `output` hands over what the shell wrote (standard output
# and standard error) and opens the window again, `resize` tells the new
# size, and `shell_ended` says the host sent end of file or closed the
# channel (the client answers a close with its own). `close` sends a
# disconnect.
#
# The host may send, at any point after the login, debug and ignore
# messages, global requests (answered with a failure when a reply is
# wanted), and on the channel window adjustments, data, end of file,
# requests (answered with a failure when a reply is wanted) and a close.
# Anything else, a second key exchange or a disconnect, stops the client
# with its refusal; once stopped it takes nothing more.
#
# Bounded: one server packet is at most `MAX_PACKET` bytes; the shell's
# output the client holds is at most `WINDOW` bytes, the window it grants;
# `send` takes no input that would leave more than `MAX_PENDING` bytes to
# write out, the packets' framing counted.
# =============================================================================

from crypto.zeroize import zeroize_inline_array, zeroize_list
from ssh_keys import CERTIFICATE_TYPE, fingerprint

from ssh_client.error import SshClientError, SshClientRefusal
from ssh_client.kex import (
    _check_server_kexinit,
    _client_ephemeral,
    _client_kexinit,
    _direction_keys,
    _exchange_hash,
    _mpint_of,
    _read_ecdh_reply,
    _shared_secret,
    _verify_host_signature,
)
from ssh_client.login import ClientRandom, ShellLogin
from ssh_client.packet import (
    _GcmDirection,
    _check_length,
    _padding,
    _payload_of,
    _plain_packet,
    _read_length,
)
from ssh_client.wire import (
    _MSG_CHANNEL_CLOSE,
    _MSG_CHANNEL_DATA,
    _MSG_CHANNEL_EOF,
    _MSG_CHANNEL_EXTENDED_DATA,
    _MSG_CHANNEL_FAILURE,
    _MSG_CHANNEL_OPEN,
    _MSG_CHANNEL_OPEN_CONFIRMATION,
    _MSG_CHANNEL_OPEN_FAILURE,
    _MSG_CHANNEL_REQUEST,
    _MSG_CHANNEL_SUCCESS,
    _MSG_CHANNEL_WINDOW_ADJUST,
    _MSG_DEBUG,
    _MSG_DISCONNECT,
    _MSG_GLOBAL_REQUEST,
    _MSG_IGNORE,
    _MSG_KEX_ECDH_INIT,
    _MSG_KEX_ECDH_REPLY,
    _MSG_KEXINIT,
    _MSG_NEWKEYS,
    _MSG_REQUEST_FAILURE,
    _MSG_SERVICE_ACCEPT,
    _MSG_SERVICE_REQUEST,
    _MSG_USERAUTH_BANNER,
    _MSG_USERAUTH_FAILURE,
    _MSG_USERAUTH_REQUEST,
    _MSG_USERAUTH_SUCCESS,
    _Reader,
    _is_text,
    _list_of,
    _put_bool,
    _put_string,
    _put_text,
    _put_u32,
)

comptime TERM = "xterm-256color"
"""The terminal type the pty is asked for."""

comptime WINDOW = 2097152
"""The window the client grants the host's channel: the most bytes of the
shell's output it holds before `output` takes them (OpenSSH's own session
window)."""

comptime MAX_DATA = 32768
"""The most bytes of one channel data message, each way."""

comptime MAX_PENDING = 262144
"""The most bytes the client holds for the caller to write out once `send`
has added the operator's input: input that would hold more waits."""

comptime _MAX_LINE = 255
"""The longest line the client reads before and as the server's
identification, its CR LF included (RFC 4253 section 4.2)."""

comptime _MAX_LINES = 50
"""The most lines the client passes over before the server's
identification."""

comptime _MAX_WINDOW = 4294967295

comptime _SERVICE = "ssh-userauth"
comptime _CONNECTION = "ssh-connection"
comptime _PUBLICKEY = "publickey"
comptime _SESSION = "session"
comptime _DISCONNECT_BY_APPLICATION: UInt32 = 11

# The states, in the order a connection goes through them.
comptime _IDENTIFICATION = 0
comptime _KEXINIT = 1
comptime _ECDH = 2
comptime _NEWKEYS = 3
comptime _SERVICE_WAIT = 4
comptime _AUTH = 5
comptime _CHANNEL = 6
comptime _PTY = 7
comptime _SHELL = 8
comptime _OPEN = 9
comptime _ENDED = 10
comptime _STOPPED = 11


def _refuse(refusal: SshClientRefusal, message: String) -> SshClientError:
    return SshClientError(refusal, message.copy())


def _unexpected() -> SshClientError:
    return _refuse(
        SshClientRefusal.BAD_PACKET, "a message the client does not expect here"
    )


def _check_software(software: String) raises SshClientError:
    """The software name of the identification line: 1 to 245 bytes of
    visible US-ASCII, so that the line with `SSH-2.0-` and CR LF is at most
    255 bytes (RFC 4253 section 4.2)."""
    if software.byte_length() == 0 or software.byte_length() > _MAX_LINE - 10:
        raise _refuse(
            SshClientRefusal.BAD_CONFIG,
            "a software name that is empty or longer than 245 bytes",
        )
    for b in software.as_bytes():
        if b < 0x21 or b > 0x7E:
            raise _refuse(
                SshClientRefusal.BAD_CONFIG,
                "a software name with a byte that is not visible US-ASCII",
            )


def _check_pins(pins: List[String]) raises SshClientError:
    """At least one pin, each a `SHA256:` fingerprint as `ssh-keygen -l`
    prints it (`SHA256:` and 43 characters of unpadded base64)."""
    if len(pins) == 0:
        raise _refuse(SshClientRefusal.BAD_CONFIG, "no pinned host key")
    for ref pin in pins:
        if pin.byte_length() != 50 or not pin.startswith("SHA256:"):
            raise _refuse(
                SshClientRefusal.BAD_CONFIG,
                "a pin that is not a SHA256: fingerprint",
            )


struct SshClient(Movable):
    """One SSH connection that opens a shell on a host, over bytes the caller
    carries both ways. See the module header for its steps and bounds."""

    var _state: Int
    var _out: List[UInt8]
    var _in: List[UInt8]
    var _client_id: List[UInt8]
    var _server_id: List[UInt8]
    var _lines: Int
    var _client_kexinit: List[UInt8]
    var _server_kexinit: List[UInt8]
    var _pins: List[String]
    var _login: ShellLogin
    var _random: ClientRandom
    var _session_id: Array[UInt8, 32]
    var _sealer: _GcmDirection
    var _opener: _GcmDirection
    var _sealing: Bool
    var _opening: Bool
    var _columns: UInt32
    var _rows: UInt32
    var _remote_channel: UInt32
    var _remote_window: Int
    var _remote_max: Int
    var _local_window: Int
    var _consumed: Int
    var _screen: List[UInt8]
    var _eof: Bool
    var _closed: Bool

    def __init__(
        out self,
        software: String,
        var pins: List[String],
        var login: ShellLogin,
        columns: UInt32,
        rows: UInt32,
        var random: ClientRandom,
    ) raises SshClientError:
        """A client that identifies as `SSH-2.0-<software>`, trusts a host
        whose key's fingerprint is one of `pins`, logs in with `login`, asks
        for a pty of `columns` by `rows` and draws nothing itself: `random`
        is the cookie and the ephemeral secret. Its identification and KEXINIT
        are ready in `outgoing` at once. Refused (`BAD_CONFIG`) for a software
        name or a pin `_check_software` and `_check_pins` refuse."""
        _check_software(software)
        _check_pins(pins)
        var identification = String("SSH-2.0-", software)
        var client_id = List[UInt8](capacity=identification.byte_length())
        for b in identification.as_bytes():
            client_id.append(b)
        self._client_id = client_id^
        self._client_kexinit = _client_kexinit(random.cookie())
        self._state = _IDENTIFICATION
        self._out = List[UInt8](capacity=512)
        self._in = List[UInt8]()
        self._server_id = List[UInt8]()
        self._lines = 0
        self._server_kexinit = List[UInt8]()
        self._pins = pins^
        self._login = login^
        self._random = random^
        self._session_id = Array[UInt8, 32](fill=UInt8(0))
        self._sealer = _GcmDirection(
            Array[UInt8, 32](fill=UInt8(0)), Array[UInt8, 12](fill=UInt8(0))
        )
        self._opener = _GcmDirection(
            Array[UInt8, 32](fill=UInt8(0)), Array[UInt8, 12](fill=UInt8(0))
        )
        self._sealing = False
        self._opening = False
        self._columns = columns
        self._rows = rows
        self._remote_channel = 0
        self._remote_window = 0
        self._remote_max = 0
        self._local_window = WINDOW
        self._consumed = 0
        self._screen = List[UInt8]()
        self._eof = False
        self._closed = False
        for b in identification.as_bytes():
            self._out.append(b)
        self._out.append(0x0D)
        self._out.append(0x0A)
        var packet = _plain_packet(Span(self._client_kexinit))
        for b in packet:
            self._out.append(b)

    # --- what the caller calls ----------------------------------------------

    def outgoing(mut self) -> List[UInt8]:
        """The bytes to write to the server, taken: the next call gives only
        what came after."""
        var taken = List[UInt8]()
        swap(taken, self._out)
        return taken^

    def receive(mut self, bytes: Span[UInt8, _]) raises SshClientError:
        """Takes `bytes` the server sent, in any pieces, and acts on every
        whole packet among what it holds. A refusal stops the client: the
        call raises it, and every later `receive`, `send` and `resize` raises
        `CLOSED`."""
        if self._state == _STOPPED:
            raise _refuse(SshClientRefusal.CLOSED, "the client has stopped")
        for b in bytes:
            self._in.append(b)
        try:
            self._advance()
        except e:
            self._stop()
            raise e^

    def is_open(self) -> Bool:
        """Whether the shell is open: the host answered the shell request and
        has not closed the channel."""
        return self._state == _OPEN

    def shell_ended(self) -> Bool:
        """Whether the host has ended the shell: it sent end of file or closed
        the channel."""
        return self._eof or self._closed

    def output(mut self) raises SshClientError -> List[UInt8]:
        """The shell's output (its standard output and standard error, in the
        order they came), taken. Once half the window has been taken, the
        host is given it back."""
        var taken = List[UInt8]()
        swap(taken, self._screen)
        self._consumed += len(taken)
        # Data arrives only once the pty is asked for; once the host closed
        # the channel or the client stopped, nothing more is sent.
        if self._consumed >= WINDOW // 2 and self._state <= _OPEN:
            var payload = self._channel_header(_MSG_CHANNEL_WINDOW_ADJUST)
            _put_u32(payload, UInt32(self._consumed))
            self._local_window += self._consumed
            self._consumed = 0
            self._send(Span(payload))
        return taken^

    def send(mut self, data: Span[UInt8, _]) raises SshClientError -> Int:
        """Sends the first bytes of `data` as the operator's input, as many as
        the host's window and `MAX_PENDING` allow, and says how many. Before
        the shell is open nothing is taken (0). Raises `CLOSED` once the host
        closed the channel or the client stopped."""
        if self._state > _OPEN:
            raise _refuse(SshClientRefusal.CLOSED, "the shell is closed")
        if self._state != _OPEN:
            return 0
        var n = min(len(data), self._remote_window)
        var piece = min(self._remote_max, MAX_DATA)
        var at = 0
        while at < n:
            var end = min(at + piece, n)
            # The sealed packet: the length, the padding length, the message
            # number, the channel and the data's length, the data, the
            # padding and the tag. A piece that would hold more than
            # MAX_PENDING bytes to write out waits.
            var unpadded = 1 + 9 + (end - at)
            if len(self._out) + 4 + unpadded + _padding(unpadded, 16) + 16 > MAX_PENDING:
                break
            var payload = self._channel_header(_MSG_CHANNEL_DATA)
            _put_string(payload, data[at:end])
            self._send(Span(payload))
            at = end
        self._remote_window -= at
        return at

    def resize(mut self, columns: UInt32, rows: UInt32) raises SshClientError:
        """Tells the host the terminal is now `columns` by `rows`. Before the
        pty is asked for, the new size is the one asked for. Raises `CLOSED`
        once the host closed the channel or the client stopped."""
        if self._state > _OPEN:
            raise _refuse(SshClientRefusal.CLOSED, "the shell is closed")
        self._columns = columns
        self._rows = rows
        if self._state < _PTY:
            return
        var payload = self._channel_header(_MSG_CHANNEL_REQUEST)
        _put_text(payload, "window-change")
        _put_bool(payload, False)
        _put_u32(payload, columns)
        _put_u32(payload, rows)
        _put_u32(payload, 0)
        _put_u32(payload, 0)
        self._send(Span(payload))

    def close(mut self) raises SshClientError:
        """Ends the connection: a disconnect `by application` (RFC 4253
        section 11.1, reason 11, no description) is added to `outgoing`,
        and the client stops. A stopped client sends nothing."""
        if self._state == _STOPPED:
            return
        var payload = List[UInt8](capacity=13)
        payload.append(_MSG_DISCONNECT)
        _put_u32(payload, _DISCONNECT_BY_APPLICATION)
        _put_u32(payload, 0)
        _put_u32(payload, 0)
        self._stop()
        self._send(Span(payload))

    # --- the transport ----------------------------------------------------

    def _stop(mut self):
        self._state = _STOPPED
        zeroize_list(self._in)
        self._in = List[UInt8]()

    def _send(mut self, payload: Span[UInt8, _]) raises SshClientError:
        """Adds `payload` as one packet to `outgoing`: in clear before the
        client's NEWKEYS, sealed after it."""
        var packet: List[UInt8]
        if self._sealing:
            packet = self._sealer.seal(payload)
        else:
            packet = _plain_packet(payload)
        for b in packet:
            self._out.append(b)

    def _drop(mut self, n: Int):
        """Forgets the first `n` bytes held."""
        var rest = List[UInt8](capacity=len(self._in) - n)
        for i in range(n, len(self._in)):
            rest.append(self._in[i])
        self._in = rest^

    def _advance(mut self) raises SshClientError:
        """Acts on every whole line or packet held."""
        while True:
            if self._state == _IDENTIFICATION:
                if not self._read_line():
                    return
                continue
            var payload = List[UInt8]()
            if not self._next_payload(payload):
                return
            self._handle(payload^)

    def _read_line(mut self) raises SshClientError -> Bool:
        """Reads one line before or as the server's identification; False
        when no whole line is held yet."""
        var end = -1
        for i in range(min(len(self._in), _MAX_LINE)):
            if self._in[i] == 0x0A:
                end = i
                break
        if end < 0:
            if len(self._in) >= _MAX_LINE:
                raise _refuse(
                    SshClientRefusal.BAD_IDENTIFICATION,
                    "a line from the server longer than 255 bytes",
                )
            return False
        var length = end
        if length > 0 and self._in[length - 1] == 0x0D:
            length -= 1
        var line = List[UInt8](capacity=length)
        for i in range(length):
            line.append(self._in[i])
        self._drop(end + 1)
        if len(line) >= 4 and _is_text(Span(line)[0:4], "SSH-"):
            if not (
                (len(line) >= 8 and _is_text(Span(line)[0:8], "SSH-2.0-"))
                or (len(line) >= 9 and _is_text(Span(line)[0:9], "SSH-1.99-"))
            ):
                raise _refuse(
                    SshClientRefusal.BAD_IDENTIFICATION,
                    "a server that does not speak SSH 2.0",
                )
            self._server_id = line^
            self._state = _KEXINIT
            return True
        self._lines += 1
        if self._lines > _MAX_LINES:
            raise _refuse(
                SshClientRefusal.BAD_IDENTIFICATION,
                "more than 50 lines before the server's identification",
            )
        return True

    def _next_payload(mut self, mut payload: List[UInt8]) raises SshClientError -> Bool:
        """Takes the next whole packet held into `payload`; False when none
        is whole yet."""
        if len(self._in) < 4:
            return False
        var length = _read_length(Span(self._in))
        _check_length(length, 16 if self._opening else 8)
        var total = 4 + length + (16 if self._opening else 0)
        if len(self._in) < total:
            return False
        if self._opening:
            var clear_length = List[UInt8](capacity=4)
            for i in range(4):
                clear_length.append(self._in[i])
            var sealed = List[UInt8](capacity=total - 4)
            for i in range(4, total):
                sealed.append(self._in[i])
            payload = self._opener.open(Span(clear_length), sealed^)
        else:
            payload = _payload_of(Span(self._in)[4:total])
        self._drop(total)
        return True

    # --- the messages -------------------------------------------------------

    def _handle(mut self, var payload: List[UInt8]) raises SshClientError:
        var kind = payload[0]
        if self._state == _ENDED:
            return
        if kind == _MSG_IGNORE or kind == _MSG_DEBUG:
            return
        if kind == _MSG_DISCONNECT:
            raise _refuse(
                SshClientRefusal.DISCONNECTED, "the server sent a disconnect"
            )
        if kind == _MSG_KEXINIT and self._state != _KEXINIT:
            raise _refuse(
                SshClientRefusal.REKEY,
                "the server began a second key exchange",
            )
        if self._state == _KEXINIT and kind == _MSG_KEXINIT:
            self._on_server_kexinit(payload^)
        elif self._state == _ECDH and kind == _MSG_KEX_ECDH_REPLY:
            self._on_ecdh_reply(payload^)
        elif self._state == _NEWKEYS and kind == _MSG_NEWKEYS:
            self._opening = True
            var request = List[UInt8](capacity=17)
            request.append(_MSG_SERVICE_REQUEST)
            _put_text(request, _SERVICE)
            self._send(Span(request))
            self._state = _SERVICE_WAIT
        elif self._state == _SERVICE_WAIT and kind == _MSG_SERVICE_ACCEPT:
            var r = _Reader(payload^)
            _ = r.byte()
            var service = r.string()
            if not _is_text(Span(service), _SERVICE):
                raise _unexpected()
            self._send_userauth()
            self._state = _AUTH
        elif self._state == _AUTH and kind == _MSG_USERAUTH_BANNER:
            return
        elif self._state == _AUTH and kind == _MSG_USERAUTH_FAILURE:
            raise _refuse(
                SshClientRefusal.AUTH_REFUSED, "the host refused the certificate"
            )
        elif self._state == _AUTH and kind == _MSG_USERAUTH_SUCCESS:
            var open = List[UInt8](capacity=24)
            open.append(_MSG_CHANNEL_OPEN)
            _put_text(open, _SESSION)
            _put_u32(open, 0)
            _put_u32(open, UInt32(WINDOW))
            _put_u32(open, UInt32(MAX_DATA))
            self._send(Span(open))
            self._state = _CHANNEL
        elif self._state >= _CHANNEL and kind == _MSG_GLOBAL_REQUEST:
            self._on_global_request(payload^)
        elif self._state == _CHANNEL and kind == _MSG_CHANNEL_OPEN_CONFIRMATION:
            self._on_open_confirmation(payload^)
        elif self._state == _CHANNEL and kind == _MSG_CHANNEL_OPEN_FAILURE:
            raise _refuse(
                SshClientRefusal.SHELL_REFUSED, "the host refused the session channel"
            )
        elif self._state >= _PTY and (
            kind == _MSG_CHANNEL_SUCCESS or kind == _MSG_CHANNEL_FAILURE
        ):
            self._on_reply(kind, payload^)
        elif self._state >= _PTY:
            self._on_channel(kind, payload^)
        else:
            raise _unexpected()

    def _on_server_kexinit(mut self, var payload: List[UInt8]) raises SshClientError:
        _check_server_kexinit(payload.copy())
        self._server_kexinit = payload^
        var secret = self._random._ephemeral_secret()
        var ephemeral = _client_ephemeral(secret)
        zeroize_inline_array(secret)
        var init = List[UInt8](capacity=37)
        init.append(_MSG_KEX_ECDH_INIT)
        var value = _list_of(ephemeral)
        _put_string(init, Span(value))
        self._send(Span(init))
        self._state = _ECDH

    def _on_ecdh_reply(mut self, var payload: List[UInt8]) raises SshClientError:
        """Checks the server's reply and the host key, then sends NEWKEYS and
        switches its own direction to the new keys."""
        var reply = _read_ecdh_reply(payload^)
        var secret = self._random._ephemeral_secret()
        var ephemeral = _list_of(_client_ephemeral(secret))
        var shared: Array[UInt8, 32]
        try:
            shared = _shared_secret(secret, Span(reply.server_ephemeral))
        except e:
            zeroize_inline_array(secret)
            raise e^
        zeroize_inline_array(secret)
        var shared_mpint = _mpint_of(shared)
        zeroize_inline_array(shared)
        var hash = _exchange_hash(
            Span(self._client_id),
            Span(self._server_id),
            Span(self._client_kexinit),
            Span(self._server_kexinit),
            Span(reply.host_key_blob),
            Span(ephemeral),
            Span(reply.server_ephemeral),
            Span(shared_mpint),
        )
        try:
            _verify_host_signature(
                Span(reply.host_key), hash, Span(reply.signature)
            )
            var pinned = False
            var seen = fingerprint(Span(reply.host_key_blob))
            for ref pin in self._pins:
                if pin == seen:
                    pinned = True
            if not pinned:
                raise _refuse(
                    SshClientRefusal.HOST_KEY_NOT_PINNED,
                    "the host's key is not one of the pinned keys",
                )
        except e:
            zeroize_list(shared_mpint)
            raise e^
        self._session_id = hash.copy()
        var outbound = _direction_keys(
            Span(shared_mpint), hash, self._session_id, "A", "C"
        )
        var inbound = _direction_keys(
            Span(shared_mpint), hash, self._session_id, "B", "D"
        )
        zeroize_list(shared_mpint)
        var newkeys = List[UInt8](capacity=1)
        newkeys.append(_MSG_NEWKEYS)
        self._send(Span(newkeys))
        self._sealer = _GcmDirection(outbound.key, outbound.iv)
        self._sealing = True
        self._opener = _GcmDirection(inbound.key, inbound.iv)
        self._state = _NEWKEYS

    def _send_userauth(mut self) raises SshClientError:
        """The `publickey` login with the certificate, signed over the session
        id (RFC 4252 section 7; the algorithm is the certificate's type, as
        OpenSSH's PROTOCOL.certkeys has it)."""
        var user = self._login.user()
        var blob = self._login._certificate_blob()
        var request = List[UInt8](capacity=512)
        request.append(_MSG_USERAUTH_REQUEST)
        _put_text(request, user)
        _put_text(request, _CONNECTION)
        _put_text(request, _PUBLICKEY)
        _put_bool(request, True)
        _put_text(request, CERTIFICATE_TYPE)
        _put_string(request, Span(blob))
        var signed = List[UInt8](capacity=len(request) + 36)
        var session = _list_of(self._session_id)
        _put_string(signed, Span(session))
        for b in request:
            signed.append(b)
        var signature = self._login._sign(Span(signed))
        var signature_blob = List[UInt8](capacity=83)
        _put_text(signature_blob, "ssh-ed25519")
        _put_string(signature_blob, Span(signature))
        _put_string(request, Span(signature_blob))
        self._send(Span(request))

    def _on_global_request(mut self, var payload: List[UInt8]) raises SshClientError:
        """A global request (OpenSSH sends `hostkeys-00` after the login):
        answered with a failure when a reply is wanted."""
        var r = _Reader(payload^)
        _ = r.byte()
        _ = r.string()
        if r.boolean():
            var failure = List[UInt8](capacity=1)
            failure.append(_MSG_REQUEST_FAILURE)
            self._send(Span(failure))

    def _channel_header(self, kind: UInt8) -> List[UInt8]:
        """A channel message of `kind` to the host's end of the channel."""
        var payload = List[UInt8](capacity=64)
        payload.append(kind)
        _put_u32(payload, self._remote_channel)
        return payload^

    def _recipient(self, mut r: _Reader) raises SshClientError:
        """Reads a channel message's number and the recipient channel, which
        must be the client's one channel, 0."""
        _ = r.byte()
        if r.u32() != 0:
            raise _refuse(
                SshClientRefusal.BAD_PACKET, "a message for a channel the client did not open"
            )

    def _on_open_confirmation(mut self, var payload: List[UInt8]) raises SshClientError:
        """The host opened the channel: its number, window and largest
        packet. Then the pty is asked for."""
        var r = _Reader(payload^)
        self._recipient(r)
        self._remote_channel = r.u32()
        self._remote_window = Int(r.u32())
        self._remote_max = Int(r.u32())
        if self._remote_max == 0:
            raise _refuse(
                SshClientRefusal.BAD_PACKET, "a channel whose largest packet is 0 bytes"
            )
        var request = self._channel_header(_MSG_CHANNEL_REQUEST)
        _put_text(request, "pty-req")
        _put_bool(request, True)
        _put_text(request, TERM)
        _put_u32(request, self._columns)
        _put_u32(request, self._rows)
        _put_u32(request, 0)
        _put_u32(request, 0)
        var modes = List[UInt8](capacity=1)
        modes.append(0)
        _put_string(request, Span(modes))
        self._send(Span(request))
        self._state = _PTY

    def _on_reply(mut self, kind: UInt8, var payload: List[UInt8]) raises SshClientError:
        """The host's answer to the pty request, then to the shell request."""
        var r = _Reader(payload^)
        self._recipient(r)
        if self._state == _OPEN:
            raise _unexpected()
        if kind == _MSG_CHANNEL_FAILURE:
            raise _refuse(
                SshClientRefusal.SHELL_REFUSED,
                "the host refused the pty" if self._state == _PTY else "the host refused the shell",
            )
        if self._state == _PTY:
            var request = self._channel_header(_MSG_CHANNEL_REQUEST)
            _put_text(request, "shell")
            _put_bool(request, True)
            self._send(Span(request))
            self._state = _SHELL
        else:
            self._state = _OPEN

    def _take_data(mut self, var data: List[UInt8]) raises SshClientError:
        if len(data) > MAX_DATA or len(data) > self._local_window:
            raise _refuse(
                SshClientRefusal.BAD_PACKET, "channel data past the window or the packet size"
            )
        self._local_window -= len(data)
        for b in data:
            self._screen.append(b)

    def _on_channel(mut self, kind: UInt8, var payload: List[UInt8]) raises SshClientError:
        """The channel's other messages, once the pty is asked for."""
        var r = _Reader(payload^)
        self._recipient(r)
        if kind == _MSG_CHANNEL_WINDOW_ADJUST:
            self._remote_window += Int(r.u32())
            if self._remote_window > _MAX_WINDOW:
                raise _refuse(
                    SshClientRefusal.BAD_PACKET, "a window larger than 2**32 - 1 bytes"
                )
        elif kind == _MSG_CHANNEL_DATA:
            self._take_data(r.string())
        elif kind == _MSG_CHANNEL_EXTENDED_DATA:
            _ = r.u32()
            self._take_data(r.string())
        elif kind == _MSG_CHANNEL_EOF:
            self._eof = True
        elif kind == _MSG_CHANNEL_CLOSE:
            self._closed = True
            var close = self._channel_header(_MSG_CHANNEL_CLOSE)
            self._send(Span(close))
            self._state = _ENDED
        elif kind == _MSG_CHANNEL_REQUEST:
            _ = r.string()
            if r.boolean():
                var failure = self._channel_header(_MSG_CHANNEL_FAILURE)
                self._send(Span(failure))
        else:
            raise _unexpected()
