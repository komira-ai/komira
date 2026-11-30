# `auth_store`

## Responsibility

The sessions, password credentials and API keys of a login service, stored on
any `db` `Database`. The stores read no clock: ids, times (microseconds) and
lifetimes come from the caller, and the 32 bytes of a session bearer or an API
key from the caller's `login_tokens.TokenEntropy`.

- `SessionStore[DB]`:
  - `mint` makes a bearer (`login_tokens.SessionToken`, 64 lowercase hex
    characters, no prefix). The row keeps only its SHA-256 and the plaintext
    is returned once, so a read of the session table never yields a usable
    bearer. A session lives from `now` until `now + lifetime`;
    `SESSION_LIFETIME_US` (14 days) is the lifetime of every interactive
    sign-in.
  - `resolve` answers a `SessionResolution`: `valid` with the session,
    `invalid` for an unknown or revoked bearer, or `expired` for a known, live
    session with `expires_at <= now`. A revoked session is `invalid` even past
    its expiry: a revoke is a hard logout, not a lapse.
  - `touch` sets `last_seen_at` (the last write wins). It moves neither the
    version nor the expiry.
  - `revoke` revokes the bearer's session and moves its version by one. An
    unknown or already revoked bearer is a silent success that writes nothing,
    so a second logout never fails.
  - `revoke_all_for_user` revokes every live session of a user in one
    conditional update. It writes only the session table: a password change
    or an account deletion never takes down an API key a script uses.
  - `get` reads a session by id.
- `CredentialStore[DB]`: one credential per user, with the email exactly as
  given and the `password` package's PBKDF2 form, never the password.
  - `create_credential` refuses an email another credential has, matched
    exactly (`ERR_CREDENTIAL_EMAIL_TAKEN`), and a user that has a credential
    (`ERR_CREDENTIAL_EXISTS`). The email column is `UNIQUE` as well.
  - `get` and `get_by_email` read a credential with no password check.
  - `set_password` replaces the hash and stamps `updated_at`.
  - `authenticate` answers the user id for a matching email and password,
    and `None` otherwise. It verifies the password against the stored hash,
    or against `PasswordHash.dummy()` when no credential has the email
    (`sign_in_hash`), so an unknown email and a wrong password get the same
    answer for the same full PBKDF2 derivation. A password over the
    `password` byte limit, and a stored hash that does not parse, answer
    `None` without deriving anything; a corrupt hash never raises. A user
    with no credential row can never sign in with a password.
- `ApiKeyStore[DB]`: API keys for scripts and machine principals. A key names
  a principal (a `directory` user, a person or an agent or service) and never
  carries authority of its own.
  - `mint` makes a key (`login_tokens.ApiKeyToken`, `ak_` and 64 lowercase
    hex characters). The row keeps the SHA-256 of the whole key, prefix
    included, so its hash never collides with a session's; the key is
    returned once. It also keeps the display prefix (`ak_` and the first 8 hex
    characters) and the caller's label. The lifetime is required: more than 0
    and at most `API_KEY_MAX_LIFETIME_US` (90 days), the same for a person's
    key and a machine's (`ERR_API_KEY_LIFETIME`).
  - The key's `KeyConstraints`: an organization, always set; an optional
    scope, a narrowing value the caller chooses (a sub-division's id, say),
    whose empty value narrows nothing (`ERR_API_KEY_NIL_SCOPE` refuses the nil
    UUID, which stores "empty"); and a capability mask: `KEY_MASK_UNCONSTRAINED`
    (`-1`) narrows nothing, `0` permits nothing, and any other mask is
    non-negative with bits only below `CAPABILITY_COUNT`. Any other mask
    is refused at mint (`ERR_API_KEY_MASK`), so a key cannot name a
    capability that does not exist yet.
  - `resolve` answers the key as `ApiKeyInfo`, or `None` for an unknown,
    revoked or expired key (`now >= expires_at`): one answer, a bare `401`.
  - `revoke` is by id and idempotent: an unknown or already revoked id writes
    nothing, so the secret is never needed again. `get` reads a key by id.
  - `list_keys` answers an organization's keys, or one scope's, revoked and
    expired ones included, in id order. No read projects the hash column, and
    `ApiKeyInfo` has no field for it, so a list never shows it.
- `key_decision`: a key's effective authority is its principal's membership
  at the moment of the call, intersected with the key's constraints. The
  caller reads the membership (`DirectoryStore.get_membership`) and passes
  the role its rules require for the capability. No membership (or one that
  is not the key principal's in that organization) is `not_a_member`, a lower
  role `insufficient_role`, and only then a call outside the constraints
  (another organization, another scope or none under a scope, a capability
  the mask leaves out) `key_constraint`. So a key is never more than its
  principal, and removing the membership ends what every key of it can do at
  the next call, with no key written. `mask_allows` is false for a stored
  mask no mint wrote.
- `auth_store_migrations()` and `migrate`: the SQL tables, one statement per
  step, recorded in `_komira_auth_store_migrations`; a second run applies
  nothing. The chain shares a database with the `directory` chain, so a
  user, a credential and a session can be written in one transaction:
  `database()` borrows a store's database, and `into_database()` hands it to
  the next store.

The stores answer; the HTTP shapes are the caller's. These include a bare
`401` for `invalid`, `X-Auth-Reason: session_expired` for `expired`, a touch
failure that never fails a request, the password policy checked before
`create_credential` or `set_password`, picking the session or the API key
store by the bearer's `ak_` prefix (`login_tokens.is_api_key`), which role
each capability needs, and who may mint, list or revoke a key. Postgres is
not tested.

## API

| name | file | what it is |
|---|---|---|
| `SessionStore`, `SessionResolution` | [session_store.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/session_store.mojo) | the session store, and what `resolve` found |
| `ApiKeyStore`, `API_KEY_MAX_LIFETIME_US`, `API_KEY_DISPLAY_HEX`, `api_key_display_prefix`, `lifetime_is_valid` | [api_key_store.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/api_key_store.mojo) | the API key store, its lifetime limit and its display prefix |
| `key_decision` | [authority.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/authority.mojo) | what a key may do: the membership, then the constraints |
| `KeyConstraints`, `KeyDecision`, `KEY_MASK_UNCONSTRAINED`, `CAPABILITY_COUNT`, `mask_allows`, `mask_is_valid` | [constraints.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/constraints.mojo) | a key's narrowing, the mask rules, and a decision's answers |
| `CredentialStore`, `sign_in_hash` | [credential_store.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/credential_store.mojo) | the credential store, and the hash a sign-in verifies against |
| `Session`, `UserCredential`, `ApiKeyInfo`, `SESSION_LIFETIME_US` | [rows.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/rows.mojo) | the rows, and the interactive session lifetime |
| `SESSIONS`, `CREDENTIALS`, `API_KEYS`, `auth_store_tables` | [schema.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/schema.mojo) | the tables |
| `auth_store_migrations`, `migrate`, `AUTH_STORE_MIGRATION_LEDGER` | [migrations.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/migrations.mojo) | the SQL migration chain |
| `ERR_API_KEY_LIFETIME`, `ERR_API_KEY_MASK`, `ERR_API_KEY_NIL_SCOPE`, `ERR_CREDENTIAL_EMAIL_TAKEN`, `ERR_CREDENTIAL_EXISTS` | [errors.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/errors.mojo) | the refusal texts |

## Example

Every `mojo` example below runs as a test when the package is built.

An unknown email is checked against the full-cost dummy hash, and a resolve
answers one of three outcomes:

```mojo
from auth_store import SESSION_LIFETIME_US, SessionResolution, UserCredential, sign_in_hash
from password import PasswordHash
from std.testing import assert_equal, assert_false, assert_true

assert_equal(sign_in_hash(Optional[UserCredential]()).as_str(), PasswordHash.dummy().as_str())
assert_true(PasswordHash.dummy().as_str().startswith("pbkdf2_sha256$600000$"))

assert_equal(SESSION_LIFETIME_US, Int64(14 * 24 * 3600) * 1_000_000)
assert_true(SessionResolution.expired().is_expired())
assert_false(SessionResolution.invalid().is_valid())
```

A key's mask narrows and never permits by itself: `0` permits nothing, `-1`
narrows nothing, and a mask naming a capability that does not exist is
refused at mint:

```mojo
from auth_store import CAPABILITY_COUNT, KEY_MASK_UNCONSTRAINED, KeyConstraints, mask_allows, mask_is_valid
from db import Uuid, from_hyphenated
from std.testing import assert_false, assert_true

assert_false(mask_allows(0, 0))
assert_true(mask_allows(KEY_MASK_UNCONSTRAINED, CAPABILITY_COUNT - 1))
assert_false(mask_is_valid(Int64(1) << Int64(CAPABILITY_COUNT)))
assert_false(mask_is_valid(-2))

var org = from_hyphenated("019a0000-0000-7000-8000-000000000020")
var other = from_hyphenated("019a0000-0000-7000-8000-000000000021")
var read_only = KeyConstraints(org=org, scope=Optional[Uuid](), capability_mask=1)
assert_true(read_only.permits(org, Optional[Uuid](), 0))
assert_false(read_only.permits(org, Optional[Uuid](), 1))
assert_false(read_only.permits(other, Optional[Uuid](), 0))
```

The stores on SQLite (the shape of a call; `db_sqlite` is not a dependency of
this package):

```text
var db = migrate[RT, SqliteDatabase](SqliteDatabase(":memory:"), reactor)
var credentials = CredentialStore[SqliteDatabase](db^)
_ = credentials.create_credential[RT](reactor, ann_id, "ann@example.com", password, now_us)
var who = credentials.authenticate[RT](reactor, "ann@example.com", password)
# who.value() == ann_id; an unknown email or a wrong password is None
var sessions = SessionStore[SqliteDatabase](credentials^.into_database())
var token = sessions.mint[RT, SystemTokenEntropy](
    reactor, entropy, session_id, ann_id, now_us, SESSION_LIFETIME_US)
var found = sessions.resolve[RT](reactor, token.as_str(), now_us)
# found.is_valid(); after sessions.revoke[RT](reactor, token.as_str()) it is invalid

var keys = ApiKeyStore[SqliteDatabase](sessions^.into_database())
var key = keys.mint[RT, SystemTokenEntropy](reactor, entropy, key_id, robot_id,
    KeyConstraints(org=org_id, scope=Optional[Uuid](), capability_mask=KEY_MASK_UNCONSTRAINED),
    "deploy script", now_us, API_KEY_MAX_LIFETIME_US)
# key.as_str() goes to the script once; the list shows only "ak_" and 8 hex
var live = keys.resolve[RT](reactor, key.as_str(), now_us)
# per call: the membership now, then the key's constraints
var membership = people.get_membership[RT](reactor, org_id, robot_id)
var decision = key_decision(live.value(), membership, Role.developer(), org_id,
    Optional[Uuid](), capability)
keys.revoke[RT](reactor, key_id)  # by id; a second revoke writes nothing
```
