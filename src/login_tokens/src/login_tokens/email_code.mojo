# =============================================================================
# login_tokens/email_code.mojo — the 6-digit code a person types from an email.
# =============================================================================
#
# The code is short because a person types it; its guessing surface is bounded
# by what the store around it does (bound to one email and one purpose, a short
# lifetime, used once, rate limited), not by its entropy.
#
# Each digit is drawn from one random byte. A byte of 250 or more is refused and
# another drawn, so the bytes kept, 0 to 249, map 25 to each digit `byte % 10`:
# no digit is likelier than another (no modulo bias). The expected number of
# draws for a code is 6 * 256 / 250, a little over 6.
# =============================================================================

from login_tokens.entropy import TokenEntropy, _draw_exactly


comptime EMAIL_CODE_DIGITS: Int = 6
"""The decimal digits in an email code."""
comptime _BYTE_CEILING: Int = 250
"""The first refused byte value: 250 is the largest multiple of 10 at most 256."""


def generate_email_code[E: TokenEntropy](mut entropy: E) raises -> String:
    """A new code of 6 decimal digits, leading zeros kept (`042317`), one byte
    of `entropy` per draw. A byte of 250 or more is refused and drawn again."""
    var out = String()
    var produced = 0
    while produced < EMAIL_CODE_DIGITS:
        var one = _draw_exactly(entropy, 1)
        var b = Int(one[0])
        if b >= _BYTE_CEILING:
            continue
        out += chr(ord("0") + b % 10)
        produced += 1
    return out^
