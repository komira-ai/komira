# =============================================================================
# authz_live: the live permission check, on the app side. The check request
#   and reply, the allow-only decision cache, and `LiveAuthzClient`, the
#   `AuthzPort` that asks the login service on each protected action.
# =============================================================================
#
#   * `AuthzCheckRequest`, `AuthzCheckCall`, `AuthzCheckReply`,
#     `AuthzOutcome` and `interpret_authz_check_reply` — `POST
#     /v1/authz/check` with the caller's identity token and the app's own
#     credential in separate headers, and a reply that allows only on a 200
#     saying `"allow":true` (authz_check.mojo);
#   * `AuthzDecisionCache` and `credential_fingerprint` — allows only, each
#     served until `min(recorded_at + 300, the user token's exp)`, keyed by
#     the SHA-256 of the exact user token and the question, at most 512
#     credentials of 64 entries (decision_cache.mojo);
#   * `LiveAuthzClient`, `AuthzCheckTransport`, `AuthzClock` and
#     `SystemAuthzClock` — the cache in front of one live call, failing
#     closed: a deny, a 503 and every failure are never cached and never an
#     allow; and its `AuthzPort` binding (live_client.mojo).
#
# A revoked permission stops working within 300 seconds of the app's last
# recorded allow. Nothing is pushed to apps: the bound comes from the cache
# alone.
#
# Imports: `authz_api` (the port), `identity_token` (the app's own token
# source), `crypto` (SHA-256), `encoding` and `json` (the reply and the
# token payload), `uuid`, `clock` (the system clock), and `async_rt` and
# `http_server` (the port's reactor and principal).
# =============================================================================

from authz_live.authz_check import (
    AUTHZ_APP_CREDENTIAL_HEADER,
    AUTHZ_CHECK_METHOD,
    AUTHZ_CHECK_PATH,
    AUTHZ_SCOPE_MEMBER,
    AuthzCheckCall,
    AuthzCheckReply,
    AuthzCheckRequest,
    AuthzOutcome,
    interpret_authz_check_reply,
)
from authz_live.decision_cache import (
    AUTHZ_DECISION_CACHE_MAX_CREDENTIALS,
    AUTHZ_DECISION_CACHE_MAX_ENTRIES_PER_CREDENTIAL,
    AUTHZ_DECISION_CACHE_TTL_S,
    AuthzDecisionCache,
    credential_fingerprint,
)
from authz_live.live_client import (
    AUTHZ_LIVE_SCOPE_ATTRIBUTE,
    AuthzCheckTransport,
    AuthzClock,
    LiveAuthzClient,
    SystemAuthzClock,
)
