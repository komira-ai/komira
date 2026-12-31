# toml

A reader of TOML 1.0.0: a document's text to a
tree of values, and a refusal, with its line and column, for every document
the specification does not allow. And a writer: a table of strings, integers,
booleans, arrays of strings and tables to the text Rust's `toml` crate writes
for it.

- `parse_toml(bytes)` reads a whole document and returns it as a table, a
  `TomlValue`. The bytes must be UTF-8; nothing is assumed about them.
- `TomlValue` is one value of any of TOML's ten kinds; `kind()` says which
  (`TomlKind`: string, integer, float, boolean, offset date-time, local
  date-time, local date, local time, array, table). `as_string()`,
  `as_int()`, `as_float()`, `as_bool()` and `as_datetime()` read a scalar;
  `get(key)`, `has(key)`, `keys()` and `at(index)` read tables and arrays;
  `len()` counts their members. A float is the nearest double to its text
  (ties to even) whatever its number of digits, read with `proto_codec`'s
  decimal reader, and an infinity of its sign past the largest double. `get`
  and `at` return references into the tree, so reading a nested table copies
  nothing. A table's keys come back in
  the order each was first defined.
- `TomlDateTime` holds the four date and time kinds: the fields, which of
  date, time and offset are present, and its RFC 3339 text when written.
  Fractions of a second keep nine digits.
- Every refusal raises `TomlError`: `refusal` is a `TomlRefusal`
  (`DUPLICATE_KEY`, `BAD_ESCAPE`, `SYNTAX`, `NOT_UTF8`, ...), `line` and
  `column` (from 1, the column in characters) point at the byte that broke the
  rule, and it writes `line L, column C: <message>`. A refusal of an accessor
  (`WRONG_KIND`, `NO_SUCH_KEY`, `INDEX_OUT_OF_RANGE`) has no place: its line
  and column are 0.

What is refused, besides the grammar: a key or a table defined twice, a table
header that names a table dotted keys defined, dotted keys that enter a
table a header defined, anything added to an inline table or to an array
written as a value; an escape TOML 1.0.0 does not define (`\x41` and `\e`
are TOML 1.1) and a `\u` escape that is not a Unicode scalar value; integers
outside 64 bits; dates that do not exist (`2027-02-29`), hours past 23,
minutes and seconds past 59; control characters in strings and comments; and
tables and arrays nested deeper than `MAX_NESTING` (128), which keeps every
recursion over the tree short.

`write_toml(table)` writes a table built with `TomlValue(TomlKind.TABLE)`
and `set(key, value)`, whose values are `TomlValue(string=...)`,
`TomlValue(integer=...)`, `TomlValue(boolean=...)`, `TomlValue(strings=...)`
and tables. `set` on a key the table holds replaces its value. The text is
what Rust's `toml` crate (1.1.8) writes for the same table, byte for byte:

- each table's keys in byte order of their UTF-8 text, whatever order they
  were set in;
- a table's own values first, one `key = value` line each, then each table
  under it, depth first, as a `[a.b]` header and its lines, with one empty
  line between tables. A table that holds only tables has no header of its
  own; an empty table has its header; an empty document is empty text;
- a key bare when it is made of `A-Z a-z 0-9 - _`, else quoted;
- a string in the first form that needs no escape (basic, literal,
  multi-line basic, multi-line literal), else escaped; an array of strings on
  one line, `["a", "b"]`.

Every text it writes reads back to a table with the same keys and values
(its keys then in byte order). Floats, dates and times
and arrays of other kinds are refused `WRONG_KIND` with the place of the
value, and nesting past `MAX_NESTING` is refused `NESTING_TOO_DEEP`, as the
reader refuses it.

The package reads and writes text in memory: it opens no file and reads no
clock.

The conformance vectors are in `tests/vectors/`: documents written from the
specification, a valid one with the values Python's `tomllib` reads from it
(in the tagged JSON form of the toml-test suite) and an invalid one with the
refusal, line and column this reader must give.

## Examples

A configuration file read into typed values:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from toml import TomlKind, parse_toml

var text = """
name = "cache-node"

[server]
port = 9000
ratio = 0.75
started = 2026-12-01T08:00:00Z

[[policy]]
prefix = "logs/"

[[policy]]
prefix = "builds/"
"""
var doc = parse_toml(text.as_bytes())
assert_equal(doc.get("name").as_string(), "cache-node")
assert_equal(doc.get("server").get("port").as_int(), 9000)
assert_equal(doc.get("server").get("ratio").as_float(), 0.75)
assert_true(doc.get("server").get("started").kind() == TomlKind.OFFSET_DATETIME)
assert_equal(String(doc.get("server").get("started").as_datetime()), "2026-12-01T08:00:00Z")
assert_equal(len(doc.get("policy")), 2)
assert_equal(doc.get("policy").at(1).get("prefix").as_string(), "builds/")
assert_true(not doc.get("server").has("host"))
```

A key defined twice is refused, with its line:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from toml import parse_toml

var refusal = String()
try:
    _ = parse_toml("port = 1\nhost = \"a\"\nport = 2\n".as_bytes())
except e:
    refusal = String(e.refusal, ": ", e)
assert_equal(refusal, 'DUPLICATE_KEY: line 3, column 1: "port" is defined twice')
```

A table written to text, keys in byte order, and read back:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from toml import TomlKind, TomlValue, parse_toml, write_toml

var server = TomlValue(TomlKind.TABLE)
server.set("port", TomlValue(integer=9000))
server.set("tls", TomlValue(boolean=True))
var doc = TomlValue(TomlKind.TABLE)
doc.set("server", server^)
doc.set("name", TomlValue(string="cache-node"))
var hosts = List[String]()
hosts.append("a.example")
hosts.append("b.example")
doc.set("hosts", TomlValue(strings=hosts))
var text = write_toml(doc)
assert_equal(
    text,
    'hosts = ["a.example", "b.example"]\nname = "cache-node"\n\n[server]\nport = 9000\ntls = true\n',
)
assert_equal(parse_toml(text.as_bytes()).get("server").get("port").as_int(), 9000)
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/toml`, version 0.1.0 (`mopm.toml`). The library is `src/toml/`, its tests are `tests/`. It depends on proto_codec, a sibling directory (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.proto_codec >=0.1,<0.2` as a dependency and holds none of that package's files: installing `toml` installs it with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_held` | the coverage metrics this package holds at the 99% target, one per line (`line`, `branch`), read by the coverage gate |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/toml:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.toml-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:toml` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
