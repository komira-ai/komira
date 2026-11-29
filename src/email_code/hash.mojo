# =============================================================================
# email_code/hash.mojo -- the one hash a store keeps of an email code.
# =============================================================================
#
# `email_code_hash` is `login_tokens.hash_token` (SHA-256, 64 lowercase hex
# characters) of `<normalized email>|<purpose ordinal>|<code>`, with the
# email normalized by `directory.normalize_email`. The same six digits for
# another email or another purpose hash to another value, so a code is bound
# to both by the key it is looked up by. Issuing and redeeming both call this
# one function, so the two hashes cannot drift apart.
#
# SHA-256 with no salt and no stretching is enough here: a code lives 10
# minutes, is used once, and is guessed online against a rate limit, not
# offline against a stolen table.
# =============================================================================

from directory import normalize_email
from login_tokens import hash_token

from email_code.purpose import EmailCodePurpose


def email_code_hash(email: String, purpose: EmailCodePurpose, code: String) -> String:
    """SHA-256 hex of `<normalize_email(email)>|<purpose ordinal>|<code>`."""
    return hash_token(normalize_email(email) + "|" + String(purpose.ordinal()) + "|" + code)
