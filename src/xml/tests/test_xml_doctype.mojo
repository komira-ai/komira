# =============================================================================
# test_xml_doctype.mojo — the mode that steps over a DOCTYPE with no internal
# subset (`skip_doctype=True`), which Apple property lists need.
# =============================================================================
#
# Each row names the rule it holds. A refusal row compares the whole error
# message, byte offset included, so a refusal for another reason, or at
# another place, does not pass:
#   - an Xcode `version.plist` (XML declaration, then
#     `<!DOCTYPE plist PUBLIC "..." "...">`) reads in the mode, as a tree and
#     as events, and the DOCTYPE yields no event;
#   - every shape [28] doctypedecl allows without an internal subset reads:
#     a bare name, SYSTEM, PUBLIC, either quote, every [13] PubidChar, a
#     system literal holding `>` and `[`, any S between the parts, comments
#     and processing instructions on either side;
#   - the default mode, and `skip_doctype=False`, still refuse every DOCTYPE;
#   - a DOCTYPE with an internal subset is still refused in the mode, with or
#     without an external ID, empty or declaring entities;
#   - no entity is expanded: a reference to an entity the external DTD would
#     declare is refused, in text and in an attribute; the five predefined
#     entities and character references decode as with no DOCTYPE;
#   - the DOCTYPE's place: one only, before the root element, after the XML
#     declaration; a document of only a DOCTYPE has no root;
#   - each malformed shape: no S after `<!DOCTYPE`, no name, a name that is
#     not [5] Name, input cut short at each part, a keyword with no S or no
#     quoted literal after it, a public identifier with a character outside
#     [13], a PUBLIC with one literal, and junk before `>`.
# =============================================================================

from xml import (
    XML_END,
    XML_EOF,
    XML_START,
    XML_TEXT,
    XmlNode,
    XmlReader,
    parse_xml,
)


comptime _PLIST_DOCTYPE = (
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"'
    + ' "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
)
comptime _INTERNAL_SUBSET = (
    "xml: DTD refused: a document type declaration with an internal subset"
    + " can declare entities, and this parser does not process DTDs at byte "
)
comptime _MALFORMED = "xml: malformed document type declaration at byte "
comptime _UNDECLARED = (
    "xml: undeclared entity or malformed reference (only &amp; &lt; &gt;"
    + " &quot; &apos; and character references exist without a DTD) at byte "
)
comptime _PLACE = (
    "xml: a document type declaration is only allowed once, before the root"
    + " element at byte "
)


def _version_plist(build: String) -> String:
    """The `Contents/version.plist` of an Xcode of `build`, as Xcode writes it."""
    return (
        String('<?xml version="1.0" encoding="UTF-8"?>\n')
        + _PLIST_DOCTYPE
        + '\n<plist version="1.0">\n<dict>\n'
        + "\t<key>CFBundleShortVersionString</key>\n\t<string>16.2</string>\n"
        + "\t<key>ProductBuildVersion</key>\n\t<string>"
        + build
        + "</string>\n</dict>\n</plist>\n"
    )


def _eq(got: String, want: String, what: String) -> Int:
    if got != want:
        print("FAIL " + what + "\n  got : " + got + "\n  want: " + want)
        return 1
    return 0


def _refused(doc: String, skip: Bool, want: String, what: String) -> Int:
    """`parse_xml(doc, skip)` raises exactly `want`."""
    try:
        _ = parse_xml(doc, skip)
    except e:
        return _eq(String(e), want, what)
    print("FAIL " + what + ": accepted " + doc)
    return 1


def _root(doc: String, what: String) -> String:
    """The root's local name of `doc` read in the mode, or `FAIL ...`."""
    try:
        var root = parse_xml(doc, skip_doctype=True)
        return root.local.copy()
    except e:
        return "FAIL " + what + ": " + String(e)


def _plist_string(d: XmlNode, key: String) raises -> String:
    """The `<string>` after `<key>key</key>` in a plist `<dict>`."""
    for i in range(len(d.children) - 1):
        if d.children[i].local == "key" and d.children[i].text == key:
            return d.children[i + 1].text.copy()
    raise Error("no key " + key)


def _blank(t: String) -> Bool:
    """`t` holds only XML whitespace (SP, TAB, CR, LF)."""
    var b = t.as_bytes()
    for i in range(len(b)):
        if b[i] != 0x20 and b[i] != 0x09 and b[i] != 0x0A and b[i] != 0x0D:
            return False
    return True


def _events(var rd: XmlReader) raises -> String:
    """The events of `rd` as `<name>`, `[text]`, `</name>`; text of only
    whitespace left out."""
    var seen = String()
    while True:
        var ev = rd.next_event()
        if ev.kind == XML_EOF:
            return seen
        elif ev.kind == XML_START:
            seen += "<" + rd.name_of(ev) + ">"
        elif ev.kind == XML_END:
            seen += "</" + rd.name_of(ev) + ">"
        elif ev.kind == XML_TEXT:
            var t = rd.text_of(ev)
            if not _blank(t):
                seen += "[" + t + "]"


# -- an Xcode version.plist ---------------------------------------------------


def test_version_plist_reads() raises -> Int:
    var f = 0
    var root = parse_xml(_version_plist("16C5032a"), skip_doctype=True)
    f += _eq(root.local, "plist", "version.plist: the root is <plist>")
    f += _eq(root.attr("version"), "1.0", "version.plist: <plist version>")
    var d = root.first_child("dict")
    f += _eq(
        _plist_string(d, "ProductBuildVersion"),
        "16C5032a",
        "version.plist: ProductBuildVersion",
    )
    f += _eq(
        _plist_string(d, "CFBundleShortVersionString"),
        "16.2",
        "version.plist: CFBundleShortVersionString",
    )
    # The pull reader in the mode: the DOCTYPE yields no event.
    f += _eq(
        _events(XmlReader.from_string(_version_plist("15A240d"), skip_doctype=True)),
        "<plist><dict><key>[CFBundleShortVersionString]</key><string>[16.2]"
        + "</string><key>[ProductBuildVersion]</key><string>[15A240d]"
        + "</string></dict></plist>",
        "version.plist: events of XmlReader.from_string",
    )
    var b = List[UInt8]()
    var s = String("<!DOCTYPE a><a>t</a>")
    var sb = s.as_bytes()
    for i in range(len(sb)):
        b.append(sb[i])
    f += _eq(
        _events(XmlReader(b^, skip_doctype=True)),
        "<a>[t]</a>",
        "the reader's constructor takes the mode",
    )
    return f


# -- XML 1.0 [28] doctypedecl, [75] ExternalID: the shapes the mode reads -----


def test_doctype_shapes_read() raises -> Int:
    var f = 0
    f += _eq(_root("<!DOCTYPE plist><plist/>", "bare"), "plist", "a bare name")
    f += _eq(
        _root('<!DOCTYPE a SYSTEM "a.dtd"><a/>', "system"), "a", "SYSTEM"
    )
    f += _eq(
        _root("<!DOCTYPE a SYSTEM 'a>[b'><a/>", "system quotes"),
        "a",
        "a single-quoted system literal holding '>' and '['",
    )
    f += _eq(
        _root("<!DOCTYPE a PUBLIC 'p' \"s\"><a/>", "public quotes"),
        "a",
        "PUBLIC, the public identifier single-quoted",
    )
    # [13] PubidChar: SP, CR, LF, letters, digits and -'()+,./:=?;!*#@$_%
    var every = String(
        '<!DOCTYPE a PUBLIC " \r\nabcdefghijklmnopqrstuvwxyz'
        + "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-'()+,./:=?;!*#@$_%"
        + '" "s"><a/>'
    )
    f += _eq(_root(every, "pubid"), "a", "every PubidChar in a public identifier")
    f += _eq(
        _root("<!DOCTYPE\ta\n\tPUBLIC\n'p'\t\"s\"\r\n><a/>", "spaces"),
        "a",
        "TAB, LF and CR between the parts and before '>'",
    )
    f += _eq(
        _root(
            '<?xml version="1.0"?><!-- c --><?pi x?><!DOCTYPE a>'
            + "<!-- d --><?pi y?>\n<a/>",
            "misc",
        ),
        "a",
        "[22] prolog: comments and PIs before and after the DOCTYPE",
    )
    # The root need not match the DOCTYPE's name: [VC: Root Element Type] is
    # a validity constraint, and this parser does not validate.
    f += _eq(_root("<!DOCTYPE x><a/>", "name"), "a", "the name is not checked")
    return f


# -- the default mode refuses every DOCTYPE ------------------------------------


def test_default_mode_refuses() raises -> Int:
    var f = 0
    var want = String(
        "xml: DTD refused: a document type declaration can declare entities,"
        + " external ones included, and this parser does not process DTDs"
        + " at byte 39"
    )
    try:
        _ = parse_xml(_version_plist("16C5032a"))
        print("FAIL the default mode accepted a version.plist")
        f += 1
    except e:
        f += _eq(String(e), want, "the default mode refuses a version.plist")
    f += _refused(
        _version_plist("16C5032a"),
        False,
        want,
        "skip_doctype=False refuses a version.plist",
    )
    var rd = XmlReader.from_string(_version_plist("16C5032a"))
    try:
        _ = _events(rd^)
        print("FAIL the default reader accepted a version.plist")
        f += 1
    except e:
        f += _eq(String(e), want, "the default reader refuses a version.plist")
    return f


# -- an internal subset is still refused in the mode ---------------------------


def test_internal_subset_refused() raises -> Int:
    var f = 0
    f += _refused(
        '<!DOCTYPE a [<!ENTITY x "boom">]><a>&x;</a>',
        True,
        _INTERNAL_SUBSET + "12",
        "an internal subset declaring an entity",
    )
    f += _refused(
        '<!DOCTYPE a SYSTEM "a.dtd" [<!ENTITY x SYSTEM "file:///etc/passwd">]>'
        + "<a>&x;</a>",
        True,
        _INTERNAL_SUBSET + "27",
        "SYSTEM and an internal subset declaring an external entity (XXE)",
    )
    f += _refused(
        '<!DOCTYPE a PUBLIC "p" "s"[]><a/>',
        True,
        _INTERNAL_SUBSET + "26",
        "PUBLIC and an empty internal subset, no S before '['",
    )
    f += _refused(
        "<!DOCTYPE a[]><a/>",
        True,
        _INTERNAL_SUBSET + "11",
        "an empty internal subset right after the name",
    )
    var lol = String('<!DOCTYPE a [<!ENTITY l0 "lol">')
    for i in range(1, 10):
        lol += "<!ENTITY l" + String(i) + ' "'
        for _ in range(10):
            lol += "&l" + String(i - 1) + ";"
        lol += '">'
    lol += "]><a>&l9;</a>"
    f += _refused(
        lol, True, _INTERNAL_SUBSET + "12", "entity expansion (billion laughs)"
    )
    return f


# -- no entity is expanded in the mode -----------------------------------------


def test_no_entity_expanded() raises -> Int:
    var f = 0
    f += _refused(
        _PLIST_DOCTYPE + "<plist>&ext;</plist>",
        True,
        _UNDECLARED + "109",
        "an entity the external DTD could declare, in text",
    )
    f += _refused(
        '<!DOCTYPE a SYSTEM "a.dtd"><a v="&ext;"/>',
        True,
        _UNDECLARED + "33",
        "an entity the external DTD could declare, in an attribute",
    )
    f += _refused(
        '<!DOCTYPE a SYSTEM "a.dtd"><a>&nbsp;</a>',
        True,
        _UNDECLARED + "30",
        "an HTML entity name",
    )
    var root = parse_xml(
        '<!DOCTYPE a SYSTEM "a.dtd"><a v="&lt;&#65;">&amp;&#x42;%pe;</a>',
        skip_doctype=True,
    )
    f += _eq(root.text, "&B%pe;", "predefined and character references in text")
    f += _eq(root.attr("v"), "<A", "predefined and character references in a value")
    return f


# -- XML 1.0 [22] prolog: where the DOCTYPE may stand --------------------------


def test_doctype_place() raises -> Int:
    var f = 0
    f += _refused("<a><!DOCTYPE a></a>", True, _PLACE + "3", "inside the root")
    f += _refused("<a/><!DOCTYPE a>", True, _PLACE + "4", "after the root")
    f += _refused(
        "<!DOCTYPE a><!DOCTYPE a><a/>", True, _PLACE + "12", "a second DOCTYPE"
    )
    f += _refused(
        '<!DOCTYPE a><?xml version="1.0"?><a/>',
        True,
        "xml: an XML declaration is only allowed at the start of the document"
        + " at byte 12",
        "the XML declaration after the DOCTYPE",
    )
    f += _refused("<!DOCTYPE a>", True, "xml: no root element", "only a DOCTYPE")
    f += _refused(
        "<!doctype a><a/>",
        True,
        "xml: markup declaration outside a DTD at byte 0",
        "the keyword is upper case only",
    )
    return f


# -- malformed declarations ------------------------------------------------------


def test_malformed_doctype() raises -> Int:
    var f = 0
    f += _refused("<!DOCTYPE", True, _MALFORMED + "9", "cut after the keyword")
    f += _refused("<!DOCTYPEa><a/>", True, _MALFORMED + "9", "no S after the keyword")
    f += _refused("<!DOCTYPE ", True, _MALFORMED + "10", "cut before the name")
    f += _refused("<!DOCTYPE ><a/>", True, _MALFORMED + "10", "no name")
    f += _refused(
        "<!DOCTYPE 1a><a/>", True, _MALFORMED + "10", "a name starting with a digit"
    )
    f += _refused(
        String("<!DOCTYPE a") + chr(0xD7) + "b><a/>",
        True,
        "xml: invalid character in a name (code point 215) at byte 11",
        "a name holding U+00D7, outside [4a] NameChar",
    )
    f += _refused("<!DOCTYPE a", True, _MALFORMED + "11", "cut after the name")
    f += _refused("<!DOCTYPE a b><a/>", True, _MALFORMED + "12", "junk after the name")
    f += _refused("<!DOCTYPE a SYSTEM", True, _MALFORMED + "18", "cut after SYSTEM")
    f += _refused(
        "<!DOCTYPE a SYSTEM><a/>", True, _MALFORMED + "18", "SYSTEM with no literal"
    )
    f += _refused(
        '<!DOCTYPE a SYSTEM"s"><a/>', True, _MALFORMED + "18", "no S after SYSTEM"
    )
    f += _refused(
        "<!DOCTYPE a SYSTEM s><a/>", True, _MALFORMED + "19", "an unquoted literal"
    )
    f += _refused(
        "<!DOCTYPE a SYSTEM ", True, _MALFORMED + "19", "cut before the literal"
    )
    f += _refused(
        '<!DOCTYPE a SYSTEM "s',
        True,
        "xml: unterminated literal in a document type declaration at byte 19",
        "an unterminated system literal",
    )
    f += _refused(
        '<!DOCTYPE a SYSTEM "s" b><a/>', True, _MALFORMED + "23", "junk after the literal"
    )
    f += _refused(
        '<!DOCTYPE a PUBLIC "p"><a/>',
        True,
        _MALFORMED + "22",
        "PUBLIC with no system literal",
    )
    f += _refused(
        '<!DOCTYPE a PUBLIC "p{" "s"><a/>',
        True,
        "xml: invalid character in a public identifier at byte 21",
        "'{' in a public identifier, outside [13] PubidChar",
    )
    f += _refused(
        "<!DOCTYPE a PUBLIC 'it's' \"s\"><a/>",
        True,
        _MALFORMED + "23",
        "an apostrophe ends a single-quoted public identifier",
    )
    f += _refused(
        "<!DOCTYPE a PUBLIC 'p' 's",
        True,
        "xml: unterminated literal in a document type declaration at byte 23",
        "an unterminated system literal after PUBLIC",
    )
    return f


def main() raises:
    var failures = 0
    failures += test_version_plist_reads()
    failures += test_doctype_shapes_read()
    failures += test_default_mode_refuses()
    failures += test_internal_subset_refused()
    failures += test_no_entity_expanded()
    failures += test_doctype_place()
    failures += test_malformed_doctype()
    if failures != 0:
        raise Error(String(failures) + " xml DOCTYPE-mode assertion(s) failed")
    print("OK — xml DOCTYPE-mode tests pass")
