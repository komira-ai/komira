# =============================================================================
# ssh_client/error.mojo — the one error every call of the package raises.
# =============================================================================
#
# `SshClientError` carries the rule that was broken, as an
# `SshClientRefusal`, and a fixed message that says what broke it. No message
# holds a byte the server sent or a byte of the login: what the server sends
# is not trusted, and the login holds a secret.
# =============================================================================


@fieldwise_init
struct SshClientRefusal(Equatable, ImplicitlyCopyable, Writable):
    """What made the client stop: one of the values below. It writes its name
    (`NO_KEY_EXCHANGE`, `HOST_KEY_NOT_PINNED`, ...)."""

    var _value: Int

    comptime BAD_CONFIG = SshClientRefusal(0)
    """The identification, the pins or the login given to the client are not
    ones it can use."""
    comptime BAD_IDENTIFICATION = SshClientRefusal(1)
    """The server's identification line is not an SSH 2.0 one, or is too long,
    or comes after too many other lines."""
    comptime NO_KEY_EXCHANGE = SshClientRefusal(2)
    """The server offers no `curve25519-sha256` key exchange."""
    comptime NO_HOST_KEY_TYPE = SshClientRefusal(3)
    """The server offers no `ssh-ed25519` host key."""
    comptime NO_CIPHER = SshClientRefusal(4)
    """The server offers no AES-256-GCM cipher in one direction."""
    comptime NO_COMPRESSION_NONE = SshClientRefusal(5)
    """The server offers no uncompressed transport in one direction."""
    comptime HOST_KEY_NOT_PINNED = SshClientRefusal(6)
    """The host's key is not one of the pinned keys: nothing was sent past the
    key exchange."""
    comptime BAD_HOST_SIGNATURE = SshClientRefusal(7)
    """The host's signature over the exchange hash does not verify."""
    comptime BAD_KEY_EXCHANGE = SshClientRefusal(8)
    """The server's half of the key exchange is malformed or makes a zero
    shared secret."""
    comptime BAD_PACKET = SshClientRefusal(9)
    """A packet that is malformed, too long, or not one the client expects
    where it came."""
    comptime BAD_TAG = SshClientRefusal(10)
    """A packet whose AES-256-GCM tag does not verify."""
    comptime AUTH_REFUSED = SshClientRefusal(11)
    """The host refused the certificate."""
    comptime SHELL_REFUSED = SshClientRefusal(12)
    """The host refused the session channel, the pty or the shell."""
    comptime REKEY = SshClientRefusal(13)
    """The server began a second key exchange, which this client does not
    do."""
    comptime DISCONNECTED = SshClientRefusal(14)
    """The server sent a disconnect."""
    comptime CLOSED = SshClientRefusal(15)
    """The client stopped before (a refusal, or `close`): it takes no more."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("BAD_CONFIG")
        elif self._value == 1:
            writer.write("BAD_IDENTIFICATION")
        elif self._value == 2:
            writer.write("NO_KEY_EXCHANGE")
        elif self._value == 3:
            writer.write("NO_HOST_KEY_TYPE")
        elif self._value == 4:
            writer.write("NO_CIPHER")
        elif self._value == 5:
            writer.write("NO_COMPRESSION_NONE")
        elif self._value == 6:
            writer.write("HOST_KEY_NOT_PINNED")
        elif self._value == 7:
            writer.write("BAD_HOST_SIGNATURE")
        elif self._value == 8:
            writer.write("BAD_KEY_EXCHANGE")
        elif self._value == 9:
            writer.write("BAD_PACKET")
        elif self._value == 10:
            writer.write("BAD_TAG")
        elif self._value == 11:
            writer.write("AUTH_REFUSED")
        elif self._value == 12:
            writer.write("SHELL_REFUSED")
        elif self._value == 13:
            writer.write("REKEY")
        elif self._value == 14:
            writer.write("DISCONNECTED")
        else:
            writer.write("CLOSED")


struct SshClientError(Copyable, Movable, Writable):
    """The error every call of the package raises: `refusal` is what made the
    client stop and `message` says what broke it. It writes the message."""

    var refusal: SshClientRefusal
    var message: String

    def __init__(out self, refusal: SshClientRefusal, var message: String):
        self.refusal = refusal
        self.message = message^

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.message)
