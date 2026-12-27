# db

The backend-generic database layer that generated row types and the
database drivers compile against. It holds no driver: the SQLite driver is
`db_sqlite` and the Postgres driver is `db_postgres`.

- **Values and rows.** `DbValue` is a logical value tagged with one of the
  `LOGICAL_*` types (UUID, text, int4/int8, float4/float8, bool, bytes,
  timestamptz, jsonb, text array) and carried in a canonical text form, or a
  typed NULL; it never carries a backend's type id. `DbRow` is one result row
  with typed getters (`get_text`, `get_int8`, `get_opt_int4`, ...);
  `DbRows` is a result set. `DbColumn` describes one column. `Uuid`
  (`from_hyphenated`, `generate_uuidv7`) and `Timestamptz` (microseconds
  since the Unix epoch) are the UUID and TIMESTAMPTZ field types.
- **Backends.** `Database` is the backend-neutral trait: transactions plus
  nine structured operations (get/put/delete by key, filtered and locked
  queries, conditional update, delete-where, create-if-absent, claim).
  `SqlDatabase` adds `execute`/`query`, the dialect, placeholder and `now()`
  spellings. The SQL text of the nine operations is rendered once, in
  `render_*`, and run by `sql_op_*`, so every SQL backend issues the same
  statements up to its placeholder and dialect spelling.
- **Structured-operation values.** `Pred` (`eq`, `ne`, `lt`, `le`, `gte`,
  `in_list`, `is_null`, `json_key_eq`, `array_contains`, ...), `Filter`
  (`all_of`, `any_of`, `just`, `none`), `Order` and `DbColVal` (a bound value,
  a `COALESCE` partial update, or a raw SQL expression).
  `classify_raw_expr` says what a raw expression means to a backend with no
  SQL evaluator: `<col> + 1`, `true`, `false`, `null` and a decimal integer,
  and nothing else.
- **Queues.** `DueQueue` claims a table's next due row, earliest due time
  first, under a lease written into the due column, and `release` ends the
  claim by a compare-and-set on the version: a stale claim's release changes
  nothing. It is built from `query_rows` and `conditional_update`, so it runs
  on every backend (see `due_claim.mojo`).
- **Typed storage.** `DbStorable` (the generated row-type contract), `Store`
  (a typed store over a `SqlDatabase`), `DbSchema`, `Migration` and
  `MigrationRunner`, `Pool` and `PooledResource`, and `to_proto_json` /
  `from_proto_json` for nested fields stored as JSON.

## Examples

Values carry a canonical text form; a row built from them reads back through
the typed getters:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from db import DbRow, DbValue, LOGICAL_INT4, LOGICAL_TEXT_ARRAY, Timestamptz, from_hyphenated, logical_type_name


def main() raises:
    var id = from_hyphenated("0192f1c4-5e2a-7b3c-8d4e-0123456789ab")
    assert_equal(id.to_hyphenated(), "0192f1c4-5e2a-7b3c-8d4e-0123456789ab")

    var tags = DbValue.text_array(["red", "blue"])
    assert_equal(tags.as_text(), "{red,blue}")
    assert_equal(tags.logical_type, LOGICAL_TEXT_ARRAY)
    assert_equal(String(logical_type_name(LOGICAL_INT4)), "INT4")

    var values = List[DbValue]()
    values.append(DbValue.uuid(id.bytes()))
    values.append(DbValue.text("widget"))
    values.append(DbValue.int8(Int64(42)))
    values.append(DbValue.null(LOGICAL_INT4))
    values.append(DbValue.timestamptz(Timestamptz.from_micros(Int64(1_500_000))))
    values.append(tags^)
    var row = DbRow.from_values(values, ["id", "name", "count", "rank", "seen_at", "tags"])

    assert_equal(row.col_count(), 6)
    assert_equal(row.get_uuid_hex(0), "0192f1c4-5e2a-7b3c-8d4e-0123456789ab")
    assert_equal(row.get_text(row.column_index("name")), "widget")
    assert_equal(row.get_int8(2), Int64(42))
    assert_true(row.is_null(3))
    assert_false(Bool(row.get_opt_int4(3)))
    assert_equal(row.get_timestamptz_micros(4), Int64(1_500_000))
    var back = row.get_text_array(5)
    assert_equal(len(back), 2)
    assert_equal(back[1], "blue")
```

Structured-operation values, the shared ORDER BY rendering, and what a
document backend may do with a raw expression:

```mojo module
from std.testing import assert_equal, assert_true
from db import DbColVal, DbValue, Filter, Order, Pred, RAWEXPR_INCREMENT, RAWEXPR_LITERAL, RAWEXPR_UNEVALUABLE, classify_raw_expr, render_order


def main() raises:
    var preds = List[Pred]()
    preds.append(Pred.eq("status", DbValue.text("pending")))
    preds.append(Pred.is_null("claimed_by"))
    var f = Filter.all_of(preds^)
    assert_equal(len(f.preds), 2)

    var order = List[Order]()
    order.append(Order.descending("created_at"))
    order.append(Order.asc("id"))
    assert_equal(render_order(order), "created_at DESC, id")

    var bump = DbColVal.raw_expr("version", "version + 1")
    assert_true(bump.is_raw_expr())
    assert_equal(classify_raw_expr("version", "version + 1").kind, RAWEXPR_INCREMENT)
    var lit = classify_raw_expr("revoked", "TRUE")
    assert_equal(lit.kind, RAWEXPR_LITERAL)
    assert_equal(lit.literal.as_text(), "true")
    # A cross-column read is not in the vocabulary: the backend must refuse it.
    assert_equal(classify_raw_expr("version", "seen + 1").kind, RAWEXPR_UNEVALUABLE)
```

A queue names its table, key, due and version columns, and the further
columns a claim hands back. `claim_next[RT](db, reactor, now_us, lease_us)`
takes the earliest due row, and `release[RT](db, reactor, claim, updates,
next_due_us)` ends the claim:

```mojo module
from std.testing import assert_equal
from db import DUE_CLAIM_CANDIDATES, DueClaim, DueQueue, DbRow, DbValue


def main() raises:
    var outbox = DueQueue("mail_outbox", "id", "next_attempt_at", "version", ["purpose"])
    assert_equal(outbox.due_col, "next_attempt_at")
    # One claim reads at most this many due rows, and tries them in due order.
    assert_equal(DUE_CLAIM_CANDIDATES, 8)

    # What a claim of row "m1" at now = 1 s for a 60 s lease hands back: the
    # version it wrote is the token its release must carry.
    var claim = DueClaim(DbValue.text("m1"), 3, 61_000_000, DbRow.from_values([DbValue.text("m1")], ["id"]))
    assert_equal(claim.key.as_text(), "m1")
    assert_equal(claim.lease_until_us, 61_000_000)
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/db`, version 0.1.0 (`mopm.toml`). The library is `src/db/`, its tests are `tests/`. It depends on async_rt, containers, json and uuid, sibling directories (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.async_rt >=0.1,<0.2`, `mojo-komira-ai.containers >=0.1,<0.2`, `mojo-komira-ai.json >=0.1,<0.2` and `mojo-komira-ai.uuid >=0.1,<0.2` as dependencies and holds none of those packages' files: installing `db` installs them with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure; `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/db:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.db-0.1.0-mojo1.1.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:db` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
