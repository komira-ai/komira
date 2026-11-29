# =============================================================================
# email_code/purpose.mojo -- what an email code is for.
# =============================================================================
#
# A code is issued for one purpose and redeems only for that purpose: the
# purpose ordinal is part of the hashed material (hash.mojo) and of the
# redeem's guard (store.mojo), so a verification code never signs anyone in.
# The ordinals are stored and hashed, so they never change: verify is 0 and
# sign-in is 1.
# =============================================================================


struct EmailCodePurpose(ImplicitlyCopyable, Movable, Writable):
    """Verify (0): prove an email is owned. Sign-in (1): start a session
    without a password."""

    var _ordinal: Int

    def __init__(out self, *, _ordinal: Int):
        self._ordinal = _ordinal

    @staticmethod
    def verify() -> EmailCodePurpose:
        """A code that proves the email is owned (ordinal 0)."""
        return EmailCodePurpose(_ordinal=0)

    @staticmethod
    def sign_in() -> EmailCodePurpose:
        """A code that signs the email's owner in (ordinal 1)."""
        return EmailCodePurpose(_ordinal=1)

    def ordinal(self) -> Int:
        """The stored and hashed value: 0 for verify, 1 for sign-in."""
        return self._ordinal

    def name(self) -> String:
        if self._ordinal == 0:
            return String("verify")
        return String("sign_in")

    def __eq__(self, other: EmailCodePurpose) -> Bool:
        return self._ordinal == other._ordinal

    def __ne__(self, other: EmailCodePurpose) -> Bool:
        return self._ordinal != other._ordinal

    def write_to[W: Writer, //](self, mut writer: W):
        writer.write(self.name())
