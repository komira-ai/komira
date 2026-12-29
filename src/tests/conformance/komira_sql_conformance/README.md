# komira_sql_conformance

The SQL conformance corpus: cases, each one SELECT over tables its corpus
builds in SQL, with the answer the pinned DuckDB
([third_party/duckdb](../../../../third_party/duckdb/README.md)) gives
committed beside it. Komira's answer to a query is DuckDB's answer
(AGENTS.md, B21); these are the answers a SQL end-to-end suite holds the
engine to. Each case is run again by the pinned DuckDB as a `sql_oracle`
build action ([tools/build/sql](../../../../tools/build/sql/README.md)), and
the action fails unless its answer equals the committed one byte for byte.
Test-only data: the corpora are SQL and TSV, and nothing komira builds is an
input except by the function coverage test below. Every case is run through
komira by the TypeScript package's runner (see "Runners" below), held to
its answer or to its line in one of two lists. Three corpora are also run
through komira in Mojo (the third, `scalar_fn`, by the function coverage
test below): pipeline_exec's `tests/test_sink_float_agg_duckdb.mojo` holds
the ungrouped aggregation sink to the answers of `agg_float_ungrouped`, and
sql_shell's `tests/test_run_sql_topn.mojo` holds `run_sql` to the answers of
each `order_by_limit` case with a LIMIT or an OFFSET.

```sh
./buck2 build //src/tests/conformance/komira_sql_conformance:corpus
./buck2 build //src/tests/conformance/komira_sql_conformance:join_shapes
./buck2 build //src/tests/conformance/komira_sql_conformance:join_shapes/inner_basic
./buck2 build //src/tests/conformance/komira_sql_conformance:compare_check
```

## Layout

| path | what it holds |
|---|---|
| `cases/<corpus>/tables.sql` | the corpus's tables: `CREATE TABLE` with every column's type, then its rows |
| `cases/<corpus>/<case>.sql` | one case: its row order line, comment lines, one SELECT (no `;`) |
| `cases/<corpus>/<case>.tsv` | the committed answer |
| `sql/answer.sql` | runs a case and writes its answer, `answer.tsv` |
| `sql/check.sql` | holds `answer.tsv` to the committed answer |
| `sql/compare.sql` | `first_difference(got, want)`: where two answers first differ |
| `sql/compare_check.sql` | `first_difference` over planted pairs |
| `tables.bzl` | `CORPUS_TABLES`, the tables of each corpus, and `corpus_tables`, which writes them as Parquet |
| `refusals.tsv` | the cases komira refuses by name, each with its refusal |
| `differences.tsv` | the cases komira answers otherwise than DuckDB, each with how its answer differs |

`:<corpus>/<case>` runs one case, `:<corpus>` every case of a corpus,
`:corpus` every case; `:<corpus>_answers` is a corpus's answers as one
directory, `<case>.tsv` each; `:<corpus>_tables` its tables as Parquet;
`:cases_tree` every case as one directory, `<corpus>/<case>.sql` each.

## A case

The first line of a case names the order its answer's rows are written in:

- `-- order: query`: the query's own ORDER BY decides it, and the order is
  part of the claim (the ORDER BY, LIMIT and OFFSET cases);
- `-- order: rows`: the answer is a multiset. The runner writes it as
  `FROM (<case>) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST`: sorted by
  the text of each column in turn, so two answers with the same rows are
  the same bytes. It sorts on the text, not the values: this DuckDB writes a
  DOUBLE it sorted on from its sort key, which holds no -0.0 (`SELECT f FROM
  t ORDER BY f` answers `0.0` for a row holding `-0.0`), and a corpus that
  tells -0.0 from 0.0 would lose it.

A case reads only its corpus's tables; `tables.sql` runs first, in the same
in-memory session. A DOUBLE in a table is a quoted literal cast to DOUBLE
(`'-0.0'::DOUBLE`, `'nan'::DOUBLE`): an unquoted `-0.0` parses as a DECIMAL,
which has no sign of zero.

## The answers

`sql/answer.sql` writes a case's answer with

```sql
COPY (FROM query(<the case, ordered as its first line says>))
TO 'answer.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
```

so a header line, then one line per row, TAB between cells, in DuckDB's CSV
spellings (komira_test_oracle's
[README](../../helpers/komira_test_oracle/README.md#expected-answers) lists
them): NULL is an empty unquoted cell and the empty string `""`; a row whose
one cell is NULL is an empty line; a cell holding a TAB, LF, CR or `"` is
quoted; a float is its shortest round-trip decimal, `nan`, `inf` or `-inf`.
COPY writes a column name the answer repeats with a suffix: `SELECT * FROM K
JOIN M ON K.k = M.k` has the header `k a k_1 b`.

Then (`sql/check.sql`) `answer.tsv` must equal the committed `<case>.tsv` byte for byte, or the
action fails with where they first differ:

```
corpus case: answer.tsv differs from the committed expected.tsv, line 2: got "1", want "2"
```

## The tables as Parquet

A runner of the corpus through an SDK reads no SQL but the case: it
registers each corpus's tables from Parquet files. `:<corpus>_tables`
([tables.bzl](tables.bzl)) runs the corpus's `tables.sql` in the pinned
DuckDB, then writes every table it created as `<table>.parquet`, a
sub-target `[<table>.parquet]` each. The tables are named in
`CORPUS_TABLES`, since `sql_oracle` declares its outputs before it runs;
the action fails, naming both lists, unless `tables.sql` created exactly
those tables, and analysis fails unless `CORPUS_TABLES` names exactly the
corpora of `cases/`.

## Runners

The runners of the corpus through an SDK run every case and hold it to its
committed answer, or to its line in one of two lists, which every runner
reads, so two languages cannot disagree on what komira answers:

- `refusals.tsv`: `<corpus>/<case>` TAB the refusal word for word, the last
  error komira_sql_stream leaves (`<step>: <reason>`). A case's query is its
  lines but the comment lines, trimmed and joined with a space, so a parse
  refusal's position reads line 1.
- `differences.tsv`: `<corpus>/<case>` TAB how komira's answer, written as
  this corpus writes DuckDB's, differs from the committed one: `header: got
  "<line>", want "<line>"` when the column names differ, `line <n>: got
  "<line>", want "<line>"` at the first row line that differs, or both,
  joined by `; `. These are known gaps, not passes.

A case listed that answers as DuckDB, a case refused or differing otherwise
than listed or not listed at all, and a line naming no case are each a
failure, so a fix and a regression both show as a changed line. The runners
that read the lists:

- the SQL shell's corpus runner, `//src/sql_shell:corpus_runner`
  ([src/sql_shell](../../../sql_shell/README.md), "The corpus runner"),
  which runs every case through the shell alone (bind and encode in its
  process, then libkomira's plan door) and holds it to its committed answer
  and the lists, the shell's own gap list besides; its failure ends with the
  lines to add to or remove from the lists;
- the SQL shell's `test_corpus_whole`
  ([src/sql_shell](../../../sql_shell/README.md)), which runs every case
  through `run_sql` and through the shell's plan door path and holds each
  path's line to the lists, written as the TypeScript runner writes it, by
  the host rule below;
- the TypeScript package's, `//node:sql_conformance_test`
  ([node/tests/conformance](../../../../node/tests/conformance/README.md)),
  whose failure ends with the lines to add to or remove from the lists. It
  stays until the TypeScript package no longer runs SQL.

## Regenerating

After a DuckDB bump, or to add a case, write the answers without comparing
them, then copy them over the committed ones and review the diff:

```sh
./buck2 build //src/tests/conformance/komira_sql_conformance:<corpus>_answers -c komira_sql_conformance.write=true --show-output
```

## The corpora

A corpus's cases are its case files (`ls cases/<corpus>/*.sql`, less
`tables.sql`). The counts are not written here, since a change that adds a case
would change them; from this directory, `ls cases/*/*.sql | grep -vc '/tables\.sql$'`
counts every case, and `grep -l '^-- order: query' cases/*/*.sql | wc -l` those
whose order is `order: query`.

| corpus | what it probes |
|---|---|
| `join_shapes` | INNER, LEFT, RIGHT, FULL, CROSS and NATURAL joins, ON and USING: keys with orphans, duplicates and a NULL on both sides, an empty side, DOUBLE keys with NaN and -0.0, string keys, a two-column key, a repeated column name |
| `set_operations` | UNION, INTERSECT, EXCEPT, each with and without ALL, over duplicates and NULLs, widened key types |
| `union_all` | UNION ALL: the common type of two or three branches (integers of each width signed and unsigned, FLOAT, DOUBLE, DECIMAL, timestamp units), recorded with `typeof`; NULLs in one branch, an empty branch, a second branch with other column names, ORDER BY and LIMIT after the last branch, aggregates under and over a union, integer literals |
| `pivot_unpivot` | PIVOT with sum, count (of rows, of a value, DISTINCT, of a VARCHAR), min, avg and max over BIGINT and DOUBLE values: a missing pair, a value no row has, a value the list leaves out, value and aggregate aliases, integer values, a whole-relation pivot, no rows; UNPIVOT leaving out and keeping NULLs, AS labels, VARCHAR columns, one column, a column spelled in mixed case; an alias in WHERE; an UNPIVOT of a PIVOT; a VARCHAR pivot value, which komira refuses |
| `subquery_cte` | scalar, IN, EXISTS and correlated subqueries, CTEs (with and without reuse) |
| `window_frames`, `range_frames` | window aggregates over ROWS frames, and RANGE frames by offset over integers, floats, NULL and tied keys, both directions |
| `order_by_limit` | ORDER BY direction and NULL placement, several keys, LIMIT and OFFSET (zero, past the end), ties in a group; `topn_*`: LIMIT with and without OFFSET over BIGINT, DOUBLE (NaN, inf) and text keys with ties at the cut and NULLS FIRST or LAST in both directions, total orders carrying `k`, and a 20000-row table `U` |
| `predicates_three_valued`, `conditional_exprs` | AND, OR, NOT, comparisons, IN, BETWEEN, LIKE and IS NULL over NULLs; CASE, COALESCE, NULLIF, IF in SELECT, WHERE, GROUP BY, aggregates and ORDER BY |
| `null_pattern_n<rows>`, `null_adversarial_n<rows>` | filters, aggregates and sorts over a table of `<rows>` rows (5 to 257, either side of 8, 16, 32, 64, 128, 192 and 256) whose text column mixes NULLs and empty strings |
| `aggregate_modifiers`, `aggregate_names`, `agg_exact_floats` | DISTINCT and FILTER on aggregates, grouping forms; median, quantiles and the other aggregate names with their output names; float aggregates over 50000 rows of dyadic rationals, whose sums are exact in any order |
| `agg_float_ungrouped` | SUM, AVG, MIN, MAX, COUNT and COUNT(*) of a DOUBLE and a FLOAT column with no GROUP BY: 4096 rows of non-dyadic values with NULLs, and small sets holding NaN (first, among values, only), +inf, -inf, both infinities, a sum past the double range, only NULLs, no row, and -0.0 |
| `scalar_fn`, `string_domain` | the scalar functions (math, string, date part) over a row each of edge inputs; string functions over Unicode, combining marks, NUL and empty strings |
| `numeric_domain`, `numeric_envelope` | arithmetic over every integer width signed and unsigned, FLOAT and DOUBLE, at their extremes (the rows that overflow are left out); comparisons and promotion across types |
| `cast_boundaries`, `temporal_domain` | CAST between types at their boundaries; date and timestamp parts, truncation and arithmetic, at the ends of months, leap years and before year 1 |
| `fn_positions`, `fn_postagg_positions` | the same function in each place a query can hold it: SELECT, WHERE, GROUP BY, HAVING, ORDER BY, over an aggregate, in a CTE |
| `cross_<type>` (one corpus per type) | one query shape per operator (filter, project, aggregate, group, sort, distinct, join) over a column of each type an Arrow file carries: integers, floats, DECIMAL(12,2), strings, dictionary strings, BOOLEAN, BLOB, DATE and the timestamp units |
| `surface_limits`, `ops_controls`, `bind_controls` | queries at the limits of the SQL surface (repeated runs, an aggregate over an aggregate, NaN and infinity, a reserved word as a column); small controls of common operations; the repaired twin of each query DuckDB refuses at bind time |

Dates: no table holds a date from 2025 or 2026; where a case needed one, it
was moved to the same day of 2024, 2028 or 2029, or 2015, and a
year-valued answer reads that year.

Not here: a case whose DuckDB answer is an error (an overflow, a domain
error, a bind or parse error), since a case's answer is a table; a case
whose rows depend on how DuckDB breaks a tie or the order it scans rows (a
ROWS frame orders by a key and then `k`, a LIMIT has an ORDER BY); and a
query calling a function DuckDB does not have.

## Tests

| target | what it proves | the defect it catches |
|---|---|---|
| `:corpus` | every case's answer, run again by the pinned DuckDB, equals its committed answer byte for byte | a committed answer DuckDB does not give; a DuckDB bump that changes an answer; a case or table edited without its answer |
| `:compare_check` | `first_difference` over planted pairs (equal, a changed cell, a changed header, a missing or an extra row, a missing or an extra final LF, a CR, an empty cell for `""`, nothing written, `-0.0` for `0.0`), each against the exact report it must give | a comparison that misses a difference or reports the wrong line |
| `tests//negative/sql_oracle:corpus_answer_differs`, `:corpus_unordered` (the self-test scenario `sql_oracle`) | the runner fails a case whose committed answer is wrong, and a case whose first line names no row order, each with its message | a runner that stopped comparing, or ran a case with no row order |
| `tests//negative/sql_oracle:corpus_tables_unlisted`, `:corpus_tables_not_created` (the self-test scenario `sql_oracle`) | the export of a corpus's tables fails, naming both lists, when its `tables.sql` creates a table `CORPUS_TABLES` leaves out, and when `CORPUS_TABLES` names one it does not create | an export that stopped holding the tables to the list, or held them in one direction only |
| `//node:sql_conformance_test` ([node/tests/conformance](../../../../node/tests/conformance/README.md)) | every case, run through the TypeScript package's `Session.sql` on the tables as Parquet, answers as DuckDB or is refused or differs exactly as `refusals.tsv` and `differences.tsv` say; a fixture corpus with one wrong answer fails that run | a wrong answer, a new or changed refusal or difference, a fixed case still listed |
| `//src/sql_shell:corpus_runner`'s `test_corpus_shell` and `test_wrong_answer` ([src/sql_shell](../../../sql_shell/README.md)) | every case, run through the SQL shell alone (bind and encode in process, then libkomira's plan door) on the tables as Parquet, answers as DuckDB or is refused or differs exactly as `refusals.tsv` and `differences.tsv` say, or is refused as the shell's `corpus_gaps.tsv` says; no list line names a case or corpus that is not there; a scratch copy of two cases with one committed answer wrong in one cell fails the run naming that case alone | a wrong answer, a new or changed refusal or difference, a fixed case or closed gap still listed, a corpus left out of the run |
| `//src/sql_shell:sql_shell`'s `test_corpus_slice` ([src/sql_shell](../../../sql_shell/README.md)) | the first 200 cases in byte order of `<corpus>/<case>`, each run through `run_sql` in process and through the SQL shell's library and libkomira's plan door on the tables as Parquet, answer the same canonical text or are refused with the same text, and the shell's refusals are exactly the slice's lines of `refusals.tsv` | a binder, encoder or plan door change that alters a case's answer or refusal on one path only |
| `//src/sql_shell:sql_shell`'s `test_corpus_whole` ([src/sql_shell](../../../sql_shell/README.md)) | every case, run through `run_sql` in process and through the SQL shell's library and libkomira's plan door, answers the same canonical text or is refused with the same text by both, and each path's line of `refusals.tsv` and `differences.tsv` is the line the lists hold; the cases the shell does not yet answer as `run_sql` are listed beside the test (`corpus_gaps.tsv`) with the shell's refusal | a binder, encoder, optimizer or plan door change that alters any case's answer, a column's type or a refusal, on one path or on both; a list line left behind |
| `//src/tests/helpers/komira_corpus_answer:komira_corpus_answer`'s `test_difference` | `answer_difference`, the comparison `test_corpus_whole` holds each answer by, over pairs of answers, each against the exact line it must give: on the reference host a NaN of the other sign differs and so does a transcendental case's DOUBLE 1 ulp off; on another host a NaN is alike a NaN of either sign and a transcendental case's DOUBLE within 4 ulp is alike, while 5 ulp, 1 ulp in a case calling no transcendental function, `-0.0` for `0.0`, `-inf` for `inf`, a NaN for a number, an integer, decimal or text cell that reads as a nearby DOUBLE, another cell count and another header all differ | a host rule that folds more than a NaN's sign and a transcendental's last digits, or that folds anything on the reference host |

## Function coverage

`function_coverage.tsv` says, for every name of `sql.sql_fn_table`'s scalar
function table and for a list of common analysis functions, what running it
measured. A count of the table's lines or rows says none of this: a row can
bind and never run, or run and answer another value than DuckDB.
`tests/test_function_coverage.mojo` (`:function_coverage_linked`) writes
the table by running the `scalar_fn` cases through the published libkomira
over the corpus's tables T and E (written as Parquet by the pinned DuckDB,
`:scalar_fn_t`; E holds the edge values: integer extremes, ±0.0, NaN, ±inf,
leap days, year ends, a Sunday and a Monday, days before the epoch, JSON
documents): each case is parsed, bound and encoded in the test's process and
its plan bytes run by the library (`komira_sql_door`), so the test compiles
none of the engine. It fails unless the text equals the committed file;
the failure message holds each line that changes it (`- ` the committed
line, `+ ` the measured one), which is what to apply to
the file after a change (the test runner prints only the last 200 lines of a
failing test, fewer than the table has). Its rows come from the source text
of `sql_scalar_fn_spec`, so a row added to the table is a line here.

A case the plan codec refuses cannot reach libkomira: the encoder refuses its
plan in the test's process, or libkomira's decoder refuses its bytes.
`codec_refused.tsv` holds each such case with the refusal's token and the
outcome `run_sql` measures for it, and the table credits that outcome.
The linked test also binds, encodes (`plan_to_bytes`) and decodes
(`plan_envelope_from_bytes`, as libkomira does) every case in its own
process; the codec is plan_wire, not the engine. It fails unless the cases
the codec refuses, with their tokens, are the file's lines; and, naming the
case, on a case the codec refuses that the file does not list and on a listed
case the codec carries. sdk_exec's `test_run_plan`
([src/sdk_exec](../../../sdk_exec/README.md)), which compiles the engine for
other reasons, runs each listed case through `run_sql` and fails, naming it,
unless it ends as its line says. Nothing in this package compiles the engine.
So the file follows the codec: a case that starts or stops travelling on the
wire is a line to add or delete. The linked test also runs every case the
codec carries over komira_so_door's wrong-row stand-in, a library whose every
call answers with the same wrong rows, and fails unless each ends as a
difference from DuckDB's answer (`differs`, or `unreadable` where DuckDB's
text does not read at the stand-in's own column types), never as equal and
never as a refusal.

The committed table is measured on linux-x86_64, where the pinned DuckDB runs
on the same libm (glibc) as the engine, and there the test holds it byte for
byte. On another host (macOS, with Apple's libm) a transcendental function's
answer is held to DuckDB's within 4 ulp, not bit for bit
(`komira_plan_harness.libm_rule`). So before comparing, the test folds both
tables on each line whose every case calls a transcendental function: its
`equal` and `equal_within_4_ulps` counts are summed into one `equal`.
`differs` is not folded. A line also credited by a case that calls none is not
folded either. A table measured off the oracle host is never the one to commit.

`test_corpus_whole` holds every case's answer by a rule of the same kind
(`komira_corpus_answer`'s `difference.mojo`). On linux-x86_64, where the
answers were written, every cell is held byte for byte, a NaN's sign
included. On any other host two cells are also alike when both are NaN,
whatever the sign either spelling holds: IEEE 754 leaves the sign of the NaN
an invalid operation makes (`0 * inf`, `inf - inf`, `0 / 0`) to the CPU, and
x86 sets it where ARM clears it, in DuckDB as in the engine. And in a case
that calls a transcendental function a DOUBLE cell is alike within 4 ulp, by
`libm_rule` as above. Nothing else is alike there: `-0.0` and `0.0`, `inf`
and `-inf`, digits further apart, digits apart in a case that calls no
transcendental function, and the sign of anything but a NaN all still
differ, and the header line is held byte for byte. A case `differences.tsv`
lists whose answer is alike DuckDB's on such a host only under this rule
holds there; linux-x86_64 holds its line exactly.

Columns: `name`; `row`, the lowering kind of the name's row (`FNK_*`),
`NO_ROW` when the table has none; `detail`, a refusal's reason family;
`common`, `yes` for a name on the common-analysis list; `cases`, how many
`scalar_fn` cases call the name; `outcome`:

| outcome | what it measured |
|---|---|
| `equal:n` | n cases ran and their rows are DuckDB's committed answer (same values, same row order when the case has ORDER BY); floats compared bit for bit |
| `equal_within_4_ulps:n` | n cases ran and differ from DuckDB only in floats, by at most 4 ulps |
| `differs:n` | n cases ran and an answer differs from DuckDB's |
| `refused_<step>:n` | n cases ended at that step with a refusal: parse or bind in the test's process, or the step libkomira names (bind, optimize, lower, execute; `run_sql`'s for a case of `codec_refused.tsv`): at bind the name does not bind, at a later step it bound and could not run |
| `batches_n` | the case ran but answered n result batches, not one |
| `unreadable:n` | n cases ran and answered one batch, and the comparison raised (any raise lands here: an answer type the answer parser does not read, such as a list of a type other than strings, or a spelling of a value DuckDB does not write): the function executes, its values are not yet compared |
| `no_case` | the row lowers, and no case calls the name: bound by the table, never run by this measurement |
| `probe:refused_bind` | a refusal row or a name with no row: the call `SELECT name(k) FROM T` (one BIGINT argument) is refused at bind; for a refusal row this is the row's refusal, for a name with no row it only says that this call does not bind (a wrong arity or type would be refused too) |
| `probe:ok` | the same probe ran: a name the table refuses, or has no row for, that nevertheless executes |
| `internal` | a row keyed by a constant (`cast`, `try_cast`, the `IN` position form), not a function a user types |

A case is credited to every function it calls, so `equal:n` and `refused_bind:n` count cases, not calls of that one function; `refused_bind` says a case containing the name did not bind. A line other than `equal` is a known gap, not a pass: the test holds the file to the engine, so a regression and a fix both show as a changed line to review.

A case's column names are not compared (the header of DuckDB's answer is
replaced by the engine's own): the table measures values and types, not how a
column is named.

### What the committed table says

The table sorts the names of `function_coverage.tsv` into the kinds below.
The counts are not written here, since a change that adds a function or a case
would change them; this command, run on the committed file, prints each kind's
count under its name in the first column:

```sh
awk -F'\t' 'NR>2 { if ($2=="FNK_REFUSED") r++; else if ($2=="NO_ROW") n++; else if ($6=="no_case") nc++; else if ($6=="internal") i++; else if ($6 ~ /unreadable/) u++; else if ($6 ~ /refused_/) rb++; else if ($6 ~ /within/) w++; else if ($6 ~ /differs/) d++; else if ($6 ~ /^equal:/) e++ } END {{ print "e", e+0; print "w", w+0; print "d", d+0; print "rb", rb+0; print "nc", nc+0; print "i", i+0; print "r", r+0; print "n", n+0; print "u", u+0 }}' function_coverage.tsv
```

| count | what was measured |
|---|---|
| `e` | lowering rows whose cases all ran and equal DuckDB's answers |
| `w` | lowering rows that run and differ from DuckDB only in floats, within 4 ulps (`cos`, `exp`, `log`, `log10`) |
| `d` | lowering rows with a case whose answer differs from DuckDB's: `json_extract` and `json_extract_string` answer the bytes of the value as the document spells it, where DuckDB writes the value again (`1.50` as `1.5`, `-0` as `0`, a nested value without its spaces) |
| `rb` | lowering rows refused at execute by every case that calls them: `to_hex`, whose row is the VARCHAR overload; DuckDB's `to_hex` of an integer is a second overload, refused by name |
| `nc` | lowering rows no `scalar_fn` case calls: the catalog constants `current_role`, `current_user`, `session_user`, `user` and `pg_table_is_visible` (their answer is the session's, not a function of the row), and `struct_extract`, `struct_extract_at` and `map_extract_value`, which no SQL here can reach (the Parquet scan reads flat columns only, and `struct_pack`, `row` and `map` are refusal rows) |
| `i` | rows keyed by a constant (`internal`) |
| `r` | refusal rows; every one is refused at bind by `SELECT name(k) FROM T` |
| `n` | common names with no row at all (`initcap`, `current_timestamp`), refused at bind |
| `u` | lowering rows whose answer could not be read (`unreadable`) |

So the rows that execute and are checked against DuckDB are `e` plus `w` of
the lowering-row names; `d` and `rb` run without DuckDB's answer; `nc` are
unmeasured, each for the reason its line gives. The gap list of common analysis
functions is the `common = yes` lines whose `row` is `FNK_REFUSED` or
`NO_ROW`. For example, one per line in name order:

- `age`
- `array_length`
- `chr`
- `current_date`
- `current_timestamp`
- `epoch`
- `format` and `printf`
- `gcd`
- `initcap`
- `lcm`
- `list_*`
- `now`
- `position`
- `random`
- `split_part`
- `strftime`
- `strptime`
- `to_timestamp`
- `typeof`

Each carries its reason family in `detail`.

### Layout of the function coverage files

| path | what it holds |
|---|---|
| `codec_refused.tsv` | the cases the plan codec refuses, each with its token and its outcome through `run_sql` (held to it by src/sdk_exec/tests/test_run_plan.mojo) |
| `function_coverage.mojo` | the table's text: reads the rows of `sql_scalar_fn_spec` and the staged cases, compares an answer, writes the table from the outcomes it is given (`:komira_sql_conformance`) |
| `function_coverage.tsv` | the committed table |
| `function_coverage_linked/door_measure.mojo` | runs the cases and the probes through libkomira, and selects the cases the codec refuses (`:function_coverage_linked`) |
| `tests/test_coverage_text.mojo` | the gated test of `:komira_sql_conformance`: the table's text, with nothing run |
| `tests/test_function_coverage.mojo` | the gated test of `:function_coverage_linked`: the measured table is the committed one |
| `sql/write_scalar_fn_t.sql` | writes the corpus tables T and E as Parquet (`:scalar_fn_t`) |
