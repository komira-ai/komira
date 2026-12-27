# node: the Node.js package and its addon over libkomira

Two layers, the package over the addon:

- **The TypeScript package** `@komira-ai/komira` ([below](#the-typescript-package)): the public names a
  user imports, the loader that finds libkomira in the platform package npm installs beside it, and
  the errors, and the lazy frame ([below](#lazy-frames)). It is parts 3 (the package) and 4 (`sql` and `Result`) of
  [docs/design/typescript_package.md](../docs/design/typescript_package.md).
- **The addon**: a Node-API addon in C ([`komira_addon.c`](komira_addon.c), which names the other C
  files it is made of) that gives Node the calls of
  `libkomira`, komira's one shared library with a flat C ABI ([`src/so`](../src/so/README.md)). It is
  built by `node_addon` ([`tools/build/node`](../tools/build/node/README.md)) with the pinned zig
  against the headers of the pinned Node. The package's modules are the only callers it is written
  for; its error codes stay inside them.

Both are tested with the pinned Node's own runner (`node_binding_test`). Nothing here is published:
the package is `"private": true`, and Node.js is test-only in this repository
([third_party/node](../third_party/node/README.md)).

## The TypeScript package

ESM only, for Node 22.12 and later (which loads an ES module through `require`, so CommonJS users
need no second build), with `apache-arrow ^21.2.0` as its peer dependency. The name
`@komira-ai/komira` is a placeholder until the npm name is decided (the design's D1 and D4).

| file | holds |
|---|---|
| [`package.json`](package.json) | the manifest npm reads: `exports` and `types` point at `dist/`, `engines`, the peer dependency, and the platform packages as optional dependencies at the package's own version. No `bin`, no scripts, no dependency of its own. Its `version` is `0.0.0` and it is `"private": true`: `:package` stamps it ([below](#the-npm-packages)) |
| [`platforms/linux-x64-gnu/package.json`](platforms/linux-x64-gnu/package.json) | the manifest of the linux-x64 platform package, `@komira-ai/komira-linux-x64-gnu`: its `os`, `cpu` and `libc`, the wheel's licence expression, and the files it packs; stamped the same way by `:package_linux_x64` |
| [`platforms/darwin-arm64/package.json`](platforms/darwin-arm64/package.json) | the same for the macOS arm64 platform package, `@komira-ai/komira-darwin-arm64` (`os` and `cpu`, no `libc`); stamped by `:package_macos_arm64` |
| [`src/index.ts`](src/index.ts) | the one entry, and the public names, which [`tests/exports.test.ts`](tests/exports.test.ts) holds |
| [`src/join.ts`](src/join.ts) | the checks of `join`'s options and the plan of a join under polars' output columns |
| [`src/session.ts`](src/session.ts) | `Session`: `registerParquet(name, path)` (a path or a `file:` URL, a relative one resolved against the working directory when called), `registerCsv` and `registerNdjson` (their arguments checked, then refused with `UnsupportedOperation`: this package does not yet bind the call that registers those formats by name), `sql(query)`, which runs one statement through `komira_sql_stream` and resolves with its `Result`, `close()`, `closed`, `Symbol.dispose` and `Symbol.asyncDispose`; the options `threads` and `memoryLimit` (positive integers, checked before the library is loaded), passed to `komira_ctx_new_with_options` when either is given. The default session of the module-level `registerParquet` and `sql`, one per JavaScript environment. `addSqlBinding(name, source)` binds a name to a `files` source ([below](#object-stores-and-credentials)) |
| [`src/sink.ts`](src/sink.ts) | the checks of the sinks' options and the write target each gives the plan |
| [`src/text.ts`](src/text.ts) | `ExprStringNameSpace`, an Expr's `str`: case, length, tests, strips, `split`, `slice`, regular expressions and replacements, and the reads `toDate`, `toDatetime` and `strptime` |
| [`src/casts.ts`](src/casts.ts) | the casts of an Expr, and the text of a number as polars reads it |
| [`src/conditional.ts`](src/conditional.ts) | `when`, `coalesce`, `concatString` and `date` |
| [`src/credentials.ts`](src/credentials.ts) | the credentials: `AwsKeys`, `AwsProfile`, `GcpServiceAccount`, `GcpToken`, `AzureKey` and `AzureSas`, each `new Kind(name, { ...options })`, and `AMBIENT` and `ANONYMOUS`; the type `Credential` they share |
| [`src/cloud_options.ts`](src/cloud_options.ts) | nodejs-polars' `cloudOptions` as a `files` source: the option names of each store, and the credential they make |
| [`src/files.ts`](src/files.ts) | `files(location, { credential?, endpoint?, region?, urlStyle? })`, a `FileSource`, and the `WireBoundSource` bytes it is bound with |
| [`src/frame.ts`](src/frame.ts) | `scanParquet`, `scanCsv`, `scanNdjson`, `LazyDataFrame` (`filter`, `select`, `withColumns`, `sort`, `head`, `limit`, `dropNulls`, `unique`, `unpivot`, `groupBy`, `join`, `collect`, `sinkCSV`, `sinkParquet`, `sinkNdJson`), `concat` and `LazyGroupBy` (`agg`, `len`): the lazy frame ([below](#lazy-frames)) |
| [`src/functions.ts`](src/functions.ts) | the plan nodes of `isIn`, `abs`, `round`, `sqrt` and `pow` |
| [`src/operators.ts`](src/operators.ts) | the plan nodes of arithmetic, comparisons, `and` and `or`, by polars' type rules |
| [`src/options.ts`](src/options.ts) | the check of an options object that the modules above share |
| [`src/order.ts`](src/order.ts) | the row order a frame keeps from verb to verb, and the plans of `filter`, `select` and `withColumns` under it |
| [`src/patterns.ts`](src/patterns.ts) | a pattern (a string or a `RegExp`) and a replacement as the engine's regular expressions take them |
| [`src/plan_expr.ts`](src/plan_expr.ts) | the expressions of a plan: each node, its output field derived as the engine derives it, and its message |
| [`src/plan_tree.ts`](src/plan_tree.ts) | the plan a frame builds and its `komira.plan.v1` messages: each node's output fields derived as the engine derives them, and the envelope |
| [`src/plan_vocabulary.ts`](src/plan_vocabulary.ts) | the numbers of the vocabulary of `komira.plan.v1`, from [`plan_vocabulary.proto`](../src/plan_proto/plan_vocabulary.proto) |
| [`src/plan_window.ts`](src/plan_window.ts) | the window items of a projection as the partition-by nodes under it, with the field each appends |
| [`src/plan_wire.ts`](src/plan_wire.ts) | the `komira.plan.v1` encoder and decoder: the messages a TypeScript surface writes, from [`plan.proto`](../src/plan_proto/plan.proto), written as protoc writes them, byte for byte |
| [`src/reshape.ts`](src/reshape.ts) | the checks and the plans of `unique`, `dropNulls`, `unpivot` and `concat` |
| [`src/scan.ts`](src/scan.ts) | the readers' options, and the source of each scan as the library reads it |
| [`src/errors.ts`](src/errors.ts) | `KomiraError` (`status`, `code`, `step`, each `null` unless the engine gave one: `code` is the engine's named code, `SQL_SYNTAX_ERROR`, ..., and `step` one of `parse`, `bind`, `optimize`, `lower`, `execute`) and its subclasses; the error table's rows that are an `UnsupportedOperation` (`errorClass`) and the step names (`stepOf`) |
| [`src/datatypes.ts`](src/datatypes.ts) | `DataType`: the types `Expr.cast` and `str.strptime` take ([below](#lazy-frames)) |
| [`src/dates.ts`](src/dates.ts) | `ExprDateTimeNameSpace`, an Expr's `dt` (and `date`): `year`, `month`, `day`, `truncate`, `epoch`, `totalDays`, `totalSeconds`; the difference of two Dates or two Datetimes; text read as a Date or a Datetime, which `str` uses |
| [`src/expr.ts`](src/expr.ts) | `Expr`, `col`, `lit` and `len`: the expressions of a lazy frame ([below](#lazy-frames)), each checked for its argument's shape when written and lowered to a plan expression, with its type, when its frame is collected; the window methods and the `str` and `dt` namespaces |
| [`src/result.ts`](src/result.ts) | `Result`, the answer of one `sql` call, read once: `toArrow()`, a promise of one `apache-arrow` `Table`, or `for await`, its `RecordBatch`es in order; a second read rejects with `KomiraError("the result was already read")`. It reads after its session is closed |
| [`src/scope.ts`](src/scope.ts) | the scope an expression is lowered in: the frame's columns, the aggregates or windows its verb gathers, and the type rules shared by the expressions |
| [`src/arrow_import.ts`](src/arrow_import.ts) | the private Arrow import ([below](#the-arrow-import)): the addon's descriptions of a drained stream as `apache-arrow` data |
| [`src/platform.ts`](src/platform.ts) | the platform package's name for the host, and its directory, found with `require.resolve` |
| [`src/cpu.ts`](src/cpu.ts) | which libkomira file of the native directory this CPU opens: the `VARIANTS` selector, or the x86-64-v3 check of a single library |
| [`src/native.ts`](src/native.ts) | the load, once per JavaScript environment, and the conversion of the addon's errors |
| [`src/version.ts`](src/version.ts) | `version`, read from the package's own `package.json` |
| [`src/window.ts`](src/window.ts) | `over`, `rank`, the running and rolling functions, `shift`, `diff`, the fills and `interpolate`, and the plan of a verb whose expressions hold windows |
| [`tsconfig.json`](tsconfig.json), [`tsconfig.build.json`](tsconfig.build.json) | `strict` over the sources and tests (`:typecheck`); the build of `dist/`, a `.js` and a `.d.ts` per source (`:dist`). Both read the pinned `apache-arrow`'s declarations, staged by the two targets, with `skipLibCheck`: those declarations name web stream types (`ByteLengthQueuingStrategy`) the pinned Node.js types do not declare as globals, so only the package's own files are checked |
| [`types_test/`](types_test/files.types.ts) | the declarations `dist/` ships, as a user's TypeScript reads them (`:types_test`): the package imported by its name, the calls of credentials, `files` and `addSqlBinding` ([`files.types.ts`](types_test/files.types.ts)) and of the lazy frame ([`frame.types.ts`](types_test/frame.types.ts)) a user writes checked under `strict`, and each line marked `@ts-expect-error` (a missing secret, an option a kind does not take, a plain object as a credential, a location as a source, an assignment to `name`, a number as a column name, a frame constructed with `new`, ...) refused, so a type that lets one through fails the target |
| [`devtools/`](devtools/README.md) | the pinned TypeScript compiler and Node.js types the two targets run |

Every call that takes a table or runs a query returns a promise, and every error, an argument's
included, is its rejection. The addon runs each session's library calls in order on a native thread of the
session's own ([below](#the-session-thread)), so the event loop never waits on the engine. `close()`
is synchronous: it refuses later calls at once, and the context is freed after the calls already
made have run; `await using` (`Symbol.asyncDispose`) settles once it is freed. A wrong argument type
is a `TypeError` and a wrong value a `RangeError`, both before the library is called.

### Object stores and credentials

`scanParquet(files(location, options))` is a [lazy frame](#lazy-frames) over Parquet files: a local
path or glob, or the objects of `s3://`, `gs://` or `az://` (`s3a://`, `gcs://`, `abfs://` and
`abfss://` too), read with a credential. `Session.addSqlBinding(name, files(location, options))`
binds a SQL name to the same source. Both mirror the Python package's (`komira.pl.scan_parquet`,
`add_sql_binding`, `komira.files` and the credential classes), their options in camelCase, and bind
through the same library calls.

- **A credential** is a value the user builds: `new AwsKeys("lake", { keyId, secret })`. Building
  one does no I/O. Its fields sit in a module-private `WeakMap`, so it has no own property:
  `String(c)` and `console.log(c)` show its kind, its name and the settings that are not secret,
  each secret as `<set>`, and `JSON.stringify(c)` is `{}`. No error message quotes a name or a value
  the package refuses.
- **A source** is `files(location, options)`: a URL kept as written, or a local path resolved
  against the working directory when `files` is called (`~` is not expanded). Its bytes are a
  `komira.plan.v1.WireBoundSource` that carries the credential's name and the store's settings,
  never a value. A credential of another store than the location's, and any credential but
  `AMBIENT` or any setting on a local path, is a `RangeError`.
- **`cloudOptions`** is nodejs-polars' way to say the same: `scanParquet("s3://lake/t.parquet",
  { cloudOptions: { aws_access_key_id, aws_secret_access_key, aws_region } })`, its option names in
  any case ([`src/cloud_options.ts`](src/cloud_options.ts) lists those of each store). They become a
  `files` source: keys, a SAS or a service account's file its credential, `*_skip_signature` true
  `ANONYMOUS`, and none of them `AMBIENT`. An option komira has no setting for is refused by name.
  Nothing is read from the environment.
- **A frame** over such a source, or over a URL, binds it at each `collect()` or sink, under a name
  of its own, and its plan reads the files the library found (`bindSource`, [below](#the-calls)).
  `hivePartitioning` beside one is refused. `scanCsv` and `scanNdjson` take a `files` source of one
  local path; the engine reads no CSV or JSON object of a store yet, and says so by name.
- **Binding** queues one call on the session's thread ([below](#the-calls)): the credential is
  sealed on the session under its name (`komira_credential_add`, `_set` for each field, `_seal`;
  nothing for `AMBIENT` and `ANONYMOUS`), then `komira_add_sql_binding` binds the source, reading
  its footers, and a glob's listing, now. A secret leaves JavaScript only as the bytes the addon
  copies for `komira_credential_set`, zeroed on the session's thread once the library has its own
  copy; a JavaScript string cannot be wiped, and the package does not claim to.
- **Refusals** reject with the library's `KomiraError`, status -3 and step `bind`, and bind nothing:
  `AMBIENT` on a store is `CREDENTIALS_NOT_FOUND`; a location no store reads, `https://` among them,
  is an `UnsupportedOperation`, `STORAGE_URL_REFUSED`; a store that refuses the credential is the
  store's refusal in the message, `StoreError[PERMISSION_DENIED] ...`, naming the location and no
  secret. A library older than ABI 1.10, or for a frame 1.15, is refused naming both versions, sealing
  nothing.

The example is the TypeScript task example of rank 31
([`docs/tasks/31-read-parquet-csv-files-s3`](docs/tasks/31-read-parquet-csv-files-s3/page.md)),
which the pull request's check runs from the installed package with its output held to
`expected_output.txt`; `:package_test` holds this copy to it byte for byte. It serves two Parquet
files from a stand-in for S3 in the same process, which the engine reads from its own thread:

```typescript
import { readFileSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";

import { AwsKeys, KomiraError, col, files, lit, scanCsv, scanParquet, type Result } from "@komira-ai/komira";

// Prints a result: a line of its column names, then a line per row, the
// values separated by a tab.
async function print(result: Result): Promise<void> {
  const table = await result.toArrow();
  const names = table.schema.fields.map((f) => f.name);
  console.log(names.join("\t"));
  for (const row of table) {
    console.log(names.map((n) => { const v: unknown = row[n]; return v == null ? "NULL" : String(v); }).join("\t"));
  }
}

// Two small Parquet files to serve.
writeFileSync("orders.csv", "region,amount\neast,120\neast,45\nwest,80\nwest,150\n");
const orders = scanCsv("orders.csv");
await orders.filter(col("region").eq(lit("east"))).sinkParquet("east.parquet");
await orders.filter(col("region").eq(lit("west"))).sinkParquet("west.parquet");

// A stand-in for S3 on this machine, so the program runs with no account and
// no network: it serves the two files by path, as an S3 emulator does.
// Against real S3, leave it out and drop endpoint below.
const objects = new Map([
  ["/sales/2026/east.parquet", readFileSync("east.parquet")],
  ["/sales/2026/west.parquet", readFileSync("west.parquet")],
]);
const server = createServer((req, res) => {
  const [path = "", query = ""] = (req.url ?? "").split("?");
  const whole = objects.get(path);
  let status = 200;
  let body = whole ?? Buffer.from("<Error><Code>NoSuchKey</Code></Error>");
  const headers: Record<string, string> = { Connection: "close" };
  if (query.includes("list-type=2")) { // ListObjectsV2: every key; the client filters
    const keys = [...objects].map(([k, v]) => `<Contents><Key>${k.slice("/sales/".length)}</Key><Size>${v.length}</Size></Contents>`);
    body = Buffer.from(`<ListBucketResult><IsTruncated>false</IsTruncated>${keys.join("")}</ListBucketResult>`);
  } else if (whole === undefined) {
    status = 404;
  } else {
    headers["ETag"] = `"${whole.length.toString(16)}"`;
    const range = /^bytes=(\d*)-(\d*)$/.exec(req.headers.range ?? ""); // bytes=a-b, bytes=a-, bytes=-n
    if (req.method === "GET" && range !== null) {
      const [, a = "", b = ""] = range;
      const first = a === "" ? Math.max(whole.length - Number(b), 0) : Number(a);
      const last = a === "" || b === "" ? whole.length - 1 : Math.min(Number(b), whole.length - 1);
      [status, body] = [206, whole.subarray(first, last + 1)];
      headers["Content-Range"] = `bytes ${first}-${last}/${whole.length}`;
    }
  }
  res.writeHead(status, { ...headers, "Content-Length": String(body.length) });
  res.end(req.method === "HEAD" ? undefined : body);
});
await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
const endpoint = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;

// The credential: its name is yours to choose; its values come from where you
// keep secrets (these are the stand-in's, which checks none).
const keys = new AwsKeys("sales-reader", { keyId: "AKIDEXAMPLE", secret: "stand-in-secret" });
console.log(String(keys));

// One object, or a glob of objects.
const total = col("amount").sum().alias("total");
const east = scanParquet(files("s3://sales/2026/east.parquet", { credential: keys, region: "eu-west-1", endpoint }));
await print(await east.select(col("amount").count().alias("orders"), total).collect());
const sales = scanParquet(files("s3://sales/2026/*.parquet", { credential: keys, region: "eu-west-1", endpoint }));
await print(await sales.groupBy("region").agg(total).sort("region").collect());

// What komira does not read yet is refused by name when you collect it.
try {
  await scanParquet("https://example.com/sales/2026.parquet").collect();
} catch (e) {
  if (!(e instanceof KomiraError)) throw e;
  console.log(e.name, e.code);
}

server.close();
```

### How it finds libkomira

Importing the package loads nothing. The first `Session`, `registerParquet`, `sql` or `abiVersion` of
a JavaScript environment:

1. names the platform package from `process.platform`, `process.arch` and whether Node runs on glibc
   (`@komira-ai/komira-linux-x64-gnu`, `-linux-arm64-gnu`, `-darwin-arm64`), and finds it with
   `require.resolve('<name>/package.json')` from the package itself. A host with no package, a
   package that is not installed (npm's `--omit=optional`) and one that cannot be resolved are each a
   `LibraryLoadError` that says which and what to do;
2. picks the libkomira file of the package's `native/` directory, the self-contained directory of
   `//src/so:libkomira[dist]`, before opening anything: with a `VARIANTS` manifest, the highest CPU
   level whose features every processor of `/proc/cpuinfo` lists
   ([docs/design/isa_variants.md](../docs/design/isa_variants.md), decision 5); without one, its
   single `libkomira.so` (`libkomira.dylib` on macOS) after the x86-64-v3 check on Linux x64. The
   rules, messages aside, are the Python loader's, held to the same fixtures;
3. opens the package's `komira_addon.node`, and with it that file, which checks the ABI major version
   and the functions the addon resolves.

Every refusal is a `LibraryLoadError` (an `UnsupportedCpuError` for the CPU) naming the file, and
leaves nothing loaded. No environment variable, no search of the working directory and no global
path is read. A worker thread loads the same library again through the process-wide addon, and has
its own default session.

## Lazy frames

The package's second way to ask a question, beside `sql`: a lazy frame in the shape of
[nodejs-polars](https://github.com/pola-rs/nodejs-polars), whose names and argument shapes it uses.
A frame is a plan, built verb by verb and run when it is collected or written by a sink; nothing
reads or writes a file before then.

```ts
import * as k from "@komira-ai/komira";

const result = await k
  .scanParquet("trips.parquet")
  .filter(k.col("fare").gt(10))
  .groupBy("zone")
  .agg(k.col("fare").sum())
  .collect();
const table = await result.toArrow();
```

An expression is built from columns, literals and the functions beside them:

```ts
import * as k from "@komira-ai/komira";

const sized = k.scanParquet("trips.parquet").select(
  k.when(k.col("fare").gtEq(20)).then(k.lit("large")).otherwise(k.lit("small")).alias("size"),
  k.coalesce("tip", 0).round(2).alias("tip"),
  k.col("zone").str.replace("[_-]+", " ").fillNull("unknown").alias("zone"),
  k.concatString(["zone", "id"], "/").alias("key"),
  k.col("day").dt.year().alias("year"),
  k.col("day").gtEq(k.date(2026, 9, 1)).alias("recent"),
);
const byZone = k.scanParquet("trips.parquet").groupBy("zone").agg(k.len(), k.col("fare").pow(2).sum().sqrt().alias("norm"));
```

`collect()` reads the schema of the files (`komira_parquet_schema`, or `komira_parquet_source` for
a glob, a directory or hive partitions; `komira_bound_source` for a `files` source or a URL;
`komira_csv_binding` or `komira_json_binding` for a CSV or
NDJSON file, whose column types the engine infers), writes the plan as a `komira.plan.v1` envelope
([`src/plan_wire.ts`](src/plan_wire.ts)) and runs it with `komira_plan_stream_run`, resolving with
the same `Result` as `sql`. It takes `{ signal, progress }`
([Cancel and progress](#cancel-and-progress)): an aborted collect rejects with a `KomiraError` of
status -6 and code `QUERY_CANCELLED`, and the session goes on.

| name | does |
|---|---|
| `scanParquet(source, { cloudOptions?, hivePartitioning?, session? })` | a frame over one Parquet file, a glob or a directory, or a `files` source or an object store's URL ([Object stores and credentials](#object-stores-and-credentials)); `session` runs it, the default session when left out |
| `scanCsv(source, { cloudOptions?, hasHeader?, sep?, session? })` | a frame over one CSV file (its path, or a `files` source of it), its first line a header unless `hasHeader` is false, its fields separated by `sep` (one ASCII character, `,` when left out); an empty field is a null |
| `scanNdjson(source, { cloudOptions?, session? })` | a frame over one newline-delimited JSON file (its path, or a `files` source of it), a column per key |
| `concat(frames, { how?, rechunk?, parallel? })` | the rows of every frame, one after another, a row in two of them kept twice: frames of one session with the same column names, types and nullability in the same order; only `how: "vertical"` |
| `dropNulls(...columns)`, `dropNulls(columns)` | the rows with no null in the named columns, in any column when none is named |
| `filter(predicate)` | the rows a boolean expression, or a boolean column's name, holds for |
| `select(...exprs)` | columns and expressions, each named by its column or its `alias`; a select of aggregates only gives one row |
| `sinkCSV(path, options?)`, `sinkParquet(path, { compression? })`, `sinkNdJson(path, { compression? })` | runs the plan and writes its rows to the file `path`, all or nothing, resolving with the number of rows written: CSV with a header line, cells between commas and a null an empty cell; Parquet compressed with `compression` (`"zstd"` by default, `"snappy"`, `"gzip"`, `"lz4"` or `"uncompressed"`); one JSON object a line. An option at another value than komira writes is refused by name |
| `unique(subset?, keep = "any", maintainOrder = false)`, `unique({ subset?, keep?, maintainOrder? })` | one row of each value of the columns `subset` (names or `col(...)`, every column when left out), a null equal to a null; with `keep: "none"`, only the rows whose value is there once. `keep` `"first"` and `"last"` and `maintainOrder: true` read an order of the rows, which a plan does not have, and are refused |
| `unpivot(idVars, valueVars?, { variableName?, valueName? })` | a row per row and value column: the columns `idVars`, the value column's name in `variable`, and its value in `value`. `valueVars` left out is every other column; the value columns are of one type |
| `withColumns(...exprs)` | the frame with each expression as a column: in place of the column of its name, else after the frame's columns |
| `sort(by, descending?, nullsLast?)`, `sort(by, { descending?, nullsLast? })`, `sort({ by, ... })` | the rows in the order of the columns `by`, each ascending and its nulls first unless told otherwise (a boolean for every key, or an array of one per key); `maintainOrder: true` is refused, as no sort of a plan is stable |
| `str` | `toLowerCase`, `toUpperCase`, `lenChars`, `startsWith`, `endsWith`, `stripChars`, `stripCharsStart` and `stripCharsEnd` (whitespace, or the characters given), `split(by)`, and `toDate(format?)`, `toDatetime(format?, { timeUnit? })` and `strptime(DataType.Date \| DataType.Datetime(unit), format?)`, by ISO 8601 or by a format of `%Y %m %d %H %M %S %.f %%`, a text that does not match failing the query unless `strict: false` makes it null |
| `str` by a pattern | `contains(pattern, literal?)`, `extract(pattern, groupIndex)` (null where the pattern does not match), `replace(pattern, value, literal?)` (the first match) and `replaceAll(pattern, value, literal?)`: `pattern` a string or a `RegExp` with the flags `i`, `m`, `s` and `u`, in the syntax of RE2 (no lookaround, no backreference), or the text itself with `literal` true; `value` names a group as `$1` or `${1}` and a dollar sign as `$$` |
| `str.slice(start, length?)` | the characters from `start`, counted from 0, or from the end when it is negative, which takes no `length` |
| `head(n = 5)`, `limit(n = 5)` | the first `n` rows of a sorted frame, in its order; some `n` rows of a frame that is not sorted |
| `join(other, { on \| leftOn and rightOn, how?, suffix?, coalesce?, validate?, nullsEqual?, maintainOrder? })` | the frame joined with `other`, a frame of the same session: `how` one of `"inner"` (the default), `"left"`, `"right"`, `"full"`, `"semi"`, `"anti"` and `"cross"`; polars' output columns, a right column whose name the output has taking `suffix` (`_right`); the keys one column each unless `coalesce` says otherwise (a full join keeps both by default); `validate` other than `"m:m"`, `nullsEqual: true` and an order to keep are refused |
| `groupBy(by, { maintainOrder: false })` | groups by `by`, a column name, a `col(...)` or an array of them, then `agg(...exprs)` or `len(name?)` |
| `collect({ signal?, progress? })` | runs the plan: a promise of a `Result` |
| `col(name)`, `lit(value)` | a column; a literal (`null`, a boolean, a number, a `bigint`, a string, or a JavaScript `Date`, which is a Datetime of microseconds in UTC time with no time zone) |
| `date(year, month, day)` | a Date literal, of three numbers |
| `when(condition).then(value).otherwise(value)` | the value of the first condition that is true, with as many `.when(...).then(...)` as needed: numbers or strings, a null beside either; a bare string is refused, as it could be a text (`lit("a")`) or a column (`col("a")`) |
| `coalesce(...exprs)` | the first of the expressions, columns and literals that is not null |
| `concatString(exprs, sep = ",", ignoreNulls = true)`, `concatString({ exprs, sep?, ignoreNulls? })` | the strings and numbers of `exprs` joined with `sep`; a null is left out, or with `ignoreNulls` false makes the row null |
| `len()` | the number of rows, in `agg` of each group |
| comparisons | `eq`/`equals`, `neq`/`notEquals`, `gt`/`greaterThan`, `gtEq`/`greaterThanEquals`, `lt`/`lessThan`, `ltEq`/`lessThanEquals` |
| `dt` (and `date`) | `year()`, `month()` and `day()`, each an Int32; `truncate("1d" \| "1w" \| "1mo")`, `epoch(timeUnit = "us")` (`"ns"`, `"us"`, `"ms"`, `"s"` or `"d"`) of a Date or a Datetime; `totalDays(fractional?)`, `totalSeconds(fractional?)` of a Duration, the difference of two Dates or two Datetimes of one unit |
| arithmetic | `add`/`plus`, `sub`/`minus`, `mul`/`multiplyBy`, `div`/`divideBy`, `rem`/`modulo`, typed as polars types them |
| math | `abs()`, `round(decimals, mode?)` (`"halftoeven"`, the default, or `"halfawayfromzero"`), `sqrt()` (NaN of a negative number) and `pow(exponent)`, of the four numbers; a decimal is cast to `Float64` first |
| logic and nulls | `and`, `or`, `not`, `isNull`, `isNotNull`, `fillNull(value \| "forward" \| "backward")` (a string is a text, not a column), `isIn(values)` (an array of at most 64 literals; a null among them equals nothing) |
| aggregates | `sum`, `min`, `max`, `count`, `nUnique`, `mean`, `median`, `std`, `var`; the engine refuses `median`, `std` and `var` by name until an aggregation of its serves them |
| names | `alias`/`as` |
| `over(...partitionBy)`, `over({ partitionBy?, orderBy?, descending?, nullsLast? })` | the expression per partition of the columns `partitionBy`; an aggregate is broadcast over its partition's rows, and `orderBy` is the order the windows inside read rows in |
| types | `cast(dtype, strict = false)`, `dtype` one of `DataType.Bool`, `Int8` to `Int64`, `UInt8` to `UInt64`, `Float32`, `Float64` and `Utf8` (or `String`): among Int32, Int64, Float32 and Float64 (a float truncated toward zero to an integer), a narrower integer to one of those, one of those to `Utf8`, a decimal to `Float64`, and `Utf8` to one of the four as polars reads a number (`"2.5"` is no integer, and `" 5"` no number); a value that does not convert is null unless `strict` |
| windows | `rank(method = "average", descending?)` (`"min"`, `"max"`, `"dense"`; `"ordinal"` and `"random"` are refused), `cumSum`, `cumCount`, `cumMin`, `cumMax` (`reverse?`), `rollingSum`, `rollingMean`, `rollingMin`, `rollingMax` (`windowSize`, `minPeriods?`), `shift(n = 1)`, `diff(n = 1)`, `forwardFill`, `backwardFill` and `interpolate`; an aggregate beside a row's values is a window over the whole frame. The running, rolling, shifting and filling ones read the rows in the frame's sort or the `orderBy` of their `over`, and a frame that has neither is refused |

A string where an expression is taken (`col("a").gt("b")`) is a column, as in nodejs-polars. A
JavaScript number that is a safe integer is an integer literal, any other a float; a `bigint` is an
integer. A sorted frame stays sorted through `filter`, through `select` and `withColumns` while each
sort key reaches the output unchanged, and through `head` and `limit`; an aggregate's rows come in
no order, and so do the rows of `join`, `unique`, `unpivot` and `concat`. A verb or expression nodejs-polars has and this package does not yet
(`tail`, `pivot`, `quantile`, `explode`, `list.get`, `pearsonCorr`, ...) is not a name of the package; a shape it
cannot run yet (a non-aggregated column in `agg`, a sort by an expression that is not a column, a
window over another window's value, a `when` of booleans or dates, `maintainOrder: true`)
is refused with `UnsupportedOperation`
naming it: a wrong argument when the verb is called, a wrong expression for its frame's columns by
`collect`, which is when the schema is read.

## The calls

| call | does |
|---|---|
| `load(path)` | opens `libkomira` from `path` with `dlopen`, requires `komira_abi_version()` to have major 1, and resolves the functions below. A function a later minor added (`komira_sql_stream` in 1.3, `komira_ctx_new_with_options` in 1.4, `komira_last_error_code` and `komira_last_error_step` in 1.7, `komira_plan_stream` in 1.8, `komira_add_sql_binding` in 1.10 with the three credential calls of 1.2, `komira_parquet_source` in 1.11, `komira_plan_stream_run` in 1.12 with the four run handle calls of 1.6 that only it uses, `komira_bound_source` in 1.15) must be there when the library's minor includes it, and may be missing from an older one. A second `load` of the same path does nothing; of another path is an error |
| `abiVersion()` | `komira_abi_version()`: `major * 1000 + minor`, 1016 for ABI 1.16 |
| `newSession(threads?, memoryLimit?)` | `komira_ctx_new()`, as an N-API external (a handle that is not a number or an object); with either option given and not 0, `komira_ctx_new_with_options(threads, memoryLimit)`, 0 for the one left out. An option is an integer from 0 to 2**53 - 1 or `undefined`, else a `TypeError` `KOMIRA_ARG`. Options on a library older than 1.4 throw `KOMIRA_ABI_TOO_OLD`, naming both versions, and a NULL context `KOMIRA_CTX_REFUSED`, naming the options |
| `freeSession(session)` | `komira_ctx_free()`, after the calls made before it (below). A Promise of `undefined`. Idempotent: a later call settles with the first |
| `registerParquet(session, name, path)` | `komira_register_parquet`. A Promise of `undefined` |
| `parquetSchema(session, path)` | `komira_parquet_schema`: a Promise of a `Buffer` of the file's schema as `komira.plan.v1` `WireSchema` bytes (a protobuf message, not an Arrow IPC stream), through the two-call protocol inside the addon |
| `planRender(session, plan)` | `komira_plan_render`: a Promise of the text of a serialized plan (a `Uint8Array`, a `Buffer` included; its bytes are copied when the call is made), as a string. The plan is not run |
| `parquetSource(session, path, hive)` | `komira_parquet_source`: a Promise of a `Buffer` of the `komira.plan.v1` `WireParquetSource` of the Parquet files `path` names (one file, a glob or a directory), with `hive` the `KOMIRA_HIVE_*` mode (an integer number; the library refuses one it does not know). On a library older than ABI 1.11 it throws `KOMIRA_ABI_TOO_OLD`, naming both versions |
| `csvBinding(session, path, delimiter, hasHeader, allVarchar)` | `komira_csv_binding`: a Promise of a `Buffer` of the CSV file's `WireScanBinding`, `delimiter` a byte (an integer from 0 to 255) and the two flags booleans |
| `jsonBinding(session, path)` | `komira_json_binding`: a Promise of a `Buffer` of the newline-delimited JSON file's `WireScanBinding` |
| `planStream(session, plan)` | `komira_plan_stream` of a serialized plan (a `Uint8Array`, copied when the call is made) on the session's thread, drained as `sql` drains its stream: a Promise of a result the Arrow calls read. On a library older than ABI 1.8 it throws `KOMIRA_ABI_TOO_OLD`, naming both versions |
| `planStreamRun(session, plan, signal?, onProgress?)` | `komira_plan_stream_run`: `planStream` under a run handle of the call's own ([below](#cancel-and-progress)). `signal` is an `AbortSignal`, `null` or `undefined`, and `onProgress` a function, `null` or `undefined`. On a library older than ABI 1.12 it throws `KOMIRA_ABI_TOO_OLD`, naming both versions |
| `sealCredential(session, credential)` | on the session's thread: `credential` (`{ kind, name, fields }`, as `addSqlBinding` takes it) opened, set and sealed in the session scope as `addSqlBinding` seals one, with no source bound. A Promise of `undefined`; a rejection names the first call that failed. On a library that does not export the credential calls it throws `KOMIRA_ABI_TOO_OLD` |
| `addSqlBinding(session, name, source, credential)` | on the session's thread: `credential` (`{ kind, name, fields: [[field, value], ...] }`, the `KOMIRA_CRED_*` and `KOMIRA_FIELD_*` numbers, or `null`) opened with `komira_credential_add`, each field set with `komira_credential_set` and sealed with `komira_credential_seal` in the session scope, then `komira_add_sql_binding` of `source`, the `WireBoundSource` bytes (a `Uint8Array`, copied when the call is made). A Promise of `undefined`; a rejection names the first call that failed. The values are copied out of JavaScript when the call is made and zeroed once the library has them. On a library older than ABI 1.10 it throws `KOMIRA_ABI_TOO_OLD`, naming both versions |
| `bindSource(session, name, source, credential)` | `addSqlBinding`, then `komira_bound_source` of `name` in the same call on the session's thread: a Promise of a `Buffer` of the `komira.plan.v1` `WireParquetSource` of the files bound, which a plan's scan carries. On a library older than ABI 1.15 it throws `KOMIRA_ABI_TOO_OLD`, naming both versions, and seals nothing |
| `sql(session, text)` | `komira_sql_stream` on the session's thread into a zeroed stream, which the thread then drains (below): a Promise of a result the Arrow calls read, which needs neither the context nor the session. On a library older than ABI 1.3 it throws `KOMIRA_ABI_TOO_OLD`, naming both versions |
| `sessionStats()` | `{ created, freed }`: how many contexts the addon made and destroyed, for the tests of the session's lifetime |
| `importArrowStream(capsule)` | a promise of a result: the Arrow C stream in `capsule` drained (below). It needs no library loaded |
| `arrowSchema(result)` | the stream's schema, described (a result of `importArrowStream` or `sql`) |
| `arrowNextBatch(result)` | the next batch, described, or `null` after the last |
| `arrowClose(result)` | releases the schema and the batches not read yet. Idempotent |

Everything else in the C ABI (`komira_last_error`, `komira_last_error_code`,
`komira_last_error_step` and the run handle calls are used by the addon
itself; `komira_register_csv`, `komira_register_json`,
`komira_register_arrow_stream`, `komira_arrow_binding` and
`komira_sql_stream_run` have no call) is outside this addon. So is
`komira_orc_binding`, which has no call either.

### Cancel and progress

`planStreamRun` makes a run handle (`komira_run_new`) for the call when it is
made, on the JavaScript thread, and frees it (`komira_run_free`) when the call
settles, after the session's thread has returned from
`komira_plan_stream_run`. A run handle is the one thing the ABI lets two
threads use at once: while the session's thread runs the plan under it, the
JavaScript thread cancels it and reads its progress.

- **The signal.** Its `abort` listener calls `komira_run_cancel`. A signal
  already aborted cancels the handle before the call is queued: a plan that
  runs then answers `KOMIRA_ERR_CANCELLED` (-6), and one the library refuses
  before it runs keeps its own refusal. A cancelled run rejects as any
  refusal does, `status` -6, `code` `KOMIRA_ERR_CANCELLED`, `lastErrorCode`
  `QUERY_CANCELLED` and `lastErrorStep` 5 (execute); a cancel that comes
  after the run's last check leaves the answer standing. The session takes
  its next call either way.
- **The progress.** A timer (`setInterval`, every 50 ms, unreferenced: the
  pending call keeps the event loop alive) reads `komira_run_progress` while
  the call is pending, and the call reads it once more when it settles, before
  its Promise does. `onProgress(done, total)` is called with each reading that
  differs from the last one it was given, starting from 0 of 0, so it is never
  called with 0 of 0 and is called with the final reading. A callback that
  throws cancels the run and is not called again; the call rejects with what
  it threw, whatever the library answered.
- **After it settles** the listener is removed from the signal and the timer
  cleared, and the handle is freed. A listener or a timer that the
  JavaScript engine still holds does nothing.

## The Arrow import

`apache-arrow` has no importer for the Arrow C Data Interface, so the addon
reads an Arrow C stream itself ([`arrow_import.c`](arrow_import.c)) and a
private TypeScript module ([`src/arrow_import.ts`](src/arrow_import.ts)) builds
`apache-arrow` data over the stream's own memory
([design](../docs/design/typescript_package.md#arrow-from-the-c-stream-to-javascript)).

- **The stream** arrives as a capsule: an N-API external tagged as an Arrow C
  stream ([`arrow_c.h`](arrow_c.h)), the Node form of Python's
  `arrow_array_stream` PyCapsule. `importArrowStream` moves the stream out of
  it, calls `get_schema` once and `get_next` until the end, keeps every
  `ArrowArray`, and calls the stream's `release`. A non-zero callback status
  rejects with `get_last_error`'s text, after everything taken so far is
  released. `sql` drains the stream `komira_sql_stream` filled the same way,
  on the session's thread, and a failed callback rejects `sql` with that
  error. The tests of the import make streams with a stand-in producer.
- **The descriptions.** A schema is `{ format, name, flags, metadata, children,
  dictionary }`, the metadata as `[key, value]` pairs or `null`. A batch is
  `{ length, nullCount, offset, buffers, children, dictionary }`. Each buffer is
  an `ArrayBuffer` of the length its format and the array give (the C structs
  carry no lengths), `null` for an absent validity bitmap. At an 8-byte aligned
  address it is an external `ArrayBuffer` over the array's memory; at another
  address it is a copy, since a typed array needs its element alignment.
- **Ownership.** A batch `arrowNextBatch` hands out is released when the last
  external `ArrayBuffer` over it is collected (a count per batch), or at once
  when it has none. The schema and the batches never read are released by
  `arrowClose`, or by the result's finalizer if it is never called. Each struct
  is released once.
- **The types** are the exporter's set ([`src/arrow_ipc`](../src/arrow_ipc/README.md)):
  every integer and float width, bool, date32 and date64, timestamps of every
  unit, decimal128 and decimal256, time, duration and interval, utf8, binary and
  their large forms, dictionaries with an integer index of up to 32 bits (64-bit
  indices are refused: apache-arrow 21.2.0 cannot read them), list, struct, map, and
  sparse and dense unions. `readArrowStream(addon, capsule)` returns an
  `apache-arrow` `Table`, and refuses any other format from the schema, before
  it reads a batch, with `UnsupportedOperation`
  (`column "<name>": Arrow format "<format>" is not supported`, a nested column
  named by its path, `outer.inner`).

[`package.json`](package.json) is private and names `apache-arrow` as a peer
dependency at `^21.2.0`, the range the tests run: they use the pinned 21.2.0
([third_party/node](../third_party/node/README.md)). The module is a source of
the package like the others, compiled into `dist/` and type-checked by
`:typecheck`; `:arrow_test` measures its coverage.

## Why `dlopen` at `load`, not a NEEDED dependency

`libkomira` is a Mojo shared library: it needs the Mojo runtime and its native
owners beside it in `lib/` (its run path is `$ORIGIN/lib`). The build offers it
as a directory, `//src/so:libkomira[runnable]` (the gated library with
`lib/` beside it), and Buck2 has no edge that links a C target against a
`mojo_shared_lib` yet. A NEEDED entry with an rpath would also fix the
library's place when the addon is built, and a wrong or missing library would
be a loader error before JavaScript runs. With `dlopen` the host gives the
path, the addon checks the ABI major version and names a missing symbol, and
every failure is a JavaScript `Error`. The library is never `dlclose`d: the
Mojo runtime does not support being unloaded, and a session finalizer may run
late.

## The session thread

Each session owns one native thread, started by its first call. A call on a
session checks its arguments, queues itself and returns a Promise; the thread
runs the session's calls one at a time in the order they were made, and a
thread-safe function settles each Promise on the JavaScript thread. So a
context is used by one thread at a time (the ABI's rule), the event loop
never waits on the library, and two sessions run at once. The thread-safe
function is referenced only while a call is pending: a pending call keeps the
process (or the worker) alive, an idle session does not. A call is cancelled
only through its run handle (`planStreamRun`, [above](#cancel-and-progress));
the thread itself is never interrupted.

`freeSession` refuses new calls on the session at once (`KOMIRA_SESSION_FREED`)
and queues the destruction of the context behind the calls already made, so a
context is never destroyed under a running call; the calls made before it
still run and settle, then its Promise settles. A session that made no call is
destroyed before `freeSession` returns.

## Errors

A call whose status is not zero rejects with an `Error` with `status` (the number),
`code` (`KOMIRA_ERR_ENGINE`, ...), `lastError` (the session's last error text,
read with the two-call protocol), `lastErrorCode` (its named code,
`komira_last_error_code`'s, empty for none) and `lastErrorStep` (its
`KOMIRA_STEP_*` number, `komira_last_error_step`'s, 0 for none), each read on the
session thread right after the call; a library older than 1.7 gives an empty
code and step 0. The message is
`<function> failed (status N): <lastError>`. Misuse of the addon itself throws,
synchronously and before anything is queued, with a `code` and no `status`: a `TypeError` `KOMIRA_ARG` for an argument of the
wrong kind (a path with a NUL byte included), `KOMIRA_SESSION_FREED`,
`KOMIRA_NOT_LOADED`, and from `load` `KOMIRA_LOAD_FAILED` (the loader's
message), `KOMIRA_ABI_MISMATCH` (with the library's version),
`KOMIRA_MISSING_SYMBOL` (with the name) and `KOMIRA_LOADED`, and from `newSession`
`KOMIRA_ABI_TOO_OLD` (options on a library older than 1.4) and `KOMIRA_CTX_REFUSED` (a NULL context), and from `sql`,
`planStream`, `planStreamRun`, `parquetSource`, `sealCredential`, `addSqlBinding` and `bindSource`
`KOMIRA_ABI_TOO_OLD` (a library older than the call). `planStreamRun` rejects with
what its progress callback threw, when it threw.

The Arrow import rejects a failed stream callback with `code`
`KOMIRA_ARROW_STREAM`, `status` (the callback's status, an errno value),
`lastError` (`get_last_error`'s text, empty when there is none) and the message
`get_schema failed (status N): <lastError>` (or `get_next`); so does `sql` when
the stream `komira_sql_stream` filled fails as it is drained. A stream or an
array that breaks the C Data Interface is `KOMIRA_ARROW_INVALID`, naming the
column (`column "a.b": buffer 1 is NULL`, `the batch: ...` for the batch itself).
A closed result is `KOMIRA_ARROW_CLOSED`. A value that is not a capsule or a
result, and a capsule imported before, are `TypeError`s `KOMIRA_ARG`.

## The session

A session is an external over a heap box that holds the context handle and its
thread's queue. The external is tagged, so a value another addon made is
refused. Each pending call holds a reference to the external, so a session is
finalized only when no call is pending. Its finalizer stops and joins the
session's thread and destroys the context if `freeSession` has not, so a
context is destroyed once. When an environment is torn down (a worker that is
terminated, the process at exit) while a call runs, the teardown waits for the
call to return, then destroys the context.

## The npm packages

`:package` (`@komira-ai/komira`: `dist/`, `LICENSE` and `NOTICE`), `:package_linux_x64`
(`@komira-ai/komira-linux-x64-gnu`: the addon, `//src/so:libkomira[dist]` as it is at `native/`,
and the wheel's licence files) and `:package_macos_arm64` (`@komira-ai/komira-darwin-arm64`: the
same for macOS arm64, the Mach-O addon and libkomira's macOS directory, `libkomira.dylib` and the
three Mojo runtime libraries) are the tarballs `npm pack` would write, by `npm_tarball`
([tools/build/package/README.md](../tools/build/package/README.md#the-npm-packages)): byte for byte
reproducible, read back by their `[check]`, and refused when a file is not one the manifest's `files`
names, when a native library needs what the platform does not give (a Mojo runtime library missing
among them), or when the manifest's `repository.url` is not komira's. Each carries its manifest here
stamped: unstamped, as in a pull request, it is `0.0.0` and stays private; the release stamp gives
`0.1.<N>`, the wheel's version, on the package and on every optional dependency it names.
`package.json` lists every platform package; a main package names only those published with it
(`optional_dependencies`): `:package` the linux-x64 one, and `:package_with_macos_arm64` (the same
files) the linux-x64 and the darwin-arm64 ones. The release sets
`//release:npm_packages` (`:package` and `:package_linux_x64`) and
`//release:npm_packages_macos_arm64` (`:package_with_macos_arm64`, `:package_linux_x64` and
`:package_macos_arm64`) take them, and
[`npm.yml`](../docs/ci.md#npmyml-publishing-the-npm-packages) builds and tests them on every push
to `main`, takes the second when the macOS install test passed and the first when it did not, and
publishes it while `release/npm_publish.txt` says `publish: on` (it does), under the dist-tag
`next`; it moves `latest` to that version only after the TypeScript task examples passed against
it as npmjs.com serves it, on Linux and on a farm Mac
([Staged, then latest](../docs/ci.md#staged-then-latest)).
`:package_macos_arm64` is built for darwin-arm64 on the farm's macOS workers by npm.yml's macOS job
alone, never by a pull request.

`:install_test` installs them as a user does: the pinned npm 11.21.3
([third_party/node](../third_party/node/README.md)) runs `npm install --offline --ignore-scripts
--engine-strict` in an empty project whose `package.json` depends on `:package` alone and overrides
every other name to its tarball, so npm resolves the platform package (from the main package's
`optionalDependencies`, by `os`, `cpu` and `libc`), the peer `apache-arrow` and its dependencies
to `:package_linux_x64` and the pinned tarballs, and reaches no registry
([tools/build/node/README.md](../tools/build/node/README.md), `npm_install_test`). A package npm
marks as having an install script fails it. Then the files of [`install/`](install/) run in that
project and import the package by its name. Among them,
[`install/objectstore.test.ts`](install/objectstore.test.ts) binds Parquet objects of loopback
stand-ins for S3 and Azure Blob ([`install/store_fakes.ts`](install/store_fakes.ts), which check
each request's SigV4 or Shared Key signature, or its SAS) with `files` and `addSqlBinding`: one
object and a glob of two answer the rows and column types of the same bytes read locally, no request
carries a secret, and a wrong S3 secret or key id, Azure key or SAS is refused at bind as the store's
refusal, naming no secret, until the same credential name is sealed again with the right value; and
`scanParquet` of the same objects, by `files` and by `cloudOptions`, answers and is refused the same way. Each pinned Node.js line, 22.23.5, 24.21.0 and
26.13.1, is its own action (`[node_22]`, `[node_24]`, `[node_26]`).

`:install_test_macos_arm64` is the same test on macOS arm64, on a macOS worker, in npm.yml's macOS
job only: npm installs `:package_with_macos_arm64`, resolves its platform package to
`:package_macos_arm64` (the only one whose `os` and `cpu` match), and the same files run on the
macOS Node.js of each line, run by the macOS build of `node_act`. They load the ad-hoc-signed addon
and `libkomira.dylib` from the files npm wrote, which the loader refuses if it will not run them (an
invalid signature, or a quarantine Gatekeeper rejects): the load is the test of those files, not a
read of their attributes.

### Installing it as anyone does

Once published, the package is installed the same way on Linux x86_64 (glibc) and on macOS arm64,
with Node.js 22.12 or later and npm 7 or later, which installs the peer `apache-arrow` itself:

```sh
npm install @komira-ai/komira
npm pkg set type=module
```

The second command makes the folder an ES module package: the package is ESM only, and its
examples ([`docs/tasks/`](docs/tasks/)) use `import` and top-level `await`, which TypeScript
refuses in a `.ts` file of a package with no `type` (`TS1295`). npm picks the platform package by the host's `os`, `cpu` and `libc` from the main package's
`optionalDependencies`; no other step, flag or install script is needed. npm.yml publishes the
packages on every push to `main` (`release/npm_publish.txt` says `publish: on`); until its first
publish, the registry answers this command with `E404`.

[`//node/docs/tasks:install_from_registry`](docs/tasks/BUCK) holds the command to what it gives a
user: `node_act registry-install`
([tools/build/node_tools](../tools/build/node_tools/README.md)) serves `:package`,
`:package_linux_x64` and the pinned `apache-arrow` closure from a registry of its own on
127.0.0.1, runs exactly `npm install @komira-ai/komira` and `npm pkg set type=module` in an
empty folder with the pinned npm, and type-checks and runs every TypeScript task example of
[`docs/tasks/`](docs/tasks/) there with the pinned Node.js 24, holding each one's output to its
`expected_output.txt` byte for byte. Unlike `:install_test`, npm resolves every package by its
name from a registry, as from registry.npmjs.org, and the project names nothing but what the
command writes. A request for a package outside the set fails the run, so nothing comes from the
network. `:install_from_registry_macos_arm64` is the same on a farm Mac, with
`:package_with_macos_arm64` and `:package_macos_arm64`; its registry answers the linux-x64 package
404, which npm skips as an optional dependency of another platform. npm.yml runs the first in its
`test` job and the second in its macOS job, both with the release stamp, before the publish.

| file | what it proves |
|---|---|
| [`install/install.test.ts`](install/install.test.ts) | npm installed the main package, of its platform packages only the host's, `komira-linux-x64-gnu` or on macOS `komira-darwin-arm64` (marked optional, with its `os`, `cpu` and `libc`), and `apache-arrow` 21.2.0 as the peer the project does not name; the package by its name is the one in `node_modules`, at its `package.json`'s version (`0.0.0` or `0.1.<N>`), as is its platform package; its public names exactly; the environment holds no Mojo, conda or `DYLD_` variable and its one library path is node's C++ runtime (`libgcc_s.so.1` and `libstdc++.so.6`, with `libatomic.so.1` on Node 26, nothing else; on macOS a directory with no library); libkomira loads (ABI major 1), and the addon, `libkomira.so` (`libkomira.dylib`) and the three Mojo runtime libraries are mapped from the installed platform package and from nowhere else (`process.report`'s shared objects); `SELECT 1 AS n` is one INT32 row, a `Table` and `RecordBatch`es of the installed `apache-arrow` (`instanceof`); a `GROUP BY` over the Parquet, CSV and NDJSON fixtures ([`install/fixtures/`](install/fixtures/), the same eight rows) answers DuckDB's rows and BIGINT columns |
| [`install/commonjs.test.cjs`](install/commonjs.test.cjs) | `require()` of the package by its name from a `.cjs` file gives its public names and its `package.json`'s version, and its `Session` answers `SELECT 1` |

## Tests

`:package_test` runs the package's behaviour tests, [`tests/*.test.ts`](tests/), with node stripping
their types; each file is its own process. Its covered sources are `src/*.ts` but
`src/arrow_import.ts`, which `:arrow_test` measures: every one must be loaded and their lines and
branches together must each be at least 99% covered, or the target fails. It stages the platform
package as npm lays it out (`node_modules/@komira-ai/komira-linux-x64-gnu/` with the addon and
`//src/so:libkomira[dist]` as `native/`), the pinned `apache-arrow` as the peer dependency
(`node_modules/apache-arrow/`), the compiled `dist/`, the stand-ins below,
and the CPU-level fixtures and table of choices of the Python selector
([python/tests/fixtures/isa_variants](../python/tests/fixtures/isa_variants/README.md)). Every test
that loads plants its host, so no real `/proc/cpuinfo` is read.

Every node action runs the pinned linux-x64 node, so the tests that load the real library
(`:load_test`, `:session_test`, `:package_test`) take it through `:libkomira_linux_x86_64`, an alias
of `//src/so:libkomira` configured for linux-x86_64 whatever the platform of the target. On a macOS
target platform they still stage the Linux library, which the Linux-executed node loads.

| file | what it proves |
|---|---|
| [`exports.test.ts`](tests/exports.test.ts) | the public names exactly, in the sources, in `dist/`, by the package's name through its `exports` map, and from CommonJS's `require`; importing opens no addon; `dist/` holds a `.js` and a `.d.ts` per source and imports `.js` siblings; `version` is the manifest's; the manifest's type, engines, peer, exports, files, optional platform packages at the package's version, and no bin, scripts or dependency |
| [`errors.test.ts`](tests/errors.test.ts) | the class tree and names; `status`, `code` and `step` default to null; the step names of the five numbers and null for any other; only status -3 with an unsupported-construct code is an `UnsupportedOperation`; a failed C call keeps its status, takes the engine's text as its message (the addon's when there is none) and its code and step, an empty code and an unknown step being null; a stream `sql` could not drain keeps its message with no status; a `KomiraError` is returned as it is; an unknown status has no code; the addon refusing its own use, and a thrown non-Error, have no status |
| [`platform.test.ts`](tests/platform.test.ts) | the package name of each release platform; a host with none (no glibc, riscv64, darwin x64, win32) refused by name; an installed package found, the staged one by default; one not installed, and one whose `exports` hides its `package.json`, refused with their messages; the default host |
| [`cpu.test.ts`](tests/cpu.test.ts) | features are a whole word on the key's own lines that every processor lists; the x86-64-v3 check passes v3 and v4, refuses westmere and core2 and a second processor without `movbe` naming the missing flags in order, refuses an unreadable cpuinfo, and reads nothing off Linux x64; a directory without a manifest is its single library |
| [`variants.test.ts`](tests/variants.test.ts) | the selector on the Python selector's table of choices, the fallbacks of one missing feature, one processor, `vmx flags` and a partial word, arm64's `Features`, the manifest read as written, a relative directory, no cpuinfo read for a manifest without features, and each refusal (unreadable cpuinfo, a host without a feature key, a missing, non-UTF-8, empty or malformed manifest, a path outside the directory, a missing or directory variant file with no lower level loaded, a `VARIANTS` that is a directory or a broken link) |
| [`load.test.ts`](tests/load.test.ts) | a host with no package and a CPU below x86-64-v3 refused before any addon is opened; a missing addon, one that is not ELF, a directory without libkomira and a library of ABI 2.0 each refused with the loader's or the addon's words; the v3 file of a variants directory loaded rather than its floor (an ABI 2.0 stand-in); the same directory again is the same library with no CPU read, and another is refused |
| [`session.test.ts`](tests/session.test.ts) | against a stand-in of ABI 1.1 whose `komira_register_parquet` fails: the engine's status and text, with no code and no step; every wrong argument and option a `TypeError` or `RangeError` before the library is called; an option on that library a `KomiraError` naming ABI 1.4 and 1.1, making no context, and `sql` one naming ABI 1.3 and 1.1, the session still working; a query that is not a string a `TypeError`, a NUL byte or a lone surrogate a `RangeError`; the CSV and NDJSON registrations refused by name; close frees once and a closed session refuses each call; a call made before `close` still runs and settles while later calls are refused at once, and `await using` settles after its session's call and free; `using`, `await using` and both dispose symbols close |
| [`register_args.test.ts`](tests/register_args.test.ts) | against a stand-in whose refusal is the name and path `komira_register_parquet` received: each call passes its own table name unchanged; a string path as given, a `file:` URL as its decoded path, a relative path resolved against the working directory at the call (two directories, `..`, and `~` not expanded); the module-level call through the default session |
| [`options.test.ts`](tests/options.test.ts) | against a stand-in of ABI 1.9 whose contexts hold the call that made them: no option is `komira_ctx_new`, and `threads` and `memoryLimit` reach `komira_ctx_new_with_options` as its arguments (0 for one left out), at 1 and at 2**53 - 1; a session with options is freed once; an engine that cannot start with the options is a `KomiraError` naming them, making no session; a wrong option is refused with the library loaded, making no context |
| [`engine_errors.test.ts`](tests/engine_errors.test.ts) | against a stand-in of ABI 1.9 that refuses with a scripted status, step and code: every code of the error table (the Python package's) rejects with its class (`UnsupportedOperation` for that row, else `KomiraError`), its code and no step; the code picks the class before the step; `MEMORY_BUDGET_EXCEEDED` at `execute`; each step with no code; an unknown code kept and an unknown step null; a status other than -3 unclassified but keeping its code and step; a good call after a refusal. Each by its whole message |
| [`abi_1_4.test.ts`](tests/abi_1_4.test.ts) | against a stand-in of ABI 1.4: the options reach `komira_ctx_new_with_options`; a refusal has no code and no step, and is not classified; `addSqlBinding` is refused naming ABI 1.10 and 1.4, `scanParquet` of a `files` source naming 1.15 and 1.4, and the session takes its next call |
| [`files.test.ts`](tests/files.test.ts) | each credential kind, `AMBIENT` and `ANONYMOUS`, and each `files` source show their secrets as `<set>` in `String` and `util.inspect` and have no own property (`JSON.stringify` is `{}`, `structuredClone` carries nothing); every wrong name, option, location and setting refused by type and value with its whole message, quoting no value, at the bounds (128-character names, 4096 bytes of UTF-8); a `GcpServiceAccount` file and a local location resolved at the call; a credential of another store refused; the `WireBoundSource` bytes exactly, a two-byte length among them, with no secret; on the real library a local file bound with `files` answers the same rows and column types as the same file registered, and binding the name again replaces it; a wrong name or source and a closed session refused before the library; the library's refusals (a plaintext `gs://` endpoint, `AMBIENT` on `s3://`, an `https://` location) with their class, status, code and step, quoting no secret; the README's object-store example is the rank-31 task example byte for byte |
| [`frame.test.ts`](tests/frame.test.ts) | over a stand-in reader of a Parquet schema: the plan each verb and expression builds, node by node, with its output fields; the source each path gives (one file, a glob, a directory, hive partitioning on and off); every refusal by its class and full text; a frame is never changed by a verb |
| [`frame_verbs.test.ts`](tests/frame_verbs.test.ts) | over stand-in readers of a Parquet schema and of CSV and NDJSON bindings: the scan of a binding and the separator and header it is read with; the plan `sort`, `head`, `limit` and `withColumns` build and the order a sorted frame keeps through the verbs after them; the cast each pair of types lowers to; every refusal by its class and full text |
| [`frame_exprs.test.ts`](tests/frame_exprs.test.ts) | over a stand-in reader of a Parquet schema: `when`, `coalesce`, `concatString`, `date`, `len`, date literals, `fillNull`, `isIn`, the math functions, the regular expressions and slices of `str`, the parts of `dt` and the casts from text and decimals: the type each gives, the node an argument changes, a replacement and a `RegExp` as the engine takes them; every refusal by its class and full text |
| [`frame_window.test.ts`](tests/frame_window.test.ts) | over a stand-in reader of a Parquet schema: the windows each window method gathers and their partitions, the order a sorted frame keeps through them, a broadcast beside an aggregate; every refusal by its class and full text |
| [`frame_goldens.test.ts`](tests/frame_goldens.test.ts) | each program of [`tests/frame_programs.ts`](tests/frame_programs.ts) and [`tests/reshape_programs.ts`](tests/reshape_programs.ts) encodes to the bytes of its golden in [`tests/fixtures/frame_plans`](tests/fixtures/frame_plans), which `//python/tests:frame_plan_goldens_test` holds the Python polars surface's plan of the same program to; every golden decodes and re-encodes to itself |
| [`frame_join.test.ts`](tests/frame_join.test.ts) | over a stand-in reader of a Parquet schema: the columns each join kind gives in polars' order, keys named differently on each side, the right side renamed apart from the left and under its sort; the path, format and codec each sink writes; every refusal by its class and full text |
| [`frame_reshape.test.ts`](tests/frame_reshape.test.ts) | over a stand-in reader: the plan each form of `unique`, `dropNulls`, `unpivot` and `concat` gives and the row order it keeps or drops; every refusal by its class and full text |
| [`frame_reshape_run.test.ts`](tests/frame_reshape_run.test.ts) | on the real library: each program of [`tests/reshape_programs.ts`](tests/reshape_programs.ts), over a table with nulls and over no row of it, answers its entry of [`reshape_answers.json`](tests/fixtures/reshape_answers.json), which `//python/tests:frame_reshape_run_test` holds the same program in Python to |
| [`frame_run.test.ts`](tests/frame_run.test.ts) | against a stand-in of ABI 1.12: `collect` resolves with the `Result` of `komira_plan_stream_run`; an aborted `collect` rejects with status -6, `QUERY_CANCELLED`, and the session runs the next call; `progress` is called; wrong options and a closed session are refused; a sink whose answer is not one row of `Count` is a `KomiraError`; a join of two sessions' frames is refused |
| [`frame_sources.test.ts`](tests/frame_sources.test.ts) | the source a URL and each store's `cloudOptions` name, and every refusal by its class and full text, quoting no value; on the real library, a local `files` source of Parquet, CSV and NDJSON answers as its path does and is read again at each collect, a URL no store reads rejects `collect` with `STORAGE_URL_REFUSED`, and a store with no credential with `CREDENTIALS_NOT_FOUND` |
| [`frame_text.test.ts`](tests/frame_text.test.ts) | over a stand-in reader of a Parquet schema: the node each `str` function lowers to and the type each read, truncation, epoch and total gives; the arithmetic of temporal columns; every refusal by its class and full text, a format quoted as the Python frame quotes it |
| [`frame_engine.test.ts`](tests/frame_engine.test.ts) | on the real library: the design's example, a directory, a glob and hive partitions answer; a CSV and an NDJSON file answer, sorted and limited; an unknown column and a missing file are refused; a cancelled `collect` leaves the session usable; each sink's file, read back, holds the frame's rows, their number is what the sink resolves with, and a file there is replaced; a join and a broadcast window answer |
| [`unknown_status.test.ts`](tests/unknown_status.test.ts) | a status libkomira does not define rejects with that number, no code and the addon's message |
| [`package.test.ts`](tests/package.test.ts) | the real library loads from the staged platform package's `native/` with the planted host; the real engine opens the Parquet file by path, URL and relative path against the working directory at the call, and again under one name; a session with `threads` and `memoryLimit` takes calls and is freed; a missing file is status -3 at the `bind` step, with the code and text the library's last-error calls give, and the session still works; the module-level call makes one default session and never closes it; a Parquet file of three rows the engine writes with `COPY` from a CSV file, registered and queried, answers its BIGINT values as an `apache-arrow` `Table` (and batch by batch), and `COPY` its `Count`; `SELEC 1` is status -3 `SQL_SYNTAX_ERROR` at `parse` and an unknown table `SQL_BIND_ERROR` at `bind` with the engine's exact text, the session answering the next query; an answer reads after its session is closed; the module-level `sql` runs on the default session |
| [`plan_tree.test.ts`](tests/plan_tree.test.ts) | the output field of each expression and plan node, decimal, interval and timestamp types among them, and the plan messages, against the engine's rules |
| [`plan_wire.test.ts`](tests/plan_wire.test.ts) | the encoder's messages, field by field, against [`plan.proto`](../src/plan_proto/plan.proto) as written; the engine's plan goldens decode and re-encode byte for byte; protoc's rules of defaults, order, packing, negative integers and unknown fields; every malformed input refused by name |
| [`sql.test.ts`](tests/sql.test.ts) | against a stand-in of ABI 1.9 ([`tests/fake_sql.c`](tests/fake_sql.c)) whose `komira_sql_stream` answers fixed queries: `toArrow` is one `Table` of the user's `apache-arrow`, with its schema and its two batches in order, and `for await` yields the same `RecordBatch`es; every second read, whichever way each reads, rejects with "the result was already read", and so does a read after a loop left early; an answer of no batch is an empty `Table` with its schema; an answer reads after its session is closed; a batch that breaks the C Data Interface rejects the read with a `KomiraError` naming the column, and an Arrow type the package does not read is an `UnsupportedOperation`, both ways of reading; a failing `get_next` rejects `sql` with the stream's text and no status, and the session answers the next query; refusals carry -3, the engine's text, the code and step the library gives and the class the code picks, each step by name, none for 0 or 9, and an unknown code as it is spelt; `registerParquet`'s refusal its step and no code; the module-level `sql` makes one default session and never closes it |
| [`default_session.test.ts`](tests/default_session.test.ts) | a worker thread makes a default session of its own, once for two calls, and the main thread's is untouched |
| [`missing_runtime.test.ts`](tests/missing_runtime.test.ts) | a native directory of the real library with `libMSupportGlobals.so`, one of the three Mojo runtime libraries, left out (`//tools/build/package/libkomira:dist_without_msupport`) is a `LibraryLoadError`, no other class, whose message names the library it tried and the missing file |

`:sql_conformance_test` runs every case of the SQL conformance corpus
([`src/tests/conformance/komira_sql_conformance`](../src/tests/conformance/komira_sql_conformance/README.md))
through `Session.sql` on the real engine and holds each answer to the one the pinned DuckDB
committed, or to its line in the corpus's `refusals.tsv` or `differences.tsv`; with it, the runner's
own tests and a fixture corpus with one wrong answer that must fail the run
([`tests/conformance`](tests/conformance/README.md)).

The addon's own tests:

| target | what it proves | the defect it catches |
|---|---|---|
| `:load_test` ([`load.test.mjs`](load.test.mjs), [`capacity.test.mjs`](capacity.test.mjs)) | the addon exposes exactly its calls; calls before `load` say not loaded; `load` refuses a non-string, a NUL byte, a missing file (with the loader's message), a library of ABI 2.0 and one of 0.999 (stand-ins built from [`tests/fake_libkomira.c`](tests/fake_libkomira.c)), one without `komira_plan_render`, one without `komira_csv_binding` and one without `komira_json_binding`, one of 1.3 without `komira_sql_stream`, one of 1.4 without `komira_ctx_new_with_options`, one of 1.7 without `komira_last_error_code`, one of 1.8 without `komira_plan_stream`, one of 1.11 without `komira_parquet_source` and one of 1.12 without `komira_plan_stream_run` (stand-ins built from [`tests/fake_sql.c`](tests/fake_sql.c)), and each refusal leaves the addon unloaded; the real library loads, reports 1016, loads again as a no-op, and another path is then refused; with a stand-in that writes into each result the capacity it was given and the length it reported, `parquetSchema` and `planRender` pass exactly the reported length as the second call's capacity | an ABI check that is missing or accepts a higher major version, a missing symbol that is not named, a refused library that stays half-loaded, a second path ignored, a second call with more room than the reported length |
| `:session_test` ([`session.test.mjs`](session.test.mjs)) | the version; a missing file rejects with an `Error` with status -3, code, `lastError`, `lastErrorCode`, `lastErrorStep` 2 (bind) and the message ending in it; `newSession` with no option, 0, either option and both makes a session that takes calls, and refuses an option that is not an integer from 0 to 2**53 - 1 with no context made; a good call on the same session after a refusal; `parquetSchema` of the fixture ([`src/so`](../src/so/tests/fixtures/two_columns.parquet)) is a `Buffer` equal to the bytes the C ABI returns (frozen as hex), twice; `planRender` of the scan plan the C gates render, from a `Buffer` and from a view with an offset; bytes that are not a plan (and an empty array) are status -3 with a last error; arguments of the wrong kind, another addon's external and a NUL byte are `TypeError`s without a status; `freeSession` twice calls `komira_ctx_free` once and a freed session is refused; five sessions never freed are each freed once by their finalizers, and five freed by `freeSession` are not freed again by theirs; a session whose calls ran on its thread and that is never freed is freed once by its finalizer; `addSqlBinding` seals a credential and binds a local source, and names `komira_credential_add`, `_set`, `_seal` or `komira_add_sql_binding` when that call fails, with the library's text, quoting no value; each argument of the wrong kind is a `TypeError` before anything is queued; `parquetSource` (of the fixture and of a glob over its folder), `csvBinding` (both `allVarchar` values) and `jsonBinding` of files the test writes answer bytes that name the file and its columns; a URL, an unknown Hive mode and a missing CSV or JSON file are refused at the bind step, with the named code where the library gives one; `planStream` and `planStreamRun` refuse bytes that are not a plan at `decode`, with no progress reported and under an aborted signal too; `sealCredential` seals a credential and names `komira_credential_seal` with the library's text when it refuses one | an error without its status or last error; a credential call that fails unnamed or quoting a value; a truncated or empty result; an offset ignored; a double free; no finalizer; a finalizer that frees again; a foreign external read as a session; a finalizer that never frees a session that made calls, or frees it twice |
| `:plan_test` ([`plan.test.mjs`](plan.test.mjs), [`plan_abi.test.mjs`](plan_abi.test.mjs)) | over a stand-in of ABI 1.12 ([`tests/fake_sql.c`](tests/fake_sql.c) as `:fake_plan`, which reads a plan's bytes as text and journals its credential and run handle calls): `planStream` drains the plan's stream, from a `Buffer` and from a view with an offset, and rejects a refused plan with its status, last error, code and step, an empty plan as bytes, and a failed drain with the drain's error; `planStreamRun` makes one run handle per call and frees it once the call settles, whether it resolves or rejects; an abort while the plan runs rejects with -6, `KOMIRA_ERR_CANCELLED`, `QUERY_CANCELLED` and step 5, and the session takes its next call; a signal already aborted gets no listener and cancels a plan that runs, while a plan refused before it runs keeps its refusal; the listener is attached while the call is pending and gone after it settles, and a later abort does nothing; the progress callback gets the final reading once before the Promise settles and is never called with 0 of 0; a callback that throws cancels the run, is called once, and the call rejects with what it threw (on the final reading too, dropping the answer); `parquetSource`, `csvBinding` and `jsonBinding` pass each argument through and resolve to the library's bytes, and their refusals name the call; `sealCredential` adds, sets each field and seals in the session scope in order, passing lengths and never values to the library's journal, and a refusal names the call that failed, stops the calls after it and quotes no value; each argument of the wrong kind is a `TypeError` before anything is queued, with no run handle made and no listener attached; a freed session is refused. Over the stand-in of ABI 1.9: `planStream` and the CSV and JSON bindings answer, and `planStreamRun`, `parquetSource` and `sealCredential` throw `KOMIRA_ABI_TOO_OLD` naming both versions, queueing nothing | a cancel that does not reach the run, or reaches a later one; a run handle leaked or freed twice; a listener or timer left behind; progress lost at the end, repeated or reported as 0 of 0; a callback's exception swallowed or left uncaught; an argument passed to the wrong parameter; a credential value in a message; a call of a newer ABI made on an older library |
| `:thread_test` ([`thread.test.mjs`](thread.test.mjs)) | over a stand-in ([`tests/fake_latch.c`](tests/fake_latch.c)) that journals each call with its context and thread, holds a call at a gate until the test opens it (through the test addon [`tests/fake_control.c`](tests/fake_control.c)), and refuses a call on the JavaScript thread, two at once on one context and one from a second thread: four calls on one session run one at a time, in call order, on one thread that is not the JavaScript thread, and settle in that order, a failure among them included; a call after a failed one succeeds; a call on a second session settles while the first session's call is held, on another thread; `freeSession` while a call is held refuses later calls at once, frees nothing until the held call and the call queued behind it have run, settles after them (a second `freeSession` with it, a third at once) and frees once; `freeSession` of a session that made no call frees it on the JavaScript thread before it returns; a plan changed after its call was queued, and an empty plan, are rendered as they were when the call was made; a session dropped while its call is held is not finalized through 50 collections, and after the call settles is freed once, on the JavaScript thread; in a worker thread, a session runs on a thread of its own, its held call keeps the worker alive until its result is posted, and the worker then exits by itself with the session freed once; a worker terminated while its call is held exits and frees the context once | calls run on the JavaScript thread; two calls at once on one context; calls out of order; sessions that share a thread; a context freed under a running call or before a queued one; a second `freeSession` that settles before the free; a plan read after the caller changed it; a session finalized while its call is pending; a pending call that does not keep a worker alive; a session that keeps an idle worker alive or is not freed at the worker's exit |
| `:arrow_test` ([`arrow_stream.test.mts`](arrow_stream.test.mts), [`arrow_import.test.mts`](arrow_import.test.mts)) | over streams of a stand-in producer ([`tests/arrow_stand_in.c`](tests/arrow_stand_in.c), an addon that builds a stream from a description and counts the releases of each stream's structs): the import releases the stream at once and holds the schema and batches; the schema and each batch are described exactly, every buffer at its exact length; a batch is released once, and not while its buffers are alive; a misaligned buffer is copied, and a batch of copies only is released when it is read; `get_schema` and `get_next` failures reject with the status and the last error (or the status alone), with everything released once; a released schema, a schema that is not a struct, eleven malformed arrays, a value that is not a capsule or a result, a capsule imported twice and a closed result are refused by name; a result never closed is released by its finalizer. Through `readArrowStream` ([`src/arrow_import.ts`](src/arrow_import.ts), whose lines and branches must each be at least 99% covered): every integer and float width, bool, dates, times, timestamps, durations, intervals, decimal128 and decimal256, utf8 and binary and their large forms, a dictionary whose memory two batches share, list, struct, map and both unions round-trip equal, with nulls; offsets in every kind of column and in the batch; names, nullability and metadata; an empty stream and a batch of NULL buffers; eleven formats the mapping does not know are refused with `UnsupportedOperation` by their full message, everything released; through `schemaOf` alone, a field with no name is the empty name at the top, nested and in a refusal's path, and `+us:` and `+ud:` are unions of no member; the pinned `apache-arrow` satisfies the peer range | a buffer of the wrong length or slot; an offset ignored, or not carried into a struct's children; a batch released early, twice or never; a misaligned typed array; a callback error lost or without its text; a column read as another type; a dictionary id or union type id mixed up |

The frozen schema bytes are what `libkomira` returned when the test was
written, checked by reading them: a protobuf message of two fields, `i64` and
`s`. The finalizer tests collect garbage with `gc()` (from
`v8.setFlagsFromString('--expose-gc')`) for a bounded number of rounds, and
count with `sessionStats()`, so they read no clock.
