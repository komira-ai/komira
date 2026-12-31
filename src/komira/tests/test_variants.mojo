"""komira._variants: the CPU-level variant of libkomira this CPU runs, chosen
from a native directory's VARIANTS manifest, on the fixtures and the table of
choices the Python and Node selectors are held to, and the open of the chosen
file by komira._lib.open_library.

What it holds:
- every row of the shared table of choices: a CPU at each level gets that
  level, a v4 CPU where v4 is not shipped gets v3, arm64 reads `Features` and
  x86 `flags`, a manifest with no features reads no cpuinfo, and a CPU below
  the floor is refused naming the floor's missing features in the manifest's
  order;
- the shipped manifest is the linux-x86_64 row's two levels, and its v3 line
  needs exactly the flags of the x86-64-v3 check of a library with no manifest;
- an x86-64-v2 CPU never gets the x86-64-v3 variant: a Westmere, and the v3
  CPU without any one flag only v3 needs, a flag on one processor only, on the
  `vmx flags` line only or as part of a longer word, each get the floor;
- the manifest is read as written: the last line the CPU runs wins, a field
  after the third is ignored, a last line without a newline and CR LF endings
  are read;
- each refusal by exact message: an unreadable cpuinfo, a manifest that is
  missing, empty, not UTF-8 or has a line without three fields, a name or a
  path inside the directory, features where the platform has no feature key,
  and a chosen file that is missing (no lower variant is chosen instead);
- open_library opens the chosen file of a directory with a manifest, without
  the x86-64-v3 check, and refuses a CPU below the floor before opening
  anything; a bare file name and a path whose directory has no manifest choose
  no variant, so they open as before.

The fixtures are python/tests/fixtures/isa_variants, staged at isa_variants/,
with the CPU test's x86-64-v3 cpuinfo beside them and the manifest the build
writes from the linux-x86_64 row as isa_variants/VARIANTS_shipped. The
directories the cases need are written under TEST_TMPDIR with every
`variants/` of a manifest's paths written `levels/`: a native directory holds
the file VARIANTS beside the directory `variants/`, which a case-insensitive
file system (macOS) cannot hold side by side, and the choice is read by the
variant's name. No case reads the host's /proc/cpuinfo.
"""

from std.collections import Dict
from std.os import getenv, makedirs
from std.os.path import isfile
from std.pathlib import Path
from std.sys import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira._lib import open_library, x86_64_v3_flags
from komira._variants import (
    Variant,
    choose,
    cpu_features,
    feature_key,
    parse_manifest,
    select_variant,
    this_machine,
    this_system,
    variant_file,
    words,
)
from komira_error import KomiraError, Stage

comptime _FIXTURES = "isa_variants/"
comptime _MODES = "standin/modes.lib"


def _scratch() raises -> String:
    var d = getenv("TEST_TMPDIR", "")
    if d == "":
        raise Error("TEST_TMPDIR is not set; the test runner sets it")
    return d


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _write(path: String, text: String) raises -> String:
    var slash = path.rfind("/").or_else(-1)
    if slash > 0:
        makedirs(String(path[byte=:slash]), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)
    return path


def _fixture(name: String) -> String:
    return String(_FIXTURES) + name


def _lines(text: String) -> List[List[String]]:
    """The tab-separated fields of each line of a manifest or table text."""
    var out = List[List[String]]()
    var lines = text.split("\n")
    for i in range(len(lines)):
        var line = String(lines[i])
        if line == "":
            continue
        var fields = List[String]()
        var parts = line.split("\t")
        for p in range(len(parts)):
            fields.append(String(parts[p]))
        out.append(fields^)
    return out^


def _manifest(name: String) raises -> String:
    """The fixture manifest `VARIANTS_<name>`, with `variants/` written
    `levels/` (the module header says why)."""
    return _read(_fixture("VARIANTS_" + name)).replace("variants/", "levels/")


def _dir_with(name: String, manifest: String) raises -> String:
    """A directory `name` under TEST_TMPDIR with `manifest` as its VARIANTS
    and an empty file at the path of each of its lines."""
    var d = _scratch() + "/" + name
    _ = _write(d + "/VARIANTS", manifest)
    var rows = _lines(manifest.replace("\r", ""))
    for i in range(len(rows)):
        if len(rows[i]) > 1:
            _ = _write(d + "/" + rows[i][1], "")
    return d


def _x86(directory: String, cpuinfo: String) raises -> String:
    return select_variant(directory, cpuinfo, "linux", "x86_64")


def _refusal(directory: String, cpuinfo: String, system: String = "linux", machine: String = "x86_64") -> KomiraError:
    try:
        _ = select_variant(directory, cpuinfo, system, machine)
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "accepted")


def _unsupported(directory: String, floor: String, missing: String, cpuinfo: String, key: String = "flags") -> String:
    return (
        "this CPU runs no variant of libkomira in " + directory + ": the lowest, " + floor + ", needs " + missing
        + ", which the `" + key + "` lines of " + cpuinfo + " do not all list"
    )


def _without(content: String, drop: List[String], processor: Int = -1, key: String = "flags") -> String:
    """`content` with the words `drop` taken off the `key` line of every
    processor, or only of the `processor`-th one (from 0)."""
    var out = List[String]()
    var seen = -1
    var lines = content.split("\n")
    for i in range(len(lines)):
        var line = String(lines[i])
        var colon = line.find(":").or_else(-1)
        if colon >= 0:
            var name = words(String(line[byte=:colon]))
            if len(name) == 1 and name[0] == key:
                seen += 1
                if processor < 0 or processor == seen:
                    var kept = List[String]()
                    var have = words(String(line[byte = colon + 1 :]))
                    for w in range(len(have)):
                        var dropped = False
                        for d in range(len(drop)):
                            if have[w] == drop[d]:
                                dropped = True
                        if not dropped:
                            kept.append(have[w])
                    line = String(line[byte=:colon]) + ": " + " ".join(kept)
        out.append(line)
    return "\n".join(out)


def test_each_row_of_the_table_of_choices() raises:
    var dirs = Dict[String, String]()
    dirs["shipped"] = _dir_with("m_shipped", _manifest("shipped"))
    dirs["VARIANTS_x86_64_v4"] = _dir_with("m_v4", _manifest("x86_64_v4"))
    dirs["VARIANTS_aarch64"] = _dir_with("m_aarch64", _manifest("aarch64"))
    dirs["VARIANTS_macos"] = _dir_with("m_macos", _manifest("macos"))
    var rows = _lines(_read(_fixture("choices.tsv")))
    assert_equal(" ".join(rows[0]), "cpuinfo system machine manifest choice")
    assert_true(len(rows) > 1)
    for r in range(1, len(rows)):
        ref row = rows[r]
        var directory = dirs[row[3]].copy()
        var manifest_name = row[3].replace("VARIANTS_", "")
        var variants = _lines(_manifest(manifest_name))
        var cpuinfo = _scratch() + "/no_such_cpuinfo" if row[0] == "-" else _fixture(row[0])
        var context = row[0] + " " + row[3]
        if row[4].startswith("refused "):
            var e = _refusal(directory, cpuinfo, row[1], row[2])
            assert_equal(e.code.value(), "CPU_UNSUPPORTED", context)
            assert_true(e.stage == Stage.SETUP, context)
            var missing = String(row[4][byte=8:]).replace(" ", ", ")
            assert_equal(
                String(e),
                _unsupported(directory, variants[0][0], missing, cpuinfo, feature_key(row[1], row[2])),
                context,
            )
        else:
            var got = select_variant(directory, cpuinfo, row[1], row[2])
            var name = String("")
            for v in range(len(variants)):
                if directory + "/" + variants[v][1] == got:
                    name = variants[v][0].copy()
            assert_equal(name, row[4], context)


def test_the_shipped_manifest_is_the_rows_two_levels() raises:
    var shipped = _lines(_read(_fixture("VARIANTS_shipped")))
    assert_equal(len(shipped), 2)
    assert_equal(shipped[0][0] + " " + shipped[0][1], "x86-64-v2 libkomira.so")
    assert_equal(shipped[1][0] + " " + shipped[1][1], "x86-64-v3 variants/x86-64-v3/libkomira.so")
    # The v3 line needs exactly the flags of the check of a library with no
    # manifest, and the floor exactly x86-64-v2's of them.
    var v3 = words(shipped[1][2])
    var check = x86_64_v3_flags()
    assert_equal(len(v3), len(check))
    for i in range(len(check)):
        assert_true(check[i] in v3, check[i])
    var floor = words(shipped[0][2])
    assert_equal(len(floor), 7)
    for i in range(7):
        assert_true(check[i] in floor, check[i])


def test_an_x86_64_v2_cpu_never_gets_the_v3_variant() raises:
    var d = _dir_with("v2_never_v3", _manifest("shipped"))
    var floor = d + "/libkomira.so"
    var v3_file = d + "/levels/x86-64-v3/libkomira.so"
    assert_equal(_x86(d, _fixture("cpuinfo_x86_64_westmere.txt")), floor)
    var v3_text = _read(_fixture("cpuinfo_x86_64_v3.txt"))
    assert_equal(_x86(d, _fixture("cpuinfo_x86_64_v3.txt")), v3_file)
    # Without any one feature only x86-64-v3 needs, the CPU gets x86-64-v2.
    var v3_only: List[String] = ["abm", "avx", "avx2", "bmi1", "bmi2", "f16c", "fma", "movbe"]
    for i in range(len(v3_only)):
        var drop: List[String] = [v3_only[i]]
        var one = _write(_scratch() + "/v3_without_" + v3_only[i], _without(v3_text, drop))
        assert_equal(_x86(d, one), floor, v3_only[i])
    # A feature counts only when every processor lists it.
    var avx2: List[String] = ["avx2"]
    var second = _write(_scratch() + "/avx2_on_one", _without(v3_text, avx2, processor=1))
    assert_equal(_x86(d, second), floor)
    # Only the `flags` key counts: avx2 on the `vmx flags` line alone does not.
    var vmx = _without(v3_text, avx2).replace("vmx flags\t: ", "vmx flags\t: avx2 ")
    assert_true("vmx flags\t: avx2 " in vmx)
    assert_equal(_x86(d, _write(_scratch() + "/avx2_on_vmx", vmx)), floor)
    # A feature is a whole word: avx2x does not give avx2.
    var part = _without(v3_text, avx2).replace(" avx ", " avx avx2x ")
    assert_true(" avx2x " in part)
    assert_equal(_x86(d, _write(_scratch() + "/avx2_as_part", part)), floor)


def test_a_cpu_below_the_floor_is_refused_naming_the_floor_features() raises:
    var d = _dir_with("below_floor", _manifest("shipped"))
    var drop: List[String] = ["popcnt", "avx2"]
    var low = _write(_scratch() + "/no_popcnt", _without(_read(_fixture("cpuinfo_x86_64_v3.txt")), drop))
    var e = _refusal(d, low)
    assert_equal(e.code.value(), "CPU_UNSUPPORTED")
    assert_equal(String(e), _unsupported(d, "x86-64-v2", "popcnt", low))
    # A text with no `flags` line has no features, so it is below every line.
    var none = _write(_scratch() + "/no_flags_line", "processor\t: 0\nmodel name\t: none\n")
    assert_equal(
        String(_refusal(d, none)),
        _unsupported(d, "x86-64-v2", "cx16, lahf_lm, pni, popcnt, sse4_1, sse4_2, ssse3", none),
    )


def test_arm64_reads_the_features_line() raises:
    var d = _dir_with("arm64", _manifest("aarch64"))
    var n1 = _read(_fixture("cpuinfo_aarch64_neoverse_n1.txt"))
    var atomics: List[String] = ["atomics"]
    var no_atomics = _write(_scratch() + "/n1_without_atomics", _without(n1, atomics, processor=2, key="Features"))
    assert_equal(select_variant(d, no_atomics, "linux", "aarch64"), d + "/libkomira.so")
    var fp: List[String] = ["fp"]
    var no_fp = _write(_scratch() + "/n1_without_fp", _without(n1, fp, key="Features"))
    assert_equal(String(_refusal(d, no_fp, "linux", "aarch64")), _unsupported(d, "generic", "fp", no_fp, "Features"))


def test_the_manifest_is_read_as_written() raises:
    var v3 = _fixture("cpuinfo_x86_64_v3.txt")
    # The last line the CPU runs wins: a manifest is not re-sorted.
    var order = _dir_with("order", "low\tlow.so\t\nhigh\thigh.so\tavx2\n")
    assert_equal(_x86(order, v3), order + "/high.so")
    var down = _dir_with("down", "high\thigh.so\tavx2\nlow\tlow.so\t\n")
    assert_equal(_x86(down, v3), down + "/low.so")
    # A field after the third is ignored, so the manifest can grow.
    var extra = _dir_with("extra", "x86-64-v2\tlibkomira.so\tpni\tsize=1\tmore\n")
    assert_equal(_x86(extra, v3), extra + "/libkomira.so")
    # A last line without a newline is a line.
    var no_newline = _dir_with("no_newline", "x86-64-v2\tlibkomira.so\tpni\nx86-64-v3\tv3.so\tavx2")
    assert_equal(_x86(no_newline, v3), no_newline + "/v3.so")
    # Lines ended by CR LF: the CR is whitespace at the end of the features.
    var crlf = _dir_with("crlf", "x86-64-v2\tlibkomira.so\tpni\r\nx86-64-v3\tv3.so\tavx2\r\n")
    assert_equal(_x86(crlf, v3), crlf + "/v3.so")


def test_a_manifest_with_no_features_reads_no_cpuinfo() raises:
    var d = _dir_with("no_features", _manifest("macos"))
    var gone = _scratch() + "/no_such_cpuinfo"
    assert_false(isfile(gone))
    var platforms: List[String] = ["darwin arm64", "linux x86_64", "linux riscv64"]
    for i in range(len(platforms)):
        var p = platforms[i].split(" ")
        assert_equal(select_variant(d, gone, String(p[0]), String(p[1])), d + "/libkomira.dylib", platforms[i])


def test_the_feature_key_of_each_platform() raises:
    assert_equal(feature_key("linux", "x86_64"), "flags")
    assert_equal(feature_key("linux", "aarch64"), "Features")
    assert_equal(feature_key("linux", "riscv64"), "")
    assert_equal(feature_key("darwin", "arm64"), "")
    assert_equal(feature_key("darwin", "x86_64"), "")
    comptime if CompilationTarget.is_macos():
        assert_equal(this_system() + " " + this_machine(), "darwin arm64")
    elif CompilationTarget.is_x86():
        assert_equal(this_system() + " " + this_machine(), "linux x86_64")
    else:
        assert_equal(this_system() + " " + this_machine(), "linux aarch64")


def test_the_features_every_processor_lists() raises:
    var text = "processor\t: 0\nflags\t\t: fpu sse avx2\nvmx flags\t: ept\nprocessor\t: 1\nflags\t: sse fpu\n"
    assert_equal(" ".join(cpu_features(text, "flags")), "fpu sse")
    assert_equal(len(cpu_features(text, "Features")), 0)
    assert_equal(len(cpu_features("", "flags")), 0)
    assert_equal(" ".join(words(" a\tb\r c  ")), "a b c")


def test_choose_takes_the_last_line_the_cpu_runs() raises:
    var x: List[String] = ["x"]
    var xy_needs: List[String] = ["x", "y"]
    var z: List[String] = ["z"]
    var variants = List[Variant]()
    variants.append(Variant(String("a"), String("a.so"), x^))
    variants.append(Variant(String("b"), String("b.so"), xy_needs^))
    variants.append(Variant(String("c"), String("c.so"), z^))
    var xy: List[String] = ["y", "x"]
    assert_equal(choose(variants, xy).value(), 1)
    var xz: List[String] = ["x", "z"]
    assert_equal(choose(variants, xz).value(), 2)
    var none = List[String]()
    assert_false(Bool(choose(variants, none)))


def _manifest_refusal(text: String) -> String:
    try:
        _ = parse_manifest("m/VARIANTS", text)
    except e:
        assert_equal(e.code.value(), "LIBRARY_NOT_LOADED")
        return String(e)
    return "accepted"


def test_a_malformed_manifest_is_refused_naming_the_line() raises:
    assert_equal(_manifest_refusal(""), "the variant manifest m/VARIANTS names no variant")
    assert_equal(_manifest_refusal("\n"), "line 1 of the variant manifest m/VARIANTS is not `<name><TAB><path><TAB><features>`: ''")
    assert_equal(
        _manifest_refusal("a\ta.so\t\nb\tb.so\n"),
        "line 2 of the variant manifest m/VARIANTS is not `<name><TAB><path><TAB><features>`: 'b\\tb.so'",
    )
    assert_equal(
        _manifest_refusal("\ta.so\tpni\n"),
        "line 1 of the variant manifest m/VARIANTS is not `<name><TAB><path><TAB><features>`: '\\ta.so\\tpni'",
    )
    assert_equal(
        _manifest_refusal("a\t\tpni\n"),
        "line 1 of the variant manifest m/VARIANTS is not `<name><TAB><path><TAB><features>`: 'a\\t\\tpni'",
    )
    assert_equal(
        _manifest_refusal("a\t/lib/a.so\t\n"),
        "line 1 of the variant manifest m/VARIANTS names '/lib/a.so', which is not a path inside its directory",
    )
    assert_equal(
        _manifest_refusal("a\tx/../../a.so\t\n"),
        "line 1 of the variant manifest m/VARIANTS names 'x/../../a.so', which is not a path inside its directory",
    )
    assert_equal(_manifest_refusal("a\tx/..a.so\t\n"), "accepted")


def test_a_manifest_that_cannot_be_read_is_refused() raises:
    var missing = _scratch() + "/no_manifest"
    makedirs(missing, exist_ok=True)
    var e = _refusal(missing, _fixture("cpuinfo_x86_64_v3.txt"))
    assert_equal(e.code.value(), "LIBRARY_NOT_LOADED")
    var opened = String("")
    try:
        _ = open(missing + "/VARIANTS", "r")
    except oe:
        opened = String(oe)
    assert_equal(String(e), "cannot read the variant manifest " + missing + "/VARIANTS: " + opened)
    var bad = _scratch() + "/not_utf8"
    makedirs(bad, exist_ok=True)
    var raw: List[UInt8] = [0x61, 0x09, 0xFF, 0x09, 0x0A]
    Path(bad + "/VARIANTS").write_bytes(Span(raw))
    var u = _refusal(bad, _fixture("cpuinfo_x86_64_v3.txt"))
    assert_equal(u.code.value(), "LIBRARY_NOT_LOADED")
    var decoded = String("")
    try:
        _ = StringSlice(from_utf8=Span(raw))
    except de:
        decoded = String(de)
    assert_equal(String(u), "the variant manifest " + bad + "/VARIANTS is not UTF-8: " + decoded)
    # A VARIANTS that is there and is no file is refused, not taken for no
    # manifest: the library is not opened through the x86-64-v3 check instead.
    var odd = _scratch() + "/manifest_is_a_directory"
    makedirs(odd + "/VARIANTS", exist_ok=True)
    var read_dir = String("")
    try:
        with open(odd + "/VARIANTS", "r") as f:
            _ = f.read_bytes()
    except re:
        read_dir = String(re)
    var refused = String("")
    try:
        _ = variant_file(odd + "/libkomira.so", _fixture("cpuinfo_x86_64_v3.txt"))
    except ve:
        assert_equal(ve.code.value(), "LIBRARY_NOT_LOADED")
        refused = String(ve)
    assert_equal(refused, "cannot read the variant manifest " + odd + "/VARIANTS: " + read_dir)


def test_an_unreadable_cpuinfo_is_refused() raises:
    var d = _dir_with("unreadable", _manifest("shipped"))
    var gone = _scratch() + "/no_such_cpuinfo"
    var e = _refusal(d, gone)
    assert_equal(e.code.value(), "LIBRARY_NOT_LOADED")
    var opened = String("")
    try:
        _ = open(gone, "r")
    except oe:
        opened = String(oe)
    assert_equal(
        String(e),
        "cannot read the CPU features from " + gone + ", so it is not known which variant of libkomira in " + d
        + " this CPU runs: " + opened,
    )


def test_features_where_the_platform_has_no_key_are_refused() raises:
    var d = _dir_with("no_key", _manifest("shipped"))
    var e = _refusal(d, _fixture("cpuinfo_x86_64_v3.txt"), "darwin", "arm64")
    assert_equal(e.code.value(), "LIBRARY_NOT_LOADED")
    assert_equal(
        String(e),
        "the variant manifest " + d
        + "/VARIANTS lists CPU features, which are read from /proc/cpuinfo only on Linux x86_64 and aarch64, and this is darwin arm64",
    )


def test_a_missing_variant_file_is_refused_never_a_lower_one() raises:
    var d = _scratch() + "/without_v3"
    _ = _write(d + "/VARIANTS", _manifest("shipped"))
    _ = _write(d + "/libkomira.so", "")
    var e = _refusal(d, _fixture("cpuinfo_x86_64_v3.txt"))
    assert_equal(e.code.value(), "LIBRARY_NOT_LOADED")
    assert_equal(
        String(e),
        "the variant manifest " + d + "/VARIANTS names " + d
        + "/levels/x86-64-v3/libkomira.so for x86-64-v3, the variant this CPU runs, and there is no such file; no lower variant is loaded in its place",
    )
    # The floor is there, and a CPU that runs only the floor still gets it.
    assert_equal(_x86(d, _fixture("cpuinfo_x86_64_westmere.txt")), d + "/libkomira.so")


def _copy(src: String, dst: String) raises:
    var slash = dst.rfind("/").or_else(-1)
    makedirs(String(dst[byte=:slash]), exist_ok=True)
    Path(dst).write_bytes(Span(Path(src).read_bytes()))


def _open_path(name: String, cpuinfo: String) -> String:
    try:
        var lib = open_library(name, cpuinfo)
        return lib.path.copy()
    except e:
        return String(e.code.or_else(String("-"))) + ": " + String(e)


def test_open_library_opens_the_variant_the_cpu_runs() raises:
    var d = _scratch() + "/open"
    _copy(_MODES, d + "/libkomira.so")
    comptime if CompilationTarget.is_linux() and CompilationTarget.is_x86():
        _ = _write(d + "/VARIANTS", _manifest("shipped"))
        _copy(_MODES, d + "/levels/x86-64-v3/libkomira.so")
        assert_equal(_open_path(d + "/libkomira.so", _fixture("cpuinfo_x86_64_westmere.txt")), d + "/libkomira.so")
        assert_equal(
            _open_path(d + "/libkomira.so", _fixture("cpuinfo_x86_64_v3.txt")), d + "/levels/x86-64-v3/libkomira.so"
        )
        # A CPU below the floor is refused before anything is opened.
        var core2 = _fixture("cpuinfo_x86_64_core2.txt")
        assert_equal(
            _open_path(d + "/libkomira.so", core2),
            "CPU_UNSUPPORTED: " + _unsupported(d, "x86-64-v2", "popcnt, sse4_2", core2),
        )
    else:
        _ = _write(d + "/VARIANTS", _manifest("macos").replace("libkomira.dylib", "libkomira.so"))
        assert_equal(_open_path(d + "/libkomira.so", _scratch() + "/no_such_cpuinfo"), d + "/libkomira.so")


def test_a_path_without_a_manifest_opens_as_before() raises:
    var gone = _scratch() + "/no_such_cpuinfo"
    assert_false(Bool(variant_file("libkomira.so", gone)))
    assert_false(Bool(variant_file(_MODES, gone)))
    # A directory with no manifest holds one library: no variant is chosen.
    var plain = _scratch() + "/plain"
    _copy(_MODES, plain + "/libkomira.so")
    assert_false(Bool(variant_file(plain + "/libkomira.so", gone)))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
