# plist

Apple property lists: a reader of the XML and the binary (`bplist00`) form,
and a writer of the XML form.

- `read_plist(bytes)` reads a list in either form and returns its top value,
  a `PlistValue`: binary when the bytes start `bplist00`, XML otherwise.
  `read_plist_xml(bytes)` and `read_plist_binary(bytes)` read one form each.
  Both forms of one list read to equal values.
- `PlistValue` is one value of any of the nine kinds (`PlistKind`: array,
  dictionary, boolean, data, date, real, integer, string, UID). `as_string()`,
  `as_bool()`, `as_signed()`, `as_unsigned()`, `as_real()`, `as_date()`,
  `as_data()` and `as_uid()` read a scalar; `get(key)`, `has(key)`, `keys()`
  and `at(index)` read dictionaries and arrays; `len()` counts their members.
  An integer is any value of the 64-bit signed or unsigned range;
  `as_signed()` refuses one above the signed range and `as_unsigned()` a
  negative one. A dictionary keeps its keys in the order each was first
  inserted, and a key inserted again keeps its place and takes the new value.
  Two values are equal when they hold the same values; a dictionary's key
  order does not count.
- `PlistDate` is the instant a date names, `unix_seconds` and `nanoseconds`,
  written as RFC 3339 text in UTC.
- `write_plist_xml(value)` writes strings, booleans, arrays and dictionaries
  as the text of an XML list, byte for byte as hostkeeper's launchd plist
  writer writes a job: the Apple header, one element per line, one tab per
  level, keys in the order they were inserted, the five markup characters
  escaped. Text that holds a control character is refused, and so are the
  kinds the writer does not write (integers, reals, dates, data, UIDs).
- Every refusal raises `PlistError`: `refusal` is a `PlistRefusal`
  (`BAD_OFFSET_TABLE`, `BAD_STRUCTURE`, `WRONG_KIND`, ...) and `message`
  says what broke the rule; a binary list's message names the byte.

The XML form is read over komira's `xml` reader, which steps over the
`<!DOCTYPE plist ...>` line without reading its DTD and refuses any other DTD.
The elements are read as Rust's `plist` crate reads them: `<plist>` holding one
value (or a value element as the root), `<dict>` of key and value pairs,
`<array>`, `<string>`, `<key>`, `<integer>` (decimal, or `0x` and
hexadecimal), `<real>`, `<date>` (RFC 3339), `<data>` (base64), `<true/>` and
`<false/>`. Text or elements where none may stand are refused.

The binary form's trailer and offset table are checked before any object is
read: entry and reference sizes of 1, 2, 3, 4 or 8 bytes, a table that ends
before the trailer, and every entry pointing between the magic and the table.
Unknown objects, contents that run into the trailer, strings that are not
UTF-8 or UTF-16, references to no object, and a collection that holds itself
are refused.

Arrays and dictionaries nest at most `MAX_NESTING` (128) deep in either form
and in the writer, and a binary list builds no more values than it has bytes,
so every recursion is short and a small list cannot build a large tree. The
package reads and writes bytes in memory: it opens no file and reads no clock.
It reads no ASCII (OpenStep) list.

## Examples

Both forms of one list read to equal values:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from plist import PlistKind, read_plist, read_plist_xml

var xml = read_plist_xml(
    String(
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        + '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"'
        + ' "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
        + '<plist version="1.0"><dict>'
        + "<key>Count</key><integer>3</integer>"
        + "<key>Name</key><string>build</string>"
        + "</dict></plist>"
    ).as_bytes()
)
# The same dictionary in the binary form: the magic, four objects, the
# offset table and the trailer.
var bytes: List[UInt8] = [0x62, 0x70, 0x6C, 0x69, 0x73, 0x74, 0x30, 0x30]
for b in [0xD2, 1, 2, 3, 4, 0x55, 0x43, 0x6F, 0x75, 0x6E, 0x74]:
    bytes.append(UInt8(b))
for b in [0x54, 0x4E, 0x61, 0x6D, 0x65, 0x10, 0x03]:
    bytes.append(UInt8(b))
for b in [0x55, 0x62, 0x75, 0x69, 0x6C, 0x64]:
    bytes.append(UInt8(b))
for b in [8, 13, 19, 24, 26, 0, 0, 0, 0, 0, 0, 1, 1]:
    bytes.append(UInt8(b))
for b in [0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 0, 0, 0, 0, 0]:
    bytes.append(UInt8(b))
for b in [0, 0, 0, 0, 0, 0, 0, 32]:
    bytes.append(UInt8(b))
var binary = read_plist(Span(bytes))
assert_true(xml == binary)
assert_true(binary.kind() == PlistKind.DICTIONARY)
assert_equal(len(binary), 2)
assert_equal(binary.keys()[0], "Count")
assert_true(binary.has("Name"))
assert_equal(binary.get("Count").as_signed(), 3)
assert_equal(binary.get("Name").as_string(), "build")
```

A launchd job written as XML:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from plist import PlistKind, PlistValue, write_plist_xml

var job = PlistValue(PlistKind.DICTIONARY)
job.insert("Label", PlistValue(string="example.job"))
var args = PlistValue(PlistKind.ARRAY)
args.append(PlistValue(string="/usr/local/bin/example"))
job.insert("ProgramArguments", args^)
job.insert("RunAtLoad", PlistValue(boolean=True))
assert_equal(
    write_plist_xml(job),
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    + '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"'
    + ' "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
    + '<plist version="1.0">\n'
    + "<dict>\n"
    + "\t<key>Label</key>\n"
    + "\t<string>example.job</string>\n"
    + "\t<key>ProgramArguments</key>\n"
    + "\t<array>\n"
    + "\t\t<string>/usr/local/bin/example</string>\n"
    + "\t</array>\n"
    + "\t<key>RunAtLoad</key>\n"
    + "\t<true/>\n"
    + "</dict>\n"
    + "</plist>\n",
)
```

A binary list whose offset table runs into its trailer is refused:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from plist import read_plist_binary

# The magic, one object (`true`), a table of one entry, and a trailer that
# says the table holds two.
var bytes: List[UInt8] = [0x62, 0x70, 0x6C, 0x69, 0x73, 0x74, 0x30, 0x30, 0x09, 8]
for b in [0, 0, 0, 0, 0, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0, 2]:
    bytes.append(UInt8(b))
for b in [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 9]:
    bytes.append(UInt8(b))
var refusal = String()
try:
    _ = read_plist_binary(Span(bytes))
except e:
    refusal = String(e.refusal, ": ", e)
assert_equal(
    refusal,
    "BAD_OFFSET_TABLE: the offset table at byte 9 (2 entries of size 1)"
    + " runs into the trailer at byte 10",
)
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/plist`, version 0.1.0 (`mopm.toml`). The library is `src/plist/`, its tests are `tests/`. It depends on encoding, proto_codec and xml, sibling directories (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.encoding >=0.1,<0.2`, `mojo-komira-ai.proto_codec >=0.1,<0.2` and `mojo-komira-ai.xml >=0.1,<0.2` as dependencies and holds none of those packages' files: installing `plist` installs them with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_held` | the coverage metrics this package holds at the 99% target, one per line (`line`, `branch`), read by the coverage gate |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/plist:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.plist-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:plist` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
