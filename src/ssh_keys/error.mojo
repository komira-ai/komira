# =============================================================================
# ssh_keys/error.mojo — the one error every call of the package raises.
# =============================================================================
#
# `SshKeyError` carries the rule a key, a certificate or a spec broke, as an
# `SshKeyRefusal`, and a fixed message that says which part broke it. No
# message holds a byte of what was read: a private key file is secret, and a
# line handed in by a caller may hold anything.
# =============================================================================


@fieldwise_init
struct SshKeyRefusal(Equatable, ImplicitlyCopyable, Writable):
    """The rule a key, a certificate or a spec broke: one of the values below.
    It writes its name (`BAD_PUBLIC_KEY`, `TRUNCATED`, ...)."""

    var _value: Int

    comptime BAD_PUBLIC_KEY = SshKeyRefusal(0)
    """A public key line that is not one well formed `ssh-ed25519` key."""
    comptime BAD_PRIVATE_KEY = SshKeyRefusal(1)
    """A private key file that is not one unencrypted Ed25519
    `openssh-key-v1` key whose parts agree."""
    comptime BAD_CERTIFICATE = SshKeyRefusal(2)
    """A certificate line that is not one well formed Ed25519 certificate
    signed with Ed25519."""
    comptime TRUNCATED = SshKeyRefusal(3)
    """A key, a private key file or a certificate that ends inside one of its
    fields."""
    comptime BAD_SIGNATURE = SshKeyRefusal(4)
    """A certificate whose signature does not verify under the CA key it
    names."""
    comptime BAD_SPEC = SshKeyRefusal(5)
    """A certificate spec or nonce `sign_certificate` does not sign."""
    comptime CRYPTO = SshKeyRefusal(6)
    """`crypto` failed to make a public key from a seed or to sign."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("BAD_PUBLIC_KEY")
        elif self._value == 1:
            writer.write("BAD_PRIVATE_KEY")
        elif self._value == 2:
            writer.write("BAD_CERTIFICATE")
        elif self._value == 3:
            writer.write("TRUNCATED")
        elif self._value == 4:
            writer.write("BAD_SIGNATURE")
        elif self._value == 5:
            writer.write("BAD_SPEC")
        else:
            writer.write("CRYPTO")


struct SshKeyError(Copyable, Movable, Writable):
    """The error every call of the package raises: `refusal` is the rule
    broken and `message` says which part broke it. It writes the message."""

    var refusal: SshKeyRefusal
    var message: String

    def __init__(out self, refusal: SshKeyRefusal, var message: String):
        self.refusal = refusal
        self.message = message^

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.message)
