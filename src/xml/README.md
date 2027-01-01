# xml

An XML 1.0 codec with no dependencies, in four layers: `parse_xml` builds an
owned tree of `XmlNode`s with namespace-resolved names; `XmlReader` is a
forward-only pull parser for documents you would rather not hold in memory;
`XmlWriter` streams a document into a buffer, escaping as it goes; and the
escape functions (`xml_escape_text`, `xml_escape_attr`, `xml_unescape`) stand
alone. Input is read strictly: a document that is not well-formed (or not
namespace-well-formed) is refused, and so is every DTD, so no entity beyond the
five predefined ones is ever expanded. Apple property lists start with
`<!DOCTYPE plist PUBLIC "..." "...">`; `skip_doctype=True` (on `parse_xml`,
`XmlReader.from_string` and `XmlReader`) reads them by stepping over a DOCTYPE
with no internal subset, without reading the DTD it names. It still refuses a
DOCTYPE with an internal subset, and still expands no entity.

## Examples

Parse a document and read it as a tree:

```mojo module
from std.testing import assert_equal
from xml import parse_xml


def main() raises:
    var root = parse_xml("""<order id="7">
      <item sku="a1">pen</item>
      <item sku="b2">ink &amp; nib</item>
      <note>gift</note>
    </order>""")
    assert_equal(root.local, "order")
    assert_equal(root.attr("id"), "7")
    assert_equal(root.child_text("note"), "gift")
    var items = root.children_named("item")
    assert_equal(len(items), 2)
    assert_equal(root.children[items[1]].text, "ink & nib")
    assert_equal(root.children[items[1]].attr("sku"), "b2")
```

Write a document; text and attribute values are escaped, and an empty element
closes as `<x/>`:

```mojo module
from std.testing import assert_equal
from xml import XmlWriter


def main() raises:
    var w = XmlWriter()
    w.start_element("greeting")
    w.attr("lang", 'say "hi"')
    w.text("fish & chips")
    w.start_element("br")
    w.end_element()
    w.end_element()
    assert_equal(w.finish(), '<greeting lang="say &quot;hi&quot;">fish &amp; chips<br/></greeting>')
```

Pull events one at a time:

```mojo module
from std.testing import assert_equal
from xml import XML_END, XML_EOF, XML_START, XML_TEXT, XmlReader


def main() raises:
    var reader = XmlReader.from_string("<a><b>hi</b></a>")
    var seen = String()
    while True:
        var ev = reader.next_event()
        if ev.kind == XML_EOF:
            break
        elif ev.kind == XML_START:
            seen += "<" + reader.name_of(ev) + ">"
        elif ev.kind == XML_END:
            seen += "</" + reader.name_of(ev) + ">"
        elif ev.kind == XML_TEXT:
            seen += "[" + reader.text_of(ev) + "]"
    assert_equal(seen, "<a><b>[hi]</b></a>")
```

A DTD is refused, never processed:

```mojo module
from std.testing import assert_true
from xml import parse_xml


def main() raises:
    var message = String()
    try:
        _ = parse_xml('<!DOCTYPE a [<!ENTITY x "boom">]><a>&x;</a>')
    except e:
        message = String(e)
    assert_true(message.startswith("xml: DTD refused"))
```

Read an Apple property list, stepping over its DOCTYPE; an internal subset is
still refused:

```mojo module
from std.testing import assert_equal, assert_true
from xml import parse_xml


def main() raises:
    var plist = parse_xml(
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        + '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"'
        + ' "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
        + '<plist version="1.0"><dict><key>ProductBuildVersion</key>'
        + "<string>16C5032a</string></dict></plist>",
        skip_doctype=True,
    )
    assert_equal(plist.local, "plist")
    assert_equal(plist.children[0].child_text("string"), "16C5032a")

    var message = String()
    try:
        _ = parse_xml('<!DOCTYPE a [<!ENTITY x "boom">]><a>&x;</a>', skip_doctype=True)
    except e:
        message = String(e)
    assert_true(message.startswith("xml: DTD refused"))
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `xml`, version 0.1.0
(`mopm.toml`). The library is `src/xml/` (`xml_escape.mojo`, `xml_reader.mojo`, `xml_tree.mojo`,
`xml_writer.mojo` and the `__init__.mojo` that re-exports them), its tests are `tests/`. The package has no
native archive and calls no foreign function: it is Mojo over `List`, `Span` and `String`. The files that are
not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, where the library and its tests are |
| `mopm.lock` | what `mopm lock` writes (with no registry reachable); the package has no dependencies, so it pins the toolchain only |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses (written by hand) |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure (the branches are the compiler's IR decisions of the library's sources, `:coverage[branches]`); `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source,
a test, `mopm.toml`, `mopm.lock` or `mopm-toolchain.toml`, run `buildrules mojo sync`, commit what it
writes, and build `komira//src/xml:lib` on the farm. (The sync writes the toolchain pins,
`mojo_pins.bzl` and `mopm_pins.bzl`, to the directory the `[cells] toolchains` line of `.buckconfig` names:
`tools/build/cells/toolchains/` here.) A test file that `buildrules mojo sync` has not listed is not
run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package
(`mojo-komira-ai.xml-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed.
Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:xml` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). It also compiles and runs the
README's examples above (`[tests][readme]`) against `:lib`, which `:lib` does not do; the tests are not run again.
