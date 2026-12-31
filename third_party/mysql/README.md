# MySQL server: the pin

The MySQL server that
[`//src/db_source_mysql:db_source_mysql_integration`](../../src/db_source_mysql/BUCK)
runs in its scratch directory, to read komira's MySQL scan kinds against a
real server and hold them to DuckDB's answers. Test data only: nothing ships
it, no library or binary depends on it, and the pull request's check builds
none of it ([tools/build/ci/rules.bzl](../../tools/build/ci/rules.bzl)
`EXCLUDED`).

| target | what |
|---|---|
| `:<name>.conda` | each conda-forge package of [`BUCK`](BUCK) `_PACKAGES`, pinned by sha256 and size (`pinned_file`) |
| `:server_bin` | `bin/mysqld` of `mysql-server`, one tree |
| `:server_share` | the English error messages (`share/mysql/english/errmsg.sys`) and the character set files (`share/mysql/charsets/`) of `mysql-common`, one tree; `:server_share[share]` is the folder |
| `:<name>_lib` | the `lib/` files of each package (`[lib]` is the folder): every library `mysqld` needs beyond glibc, each a regular file (a SONAME link is written as the bytes it names); the test links every one into the `lib/` of its tree. `libgcc_s` and `libstdc++` are the [platform table](../../tools/build/platforms/table.bzl)'s pins, taken from [`//third_party/duckdb:native_libs`](../duckdb/README.md) |

## The pin

| | |
|---|---|
| version | MySQL 9.7.4, conda-forge's build `h6922b5c_4` for linux-64 |
| source | `https://conda.anaconda.org/conda-forge/linux-64/<package>.conda` |
| sha256 | each file's, as downloaded and as anaconda.org lists it |
| licence | GPLv2 with the Universal FOSS Exception (the server); the libraries' own (ICU, Abseil, protobuf, zlib, lz4, zstd, OpenSSL), each conda-forge's package of it |

conda-forge splits the server in two: `mysql-server` holds the programs and
`mysql-common` the files under `share/mysql/`. The build names directories of
its build machine as its defaults, so the test runs `mysqld` with
`--no-defaults` and gives it every directory it reads: `--basedir` (its own
tree), `--datadir`, `--lc-messages-dir` and `--character-sets-dir` (the
pinned share files), and a `--plugin-dir` that does not exist (the test loads
no plugin). `mysqld` finds its libraries in `../lib` relative to itself
(`RPATH $ORIGIN/../lib`) after resolving links, so the test copies it into
a tree of its own with a `lib/` of links to every library
([integration/my_server.mojo](../../src/db_source_mysql/integration/my_server.mojo)).
The other files of `share/mysql/` (the other languages' messages, and the
message sources the build compiles in) are not read; the system tables are
built from SQL compiled into the program.

The libraries are what `readelf -d` lists as NEEDED by `mysqld` and the
libraries themselves, beyond glibc's: the ICU 79 libraries (`icu`),
`libssl.so.3` and `libcrypto.so.3` (`openssl`), `libprotobuf-lite` and its
`libutf8_validity` (`libprotobuf`), the Abseil libraries `libprotobuf-lite`
loads (`libabseil`), `libz.so.1`, `liblz4.so.1` and `libzstd.so.1`.
`libprotobuf` is the build `mysql-server` depends on (`>=7.35.1,<7.35.2`), and
`libabseil` the one that `libprotobuf` build depends on (`20260817.0`).

Linux x86_64 only (`komira-limit:mysql-oracle-linux-x86-64`): the arm64
bring-up pins the same packages' linux-aarch64 and osx-arm64 builds.

## Bumping it

1. In [`BUCK`](BUCK), each row of `_PACKAGES`: the new package's file name,
   and the sha256 and size of the `.conda` file as downloaded (check the
   digest against `https://api.anaconda.org/package/conda-forge/<name>/files`).
   `mysql-server` and `mysql-common` move together: one build of the server is
   split across the two; `libprotobuf` and `libabseil` follow the versions the
   new build depends on.
2. Run `readelf -d` over the new `bin/mysqld` and every library of the
   `:<name>_lib` trees, and keep `_LIBS` to exactly the NEEDED libraries
   beyond glibc; compare the new `mysql-common`'s `share/mysql/charsets/` with
   `:server_share`'s list.
3. Run `./buck2 test komira//src/db_source_mysql:db_source_mysql_integration`
   on the farm: a new server can change what it describes or sends.
