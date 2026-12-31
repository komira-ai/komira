# The package reads no environment, imports no first-party package and holds
# no raw pointer: it is plain values over the standard library. Every source
# the library compiles (src/parquet_api/ of the package) is staged as
# this test's data (BUCK, `test_data`), at lib/<path>; the test
# reads each one and fails if any names a way to read the environment, the FFI
# a read would go through, a first-party import or an unsafe pointer, and
# checks that the files it read are every staged one (a staged subdirectory is
# a name it does not read, so it fails too).
from std.os import listdir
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
    with open(String("lib/") + name, "r") as f:
        return f.read()


comptime _FILES: List[String] = [
    "__init__.mojo",
    "hll_footer.mojo",
    "metadata.mojo",
    "types.mojo",
]


def test_no_environment_read() raises:
    var banned: List[String] = [
        "getenv",
        "_read_env",
        "std.os",
        "external_call",
        "libc",
        "from komira",
        "import komira",
        "unsafe_from_address",
    ]
    var files = materialize[_FILES]()
    for i in range(len(files)):
        var text = _read(files[i])
        for j in range(len(banned)):
            assert_equal(
                _count(text, banned[j]),
                0,
                files[i] + " names " + banned[j] + "; the package is plain values",
            )
        assert_equal(
            _raw_pointer_count(text),
            0,
            files[i] + " names a raw pointer; the package is plain values",
        )


def test_the_scan_saw_the_package() raises:
    # Every staged source is one the scan reads: a new file joins _FILES.
    var files = materialize[_FILES]()
    var staged = listdir(String("lib"))
    assert_equal(len(staged), len(files), "lib/ holds a file the scan does not read")
    for i in range(len(staged)):
        var known = False
        for j in range(len(files)):
            if staged[i] == files[j]:
                known = True
        assert_true(known, "lib/" + staged[i] + " is staged but not scanned")
    # Not vacuous: each file is the package's, whole.
    assert_equal(_count(_read("types.mojo"), "\nstruct CompressionCodec("), 1)
    assert_equal(_count(_read("metadata.mojo"), "\nstruct FileMetaData("), 1)
    assert_true(_read("metadata.mojo").byte_length() > 10000)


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
    test_the_scan_saw_the_package()
    print("OK")
