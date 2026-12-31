# =============================================================================
# ssh_keys/private_key.mojo — an Ed25519 private key, and the unencrypted
# `openssh-key-v1` file `ssh-keygen -t ed25519 -N ''` writes.
# =============================================================================
#
# The file (OpenSSH's PROTOCOL.key) is base64 between the lines
# `-----BEGIN OPENSSH PRIVATE KEY-----` and `-----END OPENSSH PRIVATE
# KEY-----`: the magic `openssh-key-v1` and a NUL; the cipher, the KDF and the
# KDF's options (`none`, `none` and empty when not encrypted); the number of
# keys (1); the public key blob; and the private section: two equal check
# numbers, the type `ssh-ed25519`, the public key, the 64-byte secret (the
# seed, then the public key again), the comment, and padding 1, 2, 3 ... to a
# multiple of 8.
#
# The public key of a seed and every signature are `crypto`'s (aws-lc's
# `ED25519_keypair_from_seed` and `ED25519_sign`). The seed is zeroed when the
# key is dropped. The bytes the base64 decodes to, and the copy of the secret,
# are zeroed once read, whether the file is read or refused; the text the
# caller gave, and the base64 taken from it, are the caller's to wipe. No
# message of a refusal holds a byte of the file.
# =============================================================================

from crypto import ed25519_pubkey_from_seed, ed25519_sign
from crypto.zeroize import zeroize_inline_array, zeroize_list

from ssh_keys.error import SshKeyError, SshKeyRefusal
from ssh_keys.public_key import KEY_TYPE, Ed25519PublicKey
from ssh_keys.wire import _Reader, _base64, _equal, _is_text, _list_of

comptime _BEGIN = "-----BEGIN OPENSSH PRIVATE KEY-----"
comptime _END = "-----END OPENSSH PRIVATE KEY-----"
comptime _MAGIC = "openssh-key-v1"

comptime _OUTSIDE = "a private key file with text outside its BEGIN and END lines"
comptime _NOT_BASE64 = "a private key file whose body is not base64"
comptime _NOT_V1 = "not an openssh-key-v1 private key file"
comptime _ENCRYPTED = "an encrypted private key file"
comptime _NOT_ONE = "a private key file that does not hold exactly one key"
comptime _AFTER = "bytes after the end of the private key file"
comptime _CHECKS = "a private key file whose check numbers differ"
comptime _TYPE = "a private key of a type other than ssh-ed25519"
comptime _SECRET = "a private key whose secret is not 64 bytes"
comptime _PADDING = "a private key file whose padding is not 1, 2, 3 and so on"
comptime _HALVES = "a private key whose public halves differ"
comptime _SEED = "a private key whose seed does not make its public key"
comptime _TRUNCATED = "the private key file ends inside a field"


def _crypto_public(seed: Span[UInt8, _]) raises SshKeyError -> Array[UInt8, 32]:
    """`crypto`'s public key of `seed`. Raises `CRYPTO` when `crypto` refuses
    (a seed shorter than 32 bytes, or a failure of aws-lc)."""
    try:
        return ed25519_pubkey_from_seed(seed)
    except:
        raise SshKeyError(
            SshKeyRefusal.CRYPTO,
            "the Ed25519 public key of a seed could not be made",
        )


def _crypto_sign(
    seed: Span[UInt8, _], message: Span[UInt8, _]
) raises SshKeyError -> List[UInt8]:
    """`crypto`'s Ed25519 signature of `message` under `seed`. Raises `CRYPTO`
    when `crypto` refuses (a seed shorter than 32 bytes, or a failure of
    aws-lc)."""
    try:
        return _list_of(ed25519_sign(seed, message))
    except:
        raise SshKeyError(SshKeyRefusal.CRYPTO, "the Ed25519 signer failed")


def _public_of(seed: Array[UInt8, 32]) raises SshKeyError -> Array[UInt8, 32]:
    """`_crypto_public` of `seed`, zeroing the copy it hands to `crypto`. A
    32-byte seed is one `crypto` never refuses short of a failure of aws-lc,
    which leaves the copy to the allocator unzeroed."""
    var bytes = _list_of(seed)
    var public = _crypto_public(Span(bytes))
    zeroize_list(bytes)
    return public^


struct Ed25519PrivateKey(Movable):
    """An Ed25519 private key: its 32-byte seed (RFC 8032 section 5.1.5) and
    the public key the seed makes. It is not copied and not written: the seed
    leaves it only into `crypto`'s signer, and is zeroed when it is dropped."""

    var _seed: Array[UInt8, 32]
    var _public: Ed25519PublicKey

    def __init__(out self, seed: Array[UInt8, 32]) raises SshKeyError:
        """The key of `seed`. Raises `CRYPTO` when `crypto` cannot make its
        public key."""
        var public = _public_of(seed)
        self._seed = seed.copy()
        self._public = Ed25519PublicKey(public)

    def __deinit__(deinit self):
        zeroize_inline_array(self._seed)

    def public_key(self) -> Ed25519PublicKey:
        """The public key of the seed."""
        return self._public.copy()

    def _sign(self, message: Span[UInt8, _]) raises SshKeyError -> List[UInt8]:
        """The 64-byte Ed25519 signature of `message` (`crypto`'s). The copy
        of the seed handed to `crypto` is zeroed, unless aws-lc fails."""
        var seed = _list_of(self._seed)
        var signature = _crypto_sign(Span(seed), message)
        zeroize_list(seed)
        return signature^


def _bad_private(message: String) -> SshKeyError:
    return SshKeyError(SshKeyRefusal.BAD_PRIVATE_KEY, message.copy())


def _find(hay: Span[UInt8, _], needle: String, start: Int) -> Int:
    """The first index at or after `start` where `needle` begins in `hay`,
    or -1."""
    var n = needle.as_bytes()
    var last = len(hay) - len(n)
    for i in range(start, last + 1):
        var j = 0
        while j < len(n) and hay[i + j] == n[j]:
            j += 1
        if j == len(n):
            return i
    return -1


def _is_space(b: UInt8) -> Bool:
    return b == 0x20 or b == 0x09 or b == 0x0A or b == 0x0D


def _body(text: String) raises SshKeyError -> String:
    """The base64 between the one BEGIN line and the one END line of `text`,
    with its line breaks and spaces taken out. Only spaces and line breaks
    may stand before the BEGIN line and after the END line."""
    var bytes = text.as_bytes()
    var first = 0
    while first < len(bytes) and _is_space(bytes[first]):
        first += 1
    var last = len(bytes)
    while last > first and _is_space(bytes[last - 1]):
        last -= 1
    if _find(bytes, _BEGIN, first) != first:
        raise _bad_private(_OUTSIDE)
    var start = first + _BEGIN.byte_length()
    var end = _find(bytes, _END, start)
    if end < 0 or end + _END.byte_length() != last:
        raise _bad_private(_OUTSIDE)
    var body = List[UInt8](capacity=end - start)
    for i in range(start, end):
        if not _is_space(bytes[i]):
            body.append(bytes[i])
    # Bytes of a String with ASCII bytes taken out are still UTF-8.
    var out = String(unsafe_from_utf8=Span(body))
    zeroize_list(body)
    return out^


def _check_padding(padding: List[UInt8]) raises SshKeyError:
    """The padding `ssh-keygen` writes: 1, 2, 3 ... and fewer than 8."""
    if len(padding) >= 8:
        raise _bad_private(_PADDING)
    for i in range(len(padding)):
        if Int(padding[i]) != i + 1:
            raise _bad_private(_PADDING)


def _private_section(
    var private: List[UInt8],
    outer_blob: List[UInt8],
    mut secret: List[UInt8],
) raises SshKeyError -> Ed25519PrivateKey:
    """The key of the private section `private` of a file whose public key
    blob is `outer_blob`. The section's secret is read into `secret`, which
    holds only zeros when this returns or raises; the section's copy is
    zeroed too."""
    var read = _Reader(private^, _TRUNCATED)
    var public = List[UInt8]()
    var seed = Array[UInt8, 32](fill=UInt8(0))
    try:
        if read.u32() != read.u32():
            raise _bad_private(_CHECKS)
        var key_type = read.string()
        if not _is_text(Span(key_type), KEY_TYPE):
            raise _bad_private(_TYPE)
        public = read.string()
        secret = read.string()
        _ = read.string()  # The comment.
        if len(secret) != 64:
            raise _bad_private(_SECRET)
        var padding = read.rest()
        _check_padding(padding)
        var outer = _Reader(outer_blob.copy(), _TRUNCATED)
        var outer_type = outer.string()
        if not _is_text(Span(outer_type), KEY_TYPE):
            raise _bad_private(_TYPE)
        var stated = outer.string()
        var halves = (
            outer.done()
            and len(public) == 32
            and _equal(Span(stated), Span(public))
        )
        if halves:
            for i in range(32):
                if secret[32 + i] != public[i]:
                    halves = False
        if not halves:
            raise _bad_private(_HALVES)
        for i in range(32):
            seed[i] = secret[i]
        zeroize_list(secret)
        read.wipe()
    except e:
        zeroize_list(secret)
        read.wipe()
        raise e^
    # A 32-byte seed is one `crypto` takes; only a failure of aws-lc raises
    # here, and then the seed's copy is left to the allocator unzeroed.
    var key = Ed25519PrivateKey(seed)
    zeroize_inline_array(seed)
    var made = _list_of(key.public_key().bytes())
    if not _equal(Span(made), Span(public)):
        raise _bad_private(_SEED)
    return key^


def parse_private_key(text: String) raises SshKeyError -> Ed25519PrivateKey:
    """The key of an unencrypted Ed25519 `openssh-key-v1` private key file,
    as `ssh-keygen -t ed25519 -N ''` writes it. Spaces and line breaks may
    stand around the armor and between the lines of the body.

    Raises `BAD_PRIVATE_KEY` for text outside the one BEGIN and END line, a
    body that is not base64, a wrong magic, an encrypted file, a file of no
    key or more than one, bytes after the file's end, check numbers that
    differ, a key type other than `ssh-ed25519`, a secret that is not 64
    bytes, padding other than 1, 2, 3 ..., a public key stated twice
    differently, or a seed that does not make the stated public key;
    `TRUNCATED` for a file that ends inside a field. No message holds a byte
    of the file.
    """
    var file = _base64(_body(text), SshKeyRefusal.BAD_PRIVATE_KEY, _NOT_BASE64)
    var magic = _MAGIC.as_bytes()
    var plain = len(file) > len(magic)
    if plain:
        for i in range(len(magic)):
            if file[i] != magic[i]:
                plain = False
        plain = plain and file[len(magic)] == 0
    if not plain:
        zeroize_list(file)
        raise _bad_private(_NOT_V1)
    var read = _Reader(file^, _TRUNCATED)
    # The magic and its NUL, which the file was just checked to begin with.
    _ = read.bytes(len(magic) + 1)
    try:
        var cipher = read.string()
        var kdf = read.string()
        var options = read.string()
        if (
            not _is_text(Span(cipher), "none")
            or not _is_text(Span(kdf), "none")
            or len(options) > 0
        ):
            raise _bad_private(_ENCRYPTED)
        if read.u32() != 1:
            raise _bad_private(_NOT_ONE)
        var outer_blob = read.string()
        var private = read.string()
        if not read.done():
            zeroize_list(private)
            raise _bad_private(_AFTER)
        read.wipe()
        var secret = List[UInt8]()
        return _private_section(private^, outer_blob, secret)
    except e:
        read.wipe()
        raise e^
