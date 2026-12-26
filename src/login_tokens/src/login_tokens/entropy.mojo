# =============================================================================
# login_tokens/entropy.mojo — where the random bytes of a token or an email code
# come from.
# =============================================================================
#
# Every generator of this package takes a `TokenEntropy`, so a test can pin the
# bytes and assert the exact output, and production passes `SystemTokenEntropy`,
# the system CSPRNG (`crypto.system_entropy`, AWS-LC's `RAND_bytes`).
#
# A conformer hands out bytes by value: no pointer and no origin crosses the
# trait. A generator refuses a draw of the wrong length, so a conformer that
# returns fewer bytes than asked for can never shorten a token.
# =============================================================================

from crypto import system_entropy


trait TokenEntropy(Movable):
    """A source of uniformly distributed random bytes. Raises when it cannot
    produce them; a conformer never substitutes a constant."""

    def draw(mut self, count: Int) raises -> List[UInt8]:
        """Exactly `count` fresh random bytes."""
        ...


struct SystemTokenEntropy(TokenEntropy):
    """The system CSPRNG: `crypto.system_entropy`, seeded from the operating
    system with continuous health tests."""

    def __init__(out self):
        pass

    def draw(mut self, count: Int) raises -> List[UInt8]:
        var out = List[UInt8](length=count, fill=UInt8(0))
        system_entropy(Span[UInt8](out))
        return out^


def _draw_exactly[E: TokenEntropy](mut entropy: E, count: Int) raises -> List[UInt8]:
    """`count` bytes from `entropy`, or `LoginTokenError: entropy returned N
    bytes, wanted M` when the conformer returned another length."""
    var got = entropy.draw(count)
    if len(got) != count:
        raise Error(
            "LoginTokenError: entropy returned "
            + String(len(got))
            + " bytes, wanted "
            + String(count)
        )
    return got^
