# =============================================================================
# ssh_keys/public_key.mojo — `ssh-ed25519` public keys: the line of
# `authorized_keys`, the key blob, and the `SHA256:` fingerprint.
# =============================================================================
#
# The key blob is the string `ssh-ed25519` and the string of the key's 32
# bytes (RFC 8709 section 4). A public key line is the type, the base64 of the
# blob and an optional comment, on one line, with no options before the type.
# The fingerprint is what `ssh-keygen -l` prints: `SHA256:` and the SHA-256 of
# the blob in base64 without its padding, 43 characters. The hash is
# `crypto`'s (aws-lc).
# =============================================================================

from crypto import sha256
from encoding import base64_encode

from ssh_keys.error import SshKeyError, SshKeyRefusal
from ssh_keys.wire import (
    _Reader,
    _base64,
    _fields,
    _has_break,
    _is_text,
    _list_of,
    _put_string,
    _put_text,
)

comptime KEY_TYPE = "ssh-ed25519"
"""The type of the one key type the package reads and writes."""

comptime MAX_PUBLIC_KEY_LINE = 4096
"""The most bytes of a public key line `parse_public_key` reads."""


def fingerprint(blob: Span[UInt8, _]) -> String:
    """The fingerprint of the key blob `blob`, as `ssh-keygen -l` prints it:
    `SHA256:` and the SHA-256 of the blob in unpadded base64."""
    var digest = _list_of(sha256(blob))
    var padded = base64_encode(Span(digest))
    # Base64 is ASCII and `=` comes only at its end: dropping it leaves
    # UTF-8.
    var unpadded = List[UInt8](capacity=padded.byte_length())
    for b in padded.as_bytes():
        if b != UInt8(ord("=")):
            unpadded.append(b)
    return String("SHA256:", String(unsafe_from_utf8=Span(unpadded)))


struct Ed25519PublicKey(Copyable, Equatable, Movable):
    """An Ed25519 public key: its 32 bytes."""

    var _bytes: Array[UInt8, 32]

    def __init__(out self, bytes: Array[UInt8, 32]):
        self._bytes = bytes.copy()

    def bytes(self) -> Array[UInt8, 32]:
        """The key's 32 bytes."""
        return self._bytes.copy()

    def blob(self) -> List[UInt8]:
        """The key blob: the string `ssh-ed25519` and the string of the 32
        bytes."""
        var out = List[UInt8](capacity=51)
        _put_text(out, KEY_TYPE)
        var key = _list_of(self._bytes)
        _put_string(out, Span(key))
        return out^

    def line(self) -> String:
        """The key as a line of `authorized_keys`, with no comment."""
        var blob = self.blob()
        return String(KEY_TYPE, " ", base64_encode(Span(blob)))

    def fingerprint(self) -> String:
        """The fingerprint `ssh-keygen -l` prints for the key."""
        var blob = self.blob()
        return fingerprint(Span(blob))

    def __eq__(self, other: Self) -> Bool:
        for i in range(32):
            if self._bytes[i] != other._bytes[i]:
                return False
        return True


def _bad_public(message: String) -> SshKeyError:
    return SshKeyError(SshKeyRefusal.BAD_PUBLIC_KEY, message.copy())


def _key_of(bytes: List[UInt8]) -> Ed25519PublicKey:
    """The key of 32 `bytes`, checked by the caller."""
    var key = Array[UInt8, 32](fill=UInt8(0))
    for i in range(32):
        key[i] = bytes[i]
    return Ed25519PublicKey(key)


def _read_key_blob(
    blob: List[UInt8], type_field: String
) raises SshKeyError -> Ed25519PublicKey:
    """The key of the blob of a public key line whose type field is
    `type_field`."""
    var read = _Reader(blob.copy(), "the key ends inside a field")
    var kind = read.string()
    if not _is_text(Span(kind), type_field):
        raise _bad_public("a key type field that differs from the key's own type")
    if not _is_text(Span(kind), KEY_TYPE):
        raise _bad_public("a key type other than ssh-ed25519")
    var key = read.string()
    if len(key) != 32:
        raise _bad_public("an ssh-ed25519 key that is not 32 bytes")
    if not read.done():
        raise _bad_public("bytes after the end of the key")
    return _key_of(key)


def parse_public_key(line: String) raises SshKeyError -> Ed25519PublicKey:
    """The key of a public key line in `authorized_keys` syntax: the type, the
    base64 key blob and an optional comment, separated by spaces or tabs.

    Raises `BAD_PUBLIC_KEY` for a line longer than `MAX_PUBLIC_KEY_LINE`
    bytes, a line holding a line break or a NUL, a line of fewer than two
    fields, a blob that is not base64, a type field that is not the blob's
    type, a key type other than `ssh-ed25519`, a key that is not 32 bytes and
    bytes after the key; `TRUNCATED` for a blob that ends inside a field.
    """
    if line.byte_length() > MAX_PUBLIC_KEY_LINE:
        raise _bad_public("a public key line longer than 4096 bytes")
    if _has_break(line):
        raise _bad_public("a public key line holding a line break or NUL")
    var fields = _fields(line)
    if len(fields) < 2:
        raise _bad_public("a public key line with no key field")
    var blob = _base64(
        fields[1],
        SshKeyRefusal.BAD_PUBLIC_KEY,
        "a public key that is not base64",
    )
    return _read_key_blob(blob, fields[0])
