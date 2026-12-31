"""The C libraries the one-definition gate (`:one_definition`, BUCK) links whole.

A Mojo executable links its C libraries as static archives, one after the
other (tools/build/mojo/defs.bzl, `_link_tail`). The linker pulls an
archive member in only for a symbol that is still undefined, so a second
definition of a global symbol is reported only if its object is pulled in
for some other symbol; otherwise the first definition wins silently, and two
libraries that no executable links together are never compared. The gate
links every library below with `--whole-archive`, every object of every
archive, so a symbol defined twice fails its link with `duplicate symbol`.

`SRC_C_LIBRARIES` is every `cxx_library` of the komira cell under `src/`
declared through the BUCK-file global `cxx_library`
(tools/build/lint/includes.bzl), which refuses to declare one under `src/`
that this list does not name. That refusal does not see a library declared
any other way: a .bzl macro calling `native.cxx_library`, or a BUCK file that
loads `cxx_library` itself (from the prelude), which takes precedence over
the global. Such a library stays out of the gate. A name here that no BUCK
file declares fails the gate's build as an unknown target.

`THIRD_PARTY_C_LIBRARIES` are the vendored C libraries a package under `src/`
links, so a first-party definition of one of their symbols is caught too.

`THIRD_PARTY_PINS` is the pinned source archive of each of them: the one
place its version, URL and sha256 are written. Its BUCK file downloads the
archive from it (`third_party_archive`), and the SBOM of a program that links
the library names it from it (tools/build/mojo/sbom.bzl).

This module loads nothing, so includes.bzl can load it.
"""

SRC_C_LIBRARIES = [
    "//src/async_rt:komira_async_posix",
    "//src/async_api:komira_concurrency_pool_depth",
    "//src/crypto:komira_crypto_sha256_hw",
    "//src/fs:komira_fs_posix",
    "//src/fuse:komira_fuse_dev",
    "//src/hostkeeper_hook:komira_hostkeeper_hook_posix",
    "//src/http_core:komira_http_core_peer_chain",
    "//src/komira:komira_mojo_run",
    "//src/libc:komira_libc_posix",
    "//src/log:komira_log_holder",
    "//src/macos_sys:komira_macos_sys_posix",
    "//src/metrics:komira_metrics_ea_flag",
    "//src/objectstore:komira_objectstore_posix",
    "//src/scan_source:komira_scan_source_inmem_id",
    "//src/sql_shell:komira_sql_input",
    "//src/supervisor:komira_supervisor_proc",
    "//src/tests/helpers/komira_test_arrow_c_consumer:komira_test_arrow_c_consumer_c",
    "//src/tests/helpers/komira_test_rss:komira_test_rss_c",
    "//src/tests/helpers/komira_udf_spike_abi:komira_udf_spike_c",
    "//src/tests/helpers/komira_udf_spike_abi:komira_udf_echo",
    "//src/tests/helpers/komira_udf_spike_abi:komira_udf_echo_broken",
    "//src/tests/helpers/komira_udf_spike_abi:komira_udf_echo_native",
    "//src/tests/helpers/komira_udf_spike_native:komira_udf_native_rt",
    "//src/tests/helpers/komira_udf_spike_native:komira_udf_native_variants",
    "//src/tests/helpers/komira_udf_spike_native:komira_udf_spike_native_c",
    "//src/tests/helpers/komira_udf_spike_node_worker:komira_udf_node_worker_channel_probe",
    "//src/tests/helpers/komira_udf_spike_node_worker:komira_udf_node_worker_proxy",
    "//src/tests/helpers/komira_udf_spike_node_worker:komira_udf_spike_node_worker_engine",
]

THIRD_PARTY_C_LIBRARIES = [
    "//third_party/aws-lc:crypto",
    "//third_party/brotli:brotlidec",
    "//third_party/bzip2:bzip2",
    "//third_party/lz4:lz4",
    "//third_party/s2n-tls:s2n",
    "//third_party/sha1collisiondetection:sha1dc",
    "//third_party/snappy:snappy",
    "//third_party/sqlite:sqlite3",
    "//third_party/xz:lzma",
    "//third_party/zlib:zlib",
    "//third_party/zstd:zstd",
]

def one_definition_listed(name):
    """Fails unless the cxx_library `name` of the package being loaded is in
    SRC_C_LIBRARIES, when that package is in the komira cell under `src/`."""
    if get_cell_name() != "komira" or not (package_name() + "/").startswith("src/"):
        return
    label = "//{}:{}".format(package_name(), name)
    if label not in SRC_C_LIBRARIES:
        fail("cxx_library {}: not in SRC_C_LIBRARIES (tools/build/one_definition/libraries.bzl), the C libraries the one-definition gate links whole-archive; add it there".format(label))

# The owner of each vendored C library of THIRD_PARTY_C_LIBRARIES, by the
# third_party package that declares it: the mojo_library that ships its
# archives (docs/design/native_packaging.md, "What each library ships"), and
# the prefix its prefixed build gives every symbol it defines ("" when it is
# not prefixed). `owner` None: no library ships it, so no library outside
# src/tests/ may link it. A `cxx_library` under src/ needs no row: the
# library of its own package (`//src/<name>:<name>`) owns it.
#
# The Mojo-closure check of mojo_library (tools/build/mojo/native_reach.bzl)
# reads this: a library that links one of these archives, or calls one of
# their prefixed names, has the owner in its Mojo deps closure. An archive of
# a third_party package with no row here is refused, so a new vendored
# library is given its owner before anything links it. The symbol check of
# each prefixed library (`prefixed_archive_check` in its BUCK file) reads its
# `prefix` here, so the prefix refused is the one every symbol is proved to
# carry.
THIRD_PARTY_OWNERS = {
    "third_party/aws-lc": struct(owner = "//src/awslc:awslc", prefix = "komira_awslc_"),
    "third_party/brotli": struct(owner = "//src/parquet_codec:parquet_codec", prefix = "komira_brotli_"),
    "third_party/bzip2": struct(owner = "//src/compression:compression", prefix = "komira_bz2_"),
    "third_party/lz4": struct(owner = "//src/lz4:lz4", prefix = "komira_lz4_"),
    "third_party/s2n-tls": struct(owner = "//src/http_core:http_core", prefix = "komira_s2n_"),
    "third_party/sha1collisiondetection": struct(owner = None, prefix = ""),
    "third_party/snappy": struct(owner = "//src/compression:compression", prefix = "komira_snappy_"),
    "third_party/sqlite": struct(owner = "//src/db_sqlite:db_sqlite", prefix = "komira_sqlite3_"),
    "third_party/xz": struct(owner = "//src/compression:compression", prefix = "komira_lzma_"),
    "third_party/zlib": struct(owner = "//src/zlib:zlib", prefix = "komira_zlib_"),
    "third_party/zstd": struct(owner = "//src/compression:compression", prefix = "komira_zstd_"),
}

# The pinned source archive of each vendored C library of THIRD_PARTY_C_LIBRARIES, by the third_party
# package that declares it, the key of THIRD_PARTY_OWNERS. `name` and `version` are the library's in a
# program's SBOM (tools/build/mojo/sbom.bzl), `archive` the name of the `pinned_file` that downloads it
# (`third_party_archive`), `url`, `sha256` and `size` the download. `built_in`: the other packages that
# build the library from this same archive (src/awslc builds aws-lc for linux and macOS), so an archive one
# of them makes is this library in an SBOM too.
THIRD_PARTY_PINS = {
    "third_party/aws-lc": struct(
        name = "aws-lc",
        version = "1.39.0",
        archive = "aws-lc-1.39.0.tar.gz",
        url = "https://github.com/aws/aws-lc/archive/refs/tags/v1.39.0.tar.gz",
        sha256 = "37f5a379081b97adba3e1316017e09484d6c4ed6dc336d57fae6f0b7b27472fc",
        size = 114622205,
        built_in = ["src/awslc"],
    ),
    "third_party/brotli": struct(
        name = "brotli",
        version = "1.1.0",
        archive = "brotli-1.1.0.tar.gz",
        url = "https://github.com/google/brotli/archive/refs/tags/v1.1.0.tar.gz",
        sha256 = "e720a6ca29428b803f4ad165371771f5398faba397edf6778837a18599ea13ff",
        size = 511969,
        built_in = [],
    ),
    "third_party/bzip2": struct(
        name = "bzip2",
        version = "1.0.8",
        archive = "bzip2-1.0.8.tar.gz",
        url = "https://sourceware.org/pub/bzip2/bzip2-1.0.8.tar.gz",
        sha256 = "ab5a03176ee106d3f0fa90e381da478ddae405918153cca248e682cd0c4a2269",
        size = 810029,
        built_in = [],
    ),
    "third_party/lz4": struct(
        name = "lz4",
        version = "1.10.0",
        archive = "lz4-1.10.0.tar.gz",
        url = "https://github.com/lz4/lz4/archive/refs/tags/v1.10.0.tar.gz",
        sha256 = "537512904744b35e232912055ccf8ec66d768639ff3abe5788d90d792ec5f48b",
        size = 387114,
        built_in = [],
    ),
    "third_party/s2n-tls": struct(
        name = "s2n-tls",
        version = "1.5.6",
        archive = "s2n-tls-1.5.6.tar.gz",
        url = "https://github.com/aws/s2n-tls/archive/refs/tags/v1.5.6.tar.gz",
        sha256 = "85602d0ad672cb233052504624dec23b47fc6d324bb82bd6eaff13b8f652dec3",
        size = 4926787,
        built_in = [],
    ),
    "third_party/sha1collisiondetection": struct(
        name = "sha1collisiondetection",
        version = "stable-v1.0.3",
        archive = "sha1collisiondetection-stable-v1.0.3.tar.gz",
        url = "https://github.com/cr-marcstevens/sha1collisiondetection/archive/refs/tags/stable-v1.0.3.tar.gz",
        sha256 = "77a1c2b2a4fbe4f78de288fa4831ca63938c3cb84a73a92c79f436238bd9ac07",
        size = 780306,
        built_in = [],
    ),
    "third_party/snappy": struct(
        name = "snappy",
        version = "1.3.1",
        archive = "snappy-1.3.1.tar.gz",
        url = "https://github.com/google/snappy/archive/refs/tags/1.3.1.tar.gz",
        sha256 = "893f708a0bf4b5529d555ffcee390e940e932fcf90261f682604475a76cd0247",
        size = 1116583,
        built_in = [],
    ),
    "third_party/sqlite": struct(
        name = "sqlite",
        version = "3.53.4",
        archive = "sqlite-autoconf-3530400.tar.gz",
        url = "https://www.sqlite.org/2026/sqlite-autoconf-3530400.tar.gz",
        sha256 = "0e9483900e92cd5de8fd48d16bf9200145a61f7fd5be542a5ac81d8a9516eb9c",
        size = 3283177,
        built_in = [],
    ),
    "third_party/xz": struct(
        name = "xz",
        version = "5.8.5",
        archive = "xz-5.8.5.tar.gz",
        url = "https://github.com/tukaani-project/xz/releases/download/v5.8.5/xz-5.8.5.tar.gz",
        sha256 = "7393bd41ebac79c9817547f27b599a55db5574978f5902453f5a9e6665fec789",
        size = 3086994,
        built_in = [],
    ),
    "third_party/zlib": struct(
        name = "zlib",
        version = "1.3.1",
        archive = "zlib-1.3.1.tar.gz",
        url = "https://github.com/madler/zlib/releases/download/v1.3.1/zlib-1.3.1.tar.gz",
        sha256 = "9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23",
        size = 1512791,
        built_in = [],
    ),
    "third_party/zstd": struct(
        name = "zstd",
        version = "1.5.7",
        archive = "zstd-1.5.7.tar.gz",
        url = "https://github.com/facebook/zstd/releases/download/v1.5.7/zstd-1.5.7.tar.gz",
        sha256 = "eb33e51f49a15e023950cd7825ca74a4a2b43db8354825ac24fc1b7ee09e6fa3",
        size = 2434947,
        built_in = [],
    ),
}

def third_party_archive(package):
    """kwargs for the `pinned_file` that downloads the source archive of the vendored library declared in
    `package` (a key of THIRD_PARTY_PINS)."""
    pin = THIRD_PARTY_PINS[package]
    return {"name": pin.archive, "sha256": pin.sha256, "size_bytes": pin.size, "url": pin.url}

def third_party_upstream(package, strip, files):
    """The `upstream` of a buildrules `native_library` built from the archive of `package` (a key of
    THIRD_PARTY_PINS): its URL, sha256 and size, with the directory `strip` and the `files` taken."""
    pin = THIRD_PARTY_PINS[package]
    return {"url": pin.url, "sha256": pin.sha256, "size": pin.size, "strip": strip, "files": files}
