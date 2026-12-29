# =============================================================================
# test_store_sqlite.mojo -- EmailCodeStore on an in-memory db_sqlite database.
# =============================================================================
#
# Each test gets a new in-memory database with the migration chain applied.
# Times are fixed integers and a scripted entropy hands out the code's bytes,
# so every code is known in advance: nothing reads a clock or the system
# CSPRNG. The tests read the tables back directly to see what was stored.
#
#   test_migration_chain_applies_once
#       the chain applies every step on an empty database, a second run
#       applies none, the tables it creates are exactly email_code_tables(),
#       and a second `migrate` keeps the rows
#   test_issue_stores_only_the_hash
#       an issued code is the scripted digits, leading zero kept; its row holds
#       the pinned keyed hash, the normalized email, the purpose,
#       CODE_PENDING, no attempts, and expires_at 10 minutes after
#       created_at; no column holds the code
#   test_used_once
#       the first redeem wins and marks the row CODE_USED; a second redeem of
#       the same code answers False
#   test_ten_minute_expiry
#       a code redeems one microsecond before expires_at; at expires_at and
#       after it answers False and the row stays CODE_PENDING
#   test_verify_code_refused_for_sign_in
#       a verify code presented for sign-in answers False and is not used, so
#       it still verifies, and the redeem alone does not mark the email; a
#       sign-in code is refused for verify the same way
#   test_code_bound_to_its_email
#       another email answers False and uses nothing; the same email in
#       another case or with surrounding whitespace redeems
#   test_wrong_or_unknown_code_refused
#       a wrong code, an empty code and an empty or all-whitespace email
#       answer False and leave the right code usable; a redeem with nothing
#       issued answers False
#   test_new_code_voids_the_earlier_one
#       a new code voids the pending code of the same email and purpose,
#       which is then refused, and leaves other purposes and emails alone
#   test_attempt_limit
#       every redeem of a live code counts one attempt: the right code
#       redeems on the fifth; after five wrong ones it is refused, attempts
#       stop at five, and other purposes and emails are not counted; with
#       two pending codes, one out of attempts is refused while its sibling's
#       attempt is claimed; an expired code takes no attempts
#   test_hash_key_binds_the_table
#       the same table under another hash key redeems nothing; the issuing
#       key redeems the code
#   test_same_digits_under_another_purpose_or_email
#       the same digits for another purpose or another email are stored as
#       their own rows without drawing again
#   test_held_hash_draws_again
#       digits whose hash an earlier code holds, void or used, are drawn
#       again: the next digits are issued
#   test_no_free_code_after_every_draw
#       when every one of CODE_DRAW_ATTEMPTS draws is held, issue raises
#       ERR_NO_FREE_CODE, writes nothing and leaves the earlier code pending
#   test_empty_email_refused
#       an empty or all-whitespace email is refused with ERR_EMPTY_EMAIL by
#       issue and by mark_verified, before any draw, and nothing is written
#   test_failed_draw_writes_nothing
#       an entropy that fails raises its own error and no row is written; a
#       failed second issue leaves the first code live
#   test_marker_idempotent
#       an email is unverified until marked; a mark under any case verifies
#       it; a second mark is not an error, keeps one row and moves
#       verified_at; another email stays unverified
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue, MigrationRunner
from db_sqlite import SqliteDatabase
from login_tokens import TokenEntropy

from email_code import (
    CODE_DRAW_ATTEMPTS,
    CODE_PENDING,
    CODE_USED,
    CODE_VOID,
    CodeHashKey,
    EMAIL_CODE_LIFETIME_US,
    EMAIL_CODE_MIGRATION_LEDGER,
    ERR_EMPTY_EMAIL,
    ERR_NO_FREE_CODE,
    EmailCodePurpose,
    EmailCodeStore,
    MAX_REDEEM_ATTEMPTS,
    email_code_migrations,
    email_code_tables,
    migrate,
)

comptime Rt = BlockingRuntime[NoopSink]
comptime Store = EmailCodeStore[SqliteDatabase]
comptime OK = "ok"
comptime T0: Int64 = 1790000000000000
comptime T1: Int64 = 1790000000500000
# HMAC-SHA-256 under the key 0x00..0x1f of "ann@example.com|0|042317".
comptime ANN_VERIFY_042317 = "f6f578a23104ae141c78e55d476f2be0145ac14c34dda1f99a73f78b845b264d"
comptime SCRIPT_EXHAUSTED = "test entropy: script exhausted"


struct Scripted(TokenEntropy):
    """Hands out `bytes` in order; raises once they run out."""

    var bytes: List[UInt8]
    var next: Int

    def __init__(out self, var bytes: List[UInt8]):
        self.bytes = bytes^
        self.next = 0

    def draw(mut self, count: Int) raises -> List[UInt8]:
        var out = List[UInt8]()
        for _ in range(count):
            if self.next >= len(self.bytes):
                raise Error(String(SCRIPT_EXHAUSTED))
            out.append(self.bytes[self.next])
            self.next += 1
        return out^


def _digits(code: StaticString) -> List[UInt8]:
    """The bytes that draw `code`: each digit's own value, below 250."""
    var out = List[UInt8]()
    for b in code.as_bytes():
        out.append(b - UInt8(48))
    return out^


def _script(*codes: StaticString) -> Scripted:
    """An entropy that draws `codes` in order."""
    var bytes = List[UInt8]()
    for c in codes:
        bytes.extend(_digits(c))
    return Scripted(bytes^)


def _rt() raises -> Rt:
    return Rt.new(NoopSink(_placeholder=UInt8(0)))


def _key_of(first: Int) raises -> CodeHashKey:
    """A 32-byte key holding first, first + 1, ..., first + 31."""
    var bytes = List[UInt8]()
    for i in range(32):
        bytes.append(UInt8(first + i))
    return CodeHashKey(bytes^)


def _key() raises -> CodeHashKey:
    return _key_of(0)


def _store() raises -> Store:
    var rt = _rt()
    ref reactor = rt.reactor()
    return Store(migrate[Rt, SqliteDatabase](SqliteDatabase(String(":memory:")), reactor), _key())


def _verify() -> EmailCodePurpose:
    return EmailCodePurpose.verify()


def _sign_in() -> EmailCodePurpose:
    return EmailCodePurpose.sign_in()


def _issue(
    mut store: Store, mut reactor: Reactor[Rt.Sink], code: StaticString, email: String, purpose: EmailCodePurpose
) raises -> String:
    """Issue at T0 with an entropy that draws `code`."""
    var e = _script(code)
    return store.issue[Rt](reactor, e, email, purpose, T0)


def _codes(mut store: Store, mut reactor: Reactor[Rt.Sink]) raises -> String:
    """Every email_code row, one per line, by hash:
    `hash email purpose status attempts expires_at created_at`."""
    var rows = store.database().query[Rt](
        reactor,
        String(
            "SELECT code_hash, email, purpose, status, attempts, expires_at, created_at FROM email_code"
            " ORDER BY code_hash"
        ),
        List[DbValue](),
    )
    var out = String()
    for i in range(rows.__len__()):
        ref r = rows.row(i)
        out += r.get_text(0) + " " + r.get_text(1)
        for c in range(2, 7):
            out += " " + String(r.get_int8(c))
        out += "\n"
    return out^


def _status_of_only_row(mut store: Store, mut reactor: Reactor[Rt.Sink]) raises -> Int64:
    var rows = store.database().query[Rt](reactor, String("SELECT status FROM email_code"), List[DbValue]())
    assert_equal(rows.__len__(), 1, "one code row")
    return rows.row(0).get_int8(0)


def _count(mut store: Store, mut reactor: Reactor[Rt.Sink], table: StaticString) raises -> Int:
    var rows = store.database().query[Rt](
        reactor, String("SELECT COUNT(*) FROM ") + String(table), List[DbValue]()
    )
    return Int(rows.row(0).get_int8(0))


def test_migration_chain_applies_once() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var runner = MigrationRunner[SqliteDatabase](
        SqliteDatabase(String(":memory:")), String(EMAIL_CODE_MIGRATION_LEDGER)
    )
    var steps = email_code_migrations()
    assert_equal(runner.run[Rt](reactor, steps), len(steps), "every step applies on an empty database")
    assert_equal(runner.run[Rt](reactor, steps), 0, "a second run applies nothing")
    assert_equal(runner.current_version[Rt](reactor), len(steps))
    var rows = runner.db().query[Rt](
        reactor,
        String(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'"
            " AND name != '_komira_email_code_migrations' ORDER BY name"
        ),
        List[DbValue](),
    )
    var created = String()
    for i in range(rows.__len__()):
        created += rows.row(i).get_text(0) + "\n"
    var declared = email_code_tables()
    var listed = String()
    for i in range(len(declared)):
        listed += declared[i] + "\n"
    assert_equal(created, listed, "the chain creates exactly email_code_tables()")
    # A migrated database takes a second `migrate` without error and keeps
    # its rows.
    var store = Store(migrate[Rt, SqliteDatabase](runner^.into_db(), reactor), _key())
    _ = _issue(store, reactor, "123456", "ann@example.com", _verify())
    store.mark_verified[Rt](reactor, "ann@example.com", T0)
    var again = Store(migrate[Rt, SqliteDatabase](store^.into_database(), reactor), _key())
    assert_equal(_count(again, reactor, "email_code"), 1, "a re-run keeps the codes")
    assert_true(again.is_verified[Rt](reactor, "ann@example.com"), "a re-run keeps the markers")


def test_issue_stores_only_the_hash() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var code = _issue(store, reactor, "042317", "  Ann@Example.COM\n", _verify())
    assert_equal(code, "042317", "the code is the drawn digits, leading zero kept")
    assert_equal(EMAIL_CODE_LIFETIME_US, Int64(600_000_000), "a code lasts 10 minutes")
    assert_equal(
        _codes(store, reactor),
        String(ANN_VERIFY_042317)
        + " ann@example.com 0 "
        + String(CODE_PENDING)
        + " 0 "
        + String(T0 + 600_000_000)
        + " "
        + String(T0)
        + "\n",
        "one row: the keyed hash, the normalized email, verify, pending, no attempts, expiry 10 minutes on",
    )
    assert_false("042317" in _codes(store, reactor), "no column holds the plaintext code")


def test_used_once() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var code = _issue(store, reactor, "654321", "me@example.com", _sign_in())
    assert_true(store.redeem[Rt](reactor, "me@example.com", _sign_in(), code, T1), "the first redeem wins")
    assert_equal(_status_of_only_row(store, reactor), CODE_USED)
    assert_false(store.redeem[Rt](reactor, "me@example.com", _sign_in(), code, T1), "a second redeem is refused")
    assert_equal(_status_of_only_row(store, reactor), CODE_USED)


def test_ten_minute_expiry() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var expires_at = T0 + EMAIL_CODE_LIFETIME_US
    var code = _issue(store, reactor, "111111", "x@example.com", _sign_in())
    assert_false(store.redeem[Rt](reactor, "x@example.com", _sign_in(), code, expires_at), "refused at expires_at")
    assert_false(
        store.redeem[Rt](reactor, "x@example.com", _sign_in(), code, expires_at + 1), "refused after expires_at"
    )
    assert_equal(_status_of_only_row(store, reactor), CODE_PENDING, "an expired redeem writes nothing")

    var fresh = _store()
    var late = _issue(fresh, reactor, "222222", "x@example.com", _sign_in())
    assert_true(
        fresh.redeem[Rt](reactor, "x@example.com", _sign_in(), late, expires_at - 1),
        "redeems one microsecond before expires_at",
    )


def test_verify_code_refused_for_sign_in() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var verify = _issue(store, reactor, "333333", "user@example.com", _verify())
    assert_false(
        store.redeem[Rt](reactor, "user@example.com", _sign_in(), verify, T1), "a verify code never signs in"
    )
    assert_equal(_status_of_only_row(store, reactor), CODE_PENDING, "the refused redeem did not use it")
    assert_true(store.redeem[Rt](reactor, "user@example.com", _verify(), verify, T1), "it still verifies")
    assert_false(store.is_verified[Rt](reactor, "user@example.com"), "a redeem alone does not mark the email")
    store.mark_verified[Rt](reactor, "user@example.com", T1)
    assert_true(store.is_verified[Rt](reactor, "user@example.com"))

    var other = _store()
    var sign_in = _issue(other, reactor, "444444", "user@example.com", _sign_in())
    assert_false(
        other.redeem[Rt](reactor, "user@example.com", _verify(), sign_in, T1), "a sign-in code never verifies"
    )
    assert_true(other.redeem[Rt](reactor, "user@example.com", _sign_in(), sign_in, T1))


def test_code_bound_to_its_email() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var code = _issue(store, reactor, "555555", "alice@example.com", _verify())
    assert_false(store.redeem[Rt](reactor, "bob@example.com", _verify(), code, T1), "another email is refused")
    assert_equal(_status_of_only_row(store, reactor), CODE_PENDING)
    assert_true(
        store.redeem[Rt](reactor, " Alice@EXAMPLE.com\t", _verify(), code, T1),
        "the same email in another case and with whitespace redeems",
    )


def test_wrong_or_unknown_code_refused() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    assert_false(store.redeem[Rt](reactor, "a@example.com", _verify(), "123456", T1), "nothing issued")
    var code = _issue(store, reactor, "123456", "a@example.com", _verify())
    assert_false(store.redeem[Rt](reactor, "a@example.com", _verify(), "123457", T1), "a wrong code")
    assert_false(store.redeem[Rt](reactor, "a@example.com", _verify(), "", T1), "an empty code")
    assert_false(store.redeem[Rt](reactor, "", _verify(), code, T1), "an empty email")
    assert_false(store.redeem[Rt](reactor, " \t ", _verify(), code, T1), "an all-whitespace email")
    assert_equal(_status_of_only_row(store, reactor), CODE_PENDING)
    assert_true(store.redeem[Rt](reactor, "a@example.com", _verify(), code, T1), "the right code still redeems")


def _statuses(mut store: Store, mut reactor: Reactor[Rt.Sink]) raises -> String:
    """`email purpose status attempts` of every code, in insertion order."""
    var rows = store.database().query[Rt](
        reactor,
        String("SELECT email, purpose, status, attempts FROM email_code ORDER BY created_at, rowid"),
        List[DbValue](),
    )
    var out = String()
    for i in range(rows.__len__()):
        ref r = rows.row(i)
        out += r.get_text(0)
        for c in range(1, 4):
            out += " " + String(r.get_int8(c))
        out += "\n"
    return out^


def _times(a: Int64, b: Int64) -> List[DbValue]:
    var out = List[DbValue]()
    out.append(DbValue.int8(a))
    out.append(DbValue.int8(b))
    return out^


def test_new_code_voids_the_earlier_one() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var first = _issue(store, reactor, "100000", "a@example.com", _sign_in())
    var verify = _issue(store, reactor, "300000", "a@example.com", _verify())
    var other = _issue(store, reactor, "400000", "b@example.com", _sign_in())
    var second = _issue(store, reactor, "200000", "A@example.com", _sign_in())
    assert_equal(
        _statuses(store, reactor),
        String("a@example.com 1 ")
        + String(CODE_VOID)
        + " 0\na@example.com 0 0 0\nb@example.com 1 0 0\na@example.com 1 0 0\n",
        "only the earlier code of the same email and purpose is void",
    )
    assert_false(store.redeem[Rt](reactor, "a@example.com", _sign_in(), first, T1), "the earlier code is void")
    assert_true(store.redeem[Rt](reactor, "a@example.com", _sign_in(), second, T1), "the newest code redeems")
    assert_true(store.redeem[Rt](reactor, "a@example.com", _verify(), verify, T1), "another purpose is untouched")
    assert_true(store.redeem[Rt](reactor, "b@example.com", _sign_in(), other, T1), "another email is untouched")


def test_attempt_limit() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    assert_equal(MAX_REDEEM_ATTEMPTS, Int64(5))
    # Four wrong guesses, then the right code on the fifth attempt.
    var code = _issue(store, reactor, "123456", "a@example.com", _verify())
    for i in range(4):
        assert_false(store.redeem[Rt](reactor, "a@example.com", _verify(), "00000" + String(i), T1))
    assert_true(store.redeem[Rt](reactor, "a@example.com", _verify(), code, T1), "the fifth attempt is still compared")

    # Five wrong guesses void the code: the right one is refused after them,
    # and refused redeems stop counting at the limit.
    var other = _store()
    var live = _issue(other, reactor, "654321", "a@example.com", _verify())
    var bystander = _issue(other, reactor, "222222", "a@example.com", _sign_in())
    var stranger = _issue(other, reactor, "333333", "b@example.com", _verify())
    for i in range(5):
        assert_false(other.redeem[Rt](reactor, "a@example.com", _verify(), "00000" + String(i), T1))
    assert_false(other.redeem[Rt](reactor, "a@example.com", _verify(), live, T1), "void after five attempts")
    assert_false(other.redeem[Rt](reactor, "A@example.com", _verify(), live, T1))
    assert_equal(
        _statuses(other, reactor),
        String("a@example.com 0 0 5\na@example.com 1 0 0\nb@example.com 0 0 0\n"),
        "attempts stop at the limit and count only against the guessed email and purpose",
    )
    assert_true(other.redeem[Rt](reactor, "a@example.com", _sign_in(), bystander, T1), "another purpose is unharmed")
    assert_true(other.redeem[Rt](reactor, "b@example.com", _verify(), stranger, T1), "another email is unharmed")

    # Two pending codes (as two issues at the same moment can leave): a code
    # out of attempts is refused even when a sibling's attempt is claimed.
    var twin = _store()
    var spent = _issue(twin, reactor, "818181", "d@example.com", _verify())
    _ = twin.database().execute[Rt](
        reactor,
        String(
            "INSERT INTO email_code (code_hash, email, purpose, status, attempts, expires_at, created_at)"
            " VALUES ('sibling', 'd@example.com', 0, 0, 3, ?1, ?2)"
        ),
        _times(T0 + EMAIL_CODE_LIFETIME_US, T0),
    )
    _ = twin.database().execute[Rt](
        reactor, String("UPDATE email_code SET attempts = 5 WHERE code_hash != 'sibling'"), List[DbValue]()
    )
    assert_false(twin.redeem[Rt](reactor, "d@example.com", _verify(), spent, T1), "its own count is checked")
    assert_equal(_statuses(twin, reactor), String("d@example.com 0 0 5\nd@example.com 0 0 4\n"))

    # An expired code takes no attempts.
    var late = _store()
    _ = _issue(late, reactor, "777777", "c@example.com", _verify())
    assert_false(late.redeem[Rt](reactor, "c@example.com", _verify(), "000000", T0 + EMAIL_CODE_LIFETIME_US))
    assert_equal(_statuses(late, reactor), String("c@example.com 0 0 0\n"))


def test_hash_key_binds_the_table() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var code = _issue(store, reactor, "042317", "ann@example.com", _verify())
    # The same table under another key matches no stored code.
    var rekeyed = Store(store^.into_database(), _key_of(100))
    assert_false(rekeyed.redeem[Rt](reactor, "ann@example.com", _verify(), code, T1), "another key finds nothing")
    var back = Store(rekeyed^.into_database(), _key())
    assert_true(back.redeem[Rt](reactor, "ann@example.com", _verify(), code, T1), "the issuing key redeems it")


def test_same_digits_under_another_purpose_or_email() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    # Each entropy holds exactly one code, so a second draw would raise.
    assert_equal(_issue(store, reactor, "777777", "a@example.com", _verify()), "777777")
    assert_equal(_issue(store, reactor, "777777", "a@example.com", _sign_in()), "777777")
    assert_equal(_issue(store, reactor, "777777", "b@example.com", _verify()), "777777")
    assert_equal(_count(store, reactor, "email_code"), 3)
    assert_true(store.redeem[Rt](reactor, "a@example.com", _sign_in(), "777777", T1))
    assert_true(store.redeem[Rt](reactor, "b@example.com", _verify(), "777777", T1))
    assert_true(store.redeem[Rt](reactor, "a@example.com", _verify(), "777777", T1))


def test_held_hash_draws_again() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var first = _issue(store, reactor, "042317", "ann@example.com", _verify())
    var e = _script("042317", "900001")
    var second = store.issue[Rt](reactor, e, "Ann@example.com", _verify(), T1)
    assert_equal(second, "900001", "the digits a void code holds are drawn again")
    assert_equal(e.next, 12, "two codes drawn")
    assert_equal(_count(store, reactor, "email_code"), 2)
    assert_false(store.redeem[Rt](reactor, "ann@example.com", _verify(), first, T1), "the earlier code is void")
    assert_true(store.redeem[Rt](reactor, "ann@example.com", _verify(), second, T1))

    # A used code still holds its hash.
    var u = _script("900001", "900002")
    assert_equal(store.issue[Rt](reactor, u, "ann@example.com", _verify(), T1), "900002")
    assert_equal(u.next, 12)
    assert_false(store.redeem[Rt](reactor, "ann@example.com", _verify(), second, T1), "the used code stays used")


def test_no_free_code_after_every_draw() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = _issue(store, reactor, "424242", "ann@example.com", _verify())
    var bytes = List[UInt8]()
    for _ in range(CODE_DRAW_ATTEMPTS):
        bytes.extend(_digits("424242"))
    var e = Scripted(bytes^)
    var got = String(OK)
    try:
        _ = store.issue[Rt](reactor, e, "ann@example.com", _verify(), T1)
    except err:
        got = String(err)
    assert_equal(got, String(ERR_NO_FREE_CODE))
    assert_equal(e.next, 6 * CODE_DRAW_ATTEMPTS, "it drew CODE_DRAW_ATTEMPTS codes")
    assert_equal(_count(store, reactor, "email_code"), 1, "nothing new was written")
    assert_equal(_status_of_only_row(store, reactor), CODE_PENDING, "the earlier code was not voided")


def test_empty_email_refused() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    for email in [String(""), String(" \t\r\n ")]:
        var e = _script("123456")
        var got = String(OK)
        try:
            _ = store.issue[Rt](reactor, e, email, _verify(), T0)
        except err:
            got = String(err)
        assert_equal(got, String(ERR_EMPTY_EMAIL))
        assert_equal(e.next, 0, "refused before any draw")
        var marked = String(OK)
        try:
            store.mark_verified[Rt](reactor, email, T0)
        except err:
            marked = String(err)
        assert_equal(marked, String(ERR_EMPTY_EMAIL))
        assert_false(store.is_verified[Rt](reactor, email))
    assert_equal(_count(store, reactor, "email_code"), 0)
    assert_equal(_count(store, reactor, "email_verified"), 0)


def test_failed_draw_writes_nothing() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Scripted(_digits("123"))
    var got = String(OK)
    try:
        _ = store.issue[Rt](reactor, e, "ann@example.com", _verify(), T0)
    except err:
        got = String(err)
    assert_equal(got, String(SCRIPT_EXHAUSTED))
    assert_equal(_count(store, reactor, "email_code"), 0)

    # A failed draw for a second code leaves the first one live.
    var code = _issue(store, reactor, "123456", "ann@example.com", _verify())
    var short = Scripted(_digits("12"))
    got = String(OK)
    try:
        _ = store.issue[Rt](reactor, short, "ann@example.com", _verify(), T1)
    except err:
        got = String(err)
    assert_equal(got, String(SCRIPT_EXHAUSTED))
    assert_equal(_status_of_only_row(store, reactor), CODE_PENDING, "the rolled-back issue voided nothing")
    assert_true(store.redeem[Rt](reactor, "ann@example.com", _verify(), code, T1))


def _verified_rows(mut store: Store, mut reactor: Reactor[Rt.Sink]) raises -> String:
    var rows = store.database().query[Rt](
        reactor, String("SELECT email, verified_at FROM email_verified ORDER BY email"), List[DbValue]()
    )
    var out = String()
    for i in range(rows.__len__()):
        out += rows.row(i).get_text(0) + " " + String(rows.row(i).get_int8(1)) + "\n"
    return out^


def test_marker_idempotent() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    assert_false(store.is_verified[Rt](reactor, "new@example.com"), "unverified until marked")
    store.mark_verified[Rt](reactor, " New@Example.com", T0)
    assert_true(store.is_verified[Rt](reactor, "new@example.com"), "verified under the normalized email")
    assert_true(store.is_verified[Rt](reactor, "NEW@EXAMPLE.COM"))
    assert_equal(_verified_rows(store, reactor), String("new@example.com ") + String(T0) + "\n")
    store.mark_verified[Rt](reactor, "new@example.com", T1)
    assert_true(store.is_verified[Rt](reactor, "new@example.com"), "a second mark keeps it verified")
    assert_equal(
        _verified_rows(store, reactor), String("new@example.com ") + String(T1) + "\n", "one row, verified_at moved"
    )
    assert_false(store.is_verified[Rt](reactor, "other@example.com"), "another email stays unverified")


def main() raises:
    test_migration_chain_applies_once()
    test_issue_stores_only_the_hash()
    test_used_once()
    test_ten_minute_expiry()
    test_verify_code_refused_for_sign_in()
    test_code_bound_to_its_email()
    test_wrong_or_unknown_code_refused()
    test_new_code_voids_the_earlier_one()
    test_attempt_limit()
    test_hash_key_binds_the_table()
    test_same_digits_under_another_purpose_or_email()
    test_held_hash_draws_again()
    test_no_free_code_after_every_draw()
    test_empty_email_refused()
    test_failed_draw_writes_nothing()
    test_marker_idempotent()
    print("PASS email_code test_store_sqlite")
