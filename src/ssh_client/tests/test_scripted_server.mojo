# =============================================================================
# ssh_client/tests/test_scripted_server.mojo — the client against a server
# written in the test from `crypto`'s primitives, which says what no captured
# session says.
#
# It computes the exchange hash and the keys itself (RFC 8731, RFC 4253
# section 7.2) from its own X25519 secret and host key, reads the client's
# packets (in clear, then under AES-256-GCM) and writes its own. A test
# hands what it writes to the client with `SshClient.receive`. It shares no
# code with the package.
#
# The tests: the shell once open (input held to the host's packet size and
# window, output, the window given back, a resize, requests answered, end of
# file and close); and, by name and exact message, the refusals a server
# draws once it signs or encrypts (test_clear_refusals.mojo: the ones before).
# =============================================================================

from crypto import (
    AesGcm256,
    ed25519_pubkey_from_seed,
    ed25519_sign,
    sha256,
    x25519,
    x25519_base_mult,
)
from std.pathlib import Path
from std.testing import TestSuite, assert_equal, assert_false, assert_true
from ssh_keys import CERTIFICATE_TYPE, fingerprint, parse_certificate

from ssh_client import (
    MAX_DATA,
    MAX_PENDING,
    WINDOW,
    ClientRandom,
    ShellLogin,
    SshClient,
    SshClientError,
)

comptime SOFTWARE = "komira_ssh_client_test"
comptime SERVER_ID = "SSH-2.0-scripted"
comptime USER = "operator"
comptime HOST_SEED: UInt8 = 0x44
comptime SERVER_SECRET: UInt8 = 0x33
comptime USER_SEED: UInt8 = 0x5A
comptime CLIENT_SECRET: UInt8 = 0x77
comptime CIPHER_NAME = "aes256-gcm" + "@openssh.com"


def put_u32(mut out: List[UInt8], n: UInt32):
    out.append(UInt8((n >> 24) & 0xFF))
    out.append(UInt8((n >> 16) & 0xFF))
    out.append(UInt8((n >> 8) & 0xFF))
    out.append(UInt8(n & 0xFF))


def put_bytes(mut out: List[UInt8], bytes: Span[UInt8, _]):
    for b in bytes:
        out.append(b)


def put_string(mut out: List[UInt8], bytes: Span[UInt8, _]):
    put_u32(out, UInt32(len(bytes)))
    put_bytes(out, bytes)


def put_text(mut out: List[UInt8], text: String):
    put_string(out, text.as_bytes())


def message(kind: UInt8) -> List[UInt8]:
    var out = List[UInt8]()
    out.append(kind)
    return out^


def channel_message(kind: UInt8, channel: UInt32) -> List[UInt8]:
    var out = message(kind)
    put_u32(out, channel)
    return out^


def bytes_of(text: String) -> List[UInt8]:
    var out = List[UInt8]()
    put_bytes(out, text.as_bytes())
    return out^


def array_list[n: Int](a: Array[UInt8, n]) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(n):
        out.append(a[i])
    return out^


def read_u32(bytes: Span[UInt8, _], at: Int) -> UInt32:
    return (
        (UInt32(bytes[at]) << 24)
        | (UInt32(bytes[at + 1]) << 16)
        | (UInt32(bytes[at + 2]) << 8)
        | UInt32(bytes[at + 3])
    )


def plain_packet(payload: Span[UInt8, _]) -> List[UInt8]:
    """A packet in clear with the fewest padding bytes, at least 4, to a
    multiple of 8."""
    var padding = 8 - ((5 + len(payload)) % 8)
    if padding < 4:
        padding += 8
    var out = List[UInt8]()
    put_u32(out, UInt32(1 + len(payload) + padding))
    out.append(UInt8(padding))
    put_bytes(out, payload)
    for _ in range(padding):
        out.append(0)
    return out^


def default_kexinit() -> List[UInt8]:
    """OpenSSH's choices with the client's among them; MACs it ignores."""
    var out = message(20)
    for i in range(16):
        out.append(UInt8(0xC0 + i))
    var cipher = String("aes128-ctr,", CIPHER_NAME)
    var names: List[String] = [
        "curve25519-sha256", "ssh-ed25519", cipher, cipher,
        "hmac-sha2-256", "hmac-sha2-256", "none", "none", "", "",
    ]
    for ref name in names:
        put_text(out, name)
    out.append(0)
    put_u32(out, 0)
    return out^


struct Direction(Movable):
    """AES-256-GCM one way, as RFC 5647 section 7.1 has it."""

    var aes: AesGcm256
    var fixed: Array[UInt8, 4]
    var counter: UInt64

    def __init__(out self, key: Array[UInt8, 32], iv: Array[UInt8, 32]):
        self.aes = AesGcm256(key)
        self.fixed = Array[UInt8, 4](fill=UInt8(0))
        for i in range(4):
            self.fixed[i] = iv[i]
        self.counter = 0
        for i in range(4, 12):
            self.counter = (self.counter << 8) | UInt64(iv[i])

    def nonce(mut self) -> Array[UInt8, 12]:
        var n = Array[UInt8, 12](fill=UInt8(0))
        for i in range(4):
            n[i] = self.fixed[i]
        for i in range(8):
            n[4 + i] = UInt8((self.counter >> UInt64(56 - 8 * i)) & 0xFF)
        self.counter += 1
        return n^


def hash_key(
    shared_mpint: List[UInt8], h: List[UInt8], letter: String
) -> Array[UInt8, 32]:
    var data = List[UInt8]()
    put_bytes(data, Span(shared_mpint))
    put_bytes(data, Span(h))
    put_bytes(data, letter.as_bytes())
    put_bytes(data, Span(h))
    return sha256(Span(data))


def fixture(name: String) raises -> String:
    return String(Path(String("src/ssh_client/tests/fixtures/", name)).read_text().strip())


def login() raises -> ShellLogin:
    var certificate = parse_certificate(
        String(CERTIFICATE_TYPE, " ", fixture("user_cert.b64"))
    )
    return ShellLogin(USER, Array[UInt8, 32](fill=USER_SEED), certificate)


def client_random() -> ClientRandom:
    return ClientRandom(
        Array[UInt8, 16](fill=UInt8(1)), Array[UInt8, 32](fill=CLIENT_SECRET)
    )


struct Server(Movable):
    """The scripted server. `pending` is what the client wrote that the server
    has not read; `incoming` and `outgoing` are its two directions once
    keyed."""

    var server_id: String
    var pending: List[UInt8]
    var client_id: List[UInt8]
    var client_kexinit: List[UInt8]
    var kexinit: List[UInt8]
    var host_seed: Array[UInt8, 32]
    var host_blob: List[UInt8]
    var session_id: List[UInt8]
    var incoming: Direction
    var outgoing: Direction
    var reading_keyed: Bool
    var writing_keyed: Bool

    def __init__(out self) raises:
        self.server_id = String(SERVER_ID)
        self.pending = List[UInt8]()
        self.client_id = List[UInt8]()
        self.client_kexinit = List[UInt8]()
        self.kexinit = default_kexinit()
        self.host_seed = Array[UInt8, 32](fill=HOST_SEED)
        var host_public = ed25519_pubkey_from_seed(Span(self.host_seed))
        self.host_blob = List[UInt8]()
        put_text(self.host_blob, "ssh-ed25519")
        put_string(self.host_blob, Span(array_list(host_public)))
        self.session_id = List[UInt8]()
        var zero_key = Array[UInt8, 32](fill=UInt8(0))
        self.incoming = Direction(zero_key, zero_key)
        self.outgoing = Direction(zero_key, zero_key)
        self.reading_keyed = False
        self.writing_keyed = False

    def pin(self) -> String:
        return fingerprint(Span(self.host_blob))

    def new_client(self, columns: UInt32 = 80, rows: UInt32 = 24) raises -> SshClient:
        var pins = List[String]()
        pins.append(self.pin())
        return SshClient(SOFTWARE, pins^, login(), columns, rows, client_random())

    def pull(mut self, mut client: SshClient):
        for b in client.outgoing():
            self.pending.append(b)

    def pending_count(mut self, mut client: SshClient) -> Int:
        self.pull(client)
        return len(self.pending)

    def read_line(mut self, mut client: SshClient) raises -> List[UInt8]:
        self.pull(client)
        var line = List[UInt8]()
        var i = 0
        while self.pending[i] != 0x0A:
            line.append(self.pending[i])
            i += 1
        self._drop(i + 1)
        _ = line.pop()  # the CR
        return line^

    def _drop(mut self, n: Int):
        var rest = List[UInt8]()
        for i in range(n, len(self.pending)):
            rest.append(self.pending[i])
        self.pending = rest^

    def read(mut self, mut client: SshClient) raises -> List[UInt8]:
        """The payload of the client's next packet."""
        self.pull(client)
        if len(self.pending) < 4:
            raise Error("the client wrote no packet")
        var length = Int(read_u32(Span(self.pending), 0))
        var body = List[UInt8]()
        if self.reading_keyed:
            var aad = List[UInt8]()
            for i in range(4):
                aad.append(self.pending[i])
            for i in range(4, 4 + length + 16):
                body.append(self.pending[i])
            self.incoming.aes.open_in_place(
                self.incoming.nonce(), Span[UInt8](aad), Span[UInt8](body)
            )
            self._drop(4 + length + 16)
            if length % 16 != 0:
                raise Error("an encrypted packet that is not whole blocks")
        else:
            for i in range(4, 4 + length):
                body.append(self.pending[i])
            self._drop(4 + length)
            if (length + 4) % 8 != 0:
                raise Error("a clear packet that is not whole blocks")
        var padding = Int(body[0])
        if padding < 4:
            raise Error("a packet with less than 4 bytes of padding")
        var payload = List[UInt8]()
        for i in range(1, length - padding):
            payload.append(body[i])
        return payload^

    def packet(mut self, payload: Span[UInt8, _]) raises -> List[UInt8]:
        """`payload` as the server's next packet."""
        if not self.writing_keyed:
            return plain_packet(payload)
        var padding = 16 - ((1 + len(payload)) % 16)
        if padding < 4:
            padding += 16
        var length = List[UInt8]()
        put_u32(length, UInt32(1 + len(payload) + padding))
        var body = List[UInt8]()
        body.append(UInt8(padding))
        put_bytes(body, payload)
        for _ in range(padding + 16):
            body.append(0)
        self.outgoing.aes.seal_in_place(
            self.outgoing.nonce(), Span[UInt8](length), Span[UInt8](body)
        )
        var out = length^
        put_bytes(out, Span(body))
        return out^

    def hello(mut self) -> List[UInt8]:
        """The identification and the KEXINIT."""
        var out = bytes_of(String(self.server_id, "\r\n"))
        put_bytes(out, Span(plain_packet(Span(self.kexinit))))
        return out^

    def read_kexinit(mut self, mut client: SshClient) raises:
        """Reads the client's identification, KEXINIT and X25519 value."""
        self.client_id = self.read_line(client)
        self.client_kexinit = self.read(client)

    def ecdh_reply(
        mut self, mut client: SshClient, server_secret: Array[UInt8, 32]
    ) raises -> List[UInt8]:
        """Reads the client's X25519 value and gives the payload of the
        reply, signed with the host key. The server's own keys are set; it
        writes under them once it has sent NEWKEYS."""
        var init = self.read(client)
        var client_value = List[UInt8]()
        for i in range(5, 37):
            client_value.append(init[i])
        var server_value = array_list(x25519_base_mult(Span(server_secret)))
        var shared = x25519(Span(server_secret), Span(client_value))
        var shared_mpint = List[UInt8]()
        var start = 0
        while shared[start] == 0:
            start += 1
        var lead = (shared[start] & 0x80) != 0
        put_u32(shared_mpint, UInt32(32 - start + (1 if lead else 0)))
        if lead:
            shared_mpint.append(0)
        for i in range(start, 32):
            shared_mpint.append(shared[i])
        var hashed = List[UInt8]()
        put_string(hashed, Span(self.client_id))
        put_text(hashed, self.server_id)
        put_string(hashed, Span(self.client_kexinit))
        put_string(hashed, Span(self.kexinit))
        put_string(hashed, Span(self.host_blob))
        put_string(hashed, Span(client_value))
        put_string(hashed, Span(server_value))
        put_bytes(hashed, Span(shared_mpint))
        var h = array_list(sha256(Span(hashed)))
        self.session_id = h.copy()
        var signature = array_list(ed25519_sign(Span(self.host_seed), Span(h)))
        var signature_blob = List[UInt8]()
        put_text(signature_blob, "ssh-ed25519")
        put_string(signature_blob, Span(signature))
        var reply = message(31)
        put_string(reply, Span(self.host_blob))
        put_string(reply, Span(server_value))
        put_string(reply, Span(signature_blob))
        self.incoming = Direction(
            hash_key(shared_mpint, h, "C"), hash_key(shared_mpint, h, "A")
        )
        self.outgoing = Direction(
            hash_key(shared_mpint, h, "D"), hash_key(shared_mpint, h, "B")
        )
        return reply^

    def read_newkeys(mut self, mut client: SshClient) raises:
        var newkeys = self.read(client)
        if len(newkeys) != 1 or newkeys[0] != 21:
            raise Error("the client did not send NEWKEYS")
        self.reading_keyed = True

    def read_userauth(mut self, mut client: SshClient) raises:
        """Reads the login. (That OpenSSH takes its signature is held by the
        captured sessions.)"""
        if self.read(client)[0] != 50:
            raise Error("the client did not send its login")


# --- driving a connection ----------------------------------------------------


def give(mut client: SshClient, bytes: List[UInt8]) raises SshClientError:
    client.receive(Span(bytes))


def refusal_of(mut client: SshClient, bytes: List[UInt8]) raises -> SshClientError:
    try:
        client.receive(Span(bytes))
    except e:
        return e^
    raise Error("accepted")


def assert_refused(
    mut client: SshClient, bytes: List[UInt8], refusal: String, text: String
) raises:
    var e = refusal_of(client, bytes)
    assert_equal(String(e.refusal, ": ", e), String(refusal, ": ", text))


def resize_refusal(mut client: SshClient) raises -> SshClientError:
    try:
        client.resize(100, 30)
    except e:
        return e^
    raise Error("accepted")


def send_refusal(mut client: SshClient) raises -> SshClientError:
    var input = List[UInt8](length=1, fill=UInt8(0x61))
    try:
        _ = client.send(Span(input))
    except e:
        return e^
    raise Error("accepted")


def to_reply(mut server: Server, mut client: SshClient) raises -> List[UInt8]:
    """Up to the server's key exchange reply, which it gives, not sent."""
    give(client, server.hello())
    server.read_kexinit(client)
    return server.ecdh_reply(client, Array[UInt8, 32](fill=SERVER_SECRET))


def newkeys(mut server: Server, reply: List[UInt8]) -> List[UInt8]:
    """The reply and NEWKEYS, in clear; the server writes keyed after."""
    var out = plain_packet(Span(reply))
    put_bytes(out, Span(plain_packet(Span(message(21)))))
    server.writing_keyed = True
    return out^


def to_keys(mut server: Server, mut client: SshClient) raises:
    var reply = to_reply(server, client)
    give(client, newkeys(server, reply))
    server.read_newkeys(client)


def send(mut server: Server, mut client: SshClient, payload: List[UInt8]) raises:
    give(client, server.packet(Span(payload)))


def to_channel(mut server: Server, mut client: SshClient) raises -> List[UInt8]:
    """Up to the client's channel open, which the server reads and gives."""
    to_keys(server, client)
    var request = server.read(client)
    assert_equal(request[0], 5)
    var accept = message(6)
    put_text(accept, "ssh-userauth")
    send(server, client, accept)
    server.read_userauth(client)
    send(server, client, message(52))
    return server.read(client)


comptime SERVER_CHANNEL: UInt32 = 7


def confirm(
    mut server: Server, mut client: SshClient, window: UInt32, max_packet: UInt32
) raises:
    var confirmation = channel_message(91, 0)
    put_u32(confirmation, SERVER_CHANNEL)
    put_u32(confirmation, window)
    put_u32(confirmation, max_packet)
    send(server, client, confirmation)


def to_open(
    mut server: Server,
    mut client: SshClient,
    window: UInt32 = 2097152,
    max_packet: UInt32 = 32768,
) raises:
    _ = to_channel(server, client)
    confirm(server, client, window, max_packet)
    var pty = server.read(client)
    assert_equal(pty[0], 98)
    send(server, client, channel_message(99, 0))
    var shell = server.read(client)
    assert_equal(shell[0], 98)
    send(server, client, channel_message(99, 0))
    assert_true(client.is_open())


def data(text: String) -> List[UInt8]:
    var out = channel_message(94, 0)
    put_text(out, text)
    return out^


def text_of(bytes: List[UInt8]) -> String:
    return String(unsafe_from_utf8=Span(bytes))


def request_name(payload: List[UInt8]) -> String:
    var n = Int(read_u32(Span(payload), 5))
    return String(unsafe_from_utf8=Span(payload)[9 : 9 + n])


# --- the shell once open -------------------------------------------------------


def test_the_pty_and_shell_requests_carry_the_size_and_want_replies() raises:
    var server = Server()
    var client = server.new_client(132, 43)
    _ = to_channel(server, client)
    confirm(server, client, 0, 32768)
    var pty = server.read(client)
    assert_equal(Int(read_u32(Span(pty), 1)), Int(SERVER_CHANNEL))
    assert_equal(request_name(pty), "pty-req")
    var at = 9 + 7
    assert_equal(pty[at], 1)
    at += 1
    var term_length = Int(read_u32(Span(pty), at))
    assert_equal(String(unsafe_from_utf8=Span(pty)[at + 4 : at + 4 + term_length]), "xterm-256color")
    at += 4 + term_length
    assert_equal(Int(read_u32(Span(pty), at)), 132)
    assert_equal(Int(read_u32(Span(pty), at + 4)), 43)
    assert_equal(Int(read_u32(Span(pty), at + 8)), 0)
    assert_equal(Int(read_u32(Span(pty), at + 12)), 0)
    # The terminal modes: one byte, TTY_OP_END.
    assert_equal(Int(read_u32(Span(pty), at + 16)), 1)
    assert_equal(pty[at + 20], 0)
    assert_equal(len(pty), at + 21)
    send(server, client, channel_message(99, 0))
    var shell = server.read(client)
    assert_equal(request_name(shell), "shell")
    assert_equal(shell[9 + 5], 1)
    assert_false(client.is_open())
    send(server, client, channel_message(99, 0))
    assert_true(client.is_open())


def test_input_is_cut_to_the_hosts_packet_size_and_held_to_its_window() raises:
    var server = Server()
    var client = server.new_client()
    to_open(server, client, 250, 100)
    var input = List[UInt8](length=300, fill=UInt8(0x61))
    assert_equal(client.send(Span(input)), 250)
    var sizes = List[Int]()
    for _ in range(3):
        var piece = server.read(client)
        assert_equal(piece[0], 94)
        assert_equal(Int(read_u32(Span(piece), 1)), Int(SERVER_CHANNEL))
        sizes.append(Int(read_u32(Span(piece), 5)))
    assert_equal(sizes[0], 100)
    assert_equal(sizes[1], 100)
    assert_equal(sizes[2], 50)
    assert_equal(server.pending_count(client), 0)
    # The window is spent: nothing more is taken until the host adjusts it.
    assert_equal(client.send(Span(input)), 0)
    var adjust = channel_message(93, 0)
    put_u32(adjust, 10)
    send(server, client, adjust)
    assert_equal(client.send(Span(input)), 10)


def test_input_is_held_to_what_the_caller_has_not_written_out() raises:
    # A host packet size of 1 byte: each byte is a sealed packet of 36 bytes.
    var server = Server()
    var client = server.new_client()
    to_open(server, client, 2097152, 1)
    var input = List[UInt8](length=MAX_PENDING, fill=UInt8(0x62))
    var taken = client.send(Span(input))
    assert_equal(taken, MAX_PENDING // 36)
    assert_equal(client.send(Span(input)), 0)
    assert_equal(server.pending_count(client), taken * 36)
    assert_equal(client.send(Span(input)), MAX_PENDING // 36)


def test_output_holds_standard_output_and_error_in_order() raises:
    var server = Server()
    var client = server.new_client()
    to_open(server, client)
    send(server, client, data("one "))
    var error = channel_message(95, 0)
    put_u32(error, 1)
    put_text(error, "two ")
    send(server, client, error)
    send(server, client, data("three"))
    assert_equal(text_of(client.output()), "one two three")
    assert_equal(len(client.output()), 0)


def test_the_window_is_given_back_once_half_is_taken() raises:
    var server = Server()
    var client = server.new_client()
    to_open(server, client)
    var chunk = String("x") * MAX_DATA
    var sent = 0
    while sent < WINDOW // 2 - MAX_DATA:
        send(server, client, data(chunk))
        sent += MAX_DATA
    assert_equal(len(client.output()), sent)
    # Just under half the window taken: nothing written.
    assert_equal(server.pending_count(client), 0)
    send(server, client, data(chunk))
    assert_equal(len(client.output()), MAX_DATA)
    var adjust = server.read(client)
    assert_equal(adjust[0], 93)
    assert_equal(Int(read_u32(Span(adjust), 1)), Int(SERVER_CHANNEL))
    assert_equal(Int(read_u32(Span(adjust), 5)), WINDOW // 2)
    # The window given back is the client's again: a whole window more fits.
    for _ in range(WINDOW // MAX_DATA // 2 + WINDOW // MAX_DATA // 2):
        send(server, client, data(chunk))


def test_no_window_is_given_back_after_the_close() raises:
    var server = Server()
    var client = server.new_client()
    to_open(server, client)
    for _ in range(WINDOW // MAX_DATA // 2):
        send(server, client, data(String("x") * MAX_DATA))
    send(server, client, channel_message(97, 0))
    assert_equal(len(client.output()), WINDOW // 2)
    assert_equal(server.read(client)[0], 97)
    assert_equal(server.pending_count(client), 0)


def test_data_past_the_window_or_the_packet_size_is_refused() raises:
    var large = Server()
    var large_client = large.new_client()
    to_open(large, large_client)
    assert_refused(
        large_client,
        large.packet(Span(data(String("x") * (MAX_DATA + 1)))),
        "BAD_PACKET",
        "channel data past the window or the packet size",
    )
    var server = Server()
    var client = server.new_client()
    to_open(server, client)
    var chunk = String("x") * MAX_DATA
    for _ in range(WINDOW // MAX_DATA):
        send(server, client, data(chunk))
    assert_refused(
        client,
        server.packet(Span(data("y"))),
        "BAD_PACKET",
        "channel data past the window or the packet size",
    )


def test_a_resize_is_a_window_change_without_a_reply() raises:
    var server = Server()
    var client = server.new_client()
    to_open(server, client)
    client.resize(100, 30)
    var change = server.read(client)
    assert_equal(request_name(change), "window-change")
    var at = 9 + 13
    assert_equal(change[at], 0)
    assert_equal(Int(read_u32(Span(change), at + 1)), 100)
    assert_equal(Int(read_u32(Span(change), at + 5)), 30)
    assert_equal(Int(read_u32(Span(change), at + 9)), 0)
    assert_equal(Int(read_u32(Span(change), at + 13)), 0)
    assert_equal(len(change), at + 17)


def test_a_resize_before_the_pty_is_the_size_asked_for() raises:
    var server = Server()
    var client = server.new_client(80, 24)
    _ = to_channel(server, client)
    client.resize(90, 33)
    assert_equal(server.pending_count(client), 0)
    confirm(server, client, 0, 32768)
    var pty = server.read(client)
    var at = 9 + 7 + 1 + 4 + 14
    assert_equal(Int(read_u32(Span(pty), at)), 90)
    assert_equal(Int(read_u32(Span(pty), at + 4)), 33)


def test_requests_that_want_a_reply_are_answered_with_a_failure() raises:
    var server = Server()
    var client = server.new_client()
    to_open(server, client)
    var quiet = message(80)
    put_text(quiet, "hostkeys-00")
    quiet.append(0)
    send(server, client, quiet)
    assert_equal(server.pending_count(client), 0)
    var loud = message(80)
    put_text(loud, "keepalive")
    loud.append(1)
    send(server, client, loud)
    var answer = server.read(client)
    assert_equal(len(answer), 1)
    assert_equal(answer[0], 82)
    var status = channel_message(98, 0)
    put_text(status, "exit-status")
    status.append(0)
    put_u32(status, 0)
    send(server, client, status)
    assert_equal(server.pending_count(client), 0)
    var keepalive = channel_message(98, 0)
    put_text(keepalive, "keepalive")
    keepalive.append(1)
    send(server, client, keepalive)
    var failure = server.read(client)
    assert_equal(len(failure), 5)
    assert_equal(failure[0], 100)
    assert_equal(Int(read_u32(Span(failure), 1)), Int(SERVER_CHANNEL))


def test_debug_ignore_and_a_banner_are_passed_over() raises:
    var server = Server()
    var client = server.new_client()
    to_keys(server, client)
    _ = server.read(client)
    var debug = message(4)
    debug.append(1)
    put_text(debug, "a debug message")
    put_text(debug, "")
    send(server, client, debug)
    var ignore = message(2)
    put_text(ignore, "padding")
    send(server, client, ignore)
    var accept = message(6)
    put_text(accept, "ssh-userauth")
    send(server, client, accept)
    server.read_userauth(client)
    var banner = message(53)
    put_text(banner, "welcome")
    put_text(banner, "")
    send(server, client, banner)
    send(server, client, message(52))
    assert_equal(server.read(client)[0], 90)


def test_end_of_file_then_close_ends_the_shell_and_is_answered() raises:
    var server = Server()
    var client = server.new_client()
    to_open(server, client)
    send(server, client, channel_message(96, 0))
    assert_true(client.shell_ended())
    assert_true(client.is_open())
    send(server, client, channel_message(97, 0))
    assert_false(client.is_open())
    var resized = resize_refusal(client)
    assert_equal(String(resized.refusal, ": ", resized), "CLOSED: the shell is closed")
    var close = server.read(client)
    assert_equal(len(close), 5)
    assert_equal(close[0], 97)
    assert_equal(Int(read_u32(Span(close), 1)), Int(SERVER_CHANNEL))
    # After the close, what the host sends is passed over, and input is not
    # taken.
    send(server, client, data("late"))
    var disconnect = message(1)
    put_u32(disconnect, 11)
    put_text(disconnect, "")
    put_text(disconnect, "")
    send(server, client, disconnect)
    assert_equal(len(client.output()), 0)
    var closed = send_refusal(client)
    assert_equal(String(closed.refusal), "CLOSED")
    assert_equal(String(closed), "the shell is closed")
    client.close()
    var bye = server.read(client)
    assert_equal(bye[0], 1)
    assert_equal(Int(read_u32(Span(bye), 1)), 11)


# --- what a server can draw a refusal with -------------------------------------


def test_a_host_signature_that_does_not_verify_is_refused() raises:
    var server = Server()
    var client = server.new_client()
    var reply = to_reply(server, client)
    reply[len(reply) - 1] ^= 0x01
    assert_refused(
        client,
        newkeys(server, reply),
        "BAD_HOST_SIGNATURE",
        "the host's signature over the exchange hash does not verify",
    )
    # Nothing past the X25519 value was written.
    server.pull(client)
    assert_equal(len(server.pending), 0)


def test_a_packet_whose_tag_does_not_verify_is_refused() raises:
    var server = Server()
    var client = server.new_client()
    to_keys(server, client)
    _ = server.read(client)
    var accept = message(6)
    put_text(accept, "ssh-userauth")
    var packet = server.packet(Span(accept))
    packet[len(packet) - 1] ^= 0x80
    assert_refused(
        client, packet, "BAD_TAG", "a packet whose AES-256-GCM tag does not verify"
    )


def test_an_encrypted_packet_of_the_wrong_size_is_refused() raises:
    var server = Server()
    var client = server.new_client()
    to_keys(server, client)
    var ragged = List[UInt8]()
    put_u32(ragged, 24)
    assert_refused(
        client, ragged, "BAD_PACKET", "a packet that is not a whole number of blocks"
    )


def _assert_unexpected(mut server: Server, mut client: SshClient, payload: List[UInt8]) raises:
    assert_refused(
        client,
        server.packet(Span(payload)),
        "BAD_PACKET",
        "a message the client does not expect here",
    )


def test_a_message_out_of_place_is_refused() raises:
    # The login's answer before the service is accepted.
    var server = Server()
    var client = server.new_client()
    to_keys(server, client)
    _assert_unexpected(server, client, message(52))
    # A service other than the one asked for.
    var other = Server()
    var other_client = other.new_client()
    to_keys(other, other_client)
    var accept = message(6)
    put_text(accept, "ssh-connection")
    _assert_unexpected(other, other_client, accept)
    # A reply to a request once the shell is open.
    var open = Server()
    var open_client = open.new_client()
    to_open(open, open_client)
    _assert_unexpected(open, open_client, channel_message(99, 0))
    # A message the client does not know.
    var unknown = Server()
    var unknown_client = unknown.new_client()
    to_open(unknown, unknown_client)
    _assert_unexpected(unknown, unknown_client, channel_message(101, 0))
    # Messages cut short: a channel's number, a global request's boolean.
    var cuts = List[List[UInt8]]()
    cuts.append(message(94))
    var request = message(80)
    put_text(request, "keepalive")
    cuts.append(request^)
    for ref payload in cuts:
        var cut = Server()
        var cut_client = cut.new_client()
        to_open(cut, cut_client)
        assert_refused(
            cut_client,
            cut.packet(Span(payload)),
            "BAD_PACKET",
            "a message that ends inside a field",
        )


def test_a_message_out_of_place_at_each_step_is_refused() raises:
    # Before the server's NEWKEYS.
    var server = Server()
    var client = server.new_client()
    var reply = plain_packet(Span(to_reply(server, client)))
    put_bytes(reply, Span(plain_packet(Span(message(52)))))
    assert_refused(
        client, reply, "BAD_PACKET", "a message the client does not expect here"
    )
    # In place of the login's answer: a key the host would take, asked of a
    # client that sent a signature.
    var auth = Server()
    var auth_client = auth.new_client()
    to_keys(auth, auth_client)
    _ = auth.read(auth_client)
    var accept = message(6)
    put_text(accept, "ssh-userauth")
    send(auth, auth_client, accept)
    _assert_unexpected(auth, auth_client, message(60))
    # Data before the channel is open.
    var early = Server()
    var early_client = early.new_client()
    _ = to_channel(early, early_client)
    _assert_unexpected(early, early_client, data("x"))


def test_a_message_for_another_channel_is_refused() raises:
    var server = Server()
    var client = server.new_client()
    to_open(server, client)
    var other = channel_message(94, 1)
    put_text(other, "x")
    assert_refused(
        client,
        server.packet(Span(other)),
        "BAD_PACKET",
        "a message for a channel the client did not open",
    )


def test_a_window_past_two_to_the_32_is_refused() raises:
    var server = Server()
    var client = server.new_client()
    to_open(server, client, 4294967295)
    var adjust = channel_message(93, 0)
    put_u32(adjust, 1)
    assert_refused(
        client,
        server.packet(Span(adjust)),
        "BAD_PACKET",
        "a window larger than 2**32 - 1 bytes",
    )


def test_a_channel_whose_largest_packet_is_zero_is_refused() raises:
    var server = Server()
    var client = server.new_client()
    _ = to_channel(server, client)
    var confirmation = channel_message(91, 0)
    put_u32(confirmation, SERVER_CHANNEL)
    put_u32(confirmation, 1024)
    put_u32(confirmation, 0)
    assert_refused(
        client,
        server.packet(Span(confirmation)),
        "BAD_PACKET",
        "a channel whose largest packet is 0 bytes",
    )


def test_a_second_key_exchange_is_refused() raises:
    var server = Server()
    var client = server.new_client()
    to_open(server, client)
    assert_refused(
        client,
        server.packet(Span(default_kexinit())),
        "REKEY",
        "the server began a second key exchange",
    )


def test_a_disconnect_is_refused_by_name() raises:
    var server = Server()
    var client = server.new_client()
    to_keys(server, client)
    var disconnect = message(1)
    put_u32(disconnect, 2)
    put_text(disconnect, "protocol error")
    put_text(disconnect, "")
    assert_refused(
        client,
        server.packet(Span(disconnect)),
        "DISCONNECTED",
        "the server sent a disconnect",
    )


def test_a_session_channel_the_host_refuses_is_refused() raises:
    var server = Server()
    var client = server.new_client()
    _ = to_channel(server, client)
    var failure = channel_message(92, 0)
    put_u32(failure, 1)
    put_text(failure, "")
    put_text(failure, "")
    assert_refused(
        client,
        server.packet(Span(failure)),
        "SHELL_REFUSED",
        "the host refused the session channel",
    )


def test_a_shell_the_host_refuses_is_refused() raises:
    var server = Server()
    var client = server.new_client()
    _ = to_channel(server, client)
    confirm(server, client, 0, 32768)
    _ = server.read(client)
    send(server, client, channel_message(99, 0))
    _ = server.read(client)
    assert_refused(
        client,
        server.packet(Span(channel_message(100, 0))),
        "SHELL_REFUSED",
        "the host refused the shell",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
