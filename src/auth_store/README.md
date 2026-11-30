# `auth_store`

## Responsibility

The sessions and password credentials of a login service, stored on any `db`
`Database`. The stores read no clock: ids, times (microseconds) and lifetimes
come from the caller, and a session bearer's 32 bytes from the caller's
`login_tokens.TokenEntropy`.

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
    conditional update. It writes only the session table.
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
- `auth_store_migrations()` and `migrate`: the SQL tables, one statement per
  step, recorded in `_komira_auth_store_migrations`; a second run applies
  nothing. The chain shares a database with the `directory` chain, so a
  user, a credential and a session can be written in one transaction:
  `database()` borrows a store's database, and `into_database()` hands it to
  the next store.

The stores answer; the HTTP shapes are the caller's. These include a bare
`401` for `invalid`, `X-Auth-Reason: session_expired` for `expired`, a touch
failure that never fails a request, and the password policy checked before
`create_credential` or `set_password`. Postgres is not tested.

## API

| name | file | what it is |
|---|---|---|
| `SessionStore`, `SessionResolution` | [session_store.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/session_store.mojo) | the session store, and what `resolve` found |
| `CredentialStore`, `sign_in_hash` | [credential_store.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/credential_store.mojo) | the credential store, and the hash a sign-in verifies against |
| `Session`, `UserCredential`, `SESSION_LIFETIME_US` | [rows.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/rows.mojo) | the rows, and the interactive session lifetime |
| `SESSIONS`, `CREDENTIALS`, `auth_store_tables` | [schema.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/schema.mojo) | the tables |
| `auth_store_migrations`, `migrate`, `AUTH_STORE_MIGRATION_LEDGER` | [migrations.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/migrations.mojo) | the SQL migration chain |
| `ERR_CREDENTIAL_EMAIL_TAKEN`, `ERR_CREDENTIAL_EXISTS` | [errors.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/errors.mojo) | the refusal texts |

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
```
