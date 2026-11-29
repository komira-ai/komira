# =============================================================================
# login_tokens — opaque bearer tokens for a login service (sessions, API keys,
#   invites), the one SHA-256 hash a store keeps of each, and 6-digit email
#   codes drawn without modulo bias.
# =============================================================================
#
#   * `SessionToken`, `ApiKeyToken` (`ak_`) and `InviteToken` (`oi_`): 32
#     random bytes as 64 lowercase hex characters behind the class prefix;
#     `hashed()` is `hash_token` of the whole string; `is_api_key` picks the
#     class by the prefix alone (token.mojo).
#   * `generate_email_code`: 6 decimal digits, one byte per digit, bytes of 250
#     or more drawn again (email_code.mojo).
#   * `TokenEntropy`, the source every generator draws from, and
#     `SystemTokenEntropy`, the system CSPRNG (entropy.mojo).
#
# A draw of the wrong length raises `LoginTokenError: entropy returned N bytes,
# wanted M`; a failed draw raises the entropy source's own error. The package
# stores nothing and reads no clock: the stores that keep the hashes are
# elsewhere.
#
# Deps: `crypto` (SHA-256, hex, the system CSPRNG) and `encoding`, the rest of
# its closure.
# =============================================================================

from login_tokens.email_code import EMAIL_CODE_DIGITS, generate_email_code
from login_tokens.entropy import SystemTokenEntropy, TokenEntropy
from login_tokens.token import (
    API_KEY_PREFIX,
    INVITE_PREFIX,
    TOKEN_BYTES,
    TOKEN_HEX_CHARS,
    ApiKeyToken,
    InviteToken,
    SessionToken,
    hash_token,
    is_api_key,
)
