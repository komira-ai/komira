# =============================================================================
# test_sqlite.mojo -- crm's store on db_sqlite.
# =============================================================================
#
# Every check gets a new in-memory database (":memory:") with the store's
# tables created by crm.sqlite_schema(), so no check sees another's
# rows and nothing touches the filesystem. Each write runs in a real SQLite
# transaction (BEGIN IMMEDIATE), so the change feed is checked here.
# =============================================================================

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_sqlite import SqliteDatabase

from crm import sqlite_schema

from komira_crm_store_conformance import CrmTarget, run_crm_suite

comptime RT = BlockingRuntime[NoopSink]


struct SqliteCrm(CrmTarget):
    comptime DB = SqliteDatabase

    def __init__(out self):
        pass

    def name(self) -> String:
        return String("db_sqlite")

    def transactional(self) -> Bool:
        return True

    def fresh(mut self) raises -> SqliteDatabase:
        var db = SqliteDatabase(String(":memory:"))
        var ddl = sqlite_schema()
        var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        for i in range(len(ddl)):
            _ = db.execute[RT](reactor, ddl[i], List[DbValue]())
        return db^


def main() raises:
    var target = SqliteCrm()
    run_crm_suite(target)
    print("PASS komira_crm_store_conformance db_sqlite")
