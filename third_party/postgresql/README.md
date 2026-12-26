# PostgreSQL server: the pin

The PostgreSQL server that
[`//src/db_source_postgres:db_source_postgres_integration`](../../src/db_source_postgres/BUCK)
runs in its scratch directory, to read komira's Postgres scan kinds against a
real server and hold them to DuckDB's answers. Test data only: nothing ships
it, no library or binary depends on it, and the pull request's check builds
none of it ([tools/build/ci/rules.bzl](../../tools/build/ci/rules.bzl)
`EXCLUDED`).

| target | what |
|---|---|
| `:<name>.conda` | each conda-forge package of [`BUCK`](BUCK) `_PACKAGES`, pinned by sha256 and size (`pinned_file`) |
| `:server_bin` | `bin/initdb` and `bin/postgres` of `postgresql`, one tree |
| `:server_share` | every file of `share/` of `libpq` (the catalog's `postgres.bki` and SQL files, the time zone abbreviations, the text search data, `plpgsql`'s extension files), one tree; `:server_share[share]` is the folder |
| `:<name>_lib` | the `lib/` files of each package (`[lib]` is the folder): every library the two programs and the two modules `initdb` loads need beyond glibc, and the modules (`plpgsql.so`, `dict_snowball.so`), each a regular file (a SONAME link is written as the bytes it names); the test links every one into the `lib/` of its tree. `libgcc_s` and `libstdc++` are the [platform table](../../tools/build/platforms/table.bzl)'s pins, taken from [`//third_party/duckdb:native_libs`](../duckdb/README.md) |

## The pin

| | |
|---|---|
| version | PostgreSQL 17.12, conda-forge's build `h1cdf8dc_2` for linux-64 |
| source | `https://conda.anaconda.org/conda-forge/linux-64/<package>.conda` |
| sha256 | each file's, as downloaded and as anaconda.org lists it |
| licence | PostgreSQL (the server and libpq); the libraries' own (ICU, MIT Kerberos, keyutils, libxml2, libiconv, zlib, lz4, zstd, OpenSSL, OpenLDAP, Cyrus SASL), each conda-forge's package of it |

conda-forge splits the server in two: `postgresql` holds the programs and
`libpq` the rest of `make install`, in one flat `lib/` and one `share/`. The
server finds `share/` and its modules relative to its own program after
resolving links, so the test copies `bin/initdb` and `bin/postgres` into a tree
of its own, with a `lib/` of links to every library and `share/` a link
([integration/pg_server.mojo](../../src/db_source_postgres/integration/pg_server.mojo)).
The install-prefix placeholders in the files are not rewritten: the server
reads none of those paths but the zoneinfo directory, which the build names
absolutely (`--with-system-tzdata`) and which no worker has, so the test runs
the server in the POSIX zone `UTC0`, which needs none.

The libraries are what `readelf -d` lists as NEEDED by the two programs, the
two modules and the libraries themselves, beyond glibc's: `libpq.so.5`
(`libpq`), the ICU 79 libraries (`icu`), `libxml2.so.16` (`libxml2-16`) and
`libiconv.so.2`, the Kerberos libraries (`krb5`) and `libkeyutils.so.1`,
`libldap.so.2` and `liblber.so.2` (`openldap`) and `libsasl2.so.3`
(`cyrus-sasl`), `libssl.so.3` and `libcrypto.so.3`, `libz.so.1`,
`liblz4.so.1` and `libzstd.so.1`.

Linux x86_64 only (`komira-limit:postgresql-oracle-linux-x86-64`): the arm64
bring-up pins the same packages' linux-aarch64 and osx-arm64 builds.

## Bumping it

1. In [`BUCK`](BUCK), each row of `_PACKAGES`: the new package's file name,
   and the sha256 and size of the `.conda` file as downloaded (check the
   digest against `https://api.anaconda.org/package/conda-forge/<name>/files`).
   `postgresql` and `libpq` move together: one build of the server is split
   across the two.
2. Run `readelf -d` over the new `bin/initdb`, `bin/postgres`, `plpgsql.so`,
   `dict_snowball.so` and every library of the `:<name>_lib` trees, and keep
   `_LIBS` to exactly the NEEDED libraries beyond glibc; compare the
   new `libpq`'s `share/` with `:server_share`'s list.
3. Run `./buck2 test komira//src/db_source_postgres:db_source_postgres_integration`
   on the farm: a new server can change what it describes or sends.
