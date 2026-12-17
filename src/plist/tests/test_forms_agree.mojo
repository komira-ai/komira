# =============================================================================
# plist/tests/test_forms_agree.mojo — the XML and the binary form of one
# fixture read to the same values.
# =============================================================================
#
# tests/fixtures/ holds two pairs, each the same property list in both forms:
#
#   * version.xml.plist and version.binary.plist, copied from
#     komira-ai/hostkeeper (`crates/hostkeeper-daemon/tests/fixtures/
#     maintenance/plist/`): the pair hostkeeper's maintenance collector reads,
#     a dictionary of a string, a boolean, an integer and an array;
#   * kinds.xml.plist and kinds.binary.plist, written by Python's `plistlib`
#     from one dictionary: every kind the XML form holds (strings ASCII,
#     escaped and beyond the BMP, which the binary form writes as UTF-16;
#     integers at each binary size, the 16-byte one included; reals; dates
#     before and after 2001; data short, long and empty; empty and nested
#     collections; a dictionary and an array longer than 15, whose binary
#     lengths follow their markers).
#
# Holds that each form of each pair, read by `read_plist` and by its own
# reader, equals the value written out below, so the two forms equal each
# other and neither reader can drop, add or alter a value unseen.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from plist import (
    PlistDate,
    PlistKind,
    PlistValue,
    read_plist,
    read_plist_binary,
    read_plist_xml,
)


comptime _DIR = "src/plist/tests/fixtures/"


def _read(name: String) raises -> List[UInt8]:
    with open(String(_DIR, name), "r") as f:
        return f.read_bytes()


def _strings(names: List[String]) raises -> PlistValue:
    var array = PlistValue(PlistKind.ARRAY)
    for i in range(len(names)):
        array.append(PlistValue(string=names[i]))
    return array^


def _version() raises -> PlistValue:
    """The dictionary hostkeeper's version.plist pair holds."""
    var top = PlistValue(PlistKind.DICTIONARY)
    top.insert("CFBundleShortVersionString", PlistValue(string="27.2"))
    top.insert("Enabled", PlistValue(boolean=True))
    top.insert("Count", PlistValue(integer=3))
    top.insert("Names", _strings(["Deferrals", "CatalogURL"]))
    return top^


def _kinds() raises -> PlistValue:
    """The dictionary the kinds pair holds."""
    var top = PlistValue(PlistKind.DICTIONARY)
    top.insert(
        "Array",
        _strings(
            [
                "one",
                "two",
                "three",
                "four",
                "five",
                "six",
                "seven",
                "eight",
                "nine",
                "ten",
                "eleven",
                "twelve",
                "thirteen",
                "fourteen",
                "fifteen",
                "sixteen",
            ]
        ),
    )
    var short: List[UInt8] = [0x00, 0x01, 0xFE, 0xFF]
    top.insert("Data", PlistValue(data=short))
    top.insert("DataEmpty", PlistValue(data=List[UInt8]()))
    var long = List[UInt8]()
    for i in range(40):
        long.append(UInt8(i))
    top.insert("DataLong", PlistValue(data=long))
    top.insert(
        "Date", PlistValue(date=PlistDate(unix_seconds=1_788_265_845))
    )
    top.insert(
        "DateBefore2001",
        PlistValue(date=PlistDate(unix_seconds=946_684_799)),
    )
    top.insert("EmptyArray", PlistValue(PlistKind.ARRAY))
    top.insert("EmptyDict", PlistValue(PlistKind.DICTIONARY))
    top.insert("EmptyString", PlistValue(string=""))
    top.insert("False", PlistValue(boolean=False))
    top.insert("Int0", PlistValue(integer=0))
    top.insert("Int255", PlistValue(integer=255))
    top.insert("Int4294967295", PlistValue(integer=4_294_967_295))
    top.insert("Int65535", PlistValue(integer=65_535))
    top.insert("IntI64Max", PlistValue(integer=Int64.MAX))
    top.insert("IntI64Min", PlistValue(integer=Int64.MIN))
    top.insert("IntMinus1", PlistValue(integer=-1))
    top.insert("IntU64Max", PlistValue(unsigned=UInt64.MAX))
    var leaf = PlistValue(PlistKind.DICTIONARY)
    leaf.insert("Leaf", PlistValue(string="leaf"))
    var deep = PlistValue(PlistKind.ARRAY)
    deep.append(PlistValue(boolean=True))
    deep.append(leaf^)
    var inner = PlistValue(PlistKind.DICTIONARY)
    inner.insert("Deep", deep^)
    var nested = PlistValue(PlistKind.DICTIONARY)
    nested.insert("Inner", inner^)
    top.insert("Nested", nested^)
    top.insert("RealHalf", PlistValue(real=0.5))
    top.insert("RealLarge", PlistValue(real=1e300))
    top.insert("RealNegative", PlistValue(real=-2.25))
    top.insert(
        "StringLongAscii",
        PlistValue(string="a string longer than fifteen bytes"),
    )
    top.insert(
        "StringMarkup",
        PlistValue(string="a < b & c > d \"quoted\" 'single'"),
    )
    top.insert(
        "StringUnicode",
        PlistValue(string="naïve café ✓ 🍎"),
    )
    top.insert("True", PlistValue(boolean=True))
    return top^


def _assert_same(got: PlistValue, want: PlistValue, place: String) raises:
    """`got` equals `want`; on a difference, names the first key or index
    where they part, so a failure says which value a reader got wrong."""
    assert_true(got.kind() == want.kind(), String(place, ": kind ", got.kind()))
    if want.kind() == PlistKind.DICTIONARY:
        var keys = want.keys()
        assert_equal(len(got), len(keys), String(place, ": key count"))
        for i in range(len(keys)):
            assert_true(got.has(keys[i]), String(place, ": no ", keys[i]))
            _assert_same(
                got.get(keys[i]), want.get(keys[i]), String(place, ".", keys[i])
            )
    elif want.kind() == PlistKind.ARRAY:
        assert_equal(len(got), len(want), String(place, ": length"))
        for i in range(len(want)):
            _assert_same(got.at(i), want.at(i), String(place, "[", i, "]"))
    else:
        assert_true(got == want, place)
    assert_true(got == want, place)


def _assert_pair(name: String, want: PlistValue) raises:
    var xml = _read(String(name, ".xml.plist"))
    var binary = _read(String(name, ".binary.plist"))
    _assert_same(read_plist(xml), want, String(name, " xml"))
    _assert_same(read_plist_xml(xml), want, String(name, " xml, own reader"))
    _assert_same(read_plist(binary), want, String(name, " binary"))
    _assert_same(
        read_plist_binary(binary), want, String(name, " binary, own reader")
    )
    assert_true(read_plist(xml) == read_plist(binary), name)


def test_the_version_pair_reads_to_the_same_values() raises:
    _assert_pair("version", _version())


def test_the_kinds_pair_reads_to_the_same_values() raises:
    _assert_pair("kinds", _kinds())


def _assert_scalars(top: PlistValue, form: String) raises:
    assert_equal(top.get("IntU64Max").as_unsigned(), UInt64.MAX, form)
    assert_equal(top.get("IntI64Min").as_signed(), Int64.MIN, form)
    assert_equal(top.get("IntI64Max").as_unsigned(), UInt64(Int64.MAX), form)
    assert_equal(top.get("IntMinus1").as_signed(), -1, form)
    assert_equal(top.get("RealLarge").as_real(), 1e300, form)
    assert_equal(String(top.get("Date").as_date()), "2026-09-01T12:30:45Z", form)
    assert_equal(
        String(top.get("DateBefore2001").as_date()),
        "1999-12-31T23:59:59Z",
        form,
    )
    assert_equal(
        top.get("StringUnicode").as_string(),
        "naïve café ✓ 🍎",
        form,
    )
    assert_equal(len(top.get("DataLong").as_data()), 40, form)


def test_the_kinds_pair_keeps_each_scalar_exactly() raises:
    """The values that equality alone might let pass: each integer through
    both accessors, the reals and dates as numbers, the UTF-16 string as its
    UTF-8 text."""
    _assert_scalars(read_plist(_read("kinds.binary.plist")), "binary")
    _assert_scalars(read_plist(_read("kinds.xml.plist")), "xml")


def test_the_binary_keys_keep_the_order_of_the_list() raises:
    """Both forms list the keys in the same order, and so do their values."""
    var xml = read_plist(_read("kinds.xml.plist")).keys()
    var binary = read_plist(_read("kinds.binary.plist")).keys()
    assert_equal(len(xml), len(binary))
    for i in range(len(xml)):
        assert_equal(xml[i], binary[i])
    assert_equal(xml[0], "Array")
    assert_equal(xml[len(xml) - 1], "True")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
