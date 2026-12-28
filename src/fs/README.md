# fs

The file-system layer under komira's sources and sinks, as traits plus the
local implementation:

- `FileSystem` (one implementation per storage backend) and `FileFormat`
  (one per file format); a source is generic over the pair. `ByteRange` and
  `FooterRegion` are the values they exchange; `ReadableHandle` and
  `WritableHandle` are the byte-stream handles over a file or a buffer.
- `LocalFs[S]`, the local-disk `FileSystem`: listing (recursive and one
  level), `is_dir` and `file_size` probes, positional reads served from a
  memory map, footer reads, and positional and appending writes through
  `write(2)`, all synchronous. `S` is the async_rt waker-sink type the
  `FileSystem` trait is generic over.
- `write_file_atomic(path, data)` (`atomic_write`): replace a local file
  with `data`, all or nothing. The bytes go to a temporary file in the same
  directory (`.<name>.<random>.tmp`), which is synced and renamed over
  `path`, then the directory is synced. A failure before the rename removes
  the temporary file and leaves `path` as it was; it raises `STORAGE_NOT_FOUND` when the
  directory does not exist (it is never created) and `STORAGE_IO` naming the
  step and the errno otherwise.
- Path discovery: the glob engine (`*`, `?`, `[a-z]`, POSIX classes, `**`
  across directories, and `{a,b}` brace alternation), splitting a pattern
  into the static prefix a listing can use and the residual matched
  client-side, eager and pruned Hive-partition discovery, a fixed file list
  with constant partition columns (`ExplicitFileDiscovery`), and the partition
  value codec (`key=value` directory segments, percent-escaped, with
  `__HIVE_DEFAULT_PARTITION__` for null).

- `ScanFsOpener` (`scan_fs`): what an engine is handed to read a scan on a
  store other than the local disk. It opens one file system of its `FS` type
  per bucket a plan's scan names, or refuses the store with
  `SCAN_FS_UNSERVED` (`scan_fs_unserved`). `FileSystem.key_prefix()` names
  the namespace a cache shared by several file systems keys a path under:
  empty for the local file system, the bucket's URL prefix for an object
  store.

The object-store file systems live in their own packages (for example
`objectstore_s3`). This package does not read any file format itself.

## Examples

Globs, as discovery uses them:

```mojo module
from std.testing import assert_equal, assert_true, assert_false
from fs.glob import brace_expand, glob_match_path, has_glob, split_static_prefix


def main() raises:
    assert_true(has_glob("data/*.parquet"))
    assert_false(has_glob("data/year=2026/part-0.parquet"))  # `=` is not a glob character

    var split = split_static_prefix("data/year=*/part-*.parquet")
    assert_equal(split[0], "data/")                  # what a listing can ask for
    assert_equal(split[1], "year=*/part-*.parquet")  # matched against each result

    assert_true(glob_match_path("data/**/*.parquet", "data/a/b/part-0.parquet"))
    assert_true(glob_match_path("part-[0-9].csv", "part-7.csv"))
    assert_false(glob_match_path("*.parquet", "part-0.csv"))

    var alts = brace_expand("{logs,metrics}/{a,b}.json")
    assert_equal(len(alts), 4)
    assert_equal(alts[0], "logs/a.json")
    assert_equal(alts[3], "metrics/b.json")
```

Hive partition directories: split a path into keys and raw values, and decode
or encode a value:

```mojo module
from std.testing import assert_equal
from arrow.arrow_types import ArrowType
from fs.partition_codec import encode_partition_value, parse_key_value_segments
from fs.partition_codec import parse_partition_value


def main() raises:
    var keys = List[String]()
    var values = List[String]()
    parse_key_value_segments("/warehouse/sales/region=eu%20west/day=2026-11-04/part-0.parquet", keys, values)
    assert_equal(len(keys), 2)
    assert_equal(keys[0], "region")
    assert_equal(values[0], "eu%20west")  # raw, as on disk
    assert_equal(parse_partition_value(values[0], ArrowType.STRING), "eu west")
    assert_equal(keys[1], "day")

    assert_equal(encode_partition_value("a/b c", ArrowType.STRING), "a%2Fb%20c")
    assert_equal(encode_partition_value("", ArrowType.STRING), "__HIVE_DEFAULT_PARTITION__")  # null
    assert_equal(parse_partition_value("__HIVE_DEFAULT_PARTITION__", ArrowType.STRING), "")
```

A fixed file list with constant partition columns, as a scan over several
Parquet files uses it (values are decoded text, one row per file, one entry per
column):

```mojo module
from std.testing import assert_equal
from arrow.arrow_types import ArrowType
from arrow.schema import Field
from fs.explicit_file_discovery import ExplicitFileDiscovery


def main() raises:
    var files = List[String]()
    files.append("/data/region=eu/part-0.parquet")
    files.append("/data/region=us/part-0.parquet")
    var cols = List[Field]()
    cols.append(Field("region", ArrowType.STRING, False))
    var rows = List[List[String]]()
    var eu = List[String]()
    eu.append("eu")
    var us = List[String]()
    us.append("us")
    rows.append(eu^)
    rows.append(us^)
    var disc = ExplicitFileDiscovery.from_files(files, cols, rows)
    assert_equal(disc.num_paths(), 2)
    assert_equal(disc.partition_col_name_at(0), "region")
    assert_equal(disc.partition_values_at(1).values[0], "us")
```

The local file system, in a temporary directory the example creates: write a
file, probe it, read a range back, list the directory, then delete:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from std.tempfile import mkdtemp
from async_rt.ops.waker_sink import NoopSink
from fs.file_system import WriteMode
from fs.local_fs import LocalFs


def main() raises:
    var fs = LocalFs[NoopSink].new()
    var root = mkdtemp(prefix="komira_fs_readme_")
    var path = root + "/hello.txt"

    var wf = fs.open_write(path, WriteMode.create_truncate())
    assert_equal(fs.write_at(wf, "hello, komira".as_bytes()), Int64(13))
    fs.close_write(wf^)

    assert_true(fs.is_dir(root))
    assert_false(fs.is_dir(path))
    assert_equal(fs.file_size(path), 13)

    var file = fs.open(path)
    var buf = fs.read_at(file, Int64(7), Int64(6))  # bytes [7, 13)
    assert_equal(buf.len(), 6)
    var view = buf.view_range_ro(0, 6)
    var got = view.into_span()
    var want = "komira".as_bytes()
    for i in range(6):
        assert_equal(got[i], want[i])

    var listed = fs.list(root)
    assert_equal(len(listed), 1)
    assert_true(listed[0].endswith("hello.txt"))

    fs.delete(path)
    fs.delete(root)  # remove(3) takes an empty directory too
    var message = String()
    try:
        _ = fs.is_dir(root)
    except e:
        message = String(e)
    assert_true("path not found" in message)
```

The local file system's cache keys are its paths, and the refusal of a store
no file system of the run reads names that store:

```mojo module
from std.testing import assert_equal
from async_rt.ops.waker_sink import NoopSink
from fs.local_fs import LocalFs
from fs.scan_fs import scan_fs_unserved


def main() raises:
    assert_equal(LocalFs[NoopSink].new().key_prefix(), "")
    assert_equal(
        String(scan_fs_unserved("s3://lake")),
        "SCAN_FS_UNSERVED: no file system of this run reads s3://lake",
    )
```

Replace a file all or nothing:

```mojo module
from std.testing import assert_equal, assert_true
from std.os import listdir
from std.tempfile import mkdtemp
from fs.atomic_write import STORAGE_NOT_FOUND, write_file_atomic


def main() raises:
    var dir = mkdtemp(prefix="komira_fs_atomic_readme_")
    write_file_atomic(dir + "/out.bin", "first".as_bytes())
    write_file_atomic(dir + "/out.bin", "second".as_bytes())
    with open(dir + "/out.bin", "r") as f:
        assert_equal(f.read(), "second")
    assert_equal(len(listdir(dir)), 1)  # no temporary file is left

    var message = String()
    try:
        write_file_atomic(dir + "/missing/out.bin", "x".as_bytes())
    except e:
        message = String(e)
    assert_true(message.startswith(STORAGE_NOT_FOUND))
```
