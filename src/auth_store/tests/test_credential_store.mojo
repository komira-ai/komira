# =============================================================================
# test_credential_store.mojo -- CredentialStore on an in-memory db_sqlite
#   database.
# =============================================================================
#
# Each test gets a new in-memory database with the migration chain applied.
# Ids are fixed UUIDs and times fixed integers. Every hash and verify runs the
# production PBKDF2 cost, so the tests keep their count of them small.
#
#   test_create_and_sign_in
#       a credential reads back by user and by email; it stores the PBKDF2
#       form at the production iteration count, never the password; the right
#       password signs in as the user and a wrong one answers None
#   test_unknown_email_costs_a_full_verify
#       the hash an unknown email is verified against is PasswordHash.dummy(),
#       at the production iteration count, and a known email's is its own
#       stored hash; an unknown email answers None, also with another user's
#       right password
#   test_user_without_credential_cannot_sign_in
#       a directory user with no credential row, on the same database, answers
#       None and has no credential by id or by email
#   test_malformed_stored_hash_fails_sign_in
#       a stored hash that does not parse, and an empty one, answer None and
#       raise nothing
#   test_email_matched_exactly
#       the right password under the email in another ASCII case, or with a
#       leading space, answers None
#   test_email_unique_and_one_credential_per_user
#       a second credential with a taken email is refused with
#       ERR_CREDENTIAL_EMAIL_TAKEN and not written; a second credential for a
#       user is refused with ERR_CREDENTIAL_EXISTS and the stored one is
#       unchanged; an email differing only in case belongs to another
#       credential
#   test_set_password
#       a change signs in with the new password and not the old, stamps
#       updated_at and keeps the email and created_at; for a user with no
#       credential it answers False and writes nothing
#   test_too_long_password_writes_nothing
#       a password over the password package's byte limit raises and no
#       credential is written
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue, Uuid, from_hyphenated
from db.blocking import db_blocking_execute
from db_sqlite import SqliteDatabase
from directory import DirectoryStore
from directory import migrate as migrate_directory
from password import MAX_PASSWORD_BYTES, PBKDF2_ITERATIONS, PasswordHash

from auth_store import (
    CredentialStore,
    ERR_CREDENTIAL_EMAIL_TAKEN,
    ERR_CREDENTIAL_EXISTS,
    UserCredential,
    migrate,
    sign_in_hash,
)

comptime Rt = BlockingRuntime[NoopSink]
comptime Store = CredentialStore[SqliteDatabase]
comptime OK = "ok"
comptime T0: Int64 = 1790000000000000
comptime T1: Int64 = 1790000000500000
comptime ANN = "ann@example.com"
comptime ANN_PASSWORD = "correct horse battery"


def _rt() raises -> Rt:
    return Rt.new(NoopSink(_placeholder=UInt8(0)))


def _id(n: Int) raises -> Uuid:
    """A fixed UUID whose last group ends in the decimal digits of `n`."""
    var tail = String(n)
    while tail.byte_length() < 12:
        tail = "0" + tail.copy()
    return from_hyphenated("019a0000-0000-7000-8000-" + tail)


def _store() raises -> Store:
    var rt = _rt()
    ref reactor = rt.reactor()
    return Store(migrate[Rt, SqliteDatabase](SqliteDatabase(String(":memory:")), reactor))


def _ann(mut store: Store, mut reactor: Reactor[Rt.Sink]) raises -> UserCredential:
    return store.create_credential[Rt](reactor, _id(1), ANN, ANN_PASSWORD, T0)


def _signed_in(mut store: Store, mut reactor: Reactor[Rt.Sink], email: String, password: String) raises -> String:
    """The user id `authenticate` answers, or `none`."""
    var got = store.authenticate[Rt](reactor, email, password)
    if not got:
        return String("none")
    return got.value().to_hyphenated()


def _scheme_prefix() -> String:
    return "pbkdf2_sha256$" + String(PBKDF2_ITERATIONS) + "$"


def test_create_and_sign_in() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var made = _ann(store, reactor)
    var by_id = store.get[Rt](reactor, _id(1)).value().copy()
    var by_email = store.get_by_email[Rt](reactor, ANN).value().copy()
    assert_true(by_id.user_id == _id(1))
    assert_true(by_email.user_id == _id(1))
    assert_equal(by_id.email, ANN)
    assert_equal(by_id.password_hash, made.password_hash)
    assert_true(by_id.password_hash.startswith(_scheme_prefix()), "the PBKDF2 form at the production count")
    assert_false(ANN_PASSWORD in by_id.password_hash, "the password itself is never stored")
    assert_equal(by_id.created_at, T0)
    assert_equal(by_id.updated_at, T0)
    assert_equal(_signed_in(store, reactor, ANN, ANN_PASSWORD), _id(1).to_hyphenated())
    assert_equal(_signed_in(store, reactor, ANN, "correct horse battery!"), "none", "a wrong password")


def test_unknown_email_costs_a_full_verify() raises:
    var dummy = sign_in_hash(Optional[UserCredential]())
    assert_equal(dummy.as_str(), PasswordHash.dummy().as_str(), "an unknown email is verified against the dummy")
    assert_true(dummy.as_str().startswith(_scheme_prefix()), "at the production iteration count")
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var ann = _ann(store, reactor)
    assert_equal(
        sign_in_hash(Optional[UserCredential](ann.copy())).as_str(),
        ann.password_hash,
        "a known email is verified against its own hash",
    )
    assert_equal(_signed_in(store, reactor, "bob@example.com", ANN_PASSWORD), "none")


def test_user_without_credential_cannot_sign_in() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var db = migrate_directory[Rt, SqliteDatabase](SqliteDatabase(String(":memory:")), reactor)
    var people = DirectoryStore[SqliteDatabase](migrate[Rt, SqliteDatabase](db^, reactor))
    _ = people.create_user[Rt](reactor, _id(7), "svc@example.com", "a service", T0)
    var store = Store(people^.into_database())
    assert_equal(_signed_in(store, reactor, "svc@example.com", ANN_PASSWORD), "none")
    assert_false(store.get[Rt](reactor, _id(7)).__bool__())
    assert_false(store.get_by_email[Rt](reactor, "svc@example.com").__bool__())


def _set_stored_hash(mut store: Store, value: String) raises:
    var params = List[DbValue]()
    params.append(DbValue.text(String(value)))
    _ = db_blocking_execute(store.database(), String("UPDATE user_credential SET password_hash = ?1"), params^)


def test_malformed_stored_hash_fails_sign_in() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = _ann(store, reactor)
    var malformed = List[String]()
    malformed.append(String("pbkdf2_sha256$600000$zz$zz"))
    malformed.append(String(""))
    for i in range(len(malformed)):
        _set_stored_hash(store, malformed[i])
        var got = String(OK)
        try:
            got = _signed_in(store, reactor, ANN, ANN_PASSWORD)
        except e:
            got = String(e)
        assert_equal(got, "none", "malformed stored hash " + String(i))


def test_email_matched_exactly() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = _ann(store, reactor)
    assert_equal(_signed_in(store, reactor, "Ann@Example.com", ANN_PASSWORD), "none", "another case")
    assert_equal(_signed_in(store, reactor, " " + ANN, ANN_PASSWORD), "none", "a leading space")


def test_email_unique_and_one_credential_per_user() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var ann = _ann(store, reactor)
    var got = String(OK)
    try:
        _ = store.create_credential[Rt](reactor, _id(2), ANN, "another long password", T0)
    except e:
        got = String(e)
    assert_equal(got, String(ERR_CREDENTIAL_EMAIL_TAKEN))
    assert_false(store.get[Rt](reactor, _id(2)).__bool__(), "the refused credential is not written")
    got = String(OK)
    try:
        _ = store.create_credential[Rt](reactor, _id(1), "ann.two@example.com", "another long password", T1)
    except e:
        got = String(e)
    assert_equal(got, String(ERR_CREDENTIAL_EXISTS))
    var kept = store.get[Rt](reactor, _id(1)).value().copy()
    assert_equal(kept.email, ANN, "the stored credential is unchanged")
    assert_equal(kept.password_hash, ann.password_hash)
    assert_equal(kept.updated_at, T0)
    assert_false(store.get_by_email[Rt](reactor, "ann.two@example.com").__bool__())
    _ = store.create_credential[Rt](reactor, _id(3), "ANN@example.com", "a third long password", T0)
    assert_true(store.get_by_email[Rt](reactor, "ANN@example.com").value().user_id == _id(3))
    assert_true(store.get_by_email[Rt](reactor, ANN).value().user_id == _id(1))


def test_set_password() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var before = _ann(store, reactor)
    assert_true(store.set_password[Rt](reactor, _id(1), "a brand new passphrase", T1))
    var after = store.get[Rt](reactor, _id(1)).value().copy()
    assert_true(after.password_hash != before.password_hash)
    assert_equal(after.email, ANN)
    assert_equal(after.created_at, T0)
    assert_equal(after.updated_at, T1)
    assert_equal(_signed_in(store, reactor, ANN, "a brand new passphrase"), _id(1).to_hyphenated())
    assert_equal(_signed_in(store, reactor, ANN, ANN_PASSWORD), "none", "the old password no longer signs in")
    assert_false(store.set_password[Rt](reactor, _id(9), "a brand new passphrase", T1))
    assert_false(store.get[Rt](reactor, _id(9)).__bool__(), "nothing written for a user with no credential")


def test_too_long_password_writes_nothing() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var long = String()
    for _ in range(MAX_PASSWORD_BYTES + 1):
        long += "a"
    var refused = False
    try:
        _ = store.create_credential[Rt](reactor, _id(1), ANN, long, T0)
    except:
        refused = True
    assert_true(refused)
    assert_false(store.get[Rt](reactor, _id(1)).__bool__())
    assert_false(store.get_by_email[Rt](reactor, ANN).__bool__())


def main() raises:
    test_create_and_sign_in()
    test_unknown_email_costs_a_full_verify()
    test_user_without_credential_cannot_sign_in()
    test_malformed_stored_hash_fails_sign_in()
    test_email_matched_exactly()
    test_email_unique_and_one_credential_per_user()
    test_set_password()
    test_too_long_password_writes_nothing()
    print("PASS auth_store test_credential_store")
