# =============================================================================
# register_iceberg_table on a thread that drives a runtime
# =============================================================================
#
# Covers: `register_iceberg_table` is synchronous and builds the
# `BlockingRuntime` of the call, whose reactor the catalog's requests run on.
# On a thread that drives a runtime that construction refuses, so the call
# raises `NestedRuntimeError` by name, before the catalog is asked, and
# registers nothing.
#
# The thread: the test marks its own thread with `mark_thread_drives_runtime`,
# the call a `WorkStealingRuntime` worker makes at its start. The mark stays on
# the thread until it ends, so this file holds one test and nothing runs on
# the thread after it. The engine context is built before the mark, as a
# program builds it before it starts driving a runtime.
#
# What the test proves:
#   * test_registration_on_a_thread_that_drives_a_runtime_raises_nested_runtime_error:
#     the call raises exactly `NestedRuntimeError: BlockingRuntime: cannot
#     start a runtime on a thread that drives one`, and the name is not
#     registered. The catalog knows the table at a metadata path that does
#     not exist, so a call that asked the catalog first, or read the metadata
#     first, would raise a different error. Catches a registration that
#     reaches the catalog on a runtime's thread, and one that registers the
#     name before the runtime is built.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.runtime.nested_runtime import (
    mark_thread_drives_runtime,
    thread_drives_runtime,
)
from iceberg_catalog import StorageBasedCatalog
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec_iceberg.engine_iceberg import register_iceberg_table


comptime _REFUSED = (
    "NestedRuntimeError: BlockingRuntime: cannot start a runtime on a thread"
    " that drives one"
)


def test_registration_on_a_thread_that_drives_a_runtime_raises_nested_runtime_error() raises:
    var ctx = EngineContext(EngineOptions(worker_count=1))
    var catalog = StorageBasedCatalog()
    catalog.register("db", "t", "missing/db/t/metadata/v1.metadata.json")
    mark_thread_drives_runtime()
    assert_true(thread_drives_runtime())
    var message = String("")
    try:
        register_iceberg_table(ctx, "t", catalog, "db", "t")
    except e:
        message = String(e)
    assert_equal(message, _REFUSED)
    assert_false(ctx.catalog.has("t"))


def main() raises:
    var suite = TestSuite()
    suite.test[
        test_registration_on_a_thread_that_drives_a_runtime_raises_nested_runtime_error
    ]()
    suite^.run()
