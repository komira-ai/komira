# =============================================================================
# ssh_client/tests/test_clear_refusals.mojo — what the client refuses before
# any packet is encrypted, each by its name and exact message: the server's
# identification (a line too long, too many lines before it, a version other
# than 2.0), a packet in clear of the wrong size or padding, a KEXINIT that
# offers no `none` compression, the cipher one way only, a name only as a
# prefix of another, or that is cut short; and a key exchange reply that is
# malformed or carries a low-order X25519 value. And what it takes: lines
# before the identification, an identification without CR, `SSH-1.99-`, and
# bytes that arrive one at a time.
# =============================================================================

from std.pathlib import Path
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from crypto import ed25519_pubkey_from_seed
from ssh_keys import CERTIFICATE_TYPE, parse_certificate

from ssh_client import (
    MAX_PACKET,
    ClientRandom,
    ShellLogin,
    SshClient,
    SshClientError,
)

comptime SERVER_ID = "SSH-2.0-scripted"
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


def plain_packet(payload: Span[UInt8, _]) -> List[UInt8]:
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


def server_kexinit(
    kex: String, host_key: String, cipher: String, compression: String
) -> List[UInt8]:
    var out = message(20)
    for i in range(16):
        out.append(UInt8(0xC0 + i))
    put_text(out, kex)
    put_text(out, host_key)
    put_text(out, cipher)
    put_text(out, cipher)
    put_text(out, "hmac-sha2-256")
    put_text(out, "hmac-sha2-256")
    put_text(out, compression)
    put_text(out, compression)
    put_text(out, "")
    put_text(out, "")
    out.append(0)
    put_u32(out, 0)
    return out^


def default_kexinit() -> List[UInt8]:
    return server_kexinit(
        "curve25519-sha256", "ssh-ed25519", CIPHER_NAME, "none"
    )


def identification(line: String) -> List[UInt8]:
    var out = List[UInt8]()
    put_bytes(out, line.as_bytes())
    out.append(0x0D)
    out.append(0x0A)
    return out^


def hello(kexinit: List[UInt8]) -> List[UInt8]:
    var out = identification(SERVER_ID)
    put_bytes(out, Span(plain_packet(Span(kexinit))))
    return out^


def host_blob() raises -> List[UInt8]:
    var blob = List[UInt8]()
    put_text(blob, "ssh-ed25519")
    var public = ed25519_pubkey_from_seed(Span(Array[UInt8, 32](fill=UInt8(0x44))))
    put_u32(blob, 32)
    for i in range(32):
        blob.append(public[i])
    return blob^


def new_client() raises -> SshClient:
    var line = Path("src/ssh_client/tests/fixtures/user_cert.b64").read_text().strip()
    var certificate = parse_certificate(String(CERTIFICATE_TYPE, " ", line))
    var login = ShellLogin("operator", Array[UInt8, 32](fill=UInt8(0x5A)), certificate)
    var pins = List[String]()
    pins.append("SHA256:Zi9FqXH/V7dUEwWNTUIDR6/lpXyMZAs4WfnwOPff9pY")
    var random = ClientRandom(
        Array[UInt8, 16](fill=UInt8(1)), Array[UInt8, 32](fill=UInt8(0x77))
    )
    return SshClient("komira", pins^, login^, 80, 24, random^)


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


def _wrote_ecdh_init(mut client: SshClient) -> Bool:
    """Whether the client has just written its X25519 value: one clear
    packet of message 30."""
    var sent = client.outgoing()
    return len(sent) == 48 and sent[5] == 30


# --- the identification --------------------------------------------------------


def test_lines_before_the_identification_are_passed_over() raises:
    var client = new_client()
    _ = client.outgoing()
    var bytes = List[UInt8]()
    put_bytes(bytes, "a banner line\r\n".as_bytes())
    put_bytes(bytes, "another, ending in LF only\n".as_bytes())
    put_bytes(bytes, "\n".as_bytes())
    put_bytes(bytes, Span(hello(default_kexinit())))
    give(client, bytes)
    assert_true(_wrote_ecdh_init(client))


def test_an_identification_without_cr_and_ssh_1_99_are_taken() raises:
    var client = new_client()
    _ = client.outgoing()
    var bytes = List[UInt8]()
    put_bytes(bytes, "SSH-1.99-old\n".as_bytes())
    put_bytes(bytes, Span(plain_packet(Span(default_kexinit()))))
    give(client, bytes)
    assert_true(_wrote_ecdh_init(client))


def test_bytes_one_at_a_time_reach_the_same_point() raises:
    var client = new_client()
    _ = client.outgoing()
    var bytes = hello(default_kexinit())
    for i in range(len(bytes) - 1):
        client.receive(Span(bytes)[i : i + 1])
        assert_equal(len(client.outgoing()), 0)
    client.receive(Span(bytes)[len(bytes) - 1 : len(bytes)])
    assert_true(_wrote_ecdh_init(client))


def test_fifty_lines_before_the_identification_are_taken_and_51_refused() raises:
    var taken = new_client()
    var lines = List[UInt8]()
    for _ in range(50):
        put_bytes(lines, "x\r\n".as_bytes())
    give(taken, lines)
    var refused = new_client()
    put_bytes(lines, "x\r\n".as_bytes())
    assert_refused(
        refused,
        lines,
        "BAD_IDENTIFICATION",
        "more than 50 lines before the server's identification",
    )


def test_a_line_longer_than_255_bytes_is_refused() raises:
    # 253 bytes and CR LF: the longest line, taken.
    var client = new_client()
    var longest = identification(String("x") * 253)
    give(client, longest)
    # 255 bytes with no line end yet: refused before more arrives.
    var refused = new_client()
    var long = List[UInt8]()
    put_bytes(long, (String("x") * 255).as_bytes())
    assert_refused(
        refused,
        long,
        "BAD_IDENTIFICATION",
        "a line from the server longer than 255 bytes",
    )


def test_a_server_that_does_not_speak_ssh_2_is_refused() raises:
    for version in ["SSH-1.5-old", "SSH-2.1-new", "SSH-"]:
        var client = new_client()
        assert_refused(
            client,
            identification(version),
            "BAD_IDENTIFICATION",
            "a server that does not speak SSH 2.0",
        )


# --- packets in clear, the KEXINIT and the key exchange reply ----------------


def test_a_packet_of_the_wrong_size_or_padding_is_refused() raises:
    var cases = List[List[UInt8]]()
    var messages = List[String]()
    var long = List[UInt8]()
    put_u32(long, UInt32(MAX_PACKET + 4))
    cases.append(long^)
    messages.append("a packet longer than the client reads")
    var short = List[UInt8]()
    put_u32(short, 4)
    cases.append(short^)
    messages.append("a packet too short to hold a message")
    var ragged = List[UInt8]()
    put_u32(ragged, 13)
    cases.append(ragged^)
    messages.append("a packet that is not a whole number of blocks")
    var padded = List[UInt8]()
    put_u32(padded, 12)
    padded.append(11)
    for _ in range(11):
        padded.append(0)
    cases.append(padded^)
    messages.append("a packet whose padding length is out of range")
    var thin = List[UInt8]()
    put_u32(thin, 12)
    thin.append(3)
    for _ in range(11):
        thin.append(20)
    cases.append(thin^)
    messages.append("a packet whose padding length is out of range")
    for i in range(len(cases)):
        var client = new_client()
        var hello = identification(SERVER_ID)
        put_bytes(hello, Span(cases[i]))
        assert_refused(client, hello, "BAD_PACKET", messages[i])


def _assert_kexinit_refused(kexinit: List[UInt8], refusal: String, text: String) raises:
    var client = new_client()
    assert_refused(client, hello(kexinit), refusal, text)


def test_a_server_without_none_compression_is_refused_by_name() raises:
    _assert_kexinit_refused(
        server_kexinit("curve25519-sha256", "ssh-ed25519", CIPHER_NAME, "zlib"),
        "NO_COMPRESSION_NONE",
        "the server offers no uncompressed transport in one direction",
    )


def test_a_cipher_offered_one_way_only_is_refused() raises:
    var kexinit = message(20)
    for _ in range(16):
        kexinit.append(0)
    put_text(kexinit, "curve25519-sha256")
    put_text(kexinit, "ssh-ed25519")
    put_text(kexinit, CIPHER_NAME)
    put_text(kexinit, "aes128-ctr")
    for _ in range(2):
        put_text(kexinit, "hmac-sha2-256")
    for _ in range(2):
        put_text(kexinit, "none")
    for _ in range(2):
        put_text(kexinit, "")
    kexinit.append(0)
    put_u32(kexinit, 0)
    _assert_kexinit_refused(
        kexinit^,
        "NO_CIPHER",
        "the server offers no AES-256-GCM cipher in one direction",
    )


def test_none_compression_offered_one_way_only_is_refused() raises:
    var kexinit = message(20)
    for _ in range(16):
        kexinit.append(0)
    put_text(kexinit, "curve25519-sha256")
    put_text(kexinit, "ssh-ed25519")
    for _ in range(2):
        put_text(kexinit, CIPHER_NAME)
    for _ in range(2):
        put_text(kexinit, "hmac-sha2-256")
    put_text(kexinit, "none")
    put_text(kexinit, "zlib")
    for _ in range(2):
        put_text(kexinit, "")
    kexinit.append(0)
    put_u32(kexinit, 0)
    _assert_kexinit_refused(
        kexinit^,
        "NO_COMPRESSION_NONE",
        "the server offers no uncompressed transport in one direction",
    )


def test_a_message_before_the_kexinit_or_the_reply_is_refused() raises:
    comptime text = "a message the client does not expect here"
    # In place of the server's KEXINIT.
    var early = new_client()
    var service = identification(SERVER_ID)
    put_bytes(service, Span(plain_packet(Span(message(6)))))
    assert_refused(early, service, "BAD_PACKET", text)
    # In place of its key exchange reply.
    var late = new_client()
    give(late, hello(default_kexinit()))
    assert_refused(late, plain_packet(Span(message(21))), "BAD_PACKET", text)


def test_names_are_matched_whole_not_as_prefixes() raises:
    _assert_kexinit_refused(
        server_kexinit(
            "curve25519-sha256-extra,curve25519-sha25",
            "ssh-ed25519",
            CIPHER_NAME,
            "none",
        ),
        "NO_KEY_EXCHANGE",
        "the server offers no curve25519-sha256 key exchange",
    )


def test_a_kexinit_cut_short_is_refused() raises:
    var kexinit = message(20)
    for _ in range(16):
        kexinit.append(0)
    put_text(kexinit, "curve25519-sha256")
    _assert_kexinit_refused(
        kexinit^, "BAD_PACKET", "a message that ends inside a field"
    )


def _reply(
    host_blob: List[UInt8], value: List[UInt8], signature: List[UInt8]
) -> List[UInt8]:
    var reply = message(31)
    put_string(reply, Span(host_blob))
    put_string(reply, Span(value))
    put_string(reply, Span(signature))
    return reply^


def _signature_blob(name: String, length: Int) -> List[UInt8]:
    var blob = List[UInt8]()
    put_text(blob, name)
    put_string(blob, Span(List[UInt8](length=length, fill=UInt8(1))))
    return blob^


def _assert_bad_reply(reply: List[UInt8], text: String) raises:
    var client = new_client()
    give(client, hello(default_kexinit()))
    # The client's identification, KEXINIT and X25519 value: what it writes
    # before any reply.
    _ = client.outgoing()
    assert_refused(client, plain_packet(Span(reply)), "BAD_KEY_EXCHANGE", text)


def test_a_malformed_key_exchange_reply_is_refused() raises:
    var value = List[UInt8](length=32, fill=UInt8(9))
    var other_key = List[UInt8]()
    put_text(other_key, "ecdsa-sha2-nistp256")
    put_string(other_key, Span(List[UInt8](length=32, fill=UInt8(1))))
    _assert_bad_reply(
        _reply(other_key, value, _signature_blob("ssh-ed25519", 64)),
        "a host key that is not one ssh-ed25519 key",
    )
    _assert_bad_reply(
        _reply(
            host_blob(),
            List[UInt8](length=31, fill=UInt8(9)),
            _signature_blob("ssh-ed25519", 64),
        ),
        "a server key exchange value that is not 32 bytes",
    )
    _assert_bad_reply(
        _reply(host_blob(), value, _signature_blob("ssh-ed25519", 63)),
        "a host signature that is not one ssh-ed25519 signature",
    )
    _assert_bad_reply(
        _reply(host_blob(), value, _signature_blob("ssh-rsa", 64)),
        "a host signature that is not one ssh-ed25519 signature",
    )
    var short_key = List[UInt8]()
    put_text(short_key, "ssh-ed25519")
    put_string(short_key, Span(List[UInt8](length=31, fill=UInt8(1))))
    _assert_bad_reply(
        _reply(short_key, value, _signature_blob("ssh-ed25519", 64)),
        "a host key that is not one ssh-ed25519 key",
    )
    var long_key = host_blob()
    long_key.append(0)
    _assert_bad_reply(
        _reply(long_key, value, _signature_blob("ssh-ed25519", 64)),
        "a host key that is not one ssh-ed25519 key",
    )
    var long_signature = _signature_blob("ssh-ed25519", 64)
    long_signature.append(0)
    _assert_bad_reply(
        _reply(host_blob(), value, long_signature),
        "a host signature that is not one ssh-ed25519 signature",
    )
    var trailing = _reply(host_blob(), value, _signature_blob("ssh-ed25519", 64))
    trailing.append(0)
    _assert_bad_reply(trailing, "bytes after the server's key exchange reply")


def test_a_low_order_server_value_is_refused() raises:
    # The point of order 1 makes an all-zero shared secret.
    var value = List[UInt8](length=32, fill=UInt8(0))
    value[0] = 1
    _assert_bad_reply(
        _reply(host_blob(), value, _signature_blob("ssh-ed25519", 64)),
        "a server key exchange value that makes a zero secret",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
