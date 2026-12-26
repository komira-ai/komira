# =============================================================================
# test_principals_sqlite.mojo -- machine principals: a user row's kind and a
#   machine principal's placeholder email, on an in-memory db_sqlite database.
# =============================================================================
#
# Ids are fixed UUIDs and times fixed integers: nothing reads a clock.
#
#   test_principal_email_shape
#       an agent's and a service's email is `svc.<slug>@<org>.system.invalid`
#       with the organization's hyphenated id; a person's kind and an unknown
#       kind are refused with ERR_PRINCIPAL_KIND and the kind; an empty slug,
#       an upper-case letter, a dot, an `@`, a space, the bytes just past `z`
#       and `9` (`{`, `~`, `:`), one just past `-` (`/`) and a non-ASCII
#       letter are each refused with ERR_PRINCIPAL_SLUG, while `a`, `z`, `0`,
#       `9` and `-` alone are accepted
#   test_principal_reads_back_with_its_kind
#       a service and an agent read back by id and by email with their kind,
#       not human; a user `create_user` made is human
#   test_principal_refusals_write_nothing
#       a second principal with the same slug in the same organization is
#       ERR_EMAIL_TAKEN, the same slug in another organization is another
#       principal, a bad kind or slug writes nothing, and an id that exists is
#       ERR_USER_EXISTS with the stored user unchanged
#   test_unknown_stored_kind_is_an_error
#       a user row with a kind this package does not know raises
#       ERR_UNKNOWN_PRINCIPAL_KIND and the kind on read
#   test_users_from_the_earlier_chain_read_as_people
#       a database migrated by the chain before the kind column, with a user
#       in it, takes only the new step; that user reads back as a person, and
#       a principal can be created next to it
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue, Migration, MigrationRunner, Uuid, from_hyphenated
from db.blocking import db_blocking_execute
from db_sqlite import SqliteDatabase

from directory import (
    DIRECTORY_MIGRATION_LEDGER,
    DirectoryStore,
    ERR_EMAIL_TAKEN,
    ERR_PRINCIPAL_KIND,
    ERR_PRINCIPAL_SLUG,
    ERR_UNKNOWN_PRINCIPAL_KIND,
    ERR_USER_EXISTS,
    PRINCIPAL_AGENT,
    PRINCIPAL_EMAIL_DOMAIN,
    PRINCIPAL_HUMAN,
    PRINCIPAL_SERVICE,
    directory_migrations,
    migrate,
    principal_email,
)

comptime Rt = BlockingRuntime[NoopSink]
comptime Store = DirectoryStore[SqliteDatabase]
comptime OK = "ok"
comptime T0: Int64 = 1790000000000000
comptime T1: Int64 = 1790000000500000
# The steps of the chain before the kind column.
comptime EARLIER_STEPS: Int = 5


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


def _email_refusal(kind: Int, slug: String) raises -> String:
    try:
        _ = principal_email(kind, slug, _id(20))
    except e:
        return String(e)
    return String(OK)


def _principal_refusal(
    mut store: Store, mut reactor: Reactor[Rt.Sink], id: Int, kind: Int, slug: String, org: Int
) raises -> String:
    try:
        _ = store.create_principal[Rt](reactor, _id(id), kind, slug, _id(org), "Robot", T1)
    except e:
        return String(e)
    return String(OK)


def test_principal_email_shape() raises:
    var org = _id(20).to_hyphenated()
    assert_equal(principal_email(PRINCIPAL_SERVICE, "deploy", _id(20)), "svc.deploy@" + org + ".system.invalid")
    assert_equal(principal_email(PRINCIPAL_AGENT, "ci-2", _id(20)), "svc.ci-2@" + org + String(PRINCIPAL_EMAIL_DOMAIN))
    assert_equal(_email_refusal(PRINCIPAL_HUMAN, "deploy"), String(ERR_PRINCIPAL_KIND) + "0", "a person is not one")
    assert_equal(_email_refusal(7, "deploy"), String(ERR_PRINCIPAL_KIND) + "7", "an unknown kind")
    var bad = List[String]()
    bad.append(String(""))
    bad.append(String("Deploy"))
    bad.append(String("de.ploy"))
    bad.append(String("de@ploy"))
    bad.append(String("de ploy"))
    bad.append(String("dep{loy"))
    bad.append(String("dep~loy"))
    bad.append(String("dépl"))
    bad.append(String("dep/loy"))
    bad.append(String("dep:loy"))
    for i in range(len(bad)):
        assert_equal(_email_refusal(PRINCIPAL_SERVICE, bad[i]), String(ERR_PRINCIPAL_SLUG), "slug '" + bad[i] + "'")
    var edges = List[String]()
    edges.append(String("a"))
    edges.append(String("z"))
    edges.append(String("0"))
    edges.append(String("9"))
    edges.append(String("-"))
    for i in range(len(edges)):
        assert_equal(
            principal_email(PRINCIPAL_AGENT, edges[i], _id(20)),
            "svc." + edges[i] + "@" + org + ".system.invalid",
            "the edge of the slug alphabet: " + edges[i],
        )


def test_principal_reads_back_with_its_kind() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var made = store.create_principal[Rt](reactor, _id(40), PRINCIPAL_SERVICE, "deploy", _id(20), "Deploy", T0)
    assert_equal(made.kind, PRINCIPAL_SERVICE)
    assert_false(made.is_human())
    var by_id = store.get_user[Rt](reactor, _id(40)).value().copy()
    assert_equal(by_id.kind, PRINCIPAL_SERVICE)
    assert_equal(by_id.email, principal_email(PRINCIPAL_SERVICE, "deploy", _id(20)))
    assert_equal(by_id.display_name, "Deploy")
    assert_equal(by_id.created_at, T0)
    assert_equal(by_id.version, Int64(1))
    var by_email = store.get_user_by_email[Rt](reactor, made.email).value().copy()
    assert_true(by_email.id == _id(40))
    assert_equal(by_email.kind, PRINCIPAL_SERVICE)
    _ = store.create_principal[Rt](reactor, _id(41), PRINCIPAL_AGENT, "triage", _id(20), "Triage", T0)
    assert_equal(store.get_user[Rt](reactor, _id(41)).value().kind, PRINCIPAL_AGENT)
    var person = store.create_user[Rt](reactor, _id(10), "ann@example.com", "Ann", T0)
    assert_true(person.is_human())
    assert_equal(store.get_user[Rt](reactor, _id(10)).value().kind, PRINCIPAL_HUMAN, "create_user makes a person")


def test_principal_refusals_write_nothing() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = store.create_principal[Rt](reactor, _id(40), PRINCIPAL_SERVICE, "deploy", _id(20), "Deploy", T0)
    assert_equal(
        _principal_refusal(store, reactor, 41, PRINCIPAL_AGENT, "deploy", 20),
        String(ERR_EMAIL_TAKEN),
        "one slug per organization",
    )
    assert_false(store.get_user[Rt](reactor, _id(41)).__bool__(), "the refused principal is not written")
    assert_equal(_principal_refusal(store, reactor, 42, PRINCIPAL_SERVICE, "deploy", 21), OK, "another organization")
    assert_equal(
        _principal_refusal(store, reactor, 43, PRINCIPAL_HUMAN, "people", 20), String(ERR_PRINCIPAL_KIND) + "0"
    )
    assert_equal(_principal_refusal(store, reactor, 44, PRINCIPAL_SERVICE, "", 20), String(ERR_PRINCIPAL_SLUG))
    assert_false(store.get_user[Rt](reactor, _id(43)).__bool__())
    assert_false(store.get_user[Rt](reactor, _id(44)).__bool__())
    assert_equal(
        _principal_refusal(store, reactor, 40, PRINCIPAL_AGENT, "other", 20),
        String(ERR_USER_EXISTS),
        "an id that exists",
    )
    var kept = store.get_user[Rt](reactor, _id(40)).value().copy()
    assert_equal(kept.kind, PRINCIPAL_SERVICE, "the stored principal is unchanged")
    assert_equal(kept.display_name, "Deploy")


def test_unknown_stored_kind_is_an_error() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = store.create_user[Rt](reactor, _id(10), "ann@example.com", "Ann", T0)
    _ = db_blocking_execute(store.database(), String("UPDATE user_account SET kind = 7"), List[DbValue]())
    var refusal = String(OK)
    try:
        _ = store.get_user[Rt](reactor, _id(10))
    except e:
        refusal = String(e)
    assert_equal(refusal, String(ERR_UNKNOWN_PRINCIPAL_KIND) + "7", "never coerced to a kind")


def test_users_from_the_earlier_chain_read_as_people() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var steps = directory_migrations()
    var earlier = List[Migration]()
    for i in range(EARLIER_STEPS):
        earlier.append(steps[i].copy())
    var runner = MigrationRunner[SqliteDatabase](
        SqliteDatabase(String(":memory:")), String(DIRECTORY_MIGRATION_LEDGER)
    )
    assert_equal(runner.run[Rt](reactor, earlier), EARLIER_STEPS)
    var params = List[DbValue]()
    params.append(DbValue.uuid(_id(10).bytes()))
    _ = db_blocking_execute(
        runner.db(),
        String(
            "INSERT INTO user_account (id, email, display_name, created_at, updated_at, version)"
            " VALUES (?1, 'ann@example.com', 'Ann', 0, 0, 1)"
        ),
        params^,
    )
    assert_equal(runner.run[Rt](reactor, steps), len(steps) - EARLIER_STEPS, "only the new step applies")
    assert_equal(runner.run[Rt](reactor, steps), 0, "a second run applies nothing")
    var store = Store(runner^.into_db())
    var ann = store.get_user[Rt](reactor, _id(10)).value().copy()
    assert_equal(ann.kind, PRINCIPAL_HUMAN, "a user written before the column is a person")
    assert_equal(ann.email, "ann@example.com")
    _ = store.create_principal[Rt](reactor, _id(40), PRINCIPAL_SERVICE, "deploy", _id(20), "Deploy", T0)
    assert_equal(store.get_user[Rt](reactor, _id(40)).value().kind, PRINCIPAL_SERVICE)


def main() raises:
    test_principal_email_shape()
    test_principal_reads_back_with_its_kind()
    test_principal_refusals_write_nothing()
    test_unknown_stored_kind_is_an_error()
    test_users_from_the_earlier_chain_read_as_people()
    print("PASS directory test_principals_sqlite")
