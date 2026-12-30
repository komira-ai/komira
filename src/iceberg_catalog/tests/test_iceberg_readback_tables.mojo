# =============================================================================
# test_iceberg_readback_tables.mojo — run_iceberg_write_runner: the tables the
#   iceberg_write_runner program writes, and each error it ends with.
# =============================================================================
#
#   * test_the_run_writes_exactly_the_files_of_the_three_tables: the whole list
#     of files under `<dir>/db` (metadata JSON, data files, manifests and
#     manifest lists, by table, uuid number and snapshot id), and each one the
#     bytes of the store's object of that key.
#   * test_each_table_reads_back_the_rows_of_its_last_state: from the files of
#     `<dir>/db` alone, each table's metadata, schema, snapshots and rows:
#     both appends, only the overwrite, and none.
#   * test_the_directory_is_the_argument_after_the_first_out_dir: other
#     arguments are passed over, wherever they stand, and the first
#     `--out-dir` is the one used.
#   * test_a_second_run_into_the_directory_writes_the_same_files: a directory
#     that exists is no error, and every byte is the same but the Avro files'
#     random sync markers.
#   * test_a_missing_out_dir_is_an_error: no arguments, another flag, and
#     `--out-dir` with nothing after it, by the exact message.
#   * test_a_create_that_is_not_applied_names_the_table: a conflict, a refusal
#     and an unknown outcome of the create's commit, by the exact messages, and
#     nothing is written under `<dir>/db`.
#   * test_a_refused_staged_create_is_the_catalogs_error: a catalog without the
#     namespace; the client's own error, unchanged.
#   * test_a_refused_write_names_its_table: a data file the store cannot write,
#     for the first write of `appended` and for the overwrite of
#     `overwritten`; nothing is written under `<dir>/db`.
#   * test_an_object_at_the_root_of_the_store_is_published: a key with no
#     directory part is a file of the output directory itself.
# =============================================================================

from std.os import listdir, makedirs
from std.os.path import exists, isdir
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from byte_buffer.byte_view import ByteView
from iceberg import read_manifest_entries, read_manifest_list
from objectstore.local_fs_conditional_store import LocalFsConditionalStore
from objectstore.path import Path
from parquet.file_decode import decode_parquet_file_from_bytes
from runtime_paths import test_tmpdir

from iceberg_catalog.iceberg_readback_tables import (
    _publish,
    _write_readback_tables,
    run_iceberg_write_runner,
)
from iceberg_catalog.iceberg_rest_test_catalog import (
    CommitFault,
    InMemoryIcebergRestCatalog,
)
from iceberg_catalog.iceberg_table_metadata import (
    TableMetadata,
    parse_table_metadata_text,
)


comptime _RT = BlockingRuntime[NoopSink]
comptime _P: String = "00000000-0000-7000-8000-0000000000"


# -----------------------------------------------------------------------------
# running, and reading files.
# -----------------------------------------------------------------------------


def _args(*items: String) -> List[String]:
    var list = List[String]()
    for item in items:
        list.append(String(item))
    return list^


def _dir(name: String) raises -> String:
    """`name` in the directory private to this run of the test; not created."""
    return test_tmpdir() + "/" + name


def _run_into(name: String) raises -> String:
    """Run the program into a directory of its own, and return it."""
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var root = _dir(name)
    run_iceberg_write_runner[_RT](reactor, _args("--out-dir", root))
    return root^


def _run_error(args: List[String]) -> String:
    try:
        var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        run_iceberg_write_runner[_RT](reactor, args)
    except e:
        return String(e)
    return String("NO ERROR")


def _catalog() -> InMemoryIcebergRestCatalog:
    """The catalog the program makes."""
    var cat = InMemoryIcebergRestCatalog(String(""), String("s3://wh"))
    cat.create_namespace(String("db"))
    return cat^


def _tables_error(root: String, var catalog: InMemoryIcebergRestCatalog) -> String:
    try:
        var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        _write_readback_tables[_RT](reactor, root, catalog^)
    except e:
        return String(e)
    return String("NO ERROR")


def _bytes(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def _stable_bytes(path: String) raises -> List[UInt8]:
    """The bytes of a file, an Avro file's sync marker zeroed wherever it
    stands: 16 random bytes per file, after the header and after each block,
    so the last 16 bytes of the file are one."""
    var b = _bytes(path)
    if not path.endswith(".avro"):
        return b^
    var marker = List[UInt8]()
    for k in range(len(b) - 16, len(b)):
        marker.append(b[k])
    for i in range(len(b) - 15):
        var found = True
        for k in range(16):
            if b[i + k] != marker[k]:
                found = False
                break
        if found:
            for k in range(16):
                b[i + k] = 0
    return b^


def _text(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _add_files(root: String, rel: String, mut files: List[String]) raises:
    for name in listdir(root + "/" + rel):
        var path = rel + "/" + String(name)
        if isdir(root + "/" + path):
            _add_files(root, path, files)
        else:
            files.append(path^)


def _sorted(var rows: List[String]) -> List[String]:
    for i in range(1, len(rows)):
        var j = i
        while j > 0 and rows[j - 1] > rows[j]:
            var tmp = String(rows[j - 1])
            rows[j - 1] = String(rows[j])
            rows[j] = tmp^
            j -= 1
    return rows^


def _files_under_db(root: String) raises -> List[String]:
    """Every file under `<root>/db`, relative to `<root>`, sorted."""
    var files = List[String]()
    _add_files(root, String("db"), files)
    return _sorted(files^)


def _assert_strings(actual: List[String], expected: List[String]) raises:
    for i in range(min(len(actual), len(expected))):
        assert_equal(actual[i], expected[i])
    assert_equal(len(actual), len(expected))


def _written_files() -> List[String]:
    """The files the header of iceberg_readback_tables.mojo derives from its
    ids: write k has the uuid number 2k - 1 and the snapshot id 100 + k."""
    return _sorted(
        _args(
            "db/appended/metadata/v3.metadata.json",
            "db/appended/data/" + _P + "01-0.parquet",
            "db/appended/metadata/" + _P + "01-m0.avro",
            "db/appended/metadata/snap-101-0-" + _P + "01.avro",
            "db/appended/data/" + _P + "03-0.parquet",
            "db/appended/metadata/" + _P + "03-m0.avro",
            "db/appended/metadata/snap-102-0-" + _P + "03.avro",
            "db/overwritten/metadata/v3.metadata.json",
            "db/overwritten/data/" + _P + "05-0.parquet",
            "db/overwritten/metadata/" + _P + "05-m0.avro",
            "db/overwritten/metadata/snap-103-0-" + _P + "05.avro",
            "db/overwritten/data/" + _P + "07-0.parquet",
            "db/overwritten/metadata/" + _P + "07-m0.avro",
            "db/overwritten/metadata/snap-104-0-" + _P + "07.avro",
            "db/emptied/metadata/v3.metadata.json",
            "db/emptied/data/" + _P + "09-0.parquet",
            "db/emptied/metadata/" + _P + "09-m0.avro",
            "db/emptied/metadata/snap-105-0-" + _P + "09.avro",
            "db/emptied/metadata/snap-106-0-" + _P + "11.avro",
        )
    )


# -----------------------------------------------------------------------------
# reading a table back from the directory.
# -----------------------------------------------------------------------------


def _metadata(root: String, table: String) raises -> TableMetadata:
    return parse_table_metadata_text(
        _text(root + "/db/" + table + "/metadata/v3.metadata.json")
    )


def _uri_bytes(root: String, uri: String) raises -> List[UInt8]:
    """The file of a `s3://wh/<key>` URI, at `<root>/<key>`."""
    assert_true(uri.startswith("s3://wh/"), uri)
    return _bytes(root + "/" + String(uri[byte=8 : uri.byte_length()]))


def _add_rows(file: List[UInt8], mut rows: List[String]) raises:
    # SAFETY: the view spans exactly `file`'s bytes, with `file`'s own origin,
    # and `file` is borrowed for the whole of this function.
    var back = decode_parquet_file_from_bytes(
        ByteView(Span(file).unsafe_ptr(), len(file))
    )
    var id = back.column_as_primitive[DType.int64](0)
    var name = back.column_as_string(1)
    var amount = back.column_as_primitive[DType.float64](2)
    var flag = back.column_as_boolean(3)
    var day = back.column_as_primitive[DType.int32](4)
    var qty = back.column_as_primitive[DType.int32](5)
    for r in range(back.num_rows()):
        var row = String(Int(id.get(r)))
        row += "|" + (String("null") if name.is_null(r) else name.get(r))
        row += "|" + (String("null") if amount.is_null(r) else String(amount.get(r)))
        row += "|" + (String("null") if flag.is_null(r) else String(flag.get(r)))
        row += "|" + (String("null") if day.is_null(r) else String(Int(day.get(r))))
        row += "|" + (String("null") if qty.is_null(r) else String(Int(qty.get(r))))
        rows.append(row^)


def _rows(root: String, md: TableMetadata) raises -> List[String]:
    """The rows of the `main` snapshot, through its manifest list, each
    manifest and each data file under `<root>`."""
    var s = md.snapshot_index(md.main_snapshot_id.value())
    var rows = List[String]()
    var listed = read_manifest_list(_uri_bytes(root, md.snapshots[s].manifest_list))
    for m in range(len(listed)):
        var entries = read_manifest_entries(
            _uri_bytes(root, listed[m].manifest_path)
        )
        for e in range(len(entries)):
            _add_rows(_uri_bytes(root, entries[e].file_path), rows)
    return rows^


def _assert_table(
    root: String,
    table: String,
    first_snapshot: Int64,
    second_operation: String,
    expected_rows: List[String],
) raises:
    var md = _metadata(root, table)
    assert_equal(md.format_version, 2)
    assert_equal(md.location, "s3://wh/db/" + table)
    ref fields = md.schemas[md.schema_index(md.current_schema_id)].fields
    var columns = List[String]()
    for i in range(len(fields)):
        columns.append(
            String(fields[i].id)
            + " "
            + fields[i].name
            + " "
            + fields[i].type_name
            + (String(" required") if fields[i].required else String(""))
        )
    _assert_strings(
        columns,
        _args(
            "10 id long required",
            "11 name string",
            "12 amount double",
            "13 flag boolean",
            "14 day date",
            "15 qty int",
        ),
    )
    assert_equal(len(md.snapshots), 2)
    assert_equal(md.snapshots[0].snapshot_id, first_snapshot)
    assert_equal(md.snapshots[0].summary("operation").value(), "append")
    assert_equal(md.snapshots[1].snapshot_id, first_snapshot + 1)
    assert_equal(md.snapshots[1].summary("operation").value(), second_operation)
    assert_equal(md.main_snapshot_id.value(), first_snapshot + 1)
    _assert_strings(_sorted(_rows(root, md)), _sorted(expected_rows.copy()))


# -----------------------------------------------------------------------------
# the tables.
# -----------------------------------------------------------------------------


def test_the_run_writes_exactly_the_files_of_the_three_tables() raises:
    var root = _run_into("files")
    var files = _files_under_db(root)
    _assert_strings(files, _written_files())
    var store = LocalFsConditionalStore(root + "/store")
    var listed = store.list_with_delimiter(Path.parse(String("")))
    assert_equal(len(listed.objects), len(files))
    for i in range(len(files)):
        assert_true(
            _bytes(root + "/" + files[i]) == store.get(Path.parse(files[i])),
            files[i],
        )


def test_each_table_reads_back_the_rows_of_its_last_state() raises:
    var root = _run_into("rows")
    _assert_table(
        root,
        "appended",
        101,
        "append",
        _args(
            "1|n1|1.5|False|20801|2",
            "2|null|null|null|null|null",
            "3|n3|3.5|False|20803|6",
            "10|n10|10.5|True|20810|20",
            "11|n11|11.5|False|20811|22",
        ),
    )
    _assert_table(
        root,
        "overwritten",
        103,
        "overwrite",
        _args(
            "100|null|null|null|null|null",
            "101|n101|101.5|False|20901|202",
        ),
    )
    _assert_table(root, "emptied", 105, "overwrite", List[String]())
    # The rows the overwrite emptied are in the first file still.
    var before = List[String]()
    _add_rows(_bytes(root + "/db/emptied/data/" + _P + "09-0.parquet"), before)
    _assert_strings(before, _args("1|n1|1.5|False|20801|2", "2|n2|2.5|True|20802|4"))


def test_the_directory_is_the_argument_after_the_first_out_dir() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var first = _dir("first_flag")
    var second = _dir("second_flag")
    run_iceberg_write_runner[_RT](
        reactor,
        _args("other", "--out-dir", first, "--out-dir", second, "--more")
    )
    _assert_strings(_files_under_db(first), _written_files())
    assert_false(exists(second))


def test_a_second_run_into_the_directory_writes_the_same_files() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var root = _run_into("twice")
    var files = _files_under_db(root)
    var before = List[List[UInt8]]()
    for i in range(len(files)):
        before.append(_stable_bytes(root + "/" + files[i]))
    run_iceberg_write_runner[_RT](reactor, _args("--out-dir", root))
    _assert_strings(_files_under_db(root), files)
    for i in range(len(files)):
        assert_true(_stable_bytes(root + "/" + files[i]) == before[i], files[i])


# -----------------------------------------------------------------------------
# the errors.
# -----------------------------------------------------------------------------


def test_a_missing_out_dir_is_an_error() raises:
    var want = String("iceberg_write_runner: missing --out-dir <value>")
    assert_equal(_run_error(List[String]()), want)
    assert_equal(_run_error(_args("--root", _dir("unused"))), want)
    assert_equal(_run_error(_args("--out-dir")), want)
    assert_equal(_run_error(_args("other", "--out-dir")), want)


def _create_error(name: String, status: Int) raises -> String:
    """What the run ends with when the catalog answers the first create's
    commit with `status` (0 drops the connection) and applies nothing."""
    var root = _dir(name)
    var catalog = _catalog()
    catalog.fault_next_commit(CommitFault(status, apply_first=False))
    var message = _tables_error(root, catalog^)
    assert_false(exists(root + "/db"))
    return message^


def test_a_create_that_is_not_applied_names_the_table() raises:
    var head = String(
        "iceberg_write_runner: creating db.appended was not applied: "
    )
    assert_equal(
        _create_error("conflict", 409),
        head
        + "commitTable 'db.appended': HTTP 409: CommitFailedException:"
        " scripted conflict",
    )
    assert_equal(
        _create_error("refused", 400),
        head
        + "ICEBERG_CATALOG_REJECTED: commitTable 'db.appended': HTTP 400:"
        " ServiceFailureException: scripted failure",
    )
    assert_equal(
        _create_error("dropped", 0),
        head
        + "ICEBERG_CATALOG_UNAVAILABLE: commitTable 'db.appended': transport"
        " error: InMemoryIcebergRestCatalog: connection dropped",
    )


def test_a_refused_staged_create_is_the_catalogs_error() raises:
    var root = _dir("no_namespace")
    assert_equal(
        _tables_error(
            root, InMemoryIcebergRestCatalog(String(""), String("s3://wh"))
        ),
        "ICEBERG_NAMESPACE_NOT_FOUND: createTable 'db.appended': HTTP 404:"
        " NoSuchNamespaceException: Namespace does not exist: db",
    )
    assert_false(exists(root + "/db"))


def _assert_blocked_write(name: String, table: String, uuid_number: String) raises:
    """A directory stands where the store would keep the data file of the
    write with `uuid_number`: the run ends with that write's error."""
    var root = _dir(name)
    var file = (
        root
        + "/store/db%2F"
        + table
        + "%2Fdata%2F"
        + _P
        + uuid_number
        + "-0.parquet"
    )
    makedirs(file, exist_ok=True)
    var message = _run_error(_args("--out-dir", root))
    # Between the two parts is the random suffix of the store's temporary file.
    assert_true(
        message.startswith(
            "iceberg_write_runner: a write to db."
            + table
            + " failed: LocalFsConditionalStore: atomic rename failed ('"
            + file
            + ".tmp."
        ),
        message,
    )
    assert_true(message.endswith("' -> '" + file + "', rc=-1)"), message)
    assert_false(exists(root + "/db"))


def test_a_refused_write_names_its_table() raises:
    _assert_blocked_write("first_write", "appended", "01")
    _assert_blocked_write("an_overwrite", "overwritten", "07")


def test_an_object_at_the_root_of_the_store_is_published() raises:
    var root = _dir("root_object")
    makedirs(root)
    var store = LocalFsConditionalStore(root + "/store")
    _ = store.put(
        Path.parse(String("top.txt")), List[UInt8](String("top").as_bytes())
    )
    _ = store.put(
        Path.parse(String("a/b/deep.txt")), List[UInt8](String("deep").as_bytes())
    )
    _publish(store, root)
    assert_equal(_text(root + "/top.txt"), "top")
    assert_equal(_text(root + "/a/b/deep.txt"), "deep")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
