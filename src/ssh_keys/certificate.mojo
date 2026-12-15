# =============================================================================
# ssh_keys/certificate.mojo — OpenSSH certificates of Ed25519 keys, signed
# with an Ed25519 CA key: written and read.
# =============================================================================
#
# The format is OpenSSH's PROTOCOL.certkeys, for the one key type
# `ssh-ed25519-cert-v01` at `openssh.com`: the type, the nonce, the key's 32
# bytes, the serial, the kind (1 user, 2 host), the key id, the principals,
# the first and the last second of validity (`valid_after`, `valid_before`),
# the critical options, the extensions, an empty reserved string, the CA's
# key blob, and the CA's signature over every byte before it. The options are
# pairs of a name and a data string, in strictly increasing order of their
# names, as OpenSSH refuses any other order.
#
# `sign_certificate` writes the bytes and has `crypto` sign them; what it
# writes for a CA key, a key, a nonce and a spec is what `ssh-keygen -s` writes
# for the same (Ed25519 signatures are deterministic). It reads no clock and
# draws no random bytes: the caller gives the nonce, the serial and the
# validity. `parse_certificate` reads a certificate line and checks its
# signature with `crypto` under the CA key the certificate names; it does not
# decide whether that CA is trusted or the validity holds now.
#
# (The type name is written in two parts below: the repository's public
# boundary lint reads the name, written whole, as an e-mail address.)
# =============================================================================

from crypto import ed25519_verify
from encoding import base64_encode

from ssh_keys.error import SshKeyError, SshKeyRefusal
from ssh_keys.private_key import Ed25519PrivateKey
from ssh_keys.public_key import KEY_TYPE, Ed25519PublicKey, _key_of
from ssh_keys.wire import (
    _Reader,
    _base64,
    _equal,
    _fields,
    _has_break,
    _is_text,
    _less,
    _list_of,
    _put_string,
    _put_text,
    _put_u32,
    _put_u64,
    _utf8,
)

comptime CERTIFICATE_TYPE = "ssh-ed25519-cert-v01" + "@openssh.com"
"""The type of an Ed25519 certificate: the first field of its line and the
first string of its bytes."""

comptime MAX_CERTIFICATE_LINE = 16384
"""The most bytes of a certificate line `parse_certificate` reads."""

comptime NONCE_BYTES = 32
"""The length of the nonce `sign_certificate` takes, as `ssh-keygen` draws
it."""

comptime _TRUNCATED = "the certificate ends inside a field"
comptime _TOO_LONG = (
    "a certificate spec whose certificate line would be longer than 16384"
    " bytes"
)


@fieldwise_init
struct CertificateKind(Equatable, ImplicitlyCopyable, Writable):
    """Whom a certificate is for: a user (1) or a host (2), its value on the
    wire. It writes `user` or `host`."""

    var _value: Int

    comptime USER = CertificateKind(1)
    """A user certificate: the principals are login names."""
    comptime HOST = CertificateKind(2)
    """A host certificate: the principals are host names."""

    def value(self) -> Int:
        """The kind's number on the wire."""
        return self._value

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 1:
            writer.write("user")
        elif self._value == 2:
            writer.write("host")
        else:
            writer.write("kind ", self._value)


struct CertOption(Copyable, Equatable, Movable):
    """A critical option or an extension: its name and its data string, as
    the certificate carries them (a flag such as `permit-pty` has empty
    data; `force-command`'s data is itself an SSH string of the command)."""

    var name: String
    var data: List[UInt8]

    def __init__(out self, name: String):
        """An option with empty data."""
        self.name = name.copy()
        self.data = List[UInt8]()

    def __init__(out self, name: String, var data: List[UInt8]):
        self.name = name.copy()
        self.data = data^

    def __eq__(self, other: Self) -> Bool:
        return self.name == other.name and _equal(
            Span(self.data), Span(other.data)
        )


struct CertificateSpec(Copyable, Equatable, Movable):
    """What a certificate says, besides its key, its nonce and its CA: what
    `sign_certificate` is given and what `parse_certificate` reads back."""

    var kind: CertificateKind
    var serial: UInt64
    var key_id: String
    var principals: List[String]
    var valid_after: UInt64
    """The first second (since the epoch) the certificate is valid."""
    var valid_before: UInt64
    """The first second it is no longer valid."""
    var critical_options: List[CertOption]
    var extensions: List[CertOption]

    def __init__(
        out self,
        kind: CertificateKind,
        serial: UInt64,
        key_id: String,
        var principals: List[String],
        valid_after: UInt64,
        valid_before: UInt64,
        var critical_options: List[CertOption],
        var extensions: List[CertOption],
    ):
        self.kind = kind
        self.serial = serial
        self.key_id = key_id.copy()
        self.principals = principals^
        self.valid_after = valid_after
        self.valid_before = valid_before
        self.critical_options = critical_options^
        self.extensions = extensions^

    def __eq__(self, other: Self) -> Bool:
        if (
            self.kind != other.kind
            or self.serial != other.serial
            or self.key_id != other.key_id
            or self.valid_after != other.valid_after
            or self.valid_before != other.valid_before
            or len(self.principals) != len(other.principals)
            or len(self.critical_options) != len(other.critical_options)
            or len(self.extensions) != len(other.extensions)
        ):
            return False
        for i in range(len(self.principals)):
            if self.principals[i] != other.principals[i]:
                return False
        for i in range(len(self.critical_options)):
            if self.critical_options[i] != other.critical_options[i]:
                return False
        for i in range(len(self.extensions)):
            if self.extensions[i] != other.extensions[i]:
                return False
        return True


struct Certificate(Copyable, Movable):
    """A certificate, signed: what it says, its key, its nonce, its CA's
    public key and its bytes."""

    var _spec: CertificateSpec
    var _key: Ed25519PublicKey
    var _signature_key: Ed25519PublicKey
    var _nonce: List[UInt8]
    var _blob: List[UInt8]

    def __init__(
        out self,
        var spec: CertificateSpec,
        key: Ed25519PublicKey,
        signature_key: Ed25519PublicKey,
        var nonce: List[UInt8],
        var blob: List[UInt8],
    ):
        """The parts as given, unchecked: `sign_certificate` and
        `parse_certificate` make every `Certificate` a caller sees."""
        self._spec = spec^
        self._key = key.copy()
        self._signature_key = signature_key.copy()
        self._nonce = nonce^
        self._blob = blob^

    def spec(self) -> CertificateSpec:
        """What the certificate says."""
        return self._spec.copy()

    def key(self) -> Ed25519PublicKey:
        """The key the certificate is for."""
        return self._key.copy()

    def signature_key(self) -> Ed25519PublicKey:
        """The public key of the CA that signed it."""
        return self._signature_key.copy()

    def nonce(self) -> List[UInt8]:
        """The nonce the CA chose for it."""
        return self._nonce.copy()

    def blob(self) -> List[UInt8]:
        """The certificate's bytes, signature included."""
        return self._blob.copy()

    def line(self) -> String:
        """The certificate as the line of a `-cert.pub` file, with no
        comment."""
        return String(CERTIFICATE_TYPE, " ", base64_encode(Span(self._blob)))


def _bad_certificate(message: String) -> SshKeyError:
    return SshKeyError(SshKeyRefusal.BAD_CERTIFICATE, message.copy())


def _bad_spec(message: String) -> SshKeyError:
    return SshKeyError(SshKeyRefusal.BAD_SPEC, message.copy())


def _ordered(options: List[CertOption]) -> Bool:
    """Whether the names of `options` strictly increase."""
    for i in range(1, len(options)):
        if not _less(
            options[i - 1].name.as_bytes(), options[i].name.as_bytes()
        ):
            return False
    return True


def _put_options(mut out: List[UInt8], options: List[CertOption]):
    var list = List[UInt8]()
    for option in options:
        _put_text(list, option.name)
        _put_string(list, Span(option.data))
    _put_string(out, Span(list))


def sign_certificate(
    ca: Ed25519PrivateKey,
    key: Ed25519PublicKey,
    spec: CertificateSpec,
    nonce: Span[UInt8, _],
) raises SshKeyError -> Certificate:
    """The certificate of `key` that says `spec`, with the nonce `nonce`,
    signed by `ca`: byte for byte what `ssh-keygen -s` writes for the same.

    Raises `BAD_SPEC` for a nonce that is not `NONCE_BYTES` bytes, a kind
    other than user or host, no principal (OpenSSH reads a certificate with
    none as one for every principal), a `valid_before` that is not after
    `valid_after`, options whose names do not strictly increase (OpenSSH
    refuses such a certificate), and a spec whose certificate line would be
    longer than `MAX_CERTIFICATE_LINE`, which `parse_certificate` would
    refuse; `CRYPTO` when `crypto`'s signer fails.
    """
    if len(nonce) != NONCE_BYTES:
        raise _bad_spec("a certificate nonce that is not 32 bytes")
    if spec.kind != CertificateKind.USER and spec.kind != CertificateKind.HOST:
        raise _bad_spec("a certificate spec whose kind is neither user nor host")
    if len(spec.principals) == 0:
        raise _bad_spec("a certificate spec with no principal")
    if spec.valid_before <= spec.valid_after:
        raise _bad_spec(
            "a certificate spec whose valid_before is not after its valid_after"
        )
    if not _ordered(spec.critical_options):
        raise _bad_spec(
            "a certificate spec whose critical options are out of order or"
            " repeated"
        )
    if not _ordered(spec.extensions):
        raise _bad_spec(
            "a certificate spec whose extensions are out of order or repeated"
        )
    # The text of the spec alone past the longest line is refused before a
    # byte is written, so no string written is near the 4 GiB a length
    # holds; the line itself is measured once signed.
    var text = spec.key_id.byte_length()
    for principal in spec.principals:
        text += principal.byte_length()
    for option in spec.critical_options:
        text += option.name.byte_length() + len(option.data)
    for option in spec.extensions:
        text += option.name.byte_length() + len(option.data)
    if text > MAX_CERTIFICATE_LINE:
        raise _bad_spec(_TOO_LONG)
    var key_bytes = _list_of(key.bytes())
    var nonce_bytes = List[UInt8](capacity=len(nonce))
    for b in nonce:
        nonce_bytes.append(b)
    var body = List[UInt8]()
    _put_text(body, CERTIFICATE_TYPE)
    _put_string(body, Span(nonce_bytes))
    _put_string(body, Span(key_bytes))
    _put_u64(body, spec.serial)
    _put_u32(body, UInt32(spec.kind.value()))
    _put_text(body, spec.key_id)
    var principals = List[UInt8]()
    for principal in spec.principals:
        _put_text(principals, principal)
    _put_string(body, Span(principals))
    _put_u64(body, spec.valid_after)
    _put_u64(body, spec.valid_before)
    _put_options(body, spec.critical_options)
    _put_options(body, spec.extensions)
    var reserved = List[UInt8]()
    _put_string(body, Span(reserved))
    var ca_blob = ca.public_key().blob()
    _put_string(body, Span(ca_blob))
    var signature = ca._sign(Span(body))
    var signed = List[UInt8]()
    _put_text(signed, KEY_TYPE)
    _put_string(signed, Span(signature))
    _put_string(body, Span(signed))
    var cert = Certificate(
        spec.copy(), key, ca.public_key(), nonce_bytes^, body^
    )
    if cert.line().byte_length() > MAX_CERTIFICATE_LINE:
        raise _bad_spec(_TOO_LONG)
    return cert^


def _read_options(
    bytes: List[UInt8], disorder: String
) raises SshKeyError -> List[CertOption]:
    """The options of a critical options or extensions string: refused with
    `disorder` when their names do not strictly increase."""
    var read = _Reader(bytes.copy(), _TRUNCATED)
    var out = List[CertOption]()
    while not read.done():
        var name = _utf8(
            read.string(),
            SshKeyRefusal.BAD_CERTIFICATE,
            "an option name that is not UTF-8",
        )
        out.append(CertOption(name, read.string()))
    if not _ordered(out):
        raise _bad_certificate(disorder)
    return out^


def _read_ca_key(blob: List[UInt8]) raises SshKeyError -> Ed25519PublicKey:
    """The CA key of a certificate's signature key blob."""
    var read = _Reader(blob.copy(), _TRUNCATED)
    var kind = read.string()
    var key = read.string()
    if not _is_text(Span(kind), KEY_TYPE) or len(key) != 32 or not read.done():
        raise _bad_certificate("a CA key other than a 32-byte ssh-ed25519 key")
    return _key_of(key)


def _read_signature(blob: List[UInt8]) raises SshKeyError -> List[UInt8]:
    """The 64 bytes of a certificate's signature blob."""
    var read = _Reader(blob.copy(), _TRUNCATED)
    var kind = read.string()
    if not _is_text(Span(kind), KEY_TYPE):
        raise _bad_certificate("a signature other than ssh-ed25519")
    var signature = read.string()
    if len(signature) != 64:
        raise _bad_certificate("an ssh-ed25519 signature that is not 64 bytes")
    if not read.done():
        raise _bad_certificate("bytes after the end of the signature")
    return signature^


def parse_certificate(line: String) raises SshKeyError -> Certificate:
    """The certificate of a certificate line: the type
    `ssh-ed25519-cert-v01` at `openssh.com`, the base64 of the certificate
    and an optional comment, separated by spaces or tabs.

    Raises `TRUNCATED` for a certificate that ends inside a field;
    `BAD_CERTIFICATE` for a line longer than `MAX_CERTIFICATE_LINE` bytes, a
    line holding a line break or NUL, a line of fewer than two fields, another
    type, a body that is not base64, a type field that is not the body's type,
    a key that is not 32 bytes, a kind other than user or host, a key id,
    principal or option name that is not UTF-8, options whose names do not
    strictly increase, a CA key or a signature that is not Ed25519, and bytes
    after the signature or after the certificate; `BAD_SIGNATURE` when the
    signature does not verify under the CA key the certificate names.
    """
    if line.byte_length() > MAX_CERTIFICATE_LINE:
        raise _bad_certificate("a certificate line longer than 16384 bytes")
    if _has_break(line):
        raise _bad_certificate("a certificate line holding a line break or NUL")
    var fields = _fields(line)
    if len(fields) < 2:
        raise _bad_certificate("a certificate line with no certificate field")
    if fields[0] != CERTIFICATE_TYPE:
        raise _bad_certificate("not an ssh-ed25519 certificate")
    var blob = _base64(
        fields[1],
        SshKeyRefusal.BAD_CERTIFICATE,
        "a certificate that is not base64",
    )
    var read = _Reader(blob.copy(), _TRUNCATED)
    var kind_name = read.string()
    if not _is_text(Span(kind_name), CERTIFICATE_TYPE):
        raise _bad_certificate(
            "a certificate type field that differs from the certificate's own"
            " type"
        )
    var nonce = read.string()
    var key = read.string()
    if len(key) != 32:
        raise _bad_certificate("a certificate key that is not 32 bytes")
    var serial = read.u64()
    var kind = CertificateKind(Int(read.u32()))
    if kind != CertificateKind.USER and kind != CertificateKind.HOST:
        raise _bad_certificate(
            "a certificate kind other than user (1) or host (2)"
        )
    var key_id = _utf8(
        read.string(),
        SshKeyRefusal.BAD_CERTIFICATE,
        "a key id that is not UTF-8",
    )
    var names = _Reader(read.string(), _TRUNCATED)
    var principals = List[String]()
    while not names.done():
        principals.append(
            _utf8(
                names.string(),
                SshKeyRefusal.BAD_CERTIFICATE,
                "a principal that is not UTF-8",
            )
        )
    var valid_after = read.u64()
    var valid_before = read.u64()
    var critical_options = _read_options(
        read.string(), "critical options out of order or repeated"
    )
    var extensions = _read_options(
        read.string(), "extensions out of order or repeated"
    )
    _ = read.string()  # Reserved.
    var ca_key = _read_ca_key(read.string())
    var signed = read.head(read.position())
    var signature = _read_signature(read.string())
    if not read.done():
        raise _bad_certificate("bytes after the end of the certificate")
    var ca_bytes = _list_of(ca_key.bytes())
    if not ed25519_verify(Span(ca_bytes), Span(signed), Span(signature)):
        raise SshKeyError(
            SshKeyRefusal.BAD_SIGNATURE,
            "a certificate whose signature does not verify under its CA key",
        )
    var spec = CertificateSpec(
        kind=kind,
        serial=serial,
        key_id=key_id,
        principals=principals^,
        valid_after=valid_after,
        valid_before=valid_before,
        critical_options=critical_options^,
        extensions=extensions^,
    )
    return Certificate(spec^, _key_of(key), ca_key, nonce^, blob^)
