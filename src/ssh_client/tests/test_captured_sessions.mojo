# =============================================================================
# ssh_client/tests/test_captured_sessions.mojo — the client against sessions
# captured from OpenSSH's sshd 10.6p2 (tests/fixtures/README.md).
#
# Each transcript holds the client's whole byte stream and, in order, the
# bytes the server sent, the operator's input and the close. With the
# captured cookie and ephemeral secret the client must write the captured
# client stream byte for byte: the key exchange (the exchange hash the host
# signed, the keys derived from it), the AES-256-GCM packets (the nonce
# counter each way, the length as additional data, the padding) and every
# message of the login, the channel, the pty and the shell. The session
# replays whether the server's bytes come whole or one byte at a time, and
# the shell's output is what sshd's pty sent. The refusals: a certificate the
# host does not trust (AUTH_REFUSED), a host that refuses the pty
# (SHELL_REFUSED), and a server offering no curve25519-sha256, no
# AES-256-GCM or no ssh-ed25519 host key, each refused by its name with
# nothing written past the client's KEXINIT. A host key that is not pinned is
# refused before NEWKEYS: the client wrote its identification, KEXINIT and
# X25519 value and nothing else, so no credential left it.
# =============================================================================

from std.pathlib import Path
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from encoding import hex_decode
from ssh_keys import CERTIFICATE_TYPE, parse_certificate, parse_public_key

from ssh_client import (
    ClientRandom,
    ShellLogin,
    SshClient,
    SshClientError,
    SshClientRefusal,
)

comptime _DIR = "src/ssh_client/tests/fixtures/"
comptime SOFTWARE = "komira_ssh_client_test"
comptime USER = "operator"
comptime SEED_BYTE: UInt8 = 0x5A
comptime SECRET_BYTE: UInt8 = 0x77
comptime COLUMNS: UInt32 = 80
comptime ROWS: UInt32 = 24
# What sshd's pty sent: the shell's prompt, then the echo of `exit` and its
# line end.
comptime SCREEN = "$ exit\r\n"


def _fixture(name: String) raises -> String:
    return String(Path(String(_DIR, name)).read_text().strip())


struct Transcript(Movable):
    """A captured session: the client's whole stream, and the steps (`server`
    bytes, `input` bytes, `close`) in the order they happened."""

    var client: List[UInt8]
    var kinds: List[String]
    var chunks: List[List[UInt8]]

    def __init__(out self, name: String) raises:
        self.client = List[UInt8]()
        self.kinds = List[String]()
        self.chunks = List[List[UInt8]]()
        for line in _fixture(name).split("\n"):
            var fields = String(line).split(" ")
            var kind = String(fields[0])
            if kind == "client":
                self.client = hex_decode(String(fields[1]))
            elif kind == "close":
                self.kinds.append(kind)
                self.chunks.append(List[UInt8]())
            else:
                self.kinds.append(kind)
                self.chunks.append(hex_decode(String(fields[1])))


def _seed() -> Array[UInt8, 32]:
    return Array[UInt8, 32](fill=SEED_BYTE)


def _login() raises -> ShellLogin:
    var certificate = parse_certificate(
        String(CERTIFICATE_TYPE, " ", _fixture("user_cert.b64"))
    )
    return ShellLogin(USER, _seed(), certificate)


def _random() -> ClientRandom:
    var cookie = Array[UInt8, 16](fill=UInt8(0))
    for i in range(16):
        cookie[i] = UInt8(i)
    return ClientRandom(cookie, Array[UInt8, 32](fill=SECRET_BYTE))


def _host_pin() raises -> String:
    return parse_public_key(_fixture("host_ed25519.pub")).fingerprint()


def _client(var pins: List[String]) raises -> SshClient:
    return SshClient(SOFTWARE, pins^, _login(), COLUMNS, ROWS, _random())


def _pinned_client() raises -> SshClient:
    var pins = List[String]()
    pins.append(_host_pin())
    return _client(pins^)


def _take(mut client: SshClient, mut sent: List[UInt8]):
    for b in client.outgoing():
        sent.append(b)


def _feed(
    mut client: SshClient, bytes: List[UInt8], piece: Int, mut sent: List[UInt8]
) raises SshClientError:
    """Gives `bytes` to the client whole (`piece` 0) or `piece` bytes at a
    time, taking what it writes after each."""
    if piece == 0:
        client.receive(Span(bytes))
        _take(client, sent)
        return
    var at = 0
    while at < len(bytes):
        var end = min(at + piece, len(bytes))
        client.receive(Span(bytes)[at:end])
        _take(client, sent)
        at = end


struct Outcome(Movable):
    """What a replay ended with: the bytes the client wrote, the shell's
    output, how much of each input `send` took and whether the shell was
    open when it was given, and the refusal (`refused` False when none)."""

    var sent: List[UInt8]
    var screen: List[UInt8]
    var taken: List[Int]
    var open_at_input: List[Bool]
    var refused: Bool
    var refusal: SshClientRefusal
    var message: String

    def __init__(out self):
        self.sent = List[UInt8]()
        self.screen = List[UInt8]()
        self.taken = List[Int]()
        self.open_at_input = List[Bool]()
        self.refused = False
        self.refusal = SshClientRefusal.CLOSED
        self.message = String("")


def _drive(
    t: Transcript, mut client: SshClient, piece: Int, mut outcome: Outcome
) raises SshClientError:
    for i in range(len(t.kinds)):
        if t.kinds[i] == "server":
            _feed(client, t.chunks[i], piece, outcome.sent)
        elif t.kinds[i] == "input":
            outcome.open_at_input.append(client.is_open())
            outcome.taken.append(client.send(Span(t.chunks[i])))
            _take(client, outcome.sent)
        else:
            client.close()
            _take(client, outcome.sent)
        for b in client.output():
            outcome.screen.append(b)


def _replay(name: String, mut client: SshClient, piece: Int) raises -> Outcome:
    var t = Transcript(name)
    var outcome = Outcome()
    _take(client, outcome.sent)
    try:
        _drive(t, client, piece, outcome)
    except e:
        _take(client, outcome.sent)
        outcome.refused = True
        outcome.refusal = e.refusal
        outcome.message = e.message.copy()
    # Every input reached was given to an open shell and taken whole; a
    # session that was not refused reached them all.
    var inputs = 0
    for i in range(len(t.kinds)):
        if t.kinds[i] == "input" and inputs < len(outcome.taken):
            assert_true(outcome.open_at_input[inputs])
            assert_equal(outcome.taken[inputs], len(t.chunks[i]))
            inputs += 1
        elif t.kinds[i] == "input":
            assert_true(outcome.refused)
    return outcome^


def _text(bytes: List[UInt8]) -> String:
    return String(unsafe_from_utf8=Span(bytes))


def _assert_same(sent: List[UInt8], captured: List[UInt8]) raises:
    assert_equal(len(sent), len(captured))
    for i in range(len(captured)):
        if sent[i] != captured[i]:
            raise Error(String("the client's byte ", i, " differs from the capture"))


def _assert_refused(outcome: Outcome, refusal: SshClientRefusal, message: String) raises:
    assert_true(outcome.refused)
    assert_equal(String(outcome.refusal), String(refusal))
    assert_equal(outcome.message, message)


def test_the_session_replays_byte_for_byte() raises:
    var client = _pinned_client()
    var outcome = _replay("session.txt", client, 0)
    assert_false(outcome.refused, outcome.message)
    _assert_same(outcome.sent, Transcript("session.txt").client)
    assert_equal(_text(outcome.screen), SCREEN)
    assert_true(client.shell_ended())
    assert_false(client.is_open())


def test_the_session_replays_one_byte_at_a_time() raises:
    var client = _pinned_client()
    var outcome = _replay("session.txt", client, 1)
    assert_false(outcome.refused, outcome.message)
    _assert_same(outcome.sent, Transcript("session.txt").client)
    assert_equal(_text(outcome.screen), SCREEN)


def test_the_session_replays_in_odd_pieces() raises:
    var client = _pinned_client()
    var outcome = _replay("session.txt", client, 37)
    assert_false(outcome.refused, outcome.message)
    _assert_same(outcome.sent, Transcript("session.txt").client)


def test_a_certificate_the_host_does_not_trust_is_refused() raises:
    var client = _pinned_client()
    var outcome = _replay("auth_refused.txt", client, 0)
    _assert_refused(
        outcome, SshClientRefusal.AUTH_REFUSED, "the host refused the certificate"
    )
    _assert_same(outcome.sent, Transcript("auth_refused.txt").client)


def test_a_host_that_refuses_the_pty_is_refused() raises:
    var client = _pinned_client()
    var outcome = _replay("pty_refused.txt", client, 0)
    _assert_refused(outcome, SshClientRefusal.SHELL_REFUSED, "the host refused the pty")
    _assert_same(outcome.sent, Transcript("pty_refused.txt").client)


def _assert_kexinit_refused(
    name: String, refusal: SshClientRefusal, message: String
) raises:
    var client = _pinned_client()
    var outcome = _replay(name, client, 0)
    _assert_refused(outcome, refusal, message)
    # The client's identification and KEXINIT, and nothing after.
    _assert_same(outcome.sent, Transcript(name).client)
    var fresh = _pinned_client()
    _assert_same(outcome.sent, fresh.outgoing())


def test_a_server_without_curve25519_sha256_is_refused_by_name() raises:
    _assert_kexinit_refused(
        "no_curve25519.txt",
        SshClientRefusal.NO_KEY_EXCHANGE,
        "the server offers no curve25519-sha256 key exchange",
    )


def test_a_server_without_aes256_gcm_is_refused_by_name() raises:
    _assert_kexinit_refused(
        "no_aes256_gcm.txt",
        SshClientRefusal.NO_CIPHER,
        "the server offers no AES-256-GCM cipher in one direction",
    )


def test_a_server_without_an_ed25519_host_key_is_refused_by_name() raises:
    _assert_kexinit_refused(
        "no_ed25519_host_key.txt",
        SshClientRefusal.NO_HOST_KEY_TYPE,
        "the server offers no ssh-ed25519 host key",
    )


def test_a_host_key_off_the_pins_is_refused_before_any_credential() raises:
    var pins = List[String]()
    # The CA's key: a pin of the right form, not the host's.
    pins.append(parse_public_key(_fixture("ca_ed25519.pub")).fingerprint())
    var client = _client(pins^)
    var outcome = _replay("session.txt", client, 0)
    _assert_refused(
        outcome,
        SshClientRefusal.HOST_KEY_NOT_PINNED,
        "the host's key is not one of the pinned keys",
    )
    # The identification and KEXINIT a fresh client writes, then the 48-byte
    # packet of its X25519 value: no NEWKEYS, no login.
    var fresh = _pinned_client()
    var opening = len(fresh.outgoing())
    assert_equal(len(outcome.sent), opening + 48)
    var captured = Transcript("session.txt").client.copy()
    for i in range(len(outcome.sent)):
        assert_equal(outcome.sent[i], captured[i])


def test_a_second_pin_that_matches_is_enough() raises:
    var pins = List[String]()
    pins.append(parse_public_key(_fixture("ca_ed25519.pub")).fingerprint())
    pins.append(_host_pin())
    var client = _client(pins^)
    var outcome = _replay("session.txt", client, 0)
    assert_false(outcome.refused, outcome.message)
    _assert_same(outcome.sent, Transcript("session.txt").client)


def _receive_refusal(mut client: SshClient) raises -> SshClientError:
    var bytes = List[UInt8]()
    bytes.append(0)
    try:
        client.receive(Span(bytes))
    except e:
        return e^
    raise Error("accepted")


def _send_refusal(mut client: SshClient) raises -> SshClientError:
    var bytes = List[UInt8]()
    bytes.append(0)
    try:
        _ = client.send(Span(bytes))
    except e:
        return e^
    raise Error("accepted")


def _resize_refusal(mut client: SshClient) raises -> SshClientError:
    try:
        client.resize(100, 40)
    except e:
        return e^
    raise Error("accepted")


def test_a_stopped_client_takes_nothing_more() raises:
    var client = _pinned_client()
    _ = _replay("auth_refused.txt", client, 0)
    var received = _receive_refusal(client)
    assert_equal(String(received.refusal), "CLOSED")
    assert_equal(String(received), "the client has stopped")
    var sent = _send_refusal(client)
    assert_equal(String(sent.refusal), "CLOSED")
    assert_equal(String(sent), "the shell is closed")
    var resized = _resize_refusal(client)
    assert_equal(String(resized.refusal), "CLOSED")
    client.close()
    assert_equal(len(client.outgoing()), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
