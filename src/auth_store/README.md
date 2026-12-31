# `auth_store`

## Responsibility

The sessions, password credentials, API keys, second factors, elevations and
organization session policies of a login service, stored on any `db`
`Database`. The stores read no clock: ids, times (microseconds) and lifetimes
come from the caller, and the 32 bytes of a session bearer or an API key from
the caller's `login_tokens.TokenEntropy`.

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
- `SecondFactorStore[DB]`: a TOTP second factor per person and organization,
  so one organization's policy never binds the person's others. The caller
  makes the secret and the recovery codes (`totp`) and verifies a code before
  it confirms or disables; the store checks no code.
  - `enrol` stores a pending factor with the secret (base32) and the stored
    form of its recovery codes (`totp.recovery_hashes_json`, the SHA-256 of
    each, never a code). Over a pending or disabled factor it takes that one's
    place. While the factor is enabled it is refused
    (`ERR_SECOND_FACTOR_ENABLED`): the person disables it first, which takes a
    code, so a session alone can never swap in another authenticator.
  - `confirm` enables it and stamps `confirmed_at`. A pending factor counts
    as no factor (`SecondFactor.is_enabled`).
  - `disable` turns it off and keeps the row.
  - `consume_recovery` answers True for an unused recovery code of an
    enabled factor and removes it, so it works once; any other code, and any
    code of a pending or disabled factor, is False and writes nothing.
  - `get` reads the factor of a person in an organization.
- `ElevationStore[DB]`: that a session entered an organization, and until
  when; one per session and organization.
  - `elevate` records the entry from `now` until `now + lifetime`; entering
    again replaces it with a new lifetime.
  - `is_elevated` is true while `now < expires_at`. `revoke` ends it now.
  - `elevation_lifetime_us` is the lifetime: the smaller non-zero one of the
    organization's idle and absolute timeouts, or
    `ELEVATION_DEFAULT_LIFETIME_US` (365 days) when it sets neither. That is
    the only place the timeouts bind, so they bind only an organization that
    requires a second factor, and only its own elevations.
- `SessionPolicyStore[DB]`: an organization's session policy, an idle and an
  absolute timeout in seconds (0 means no ceiling) and whether it requires a
  second factor.
  - `get` answers `SessionPolicy.off` (0, 0, not required) for an
    organization that never set one.
  - `set` changes the fields given and keeps those left out. A timeout below
    0 or above `SESSION_TIMEOUT_MAX_S` is refused
    (`ERR_SESSION_POLICY_TIMEOUT`) before anything is written.
- Every write of these three stores is guarded on the version it read: one
  that another call overtook writes nothing and raises
  `ERR_SECOND_FACTOR_CONFLICT`, `ERR_ELEVATION_CONFLICT` or
  `ERR_SESSION_POLICY_CONFLICT`, so one recovery code is never accepted twice.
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
each capability needs, who may mint, list or revoke a key, the
organization-entry answers (`enroll_required`, `totp_required`), the
`org_2fa_required` gate and the routes it exempts, and the `422` for a
negative timeout. Postgres is not tested.

## API

| name | file | what it is |
|---|---|---|
| `SessionStore`, `SessionResolution` | [session_store.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/src/auth_store/session_store.mojo) | the session store, and what `resolve` found |
| `ApiKeyStore`, `API_KEY_MAX_LIFETIME_US`, `API_KEY_DISPLAY_HEX`, `api_key_display_prefix`, `lifetime_is_valid` | [api_key_store.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/src/auth_store/api_key_store.mojo) | the API key store, its lifetime limit and its display prefix |
| `key_decision` | [authority.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/src/auth_store/authority.mojo) | what a key may do: the membership, then the constraints |
| `KeyConstraints`, `KeyDecision`, `KEY_MASK_UNCONSTRAINED`, `CAPABILITY_COUNT`, `mask_allows`, `mask_is_valid` | [constraints.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/src/auth_store/constraints.mojo) | a key's narrowing, the mask rules, and a decision's answers |
| `SecondFactorStore` | [second_factor_store.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/src/auth_store/second_factor_store.mojo) | a TOTP factor per person and organization, and its recovery codes |
| `ElevationStore`, `ELEVATION_DEFAULT_LIFETIME_US`, `elevation_lifetime_us` | [elevation_store.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/src/auth_store/elevation_store.mojo) | a session's entry into an organization, and how long it lasts |
| `SessionPolicyStore`, `SESSION_TIMEOUT_MAX_S`, `timeout_is_valid` | [session_policy_store.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/src/auth_store/session_policy_store.mojo) | an organization's session policy |
| `CredentialStore`, `sign_in_hash` | [credential_store.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/src/auth_store/credential_store.mojo) | the credential store, and the hash a sign-in verifies against |
| `Session`, `UserCredential`, `ApiKeyInfo`, `SecondFactor`, `Elevation`, `SessionPolicy`, `SESSION_LIFETIME_US` | [rows.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/src/auth_store/rows.mojo) | the rows, and the interactive session lifetime |
| `SESSIONS`, `CREDENTIALS`, `API_KEYS`, `SECOND_FACTORS`, `ELEVATIONS`, `SESSION_POLICIES`, `auth_store_tables` | [schema.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/src/auth_store/schema.mojo) | the tables |
| `auth_store_migrations`, `migrate`, `AUTH_STORE_MIGRATION_LEDGER` | [migrations.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/src/auth_store/migrations.mojo) | the SQL migration chain |
| `ERR_API_KEY_LIFETIME`, `ERR_API_KEY_MASK`, `ERR_API_KEY_NIL_SCOPE`, `ERR_CREDENTIAL_EMAIL_TAKEN`, `ERR_CREDENTIAL_EXISTS`, `ERR_ELEVATION_CONFLICT`, `ERR_SECOND_FACTOR_CONFLICT`, `ERR_SECOND_FACTOR_ENABLED`, `ERR_SESSION_POLICY_CONFLICT`, `ERR_SESSION_POLICY_TIMEOUT` | [errors.mojo](https://github.com/komira-ai/komira/blob/main/src/auth_store/src/auth_store/errors.mojo) | the refusal texts |

## Example

Every `mojo` example below runs as a test when the package is built.

An unknown email is checked against the full-cost dummy hash, and a resolve
answers one of three outcomes:

```mojo module
from auth_store import SESSION_LIFETIME_US, SessionResolution, UserCredential, sign_in_hash
from password import PasswordHash
from std.testing import assert_equal, assert_false, assert_true


def main() raises:
    assert_equal(sign_in_hash(Optional[UserCredential]()).as_str(), PasswordHash.dummy().as_str())
    assert_true(PasswordHash.dummy().as_str().startswith("pbkdf2_sha256$600000$"))

    assert_equal(SESSION_LIFETIME_US, Int64(14 * 24 * 3600) * 1_000_000)
    assert_true(SessionResolution.expired().is_expired())
    assert_false(SessionResolution.invalid().is_valid())
```

A key's mask narrows and never permits by itself: `0` permits nothing, `-1`
narrows nothing, and a mask naming a capability that does not exist is
refused at mint:

```mojo module
from auth_store import CAPABILITY_COUNT, KEY_MASK_UNCONSTRAINED, KeyConstraints, mask_allows, mask_is_valid
from db import Uuid, from_hyphenated
from std.testing import assert_false, assert_true


def main() raises:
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

An organization's policy is off until it sets one, an elevation lasts until
its ceiling or 365 days, and a pending factor counts as none:

```mojo module
from auth_store import ELEVATION_DEFAULT_LIFETIME_US, SESSION_TIMEOUT_MAX_S, Elevation, SecondFactor
from auth_store import SessionPolicy, elevation_lifetime_us, timeout_is_valid
from db import from_hyphenated
from std.testing import assert_equal, assert_false, assert_true


def main() raises:
    var org = from_hyphenated("019a0000-0000-7000-8000-000000000020")
    var off = SessionPolicy.off(org)
    assert_equal(off.idle_timeout_s, Int64(0))
    assert_equal(off.absolute_timeout_s, Int64(0))
    assert_false(off.enforce_2fa)
    assert_equal(elevation_lifetime_us(off), ELEVATION_DEFAULT_LIFETIME_US)
    assert_equal(ELEVATION_DEFAULT_LIFETIME_US, Int64(365 * 24 * 3600) * 1_000_000)

    var strict = SessionPolicy(
        org=org, idle_timeout_s=900, absolute_timeout_s=3600, enforce_2fa=True, updated_at=0, version=1
    )
    assert_equal(elevation_lifetime_us(strict), Int64(900) * 1_000_000)
    assert_false(timeout_is_valid(-1))
    assert_false(timeout_is_valid(SESSION_TIMEOUT_MAX_S + 1))

    var session = from_hyphenated("019a0000-0000-7000-8000-000000000001")
    var entered = Elevation(session_id=session, org=org, elevated_at=0, expires_at=10, version=1)
    assert_true(entered.is_live(9))
    assert_false(entered.is_live(10))

    var person = from_hyphenated("019a0000-0000-7000-8000-000000000010")
    var pending = SecondFactor(
        user_id=person, org=org, secret_b32="JBSWY3DPEHPK3PXP", enabled=False,
        recovery_hashes="[]", created_at=0, confirmed_at=0, version=1,
    )
    assert_false(pending.is_enabled())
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

var factors = SecondFactorStore[SqliteDatabase](keys^.into_database())
var codes = recovery_codes_generate()  # shown to the person once
_ = factors.enrol[RT](reactor, ann_id, org_id, totp_secret_b32(Span(secret)),
    recovery_hashes_json(codes), now_us)
# after totp_verify of the code the person typed:
_ = factors.confirm[RT](reactor, ann_id, org_id, now_us)
var policies = SessionPolicyStore[SqliteDatabase](factors^.into_database())
var policy = policies.set[RT](reactor, org_id, Optional[Int64](900), Optional[Int64](),
    Optional[Bool](True), now_us)
var elevations = ElevationStore[SqliteDatabase](policies^.into_database())
# at organization entry, after a valid code or factors.consume_recovery:
_ = elevations.elevate[RT](reactor, session_id, org_id, now_us, elevation_lifetime_us(policy))
# the gate: elevations.is_elevated[RT](reactor, session_id, org_id, now_us)
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/auth_store`, version 0.1.0 (`mopm.toml`). The library is `src/auth_store/`, its tests are `tests/`. It depends on async_rt, db, directory, login_tokens, password and totp, sibling directories (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.async_rt >=0.1,<0.2`, `mojo-komira-ai.db >=0.1,<0.2`, `mojo-komira-ai.directory >=0.1,<0.2`, `mojo-komira-ai.login_tokens >=0.1,<0.2`, `mojo-komira-ai.password >=0.1,<0.2` and `mojo-komira-ai.totp >=0.1,<0.2` as dependencies and holds none of those packages' files: installing `auth_store` installs them with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure; `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/auth_store:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.auth_store-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:auth_store` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
