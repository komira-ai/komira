# Writing a frame into a database table: DataFrame.to_sql and write_database

Status: design; slices 1 and 3 (SQLite and Postgres) are built. **EXISTS** marks code on `main`; **PROPOSED** marks what this design adds.
*(inferred)* marks reasoning, not something read in code or in a specification. *(to confirm)* marks
pandas or polars behaviour read from that project's documentation but not run against the versions
komira pins (pandas 3.0.6 and polars 1.44.2, [dataframe_surface.md](dataframe_surface.md)). No slice
is built before the owner approves this document.

This document answers komira-ai/komira#2335, the write side. The read side is komira-ai/komira#2334,
whose design, `database_source.md`, is proposed in
[komira-ai/komira#2453](https://github.com/komira-ai/komira/pull/2453) and is called "the read design"
below.

**The shape the owner set.** komira's language SDKs are frame APIs, and libkomira's C API takes plans.
SQL leaves the SDKs and the C API. A separate SQL process parses SQL, builds a plan and submits it, and
it has its own design (proposed in
[komira-ai/komira#2635](https://github.com/komira-ai/komira/pull/2635), not yet merged). So this design writes a
database only from a frame: pandas' `DataFrame.to_sql` and polars' `write_database`. `ATTACH`,
`INSERT INTO`, `CREATE TABLE AS`, `UPDATE` and every other SQL spelling belong to the SQL process.

## Why not write to SQLite first and then move it?

For frames, no reason holds, so komira writes straight to the target. A frame's write goes straight to the target database named
by `con`. The rows go from the frame's plan into that database's own table, inside one transaction of
that database, with no file, no SQLite database and no other database in between.

- **SQLite is first only in the order of work** (the read design, "Which engines first, and why"). It
  is never a route the data takes, and a Postgres write never touches SQLite.
- **A staging copy buys nothing for a frame.** Its usual reasons are to reuse one loader for every
  target, to resume a long load, or to check rows before they land. komira's engine already streams a
  plan's batches into any sink. A failed write rolls back in the target, so there is nothing to resume.
  Every check that needs no rows (table, columns, types) runs before the first row is sent.
- **One staging step remains, inside the target, on MySQL only.** MySQL commits its DDL implicitly, so a
  `CREATE TABLE` cannot sit inside the write's transaction. For `if_exists="fail"` or `"replace"` on
  MySQL, komira fills a new table under a staging name in the same database and swaps it in with one
  `RENAME TABLE`, which MySQL performs atomically. That is the only way to give "all rows or none"
  there ([Transactions](#transactions-all-rows-or-none)). Question 1 asks whether to keep it or refuse
  those two modes on MySQL.

## What a user types

pandas' spelling, with the connection strings the read design defines:

```python
import komira

df = komira.read_parquet("orders.parquet")
n = df.to_sql("orders", "sqlite:///shop.db", if_exists="append")          # n: rows written (question 3)
n = df.to_sql("orders", f"postgresql://etl:{password}@db.example.com/crm", if_exists="replace")
```

polars' spelling (question 2 asks where it lives):

```python
import komira.pl as kpl

lf = kpl.scan_parquet("orders.parquet")
n = lf.write_database("orders", "sqlite:///shop.db", if_table_exists="append")
```

Each call runs the frame's plan once, writes every row or none, and returns the number of rows written.

## What is it for, and what is out of scope?

A user computes a result with komira and keeps it in a database they already run, or in a new SQLite
file to hand to someone else. The catalogue tasks ([docs/tasks/catalogue.json](../tasks/catalogue.json)):

| rank | task | status today | from this design |
|---|---|---|---|
| 21 | write a DataFrame to a database table | gap | `to_sql`, `write_database` |
| 22 | read a JSON file and write the records to a database | partial | `to_sql` (the JSON half, `read_json`, is read today) |
| 85 | upsert rows into a database table | gap | nothing: pandas and polars have no upsert, so it is the SQL process's (`INSERT ... ON CONFLICT`) |
| 87 | copy a table from one database to another | gap | the write half; the read half is the read design's |
| 88 | append rows to an existing database table | gap | `if_exists="append"` |
| 89 | bulk-load a large file into a database | partial | a streamed `to_sql` in one transaction |
| 90 | keep history of changing rows | partial | nothing: it needs `UPDATE`, which is the SQL process's |
| 92 | export a table to a SQLite or DuckDB file | gap | the SQLite file; a DuckDB file is out of scope |

Out of scope, each refused by name where a user can reach it:

- **Every SQL spelling** (`ATTACH`, `DETACH`, `INSERT`, `CREATE TABLE AS`, `UPDATE`, `DELETE`,
  `MERGE`, upsert). These belong to the SQL process's design. That process builds the same plan this
  design defines ([The plan](#the-plan)), so it gains database writes without a second engine path.
- **A DuckDB database file** is neither written nor read. DuckDB is the engine komira is compared
  against, and komira does not embed it (the owner's ruling). Rank 92's page writes the SQLite file
  with `to_sql` and, for DuckDB, Parquet with the existing `to_parquet`, which DuckDB reads. Rank 92
  becomes `partial` and stays so.
- **Another library's connection object** as `con` or `connection`: a DB-API connection
  (`sqlite3.Connection`, psycopg), an SQLAlchemy engine or connection, or an ADBC connection. komira
  writes through its own drivers.
- Engines other than SQLite, Postgres and MySQL.
- Nested column types (lists, structs, maps) and the other types [Types](#types) refuses.

## Where the code lives

Every driver and every write is Mojo inside `libkomira.so`, carried in the logical plan as a write
target ([The plan](#the-plan)). The Python SDK parses the connection string, hands the password to the
library through the credential calls, builds the plan, and calls `komira_plan_stream`. It holds no
database code: no driver, no socket and no SQL rendering. This is the read design's rule ("Where the
database code lives: inside libkomira"), applied to writes.

## What is shared with the read design

This design uses the read design's definitions and does not restate them:

| what | where the read design defines it |
|---|---|
| the connection strings komira reads (`sqlite:///`, `postgresql://`, `postgres://`, `mysql://`, with `+<driver>`), their parsing in the Python SDK, the TLS mode taken from `sslmode`, and every refusal of a string | "Connection strings and credentials" |
| the password credential, its ABI rows, and the generated name `uri.<16 hex digits>` | the same section |
| the message grammar, and the rule that no message holds a password, a user name or a server's own text | the same section |
| `komira.DatabaseError`, the `DATABASE_*` codes, and the class of each code. The owner ruled on 2026-12-02 that `DatabaseError` is also a `ValueError`; the read design's text does not say so yet, and takes it in its next revision | "Errors" |
| the drivers: `db_sqlite` over the vendored SQLite, `db_postgres/wire`, the MySQL client | "How does each engine read?" |
| the engine order and its reasons | "Which engines first, and why" |

A write adds only the write codes of [Errors](#errors) and the types of [Types](#types).

## Python surface

Each skin mirrors its library. An argument komira cannot honour raises `UnsupportedOperation`, naming
the verb, the argument and the spelling that works, before the library is called
([dataframe_surface.md §6](dataframe_surface.md#6-how-a-skin-refuses)).

### pandas: `DataFrame.to_sql`

`to_sql(name, con, *, schema=None, if_exists="fail", index=True, index_label=None, chunksize=None,
dtype=None, method=None) -> int`, pandas' signature
([pandas.DataFrame.to_sql](https://pandas.pydata.org/docs/reference/api/pandas.DataFrame.to_sql.html)).

| argument | pandas | komira |
|---|---|---|
| `name` | the table name | the same. It is written as a quoted identifier, never spliced bare |
| `con` | "ADBC connection, sqlalchemy.engine.(Engine or Connection) or sqlite3.Connection" | a connection string of the read design. pandas' `to_sql` page lists no `str` *(to confirm; question 3)*. A connection object is refused in the read design's words: `to_sql(con=<sqlite3.Connection>) writes through komira's own driver: pass con="sqlite:///<path>"` |
| `schema` | the schema to write into | the Postgres schema (`public` when `None`). On SQLite and MySQL a `schema` other than `None` is refused |
| `if_exists` | `"fail"`, `"replace"` ("Drop the table before inserting new values"), `"append"`, `"delete_rows"` | all four. `"fail"` on an existing table raises `DatabaseError` with `DATABASE_TABLE_EXISTS`. `"append"` and `"delete_rows"` create a missing table |
| `index` | "Write DataFrame index as a column" | accepted, and it writes no column, because a komira frame has no index: the rule `to_csv(index=)` follows (**EXISTS**) |
| `index_label` | the index column's name | `None` only |
| `chunksize` | rows per batch | `None` or a positive `int`. Every batch is in the one transaction, so it changes speed, not the result |
| `dtype` | a column-to-SQL-type mapping | `None` only in the first slices |
| `method` | `None`, `"multi"`, or a callable | `None` and `"multi"` write the same rows. A callable is refused: it would run Python on rows komira never hands to Python |
| return | "Number of rows affected" | the rows written, an `int` |

### polars: `write_database`

`write_database(table_name, connection, *, if_table_exists="fail", engine=None, engine_options=None)
-> int`, polars' signature
([polars.DataFrame.write_database](https://docs.pola.rs/api/python/stable/reference/api/polars.DataFrame.write_database.html)).

| argument | polars | komira |
|---|---|---|
| `table_name` | "Schema-qualified name of the table to create or append to" | the same. `schema.table` is read as a Postgres schema; elsewhere a dot is refused |
| `connection` | "An existing SQLAlchemy or ADBC connection against the target database, or a URI string" | a connection string of the read design. A connection object is refused by name |
| `if_table_exists` | `"append"`, `"replace"`, `"fail"` | all three, with `to_sql`'s meanings |
| `engine`, `engine_options` | `"sqlalchemy"` or `"adbc"`, and their options | refused unless left out: komira writes through its own driver |
| return | "The number of rows affected, if the driver provides this information. Otherwise, returns -1" | the rows written. It is never -1 |

polars defines `write_database` on its eager `DataFrame`. `komira.pl` has only the `LazyFrame`, whose
writes are the `sink_*` verbs (**EXISTS**). Question 2 asks where the name goes.

## How each engine writes

| engine | how |
|---|---|
| SQLite | the vendored library through `db_sqlite` (**EXISTS**), with one prepared `INSERT` reset per row (**PROPOSED**: the driver re-prepares every statement today). `BEGIN IMMEDIATE`, the `CREATE` or `DROP`, the rows, `COMMIT`. A missing file is created only when the transaction opens, after every check that needs no rows, and a failed write that created the file removes it |
| Postgres | the Mojo wire client `db_postgres/wire` (**EXISTS**) plus `COPY ... FROM STDIN (FORMAT binary)` and the binary codecs it needs (**EXISTS**). `BEGIN`, the DDL, the `COPY`, `COMMIT`. A connection lost after `COMMIT` is sent is reported as `DATABASE_COMMIT_UNKNOWN`, never retried |
| MySQL | the read design's MySQL client, with `COM_STMT_PREPARE` and `COM_STMT_EXECUTE` for batched inserts (**PROPOSED**). An append is one transaction. A create or replace fills `_komira_<16 hex digits>` (`ENGINE=InnoDB`) and swaps it in with one `RENAME TABLE` (question 1). A table whose engine is not InnoDB is refused before any row is sent, with `DATABASE_TABLE_NOT_TRANSACTIONAL` |

## Types

komira's logical types are DuckDB's. A column type the target cannot hold is refused by name before
any row is sent, with `DATABASE_TYPE_UNSUPPORTED`, naming the column and the type. On an `"append"` the
value is cast to the existing column's type, read back through the read design's type tables, and a
value that does not cast fails the write and rolls it back.

| komira type | SQLite (declared type, storage) | Postgres | MySQL |
|---|---|---|---|
| `BOOLEAN` | `BIGINT`, integer 0 or 1 | `boolean` | `TINYINT(1)` |
| `TINYINT` to `BIGINT` | `BIGINT`, integer | `smallint`, `integer`, `bigint` | the same name |
| `UTINYINT` to `UINTEGER` | `BIGINT`, integer | the next wider signed type | the `UNSIGNED` type |
| `UBIGINT`, `HUGEINT`, `UHUGEINT` | refused by name | `numeric(20,0)`, refused, refused *(to confirm)* | `BIGINT UNSIGNED`, refused, refused |
| `FLOAT`, `DOUBLE` | `DOUBLE`, real (a `FLOAT` is widened exactly; `NaN` is stored as `NULL`, infinity as `9.0e999`) | `real`, `double precision` | `FLOAT`, `DOUBLE` |
| `DECIMAL(p,s)` | `VARCHAR`, text (`-1.50`) | `numeric(p,s)` | `DECIMAL(p,s)` |
| `VARCHAR`, `BLOB` | `VARCHAR` text, `BLOB` blob | `text`, `bytea` | `LONGTEXT`, `LONGBLOB` |
| `DATE`, `TIME`, `TIMESTAMP` | `VARCHAR`, text as DuckDB casts it (`2026-09-02`, `12:34:56.5`, `2026-09-02 01:02:03.25`) | `date`, `time`, `timestamp` | `DATE`, `TIME(6)`, `DATETIME(6)` |
| `TIMESTAMP WITH TIME ZONE` | `VARCHAR`, text in UTC (`2026-09-02 01:02:03.5+00`) | `timestamptz` | refused |
| `UUID`, `JSON` | `VARCHAR`, text (a komira frame holds both as `VARCHAR`) | `uuid`, `json` | `CHAR(36)`, `JSON` |
| `INTERVAL`, nested types | refused by name | `interval`; nested refused | refused |

The SQLite column is what the pinned DuckDB (1.5.6) writes through its `sqlite` extension, which
`test_sqlite_types_match_duckdb` compares file against file. DuckDB also writes `UBIGINT`, `HUGEINT`,
`UHUGEINT`, `INTERVAL`, `LIST`, `STRUCT`, `MAP`, `TIMETZ` and `ENUM` as `VARCHAR` text. komira writes
none of `UBIGINT`, `HUGEINT`, `UHUGEINT`, `INTERVAL` or a nested type: each is refused by name with
`DATABASE_TYPE_UNSUPPORTED`, as the rule of this section says, and `TIMETZ` and `ENUM` have no komira
type to write.

## Transactions: all rows or none

One write is one transaction on its one target. It returns its count only after the commit succeeds.
Any error before that rolls back, and the table is as it was. The writer is a `Sink`
(`scan_source/sink.mojo`, **EXISTS**) that takes the rows batch by batch. In slice 1 the driver
(`sdk_exec/engine_plan_sink.mojo`, **EXISTS**) runs the plan to one result, as a file write does, and
hands it to the sink in slices, checking for a cancel before each; memory holds the result.
**SPECIFIED:** the engine streams its batches into the sink as they come, so memory holds a batch, not
the result. That is what makes rank 89 a bulk load of a file larger than memory. `if_exists="replace"` on SQLite and
Postgres drops and creates inside the transaction, because their DDL is transactional. On MySQL it uses
the staging swap above.

## The plan

`WireWriteTarget` gains one case, `WireDatabaseTable database = 14`, in the `oneof destination` that the
Iceberg design creates by moving `path = 1` into it beside `iceberg = 10` (**PROPOSED**; 11 to 13 are
held there for topics). Whichever of the two designs lands first creates the oneof. It carries the kind (`SQLITE`, `POSTGRES`, `MYSQL`), the typed
location (a file path, or host, port and database), the TLS mode, the schema and table, the mode
(`CREATE`, `REPLACE`, `APPEND_OR_CREATE`, `DELETE_ROWS_OR_CREATE`) and, for the server kinds, the credential's
name (`WireSourceAccess access`, field 10 of `WireDatabaseTable`: held in the first slice, which writes SQLite
and has no credential, and declared with the Postgres slice, **EXISTS**). It never carries a connection string. An old
reader that skipped the case would run the plan and write nothing, so a plan with this case declares
`format_version` 7 (6 is held by the partitioned file write), and older libraries refuse it by version, as
they do the `path` and `iceberg` cases: the existing exception for write targets. A file target keeps
version 5. The decoder refuses by name a kind other than SQLite or Postgres, a SQLite target with a field
only a server kind has, a Postgres target with a path, an empty host, a port outside 1 to 65535, an empty
database, a TLS mode other than the two, or no credential, and an empty table or an unknown mode. `test_plan_wire_database_target_version` runs the previous release's decoder on the new
bytes (refused by version) and this release's on the previous release's plans. The SQL process emits the same case when it serves `INSERT` or
`CREATE TABLE AS`.

## Errors

The read design's codes and classes apply. A write adds:

| code | when | Python class |
|---|---|---|
| `DATABASE_TABLE_EXISTS` | `if_exists="fail"` on an existing table | `DatabaseError` |
| `DATABASE_COLUMN_MISMATCH` | on append, a frame column the table lacks, or a `NOT NULL` column with no default that the frame does not give | `DatabaseError` |
| `DATABASE_CAST_FAILED` | a value does not cast to the existing column's type | `DatabaseError` |
| `DATABASE_CONSTRAINT_VIOLATED` | the target refused a row (`NOT NULL`, `UNIQUE`, `CHECK`, a foreign key), naming the constraint, never the value | `DatabaseError` |
| `DATABASE_PRIVILEGE_DENIED` | the server refused a privilege the write needs | `DatabaseError` |
| `DATABASE_TABLE_NOT_TRANSACTIONAL` | a MySQL table whose engine is not InnoDB, refused as the read design refuses one for a snapshot | `UnsupportedOperation` |
| `DATABASE_COMMIT_UNKNOWN` | the connection was lost after `COMMIT` was sent | `DatabaseError` |

`DATABASE_TYPE_UNSUPPORTED` is the read design's code, raised here for a type the target cannot hold.

## What must always hold

- **A write goes straight to its target.** No file, no SQLite database and no other database stands
  between the frame and the target. MySQL's create and replace fill a staging table inside the target
  database itself.
- **All rows or none.** Held by `test_sqlite_constraint_violation_at_row_n_rolls_back`,
  `test_pg_write_framing_begin_copy_commit` and `test_write_cancelled_after_first_batch_rolls_back`.
- **The plan holds no connection string**, and no credential value reaches a plan, a message or a log:
  the read design's rule and tests, plus `test_to_sql_plan_has_only_typed_fields`.
- **No SDK holds database code.** Every driver and write is in `libkomira.so`.
- **Every type is checked before the first row is sent.** A type the target cannot hold, a missing
  column and a refused login fail before any row is written.
- **No database text reaches a message.** A message never quotes a row value, a server's own error
  text, a password or a connection string. Held by `test_write_messages_quote_no_value`, which compares
  a constraint error's message by exact equality.
- **TLS is strict by default.** A server write verifies the certificate chain and host name unless the
  connection string's `sslmode` says `require`, and plaintext is refused, as the read design rules.

## How it is tested

SQLite runs on a real file in the test's scratch directory. Postgres and MySQL run against the read
design's in-memory fake servers, which learn `COPY ... FROM STDIN` and prepared inserts. A held
integration target runs the same suites against real servers outside the pull request's check.

| test | proves |
|---|---|
| `test_to_sql_if_exists_modes` (Python, `run/`) | `fail`, `replace`, `append` and `delete_rows` on a SQLite file, read back with the standard library's `sqlite3`, give pandas' table, and the return is the row count; `test_write_database_modes` does the same for polars' three modes |
| `test_to_sql_refuses_by_name` | each connection object, `dtype`, `index_label`, a `method` callable and `engine=` raise `UnsupportedOperation` with the exact message, before any file is created |
| `test_to_sql_plan_has_only_typed_fields` | a `postgresql://` string builds the plan a golden written from typed fields builds; two strings that differ only in the password give the same bytes |
| `test_sqlite_types_match_duckdb` (conformance) | each type's declared type and storage class equal what the pinned DuckDB writes through its `sqlite` extension, a file pinned beside the `iceberg` and `avro` ones the oracle already uses, so the test needs no network |
| `test_sqlite_constraint_violation_at_row_n_rolls_back` | a `NOT NULL` violation on row 1,001 of 2,000 gives `DATABASE_CONSTRAINT_VIOLATED`, leaves the table as it was, and a write that created the file leaves no file |
| `test_write_cancelled_after_first_batch_rolls_back` | a cancel after the first batch (an explicit progress event, not a timer) rolls back |
| `test_pg_write_framing_begin_copy_commit` | the fake records `BEGIN`, the DDL, `COPY`, `COMMIT`, and on an injected error at a row, `ROLLBACK`; a drop after `COMMIT` gives `DATABASE_COMMIT_UNKNOWN` |
| `test_mysql_replace_stages_and_renames` | the fake records the `_komira_` table, the fill and one `RENAME TABLE`; a drop before the rename leaves the target untouched |
| `test_write_messages_quote_no_value` | a constraint error on a row holding a known marker gives a message, compared by exact equality, that names the constraint and not the marker |
| `test_plan_wire_database_target_version` | the previous release's decoder refuses the new case by version, and this release decodes the previous release's plans |

## Order of work

Each slice is one pull request. A slice that changes what a task page can show updates, in the same
pull request, the page, its example and output, its probes and its catalogue entry
([docs/tasks/README.md](../tasks/README.md)). A task is `works` only when it works on SQLite and
Postgres, the engines its page shows. A Postgres form counts once the held integration run has passed.
The task directories are under `python/docs/tasks/`.

1. **SQLite through `to_sql`.** The write target, the sink, the SQLite writer, the types, the errors,
   and `to_sql`, which leaves `_refusals.FRAME`.
   - Probes: `22-read-json-file-write-records-database/probe_native_insert.py` and
     `89-bulk-load-large-file-database/probe_native_attach.py` test SQL forms, which move to
     `python/docs/sql_tasks/22-*/probe_native_insert.sql` and `89-*/probe_native_attach.sql` with their
     `.error.txt` files, and their catalogue `forms.sql` entries become `partial`. Here the two
     examples write with `to_sql`.
   - Status: 21 and 88 go from `gap` to `partial` (SQLite). 22 and 89 stay `partial`. Each of the four
     gains a `probe_postgres.py` whose `to_sql` to a `postgresql://` string fails, with its `.error.txt`
     line, until slice 3. 92 becomes `partial` and stays so.
2. **polars' `write_database`**, where question 2 places it.
3. **Postgres (built):** `COPY` binary, the codecs and the fakes' write side. The
   `probe_postgres.py` files are deleted with their `.error.txt`. 21, 22, 88 and 89 stay `partial`
   and become `works` when the held run passes (22 also waits on komira-ai/komira#2338; 87 needs the
   read design's slices). What the slice decided:
   - `access` is declared as field 10 of `WireDatabaseTable` and carries only the credential's name;
     the plan holds no password. The decoder of a Postgres target refuses an empty host, a port
     outside 1 to 65535, an empty database, a TLS mode other than verify-full and require, a
     missing credential name and an access that sets anything but the credential, each by a named
     token. A SQLite target that sets `access` is refused. The envelope version stays 7.
   - `PgCopyRows` builds the binary `COPY` tuples, and `pg_copy_in_*` in `db_postgres/wire` runs the
     `COPY ... FROM STDIN (FORMAT binary)` as a simple Query. The writer sends the tuples as one
     `CopyData` each time 64 KiB have gathered and at the end of each batch.
   - The transaction is `BEGIN`, the DDL, the `COPY`, `COMMIT`. Any failure before `COMMIT` is sent
     aborts an open `COPY` with `CopyFail`, sends `ROLLBACK` and closes; a writer dropped before
     its commit does the same. A failure after `COMMIT` was sent that is not a server refusal is
     `DATABASE_COMMIT_UNKNOWN`: the writer sends `COMMIT` once and never reconnects.
   - An append to an existing table casts each frame column to the table column's type before any
     row is sent (`DATABASE_CAST_FAILED` otherwise), and a value that does not fit is refused at
     its row with the column, the row's number and the types, never the value.
   - A server's refusal is shown as its SQLSTATE, the constraint name and the column name, never
     the server's own message text, which can hold a row's value.
   - `TIMESTAMP_NS` and the other types Postgres cannot hold losslessly are refused by name with
     `DATABASE_TYPE_UNSUPPORTED` before the connection is made.
   - The held run is `db_source_postgres_write_integration`
     (`src/db_source_postgres/integration/pg_write_integration.mojo`): a program that takes the
     server's host, port, database, user, a password file, the TLS mode and a schema as flags,
     writes every CREATE type in each mode, reads the table back and checks the values, checks that a
     `NOT NULL` violation rolls back, drops its tables, and prints `PASS` or `FAIL` lines. It runs
     outside the pull request's check, against a server the owner names.
4. **MySQL:** prepared inserts and the staging swap (question 1).

`90-keep-history-changing-rows/probe_native_update.py` is an `UPDATE`, which no frame spells. It moves
to the SQL process with ranks 85 and 90.

## Questions for the owner

Already ruled, and written in: the frame-only shape; connection strings parsed in the Python SDK; the
TLS mode and `uri.<16 hex digits>` as the read design defines them; `DatabaseError` also a `ValueError`;
no DuckDB file; every driver inside `libkomira.so`.

1. **MySQL's create and replace through a staging table.** MySQL cannot create a table inside a
   transaction, so `if_exists="fail"` or `"replace"` either fills `_komira_<16 hex digits>` and renames
   it in one `RENAME TABLE`, or is refused on MySQL. Recommendation: stage and rename. It is the only
   way those modes stay all or none there, and a crash leaves a staging table, never a half-written
   target.
2. **Where polars' `write_database` lives.** polars has it on the eager `DataFrame` only; `komira.pl` has
   only the `LazyFrame`. Recommendation: serve `LazyFrame.write_database` with polars' arguments,
   running the plan as the `sink_*` verbs do. It is the same exception the read design makes for
   `read_database` returning a `LazyFrame`. The alternative is no polars write until `komira.pl` has an
   eager frame.
3. **A connection string as `to_sql`'s `con`.** pandas documents a `str` for `read_sql`'s `con`, not for
   `to_sql`'s *(to confirm against pandas 3.0.6)*. Recommendation: accept it, as the read design does
   for every reader, so that one string names the database for a read and a write. If pandas refuses a
   `str` there, this is a komira extension, and this question is its yes.
4. **The TypeScript and Mojo spellings.** pandas and polars have none. Recommendation: the read design's
   answer, pandas' name in each language's casing (`toSql` in TypeScript, `to_sql` in Mojo) when each
   SDK's frame surface lands. Until a yes, the write is Python only.
5. **The names this design adds** to the read design's table: the write codes of [Errors](#errors),
   the staging name `_komira_<16 hex digits>` (question 1), and `LazyFrame.write_database`
   (question 2). Recommendation: approve them. Every other name is pandas' or polars'.
