"""The object stores of the Mojo task examples (`komira_objectstore_e2e.
task_store`): an S3 and an Azure Blob service on 127.0.0.1, port 0, each
serving the files of a directory, read by the `komira` package's frames.

Each test starts the store on a scratch root, and only then writes the
table's Parquet files under `<root>/sales/2026/` and `<root>/reports/2026/`
(the bytes of the local files of `lake`), as an example does: the store reads
the files at each request.

What it holds:
- one object and a glob of two, read from S3 with `aws_keys`, give the rows
  in id order and the aggregate of the same frame over the local files;
- one blob and a glob of two, read from Azure Blob with `azure_key`, give the
  same;
- a request made before the files exist is the store's refusal (an empty
  bucket), and the same request after a file is written reads it, so a file
  written after the store started is served;
- a key the directory lacks is S3's NoSuchKey and Blob's BlobNotFound, naming
  the object; a wrong S3 secret and a wrong Shared Key are refused, naming
  neither;
- the endpoint line is the S3 endpoint, a space and the Azure endpoint, each
  `http://127.0.0.1:<port>`, on two ports;
- the arguments `--root <absolute directory>` give the root, and any other
  arguments are refused with status 2.
"""

from std.pathlib import Path
from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira import LazyFrame, aws_keys, azure_key, files, scan_parquet
from komira_azure_blob_e2e import AZURITE_ACCOUNT, AZURITE_KEY_B64
from komira_error import KomiraError
from runtime_paths import test_tmpdir

from komira_objectstore_e2e.lake import CUT, ROWS, Lake, assert_same_answers, object_bytes
from komira_objectstore_e2e.task_store import (
    AZURE_CONTAINER,
    S3_BUCKET,
    S3_KEY_ID,
    S3_REGION,
    S3_SECRET,
    TaskStore,
    root_of_args,
    task_store_main,
)

# Valid base64 of other bytes than the Azurite key.
comptime _WRONG_KEY = "b3RoZXIta29taXJhLWZha2UtYXp1cmUta2V5LWJ5dGVz"
comptime _WRONG_SECRET = "not-the-secret-0123456789abcdef"


def _root(name: String) raises -> String:
    var root = test_tmpdir() + "/" + name
    makedirs(root, exist_ok=True)
    return root^


def _copy(source: String, target: String) raises:
    Path(target).write_bytes(Span(object_bytes(source)))


def _publish(root: String, container: String, lake: Lake) raises:
    """The table's files as `2026/readings.parquet` and
    `2026/parts/part-{0,1}.parquet` of `container` under `root`."""
    makedirs(root + "/" + container + "/2026/parts", exist_ok=True)
    _copy(lake.readings, root + "/" + container + "/2026/readings.parquet")
    _copy(lake.parts[0], root + "/" + container + "/2026/parts/part-0.parquet")
    _copy(lake.parts[1], root + "/" + container + "/2026/parts/part-1.parquet")


def _s3(store: TaskStore, key: String, secret: String = String(S3_SECRET)) raises KomiraError -> LazyFrame:
    var credential = aws_keys("store-reader", key_id=String(S3_KEY_ID), secret=secret)
    return scan_parquet(
        files(
            "s3://" + S3_BUCKET + "/" + key,
            credential=credential^,
            endpoint=store.s3_endpoint(),
            region=String(S3_REGION),
            url_style="path",
        )
    )


def _azure(store: TaskStore, key: String, account_key: String = String(AZURITE_KEY_B64)) raises KomiraError -> LazyFrame:
    var credential = azure_key("store-reader", account=String(AZURITE_ACCOUNT), key=account_key)
    return scan_parquet(
        files("az://" + AZURE_CONTAINER + "/" + key, credential=credential^, endpoint=store.azure_endpoint())
    )


def _refusal(frame: LazyFrame) -> String:
    try:
        _ = frame.collect()
    except e:
        return String(e)
    return String("the frame was not refused")


def test_s3_one_object_and_a_glob_read_the_rows_of_the_local_files() raises:
    var lake = Lake.write("task_store_s3_local")
    var root = _root("task_store_s3")
    var store = TaskStore.start(root)
    _publish(root, S3_BUCKET, lake)
    assert_same_answers(_s3(store, "2026/readings.parquet"), scan_parquet(lake.readings), ROWS)
    assert_same_answers(_s3(store, "2026/parts/*.parquet"), scan_parquet(lake.parts_glob), ROWS)
    assert_same_answers(_s3(store, "2026/parts/part-1.parquet"), scan_parquet(lake.parts[1]), ROWS - CUT)
    var answered = store^.stop()
    assert_true(answered[0] > 0)
    assert_equal(answered[1], 0)


def test_azure_one_blob_and_a_glob_read_the_rows_of_the_local_files() raises:
    var lake = Lake.write("task_store_az_local")
    var root = _root("task_store_az")
    var store = TaskStore.start(root)
    _publish(root, AZURE_CONTAINER, lake)
    assert_same_answers(_azure(store, "2026/readings.parquet"), scan_parquet(lake.readings), ROWS)
    assert_same_answers(_azure(store, "2026/parts/*.parquet"), scan_parquet(lake.parts_glob), ROWS)
    assert_same_answers(_azure(store, "2026/parts/part-1.parquet"), scan_parquet(lake.parts[1]), ROWS - CUT)
    var answered = store^.stop()
    assert_equal(answered[0], 0)
    assert_true(answered[1] > 0)


def test_a_file_written_after_a_refused_request_is_served_by_the_next() raises:
    var lake = Lake.write("task_store_late_local")
    var root = _root("task_store_late")
    var store = TaskStore.start(root)
    assert_equal(
        _refusal(_s3(store, "2026/readings.parquet")),
        "StoreError[NOT_FOUND] GetObject s3://sales/2026/readings.parquet status=404"
        " s3_code=NoSuchKey s3_message=The specified key does not exist.",
    )
    assert_equal(
        _refusal(_azure(store, "2026/readings.parquet")),
        "StoreError[NOT_FOUND] HEAD az://reports/2026/readings.parquet status=404",
    )
    _publish(root, S3_BUCKET, lake)
    _publish(root, AZURE_CONTAINER, lake)
    assert_same_answers(_s3(store, "2026/readings.parquet"), scan_parquet(lake.readings), ROWS)
    assert_same_answers(_azure(store, "2026/readings.parquet"), scan_parquet(lake.readings), ROWS)
    _ = store^.stop()


def test_a_key_the_directory_lacks_is_not_found_naming_it() raises:
    var lake = Lake.write("task_store_missing_local")
    var root = _root("task_store_missing")
    var store = TaskStore.start(root)
    _publish(root, S3_BUCKET, lake)
    _publish(root, AZURE_CONTAINER, lake)
    assert_equal(
        _refusal(_s3(store, "2026/nosuch.parquet")),
        "StoreError[NOT_FOUND] GetObject s3://sales/2026/nosuch.parquet status=404"
        " s3_code=NoSuchKey s3_message=The specified key does not exist.",
    )
    assert_equal(
        _refusal(_azure(store, "2026/nosuch.parquet")),
        "StoreError[NOT_FOUND] HEAD az://reports/2026/nosuch.parquet status=404",
    )
    _ = store^.stop()


def test_a_wrong_secret_or_shared_key_is_refused_naming_neither() raises:
    var lake = Lake.write("task_store_wrong_local")
    var root = _root("task_store_wrong")
    var store = TaskStore.start(root)
    _publish(root, S3_BUCKET, lake)
    _publish(root, AZURE_CONTAINER, lake)
    var s3_refusal = _refusal(_s3(store, "2026/readings.parquet", String(_WRONG_SECRET)))
    assert_equal(
        s3_refusal,
        "StoreError[PERMISSION_DENIED] GetObject s3://sales/2026/readings.parquet status=403"
        " s3_code=SignatureDoesNotMatch"
        " s3_message=The request signature does not match the one calculated from the request.",
    )
    assert_false(_WRONG_SECRET in s3_refusal)
    assert_false(String(S3_SECRET) in s3_refusal)
    var azure_refusal = _refusal(_azure(store, "2026/readings.parquet", String(_WRONG_KEY)))
    assert_equal(
        azure_refusal, "StoreError[PERMISSION_DENIED] HEAD az://reports/2026/readings.parquet status=403"
    )
    assert_false(_WRONG_KEY in azure_refusal)
    assert_false(String(AZURITE_KEY_B64) in azure_refusal)
    # The refusals were the credentials', not the store's: the right ones read.
    assert_same_answers(_s3(store, "2026/readings.parquet"), scan_parquet(lake.readings), ROWS)
    assert_same_answers(_azure(store, "2026/readings.parquet"), scan_parquet(lake.readings), ROWS)
    _ = store^.stop()


def _port_of(endpoint: String) raises -> Int:
    """The port of `http://127.0.0.1:<port>`: digits only, above 0."""
    var head = String("http://127.0.0.1:")
    assert_true(endpoint.startswith(head))
    var digits = String(endpoint[byte = head.byte_length() :])
    assert_true(digits.byte_length() > 0)
    for c in digits.codepoints():
        assert_true(c.is_ascii_digit())
    var port = Int(digits)
    assert_true(port > 0 and port < 65536)
    return port


def test_the_endpoint_line_is_both_endpoints_on_two_ports() raises:
    var store = TaskStore.start(_root("task_store_line"))
    var line = store.endpoint_line()
    assert_equal(line, store.s3_endpoint() + " " + store.azure_endpoint())
    var words = line.split(" ")
    assert_equal(len(words), 2)
    assert_true(_port_of(String(words[0])) != _port_of(String(words[1])))
    _ = store^.stop()


def test_only_root_and_an_absolute_directory_are_accepted() raises:
    assert_equal(root_of_args(["--root", "/srv/files"]).value(), "/srv/files")
    assert_false(Bool(root_of_args(List[String]())))
    assert_false(Bool(root_of_args(["--root"])))
    assert_false(Bool(root_of_args(["--root", "relative/dir"])))
    assert_false(Bool(root_of_args(["--dir", "/srv/files"])))
    assert_false(Bool(root_of_args(["--root", "/srv/files", "--extra"])))
    assert_equal(task_store_main(["--root", "relative/dir"]), 2)
    assert_equal(task_store_main(List[String]()), 2)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
