# protobuf

The Protocol Buffers wire format, with no dependencies and no schema: the
`pb_write_*` functions append fields (varint, zigzag `sint`, fixed-width,
length-delimited, packed repeated, embedded message) to a `List[UInt8]`, and
`PbFieldCursor` reads a message back field by field, so a hand-written decoder
is a loop over tags. Every read is bounds-checked: a truncated or malformed
buffer raises an error that starts `ProtobufError.MALFORMED`, it never reads
past the end. It is the codec under generated message types, and works on its
own for any message you can describe by hand.

## Examples

Encode a field. Field 1 holding 150 is the wire format's classic example:

```mojo module
from std.testing import assert_equal
from protobuf import pb_write_varint_field


def main() raises:
    var out = List[UInt8]()
    pb_write_varint_field(out, 1, 150)
    assert_equal(out, [0x08, 0x96, 0x01])
```

Write a message, then read it back with a cursor; a field the reader does not
know is skipped:

```mojo module
from std.testing import assert_equal
from protobuf import PbFieldCursor, pb_write_sint64_field, pb_write_string_field, pb_write_varint_field


def main() raises:
    var msg = List[UInt8]()
    pb_write_string_field(msg, 1, "ada")
    pb_write_sint64_field(msg, 2, -42)
    pb_write_varint_field(msg, 9, 7)  # a field this reader does not know

    var name = String()
    var delta = Int64(0)
    var cur = PbFieldCursor.over(Span(msg))
    while cur.has_next():
        var tag = cur.next_tag()
        if tag.field_number == 1:
            name = cur.read_string()
        elif tag.field_number == 2:
            delta = cur.read_sint64()
        else:
            cur.skip()
    assert_equal(name, "ada")
    assert_equal(delta, -42)
```

An embedded message and a packed repeated field:

```mojo module
from std.testing import assert_equal
from protobuf import PbFieldCursor, pb_write_message_field, pb_write_packed_varints, pb_write_varint_field


def main() raises:
    var inner = List[UInt8]()
    pb_write_varint_field(inner, 1, 5)
    var outer = List[UInt8]()
    pb_write_message_field(outer, 3, inner)
    pb_write_packed_varints(outer, 4, [UInt64(1), 2, 300])

    var cur = PbFieldCursor.over(Span(outer))
    _ = cur.next_tag()
    var sub = cur.read_message()
    _ = sub.next_tag()
    assert_equal(sub.read_varint(), 5)
    _ = cur.next_tag()
    assert_equal(cur.read_packed_varints(), [UInt64(1), 2, 300])
```

A truncated buffer is refused:

```mojo module
from std.testing import assert_equal
from protobuf import pb_read_varint


def main() raises:
    var truncated: List[UInt8] = [0x96]  # a continuation byte and nothing after it
    var message = String()
    try:
        _ = pb_read_varint(Span(truncated), 0)
    except e:
        message = String(e)
    assert_equal(message, "ProtobufError.MALFORMED: varint runs past buffer end")
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `protobuf`, version 0.1.0
(`mopm.toml`). The library is `src/protobuf/`, its tests are `tests/`. The package has no native archive
and calls no foreign function: it is Mojo over `List` and `Span`. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, where the library and its tests are |
| `mopm.lock` | what `mopm lock` writes (with no registry reachable); the package has no dependencies, so it pins the toolchain only |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses (written by hand) |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure (the branches are the compiler's IR decisions of the library's sources, `:coverage[branches]`); `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source,
a test, `mopm.toml`, `mopm.lock` or `mopm-toolchain.toml`, run `buildrules mojo sync`, commit what it
writes, and build `komira//src/protobuf:lib` on the farm. (The sync writes the toolchain pins,
`mojo_pins.bzl` and `mopm_pins.bzl`, to the directory the `[cells] toolchains` line of `.buckconfig` names:
`tools/build/cells/toolchains/` here.) A test file that `buildrules mojo sync` has not listed is not
run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package
(`mojo-komira-ai.protobuf-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed.
Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:protobuf` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). It also compiles and runs the
README's examples above (`[tests][readme]`) against `:lib`, which `:lib` does not do; the tests are not run again.
