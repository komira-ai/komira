# =============================================================================
# ssh_client/login.mojo — what the client logs in with, and the random bytes
# it draws for one connection.
# =============================================================================
#
# `ShellLogin` is the login user, the 32-byte Ed25519 seed of the user's key
# and an OpenSSH user certificate of that key (`ssh_keys`' `Certificate`).
# The seed stays in the login: it goes only into `crypto`'s signer, and is
# zeroed when the login is dropped. `ClientRandom` is the KEXINIT cookie and
# the X25519 ephemeral secret of one connection; `draw` takes them from
# `crypto`'s system random source, and a test gives fixed ones to replay a
# captured session. The secret is zeroed when it is dropped.
# =============================================================================

from crypto import ed25519_pubkey_from_seed, ed25519_sign, system_entropy
from crypto.zeroize import zeroize_inline_array
from ssh_keys import Certificate, CertificateKind, Ed25519PublicKey

from ssh_client.error import SshClientError, SshClientRefusal
from ssh_client.wire import _list_of

comptime MAX_USER = 255
"""The most bytes of a login user name the client sends."""


def _bad_config(message: String) -> SshClientError:
    return SshClientError(SshClientRefusal.BAD_CONFIG, message.copy())


struct ShellLogin(Movable):
    """A user, the seed of the user's Ed25519 key, and the user certificate
    of that key: what the client logs in with. It is not copied, and zeroes
    the seed when it is dropped."""

    var _user: String
    var _seed: Array[UInt8, 32]
    var _certificate: List[UInt8]

    def __init__(
        out self, user: String, seed: Array[UInt8, 32], certificate: Certificate
    ) raises SshClientError:
        """The login of `user` with the key of `seed`, carried by
        `certificate`. Refused (`BAD_CONFIG`) when the user is empty, longer
        than `MAX_USER` bytes or holds a NUL, when the certificate is a host
        certificate, or when it is not a certificate of the seed's key."""
        if user.byte_length() == 0 or user.byte_length() > MAX_USER:
            raise _bad_config("a login user that is empty or longer than 255 bytes")
        for b in user.as_bytes():
            if b == 0:
                raise _bad_config("a login user that holds a NUL byte")
        if not (certificate.spec().kind == CertificateKind.USER):
            raise _bad_config("a certificate that is not a user certificate")
        var public = _public_key_of(Span(seed))
        if not (Ed25519PublicKey(public) == certificate.key()):
            raise _bad_config("a certificate that is not for the key of the seed")
        self._user = user.copy()
        self._seed = seed.copy()
        self._certificate = certificate.blob()

    def __deinit__(deinit self):
        zeroize_inline_array(self._seed)

    def user(self) -> String:
        """The login user."""
        return self._user.copy()

    def _certificate_blob(self) -> List[UInt8]:
        return self._certificate.copy()

    def _sign(self, message: Span[UInt8, _]) raises SshClientError -> List[UInt8]:
        """The Ed25519 signature of `message` under the seed (`crypto`'s)."""
        return _sign_with(Span(self._seed), message)


def _public_key_of(seed: Span[UInt8, _]) raises SshClientError -> Array[UInt8, 32]:
    """`crypto`'s Ed25519 public key of `seed`. Raises `BAD_CONFIG` when
    `crypto` refuses (a seed shorter than 32 bytes, or a failure of
    aws-lc)."""
    try:
        return ed25519_pubkey_from_seed(seed)
    except:
        raise _bad_config("the public key of the seed could not be made")


def _sign_with(
    seed: Span[UInt8, _], message: Span[UInt8, _]
) raises SshClientError -> List[UInt8]:
    """`crypto`'s Ed25519 signature of `message` under `seed`. Raises
    `BAD_CONFIG` when `crypto` refuses (a seed shorter than 32 bytes, or a
    failure of aws-lc)."""
    try:
        return _list_of(ed25519_sign(seed, message))
    except:
        raise _bad_config("the Ed25519 signer failed")


struct ClientRandom(Movable):
    """The random bytes of one connection: the 16-byte KEXINIT cookie and the
    32-byte X25519 ephemeral secret. The secret is zeroed when it is
    dropped."""

    var _cookie: Array[UInt8, 16]
    var _secret: Array[UInt8, 32]

    def __init__(out self, cookie: Array[UInt8, 16], ephemeral_secret: Array[UInt8, 32]):
        """The given bytes: from `draw`, or fixed ones in a test."""
        self._cookie = cookie.copy()
        self._secret = ephemeral_secret.copy()

    @staticmethod
    def draw() raises SshClientError -> ClientRandom:
        """Fresh bytes from `crypto`'s system random source. Raises
        `BAD_CONFIG` when the source fails."""
        var cookie = Array[UInt8, 16](fill=UInt8(0))
        var secret = Array[UInt8, 32](fill=UInt8(0))
        try:
            system_entropy(Span[UInt8](cookie))
            system_entropy(Span[UInt8](secret))
        except:
            raise _bad_config("the system random source failed")
        var random = ClientRandom(cookie, secret)
        zeroize_inline_array(secret)
        return random^

    def __deinit__(deinit self):
        zeroize_inline_array(self._secret)

    def cookie(self) -> Array[UInt8, 16]:
        """The KEXINIT cookie."""
        return self._cookie.copy()

    def _ephemeral_secret(self) -> Array[UInt8, 32]:
        return self._secret.copy()
