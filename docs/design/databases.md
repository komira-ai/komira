# Databases: a backend-neutral store interface, SQLite and Postgres

## What is it for, and what is out of scope?

Services keep durable state in tables, such as job queues, sessions and deployment records. `db` lets a store be written once, as Mojo code generic over the `Database` trait, so that the backend can change without changing the store. The store calls ten structured operations: get, put, delete, query, locked query, compare-and-swap update, delete by filter, conditional create (on one column or several) and claim. The arguments are value types, never SQL text. A SQL driver renders each operation as SQL, and a backend with no SQL implements the operation with its own primitives.

This doc governs two libraries:

- `db` (`src/db`): the `Database` and `SqlDatabase` traits, the operation value types and their shared SQL rendering, the `DbStorable` row-type contract and `Store`, `MigrationRunner`, the generic `Pool`, and the value carriers. It holds no driver and depends on neither backend.
- `db_postgres` (`src/db_postgres`): the Postgres driver, `PgDatabase` and `PgPool`, and its wire client under `wire/`: a Postgres client for wire protocol version 3. It does SSLRequest and TLS, SCRAM-SHA-256, the extended query protocol with a binary codec, poll-shaped query and transaction operations, and a poll-shaped binary COPY reader for reading a table or a query result into a frame. It depends on `db`.
- `db_sqlite` (`src/db_sqlite`): the SQLite driver, `SqliteDatabase`, and the read-only `SqliteTableReader`, which reads a table or a query result into Arrow record batches, both over `libsqlite3`. It depends on `db`, `arrow` and `datetime`.

Out of scope:

- Drivers for backends other than SQLite and Postgres. The traits are written so that a document or key-value backend can conform, but no such driver is in this tree.
- The async runtime that supplies the reactor every I/O method takes, and the HTTP client that supplies the s2n TLS wrapper `db_postgres` uses: `async_rt` and `komira_http`.
- The primitives behind SCRAM: [crypto and TLS](crypto_and_tls.md#which-primitives-does-crypto-provide).
- Code generation of row types. The generator lives under `tools/build/proto-codegen` (`emit_dbstorable.rs`), not in `db`. No checked-in `src/` type conforms to `DbStorable` yet, and no `db` test exercises a conformer.

## How does it work?

A row type describes a table. A store generic over `DB: Database` calls the ten operations, and the bound driver carries them out.

```
row type (DbStorable) ─► store generic over [DB: Database] ──► begin/commit/rollback + ten structured ops
   ├─ SqliteDatabase ─┐ SqlDatabase: sql_neutral_ops renders SQL ──► db_sqlite/ffi.mojo ──► libsqlite3
   └─ PgDatabase ─────┘                                          ──► db_postgres/wire ──► TLS ──► Postgres
```

Every I/O method of the two traits takes the caller's reactor, `mut reactor: Reactor[RT.Sink]`, for a runtime `RT` the caller chooses. The Postgres client parks its socket I/O on that reactor. `SqliteDatabase` calls `libsqlite3` synchronously on the caller's thread and ignores the reactor.

### What operations does the Database trait provide?

`Database` (`database.mojo`) has three transaction verbs, `begin`, `commit` and `rollback`, and ten structured operations:

| Operation | Effect | SQL rendering |
|---|---|---|
| `get_by_key` | one row by a key column | `SELECT ... WHERE k = $1` |
| `put` | write one row | `INSERT INTO ... VALUES (...)` |
| `delete_by_key` | delete rows by a key column | `DELETE ... WHERE k = $1` |
| `query_rows` | filter, order and limit | `SELECT ... [WHERE] [ORDER BY] [LIMIT]` |
| `query_rows_locked` | `query_rows` with a skip-locked row lock | adds `FOR UPDATE SKIP LOCKED` on Postgres only |
| `conditional_update` | compare-and-swap update; returns rows affected, 0 when the guard fails | `UPDATE ... SET ... WHERE <guard>` |
| `delete_where` | delete by filter | `DELETE ... WHERE <filter>` |
| `create_if_absent` | insert unless a row has this unique value; `True` if this call inserted | `INSERT ... ON CONFLICT (c) DO NOTHING RETURNING c` |
| `create_if_absent_composite` | the same, keyed on several columns | `ON CONFLICT (c1, c2, ...)` |
| `claim_rows` | move up to `n` rows from one phase to another and return them | the driver's `claim_pending` |

The arguments are value types from `neutral_ops.mojo`. `Pred` is one comparison of ten kinds: equal, not equal, less than, at most, at least, is null, is not null, JSON key equals, IN, and array contains. `Filter` joins predicates with AND or OR. `Order` is one sort key. `DbColVal` is one SET term: a bound value, a `COALESCE` partial update, or a raw SQL expression. `PodNameMinter` carries the prefix of the per-row placement name that `claim_rows` writes.

`SqlDatabase(Database)` adds what only a relational backend has. It has `execute`, `query`, `query_opt` and `query_one` over SQL text, `claim_pending`, and three static members: `dialect()`, a tag that is `"pg"` for `PgDatabase` and `"sqlite"` for `SqliteDatabase`; `placeholder(i)`, which returns `$N` or `?N`; and `now_expr()`. `Store`, `MigrationRunner` and `DbStorable.insert_sql` are bound on `SqlDatabase`. Code that needs only the ten operations binds on `Database`, so it can run on any backend that conforms.

### How does a queue claim its next due row?

`DueQueue` (`due_claim.mojo`) reads a table as a queue: an outbox, a retry list. Three columns carry the queue: the key, a due time in INT8 microseconds since the epoch, and an INT8 version. A row is due when its due time is at or before the caller's `now`; a NULL due time is not queued, and no claim reads it.

- **`claim_next(db, reactor, now_us, lease_us)`** reads up to `DUE_CLAIM_CANDIDATES` (8) due rows, earliest due first (`query_rows`: `due <= now ORDER BY due LIMIT 8`). It tries them in that order with one `conditional_update` each, `SET due = now + lease, version = version + 1 WHERE key = k AND version = v`. The first update that changes a row wins it. An update that changes nothing lost that row to another claimant, and the claim moves to the next candidate. It answers a `DueClaim` (the key, the version it wrote, the lease end, the row as read), or None when nothing is due or other claimants won every candidate.
- **The lease is the due column.** A claim moves the row's due time to the end of its lease, so a row under a live lease is not due. Once the lease has lapsed, the next claim takes the row again. A crashed claimant costs its row one lease, and no reaper is needed.
- **`release(db, reactor, claim, updates, next_due_us)`** applies the caller's updates, sets the due time to `next_due_us` (a retry) or NULL (finished), and bumps the version, guarded on the claim's version. It answers False and changes nothing when the row was claimed or released again since, which is a stale claim whose lease lapsed.

The claim uses only the neutral operations, so it runs on every backend. Each read is one range predicate on the due column ordered by the same column, and each guard is two equalities. Both shapes are inside what the Firestore driver evaluates without a composite index. Ties in due time are taken in the order the backend returns them. `now` is the caller's, never read from a clock, so tests pass it in.

### How does a struct become a row type?

`DbStorable` (`db_storable.mojo`) is the contract a row type implements: the comptime members `TABLE` and `PK`, and `column_names()`, `column_types()`, `create_table_ddl()`, `insert_sql[D: SqlDatabase]()`, `to_row()` and `from_row(row, col_index)`. `db` declares the contract and writes none of the bodies. `DbSchema` (`db_schema.mojo`) is the smaller contract of a table that carries only DDL, in a Postgres and a SQLite spelling.

`DbValue` (`db_value.mojo`) is the value every driver binds. It holds a logical type tag from a closed set of eleven (`LOGICAL_UUID` to `LOGICAL_TEXT_ARRAY`), a null flag, and one canonical text field. `DbRow` (`db_row.mojo`) holds one result row in the same form and decodes it with typed getters such as `get_int8`, `get_uuid` and `get_timestamptz`, and optional variants of some. `Store[DB: SqlDatabase]` runs a row type's `insert_sql` and decodes rows with `T.from_row`. A nested protobuf field is stored as one JSON column, and `proto_json.mojo` converts maps and nested messages to and from that text.

### How do the SQL drivers render the operations?

`sql_neutral_ops.mojo` renders each operation once, in `sql_op_*` and `render_*` functions generic over `DB: SqlDatabase`, and each SQL driver's operation calls one of them. The renderer branches on `DB.dialect()` where backends differ:

- `query_rows_locked` appends `FOR UPDATE SKIP LOCKED` only when the dialect is `"pg"`.
- `query_rows` evaluates in Mojo an array-contains predicate on every dialect but `"pg"`, which pushes it down as `<val> = ANY(<col>)`, and a JSON-key predicate on `"pgstore"`, whose executor has neither `->>` nor `json_extract`. It then drops the SQL `LIMIT` and applies the limit after filtering, so that the count is right. An AND filter pushes its other predicates and keeps a row only if every predicate evaluated in Mojo holds. An OR filter made only of such predicates pushes no `WHERE` and keeps a row if any holds; an OR filter that mixes them with predicates pushed into SQL raises, because a row matching only the Mojo half is never loaded.
- `render_where` raises on an array-contains predicate for any dialect but `"pg"` and on a JSON-key predicate for any dialect but `"pg"` and `"sqlite"`, so `delete_where`, `conditional_update` and `query_rows_locked` refuse them there. An empty `in_list` or `in_literals` renders `1 = 0` (it matches no row), since `col IN ()` is not valid Postgres.
- A `DbColVal` with a `kind` other than bind, coalesce or raw expression is refused by its three-argument constructor and by the SET renderers of `conditional_update` and `claim_rows`.
- `create_if_absent` renders `ON CONFLICT ... DO NOTHING RETURNING` for `"pg"` and `"sqlite"`.

The renderer also has arms for a third dialect tag, `"pgstore"`, for a driver that is not part of this tree.

`sql_op_claim_rows` renders the extra SET terms: the placement name, the `extra` terms, a version bump and the `now_cols` stamps. It then calls the driver's `claim_pending`, which prepends the phase change. `claim_pending` selects rows by `<phase_col> = <from phase>` in `created_at` order and takes the primary key as `id`; the `filter` and `order` that `claim_rows` receives are ignored (see limits). `PgDatabase.claim_pending` is one `UPDATE ... WHERE id IN (SELECT ... FOR UPDATE SKIP LOCKED) RETURNING *` statement. `SqliteDatabase.claim_pending` serializes writers with `BEGIN IMMEDIATE`, runs the same `UPDATE ... RETURNING *` without the lock hint, then commits, and rolls back on an error. The placement name is `derive_pod_name(prefix, id)`: the prefix, a hyphen, and the last twelve characters of the row's id, lowercased. The SQL renders it server-side as `CONCAT(prefix, '-', RIGHT(id::text, 12))` on Postgres and as a `lower(substr(hex(id), 21, 12))` expression on SQLite, and it binds no parameter.

Table names, column names and phase values are spliced into the SQL text. Only `DbValue` arguments are bound as parameters.

### How does the SQLite driver work?

`SqliteDatabase` owns one `sqlite3*` connection to a file or to `":memory:"`. `ffi.mojo` in `db_sqlite` declares the C functions with `external_call`, and only `sqlite_driver.mojo`, `table_reader.mojo`, `reader_statement.mojo` and `reader_support.mojo` import it. `db_sqlite` depends on `//third_party/sqlite:sqlite3`, the SQLite amalgamation built from a sha256-pinned archive with extension loading compiled out, so a binary that reaches the driver links SQLite statically and needs no system `libsqlite3`. (A bare `-lsqlite3` flag did not link on the farm: the hermetic zig link searched no library path.) Values bind natively: a UUID as a 16-byte blob, integers and timestamps as integers, bytes as a blob, and everything else, including a text array in its `{a,b,c}` literal form, as text. Results are rendered back to `DbRow`'s canonical text by storage class, and a 16-byte blob is read as a UUID. Every call runs synchronously on the caller's thread. `begin` issues `BEGIN IMMEDIATE`. `arm_for_concurrent_use` sets a busy timeout through the C API, then sets WAL mode, then reads both settings back and raises if either did not take. Only the reader's tests call it.

### How does the SQLite reader read a table?

`SqliteTableReader` (`table_reader.mojo`) is the read path of [database sources](database_source.md#sqlite-through-the-library-not-the-file). Its constructor takes a path, exactly one of `table=` or `query=`, `columns=` (a table only: the columns read, in that order, with a name that is not a column of the table `DATABASE_SCHEMA_CHANGED`), `where=` (a table only: `SqliteCondition`s, of which the exact ones are written into the SELECT's WHERE with each value bound to a `?n`, and the rest left out; `sqlite_condition.mojo` holds the rule), `args=` (a query only: the values bound to its `?` placeholders, their count checked against the statement's), `limit=` (at most that many rows, written into a table read as `LIMIT n`; 0 never steps the statement), `partition=` (a query only: a `SqlitePartition` that reads the query in ranges of an integer column, below), `batch_rows` and `busy_timeout_ms`. `sql()` is a table read's SELECT, or the query as given. `schema()` is the columns read and `source_schema()` every column of the table. It refuses a path that starts with `file:` (`DATABASE_LOCATION_REFUSED`) and a path with no file (`STORAGE_NOT_FOUND`), then opens the file with `SQLITE_OPEN_READONLY` alone: never `CREATE`, so a read never creates a file, and never `URI`. A table name is looked up in `sqlite_schema` among tables and views, ignoring ASCII case as SQLite matches names (`DATABASE_TABLE_NOT_FOUND` when none matches), and read with `SELECT *`. A query must hold exactly one statement and return a result set (`DATABASE_QUERY_NOT_ONE_RESULT`). The prepared statement fixes the schema before any row is read: each column's type comes from `sqlite3_column_decltype` by the first matching row of the [SQLite type table](database_source.md#sqlite), and an expression, which has no declared type, reads as BLOB. `next_batch` steps up to `batch_rows` rows into Arrow builders, checking each value's storage class against its column (`DATABASE_VALUE_TYPE_MISMATCH`, naming the column, its declared type and the class, never the value), reading REAL through `sqlite3_column_double`, parsing DATE and TIMESTAMP text (`DATABASE_VALUE_UNREPRESENTABLE`), and reading a BOOLEAN column's integer 0 or 1 as false or true (any other integer `DATABASE_VALUE_UNREPRESENTABLE`, naming the column and the row). Unlike the driver, it reads a 16-byte blob as bytes. The reader runs one statement, whose read transaction SQLite holds from its first step until it is finalized, so all of a reader's batches are one snapshot. With `partition=`, the column must be a column of the result whose declared type reads as BIGINT and the query must prepare inside `SELECT * FROM (...) AS p` (`DATABASE_PARTITION_UNSUPPORTED` otherwise, checked when the reader is made); the reader then steps a pin statement (`SELECT count(*) FROM sqlite_schema`) to its one row and leaves it unfinished, which keeps the connection's read transaction open, reads the column's MIN and MAX when no range was given, runs one statement per range in order (the first range also reads NULLs, the first and last are open-ended), and finalizes the pin after the last range, at the limit, on a failed step or value, or when the reader is destroyed, so every range reads one snapshot. The rows come range by range, so a query's `ORDER BY` holds within a range only. A failed prepare or step is named by its extended result code: a lock past the busy timeout is `DATABASE_BUSY`, a file of another format `DATABASE_FILE_NOT_A_DATABASE`, a WAL database whose `-shm` file is missing and cannot be created `STORAGE_ACCESS_DENIED` (never read as `immutable`), and any other code `DATABASE_SERVER_ERROR` with the code. No message carries SQLite's error text. The handles live in private structs that finalize and close them exactly once, and the public surface holds no pointer.

### How does the Postgres client connect and run a query?

`PgConnection.connect` (`db_postgres/wire/connection.mojo`) opens TCP on the caller's reactor and sends an SSLRequest (none under `disable`, which runs the session in plaintext). On an `'S'` reply, `pg_reactor_connect` (`pg_tls.mojo`) runs a TLS handshake under s2n's `default_tls13` policy, through the s2n client in `komira_http`, in the `PgConfig`'s `tls` mode: `verify-full` (the default) checks the server's certificate chain against the trust store and its host name against the configured host, and a certificate that fails is `DATABASE_TLS_VERIFY_FAILED`; `require` and `prefer` encrypt without the check. Under `prefer` an `'N'` reply goes on in plaintext on the same socket; under the other modes it is refused. The connection then sends a StartupMessage (with `client_encoding` `UTF8`) and completes SCRAM-SHA-256 (`scram.mojo`). A server that asks for an MD5 or a cleartext password is refused by name, `DATABASE_AUTH_METHOD_UNSUPPORTED` with `method=md5` or `method=cleartext`. The startup's tail keeps the server's BackendKeyData as a `PgCancelKey`. The client nonce is 24 bytes from the system CSPRNG, base64-encoded, and the server nonce must start with it. The client proof uses PBKDF2-HMAC-SHA-256, and the server signature is compared in constant time. A server that refuses TLS under a mode that encrypts (`DATABASE_TLS_REQUIRED`), answers the startup with anything other than an SASL request, or sends a wrong signature makes `connect` raise.

`PgDatabase.execute` and `query` run each statement through the extended protocol. `prepare` sends Parse and Describe, `execute_prepared` or `query_prepared` sends Bind, Execute and Sync, and `close_prepared` closes the statement, all on each call. Bind sends every parameter in binary format and requests every result column in binary, and the codec covers ten type OIDs (`pg_types.mojo`): BOOL, BYTEA, INT4, INT8, TEXT, VARCHAR, UUID, JSONB, TIMESTAMPTZ and TEXT[]. Parse declares no parameter types, so the server infers each `$N` type from the statement. `_oid_for_logical` maps each logical type to one of the ten, and tags a float or text value TEXT. `_render_pg_cell` decodes the ten and returns any other column's raw binary body as text (see limits). `begin`, `commit` and `rollback` run `BEGIN`, `COMMIT` and `ROLLBACK` through the simple-query path.

Two operations serve handlers that must not block a worker. `PgQueryOp` (`pg_query_op.mojo`) runs one Bind, Execute and Sync round trip on a prepared statement as a start, poll and take state machine, with a framing cursor that resumes a message split across reads. `PgTxAsyncOp` (`pg_tx_op.mojo`) runs `BEGIN`, an ordered list of steps and `COMMIT` on one connection it owns, and switches to `ROLLBACK` on the first error. `PgDatabase.into_conn` moves the connection out of the driver for them.

### How does the Postgres client read a table or a query result?

The database sources ([database_source.md](database_source.md)) read through three functions of `db_postgres.wire`. `pg_describe_columns` (`pg_copy_op.mojo`) sends Parse and Describe for the SELECT on the unnamed statement and returns its columns with their type modifiers; `pg_copy_columns` (`pg_copy_types.mojo`) maps each type OID to the type it reads as, a numeric of precision 38 or less to DECIMAL and any other numeric to DOUBLE, and refuses an unmapped OID by name (`DATABASE_TYPE_UNSUPPORTED`) before any row is read. `PgCopyOutOp` then sends `COPY (SELECT ...) TO STDOUT (FORMAT binary)` and reads its answer as a start, poll and take state machine over a connection it owns. Its `PgCopyFrame` (`pg_copy_frame.mojo`) checks the binary COPY header (a critical flag bit is `DATABASE_PROTOCOL_UNSUPPORTED`), decodes each field with the decoder of its column's type, and fills `PgCopyBatch`es of a set number of rows, so the reader never holds the whole result. A malformed COPY (`STORAGE_MALFORMED`), a value its column's type cannot hold (`DATABASE_VALUE_UNREPRESENTABLE`, such as a numeric NaN read as DECIMAL or a date outside DuckDB's range) and a connection that ends mid-COPY (`DATABASE_TRANSPORT`) close the connection; a server error (`DATABASE_SERVER_ERROR` with its SQLSTATE) leaves it at ReadyForQuery. `pg_cancel` sends a CancelRequest with the session's `PgCancelKey` on a connection of its own, in the same TLS mode.

### How are connection pools and migrations handled?

`Pool[T: PooledResource]` (`pool.mojo`) opens `size` resources up front from one `Config` through `T.pooled_connect`, holds them in a `Slab[Optional[T]]`, and leases them by index. A resource conforms by supplying a `Config` type, `pooled_connect` and `close`; the pool never touches its query surface. `checkout` returns the lowest free slot or raises when all are in use, `take` and `give_back` move a resource out and back, and `vacate` and `restore` move it out while the lease stays held, leaving `None` in the slot, with no reconnect. `connects_made()` counts full connection establishments, and `discard` marks a slot dead. The pool is single-threaded: a multi-threaded pool would block on a condition variable where this one raises. `PgPool` (`pg_pool.mojo`) wraps a `Pool[PgDatabase]` with Postgres-named methods; `PgPool.connect[RT](reactor, config, size)` opens its connections on its caller's reactor, and `PgDatabase.pooled_connect`, which has no reactor, raises.

`MigrationRunner[DB: SqlDatabase]` (`migration.mojo`) creates its ledger table and reads the names of the steps already applied. It applies each `Migration` whose name is absent, in version order, inside one transaction that rolls back on any error. It raises before the transaction opens when two steps share a version or one name carries two statements. `check_drift` compares a `DbStorable` row type's columns with the live table.

## Why is it built this way?

### Why is SQL text kept off the base trait?

**Decision.** `Database` carries no SQL strings. SQL text, the dialect helpers and the SQL claim live on `SqlDatabase`.

**Because.** A document or key-value backend has no SQL string to run. With the split, such a backend conforms to `Database` with its own primitives, and one store source can run on every backend that conforms.

**Alternatives weighed.**

- One SQL trait for every backend: a document driver would need an invented SQL dialect, or would leave most of the trait unimplemented.

**Revisit if.** A backend needs an address the ten operations cannot express, such as a sort key.

### Why does the SQLite driver begin with BEGIN IMMEDIATE?

**Decision.** `SqliteDatabase.begin` issues `BEGIN IMMEDIATE`, never a bare `BEGIN`.

**Because.** A bare `BEGIN` is deferred: a transaction that reads before it writes must upgrade from reader to writer. In WAL mode, if another connection committed in between, the upgrade returns `SQLITE_BUSY_SNAPSHOT` at once, without calling the busy handler. So a deferred writer fails on the first concurrent commit however long its busy timeout is. `BEGIN IMMEDIATE` takes the write lock first, so contention becomes a lock wait once a busy timeout is armed with `arm_for_concurrent_use`.

**Alternatives weighed.**

- A bare `BEGIN` with a longer busy timeout: SQLite does not consult the timeout for a stale snapshot, so it fails the same way.

**Revisit if.** A read-only transaction path is added, which would not need the write lock.

### Why is a raw SQL expression classified in the neutral layer?

**Decision.** `classify_raw_expr` (`neutral_ops.mojo`) accepts a closed set of raw expressions for a backend that has no SQL evaluator: `<col> + 1`, `true`, `false`, `null` and a signed decimal integer. `raw_expr_refusal` is the one refusal sentence for anything else.

**Because.** A SQL server evaluates a raw expression, but a document backend must recognize it. A backend that skips a term it cannot read is indistinguishable from one that applied it: a `revoked = true` term would be dropped, the compare-and-swap would commit with a non-zero rows-affected count, and the flag would never change. Refusing names the column and the expression.

**Alternatives weighed.**

- A recognizer in each driver: this is how a dropped write happens.
- Parsing quoted SQL string literals in the neutral layer: `DbColVal.bind` already sets a string column, so a second text encoder would serve no caller.

**Revisit if.** A caller needs a raw expression outside the set. `DbColVal.bind` serves it, or the set grows in `classify_raw_expr` for every backend at once.

### Why does the migration ledger key on the step name?

**Decision.** `MigrationRunner.run` applies the steps whose names are missing from the ledger, not the steps above the highest applied version.

**Because.** Migration chains are assembled from separately written chains and renumbered, so adding or removing a step shifts every later step's version. Under a version watermark, a step that lands at or below an existing database's watermark is skipped without error. A fresh database still applies every step, so the tests stay green.

**Alternatives weighed.**

- A committed file of (version, name) pairs: it turns a renumber into a diff, but the live database still skips the step.
- Forbidding edits in the middle of a chain: a convention that cannot survive removing a chain.

**Revisit if.** A step has to be applied again under a name the ledger already holds.

### Why does the Postgres client support only SCRAM, TLS and ten types?

**Decision.** the `db_postgres` wire client requires TLS unless its mode is `prefer` or `disable`, authenticates only with SCRAM-SHA-256, and binds and decodes a closed set of ten type OIDs in binary format.

**Because.** Binary format makes each type a fixed-width or raw-byte codec, with no text parsing and no ambiguity in timestamps. A server that offers only another authentication method fails loudly.

**Alternatives weighed.**

- Text format: a second parse path and the server's text-parse ambiguity for timestamps.
- A general type system (ranges, enums, composite types), LISTEN/NOTIFY and other authentication methods: the client was scoped to what its tables and queries use. The binary COPY reader decodes its own set of types, the database source's (NUMERIC among them); it reads and never binds them.

**Revisit if.** A consumer needs a type outside the set, or a server without SCRAM.

## What must always hold?

- **`conditional_update` returns 0, not an error, when the guard fails.** Stores turn 0 into their own concurrent-modification error. Nothing in this tree tests it.
- **A backend without a SQL evaluator never drops a raw-expression term it cannot evaluate.** `classify_raw_expr` marks it unevaluable and the driver raises `raw_expr_refusal`. Nothing in this tree tests it, and no driver in this tree calls it.
- **The Postgres client checks the server's SCRAM signature.** `connect` raises when `verify_server_signature` fails. `test_scram_and_pgwire` tests the RFC 7677 exchange and the nonce generator. No test drives `connect` against a wrong signature. `test_pg_tls_and_auth` tests that an `N` answer to SSLRequest, an MD5 request and a cleartext request are refused.
- **Each driver owns its connection by value.** `PgDatabase(conn^)` moves a connection in and `into_conn` moves it out. `SqliteDatabase` holds its `sqlite3*` handle privately and passes it only to `libsqlite3`. Enforced by the move-only types.
- **A pool never holds a resource across an idle park, and reuse does not reconnect.** Enforced by `test_no_resource_held_across_idle_park_generic` and `test_reacquire_does_not_reconnect_generic`, which read `connects_made()`.

## Where is the code?

| File | Holds | Key types and functions |
|---|---|---|
| `src/db/src/db/database.mojo` | the two traits | `Database`, `SqlDatabase` |
| `src/db/src/db/db_storable.mojo`, `db_schema.mojo` | the row-type contracts and the typed store | `DbStorable`, `DbSchema`, `Store` |
| `src/db/src/db/neutral_ops.mojo` | operation value types | `Pred`, `Filter`, `Order`, `DbColVal`, `classify_raw_expr`, `derive_pod_name` |
| `src/db/src/db/due_claim.mojo` | the claim of the next due row under a lease, and its compare-and-set release | `DueQueue`, `DueClaim`, `DUE_CLAIM_CANDIDATES` |
| `src/db/src/db/sql_neutral_ops.mojo`, `sql_claim_ops.mojo` | SQL rendering of the ten operations (the claim in `sql_claim_ops.mojo`, re-exported) | `sql_op_query_rows`, `sql_op_claim_rows`, `render_where` |
| `src/db/src/db/db_value.mojo`, `db_row.mojo`, `db_uuid.mojo`, `timestamptz.mojo`, `proto_json.mojo` | values, rows and nested-field JSON | `DbValue`, `DbRow`, `DbRows`, `Uuid`, `Timestamptz`, `to_proto_json` |
| `src/db_sqlite/src/db_sqlite/sqlite_driver.mojo`, `ffi.mojo` | the SQLite driver | `SqliteDatabase` |
| `src/db_sqlite/src/db_sqlite/table_reader.mojo` | the read-only read of a SQLite table or query into Arrow batches | `SqliteTableReader` |
| `src/db_sqlite/src/db_sqlite/sqlite_arg.mojo` | one value bound to a query parameter | `SqliteArg` |
| `src/db_sqlite/src/db_sqlite/sqlite_condition.mojo` | one condition a table read may write into its WHERE, and the rule that writes only the exact ones | `SqliteCondition`, `SQLITE_OP_EQ` and the other ops, `SQLITE_PUSHED_CONDITIONS_MAX`, `SQLITE_PUSHED_VALUES_MAX` |
| `src/db_sqlite/src/db_sqlite/reader_statement.mojo` | the connection and statement of `SqliteTableReader`: the read-only open, the one-statement prepare, the binding of arguments | none (internal to the package) |
| `src/db_sqlite/src/db_sqlite/reader_support.mojo` | the private helpers of `SqliteTableReader` (declared-type kinds, column values, parsers) | none (internal to the package) |
| `src/db_postgres/pg_driver.mojo`, `pg_pool.mojo` | the Postgres driver and its pool | `PgDatabase`, `PgPool` |
| `src/db/src/db/pool.mojo` | the generic pool | `Pool`, `PooledResource` |
| `src/db/src/db/migration.mojo` | migrations | `MigrationRunner`, `Migration` |
| `src/db_postgres/wire/connection.mojo`, `pg_tls.mojo`, `scram.mojo`, `pgwire.mojo` | connect, TLS, SCRAM, framing | `PgConfig`, `PgConnection`, `pg_reactor_connect`, `verify_server_signature` |
| `src/db_postgres/wire/pg_config.mojo`, `pg_statement.mojo` | connection parameters, TLS modes, refusal messages, the cancel key; prepared statements | `PgConfig`, `PgTlsMode`, `PgSite`, `PgCancelKey`, `PreparedStatement` |
| `src/db_postgres/wire/pg_copy_types.mojo`, `pg_copy_frame.mojo`, `pg_copy_op.mojo` | the binary COPY reader: type mapping and decoders, framing and batches, the operation, describe and cancel | `pg_copy_columns`, `PgCopyFrame`, `PgCopyBatch`, `PgCopyOutOp`, `pg_describe_columns`, `pg_cancel` |
| `src/db_postgres/wire/pg_types.mojo`, `pg_binary.mojo`, `pg_query_op.mojo`, `pg_tx_op.mojo` | types, binary codec, poll-shaped operations | `PgValue`, `PgRow`, `PgQueryOp`, `PgTxAsyncOp` |

Entry points:

- **Public API:** `Database` and `SqlDatabase` in `src/db/src/db/database.mojo`: a store is generic over one of them. A caller builds a driver, such as `SqliteDatabase(path)` or `PgDatabase.connect[RT](reactor, config)`, and passes it to the store. `SqliteTableReader(path, table=..., batch_rows=..., busy_timeout_ms=...)` reads a SQLite table into Arrow batches.
- **Execution starts at:** the driver's operation method, for example `PgDatabase.query_rows`, which calls `sql_op_query_rows` and then `PgConnection.query_prepared`.

## How is it tested?

Each library lists its test files in `test_srcs` in its `BUCK` file, so building the library runs them (see [the `test_srcs` gate](../../tools/build/mojo/README.md#libraries-and-the-test_srcs-gate)).

| Test | Covers |
|---|---|
| `src/db/tests/test_generic_pool_non_pg`, `test_h1_keepalive_pooled_conn` | `Pool` over a mock resource and over HTTP/1 keep-alive connections: eager connect, no resource held across an idle park, no reconnect on reuse, an abandoned frame returning its resource, and a dead connection discarded and redialed |
| `src/db/tests/test_due_claim` | `DueQueue` over a recording database in the Postgres and SQLite dialects: the exact read and guarded updates, the earliest due row claimed first, a lost update moving on to the next row, a claimant that loses every row getting None, a stale release changing nothing, a release with and without a next due time, an integer key bound as an integer, and the refusals (a lease that is not positive or overflows, a NULL key or version, an update of the due or version column) |
| `src/tests/conformance/komira_db_conformance` (`due_checks.mojo`) | `DueQueue` against a real SQLite database and the Firestore driver over its mock: claims in due order that skip a row due later and a NULL row, a live lease that is not claimable and a lapsed one that is, two claimants of one row where one wins, and a stale release that changes nothing. The Postgres target compiles these checks but does not run them without a server |
| `src/db_postgres/tests/test_scram_and_pgwire`, `test_binary_codec`, `test_pgrow_accumulation` | the RFC 7677 SCRAM vector, PBKDF2, the CSPRNG nonce, message framing and parsing, the binary codec, row accumulation |
| `src/db_postgres/tests/test_pg_copy_frame`, `test_pg_copy_op`, `test_pg_copy_types` | the binary COPY reader: every mapped type's decoder at its boundaries (integer limits, numeric of 38 and 39 digits, NaN and the infinities, DuckDB's date and timestamp ranges), the header's critical flag, a wrong field count and other malformed COPY bytes, an unmapped OID, batches, a reset mid-COPY, a server error, describe and the CancelRequest bytes, over a loopback TLS session |
| `src/db_postgres/tests/test_pg_query_op_poll`, `test_pg_tx_op_sequence`, `test_dns_resolve_pg_host` | the poll-shaped query and transaction operations, host name resolution |
| `src/db_postgres/tests/test_pg_plaintext` | sessions without TLS against a fake server in a forked child on a loopback port: `disable` opening a session with no SSLRequest, `prefer` going on in plaintext after `N` and over TLS after `S`, a failed handshake after `S` not retried in plaintext, `N` refused under `require` and any other answer under `prefer`, the modes' names and `tls=<mode>` in messages, and the plaintext stream's send, receive, would-block, end of stream and socket errors |
| `src/db_postgres/tests/test_pg_tls_and_auth` | the TLS modes (`verify-full` refusing an untrusted certificate, `require` completing), a reset during the handshake, the SSLRequest answer under the modes that encrypt, and the refusal of MD5 and cleartext passwords |
| `src/db_sqlite/tests/test_dbstorable_sqlite_crud` (a standalone `mojo_test`, `:test_dbstorable_sqlite_crud`) | a `.proto` through `mojo_db_proto_library` to a generated `DbStorable`, stored through `Store[SqliteDatabase]` on an in-memory database: the generated `column_types()`, DDL, INSERT, `to_row` and `from_row` for each column kind except float, nested message, repeated enum or message, and serial (`tests/records.proto` says why), NULL and present optional columns, a renamed column, the DEFAULT, UNIQUE, PRIMARY KEY and NOT NULL constraints, get by key, update, list and delete; and `put`, `create_if_absent`, `conditional_update`, `query_rows` and `delete_where` against SQLite. It also links the static SQLite |
| `src/db_sqlite/tests/test_sqlite_reader_boolean` | a BOOLEAN column: 0, 1 and NULL (and a 1.0 its affinity stores as 1) read as false, true and null across batches, in a table and in a query; a text, a real, a blob and every integer but 0 and 1 refused by full message naming the column and the row, counted over the whole read; a refusal ending the read |
| `src/db_sqlite/tests/test_sqlite_reader_open` | `SqliteTableReader`'s open and statement refusals, each by its full message: a `file:` path, a missing file (still missing afterwards), a file that is not a database, an empty file, a missing table and an index named as one, a table named in another case, a quoted name, two statements, no result set, a writing query, a locked file with a busy timeout of 0, a WAL database in a read-only directory (an unprivileged run only), and the message of each result code the reader names |
| `src/db_sqlite/tests/test_sqlite_reader_snapshot` | one read is one snapshot: a WAL writer commits mid-read and the read returns the rows of before the write; in rollback-journal mode the writer is refused while the read holds its lock and commits after it ends; a reader dropped mid-read releases its lock |
| `src/db_sqlite/tests/test_sqlite_reader_types` | every row of the declared-type table and its first-match order (`FLOATING POINT` reads as BIGINT), case in declared types, values of each type, the 64-bit integer limits, a 16-byte blob read as bytes, an empty table, a table of only NULLs, batch sizes, an integer in a NUMERIC or DECIMAL column read as a double, each storage class each type refuses, a refused value ending the read, text that is not UTF-8, DATE and TIMESTAMP text it cannot read, and an expression column read as BLOB |
| `src/db_sqlite/tests/test_sqlite_reader_where` | the pushed WHERE and LIMIT of a table read, each by its exact SQL and the rows read: every integer and text comparison and IN list, text under `COLLATE BINARY` on NOCASE and RTRIM columns, the 64-bit limits, bound (never spliced) text, a quoted column, AND numbering; and what is left out: a column without INTEGER or TEXT affinity, a value of another class, an empty IN list, a column the table lacks, a text range in a UTF-16 file, a view, conditions past either cap |

Run: `./buck2 build //src/db:db //src/db_postgres:db_postgres //src/db_sqlite:db_sqlite` and `./buck2 test //src/db_sqlite:test_dbstorable_sqlite_crud`.

Not tested: no test in this tree reaches a Postgres server. Nothing tests `PgDatabase`, `MigrationRunner`, or, against SQLite, `query_rows_locked`, `create_if_absent_composite`, `claim_rows`, the array-contains and JSON-key filters, or transactions, and `arm_for_concurrent_use` only as the reader's tests use it, so every invariant above that names no test is unenforced here.

## What are its limits and open questions?

- **Limit: no CA bundle.** `PgConfig` has no field for one: `verify-full` checks the server's certificate against s2n's default trust store, and a server whose certificate it cannot check is reached only with `require`.
- **Limit: plaintext only by mode.** `pg_reactor_connect` raises `DATABASE_TLS_REQUIRED` when the server refuses TLS, except under `prefer` (which goes on in plaintext) and `disable` (which never asks for TLS).
- **Limit: every statement is prepared and closed on each call.** `PgDatabase` has no statement cache.
- **Limit: `claim_rows` ignores its filter and order.** Both SQL drivers claim by `phase_col == from_phase` in `created_at` order, on the key column `id`.
- **Limit: `DbRow` has no boolean or float getter.** Those values come back as canonical text.
- **Limit: Postgres has no float codec.** A float parameter goes out as its decimal text bytes tagged TEXT, under the binary format code, which is not a binary float body for a `DOUBLE PRECISION` or `REAL` column. `_render_pg_cell` returns any column outside the ten type OIDs as its raw binary body tagged `LOGICAL_TEXT`. No test writes a float to Postgres.
- **Limit: the pool is single-threaded.** `Pool.checkout` raises when every slot is in use, where a multi-threaded pool would wait.
- **Limit: the SQLite driver has no busy timeout unless a caller arms it.** Outside the reader's tests nothing in this tree calls `arm_for_concurrent_use`.
- **Limit: the SQLite reader's DATE and TIMESTAMP forms are a first cut.** A DATE value must be `YYYY-MM-DD` and a TIMESTAMP value `YYYY-MM-DD[ HH:MM[:SS[.ffffff]]]` (or with `T`); an integer there is a storage-class mismatch. Which forms DuckDB's reader accepts is to confirm ([database sources](database_source.md#sqlite)).
- **The SQLite reader is the source of the SQLite scan kinds.** `komira.sqlite.table` and `komira.sqlite.query` (`src/db_source_sqlite`) open one `SqliteTableReader` per scan, and the pandas readers `read_sql`, `read_sql_query` and `read_sql_table` reach them; [database sources](database_source.md#slices) has the later slices.
- **Limit: a 16-byte `bytes` value does not round-trip through SQLite.** The driver reads every 16-byte blob back as a UUID.
- **Open item: dialect arms still live in `db`.** The SQL renderer inside `db` still branches on the `"pg"` and `"sqlite"` dialect tags, so the neutral package knows both backends by name.
- **Open item: `db_postgres` has tests only for its wire client.** Its `SqlDatabase` conformance is not tested against a database. The SQLite driver's is tested only for the operations `test_dbstorable_sqlite_crud` runs.
