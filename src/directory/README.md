# `directory`

## Responsibility

The people and organizations of a login service, stored on any `db`
`Database`: users, organizations, memberships with one role each, and the rule
that an organization with an admin keeps one.

- `DirectoryStore[DB]`: create and read users (by id and by email), change a
  display name; create and read organizations; add, read and list
  memberships; change a member's role and remove a member under the last-admin
  guard. It uses only the backend-neutral `Database` operations and reads no
  clock: ids and times (microseconds) come from the caller.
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
| `DirectoryStore`, `MemberChange`, `GUARD_ATTEMPTS` | [store.mojo](https://github.com/komira-ai/komira/blob/main/src/directory/store.mojo) | the store over a `Database` (`database()` borrows it, `into_database()` hands it back), and what a guarded call did |
| `Role`, `ROLE_VIEWER`, `ROLE_DEVELOPER`, `ROLE_ADMIN` | [role.mojo](https://github.com/komira-ai/komira/blob/main/src/directory/role.mojo) | a member's role |
| `User`, `Organization`, `Membership`, `TIER_INDIVIDUAL`, `TIER_TEAM`, `TIER_ENTERPRISE` | [rows.mojo](https://github.com/komira-ai/komira/blob/main/src/directory/rows.mojo) | the rows |
| `normalize_email` | [email.mojo](https://github.com/komira-ai/komira/blob/main/src/directory/email.mojo) | the email key of codes, invites and limits |
| `ORGANIZATIONS`, `USERS`, `MEMBERSHIPS`, `directory_tables` | [schema.mojo](https://github.com/komira-ai/komira/blob/main/src/directory/schema.mojo) | the tables |
| `directory_migrations`, `migrate`, `DIRECTORY_MIGRATION_LEDGER` | [migrations.mojo](https://github.com/komira-ai/komira/blob/main/src/directory/migrations.mojo) | the SQL migration chain |
| `ERR_EMAIL_TAKEN`, `ERR_USER_EXISTS`, `ERR_ORG_EXISTS`, `ERR_UNKNOWN_ROLE`, `ERR_UNKNOWN_ROLE_NAME`, `ERR_UNKNOWN_TIER` | [errors.mojo](https://github.com/komira-ai/komira/blob/main/src/directory/errors.mojo) | the refusal texts |

## Example

Every `mojo` example below runs as a test when the package is built.

An email is normalized for codes and invites; a role decodes only from a value
it knows:

```mojo
from directory import ERR_UNKNOWN_ROLE, Role, normalize_email
from std.testing import assert_equal, assert_false, assert_true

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
```
