# =============================================================================
# test_sqlite.mojo -- contacts' store on db_sqlite.
# =============================================================================
#
# Every check gets a new in-memory database (":memory:") with the store's
# tables created by contacts.sqlite_schema(), so no check sees
# another's rows and nothing touches the filesystem. Each write runs in a
# real SQLite transaction (BEGIN IMMEDIATE), so a refused write is rolled
# back.
# =============================================================================

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_sqlite import SqliteDatabase

from contacts import sqlite_schema

from komira_contacts_store_conformance import ContactsTarget, run_contacts_suite

comptime RT = BlockingRuntime[NoopSink]


struct SqliteContacts(ContactsTarget):
    comptime DB = SqliteDatabase

    def __init__(out self):
        pass

    def name(self) -> String:
        return String("db_sqlite")

    def fresh(mut self) raises -> SqliteDatabase:
        var db = SqliteDatabase(String(":memory:"))
        var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        var ddl = sqlite_schema()
        for i in range(len(ddl)):
            _ = db.execute[RT](reactor, ddl[i], List[DbValue]())
        return db^


def main() raises:
    var target = SqliteContacts()
    run_contacts_suite(target)
    print("PASS komira_contacts_store_conformance db_sqlite")
