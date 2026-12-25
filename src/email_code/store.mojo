# =============================================================================
# email_code/store.mojo -- email codes and the verification marker on any db
#   `Database`.
# =============================================================================
#
# `EmailCodeStore[DB]` owns one `Database` and the `CodeHashKey`, and uses only
# the database's transaction verbs and structured operations. Times come from
# the caller and the code's random bytes from the `TokenEntropy` the caller
# passes: the store reads no clock.
#
# Codes. `issue`, in one transaction:
#
#   1. sets every CODE_PENDING code of the same email and purpose to
#      CODE_VOID, so only the newest code redeems and asking for many codes
#      does not give a guesser many targets;
#   2. draws a 6-digit code (`login_tokens.generate_email_code`) and inserts
#      its keyed hash (hash.mojo) with the normalized email, the purpose,
#      CODE_PENDING, no attempts and `expires_at = now +
#      EMAIL_CODE_LIFETIME_US` (10 minutes), only if no row holds that hash;
#      when an earlier code for the same email and purpose had the same
#      digits, it draws again, up to CODE_DRAW_ATTEMPTS codes;
#   3. commits and hands the plaintext back once.
#
# When every draw is held it rolls back and raises ERR_NO_FREE_CODE; a failed
# draw rolls back and raises the entropy's error. Either way nothing changed,
# and the earlier code still redeems.
#
# `redeem`:
#
#   1. reads the live codes of the email and purpose (CODE_PENDING, fewer than
#      MAX_REDEEM_ATTEMPTS attempts, `expires_at` after `now`; `now >=
#      expires_at` is expired); none answers False;
#   2. claims one attempt on each, moving its `attempts` by one under a guard
#      on the count it read, so a concurrent redeem that moved it first wins
#      that attempt and this one does not;
#   3. compares the presented (email, purpose, code) hash only with the codes
#      it claimed in step 2: no match answers False;
#   4. moves the matching code from CODE_PENDING to CODE_USED, unexpired,
#      and answers True when that update changed the row.
#
# Every redeem, right or wrong, spends one attempt of each live code before
# any comparison, and a code is compared only by the redeem that won one of its
# attempts, so it is compared at most MAX_REDEEM_ATTEMPTS times, also under
# concurrent guesses and with two pending codes (two issues at the same
# moment can each miss the other's new row). After that many it is void. A
# redeem that loses an attempt to a concurrent one is refused, even with the
# right code. Of two redeems of one code only one wins step 4. False covers
# every cause (an unknown code, another email, another purpose, expired,
# used, void, out of attempts), which a caller must not tell apart.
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

from db import Database, DbColVal, DbValue, Filter, Order, Pred

from directory import normalize_email
from login_tokens import TokenEntropy, generate_email_code

from email_code.errors import ERR_EMPTY_EMAIL, ERR_NO_FREE_CODE
from email_code.hash import CodeHashKey, email_code_hash
from email_code.purpose import EmailCodePurpose
from email_code.schema import (
    CODE_PENDING,
    CODE_USED,
    CODE_VOID,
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

# How many redeems a code is compared against before it is void.
comptime MAX_REDEEM_ATTEMPTS: Int64 = 5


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
    module header). Owns the database and the hash key by value."""

    var _db: Self.DB
    var _key: CodeHashKey

    def __init__(out self, var db: Self.DB, var key: CodeHashKey):
        self._db = db^
        self._key = key^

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
        returned, never stored. Earlier pending codes of the same email and
        purpose become void. Raises ERR_EMPTY_EMAIL for an email that is
        empty after normalization, and ERR_NO_FREE_CODE when each of
        CODE_DRAW_ATTEMPTS codes drawn is held by an earlier code; a failed
        draw raises the entropy's error. In each case nothing changes."""
        var norm = _normalized(email)
        self._db.begin[RT](reactor)
        var issued = Optional[String]()
        try:
            self._void_pending[RT](reactor, norm, purpose)
            for _ in range(CODE_DRAW_ATTEMPTS):
                var code = generate_email_code(entropy)
                var code_hash = email_code_hash(self._key, norm, purpose, code)
                var row = List[DbValue]()
                row.append(_text(code_hash))
                row.append(_text(norm))
                row.append(_i64(Int64(purpose.ordinal())))
                row.append(_i64(CODE_PENDING))
                row.append(_i64(Int64(0)))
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
                    issued = Optional[String](code^)
                    break
        except e:
            self._db.rollback[RT](reactor)
            raise e^
        if not issued:
            self._db.rollback[RT](reactor)
            raise Error(String(ERR_NO_FREE_CODE))
        self._db.commit[RT](reactor)
        return issued.take()

    def _void_pending[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], norm: String, purpose: EmailCodePurpose) raises:
        """Issue step 1: every pending code of the email and purpose becomes
        CODE_VOID."""
        var `guard` = List[Pred]()
        `guard`.append(Pred.eq(String("email"), _text(norm)))
        `guard`.append(Pred.eq(String("purpose"), _i64(Int64(purpose.ordinal()))))
        `guard`.append(Pred.eq(String("status"), _i64(CODE_PENDING)))
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("status"), _i64(CODE_VOID)))
        _ = self._db.conditional_update[RT](
            reactor,
            String(EMAIL_CODES),
            Filter.all_of(`guard`^),
            updates^,
            False,
            Optional[String](),
            List[String](),
        )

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
        """Use the code: True when it is the live code issued for this email
        and purpose (pending, not out of attempts, `now_us` before its
        `expires_at`), and is now used; False otherwise. Every redeem that
        finds a live code for the email and purpose counts one attempt
        against it, right code or wrong."""
        var norm = normalize_email(email)
        # Not expired: expires_at > now, written as expires_at >= now + 1.
        var live = List[Pred]()
        live.append(Pred.eq(String("email"), _text(norm)))
        live.append(Pred.eq(String("purpose"), _i64(Int64(purpose.ordinal()))))
        live.append(Pred.eq(String("status"), _i64(CODE_PENDING)))
        live.append(Pred.lt(String("attempts"), _i64(MAX_REDEEM_ATTEMPTS)))
        live.append(Pred.gte(String("expires_at"), _i64(now_us + 1)))
        var cols = List[String]()
        cols.append(String("code_hash"))
        cols.append(String("attempts"))
        var rows = self._db.query_rows[RT](
            reactor, String(EMAIL_CODES), cols^, Filter.all_of(live^), List[Order](), Optional[UInt32]()
        )
        var presented = email_code_hash(self._key, norm, purpose, code)
        var compared = False
        for i in range(rows.__len__()):
            ref r = rows.row(i)
            var row_hash = r.get_text(0)
            var seen = r.get_int8(1)
            var claim = List[Pred]()
            claim.append(Pred.eq(String("code_hash"), _text(row_hash)))
            claim.append(Pred.eq(String("status"), _i64(CODE_PENDING)))
            claim.append(Pred.eq(String("attempts"), _i64(seen)))
            var bump = List[DbColVal]()
            bump.append(DbColVal.bind(String("attempts"), _i64(seen + 1)))
            var claimed = self._db.conditional_update[RT](
                reactor,
                String(EMAIL_CODES),
                Filter.all_of(claim^),
                bump^,
                False,
                Optional[String](),
                List[String](),
            )
            compared = compared or (claimed == 1 and row_hash == presented)
        if not compared:
            return False
        var `guard` = List[Pred]()
        `guard`.append(Pred.eq(String("code_hash"), _text(presented)))
        `guard`.append(Pred.eq(String("status"), _i64(CODE_PENDING)))
        `guard`.append(Pred.gte(String("expires_at"), _i64(now_us + 1)))
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("status"), _i64(CODE_USED)))
        var n = self._db.conditional_update[RT](
            reactor,
            String(EMAIL_CODES),
            Filter.all_of(`guard`^),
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
