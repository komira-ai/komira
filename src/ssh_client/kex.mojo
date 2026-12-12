# =============================================================================
# ssh_client/kex.mojo — the one key exchange the client speaks:
# `curve25519-sha256` (RFC 8731) with an `ssh-ed25519` host key, keys for
# AES-256-GCM as OpenSSH offers it (RFC 5647), no MAC, no compression.
# =============================================================================
#
# The client's KEXINIT offers exactly one name in each list it must fill and
# none in the MAC lists: the cipher's tag is the MAC (OpenSSH negotiates no
# MAC for an AEAD cipher). The server's KEXINIT is refused by the name of
# the first list that lacks the client's choice, in the order of the
# message: key exchange, host key, cipher each way, compression each way.
#
# The exchange hash is RFC 8731 section 3.1's: SHA-256 over the strings
# V_C, V_S, I_C, I_S, K_S, Q_C, Q_S and the mpint K, where K is the X25519
# shared secret read as a big-endian integer. The keys are RFC 4253 section
# 7.2's HASH(K || H || X || session_id) for X in `A` to `D`; one SHA-256
# block covers both the 12-byte IV and the 32-byte key. X25519, SHA-256 and
# Ed25519 are `crypto`'s, over aws-lc.
# =============================================================================

from crypto import Sha256, ed25519_verify, sha256, x25519, x25519_base_mult
from crypto.zeroize import zeroize_inline_array, zeroize_list

from ssh_client.error import SshClientError, SshClientRefusal
from ssh_client.wire import (
    _MSG_KEXINIT,
    _Reader,
    _has_name,
    _is_text,
    _list_of,
    _put_bool,
    _put_bytes,
    _put_mpint,
    _put_string,
    _put_text,
    _put_u32,
)

comptime KEY_EXCHANGE = "curve25519-sha256"
"""The one key exchange the client offers (RFC 8731)."""

comptime HOST_KEY_TYPE = "ssh-ed25519"
"""The one host key type the client offers (RFC 8709)."""

comptime CIPHER = "aes256-gcm" + "@openssh.com"
"""The one cipher the client offers, each way: AES-256-GCM as OpenSSH
names it, the construction of RFC 5647 section 7.1."""

comptime _NONE = "none"


def _refuse(refusal: SshClientRefusal, message: String) -> SshClientError:
    return SshClientError(refusal, message.copy())


def _client_kexinit(cookie: Array[UInt8, 16]) -> List[UInt8]:
    """The client's KEXINIT payload (RFC 4253 section 7.1): the cookie, one
    name in each list it fills, empty MAC and language lists, no guessed
    packet."""
    var out = List[UInt8](capacity=160)
    out.append(_MSG_KEXINIT)
    for i in range(16):
        out.append(cookie[i])
    _put_text(out, KEY_EXCHANGE)
    _put_text(out, HOST_KEY_TYPE)
    _put_text(out, CIPHER)
    _put_text(out, CIPHER)
    _put_u32(out, 0)
    _put_u32(out, 0)
    _put_text(out, _NONE)
    _put_text(out, _NONE)
    _put_u32(out, 0)
    _put_u32(out, 0)
    _put_bool(out, False)
    _put_u32(out, 0)
    return out^


def _check_server_kexinit(var payload: List[UInt8]) raises SshClientError:
    """Refuses, by name, a server KEXINIT that does not offer the client's
    one choice in each list (RFC 4253 section 7.1 picks the client's first
    name the server also offers). The MAC lists are not read: the cipher's
    tag is the MAC. The guessed-packet flag is not read either: a server
    never sends the first packet of this exchange."""
    var r = _Reader(payload^)
    _ = r.byte()
    _ = r.bytes(16)
    var kex = r.string()
    var host_key = r.string()
    var cipher_out = r.string()
    var cipher_in = r.string()
    _ = r.string()
    _ = r.string()
    var compression_out = r.string()
    var compression_in = r.string()
    _ = r.string()
    _ = r.string()
    _ = r.boolean()
    _ = r.u32()
    if not _has_name(Span(kex), KEY_EXCHANGE):
        raise _refuse(
            SshClientRefusal.NO_KEY_EXCHANGE,
            "the server offers no curve25519-sha256 key exchange",
        )
    if not _has_name(Span(host_key), HOST_KEY_TYPE):
        raise _refuse(
            SshClientRefusal.NO_HOST_KEY_TYPE,
            "the server offers no ssh-ed25519 host key",
        )
    if not _has_name(Span(cipher_out), CIPHER) or not _has_name(
        Span(cipher_in), CIPHER
    ):
        raise _refuse(
            SshClientRefusal.NO_CIPHER,
            "the server offers no AES-256-GCM cipher in one direction",
        )
    if not _has_name(Span(compression_out), _NONE) or not _has_name(
        Span(compression_in), _NONE
    ):
        raise _refuse(
            SshClientRefusal.NO_COMPRESSION_NONE,
            "the server offers no uncompressed transport in one direction",
        )


struct _EcdhReply(Movable):
    """The parts of the server's KEX_ECDH_REPLY (RFC 5656 section 4): the host
    key blob K_S, its 32 key bytes, the server's ephemeral key Q_S and the
    64 bytes of its signature."""

    var host_key_blob: List[UInt8]
    var host_key: List[UInt8]
    var server_ephemeral: List[UInt8]
    var signature: List[UInt8]

    def __init__(
        out self,
        var host_key_blob: List[UInt8],
        var host_key: List[UInt8],
        var server_ephemeral: List[UInt8],
        var signature: List[UInt8],
    ):
        self.host_key_blob = host_key_blob^
        self.host_key = host_key^
        self.server_ephemeral = server_ephemeral^
        self.signature = signature^


def _bad_exchange(message: String) -> SshClientError:
    return _refuse(SshClientRefusal.BAD_KEY_EXCHANGE, message)


def _read_ecdh_reply(var payload: List[UInt8]) raises SshClientError -> _EcdhReply:
    """The parts of a KEX_ECDH_REPLY payload, each checked for its form: an
    `ssh-ed25519` key blob of 32 key bytes, a 32-byte Q_S, and an
    `ssh-ed25519` signature of 64 bytes, with nothing after."""
    var r = _Reader(payload^)
    _ = r.byte()
    var blob = r.string()
    var server_ephemeral = r.string()
    var signature_blob = r.string()
    if not r.done():
        raise _bad_exchange("bytes after the server's key exchange reply")
    var key_reader = _Reader(blob.copy())
    var key_type = key_reader.string()
    var key = key_reader.string()
    if (
        not _is_text(Span(key_type), HOST_KEY_TYPE)
        or len(key) != 32
        or not key_reader.done()
    ):
        raise _bad_exchange("a host key that is not one ssh-ed25519 key")
    if len(server_ephemeral) != 32:
        raise _bad_exchange("a server key exchange value that is not 32 bytes")
    var signature_reader = _Reader(signature_blob^)
    var signature_type = signature_reader.string()
    var signature = signature_reader.string()
    if (
        not _is_text(Span(signature_type), HOST_KEY_TYPE)
        or len(signature) != 64
        or not signature_reader.done()
    ):
        raise _bad_exchange("a host signature that is not one ssh-ed25519 signature")
    return _EcdhReply(blob^, key^, server_ephemeral^, signature^)


def _client_ephemeral(secret: Array[UInt8, 32]) -> Array[UInt8, 32]:
    """Q_C: the X25519 public value of the client's ephemeral secret
    (`crypto`'s)."""
    return x25519_base_mult(Span(secret))


def _shared_secret(
    secret: Array[UInt8, 32], server_ephemeral: Span[UInt8, _]
) raises SshClientError -> Array[UInt8, 32]:
    """The X25519 shared secret (`crypto`'s). An all-zero result, which a
    server's low-order point makes, is refused (RFC 8731 section 3)."""
    var shared = x25519(Span(secret), server_ephemeral)
    var any_set = UInt8(0)
    for i in range(32):
        any_set |= shared[i]
    if any_set == 0:
        raise _bad_exchange("a server key exchange value that makes a zero secret")
    return shared^


def _mpint_of(shared: Array[UInt8, 32]) -> List[UInt8]:
    """K as RFC 8731 section 3.1 encodes it into the hash: the 32 bytes read
    as a big-endian integer, written as an mpint."""
    var out = List[UInt8](capacity=37)
    var bytes = _list_of(shared)
    _put_mpint(out, Span(bytes))
    zeroize_list(bytes)
    return out^


def _exchange_hash(
    client_id: Span[UInt8, _],
    server_id: Span[UInt8, _],
    client_kexinit: Span[UInt8, _],
    server_kexinit: Span[UInt8, _],
    host_key_blob: Span[UInt8, _],
    client_ephemeral: Span[UInt8, _],
    server_ephemeral: Span[UInt8, _],
    shared_mpint: Span[UInt8, _],
) -> Array[UInt8, 32]:
    """H of RFC 8731 section 3.1. `shared_mpint` is K already encoded."""
    var data = List[UInt8](
        capacity=len(client_id)
        + len(server_id)
        + len(client_kexinit)
        + len(server_kexinit)
        + len(host_key_blob)
        + len(shared_mpint)
        + 96
    )
    _put_string(data, client_id)
    _put_string(data, server_id)
    _put_string(data, client_kexinit)
    _put_string(data, server_kexinit)
    _put_string(data, host_key_blob)
    _put_string(data, client_ephemeral)
    _put_string(data, server_ephemeral)
    _put_bytes(data, shared_mpint)
    var hash = sha256(Span(data))
    zeroize_list(data)
    return hash^


def _verify_host_signature(
    host_key: Span[UInt8, _],
    exchange_hash: Array[UInt8, 32],
    signature: Span[UInt8, _],
) raises SshClientError:
    """The host's Ed25519 signature over H (`crypto`'s check)."""
    if not ed25519_verify(host_key, Span(exchange_hash), signature):
        raise _refuse(
            SshClientRefusal.BAD_HOST_SIGNATURE,
            "the host's signature over the exchange hash does not verify",
        )


def _derive(
    shared_mpint: Span[UInt8, _],
    exchange_hash: Array[UInt8, 32],
    letter: String,
    session_id: Array[UInt8, 32],
) -> Array[UInt8, 32]:
    """HASH(K || H || X || session_id) of RFC 4253 section 7.2, X being the
    one letter `letter`."""
    var h = Sha256()
    h.update(shared_mpint)
    h.update(Span(exchange_hash))
    h.update(letter.as_bytes())
    h.update(Span(session_id))
    var out = Array[UInt8, 32](fill=UInt8(0))
    h.finalize_into(out)
    return out^


struct _DirectionKeys(Movable):
    """The key and the initial IV of one direction."""

    var key: Array[UInt8, 32]
    var iv: Array[UInt8, 12]

    def __init__(out self, key: Array[UInt8, 32], iv: Array[UInt8, 12]):
        self.key = key.copy()
        self.iv = iv.copy()

    def __deinit__(deinit self):
        zeroize_inline_array(self.key)
        zeroize_inline_array(self.iv)


def _direction_keys(
    shared_mpint: Span[UInt8, _],
    exchange_hash: Array[UInt8, 32],
    session_id: Array[UInt8, 32],
    iv_letter: String,
    key_letter: String,
) -> _DirectionKeys:
    """The key (`key_letter`) and the IV (`iv_letter`, its first 12 bytes) of
    one direction."""
    var iv_block = _derive(shared_mpint, exchange_hash, iv_letter, session_id)
    var key = _derive(shared_mpint, exchange_hash, key_letter, session_id)
    var iv = Array[UInt8, 12](fill=UInt8(0))
    for i in range(12):
        iv[i] = iv_block[i]
    zeroize_inline_array(iv_block)
    var keys = _DirectionKeys(key, iv)
    zeroize_inline_array(key)
    zeroize_inline_array(iv)
    return keys^
