# `email_code`

## Responsibility

The one-time codes a login service sends by email, and the record that an
email address is proven, stored on any `db` `Database`.

- `EmailCodeStore[DB](db, key)`: the store owns the database and a
  `CodeHashKey`, the server-side secret (at least 32 bytes, else
  `ERR_SHORT_KEY`) every code hash is keyed with.
- `issue`: in one transaction, void every pending code of the same email and
  purpose, so only the newest code redeems; draw a 6-digit code from the
  caller's `TokenEntropy` (`login_tokens.generate_email_code`: leading zeros
  kept, no modulo bias); store only its keyed hash with the normalized email,
  the purpose and an expiry 10 minutes on (`EMAIL_CODE_LIFETIME_US`); and
  return the plaintext once. When an earlier code for the same email and
  purpose holds the same hash, whether void or used, another code is drawn, up
  to `CODE_DRAW_ATTEMPTS`; then `ERR_NO_FREE_CODE` is raised. An email that is
  empty after normalization is `ERR_EMPTY_EMAIL`. On any refusal, or a failed
  draw, nothing changes and the earlier code still redeems.
- `redeem`: first counts one attempt against the live code of the email and
  purpose, then marks the code used if it is the presented one. A code is
  compared at most `MAX_REDEEM_ATTEMPTS` (5) times, right or wrong, also under
  concurrent guesses, and is void after that; a redeem that loses an attempt
  to a concurrent one is refused. It answers `True` only for the
  live code issued for that email and that purpose, unused, not out of
  attempts, and with `now` before its expiry (`now >= expires_at` is
  expired); it answers `False` for every other cause, so a caller answers every
  failure the same way. Of two redeems of one code only one wins.
- `EmailCodePurpose`: verify (0) and sign-in (1). The purpose is hashed with
  the code and checked again by the redeem, so a verification code never signs
  anyone in, and a sign-in code never verifies.
- `email_code_hash`: HMAC-SHA-256 under the `CodeHashKey` (64 lowercase hex
  characters) of `<normalized email>|<purpose ordinal>|<code>`, with the email
  normalized by `directory.normalize_email` (ASCII whitespace trimmed, `A`-`Z`
  folded). Only this hash is stored. A code has only a million values, so
  without the key the stored hash and email would give the code away at once;
  with it, a read of the table does not, as long as the key stays secret.
  Changing the key makes every stored code unusable.
- The verification marker: `mark_verified` keeps one row per normalized email,
  inserting it or setting its `verified_at` to `now` when it exists, so a second
  mark is not an error; `is_verified` reads it. Redeeming a verify code does not
  mark the email by itself: the caller does both.
- `email_code_migrations()` and `migrate`: the two SQL tables, one statement per
  step, recorded in `_komira_email_code_migrations`; a second run applies
  nothing.

The store reads no clock: times (microseconds) come from the caller. It never
deletes a row, so used and expired codes stay in the table. It does not limit
how many codes a caller issues or how often redeems arrive: that is the rate
limiter's job in the service in front of it. A guesser can void a person's
code by spending its attempts, and the person then asks for a new one. Postgres is not tested.

## API

| name | file | what it is |
|---|---|---|
| `EmailCodeStore`, `EMAIL_CODE_LIFETIME_US`, `CODE_DRAW_ATTEMPTS`, `MAX_REDEEM_ATTEMPTS` | [store.mojo](https://github.com/komira-ai/komira/blob/main/src/email_code/store.mojo) | the store over a `Database` (`database()` borrows it, `into_database()` hands it back) |
| `EmailCodePurpose` | [purpose.mojo](https://github.com/komira-ai/komira/blob/main/src/email_code/purpose.mojo) | what a code is for |
| `CodeHashKey`, `CODE_HASH_KEY_MIN_BYTES`, `email_code_hash` | [hash.mojo](https://github.com/komira-ai/komira/blob/main/src/email_code/hash.mojo) | the hash key and the one keyed hash stored of a code |
| `EMAIL_CODES`, `EMAIL_VERIFIED`, `CODE_PENDING`, `CODE_USED`, `CODE_VOID`, `email_code_tables` | [schema.mojo](https://github.com/komira-ai/komira/blob/main/src/email_code/schema.mojo) | the tables and the code statuses |
| `email_code_migrations`, `migrate`, `EMAIL_CODE_MIGRATION_LEDGER` | [migrations.mojo](https://github.com/komira-ai/komira/blob/main/src/email_code/migrations.mojo) | the SQL migration chain |
| `ERR_EMPTY_EMAIL`, `ERR_NO_FREE_CODE`, `ERR_SHORT_KEY` | [errors.mojo](https://github.com/komira-ai/komira/blob/main/src/email_code/errors.mojo) | the refusal texts |

## Example

Every `mojo` example below runs as a test when the package is built.

A code is hashed under the key with its normalized email and its purpose, so
the same digits for sign-in look up another row than for verify, and a short
key is refused:

```mojo module
from email_code import CodeHashKey, ERR_SHORT_KEY, EmailCodePurpose, email_code_hash
from std.testing import assert_equal, assert_true


def main() raises:
    var key = CodeHashKey(List[UInt8](length=32, fill=UInt8(9)))
    var verify = email_code_hash(key, "  Ann@Example.com", EmailCodePurpose.verify(), "042317")
    assert_equal(verify, email_code_hash(key, "ann@example.com", EmailCodePurpose.verify(), "042317"))
    assert_true(verify != email_code_hash(key, "ann@example.com", EmailCodePurpose.sign_in(), "042317"))
    assert_equal(verify.byte_length(), 64)

    var refusal = String()
    try:
        _ = CodeHashKey(List[UInt8](length=16, fill=UInt8(9)))
    except e:
        refusal = String(e)
    assert_equal(refusal, String(ERR_SHORT_KEY))
```

The store on SQLite (the shape of a call; `db_sqlite` is not a dependency of
this package):

```text
var store = EmailCodeStore[SqliteDatabase](
    migrate[RT, SqliteDatabase](SqliteDatabase(":memory:"), reactor),
    CodeHashKey(secret_key_bytes))  # 32 or more random bytes, kept secret
var entropy = SystemTokenEntropy()
var code = store.issue[RT](reactor, entropy, "ann@example.com",
    EmailCodePurpose.verify(), now_us)
# mail `code`; later, when the person types it:
if store.redeem[RT](reactor, "ann@example.com", EmailCodePurpose.verify(),
        typed, now_us):
    store.mark_verified[RT](reactor, "ann@example.com", now_us)
```
