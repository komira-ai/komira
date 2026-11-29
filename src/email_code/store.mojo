# =============================================================================
# email_code/store.mojo -- email codes and the verification marker on any db
#   `Database`.
# =============================================================================
#
# `EmailCodeStore[DB]` owns one `Database` and uses only its structured
# operations. Times come from the caller and the code's random bytes from the
# `TokenEntropy` the caller passes: the store reads no clock.
#
# Codes. `issue` draws a 6-digit code (`login_tokens.generate_email_code`),
# stores only its hash (hash.mojo) with the normalized email, the purpose,
# CODE_PENDING and `expires_at = now + EMAIL_CODE_LIFETIME_US` (10 minutes),
# and hands the plaintext back once. The row is inserted only if no row holds
# its hash; when an earlier code for the same email and purpose had the same
# digits, the store draws again, up to CODE_DRAW_ATTEMPTS codes, and then
# raises ERR_NO_FREE_CODE having written nothing. An older code for the email
# stays usable until it expires: a new one does not replace it.
#
# `redeem` is one conditional update: CODE_PENDING to CODE_USED on the row
# whose hash is the presented (email, purpose, code), whose stored email and
# purpose are the caller's, and whose `expires_at` is after `now`
# (`now >= expires_at` is expired). It answers True when that update changed
# the row, so of two redeems of one code only one wins, and False for every
# other cause (an unknown code, another email, another purpose, expired,
# already used), which a caller must not tell apart. A refused redeem changes
# nothing, so the right code still works after a wrong one.
#
# The verification marker. `mark_verified` records that an email is proven,
# one row per normalized email: it inserts the row if absent, and otherwise
# sets its `verified_at` to `now`. A second mark is not an error. The insert
# is atomic, so two marks at once leave one row. `is_verified` is a read by
# the normalized email. The store does not tie the marker to a code: a caller
# that redeemed a verify code calls `mark_verified`.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime

from db import Database, DbColVal, DbValue, Filter, Pred

from directory import normalize_email
from login_tokens import TokenEntropy, generate_email_code

from email_code.errors import ERR_EMPTY_EMAIL, ERR_NO_FREE_CODE
from email_code.hash import email_code_hash
from email_code.purpose import EmailCodePurpose
from email_code.schema import (
    CODE_PENDING,
    CODE_USED,
    EMAIL_CODES,
    EMAIL_VERIFIED,
    email_code_cols,
    email_verified_cols,
)

# How long an issued code redeems: 10 minutes, in microseconds.
comptime EMAIL_CODE_LIFETIME_US: Int64 = 600_000_000

# How many codes `issue` draws before it gives up on finding one whose hash no
# earlier code holds.
comptime CODE_DRAW_ATTEMPTS: Int = 4


def _text(s: String) -> DbValue:
    return DbValue.text(String(s))


def _i64(v: Int64) -> DbValue:
    return DbValue.int8(v)


def _normalized(email: String) raises -> String:
    """`normalize_email(email)`, or ERR_EMPTY_EMAIL when nothing is left."""
    var norm = normalize_email(email)
    if norm.byte_length() == 0:
        raise Error(String(ERR_EMPTY_EMAIL))
    return norm^


struct EmailCodeStore[DB: Database](Movable):
    """Email codes and the verification marker over one `Database` (see the
    module header). Owns the database by value."""

    var _db: Self.DB

    def __init__(out self, var db: Self.DB):
        self._db = db^

    def database(ref self) -> ref [self._db] Self.DB:
        """Borrow the database, to run several calls in one transaction."""
        return self._db

    def into_database(deinit self) -> Self.DB:
        """Hand the database back."""
        return self._db^

    # ---- codes --------------------------------------------------------------

    def issue[
        RT: Runtime, E: TokenEntropy
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        mut entropy: E,
        email: String,
        purpose: EmailCodePurpose,
        now_us: Int64,
    ) raises -> String:
        """A new code for `email` and `purpose`, stored as its hash and
        redeemable until `now_us + EMAIL_CODE_LIFETIME_US`; the plaintext is
        returned, never stored. Raises ERR_EMPTY_EMAIL for an email that is
        empty after normalization, and ERR_NO_FREE_CODE when each of
        CODE_DRAW_ATTEMPTS codes drawn is held by an earlier code; in both
        cases nothing is written. A failed draw raises the entropy's error."""
        var norm = _normalized(email)
        for _ in range(CODE_DRAW_ATTEMPTS):
            var code = generate_email_code(entropy)
            var code_hash = email_code_hash(norm, purpose, code)
            var row = List[DbValue]()
            row.append(_text(code_hash))
            row.append(_text(norm))
            row.append(_i64(Int64(purpose.ordinal())))
            row.append(_i64(CODE_PENDING))
            row.append(_i64(now_us + EMAIL_CODE_LIFETIME_US))
            row.append(_i64(now_us))
            var won = self._db.create_if_absent[RT](
                reactor,
                String(EMAIL_CODES),
                String("code_hash"),
                _text(code_hash),
                email_code_cols(),
                row^,
            )
            if won:
                return code^
        raise Error(String(ERR_NO_FREE_CODE))

    def redeem[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        email: String,
        purpose: EmailCodePurpose,
        code: String,
        now_us: Int64,
    ) raises -> Bool:
        """Use the code: True when it was issued for this email and purpose,
        is unused and `now_us` is before its `expires_at`, and is now used;
        False otherwise, with nothing written."""
        var guard = List[Pred]()
        guard.append(Pred.eq(String("code_hash"), _text(email_code_hash(email, purpose, code))))
        guard.append(Pred.eq(String("email"), _text(normalize_email(email))))
        guard.append(Pred.eq(String("purpose"), _i64(Int64(purpose.ordinal()))))
        guard.append(Pred.eq(String("status"), _i64(CODE_PENDING)))
        # Not expired: expires_at > now, written as expires_at >= now + 1.
        guard.append(Pred.gte(String("expires_at"), _i64(now_us + 1)))
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("status"), _i64(CODE_USED)))
        var n = self._db.conditional_update[RT](
            reactor,
            String(EMAIL_CODES),
            Filter.all_of(guard^),
            updates^,
            False,
            Optional[String](),
            List[String](),
        )
        return n == 1

    # ---- the verification marker --------------------------------------------

    def mark_verified[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], email: String, now_us: Int64) raises:
        """Record that `email` is proven at `now_us`: insert its marker, or
        set the existing marker's `verified_at` to `now_us`. Raises
        ERR_EMPTY_EMAIL, writing nothing, for an email that is empty after
        normalization."""
        var norm = _normalized(email)
        var row = List[DbValue]()
        row.append(_text(norm))
        row.append(_i64(now_us))
        var won = self._db.create_if_absent[RT](
            reactor, String(EMAIL_VERIFIED), String("email"), _text(norm), email_verified_cols(), row^
        )
        if won:
            return
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("verified_at"), _i64(now_us)))
        _ = self._db.conditional_update[RT](
            reactor,
            String(EMAIL_VERIFIED),
            Filter.just(Pred.eq(String("email"), _text(norm))),
            updates^,
            False,
            Optional[String](),
            List[String](),
        )

    def is_verified[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], email: String) raises -> Bool:
        """True when the normalized `email` has a marker."""
        var got = self._db.get_by_key[RT](
            reactor,
            String(EMAIL_VERIFIED),
            email_verified_cols(),
            String("email"),
            _text(normalize_email(email)),
        )
        return got.__bool__()
