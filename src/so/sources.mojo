"""The source and render operations behind the C surface, as safe Mojo.

Each function here is what one `komira_*` export does once its pointers have
been turned into values: it takes a path, a name or the bytes of a plan, and
returns bytes or text, or raises with the engine's own message. `_c_abi.mojo`
turns a raise into `KOMIRA_ERR_ENGINE` and the message into the context's last
error. Nothing here holds a pointer.

- `register_parquet`: bind Parquet files (one file, a glob or a directory)
  into a session's engine under a name, after reading their footers.
- `register_csv`, `register_json`: bind a CSV or JSON (JSON Lines or an
  array of records) file, or every file a glob pattern matches, into a
  session's engine under a name, schema inferred now across the files, as
  `read_csv` and `read_json` bind it.
- `register_arrow`: bind a table already in memory (what
  `komira_register_arrow_stream` drained from an Arrow C stream) into a
  session's engine under a name, replacing a table of that name;
  `check_table_name` is its name check, which the C call makes before it
  drains the stream.
- `parquet_schema_bytes`: a Parquet file's schema as `komira.plan.v1`
  `WireSchema` bytes.
- `parquet_source_bytes`: the Parquet files a path names (one file, a glob or
  a directory), resolved as `register_parquet` resolves them, as
  `WireParquetSource` bytes: the sorted files, their schema and the Hive
  partition columns a `KOMIRA_HIVE_*` mode asks for.
- `bound_source_bytes`: the `WireParquetSource` of a table bound on the session
  (`komira_bind_source`), as a plan reads it: an object-store binding carries
  its keys, schema and the binding's name (`bound_source`), a local one its
  local files.
- `csv_binding_bytes`, `json_binding_bytes`: the whole `WireScanBinding` of a
  CSV or JSON (JSON Lines or an array of records) file, schema inferred from
  a bounded prefix.
- `arrow_binding_bytes`: the whole `WireScanBinding` of an Arrow IPC file (the
  File format, `ARROW1` magic), its schema read from the footer at exact
  types and its codec spelling from the first record batch.
- `orc_binding_bytes`: the whole `WireScanBinding` of an ORC file, its schema
  read from the footer: the binding of the source SQL's `read_orc` scans.
- `plan_render_text`: a serialized plan decoded and printed, not run.
- `sql_result`: one SQL statement run on a session's engine, its answer as
  batches checked to cross the Arrow C Stream Interface; in its second form,
  under a caller's `RunControl`, whose cancel refuses the run with the named
  error `QUERY_CANCELLED` (`is_cancelled_error`). A refusal is
  recorded on the session as its last error, with the step and the code.
- `plan_result`: a serialized plan (a `WirePlanEnvelope`) decoded and run on
  a session's engine, with no SQL text anywhere on the way, its answer as
  `sql_result`'s is; an envelope that carries a write target writes its
  answer to that file and answers the rows written, and one that carries a
  database target writes its answer to that SQLite or Postgres table, in one
  transaction, and answers the rows written. In its second form it
  runs under a caller's `RunControl`, as `sql_result`'s second form does.

Every operation but `plan_render_text` and `register_arrow` (which read no
file) first calls `probe_codec_libraries` (libz; zstd and lz4 are linked in),
so a codec library missing from the host is a raise
`compression: cannot load <soname>: <loader error>` before anything is read,
and not an abort of the process when a codec first opens it.
"""

from arrow.arrow_types import ArrowType
from aws_core import AwsClock
from arrow.table import Table
from arrow.write_target import WriteTarget
from byte_buffer.file_identity import FileIdentity
from compression.codec_libraries import probe_codec_libraries
from db_postgres.wire.pg_config import PgTlsMode
from db_source_postgres import PostgresTableSink, PostgresWriteTarget
from db_source_sqlite.sqlite_scan_kind import SQLITE_BUSY_TIMEOUT_MS
from db_source_sqlite.sqlite_table_sink import SqliteTableSink
from db_sqlite import (
    TABLE_WRITE_APPEND_OR_CREATE,
    TABLE_WRITE_CREATE,
    TABLE_WRITE_DELETE_ROWS_OR_CREATE,
    TABLE_WRITE_REPLACE,
)
from file_binding.file_sources import (
    csv_file_schema,
    csv_file_sources,
    csv_files_schema,
    json_file_sources,
    json_files_bind,
    orc_file_source,
)
from file_binding.matched_files import (
    CSV_GLOB_NO_MATCH,
    JSON_GLOB_NO_MATCH,
    matched_files,
)
from file_binding.read_options import (
    FileReadOptions,
    HIVE_PARTITIONING_AUTO,
    HIVE_PARTITIONING_OFF,
    HIVE_PARTITIONING_ON,
)
from file_binding.url_path import refuse_url_path
from http_core.transport.io_stream import Connector
from objectstore_gcs import GcsStorageBackend
from op_sources.arrow_ipc_file_facts import read_arrow_ipc_file_facts
from parquet_footers.parquet_files import resolve_parquet_source
from std.memory import ArcPointer

from plan_ir.logical_plan import LogicalPlan
from plan_ir.udf_ref import UdfRef
from plan_wire import (
    DATABASE_WRITE_APPEND_OR_CREATE,
    DATABASE_WRITE_CREATE,
    DATABASE_WRITE_DELETE_ROWS_OR_CREATE,
    DATABASE_TARGET_POSTGRES,
    DATABASE_TLS_REQUIRE,
    DATABASE_WRITE_REPLACE,
    DatabaseTableTarget,
    PlanBoundSources,
    binding_to_bytes,
    parquet_source_to_bytes,
    plan_envelope_from_bytes,
    plan_from_bytes,
    schema_to_bytes,
)
from scan_source.arrow_source import ArrowSource
from scan_source.parquet_source import ParquetSource
from scan_source.source_variant import SOURCE_VARIANT_PARQUET, SourceVariant
from sdk.parquet_footer import read_parquet_footer
from sdk_exec.arrow_result import ArrowResult, arrow_result
from sdk_exec.engine_plan import SqlOutcome, run_plan_with, run_plan_write
from sdk_exec.engine_plan_sink import run_plan_into_sink
from sdk_exec.engine_context import RegisteredTable
from sdk_exec.engine_database import (
    EngineDatabaseRuntime,
    engine_database_reactor,
)
from sdk_exec.engine_sql import STEP_BIND, STEP_EXECUTE, run_sql_with
from sdk_exec.run_control import RunControl
from udf_host.runtime import UdfBinding

from .bindings import (
    BIND_SOURCE_UNSUPPORTED,
    forget_table,
    plan_bound_sources,
    store_opener,
)
from .session import Session, step_number
from .session_logins import SessionLogins
from .status import KOMIRA_HIVE_AUTO, KOMIRA_HIVE_OFF, KOMIRA_HIVE_ON
from .store_fs import StoreConnectors, StoreScanFs, kernel_store_connectors
from .udf_runtime import bind_udfs, udf_failure_reason

comptime TABLE_TYPE_UNSUPPORTED = "TABLE_TYPE_UNSUPPORTED"
"""Refusal of `register_arrow`: a column of a nested type (list, large list,
fixed-size list, struct, map) or a union. Only flat columns are registered,
as only flat Parquet files are (`register_parquet`)."""

comptime QUERY_CANCELLED = "QUERY_CANCELLED"
"""The named error of a run its `RunControl` cancelled: `sql_result` and
`plan_result` raise `QUERY_CANCELLED: execute: <the engine's cancelled
error>`."""

comptime HIVE_PARTITIONING_UNKNOWN = "HIVE_PARTITIONING_UNKNOWN"
"""Refusal of `parquet_source_bytes`: a Hive mode that is none of
`KOMIRA_HIVE_AUTO`, `KOMIRA_HIVE_ON` and `KOMIRA_HIVE_OFF`."""

comptime DATABASE_WRITE_BATCH_ROWS = 65536
"""The rows of one slice of a plan's answer that `plan_result` gives a database
table sink: the most the sink binds between two looks at the run's cancel."""

comptime STEP_DECODE = "decode"
"""The step of `plan_result` that turns the plan's bytes into a plan; the
steps after it are `run_plan_with`'s (`optimize`, `lower`, `execute`)."""


def _table_write_mode(wire_mode: Int) -> Int:
    """The `db_sqlite.TABLE_WRITE_*` mode of a decoded `DATABASE_WRITE_*` mode.

    The decoder admits only the four modes, so the one left after the first
    three is `DATABASE_WRITE_DELETE_ROWS_OR_CREATE`."""
    if wire_mode == DATABASE_WRITE_CREATE:
        return TABLE_WRITE_CREATE
    if wire_mode == DATABASE_WRITE_REPLACE:
        return TABLE_WRITE_REPLACE
    if wire_mode == DATABASE_WRITE_APPEND_OR_CREATE:
        return TABLE_WRITE_APPEND_OR_CREATE
    return TABLE_WRITE_DELETE_ROWS_OR_CREATE


def register_parquet(mut session: Session, name: String, path: String) raises:
    """Bind the Parquet files at `path` into `session`'s engine under `name`.

    `path` is what `sdk_exec.engine_catalog.register_parquet` takes: one file,
    a glob or a directory. The footers are read here, through the engine's own
    footer reader, so a missing or unreadable file is refused at registration
    with the reader's own message and not later as an empty result, and the
    table is in the catalog a query on the session binds against. A flat
    schema only: a nested or repeated column is refused, as are files whose
    schemas differ and a glob that matches nothing. A table already under
    `name` (any kind, any case) is replaced, as `add_sql_binding` replaces
    it; a refused registration leaves it as it was.

    Raises:
        `STORAGE_URL_REFUSED` when `path` is a URL (`s3://...`), before
        anything is read;
        Error `compression: cannot load <soname>: <loader error>` when a codec
        library cannot be loaded, before anything is read.
    """
    refuse_url_path(path, "Parquet")
    probe_codec_libraries()
    var source = resolve_parquet_source(
        session.engine.footers, path, HIVE_PARTITIONING_AUTO, True
    )
    forget_table(session, name)
    session.engine.catalog.add_parquet_source(name, source^)
    session.engine.tables.append(RegisteredTable(name.lower(), path))


def register_csv(
    mut session: Session,
    name: String,
    path: String,
    delimiter: UInt8,
    has_header: Bool,
    all_varchar: Bool,
) raises:
    """Bind the CSV file at `path`, or every file the pattern `path` matches,
    into `session`'s engine as the table `name`.

    `path` is one file or a pattern of `read_parquet`'s syntax (`*`, `?`,
    `[...]`, `{a,b}`, one `**`); a pattern's files are read in sorted order
    as one table, their schemas merged (`file_binding.matched_files`). The table is the
    scan `read_csv` builds for the same name and dialect (for one file,
    `csv_binding_bytes` holds the same source): the schema is inferred now
    from a bounded prefix of an uncompressed file (a compressed one is read
    whole), `delimiter` and `has_header` are the dialect the file is read
    with, and `all_varchar` makes every column a string. A query on the
    session then reads it by name, found without regard to case. The schema
    is the one inferred here: the file is read at it by every later query.
    With `has_header` False every line is a row and the columns are named
    `column0`, `column1`, ... as DuckDB names them.

    Raises:
        `TABLE_NAME_EMPTY` for an empty `name`; `TABLE_ALREADY_REGISTERED`
        when the session already holds a table of that name (of any kind);
        the inference's own error for a file that is missing, unreadable or
        has no column; `CSV_GLOB_NO_MATCH` for a pattern that matches no
        file; `CSV_FILES_SCHEMA_MISMATCH` for files whose columns differ;
        `compression: cannot load <soname>: <loader error>` when a codec
        library cannot be loaded; `STORAGE_URL_REFUSED` when `path` is a URL
        (`s3://...`), before anything is read. Nothing is registered then.
    """
    refuse_url_path(path, "CSV")
    probe_codec_libraries()
    _check_name_free(session, name)
    session.engine.catalog.add_sources(
        name, _csv_sources(path, delimiter, has_header, all_varchar)
    )


def register_json(mut session: Session, name: String, path: String) raises:
    """Bind the JSON file at `path` (JSON Lines, or one array of records), or
    every file the pattern `path` matches, into `session`'s engine as the table `name`.

    `path` is one file or a pattern, as for `register_csv`. The table is the
    scan `read_json` builds for the same name (for one file,
    `json_binding_bytes` holds the same source): the schema is inferred now
    from the leading records of each file, the keys of all of them in the
    order first seen. A query on the session then reads it by name,
    found without regard to case.

    Raises:
        As `register_csv`, with the JSON inference's own error for a file
        that is missing, unreadable or holds no object, `JSON_GLOB_NO_MATCH`
        for a pattern that matches no file, `JSON_FILES_SCHEMA_MISMATCH` for a
        key two files type apart, and `compression:
        cannot load <soname>: <loader error>` when a codec library cannot be
        loaded. Nothing is registered then.
    """
    refuse_url_path(path, "JSON")
    probe_codec_libraries()
    _check_name_free(session, name)
    session.engine.catalog.add_sources(name, _json_sources(path))


def register_arrow(mut session: Session, name: String, var table: Table) raises:
    """Bind `table`, rows already in memory, into `session`'s engine as the
    table `name`, replacing the table the session holds under that name, of
    any kind, as DuckDB's `register` replaces a view of the name.

    The table is resident: its chunks are moved into the catalog and every
    query reads them, so later changes to whatever the rows were copied from
    are not seen. A query on the session reads it by name, found without
    regard to case. A table of no chunk is a table of no row with its schema.

    Raises:
        `TABLE_NAME_EMPTY` for an empty `name` (`check_table_name`);
        `TABLE_TYPE_UNSUPPORTED` naming the first column whose type is nested
        or a union. Nothing is registered or replaced then.
    """
    check_table_name(name)
    for i in range(table.num_columns()):
        var t = table.schema().field_arrow_type(i)
        if (
            t.is_nested()
            or t == ArrowType.UNION_SPARSE
            or t == ArrowType.UNION_DENSE
        ):
            raise Error(
                String(TABLE_TYPE_UNSUPPORTED)
                + ": column '"
                + table.schema().field_name(i)
                + "' has type "
                + String(t)
                + "; only flat columns are registered"
            )
    # A Parquet table is also listed with its paths (`EngineContext.tables`),
    # which lowering reads for every Parquet scan, and a table bound to an
    # object store with its bucket; a replaced one leaves both.
    forget_table(session, name)
    session.engine.catalog.add_in_memory(name, table^)


def check_table_name(name: String) raises:
    """Refuse a name no table can take: an empty one (`TABLE_NAME_EMPTY`).
    It is the name check of `register_arrow`, which replaces a taken name
    instead of refusing it."""
    if name.byte_length() == 0:
        raise Error("TABLE_NAME_EMPTY: a table name must not be empty")


def _check_name_free(session: Session, name: String) raises:
    """Refuse a name a new table cannot take: an empty one, or one the
    session's catalog already holds. The catalog resolves a name to its first
    registration, so a second table under a taken name would never be read;
    it is refused here instead of being shadowed."""
    check_table_name(name)
    if session.engine.catalog.has(name):
        raise Error(
            "TABLE_ALREADY_REGISTERED: the session already has a table named '"
            + name
            + "'"
        )


def _csv_options(
    delimiter: UInt8, has_header: Bool, all_varchar: Bool, skip: Int = 0
) -> FileReadOptions:
    """The `read_csv` options of a registration's dialect, reading each file
    after its first `skip` lines."""
    var opts = FileReadOptions()
    opts.delimiter = delimiter
    opts.has_header = has_header
    opts.all_varchar = all_varchar
    opts.skip = skip
    return opts^


def _csv_sources(
    path: String, delimiter: UInt8, has_header: Bool, all_varchar: Bool
) raises -> List[SourceVariant]:
    """The sources of the CSV files `path` names (one file, or every file a
    pattern matches, sorted), as `read_csv` binds them: one schema inferred
    across the files (every column a string with `all_varchar`), each file's
    mtime as its snapshot, and the dialect they are read with."""
    var opts = _csv_options(delimiter, has_header, all_varchar)
    var files = matched_files(path, JSON_GLOB_NO_MATCH)
    var schema = csv_files_schema(files, opts)
    return csv_file_sources(files, schema, opts)


def _json_sources(path: String) raises -> List[SourceVariant]:
    """The sources of the JSON files `path` names (one file, or every file a
    pattern matches, sorted), as `read_json` binds them: each file JSON Lines
    or one array of records, one schema inferred across the files' leading
    records, and each file's mtime as its snapshot."""
    var files = matched_files(path, JSON_GLOB_NO_MATCH)
    var bound = json_files_bind(files)
    return json_file_sources(files, bound)


def _csv_source(
    path: String,
    delimiter: UInt8,
    has_header: Bool,
    all_varchar: Bool,
    skip: Int = 0,
) raises -> SourceVariant:
    """The source of the one CSV file `path`, as `read_csv` binds it: its
    schema inferred and its rows read after the first `skip` lines."""
    var opts = _csv_options(delimiter, has_header, all_varchar, skip)
    var files = List[String]()
    files.append(path.copy())
    var sources = csv_file_sources(files, csv_file_schema(path, opts), opts)
    return sources.pop(0)


def _json_source(path: String) raises -> SourceVariant:
    """The source of the one JSON file `path` (JSON Lines, or one array of
    records), as `read_json` binds it."""
    var files = List[String]()
    files.append(path.copy())
    var sources = json_file_sources(files, json_files_bind(files))
    return sources.pop(0)


def parquet_schema_bytes(path: String) raises -> List[UInt8]:
    """The Arrow schema of the Parquet file at `path`, as `WireSchema` bytes.

    Read from the footer alone; no data page is touched.

    Raises:
        `STORAGE_URL_REFUSED` when `path` is a URL (`s3://...`), before
        anything is read;
        Error `compression: cannot load <soname>: <loader error>` when a codec
        library cannot be loaded, before anything is read.
    """
    refuse_url_path(path, "Parquet")
    probe_codec_libraries()
    var footer = read_parquet_footer(path)
    var schema = footer.take_schema()
    return schema_to_bytes(schema)


def parquet_source_bytes(
    session: Session, path: String, hive_partitioning: Int32
) raises -> List[UInt8]:
    """The Parquet files at `path` as `WireParquetSource` bytes.

    `path` is what `register_parquet` takes: one file, a glob (every file it
    matches, sorted byte-wise) or a directory (every `.parquet` file under
    it). The files and their footers are read now, through the session's
    footer reader, and every file must have the first file's schema. The
    source's schema is the files' columns; the Hive partition columns, which
    a scan reads after them, are those `hive_partitioning` asks for:
    `KOMIRA_HIVE_AUTO` when every file has the same keys,
    `KOMIRA_HIVE_ON` refusing files whose keys differ, `KOMIRA_HIVE_OFF`
    none.

    Raises:
        `STORAGE_URL_REFUSED` when `path` is a URL (`s3://...`), before
        anything is read;
        `HIVE_PARTITIONING_UNKNOWN` for any other mode, before anything is
        read; the errors of `resolve_parquet_source` (among them
        `PARQUET_GLOB_NO_MATCH`, naming the pattern, and
        `PARQUET_FILES_SCHEMA_MISMATCH`); an error naming a file whose footer
        does not read; `compression: cannot load <soname>: <loader error>`
        when a codec library cannot be loaded, before anything is read.
    """
    refuse_url_path(path, "Parquet")
    var mode: UInt8
    if hive_partitioning == KOMIRA_HIVE_AUTO:
        mode = HIVE_PARTITIONING_AUTO
    elif hive_partitioning == KOMIRA_HIVE_ON:
        mode = HIVE_PARTITIONING_ON
    elif hive_partitioning == KOMIRA_HIVE_OFF:
        mode = HIVE_PARTITIONING_OFF
    else:
        raise Error(
            HIVE_PARTITIONING_UNKNOWN
            + ": hive_partitioning "
            + String(hive_partitioning)
            + " is none of KOMIRA_HIVE_AUTO (0), KOMIRA_HIVE_ON (1) and"
            + " KOMIRA_HIVE_OFF (2)"
        )
    probe_codec_libraries()
    var resolved = resolve_parquet_source(session.engine.footers, path, mode, True)
    # The files' schema as `parquet_schema_bytes` reads it, from the first
    # file's footer: the footer cache's schema can carry a field whose DType
    # the wire has no code for (a string column), and `resolve_parquet_source`
    # has already held every file to the first one's schema.
    var footer = read_parquet_footer(resolved.paths[0])
    var schema = footer.take_schema()
    if not resolved.is_multi_file() and not resolved.is_partitioned():
        return parquet_source_to_bytes(ParquetSource(resolved.paths[0].copy(), schema^))
    var source = ParquetSource.partitioned(
        resolved.paths.copy(),
        schema^,
        resolved.partition_cols.copy(),
        resolved.partition_values.copy(),
    )
    return parquet_source_to_bytes(source)


def bound_source_bytes(session: Session, name: String) raises -> List[UInt8]:
    """The `WireParquetSource` of the table `name`, bound on `session` by
    `add_sql_binding`, as bytes.

    A table bound to an object store answers its keys and schema with
    `bound_source` set to `name` and `fs_is_local` false: a scan built from
    the bytes reads through the session's store and sealed credential and
    carries no store address, bucket or credential. A table bound to local
    files answers the local source (their paths, `fs_is_local` true, no
    `bound_source`). The name is found without regard to case, as the catalog
    finds table names.

    Raises:
        `BIND_NAME_UNBOUND` (`PlanBoundSources.store_of`'s message) when no
        table has the name; `BIND_SOURCE_UNSUPPORTED` naming the table when
        it is not a Parquet source (`register_csv`, `register_json`,
        `register_arrow`).
    """
    if not session.engine.catalog.has(name):
        # No table has the name, so no bound store has it either: `store_of`
        # raises BIND_NAME_UNBOUND with the names the session binds.
        _ = plan_bound_sources(session).store_of(name)
    var table = session.engine.catalog.table_of(name)
    if table.source.tag != SOURCE_VARIANT_PARQUET or not table.source._parquet:
        raise Error(
            String(BIND_SOURCE_UNSUPPORTED)
            + ": bound_source name=" + name + ": the table is not a Parquet"
            " source, and only a Parquet source is answered as a"
            " WireParquetSource"
        )
    var source = table.source._parquet.value().copy()
    if not source.fs_descriptor.is_local():
        source.bound_source = name
    return parquet_source_to_bytes(source)


def csv_binding_bytes(
    path: String,
    delimiter: UInt8,
    has_header: Bool,
    all_varchar: Bool,
    skip: Int = 0,
) raises -> List[UInt8]:
    """The `WireScanBinding` of the CSV file at `path`, as bytes.

    The schema is inferred from a bounded prefix of an uncompressed file (a
    compressed file is read whole). `delimiter`, `has_header` and
    `all_varchar` change what the cells mean, so they are inputs: the first
    two enter the binding's identity, and `all_varchar` makes every column a
    string. `skip` is the number of lines skipped at the start of the file; a
    non-zero one enters the identity too.

    Raises:
        `STORAGE_URL_REFUSED` when `path` is a URL (`s3://...`), before
        anything is read;
        Error `compression: cannot load <soname>: <loader error>` when a codec
        library cannot be loaded, before anything is read.
    """
    refuse_url_path(path, "CSV")
    probe_codec_libraries()
    # The binding is taken from the source variant, which owns the parameter
    # set that is the scan's identity.
    var variant = _csv_source(
        path, delimiter, has_header, all_varchar, skip
    )
    return binding_to_bytes(variant.binding_ref(), variant.tag)


def json_binding_bytes(path: String) raises -> List[UInt8]:
    """The `WireScanBinding` of the JSON file at `path`: JSON Lines, or one
    array of records (then the binding's `format` param is "array").

    The schema is inferred from the leading records (a bounded prefix, cut at
    the last complete line).

    Raises:
        `STORAGE_URL_REFUSED` when `path` is a URL (`s3://...`), before
        anything is read;
        Error `compression: cannot load <soname>: <loader error>` when a codec
        library cannot be loaded, before anything is read.
    """
    refuse_url_path(path, "JSON")
    probe_codec_libraries()
    var variant = _json_source(path)
    return binding_to_bytes(variant.binding_ref(), variant.tag)


def arrow_binding_bytes(path: String) raises -> List[UInt8]:
    """The `WireScanBinding` of the Arrow IPC file at `path`.

    The schema is the footer's, at exact types (unit, width and timezone), and
    the binding's codec spelling is the body codec of the file's first record
    batch (none when the file has no batch). Only the head, the footer and
    that batch's metadata are read, no body. A file that is not an Arrow IPC
    File (an Arrow IPC stream among them) and a column of a type a scan does
    not read are refused by name.

    Raises:
        `STORAGE_URL_REFUSED` when `path` is a URL (`s3://...`), before
        anything is read;
        Error `compression: cannot load <soname>: <loader error>` when a codec
        library cannot be loaded, before anything is read.

        Error `arrow ipc: '<path>' ...` naming the path, from
        `read_arrow_ipc_file_facts`, for a file it refuses.
    """
    refuse_url_path(path, "Arrow IPC")
    probe_codec_libraries()
    var facts = read_arrow_ipc_file_facts(path)
    var source = ArrowSource(
        String(path),
        facts.schema.copy(),
        mtime_ns=UInt64(FileIdentity.stat_path(path).mtime_ns),
    )
    var variant: SourceVariant
    if facts.codec_id == 0:
        variant = SourceVariant.from_arrow_lz4_frame(source^)
    elif facts.codec_id == 1:
        variant = SourceVariant.from_arrow_zstd(source^)
    else:
        variant = SourceVariant.from_arrow_uncompressed(source^)
    return binding_to_bytes(variant.binding_ref(), variant.tag)


def orc_binding_bytes(path: String) raises -> List[UInt8]:
    """The `WireScanBinding` of the ORC file at `path`: the binding of
    `orc_file_source`, the source `read_orc('path')` scans in SQL.

    The schema is the footer's (the file's columns in file order, each
    nullable); no stripe is read and no row decoded.

    Raises:
        `STORAGE_URL_REFUSED` when `path` is a URL (`s3://...`), before
        anything is read;
        Error `compression: cannot load <soname>: <loader error>` when a codec
        library cannot be loaded, before anything is read.

        `orc_file_schema`'s refusals, each naming the path: a glob, a file
        whose footer cannot be read (missing, empty, not ORC), a Hive ACID
        file, a file of no column or of two columns alike, and a column of a
        type the scan does not read.
    """
    refuse_url_path(path, "ORC")
    probe_codec_libraries()
    var variant = orc_file_source(path)
    return binding_to_bytes(variant.binding_ref(), variant.tag)


def plan_render_text(var plan_bytes: List[UInt8]) raises -> String:
    """Decode a serialized plan (a `WirePlanEnvelope`) and print it.

    The text is the plan as authored, before any optimizer rule: the same
    text its structural hash is computed over. The plan is not run. Decoding
    applies the wire's admission checks, so a malformed or hostile plan
    raises and is not rendered. A scan of a bound source
    (`WireParquetSource.bound_source`) is refused by name
    (`BIND_NAME_UNBOUND`); the overload below resolves it.
    """
    return plan_render_text(plan_bytes^, PlanBoundSources())


def plan_render_text(
    var plan_bytes: List[UInt8], bound: PlanBoundSources
) raises -> String:
    """`plan_render_text`, resolving each scan of a bound source against
    `bound` (a session's are `plan_bound_sources`): the scan prints the store
    its name is bound to."""
    var plan = plan_from_bytes(plan_bytes^, bound)
    return String(plan)


def sql_result(mut session: Session, sql: String) raises -> ArrowResult:
    """Run the SQL statement `sql` on `session`'s engine and return its answer,
    every batch checked to cross the Arrow C Stream Interface whole.

    The statement reads the tables registered on the session
    (`register_parquet`, `register_csv`, `register_json`,
    `register_arrow`, `add_sql_binding`); it is `sdk_exec.run_sql_with` over
    the session's bound object stores (`bindings.store_opener`): a query, or a
    `COPY ... TO` a local file, whose answer is one row of the BIGINT
    `Count`. An answer of no rows is one batch of no rows with the answer's
    schema. The result owns its batches and keeps no reference to the
    session, which may be dropped first.

    Raises:
        Error `compression: cannot load <soname>: <loader error>` when a codec
        library cannot be loaded, before the statement is parsed.

        Error `<step>: <reason>` when the run refuses (the session records
        it too, with its step and code: `Session.set_refusal`), where `<step>` is the
        step that refused (`parse`, `bind`, `optimize`, `lower` or
        `execute`) and `<reason>` its own message, unchanged, followed by
        ` at line <L>, column <C>` (both from 1) for a refusal of the parse
        step, where the text stopped parsing; and the export
        check's error naming the column when a result column cannot cross the
        stream (`arrow_result`).
    """
    return sql_result(session, sql, RunControl())


def sql_result(
    mut session: Session, sql: String, control: RunControl
) raises -> ArrowResult:
    """`sql_result` under `control`: the run polls the control's cancel token
    and counts its segments into the control's progress.

    Raises:
        Error `compression: cannot load <soname>: <loader error>` when a codec
        library cannot be loaded, before the statement is parsed.

        Error `QUERY_CANCELLED: execute: <reason>` when the run is refused at
        step `execute` and the control is cancelled (the cancel stopped the
        run, or came while it failed for a reason of its own); a cancel that
        comes after the run's last check leaves the answer standing. A
        statement refused before its plan runs raises `<step>: <reason>` as
        without a control, and so does every other refusal.
    """
    return sql_result_with(session, sql, control, kernel_store_connectors())


def sql_result_with[
    S3C: Connector,
    AZC: Connector,
    G: GcsStorageBackend,
    K: AwsClock & Copyable & Deinitable,
](
    mut session: Session,
    sql: String,
    control: RunControl,
    var connectors: StoreConnectors[S3C, AZC, G, K],
) raises -> ArrowResult:
    """`sql_result` under `control`, reading the session's bound object stores
    through the connectors and clock `connectors` gives: the file systems of
    `store_opener`, built from the credentials sealed on the session now. A
    credential a bound table names that cannot be read refuses the statement
    at step `bind` (`<step>: <reason>`, recorded on the session).
    """
    probe_codec_libraries()
    var opener: StoreScanFs[S3C, AZC, G, K]
    try:
        opener = store_opener(session, connectors^)
    except e:
        session.set_refusal(String(STEP_BIND), String(e))
        raise Error(session.last_error())
    var outcome = run_sql_with(session.engine, sql, opener^, control)
    if outcome.refusal:
        ref refusal = outcome.refusal.value()
        if refusal.step == String(STEP_EXECUTE) and control.is_cancelled():
            # The cancel's name leads the text, so `error_code` reads it as
            # the code; the step stays `execute`.
            session.set_error(
                String(QUERY_CANCELLED) + ": " + refusal.step + ": " + refusal.reason,
                step_number(refusal.step),
            )
        else:
            var reason = refusal.reason.copy()
            if refusal.position:
                reason += " at " + String(refusal.position.value())
            session.set_refusal(refusal.step, reason^)
        raise Error(session.last_error())
    return arrow_result(outcome^)


def is_cancelled_error(text: String) -> Bool:
    """Whether `text` is the error `sql_result` or `plan_result` raises for a
    cancelled run: it starts with `QUERY_CANCELLED: `. No other error of
    either does, since those start with a step name or the export check's own
    words."""
    return text.startswith(String(QUERY_CANCELLED) + ": ")


def plan_result(mut session: Session, var plan_bytes: List[UInt8]) raises -> ArrowResult:
    """Decode the serialized plan `plan_bytes` (an authored `WirePlanEnvelope`)
    and run it on `session`'s engine, returning its answer as `sql_result`
    does: every batch checked to cross the Arrow C Stream Interface whole.

    The envelope is decoded with `plan_wire.plan_envelope_from_bytes` (the
    wire's admission, value and UDF checks); its UDFs, when it carries any,
    are bound on the session's UDF runtime (`udf_runtime.bind_udfs`: admitted,
    validated and loaded before any row is read), and each UDF call of the
    plan runs on them (`OP_UDF_APPLY`); the plan is then optimized, lowered and run
    in-process (`sdk_exec.engine_plan.run_plan_with` over the session's stores,
    `store_opener`); it is never turned into SQL text, and the SQL front end
    does not run. A scan carries its own source or the name of one the session
    binds, so the plan needs no table registered on the session. The result owns its
    batches and keeps no reference to the session.

    A Parquet scan that names a source bound on the session
    (`WireParquetSource.bound_source`, a table of `add_sql_binding`) reads
    that source's store with the credential sealed on the session when the
    plan runs (`plan_result_with` over the library's own connectors); the plan
    holds the name and the keys, never the store's address or the credential.

    An envelope with a write target (`WirePlanEnvelope.write_target`) is run by
    `sdk_exec.engine_plan.run_plan_write` instead: the plan's rows are written
    to the destination as a local Parquet, CSV or newline-delimited JSON file,
    all or nothing, or, when the target carries partition columns
    (`WireWriteTarget.partition_by`), as a Hive-partitioned directory of
    Parquet or CSV files, and the answer is one row, the NOT NULL BIGINT column
    `Count` holding the rows written. The destination is checked at `bind`
    before the plan runs, so a refused write touches no file.

    An envelope with a database target (`WirePlanEnvelope.database_target`) is
    run by `sdk_exec.engine_plan_sink.run_plan_into_sink` into a
    `SqliteTableSink`: the plan's rows are written to the SQLite table in one
    transaction, all or nothing, in the mode the target names (create,
    replace, append or delete rows), and the answer is the same `Count`. A
    write that is refused at `execute` (a constraint, a type, a locked file)
    rolls back and leaves the file as it was, or absent when the write
    created it. A database target of kind Postgres goes into a
    `PostgresTableSink` instead: the rows are copied into the table in one
    transaction on a connection logged in with the `Password` credential the
    target names (sealed on the session), under the same all-or-nothing rule.
    A database write, to either kind, runs the plan without the UDF binding,
    so a plan that calls a UDF is refused there at `lower`
    (`LOWERING_UDF_UNSERVED`).

    Raises:
        Error `compression: cannot load <soname>: <loader error>` when a codec
        library cannot be loaded, before the plan is decoded.

        Error `<step>: <reason>`, where `<step>` is `decode` when the bytes are
        not a plan this build runs (among them a scan naming a source the
        session does not bind, `BIND_NAME_UNBOUND`), `bind` when the
        envelope's UDFs are not admitted on the session's UDF runtime
        (`udf_runtime.bind_udfs`: no runtime, `OPTIMIZED_ENV_RUNTIME_MISSING`;
        a code object missing, `OPTIMIZED_ENV_CODE_MISSING`; a kind,
        descriptor or code the runtime refuses), when a write's destination or
        compression is refused (`STORAGE_URL_REFUSED`,
        `COPY_COMPRESSION_UNSUPPORTED`, and for a partitioned write
        `COPY_TARGET_EXISTS` and `STORAGE_NOT_FOUND`) or when a credential a
        bound table names cannot be read (`store_opener`), and otherwise
        the step of `run_plan_with` that refused (`optimize`, `lower` or `execute`;
        a destination that cannot be written, `STORAGE_NOT_FOUND`, is refused
        at `execute`); `<reason>` is that step's own message, unchanged but for
        a UDF failure raised in a worker, whose `[Processor] ` wrapper is
        dropped (`udf_failure_reason`) so it starts with its code. The
        session records the refusal too (`Session.set_refusal`): its step is
        `step_number(<step>)`, which is `KOMIRA_STEP_NONE` for `decode`, and
        its code `error_code(<reason>)`. And the export check's error naming
        the column when a result column cannot cross the stream
        (`arrow_result`), which the session does not record.
    """
    return plan_result(session, plan_bytes^, RunControl())


def plan_result(
    mut session: Session, var plan_bytes: List[UInt8], control: RunControl
) raises -> ArrowResult:
    """`plan_result` under `control`: the run polls the control's cancel token
    and counts its segments into the control's progress; an envelope with a
    write target is run the same way, and a run the cancel stopped writes no
    file.

    Raises:
        Error `QUERY_CANCELLED: execute: <reason>` when the run is refused at
        step `execute` and the control is cancelled (the cancel stopped the
        run, or came while it failed for a reason of its own, a write's
        included), recorded on the session with step `execute` and code
        `QUERY_CANCELLED`, as `sql_result` under a control raises it; a cancel
        that comes after the run's last check leaves an answer standing. A plan refused before it runs (`decode`,
        `bind`, `optimize`, `lower`) raises `<step>: <reason>` as without a
        control, and so does every other refusal.
    """
    return plan_result_with(
        session, plan_bytes^, kernel_store_connectors(), control
    )


def plan_result_with[
    S3C: Connector,
    AZC: Connector,
    G: GcsStorageBackend,
    K: AwsClock & Copyable & Deinitable,
](
    mut session: Session,
    var plan_bytes: List[UInt8],
    var connectors: StoreConnectors[S3C, AZC, G, K],
) raises -> ArrowResult:
    """`plan_result_with` under a fresh `RunControl`, which nothing cancels."""
    return plan_result_with(session, plan_bytes^, connectors^, RunControl())


def plan_result_with[
    S3C: Connector,
    AZC: Connector,
    G: GcsStorageBackend,
    K: AwsClock & Copyable & Deinitable,
](
    mut session: Session,
    var plan_bytes: List[UInt8],
    var connectors: StoreConnectors[S3C, AZC, G, K],
    control: RunControl,
) raises -> ArrowResult:
    """`plan_result` under `control`, reading the session's bound object
    stores through the connectors and clock `connectors` gives
    (`store_opener`), as `sql_result_with` does for a statement. A scan's
    bound name is resolved against `plan_bound_sources(session)` when the
    bytes are decoded."""
    probe_codec_libraries()
    var plan: LogicalPlan
    var target: Optional[WriteTarget]
    var udfs: List[UdfRef]
    var database: Optional[DatabaseTableTarget]
    try:
        var decoded = plan_envelope_from_bytes(
            plan_bytes^, plan_bound_sources(session)
        )
        target = decoded.write_target.copy()
        udfs = List[UdfRef](capacity=len(decoded.udfs))
        for i in range(len(decoded.udfs)):
            udfs.append(decoded.udfs[i].copy())
        database = decoded.database_target.copy()
        plan = decoded.take_plan()
    except e:
        # `decode` is no `KOMIRA_STEP_*` step: `step_number` gives it
        # `KOMIRA_STEP_NONE`, and the code is the decoder's.
        session.set_refusal(String(STEP_DECODE), String(e))
        raise Error(session.last_error())
    var binding: ArcPointer[UdfBinding]
    var opener: StoreScanFs[S3C, AZC, G, K]
    try:
        binding = bind_udfs(session, udfs)
        opener = store_opener(session, connectors^)
    except e:
        session.set_refusal(String(STEP_BIND), String(e))
        raise Error(session.last_error())
    var outcome: SqlOutcome
    if database and database.value().kind == DATABASE_TARGET_POSTGRES:
        ref pg = database.value()
        outcome = run_plan_into_sink(
            session.engine,
            plan^,
            PostgresTableSink[SessionLogins, EngineDatabaseRuntime](
                SessionLogins(session.credentials),
                PostgresWriteTarget(
                    pg.host,
                    UInt16(pg.port),
                    pg.database,
                    PgTlsMode.require()
                    if pg.tls == DATABASE_TLS_REQUIRE
                    else PgTlsMode.verify_full(),
                    pg.schema,
                    pg.table,
                    pg.credential,
                ),
                pg.mode,
                engine_database_reactor(),
            ),
            opener^,
            control,
            DATABASE_WRITE_BATCH_ROWS,
        )
    elif database:
        outcome = run_plan_into_sink(
            session.engine,
            plan^,
            SqliteTableSink(
                database.value().path,
                database.value().table,
                _table_write_mode(database.value().mode),
                SQLITE_BUSY_TIMEOUT_MS,
            ),
            opener^,
            control,
            DATABASE_WRITE_BATCH_ROWS,
        )
    elif target:
        outcome = run_plan_write(
            session.engine, plan^, target.value(), opener^, control, binding
        )
    else:
        outcome = run_plan_with(session.engine, plan^, opener^, control, binding)
    if outcome.refusal:
        ref refusal = outcome.refusal.value()
        if refusal.step == String(STEP_EXECUTE) and control.is_cancelled():
            # As in `sql_result_with`: the cancel's name leads the text, so
            # `error_code` reads it as the code; the step stays `execute`.
            session.set_error(
                String(QUERY_CANCELLED) + ": " + refusal.step + ": " + refusal.reason,
                step_number(refusal.step),
            )
        else:
            session.set_refusal(refusal.step, udf_failure_reason(refusal.reason))
        raise Error(session.last_error())
    return arrow_result(outcome^)
