# A scan of the package's own sources. Every source the library compiles is
# staged as this test's data, at src/<path>; the test reads each one and fails
# if any:
#   * reads the environment (the page-size test seam is a setter, never an
#     environment variable),
#   * names a raw pointer in the signature of a public function (one whose
#     name does not start with a single underscore): pointers are taken from
#     Spans inside the bodies only,
#   * rebuilds an address from an integer, or names a wildcard origin,
#   * imports a komira package that is not one of the library's deps (or
#     the package itself), or names komira_obs, komira_serde or komira_core;
#     in particular it never imports the reader, parquet.
# It also checks that the files it read are every staged one, subdirectories
# included, so a new module that the scan does not read fails it.
from std.os import listdir
from std.os.path import isdir
from std.testing import assert_equal, assert_true


def _count(hay: String, needle: String) -> Int:
    var n = 0
    var at = hay.find(needle).or_else(-1)
    while at >= 0:
        n += 1
        at = hay.find(needle, at + needle.byte_length()).or_else(-1)
    return n


def _is_name_byte(b: Int) -> Bool:
    # [A-Za-z0-9_]: a byte that continues an identifier.
    return (b >= 97 and b <= 122) or (b >= 65 and b <= 90) or (b >= 48 and b <= 57) or (
        b == 95
    )


def _raw_pointer_count(hay: String) -> Int:
    """How often `Pointer` or `UnsafePointer` appears as a whole name.

    `ArcPointer`, `OwnedPointer` and `OpaquePointer` are other names, so a
    signature that takes an `Optional[ArcPointer[...]]` names no raw pointer.
    """
    var bytes = hay.as_bytes()
    var names: List[String] = ["Pointer", "UnsafePointer"]
    var n = 0
    for k in range(len(names)):
        var at = hay.find(names[k]).or_else(-1)
        while at >= 0:
            var end = at + names[k].byte_length()
            var starts = at == 0 or not _is_name_byte(Int(bytes[at - 1]))
            var ends = end == len(bytes) or not _is_name_byte(Int(bytes[end]))
            if starts and ends:
                n += 1
            at = hay.find(names[k], end).or_else(-1)
    return n


def _read(name: String) raises -> String:
    with open(String("src/") + name, "r") as f:
        return f.read()


comptime _FILES: List[String] = [
    "__init__.mojo",
    "column_page.mojo",
    "decimal_encode.mojo",
    "dict_encoder.mojo",
    "dict_encoder_numeric.mojo",
    "encoded_column.mojo",
    "file_assembly.mojo",
    "page_crc.mojo",
    "page_size_limit.mojo",
    "record_batch_column.mojo",
    "record_batch_multi.mojo",
    "record_batch_schema.mojo",
    "record_batch_writer.mojo",
    "stats.mojo",
    "thrift_writer.mojo",
    "writer.mojo",
    "writer_advanced.mojo",
    "writer_bloom.mojo",
    "writer_bitpack.mojo",
    "writer_bss.mojo",
    "writer_delta.mojo",
    "writer_dict.mojo",
    "writer_dict_numeric.mojo",
    "writer_encode.mojo",
    "writer_float_stats.mojo",
    "writer_helpers.mojo",
    "writer_multi_batch.mojo",
    "writer_multi_batch_stats.mojo",
    "writer_page_index.mojo",
]


def _staged(dir: String, mut found: List[String]) raises:
    """Every file under src/<dir>, as a path relative to src/."""
    var root = String("src") if dir == "" else String("src/") + dir
    var names = listdir(root)
    for i in range(len(names)):
        var rel = names[i] if dir == "" else dir + "/" + names[i]
        if isdir(String("src/") + rel):
            _staged(rel, found)
        else:
            found.append(rel)


def _is_public(name: String) -> Bool:
    # `__init__`, `__eq__`, ... are public; `_x` is package-private.
    return not name.startswith("_") or name.startswith("__")


def _public_signatures(text: String) raises -> List[String]:
    """The full text of each public `def` signature in `text`: from the line
    holding `def` to the line that ends the signature with `:`."""
    var lines = text.split("\n")
    var sigs = List[String]()
    var i = 0
    while i < len(lines):
        var line = String(lines[i])
        var stripped = String(line.lstrip())
        if stripped.startswith("def "):
            var rest = String(stripped[byte=4:])
            var end = rest.byte_length()
            var paren = rest.find("(").or_else(-1)
            var bracket = rest.find("[").or_else(-1)
            if paren >= 0 and paren < end:
                end = paren
            if bracket >= 0 and bracket < end:
                end = bracket
            var name = String(rest[byte=0:end])
            var sig = line
            var j = i
            while not String(lines[j].rstrip()).endswith(":") and j + 1 < len(lines):
                j += 1
                sig += "\n" + String(lines[j])
            if _is_public(name):
                sigs.append(sig)
            i = j
        i += 1
    return sigs^


def test_no_environment_read() raises:
    var banned: List[String] = [
        "getenv",
        "setenv",
        "_env_",
        "_read_env",
    ]
    var files = materialize[_FILES]()
    for i in range(len(files)):
        var text = _read(files[i])
        for j in range(len(banned)):
            assert_equal(
                _count(text, banned[j]),
                0,
                files[i] + " names " + banned[j] + "; the package reads no environment",
            )


def test_no_raw_pointer_in_a_public_signature() raises:
    var files = materialize[_FILES]()
    var seen = 0
    for i in range(len(files)):
        var sigs = _public_signatures(_read(files[i]))
        seen += len(sigs)
        for j in range(len(sigs)):
            assert_equal(
                _raw_pointer_count(sigs[j]),
                0,
                files[i] + ": a public signature names a raw pointer:\n" + sigs[j],
            )
    # Not vacuous: the public surface was found (the serializer's methods,
    # the statistics and encoder entry points, the setters, ...).
    assert_true(seen >= 40, "found only " + String(seen) + " public signatures")


def test_no_address_from_an_integer() raises:
    var banned: List[String] = [
        "unsafe_from_" + "address",
        "Mut" + "AnyOrigin",
        "Immut" + "AnyOrigin",
        "Mut" + "ExternalOrigin",
    ]
    var files = materialize[_FILES]()
    for i in range(len(files)):
        var text = _read(files[i])
        for j in range(len(banned)):
            assert_equal(
                _count(text, banned[j]),
                0,
                files[i] + " names " + banned[j],
            )


def _import_root(line: String) -> String:
    """The top-level package a `from X...` / `import X...` line names, or ""
    for any other line (and for a relative import)."""
    var s = String(line.lstrip())
    var rest = String("")
    if s.startswith("from "):
        # `from X import ...`: a docstring line that starts with "from" names no module.
        if s.find(" import").or_else(-1) < 0:
            return ""
        rest = String(s[byte=5:])
    elif s.startswith("import "):
        rest = String(s[byte=7:])
    else:
        return ""
    var end = rest.byte_length()
    var stops: List[String] = [".", " ", ",", "("]
    for k in range(len(stops)):
        var at = rest.find(stops[k]).or_else(-1)
        if at >= 0 and at < end:
            end = at
    return String(rest[byte=0:end])


def test_imports_only_its_deps() raises:
    # The package imports only the deps its BUCK file lists. An import outside
    # them would not build, but adding the dep would make it build; this list
    # makes a new dep a change to the test too, and komira_obs and
    # komira_serde are refused outright.
    var allowed: List[String] = [
        "arrow",
        "atomic_alias",
        "byte_buffer",
        "containers",
        "column_kernels",
        "dynamic_filter",
        "parquet_api",
        "parquet_codec",
        "parquet_writer",
        "simd_ops",
        "zlib",
    ]
    var banned: List[String] = ["komira_obs", "komira_serde", "komira_" + "core"]
    var files = materialize[_FILES]()
    var seen = 0
    for i in range(len(files)):
        var text = _read(files[i])
        for j in range(len(banned)):
            assert_equal(
                _count(text, banned[j]),
                0,
                files[i] + " names " + banned[j],
            )
        var lines = text.split("\n")
        for k in range(len(lines)):
            var root = _import_root(String(lines[k]))
            # Every import but the standard library is a package, and must be a dep.
            if root == "" or root == "std":
                continue
            seen += 1
            var ok = False
            for j in range(len(allowed)):
                if root == allowed[j]:
                    ok = True
            assert_true(ok, files[i] + " imports " + root + ", not a dep")
    # Not vacuous: the statistics and encoders import arrow, the
    # serializer parquet_api, the helpers parquet_codec.
    assert_true(seen >= 15, "found only " + String(seen) + " package imports")


def test_the_scan_saw_the_package() raises:
    # Every staged source is one the scan reads: a new file joins _FILES.
    var files = materialize[_FILES]()
    var staged = List[String]()
    _staged("", staged)
    assert_equal(len(staged), len(files), "src/ holds a file the scan does not read")
    for i in range(len(staged)):
        var known = False
        for j in range(len(files)):
            if staged[i] == files[j]:
                known = True
        assert_true(known, "src/" + staged[i] + " is staged but not scanned")
    # Not vacuous: each file is the package's, whole.
    assert_equal(_count(_read("thrift_writer.mojo"), "\nstruct ThriftCompactWriter("), 1)
    assert_equal(_count(_read("page_size_limit.mojo"), "\ndef set_parquet_page_size_limit("), 1)
    assert_equal(_count(_read("dict_encoder_numeric.mojo"), "\ndef encode_numeric_dict_column["), 1)
    assert_true(_read("stats.mojo").byte_length() > 10000)
    assert_equal(_count(_read("column_page.mojo"), "\nstruct ColumnPage("), 1)
    assert_equal(_count(_read("writer_delta.mojo"), "\ndef encode_dbp_column_page["), 1)


def test_raw_pointer_count_reads_whole_names() raises:
    # An Optional[ArcPointer[...]] argument is a shared owner, not a raw
    # pointer; only Pointer and UnsafePointer as whole names count.
    assert_equal(_raw_pointer_count("var mmap: Optional[ArcPointer[MmapRegion]]"), 0)
    assert_equal(_raw_pointer_count("a: OwnedPointer[T], b: OpaquePointer, c: PointerLike"), 0)
    assert_equal(_raw_pointer_count("p: Pointer[UInt8, o]"), 1)
    assert_equal(_raw_pointer_count("(p: UnsafePointer[UInt8, o]) -> Pointer[Int, o]"), 2)
    assert_equal(_raw_pointer_count("Pointer"), 1)
    assert_equal(_raw_pointer_count(""), 0)


def main() raises:
    test_raw_pointer_count_reads_whole_names()
    test_no_environment_read()
    test_no_raw_pointer_in_a_public_signature()
    test_no_address_from_an_integer()
    test_imports_only_its_deps()
    test_the_scan_saw_the_package()
    print("OK")
