# Login system: sessions, credentials, identity tokens, live permission checks, device login, people and organizations

Status: design. Nothing here is built in komira yet. This is the plan for porting an earlier, unreleased login
system into komira and komira-work. An earlier draft of this document specified an OpenID Connect issuer instead
(`docs/design/oidc_issuer.md` in this file's history). Where that draft and the earlier system disagree, **the
earlier system's rule holds**. [Where the earlier rules replace the issuer draft](#where-the-earlier-rules-replace-the-issuer-draft)
lists each difference and the edge case behind it. Identity tokens say only who the caller is and every permission
is checked on each call; that is decided. The OpenID Connect parts the earlier system never had are listed in
[Not built in the earlier implementation](#not-built-in-the-earlier-implementation-left-out-for-now). The document
ends with the [slices](#slices-one-pull-request-each-in-dependency-order), one pull request each, in dependency
order.

## What it is

One login system for every app in a deployment:

1. **Sign-up and sign-in** by email and password, or by a one-time code sent by email. The result is an opaque
   **session** bearer token, stored only as a hash.
2. **API keys** for scripts and machine principals. A key names a principal and never carries authority of its
   own.
3. **A second factor per organization.** An organization can require TOTP. The challenge comes when a person enters
   that organization, not at sign-in.
4. **Five-minute identity tokens.** A signed ES256 token says only *who* the caller is. Apps verify it offline.
5. **Live permission checks.** Every protected action asks the login service whether it is allowed. The app may
   cache an allow for up to 300 seconds, and never caches a deny.
6. **Device login** (RFC 8628) for a desktop or command-line program that cannot show a sign-in page.
7. **People and organizations.** Users, organizations, memberships with one role each, and email-bound invites.

## Where each part lives

- **komira** gets the generic Mojo libraries. These are password hashing, TOTP, opaque token generation, rate
  limiting, the session, credential, API key, second-factor and directory stores on `db`, the device-login state
  machine, the identity token, and the live-check client with its cache. They name no product and no deployment.
- **komira-work** gets the service. It is a separate open-source repository that publishes no Mojo libraries and
  builds on komira's. It holds the HTTP API, the request handlers, the middleware wiring, the registry of apps and
  their keys, and the product's own rules: personal organizations, workspaces, the reserved organization and
  organization deletion.
- **API before UI.** Each part is an HTTP API first. The screens (sign-in, sign-up, 2FA setup, invites, device
  approval) are separate slices that wait for the Mojo UI libraries, which are being written from scratch.

komira's and komira-work's engineering rules still hold over the earlier system's rules. Where an earlier rule
would break a repository rule, the repository rule wins and the section says so. Three examples: configuration moves
from environment variables to flags (S2); tests stop asserting SQL text and assert behaviour on `db_sqlite` in
memory; and an identifier that spells a banned product word is renamed, with its wire meaning kept.

## Sessions

- **Token.** 32 random bytes from `crypto.system_entropy`, written as 64 lowercase hex characters, with no prefix.
  The plaintext is returned once, when the session is minted, and never stored. The store keeps the SHA-256 (hex) of
  the token and looks sessions up by it. *Edge case:* a read of the session table must never yield a usable
  credential.
- **Lifetime.** 14 days for every interactive session: password sign-in, sign-up, accepting an invite, and
  email-code sign-in. The store is clock-free: the caller passes `now` and the lifetime. *Edge case:* the earlier
  design cut the browser bearer from 365 days to 14. One route, password sign-in, kept minting 365 days. The decision
  was 14, so the port uses 14 everywhere.
- **Resolve order.** Hash the bearer and look it up. Unknown or revoked is invalid, answered with a bare `401` and
  `WWW-Authenticate: Bearer`. Past `expires_at` (`expires_at <= now`) is `401` with `X-Auth-Reason: session_expired`.
  A revoked session is invalid, never expired: it is a hard logout, not a lapse that can be renewed.
- **Touch.** After every successful resolve, `last_seen_at` is set to now. The write is best effort and
  last-write-wins, and a failed touch never fails the request.
- **Revoke one.** Logout sets `revoked` and bumps `version` on the session's hash, and answers `200 {}`. Revoking is
  the intent to end the session, not a check: an unknown or already-revoked token is a silent success, so a second
  logout never errors. The client clears its own token even if the revoke call fails. *Edge case:* a person must
  never be left looking signed in because a logout call failed.
- **Revoke all.** A password change, and account deletion, revoke every session of the user in one conditional
  update. API keys are never touched. *Edge case:* an API key is a separate class of credential, and changing a
  password must not take down a key a script depends on.
- **Bearer source.** The bearer comes from `Authorization: Bearer`. Behind a gateway that replaces `Authorization`
  with its own token, the caller's original arrives in `X-Forwarded-Authorization`. The session middleware reads that
  header only when `Authorization` is absent, is not a `Bearer`, or holds a JWT (contains a `.`). Session tokens and
  API keys never contain a `.`. This rule belongs to komira-work's middleware, because it is about where the service
  runs.

## Passwords

- **Hash.** PBKDF2-HMAC-SHA256 with 600,000 iterations, a 16-byte random salt and a 32-byte derived key. It is
  stored as `pbkdf2_sha256$<iterations>$<salt hex>$<key hex>` and compared in constant time. A malformed stored hash
  is a failed sign-in, never a `500`. *Edge case:* the iteration count is stored with the hash, so raising it later
  still verifies older hashes at their own cost.
- **No email oracle.** Signing in with an unknown email still runs a full PBKDF2 verify against a fixed dummy hash
  with the production iteration count. An unknown email and a wrong password get the same `401` (`invalid email or
  password`). *Edge case:* skipping the work for an unknown email made the two cases distinguishable by timing.
- **Policy.** At least 10 characters, counted in Unicode code points, not bytes. The password must also not equal,
  ignoring ASCII case, any of these 20 (written as the string constants they are): `"password12"`, `"password123"`,
  `"password1234"`, `"1234567890"`, `"12345678901"`, `"123456789012"`, `"qwerty1234"`, `"qwertyuiop"`, `"1q2w3e4r5t"`,
  `"passw0rd12"`, `"iloveyou12"`, `"letmein123"`, `"welcome123"`, `"admin12345"`, `"abc123abc1"`, `"password!1"`,
  `"monkey1234"`, `"trustno123"`, `"changeme12"`, `"0123456789"`. *Edge case:* counting bytes let a 5-character
  password in a CJK script pass a 10-character floor.
- **Change.** `POST /users/me/password {currentPassword, newPassword}`. The email comes from the session, never the
  body. The new password must pass the policy before anything is written. A wrong current password is `403`, not
  `401`: the session is valid, only the proof failed. A successful change revokes all of the user's sessions.
- **Credential row.** `user_credential(user_id, email, password_hash, created_at, updated_at)`. A principal without
  a credential row can never sign in with a password.
- **Email matching.** Sign-in and the sign-up duplicate check match the email exactly as stored. Normalization
  applies only to email codes, invites, the verification marker and the rate-limit key (see
  [Email codes](#email-codes)).

## Email codes

- **Code.** 6 decimal digits, leading zeros kept. Each digit is drawn from one random byte, and bytes of 250 or
  more are rejected, so there is no modulo bias.
- **Storage.** Only the SHA-256 of `<normalized email>|<purpose>|<code>` is stored. Purposes are verify (0) and
  sign-in (1). A code lasts 10 minutes and is used once, through a conditional update. Normalizing means trimming
  ASCII whitespace and folding `A`-`Z` to `a`-`z`, nothing more. *Edge case:* binding the code to the email and the
  purpose keeps a stolen verification code from working as a sign-in code.
- **Routes:**

| route | well-formed request | failure |
|---|---|---|
| `POST /v1/onboard/resend-verification {email}` | `200 {sent:true}`, a code is sent even for an unknown email | `422` on a malformed body or empty email |
| `POST /v1/onboard/verify-email {email, code}` | `200 {verified:true}` | `422 invalid or expired verification code`, the same for every cause |
| `POST /v1/onboard/login/email {email}` | `200 {sent:true}`, a code is sent even for an unknown email | `422` on a malformed body or empty email |
| `POST /v1/onboard/login/email/verify {email, code}` | `201 {token, userId}`, a 14-day session | `401 invalid or expired sign-in code`, also for a valid code whose email has no credential |

- **Verification marker.** One row per proven email, keyed by the normalized email. The earlier design ruled that
  verification is required, through a gate with three modes: hard (block, the default), soft (report
  `emailVerified:false` without blocking) and off. The earlier code built the gate but no route called it, so
  enforcement is an open question (see [Open questions](#open-questions)).
- **Mail.** Codes go through a mail-sender port in komira-work, with a fake for tests. The earlier system had a
  development mode that wrote the plaintext code to the log. The port drops it, because no log line may hold a code.

## Rate limits

An in-memory fixed-window limiter, one per instance. It allows 30 requests per 60 seconds per client address and 8
per 60 seconds per email (trimmed and ASCII-lowercased). The client address is the first `X-Forwarded-For` hop;
requests without one share a single bucket. A request over budget does not count, so a sustained attack cannot
extend its own window. Over budget answers `429`. The limiter fails open on an internal fault.

- **Per address:** every public sign-up, sign-in, invite and email-code route.
- **Per email:** password sign-in and sign-up, and in the port also the four email-code routes. The earlier code
  comments assumed the email-code routes were limited per email, but they never were; the port adds the limit.
- **Not limited** in the earlier system: the public device-login routes and every authenticated route.

*Edge case:* sign-in is both the password-guessing oracle and a CPU amplifier (600,000 rounds per guess).

## Sign-up, invites and organizations

- **Sign-up**, `POST /v1/onboard/signup {email, password, displayName?}`:
  1. Empty email or a password that fails the policy is `422`, checked before anything else.
  2. `displayName` defaults to the part of the email before the first `@`.
  3. An existing email is `409`, checked before the transaction.
  4. One transaction on one connection creates the credential, the user, a personal organization (tier individual,
     owner self, slug `u-<user uuid>`), a workspace named `Personal`, and two admin memberships (organization and
     workspace).
  5. After the commit, a separate write mints the 14-day session. The reply is `201 {token, userId, orgId,
     workspaceId, displayName}`.
  6. Then a verification code is sent, best effort; a failure is swallowed.

  Sign-up is open: there is no allow-list. *Edge case:* an account exists only if the whole bootstrap committed, so
  a crash part-way leaves nothing behind.
- **Users.** The key is a UUIDv7 chosen by the caller. Email is unique: the application checks before inserting,
  and `db_postgres` also enforces `UNIQUE`. *Edge case:* the earlier store ignored `UNIQUE`, so the check had to
  live in the application. It is kept.
- **Organizations.** A row holds id (UUIDv7), name, slug, tier (individual, team, enterprise) and a nullable owner.
  A team's slug is the supplied slug, or else the name slugified: ASCII letters lowercased, digits kept, every other
  run turned into one `-`, trimmed, and `team` if empty. Either way, `-` and the first 8 hex characters of a fresh
  UUIDv7 are always appended. There is no slug validator. *Edge case:* the suffix replaced a uniqueness query
  against a store that did not enforce `UNIQUE`.
- **Memberships.** One row per (org, user) with one role: viewer (0), developer (1) or admin (2), ordered by
  privilege. An unknown stored ordinal is a hard data error, never coerced. *Edge case:* coercing an unknown value
  would be a fail-open hazard.
- **Scope gate.** Every organization route takes the org from the `{orgId}` path and checks the caller's
  membership. Without one it answers `403` before reading any organization data, and admin routes also need the
  admin role. The org is never taken from a claim. *Edge case:* trusting a claimed org either denied every session
  user or scoped requests to the wrong organization.
- **At least one admin.** Demoting, removing or leaving as the last admin is `409`. Admins are counted from the
  live membership rows, never from the owner column. The port makes this one library function that counts and
  writes in one transaction, replacing three copies in the handlers.
- **Who may act.** Issuing and revoking invites, changing roles, removing members and deleting the organization
  need admin. Listing members and leaving need any membership. Creating a team needs only a signed-in user.
- **Invites.** The token is `oi_` and 64 hex characters, and the store keeps the SHA-256 of the whole string.
  - An invite is bound to one email (no open links) and lasts 7 days. Its states are pending, redeemed and revoked.
  - Redeeming checks the email first, then makes one conditional update, so a forged attempt never uses up the
    invite. Joining grants exactly the invite's role.
  - The token travels in the path or body, never the query string. *Edge case:* a token in the query leaks to
    access logs and `Referer` headers. 7 days is long enough for a teammate and short enough to bound a leaked link.
  - A new person accepts with `POST /v1/onboard/accept-invite {inviteToken, email, password, displayName}`. One
    transaction redeems the invite and creates the credential, the user and the membership in the invite's
    organization, with no personal organization and no workspace; a rollback leaves the invite unredeemed. In the
    port this route also runs the password policy, which the earlier handler skipped.
  - An existing user joins with `POST /orgs/join {inviteToken}`. Their session's email must equal the invite's.
  - Anyone holding the link can preview it with `GET /v1/onboard/invites/{token}`: `200 {valid:true, orgId, role,
    email}`, or `200 {valid:false}` for an unknown, used, revoked or expired invite.
- **Deleting an account**, `DELETE /users/me`, answers `204`.
  - Memberships the user does not hold alone as admin are dropped.
  - An individual-tier organization where the user is the only member and admin is deleted with the account, each
    in its own transaction.
  - Any other organization the user administers alone makes the whole request `409`, listing those org ids. This
    covers team and enterprise organizations even when empty, and any organization with other members.
  - Then the membership edges, the user's own content, the credential and the user go in one transaction. Last, the
    sessions are revoked, best effort: a failed revoke does not change the `204`.

  *Edge case:* in this order a crash leaves the account intact and retryable, and never leaves an organization
  without an admin.
- **Machine principals.** Specified by the earlier design but not built there; the port builds them as designed. A
  user row gets a kind: human (0), agent (1) or service (2). A non-human principal has no credential row, and its
  email is the placeholder `svc.<slug>@<org>.system.invalid`. The earlier code enforced only that a user without a
  credential cannot sign in with a password. *Edge case:* membership is how access is granted, so a principal that
  cannot be a member cannot be given anything.
- **komira-work only.** Workspaces, the personal organization and workspace at sign-up, organization deletion with
  its teardown hook, and the reserved organization are product rules and stay in the service. The earlier sign-up
  also created a mailbox for the user; that belongs to the mail product and is not part of this port.

## Second factor and organization entry

- **TOTP.** RFC 6238 over HMAC-SHA256 (`algorithm=SHA256` in the `otpauth` URI), 6 digits, a 30-second step, and
  one step of skew on either side. The secret is 20 random bytes, written as base32 without padding. *Edge case:*
  komira's crypto has an audited HMAC-SHA256 and no SHA-1, and common authenticator apps honour SHA256 in the URI.
- **Per organization.** A factor is keyed by (user, org). Enrolling creates a pending factor and returns the secret
  and 10 recovery codes once. Each recovery code is 10 random bytes as 20 hex characters, stored only as its
  SHA-256 and usable once. Confirming with a valid code turns the factor on; a pending factor counts as no factor.
  *Edge case:* a person belongs to many organizations, and a per-user factor forced one organization's policy onto
  all the others.
- **Enrolling again.** A new enrolment replaces a pending or disabled factor. While a factor is enabled, enrolling is
  refused until the person disables it, which takes a valid code or an unused recovery code. The earlier system
  replaced an enabled factor too; the port departs from it here. *Edge case:* the enrolment routes are exempt from
  the gate, so replacing an enabled factor let anyone holding a session swap in their own authenticator and enter.
  For the same reason a recovery code is accepted only for an enabled factor; the earlier store also spent a code of
  a pending or disabled one and left the check to its callers.
- **Entering an organization**, `POST /orgs/{orgId}/enter`:

| situation | answer |
|---|---|
| not a member | `403` |
| organization does not require 2FA | elevation granted, no code |
| requires it, no enabled factor (none, or only pending) | `401`, `X-Auth-Reason: enroll_required` |
| requires it, enabled factor, no code, or a wrong code | `401`, `X-Auth-Reason: totp_required` |
| a valid TOTP code, or an unused recovery code | elevation granted |

- **The gate.** For an organization that requires 2FA, every organization data route answers `403` with
  `X-Auth-Reason: org_2fa_required` unless the session holds a live elevation for that organization.
  `/orgs/{orgId}/enter` and `/orgs/{orgId}/2fa/*` are exempt, so a member with no factor can still reach enrolment.
  An elevation that is already valid keeps working after the organization turns the requirement on. *Edge case:* an
  organization switching 2FA on must not cut off sessions in the middle of a request, and must never lock a member
  out of enrolling.
- **Elevation.** A row per (session, org). It lasts until the organization's ceiling: the smaller non-zero value of
  its idle and absolute session timeouts. When the organization sets neither, it lasts 365 days. In the earlier
  system that default was chosen to match the then 365-day session; with 14-day sessions the session expires first,
  and the constant is kept as it was.
- **Session policy.** `GET /orgs/{orgId}/session-policy` (any member) and `PUT` (admin) set
  `sessionIdleTimeoutS`, `sessionAbsoluteTimeoutS` and `enforce2fa`. A negative value is `422`, and so is one above
  2147483647 seconds, which the earlier system cut to 32 bits; a field left out keeps its value, and 0 means no
  ceiling. The ceilings take effect only through the elevation lifetime, so they bind only organizations that require
  2FA. *Edge case:* an earlier ceiling taken across all of a person's organizations let the strictest one sign them
  out of every other. It was neutralized, and the port does not bring it back.

## API keys

- **Format.** A prefix and 64 hex characters (32 random bytes). The store keeps the SHA-256 of the whole string,
  prefix included, so a key's hash can never collide with a session's. The middleware picks the store by the prefix
  alone, before any database read. The earlier prefix spelled a product name; the port uses `ak_`.
- **Display.** The first 12 characters (the prefix and 8 hex characters) and a free-text label. The key list
  includes revoked keys and never shows the hash; the key itself is shown only when minted.
- **Lifetime.** Required: more than 0 and at most 90 days, the same limit for people and machines. Expiry is checked
  at resolve: `now >= expires_at` is a bare `401`. The earlier store's "0 means never expires" marker for old keys
  is not ported, since there are no old keys. *Edge case:* a machine key is the more valuable credential, and the
  answer to rotation is automation, not a longer life.
- **Authority.** A key names a principal. Its effective authority is that principal's memberships at the moment of
  the call, intersected with the key's constraints. The constraints are:
  - an org, always set;
  - an optional narrowing value: komira-work stores a workspace id there, and empty means no narrowing;
  - a capability mask: `-1` means unconstrained, `0` means nothing, and any other value is non-negative with bits
    only below the capability count (10). Any other negative value is refused at mint.

  *Edge case:* a key must never be wider than its principal, and a mask cannot pre-authorize a capability that does
  not exist yet.
- **Revocation.** By id, idempotent, so the operator never has to present the secret again.

## Identity tokens

- **Claims, exactly:** `iss`, `sub`, `sub_kind`, `aud`, `org`, `iat`, `exp`, serialized in that order. `sub`, `aud`
  and `org` are hyphenated UUIDs. `sub_kind` is `user`, `service` or `agent` (an agent acting as its own principal,
  never as the person who started it); verification refuses a token whose `sub_kind` is missing, empty or anything
  else, and the verified claim says which of the three it is. There is no `jti`, `scope`, role or any claim that
  could grant something.
  *Edge case:* a permission stamped into a token stays valid after it is revoked, until the token expires, and
  nothing fails: requests simply keep succeeding.
- **Lifetime.** Exactly 300 seconds. `exp = iat + 300` is fixed inside the constructors, with no lifetime
  parameter anywhere. *Edge case:* a revoked principal keeps proving *who* it is for at most 300 seconds, and can do
  nothing, because every action is checked live.
- **Units guard.** Minting refuses `iat <= 0` and `iat >= 100,000,000,000`. *Edge case:* the rest of the code counts
  microseconds. A microsecond `exp` would read as a date far in the future, and the token would never expire.
- **Signature.** ES256, header `{"alg":"ES256","typ":"JWT","kid":...}`, raw 64-byte `r||s`.
  - Verifying checks the algorithm, `typ` and a non-empty `kid` before any key work.
  - Then the claims: an expired token is refused at `exp <= now`, with no leeway, and `aud` and `iss` must match
    exactly.
  - A `kid` selects one key and never relaxes a check, and an unknown `kid` is refused.

  *Edge case:* gateways that verify JWTs do not know private `typ` values and do not support EdDSA, so the token
  uses `JWT` and ES256.
- **Key id.** `base64url(SHA-256(x || y))` over the 64-byte public key, untruncated. `jose` signs with it through
  `KidForm.ec_xy_sha256()` (komira-ai/komira#2526, slice K1).
- **Key set.** `GET /.well-known/identity-jwks.json` serves public EC keys only, with `Cache-Control: public,
  max-age=300`. With no signing key configured it answers `503`, never an empty `200` set. *Edge case:* an empty set
  is read as "trust no key", and every token then fails with no named cause.
- **Rotation, in four steps:**
  1. Publish the next key while the current one signs.
  2. Wait for verifiers' caches (300 seconds).
  3. Switch.
  4. Retire the old key once the longest-lived token signed by it has expired.

  In the port, `jose`'s `Keyring` enforces the order. Its publish lead is a setting (at least 300 s), and retiring
  waits the token lifetime plus a fixed 60-second margin, 360 s in all. That margin is `jose`'s, for retiring keys
  only; verification leeway stays 0. Publishing a key requires its
  private scalar, so every published key can be promoted. *Edge case:* signing with a key the verifiers have not
  fetched makes every request fail until their caches expire.
- **Key delivery.** The signing key's private scalar (32 bytes, base64url) is secret material. S2 allows secret
  material in the environment, so it is read from the environment variable `KOMIRA_WORK_IDENTITY_SIGNING_KEY`. The
  next key, while one is being published, is read from `KOMIRA_WORK_IDENTITY_NEXT_KEY`; a next key without a signing
  key is refused. A missing or malformed key fails startup by name. Every other setting is a flag (`--issuer`, the
  database location, the mail sender, the listen address). The issuer is normalized once: trimmed, every trailing
  `/` removed, and absolute.
- **A person's token**, `POST /v1/identity/token {appName, orgId}`, authorized by the session bearer:

| check | answer |
|---|---|
| wrong method | `405` |
| no signed-in session | `401 unauthenticated` |
| `appName` or `orgId` missing, or `orgId` not a UUID | `422` |
| the app does not resolve: unknown, another organization's, or not entitled | `404 no_such_app`, the same for every cause |

  `sub` is the session user, `aud` the resolved app's id, and `org` the resolved app's organization, never the
  body's. A result with `sub == aud` is a server error and is never minted. *Edge case:* a distinguishable refusal
  would reveal which apps exist in another organization.
- **A service's token**, `POST /v1/identity/service-token {callerDeploymentId, audience}`:
  - It is authorized by the app's own credential in `x-komira-app-credential`: a token whose `sub == aud ==` the
    caller's id, verified against the key registered for that caller before any other read.
  - The target is reachable only through an explicit grant written by an admin of the target's organization, per
    calling app. There is no self-grant.
  - The minted token has `sub` = the verified caller, `aud` = the resolved target, and `org` = the caller's own
    organization. The reply is `{token, audience, actingOrgId, expiresInSeconds}`; the target's organization is not
    echoed.
  - Refusals: `405`; `401 app_unauthenticated` (no or invalid credential); `422`; one uniform `404`; and `409
    degenerate_audience` when the target resolves to the caller itself.

  *Edge case:* a minted token must never have `sub == aud`, because the permission check tells an app credential
  from a person's bearer by exactly that comparison.
- **Refreshing source.** A cached token is served only while `now + 60 < exp` and `now >= iat`. A failed refresh
  raises and drops the cache; it never serves the old token.

## Live permission checks

- **The check:** `POST /v1/authz/check`.
  - The person's identity token goes in `Authorization: Bearer`, or in `X-Forwarded-Authorization` behind a gateway.
    Here the forwarded header is read first, because an identity token and a gateway's token are both dotted JWTs,
    so their shape cannot tell them apart.
  - The app's own credential goes in `x-komira-app-credential`.
  - The body is `{audience, resourceType, resourceId, action, workspaceId?}`. `action` is `read`, `write` or
    `delete`; `create` and anything else is `422`. The principal comes only from the verified token, never the body.
- **Gate order:**
  1. method, `405`;
  2. user bearer present, `401 unauthenticated`;
  3. app credential present, `401 app_unauthenticated`;
  4. body parses, `422`;
  5. audience present and a UUID, `422`;
  6. the app credential verified;
  7. the user token verified (a token with `sub == aud` is refused with the same `401 unauthenticated`);
  8. `resourceType`, `resourceId` and `action`, `422`;
  9. the optional workspace fence, then the decision.

  An unauthenticated party can therefore never use the endpoint to test whether a user token is valid.
- **Replies.** An allow is `200 {allow:true}` and a deny is `200 {allow:false, reason}`, never `403`. Every reply
  carries `Cache-Control: no-store`. A service that is not wired answers `503`, which an app must treat as an outage
  (fail closed and alert). That is different from `401`, which means: mint a new token.
- **The resource's organization** comes from the resource's own row when the login service owns one. When it owns
  no row for that resource type, the claim's org is used. A store fault is a refusal, never a decision and never a
  silent change of organization. When the target resource and the caller are both apps in the same organization,
  the check allows at the peer level unless a stored grant decides otherwise; a stored restricting grant still
  wins. *Edge case:* the claim's org is the caller's own organization. It matched the resource's only while the
  audience determined the organization, and using it missed grants stored in another organization while widening
  an admin's reach the other way.
- **The app's cache.** Allows only, kept until `min(recorded_at + 300, the token's exp)`. A deny, a `503` and any
  other failure are never cached. The cache is keyed by the SHA-256 of the exact credential, the resource and the
  action, with at most 512 credentials and 64 entries each. The outcomes are allow, deny and unavailable, and
  unavailable is never an allow. *Edge case:* an app that fails open while the login service is down turns an
  outage into a bypass.
- **Revocation bound.** A revoked permission stops working within 300 seconds of the app's last recorded allow.
  Nothing is pushed to apps: the earlier system sent no removal notice, and the bound comes from the cache alone.

## Device login

- **Endpoints.** `POST /device/authorize` and `POST /device/token` are public, since the device code is the
  capability. `POST /device/approve` and `POST /device/deny` need a signed-in session.
- **Authorize**, `{device_public_key?, device_label?}`. It creates a device id (the machine identity the tokens are
  bound to) and answers `200 {device_code, user_code, verification_uri, verification_uri_complete, expires_in: 300,
  interval: 5}`. `verification_uri` comes from a flag.
- **Codes.** The device code is 32 random bytes as 64 hex characters. The user code is 8 characters shown as
  `XXXX-XXXX`, from an alphabet without `0`, `O`, `1`, `I` or `L`, and is matched exactly. Both last 300 seconds.
- **Polling**, `{grant_type, device_code}`. Errors are `400 {error}`.

| situation | answer |
|---|---|
| `device_code` missing | `invalid_request` |
| unknown, or past its 300 seconds (whatever its status) | `expired_token`; a code's existence is never revealed |
| pending, within 5 seconds of the last poll | `slow_down` |
| pending | `authorization_pending` |
| denied | `access_denied` |
| approved | `200 {access_token, refresh_token, device_id, approver_public_key, expires_in}` |

- **Approve and deny**, `{user_code, approver_public_key?}`. They reply `{device_id, device_label, status}`.

| situation | approve | deny |
|---|---|---|
| `user_code` missing | `422` | `422` |
| unknown code | `404` | `404` |
| expired | `409` | `409` |
| pending | approved, `200` | denied, `200` |
| already approved | `200`, nothing changes | `409` |
| already denied | `409` | `200`, nothing changes |

  The browser never sees the device's tokens. The two public-key fields are opaque values that pass through
  unchanged and are stored with the request. komira-work gives them meaning; the login libraries do not read them.
  The field names `device_id`, `device_public_key` and `approver_public_key` are neutral renames of the earlier
  fields; their meaning is unchanged, and komira-work's device client is rewritten with them.
- **Defects the port fixes:**
  - The earlier code minted the tokens at approval, stored them in plain text, and returned them on every poll. In
    the port, tokens are minted at the first successful poll, stored only as hashes, and a request is redeemed once.
  - The earlier user code used a modulus one short of its alphabet, so one character never appeared. The port draws
    it without bias from the whole alphabet.
- **New rules the port adds, to be confirmed** (see [Open questions](#open-questions)): the earlier system defined
  none of these.
  - Approval records the approving user. The earlier handler received the user and ignored it.
  - The access token becomes a session that lasts 1 hour, with an `expires_in`, checked by the session middleware.
    The earlier code never checked it.
  - The refresh token is hashed and rotated on every use, at `POST /device/token` with `grant_type=refresh_token`.
    Presenting a used one revokes the whole family, and the family ends 14 days after approval (the session
    lifetime). The earlier code stored it in plain text, never rotated it, and had no route that accepted it.
  - Failed user-code lookups at approval count against the approving user in the fixed-window limiter, 10 per 10
    minutes. The earlier device routes had no limit, and approving binds a device to the approver's account.

## Where the earlier rules replace the issuer draft

The issuer draft is this document's predecessor, `docs/design/oidc_issuer.md` in the git history.

| topic | issuer draft | ported rule | edge case behind the earlier rule |
|---|---|---|---|
| what a token says | a roles map was one option | identity only, 300 s, checked on each call; the roles option and the removal notices it needed are dropped | a stamped permission outlives its revocation silently |
| token claims | `client_id`, `jti`, `scope`, `auth_time`, `sid`, profile claims; `sub` was `u-` plus base32 | `iss`, `sub`, `sub_kind`, `aud`, `org`, `iat`, `exp`; UUIDs | nothing a gate could read; `sub_kind` tells the person mint from the service mint |
| `typ` | `at+jwt` | `JWT` | gateways that verify JWTs reject less common types |
| leeway | 30 s | 0 | the 300 s lifetime is the bound; a leeway would widen it |
| `kid` | RFC 7638 thumbprint | `base64url(SHA-256(x \|\| y))` | the same derivation as the earlier key sets, with no coordination and no store |
| key set path | `/.well-known/jwks.json` | `/.well-known/identity-jwks.json` | kept apart from other key sets, so a verifier never trusts another signer's keys |
| rotation waits | 1 h lead, 24 h lag | 300 s lead, retire after the lifetime plus a 60 s margin (verification leeway stays 0) | the lifetime and the caches are both 300 s |
| key delivery | a PEM file named by a flag | a secret in the environment (allowed by S2) | the deployment mounts secrets |
| sign-in | federated only, no passwords | email and password, email codes | the deployment owns its accounts; there is no upstream provider |
| MFA | left to the upstream provider | TOTP per organization, at organization entry | one organization's policy must not bind a person's other organizations |
| sessions | a cookie, 8 h, never extended | a bearer, 14 days, touched on each request; ceilings through elevation | a browser bearer must be short; organizations set their own policy |
| revoking a session | checks the affected-row count | idempotent and silent; the client clears its token | a person must never look signed in after a failed logout |
| service identity | `client_credentials` with `private_key_jwt` | a self-asserted app credential and `/v1/identity/service-token`, reached only through the target's grant | a minted token must never take the self-asserting shape |
| decision cache | allow up to 300 s, deny up to 30 s, on the AuthZEN wire | allows only, on `/v1/authz/check` | a cached deny delays a new grant; an outage must never become an allow |
| removal | a signed notice to every app | none; the cache is the bound | live checks already refuse within 300 s |
| roles | names per app per organization | one ordinal role per membership | the stored ordinal is the identity; an unknown one is a data error |
| admission | a membership, or an email invitation at first upstream sign-in | open sign-up; `oi_` invites bound to an email | teams invite by link; the invite sets the role |
| device codes | 10 min, 20 consonants, normalized input | 300 s, `XXXX-XXXX` alphabet, exact match | kept as the earlier client expects them |
| device approval | a page served by the issuer, with CSRF, an org choice and guessing limits | an authenticated `POST /device/approve` | approval comes from the signed-in app, not a page of the login service |

## Not built in the earlier implementation, left out for now

The earlier system never had an OpenID Connect issuer, so none of these is ported and all are left out for now:
- discovery documents;
- `/authorize` with the code flow and PKCE;
- `/token` with the code, refresh (beyond the device family) and `client_credentials` grants;
- `private_key_jwt` client authentication;
- ID tokens, `/userinfo` and `/end-session`;
- the upstream federation port and its adapters;
- removal notices;
- CORS for browser-only clients.

If an app ever needs standard OpenID Connect sign-in, the issuer would be built on these same stores and on `jose`,
`jwks`, `oauth` and `http_auth`.

## Rules for ported code

- Every header and comment is rewritten to describe what the new code does. No date before 2026-09-01. No name of
  a person, product, vendor, internal project or the earlier repository.
- The pointer rules hold. None of the ported files uses a pointer type in code. The earlier token-exchange helper
  would break them, and it is not ported.
- Each komira package carries the product-vocabulary test, so a package, column or identifier never spells a banned
  word. For example, an organization column is named `org`, and the device package is `device_login`. The wire
  names stay as they are (`orgId`, `workspaceId`, `actingOrgId`): komira's `identity_token` and `authz_live` types
  use `org` and a neutral `scope`, and komira-work maps the wire names to them.
- Store code calls komira's `db` operations: `get_by_key`, `put`, `conditional_update`, `query_rows_locked`,
  `create_if_absent_composite`, `delete_where`, `begin` and `commit`, and `MigrationRunner` with one statement per
  step.
- A flag that a guard reads is a timestamp or an integer, never a boolean, so one guard works on both drivers.
- Tests are behaviour tests on `db_sqlite` in memory. They inject a clock and entropy, use no fixed path and assert
  no SQL text. Tests from the earlier system come over as scenarios and are rewritten.
- Times are microseconds in the stores and seconds in tokens, as in the earlier system.

## Open questions

None of these is decided by the earlier system. Until each is decided, the port matches the earlier behaviour.

1. **TOTP replay.** The earlier system accepts a valid code again anywhere inside its 90-second window, because
   nothing records the last step used; recovery codes are single use. A guard would store the last accepted step
   per factor and refuse an equal or earlier one.
2. **Email verification.** Enforce the ruled gate (a flag, hard by default, with soft and off), or keep the earlier
   behaviour of recording verification without enforcing it.
3. **Device login's new rules.** The approver record, the 1-hour access session, the refresh route with a 14-day
   family, and the 10-per-10-minutes approval limit. The earlier system had none of these.

## Slices (one pull request each, in dependency order)

Each slice lists the earlier code it ports and the scenarios its tests bring. Every test is a behaviour test, named
in the pull request, under the repository's own rules. **K** slices go to komira. **W** slices go to komira-work,
which needs its repository bootstrap (W0) first. **U** slices wait for the Mojo UI libraries. Every store slice also
brings a migration test: the chain applies on an empty `db_sqlite`, and a second run changes nothing.

| # | repo | slice | ports | tests bring | needs |
|---|---|---|---|---|---|
| K1 | komira | **landed in komira-ai/komira#2526.** `jose`: the EC key id `base64url(SHA-256(x \|\| y))` as a signer option; `http_auth`: an ES256 anchor with `typ` `JWT` and leeway 0; the `http_auth.md` text for both | the EC key-id function | the key id of a known key; a 63-byte key refused; `Keyring` publishes the chosen key id; the anchor accepts a hand-built ES256 `JWT` and refuses one at `exp` | — |
| K2 | komira | `oauth`: the RFC 8628 error codes and the device authorization reply, additively | — | each new code renders and parses; an unknown code is still refused; existing codes unchanged | — |
| K3 | komira | `login_tokens`: session, API key and invite tokens (generation and one SHA-256 hash), email codes without modulo bias | the session and API key token modules; the invite token; the email code generator | the hash is never the plaintext; prefixes keep the hash spaces apart; every digit value is reachable | — |
| K4 | komira | `password`: PBKDF2 hash and the password policy | the password hash and policy modules | create and verify; distinct salts; a malformed hash fails sign-in; the iteration count read from the hash; code-point length; each of the 20 refused | — |
| K5 | komira | `totp`: RFC 6238 with HMAC-SHA256, the `otpauth` URI, recovery codes | the TOTP module; recovery code generation and hashing | the four SHA-256 RFC vectors; ±1 step accepted, ±2 refused; a recovery code used once | — |
| K6 | komira | `rate_limit`: the fixed-window limiter | the limiter | the 31st request per address refused; a refused request does not extend the window; email casing shares one budget; the window resets; requests without an address share one bucket | — |
| K7 | komira | `directory`: users, organizations, memberships and roles, email normalization, the last-admin guard, and their migration | the user, organization and membership stores and rows, their migrations, the email normalizer | create and read back; email unique; a non-member gets nothing; organization isolation; idempotent removal; the last admin cannot leave, be demoted or be removed, also under two concurrent calls | — |
| K8 | komira | `directory`: invites and their migration | the invite row, token and store, and its migration | issue and redeem; a wrong email leaves the invite usable; a second redeem refused; expiry at 7 days; revoke | K3, K7 |
| K9 | komira | `auth_store`: sessions and credentials, and their migration | the session store, the credential store, the dummy-hash sign-in, their migration | mint, resolve, expiry, touch, idempotent revoke, revoke all (sparing API keys is tested in K10); an unknown email costs a full verify; a user without a credential cannot sign in | K3, K4, K7 |
| K10 | komira | `auth_store`: API keys and machine principals, and their migration | the API key store and its constraints, its migration | revoke all spares API keys; the 90-day limit; expiry at resolve; authority is memberships intersected with constraints; mask `0` grants nothing and an out-of-range mask is refused; revoke by id; the list never shows the hash | K9 |
| K11 | komira | `auth_store`: second factors, elevation, the organization session policy (`sessionIdleTimeoutS`, `sessionAbsoluteTimeoutS`, `enforce2fa`), and their migration | the second-factor, elevation and organization policy stores, their migration | enrolment pending until confirmed; factors per organization; recovery codes used once; the policy defaults to off (0, 0, false); elevation ends at the organization's ceiling or 365 days | K5, K7, K9 |
| K12 | komira | `email_code`: the code store, the verification marker, and their migration | the email code store, the verification marker, their migration | 10-minute expiry; used once; a verify code refused for sign-in; the marker idempotent | K3 |
| K13 | komira | `device_login`: the state machine and store, and its migration | the device request row, store and migration; the user-code and poll decisions | each poll answer; expiry before status; each approve and deny row; codes and refresh tokens stored only as hashes; refresh rotation, and reuse revoking the family; every alphabet character reachable | K2, K3 |
| K14 | komira | `identity_token`: the claim, its two constructors, mint and verify on `jose`, the refreshing source | the identity claim and token modules, the token source | exactly the seven claims; a bad `sub_kind` refused; 300 s fixed; the units guard; algorithm confusion, tampering, a wrong key and an unknown `kid` refused; expiry at `exp` with no leeway; the K1 anchor verifies it and refuses a 301-second one; no private member published; rotation keeps issued tokens valid; refresh at 60 s; a failed refresh serves nothing | K1 |
| K15 | komira | `authz_live`: the check request and reply, the allow-only cache, the `AuthzPort` client | the live check client and the decision cache | an allow cached and clamped to `exp`; deny, `503` and failures never cached; the cache keyed by the credential; a forged token never hits another's allow; fail closed | K14 |
| W0 | komira-work | repository bootstrap: build, CI, rules, the komira dependency, flag parsing | — | the empty service builds and its check runs; an unknown flag refuses startup | — |
| W1 | komira-work | the bearer middleware: session and API key resolution, the forwarded-bearer rule | the authentication middleware | each `401` shape; routing by prefix; the forwarded bearer used only as specified | W0, K9, K10 |
| W2 | komira-work | workspaces: the store, its rows and migration | the workspace store and row | create and read back; membership per workspace | W0, K7 |
| W3 | komira-work | sign-up, password sign-in, logout, rate limits, the mail-sender port | the sign-up and sign-in handlers, the sign-up transaction, the sign-in retry on store contention, the mail sender with its fake | the sign-up order; sign-up creates everything or nothing; duplicate email `409`; one `401` for unknown and wrong; `429` per address and per email; logout `200` on any session; the verification code sent after commit | W1, W2, K4, K6, K12 |
| W4 | komira-work | email-code sign-in and verification | the code handlers | each row of the routes table; the per-email limit on all four routes; no code in any log | W3, K12 |
| W5 | komira-work | teams, invites and members | the team handlers, the create-team and accept-invite transactions | admin-only actions; the slug always gets its suffix; invite preview; accept runs the policy and rolls back as a whole; join needs the invite's email; role from the invite; cross-organization `403` | W3, K8 |
| W6 | komira-work | organization deletion with its teardown hook, and the reserved organization | the organization delete cascade; the reserved organization | the reserved organization cannot be created, joined or deleted; deletion removes members, invites, workspaces and keys; the teardown hook runs before the cascade | W5 |
| W7 | komira-work | `/users/me`: profile, password change, account deletion | the identity handlers | a change revokes all sessions and spares API keys; a wrong current password is `403`; the deletion order; a sole admin gets `409`; deletion answers `204` even when the final revoke fails | W6, K9 |
| W8 | komira-work | session policy, organization entry, the 2FA gate and routes | the session-policy, entry and second-factor handlers | each row of the entry table; the gate with its exemptions and grandfathering; enrol, confirm, recover; the elevation lifetime | W5, K11 |
| W9 | komira-work | API key routes | the API key handlers | the key shown once at mint; the list shows the prefix only, revoked keys included; revoke by id | W1, K10 |
| W10 | komira-work | the app registry: apps, the public keys registered for each, and app grants (store, migration, the admin-only write route) | the app and app-key lookups and the rows they read; the grant store | register, read and retire an app; a key registered for one app never verifies another's credential; only an admin of the target's organization writes a grant; no self-grant | W0, W5 |
| W11 | komira-work | identity-token routes, the key set route, issuer and key loading | the two mint handlers, the key set route, issuer and key loading | person and service tokens; each refusal table; the target's grant required; `503` with no key; `max-age=300`; a missing or malformed key fails startup by name | W1, W10, K14 |
| W12 | komira-work | `/v1/authz/check` | the check handler and the resource organization resolver | the gate order; deny as `200 {allow:false}`; `no-store`; the resource's organization with the claim fallback; the peer rule; a store fault refuses; two credentials never swappable | W11, W5, K15 |
| W13 | komira-work | device login routes | the device handlers and approval | the full flow; approval records the approver; tokens minted at the poll; refresh rotation; the public-key fields pass through unchanged; the eleventh failed lookup in 10 minutes refused | W1, K6, K9, K13 |
| U1 | komira-work | sign-in, sign-up, re-authentication and 2FA screens | — | — | W3, W4, W8, Mojo UI |
| U2 | komira-work | team, invite and people screens | — | — | W5, Mojo UI |
| U3 | komira-work | device approval screen | — | — | W13, Mojo UI |

K1 has landed (komira-ai/komira#2526). K2 to K7 and W0 can start at once. The order above is one valid sequence.
