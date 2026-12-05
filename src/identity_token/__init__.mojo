# =============================================================================
# identity_token: five-minute ES256 identity tokens that say who is calling
#   and nothing about what the caller may do: the claim, its mint and offline
#   verification on jose, and a refreshing source for an app that calls
#   another app.
# =============================================================================
#
#   * `IdentityClaim.for_user` / `.for_service` / `.for_agent` — the seven
#     claims `iss`,
#     `sub`, `sub_kind`, `aud`, `org`, `iat`, `exp`, with
#     `exp = iat + 300` fixed and an `iat` in microseconds refused
#     (identity_claim.mojo);
#   * `identity_signer`, `identity_keyring` and `mint_identity_token` — an
#     ES256 key named by its EC key id, jose's `Keyring` with a 300 s
#     lifetime and a publish lead of at least 300 s, and the mint with `typ`
#     `JWT`; `IdentityTokenVerifier` — verification against a published key
#     set with leeway 0, so a token is refused at its `exp`
#     (identity_token.mojo);
#   * `RefreshingIdentityTokenSource` — `service` tokens for one callee,
#     served from a cache until 60 s before `exp`, and a failed refresh that
#     raises and serves nothing (identity_token_source.mojo).
#
# Permissions are checked live on each call, so a revoked principal keeps
# proving who it is for at most 300 s and can do nothing in that time.
#
# Imports: `jose` (the signer, the keyring and the verifier), `jwks` (the
# key set), `json` (the payload), `secret_store` (the private key) and
# `uuid` (the ids). The BUCK `deps` also name what those import: `crypto`
# and `encoding` (through jose, jwks and secret_store) and `atomic_alias`,
# `awslc` and `clock` (through uuid).
# =============================================================================

from identity_token.identity_claim import (
    IDENTITY_TOKEN_IAT_CEILING_S,
    IDENTITY_TOKEN_LIFETIME_S,
    SUB_KIND_AGENT,
    SUB_KIND_CLAIM,
    SUB_KIND_SERVICE,
    SUB_KIND_USER,
    IdentityClaim,
    SubjectKind,
)
from identity_token.identity_token import (
    IDENTITY_TOKEN_ALG,
    IDENTITY_TOKEN_MIN_PUBLISH_LEAD_S,
    IDENTITY_TOKEN_TYP,
    IdentityTokenVerifier,
    identity_keyring,
    identity_signer,
    mint_identity_token,
)
from identity_token.identity_token_source import (
    IDENTITY_TOKEN_REFRESH_MARGIN_S,
    RefreshingIdentityTokenSource,
)
