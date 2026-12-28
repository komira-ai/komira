# `device_login`

## Responsibility

Device login (RFC 8628) for a login service: a desktop or command-line
program that cannot show a sign-in page gets a device code to poll with and a
user code a signed-in person approves elsewhere. The package holds the codes,
the request's state machine and its store on any `db` `Database`. It reads no
clock: times are microseconds given by the caller, and every code and token is
drawn from the caller's `login_tokens.TokenEntropy`. The HTTP routes, the
session the access token becomes, and the limit on failed approvals belong to
the service that uses it.

- **Codes.** The device code and the refresh token are 32 random bytes as 64
  lowercase hex characters. The user code is 8 characters shown as
  `XXXX-XXXX`, from the 31 characters of `USER_CODE_ALPHABET` (A to Z and 2 to
  9, without `0`, `O`, `1`, `I` or `L`). Each character comes from one byte;
  a byte of 248 or more is drawn again, so every character is equally likely
  (no modulo bias) and every one is reachable.
- **Stored only as hashes.** A request keeps `login_tokens.hash_token` of its
  device code and of its user code, and the refresh token table keeps the hash
  of each refresh token. The plaintexts are handed out once. The access token
  is a `login_tokens.SessionToken` that this package does not store; the
  caller keeps its hash as a session of the approver lasting one hour.
- **Authorize.** `DeviceLoginStore.authorize` stores a pending request for a
  device id, with the device's opaque public key and label, expiring 300
  seconds on. `DeviceAuthorization.response(verification_uri)` is the RFC 8628
  answer: both codes, the URI, the URI with `?c=<user code>`, `expires_in` 300
  and `interval` 5. A user code another request holds is drawn again, up to
  `USER_CODE_ATTEMPTS` times (`ERR_USER_CODE_TAKEN` after that).
- **Poll.** `poll` answers, in this order:

  | situation | answer |
  |---|---|
  | device code missing (`""`) | `invalid_request` |
  | unknown, past its 300 seconds (any status), or already redeemed | `expired_token` |
  | denied | `access_denied` |
  | authorized | `issued`, with the tokens (200) |
  | pending, polled again under 5 seconds after the last poll | `slow_down` |
  | pending | `authorization_pending` |

  Every error is a 400 and `PollAnswer.oauth_error()` is its RFC code. The
  authorize counts as the first poll, and each poll of a pending request
  moves the last poll to now (best effort: a failed stamp leaves the answer
  as it is). The first poll of an authorized request redeems it: one
  transaction marks it redeemed and stores the new refresh token's hash, and
  only then are the access token and refresh token handed out. Of two polls
  at once only one gets them.
- **Approve and deny,** by the user code, matched exactly:

  | situation | approve | deny |
  |---|---|---|
  | user code missing | `missing_code` 422 | `missing_code` 422 |
  | unknown code | `unknown_code` 404 | `unknown_code` 404 |
  | expired | `expired` 409 | `expired` 409 |
  | pending | `done` 200 | `done` 200 |
  | already authorized | `unchanged` 200 | `conflict` 409 |
  | already denied | `conflict` 409 | `unchanged` 200 |

  An approve records the approving user, the time and the approver's opaque
  public key; `unchanged` writes nothing, so a second approve keeps the first
  approver. The decision is one update guarded on the pending status: when
  another call decided first, the answer is read again from what it wrote.
- **Refresh.** `refresh` exchanges a refresh token for a new access token and
  a new refresh token, once. A token that was used before revokes its whole
  family (every refresh token of that device) and answers `reused`; a revoked
  family, a family past 14 days after the approve, an unknown token and a
  token whose request is gone answer `refused`; an empty one
  `missing_token`. The service answers `refused` and `reused` with the RFC
  6749 `invalid_grant` code, and on `reused` ends the device's sessions
  (`RefreshResult.device_id`).
- A stored status the package does not know raises `ERR_UNKNOWN_STATUS`; an
  authorized request with no approver raises `ERR_NO_APPROVER`. Neither is
  ever answered as a status it knows.
- `device_login_migrations()` and `migrate`: the two SQL tables, one
  statement per step, recorded in `_komira_device_login_migrations`; a second
  run applies nothing.

Postgres is not tested.

## API

| name | file | what it is |
|---|---|---|
| `DeviceLoginStore`, `DeviceAuthorization`, `DeviceTokens`, `PollResult`, `DecisionResult`, `RefreshAnswer`, `RefreshResult`, `USER_CODE_ATTEMPTS` | [store.mojo](https://github.com/komira-ai/komira/blob/main/src/device_login/store.mojo) | the store over a `Database` (`database()` borrows it, `into_database()` hands it back) and what its calls answer |
| `PollAnswer`, `DecisionAnswer`, `decide_poll`, `decide_approve`, `decide_deny` | [decisions.mojo](https://github.com/komira-ai/komira/blob/main/src/device_login/decisions.mojo) | the pure decisions of the two tables above |
| `generate_device_code`, `generate_user_code`, `generate_refresh_token`, `USER_CODE_ALPHABET`, `USER_CODE_CHARS` | [codes.mojo](https://github.com/komira-ai/komira/blob/main/src/device_login/codes.mojo) | the codes |
| `DeviceRequest`, `RefreshTokenRow`, `DEVICE_PENDING`, `DEVICE_AUTHORIZED`, `DEVICE_DENIED`, `DEVICE_CODE_TTL_S`, `DEVICE_CODE_TTL_US`, `POLL_INTERVAL_S`, `POLL_INTERVAL_US`, `ACCESS_TOKEN_TTL_S`, `ACCESS_TOKEN_TTL_US`, `REFRESH_FAMILY_TTL_US` | [rows.mojo](https://github.com/komira-ai/komira/blob/main/src/device_login/rows.mojo) | the rows, the statuses and the lifetimes |
| `DEVICE_REQUESTS`, `REFRESH_TOKENS`, `device_login_tables` | [schema.mojo](https://github.com/komira-ai/komira/blob/main/src/device_login/schema.mojo) | the tables |
| `device_login_migrations`, `migrate`, `DEVICE_LOGIN_MIGRATION_LEDGER` | [migrations.mojo](https://github.com/komira-ai/komira/blob/main/src/device_login/migrations.mojo) | the SQL migration chain |
| `ERR_ENTROPY_LENGTH`, `ERR_NO_APPROVER`, `ERR_UNKNOWN_STATUS`, `ERR_USER_CODE_TAKEN` | [errors.mojo](https://github.com/komira-ai/komira/blob/main/src/device_login/errors.mojo) | the refusal texts |

## Example

Every `mojo` example below runs as a test when the package is built.

A user code from pinned bytes: 248 and 255 are drawn again, and `b % 31` of
each byte kept picks the character:

```mojo module
from std.testing import assert_equal
from device_login import generate_user_code
from login_tokens import TokenEntropy


struct Pinned(TokenEntropy):
    var bytes: List[UInt8]
    var next: Int

    def __init__(out self, var bytes: List[UInt8]):
        self.bytes = bytes^
        self.next = 0

    def draw(mut self, count: Int) raises -> List[UInt8]:
        var out = List[UInt8]()
        for _ in range(count):
            out.append(self.bytes[self.next])
            self.next += 1
        return out^


def main() raises:
    var bytes: List[UInt8] = [248, 0, 1, 2, 255, 3, 30, 31, 61, 62]
    var entropy = Pinned(bytes^)
    assert_equal(generate_user_code(entropy), "ABCD-9A9A")
```

What a poll and an approve answer, from the request as read:

```mojo module
from std.testing import assert_equal
from db import Uuid, from_hyphenated
from device_login import (
    DEVICE_CODE_TTL_US,
    DEVICE_PENDING,
    DeviceRequest,
    decide_approve,
    decide_poll,
)


def main() raises:
    var t0: Int64 = 1790000000000000
    var request = Optional[DeviceRequest](
        DeviceRequest(
            device_id=from_hyphenated("019a0000-0000-7000-8000-000000000001"),
            device_code_hash=String("..."),
            user_code_hash=String("..."),
            status=DEVICE_PENDING,
            device_label=String("laptop"),
            device_public_key=String(""),
            approver_public_key=String(""),
            approver_user_id=Optional[Uuid](),
            created_at=t0,
            expires_at=t0 + DEVICE_CODE_TTL_US,
            last_polled_at=t0,
            decided_at=0,
            redeemed_at=0,
            family_revoked_at=0,
        )
    )
    assert_equal(decide_poll("code", request, t0 + 1).name(), "slow_down")
    assert_equal(decide_poll("code", request, t0 + 5_000_000).name(), "authorization_pending")
    assert_equal(decide_poll("code", request, t0 + DEVICE_CODE_TTL_US).name(), "expired_token")
    assert_equal(decide_poll("", request, t0).oauth_error(), "invalid_request")
    assert_equal(decide_approve("ABCD-EFGH", request, t0 + 1).http_status(), 200)
```

The store on SQLite (the shape of the calls; `db_sqlite` is not a dependency
of this package):

```text
var store = DeviceLoginStore[SqliteDatabase](
    migrate[RT, SqliteDatabase](SqliteDatabase(":memory:"), reactor))
var entropy = SystemTokenEntropy()
var a = store.authorize[RT](reactor, entropy, device_id, device_key, "laptop", now_us)
# a.response("https://login.example/device").render() goes to the device
_ = store.approve[RT](reactor, a.user_code, user_id, approver_key, now_us)
var polled = store.poll[RT](reactor, entropy, a.device_code, now_us)
# polled.answer is issued; polled.tokens holds the access and refresh tokens once
var renewed = store.refresh[RT](reactor, entropy, polled.tokens.value().refresh_token, now_us)
# presenting the old refresh token again answers reused and revokes the family
```
