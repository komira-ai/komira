# `directory`

## Responsibility

The people and organizations of a login service, stored on any `db`
`Database`: users, organizations, memberships with one role each, the rule
that an organization with an admin keeps one, and invites bound to one email.

- `DirectoryStore[DB]`: create and read users (by id and by email), change a
  display name; create and read organizations; add, read and list
  memberships; change a member's role and remove a member under the last-admin
  guard. It uses only the backend-neutral `Database` operations and reads no
  clock: ids and times (microseconds) come from the caller.
- Every principal is a user row with a kind: `PRINCIPAL_HUMAN` (0),
  `PRINCIPAL_AGENT` (1) or `PRINCIPAL_SERVICE` (2). `create_user` makes a
  person. `create_principal` makes an agent or a service under the
  placeholder email `principal_email(kind, slug, org)`,
  `svc.<slug>@<org, hyphenated>.system.invalid`, which no mail reaches; it
  refuses a person's kind or an unknown one (`ERR_PRINCIPAL_KIND`) and a slug
  that is not one or more of `a`-`z`, `0`-`9` and `-` (`ERR_PRINCIPAL_SLUG`),
  and otherwise refuses as `create_user` does, so one slug names one
  principal per organization. A machine principal gets access only through
  the memberships the caller adds, and has no password credential, so it
  signs in only with an API key (`auth_store`). A stored kind this package
  does not know raises on read (`ERR_UNKNOWN_PRINCIPAL_KIND`); a user written
  before the kind column reads as a person.
- A user's email is unique and matched exactly as stored, with no
  normalization: `Ann@x` and `ann@x` are two users. `create_user` checks the
  email before it inserts (`ERR_EMAIL_TAKEN`), and the column is `UNIQUE` as
  well: an insert by another connection after the check raises the backend's
  constraint error.
- An organization has a name, a slug (stored as given, `UNIQUE`), a tier
  (`TIER_INDIVIDUAL`, `TIER_TEAM`, `TIER_ENTERPRISE`; anything else is
  `ERR_UNKNOWN_TIER`) and an optional owner, which records who created it and
  is never read as a role.
- `Role`: viewer (0), developer (1), admin (2), ordered by privilege. A stored
  ordinal or a name it does not know raises (`ERR_UNKNOWN_ROLE`,
  `ERR_UNKNOWN_ROLE_NAME`); it is never coerced to a role.
- A user with no membership in an organization gets nothing from it:
  `get_membership` is `None`, and `change_role` and `remove_member` answer
  `NOT_MEMBER` without writing. `add_member` never changes an existing
  membership. A second removal is `NOT_MEMBER` and changes nothing.
- The last-admin guard: `change_role` and `remove_member` answer `LAST_ADMIN`,
  and write nothing, when the member is the organization's only admin and the
  change would take that away. A member leaving is `remove_member` of
  themselves. Admins are counted from the membership rows. Each call reads the
  organization's version, counts, moves the version by one under a guard on
  the value it read, and writes the membership, in one transaction; of two
  such calls at once only one passes, and the other counts again what the
  first committed. After `GUARD_ATTEMPTS` lost guards a call answers
  `CONFLICT` and has written nothing.
- Invites: `issue_invite`, `preview_invite`, `redeem_invite`,
  `revoke_invite`. An invite is to one organization, bound to one email
  (stored normalized; an email that is empty once normalized is
  `ERR_INVITE_EMAIL_EMPTY`), with the role a redeem gives and the user who
  issued it. `issue_invite` draws an `oi_` token (`login_tokens.InviteToken`)
  from the caller's `TokenEntropy` and returns it: the only time the
  plaintext is given out. The row keeps only `hash_token` of it, and a token
  is found by that hash. An id that exists is `ERR_INVITE_EXISTS`.
- An invite lasts `INVITE_TTL_US`, 7 days: issued at `t`, it is refused from
  `t + INVITE_TTL_US` on. Its status is `INVITE_PENDING` until one redeem
  makes it `INVITE_REDEEMED` or a revoke `INVITE_REVOKED`, and neither leaves
  again. `preview_invite` answers the invite while it is pending and not
  expired, and `None` otherwise (unknown, redeemed, revoked, expired: the
  caller cannot tell which). It writes nothing. `preview_invite` and
  `redeem_invite` raise on a stored status or role this package does not
  know (`ERR_UNKNOWN_INVITE_STATUS`, `ERR_UNKNOWN_ROLE`).
- `redeem_invite` checks the email first: a wrong one answers `None` and
  writes nothing, so the invite stays usable for the person it names. Then
  one update, guarded on the invite's id, pending status and version, makes it
  redeemed: a second redeem, or the loser of two at once, answers `None`. It
  opens no transaction, so a caller can redeem, create the user and add the
  membership in one, and a rollback leaves the invite pending.
- `revoke_invite(org, id)` revokes a pending invite of that organization and
  answers whether it did; another organization's invite, an unknown id or an
  ended invite answers `False` and changes nothing.
- What the store does not check, and the caller must:
  - At issue, that the inviter is a member of the organization (an admin
    where the caller's rules say so) and that the invited role is no higher
    than the inviter's. At redeem, the same again, since the inviter's
    membership may have changed since.
  - That the email given to `redeem_invite` is one the invitee has verified.
    The store compares it with the invite's and nothing more.
  - That the invitee is not already a member. A redeem uses the invite up
    even then, and `add_member` afterwards answers `False` and leaves the
    existing role. To leave the invite usable in that case, check the
    membership first, or redeem and add the member in one transaction and
    roll back when `add_member` answers `False`.
  - Removing old invites. Redeemed, revoked and expired rows are kept;
    nothing in this package deletes them.
- `normalize_email`: trim ASCII whitespace (space, tab, line feed, carriage
  return) and fold `A`-`Z` to `a`-`z`, every other byte kept. It is the key for
  email codes, invites, the verification marker and rate limits, not for user
  rows.
- `directory_migrations()` and `migrate`: the SQL tables, one statement per
  step, recorded in `_komira_directory_migrations`; a second run applies
  nothing.

On a backend with no multi-statement transaction (a document store) the
version move is still one atomic compare-and-set, but another call can count
the memberships between one call's version move and its membership write, so
the guard holds there only with one writer of an organization's memberships at
a time. Postgres is not tested.

## API

| name | file | what it is |
|---|---|---|
| `DirectoryStore`, `MemberChange`, `GUARD_ATTEMPTS` | [store.mojo](https://github.com/komira-ai/komira/blob/main/src/directory/src/directory/store.mojo) | the store over a `Database` (`database()` borrows it, `into_database()` hands it back), and what a guarded call did |
| `Role`, `ROLE_VIEWER`, `ROLE_DEVELOPER`, `ROLE_ADMIN` | [role.mojo](https://github.com/komira-ai/komira/blob/main/src/directory/src/directory/role.mojo) | a member's role |
| `PRINCIPAL_HUMAN`, `PRINCIPAL_AGENT`, `PRINCIPAL_SERVICE`, `PRINCIPAL_EMAIL_DOMAIN`, `principal_email` | [principal.mojo](https://github.com/komira-ai/komira/blob/main/src/directory/src/directory/principal.mojo) | the principal kinds, and a machine principal's placeholder email |
| `User`, `Organization`, `Membership`, `TIER_INDIVIDUAL`, `TIER_TEAM`, `TIER_ENTERPRISE` | [rows.mojo](https://github.com/komira-ai/komira/blob/main/src/directory/src/directory/rows.mojo) | the rows |
| `Invite`, `INVITE_PENDING`, `INVITE_REDEEMED`, `INVITE_REVOKED`, `INVITE_TTL_US` | [rows.mojo](https://github.com/komira-ai/komira/blob/main/src/directory/src/directory/rows.mojo) | an invite, its statuses and its lifetime |
| `normalize_email` | [email.mojo](https://github.com/komira-ai/komira/blob/main/src/directory/src/directory/email.mojo) | the email key of codes, invites and limits |
| `ORGANIZATIONS`, `USERS`, `MEMBERSHIPS`, `directory_tables` | [schema.mojo](https://github.com/komira-ai/komira/blob/main/src/directory/src/directory/schema.mojo) | the tables |
| `INVITES` | [schema.mojo](https://github.com/komira-ai/komira/blob/main/src/directory/src/directory/schema.mojo) | the invite table |
| `directory_migrations`, `migrate`, `DIRECTORY_MIGRATION_LEDGER` | [migrations.mojo](https://github.com/komira-ai/komira/blob/main/src/directory/src/directory/migrations.mojo) | the SQL migration chain |
| `ERR_EMAIL_TAKEN`, `ERR_USER_EXISTS`, `ERR_ORG_EXISTS`, `ERR_UNKNOWN_ROLE`, `ERR_UNKNOWN_ROLE_NAME`, `ERR_UNKNOWN_TIER` | [errors.mojo](https://github.com/komira-ai/komira/blob/main/src/directory/src/directory/errors.mojo) | the refusal texts |
| `ERR_INVITE_EMAIL_EMPTY`, `ERR_INVITE_EXISTS`, `ERR_UNKNOWN_INVITE_STATUS` | [errors.mojo](https://github.com/komira-ai/komira/blob/main/src/directory/src/directory/errors.mojo) | the invite refusal texts |
| `ERR_PRINCIPAL_KIND`, `ERR_PRINCIPAL_SLUG`, `ERR_UNKNOWN_PRINCIPAL_KIND` | [errors.mojo](https://github.com/komira-ai/komira/blob/main/src/directory/src/directory/errors.mojo) | the principal refusal texts |

## Example

Every `mojo` example below runs as a test when the package is built.

An email is normalized for codes and invites; a role decodes only from a value
it knows:

```mojo module
from directory import ERR_UNKNOWN_ROLE, Role, normalize_email
from std.testing import assert_equal, assert_false, assert_true


def main() raises:
    assert_equal(normalize_email("  Ann.Lee@Example.COM\n"), "ann.lee@example.com")

    assert_true(Role.from_str("admin").at_least(Role.developer()))
    assert_false(Role.viewer().is_admin())

    var refusal = String()
    try:
        _ = Role.from_int(7)
    except e:
        refusal = String(e)
    assert_equal(refusal, String(ERR_UNKNOWN_ROLE) + "7")
```

An invite lasts 7 days, and its token is the `oi_` class of `login_tokens`:

```mojo module
from directory import INVITE_PENDING, INVITE_REDEEMED, INVITE_REVOKED, INVITE_TTL_US
from login_tokens import INVITE_PREFIX, InviteToken, SystemTokenEntropy, hash_token
from std.testing import assert_equal, assert_true


def main() raises:
    assert_equal(INVITE_TTL_US, Int64(7 * 24 * 3600 * 1_000_000))
    assert_true(INVITE_PENDING != INVITE_REDEEMED and INVITE_REDEEMED != INVITE_REVOKED)

    var entropy = SystemTokenEntropy()
    var token = InviteToken.generate(entropy)
    assert_true(token.as_str().startswith(INVITE_PREFIX))
    # The invite row keeps this, never the token.
    assert_equal(token.hashed(), hash_token(token.as_str()))
```

A machine principal's email is a placeholder under `.system.invalid`, and a
person's kind is refused for one:

```mojo module
from db import from_hyphenated
from directory import ERR_PRINCIPAL_KIND, PRINCIPAL_HUMAN, PRINCIPAL_SERVICE, principal_email
from std.testing import assert_equal


def main() raises:
    var org = from_hyphenated("019a0000-0000-7000-8000-000000000020")
    assert_equal(
        principal_email(PRINCIPAL_SERVICE, "deploy", org),
        "svc.deploy@019a0000-0000-7000-8000-000000000020.system.invalid",
    )
    var refusal = String()
    try:
        _ = principal_email(PRINCIPAL_HUMAN, "deploy", org)
    except e:
        refusal = String(e)
    assert_equal(refusal, String(ERR_PRINCIPAL_KIND) + "0")
```

The store on SQLite (the shape of a call; `db_sqlite` is not a dependency of
this package):

```text
var store = DirectoryStore[SqliteDatabase](
    migrate[RT, SqliteDatabase](SqliteDatabase(":memory:"), reactor))
_ = store.create_user[RT](reactor, ann_id, "ann@example.com", "Ann", now_us)
_ = store.create_org[RT](reactor, org_id, "Acme", "acme-0190abcd", TIER_TEAM,
    Optional[Uuid](ann_id), now_us)
_ = store.add_member[RT](reactor, org_id, ann_id, Role.admin(), now_us)
var change = store.remove_member[RT](reactor, org_id, ann_id)
# change == MemberChange.last_admin(): Ann is the only admin

var entropy = SystemTokenEntropy()
var token = store.issue_invite[RT](reactor, entropy, invite_id, org_id,
    "Bo@Example.com", Role.developer(), ann_id, now_us)
# token.as_str() goes to Bo once; the row keeps token.hashed()
_ = store.redeem_invite[RT](reactor, token.as_str(), "eve@example.com", now_us)
# None: another email, and the invite is still pending
var invite = store.redeem_invite[RT](reactor, token.as_str(), "bo@example.com", now_us)
# invite.value().role is developer; a second redeem answers None

var robot = store.create_principal[RT](reactor, robot_id, PRINCIPAL_SERVICE,
    "deploy", org_id, "Deploy", now_us)
# robot.email is svc.deploy@<org_id>.system.invalid; it has no credential
_ = store.add_member[RT](reactor, org_id, robot.id, Role.developer(), now_us)
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/directory`, version 0.1.0 (`mopm.toml`). The library is `src/directory/`, its tests are `tests/`. It depends on async_rt, db and login_tokens, sibling directories (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.async_rt >=0.1,<0.2`, `mojo-komira-ai.db >=0.1,<0.2` and `mojo-komira-ai.login_tokens >=0.1,<0.2` as dependencies and holds none of those packages' files: installing `directory` installs them with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure; `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/directory:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.directory-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:directory` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
