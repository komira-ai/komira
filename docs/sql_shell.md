# The SQL shell: `komira-sql`

`komira-sql` runs SQL text. It parses and binds each statement in its own process, turns it into a
plan and runs the plan through libkomira, the engine the Python, TypeScript and Mojo packages use.
Those packages take frames only; SQL text runs here. The shell is released on its own: it is not
inside the Python wheel or the npm package.

Every `console` block of this page is run by a test, `test_docs_page` of
[komira_sql_install_e2e](../src/tests/e2e/komira_sql_install_e2e/), with the program installed
from its release archive into an empty directory: each command's output must be the text shown,
byte for byte.

## Install

A release builds the shell twice, for Linux on x86-64, beside the libraries of the release set
([releases.md](releases.md)):

- `komira-sql-<version>-<build>-linux-x86_64.tar.gz`, an archive holding the directory
  `komira-sql/`;
- `komira_sql-<version>-<build>.conda`, a conda package holding the same program and libraries.

No channel publishes them yet: each release keeps them with the release workflow's artifact.

Each holds the program, `bin/komira-sql`, and everything it loads, in `lib/komira-sql/`: libkomira
and the Mojo runtime. Nothing else needs to be installed, and no library path variable is needed;
the only environment variable the shell reads is `TMPDIR` (see [Run SQL](#run-sql)). To use the
archive, unpack it and put its `bin/` on your `PATH`:

```sh
tar -xzf komira-sql-<version>-<build>-linux-x86_64.tar.gz
export PATH="$PWD/komira-sql/bin:$PATH"
```

The conda package installs the same two directories into the environment's prefix. It requires
only a Linux glibc new enough for the Mojo runtime inside it (its `__glibc` requirement says which);
it does not require the Mojo compiler.

## Run SQL

With `-c`, the shell runs the statements of its argument and exits. A table is a file the query
reads, here with `read_csv`, or a table the session made:

```console
$ cat > trips.csv << 'EOF'
zone,fare
north,12.5
south,8.0
north,4.5
EOF
$ komira-sql -c "SELECT zone, sum(fare) AS fare FROM read_csv('trips.csv') GROUP BY zone ORDER BY zone"
+-------+------+
| zone  | fare |
+-------+------+
| north | 17.0 |
| south |  8.0 |
+-------+------+
(2 rows)
```

With `-f`, it runs the statements of a file, in order, and writes each answer:

```console
$ cat > report.sql << 'EOF'
SELECT count(*) AS n FROM read_csv('trips.csv');
SELECT max(fare) AS top
FROM read_csv('trips.csv');
EOF
$ komira-sql -f report.sql
+---+
| n |
+---+
| 3 |
+---+
(1 row)
+------+
| top  |
+------+
| 12.5 |
+------+
(1 row)
```

With neither, it reads statements from its standard input and runs each one as its `;` arrives;
the text after the last `;` runs at the end of the input. At a terminal it prompts with
`komira> `, and `   ...> ` inside a statement; from a pipe or a file it writes no prompt:

```console
$ komira-sql --format csv < report.sql
n
3
top
12.5
```

Ctrl-C stops the statement that is running. Under `-c` or `-f` the shell then exits with status
130; at the prompt it drops the statement being typed and waits for the next, and a second Ctrl-C
with nothing typed in between exits.

`CREATE TABLE <name> AS <query>` keeps the query's answer for the rest of the session and answers
the number of rows, in a column named `Count`. The tables live in a directory the shell makes
under `TMPDIR` and removes when it exits. `CREATE OR REPLACE TABLE` replaces a table:

```console
$ komira-sql --format csv -c "CREATE TABLE north AS SELECT * FROM read_csv('trips.csv') WHERE zone = 'north'; SELECT count(*) AS n, sum(fare) AS fare FROM north"
Count
2
n,fare
2,17.0
```

`COPY (<query>) TO '<file>'` writes an answer to a file (CSV, Parquet or JSON, by the file's
extension or `FORMAT`) and answers the number of rows written:

```console
$ komira-sql -c "COPY (SELECT zone, fare FROM read_csv('trips.csv') WHERE fare > 5) TO 'big.csv' (HEADER)"
+-------+
| Count |
+-------+
|     2 |
+-------+
(1 row)
$ cat big.csv
zone,fare
north,12.5
south,8.0
```

## Flags

```console
$ komira-sql --help
Usage: komira-sql [--format table|csv|arrow] [--libkomira PATH] [-c SQL | -f FILE]

Runs SQL against libkomira. With neither -c nor -f, reads statements from standard input.

Options:
  -c SQL            run the statements of SQL, then exit
  -f FILE           run the statements of FILE, then exit
  --format FORMAT   how answers are written: table (default), csv, or arrow (an Arrow IPC stream)
  --libkomira PATH  the libkomira to open (default: libkomira by name, from the loader's search path)
  -h, --help        print this help and exit
```

A long flag takes its value as the next argument or after `=` (`--format=csv`). `-c` and `-f`
take the next argument. The installed program finds the libkomira installed beside it, in
`lib/komira-sql/`; `--libkomira` names another one, which must have ABI version 2.

## Formats

`--format` says how each answer is written to the standard output:

- `table`, the default: a box of the column names and the rows, numbers aligned right and
  everything else left, then the count of rows. NULL is written `NULL`.
- `csv`: a header line of the column names, then one line per row. A field holding a comma, a
  double quote or a line end is quoted, with its double quotes doubled; NULL is an empty field.
- `arrow`: an Arrow IPC stream per statement (its schema, its record batches and the end marker),
  for a program that reads Arrow. It has no text to show here.

```console
$ cat > people.csv << 'EOF'
name,city,joined
Ada,"London, UK",2026-10-01
Bo,,2026-11-15
EOF
$ komira-sql -c "SELECT name, city, joined FROM read_csv('people.csv') ORDER BY name"
+------+------------+------------+
| name | city       | joined     |
+------+------------+------------+
| Ada  | London, UK | 2026-10-01 |
| Bo   | NULL       | 2026-11-15 |
+------+------------+------------+
(2 rows)
$ komira-sql --format csv -c "SELECT name, city, joined FROM read_csv('people.csv') ORDER BY name"
name,city,joined
Ada,"London, UK",2026-10-01
Bo,,2026-11-15
```

A column of a type `table` and `csv` do not print (a BLOB, for one) is refused with
`OUTPUT_TYPE_UNSUPPORTED`, naming the column; `--format arrow` writes it.

## Errors

A statement the shell cannot run is refused on the standard error: a line `Error: <step>: <reason>`,
then a line naming the step and, when they are known, the error's code and the line and column
of the statement where it stopped. The steps are `parse` and `bind`, in the shell, and `optimize`,
`lower` and `execute`, in libkomira:

```console
$ komira-sql -c "SELEC 1"
Error: parse: SQL syntax error: expected keyword 'select' at line 1, column 1
  step parse, code SQL_SYNTAX_ERROR, line 1, column 1
$ echo $?
1
$ komira-sql -c "SELECT nope FROM read_csv('trips.csv')"
Error: bind: SQL bind error: unknown column 'nope'
  step bind, code SQL_BIND_ERROR
$ echo $?
1
```

Under `-f`, the line and column are those of the file, and the statements after a refused one do
not run:

```console
$ cat > broken.sql << 'EOF'
SELECT 1 AS one;
SELEC 2;
SELECT 3 AS three;
EOF
$ komira-sql --format csv -f broken.sql
one
1
Error: parse: SQL syntax error: expected keyword 'select' at line 2, column 1
  step parse, code SQL_SYNTAX_ERROR, line 2, column 1
$ echo $?
1
```

From the standard input, a refused statement is written the same way and the next one still runs.

A command line the shell does not take is refused with the reason and the usage, and exit status
2:

```console
$ komira-sql --format json -c "SELECT 1"
komira-sql: the flag '--format' takes table, csv or arrow, not 'json'
Usage: komira-sql [--format table|csv|arrow] [--libkomira PATH] [-c SQL | -f FILE]

Runs SQL against libkomira. With neither -c nor -f, reads statements from standard input.

Options:
  -c SQL            run the statements of SQL, then exit
  -f FILE           run the statements of FILE, then exit
  --format FORMAT   how answers are written: table (default), csv, or arrow (an Arrow IPC stream)
  --libkomira PATH  the libkomira to open (default: libkomira by name, from the loader's search path)
  -h, --help        print this help and exit
$ echo $?
2
```

The exit status is:

| status | when |
|---|---|
| 0 | every statement ran, or the standard input ended (a refused statement read from the input does not change it) |
| 1 | a statement under `-c` or `-f` was refused, a file could not be read or written, or libkomira could not be opened (`LIBKOMIRA_NOT_LOADED`, or `LIBKOMIRA_VERSION_UNSUPPORTED` for one of another ABI) |
| 2 | the command line was refused |
| 130 | Ctrl-C stopped a statement under `-c` or `-f`, or two Ctrl-C at the prompt |

The SQL the shell answers, and what it refuses by name, is the SQL conformance corpus's
([komira_sql_conformance](../src/tests/conformance/komira_sql_conformance/README.md)); how the
shell is built is in [sql_frontend.md](design/sql_frontend.md).
