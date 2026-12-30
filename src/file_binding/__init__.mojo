# =============================================================================
# file_binding: what binding a local file needs, with no SQL front end behind
# it.
# =============================================================================
#
# - `read_options`: `FileReadOptions`, the options a file is read with, and
#   the `HIVE_PARTITIONING_*` and `JSON_FORMAT_*` modes.
# - `matched_files`: the files a CSV or JSON name or pattern reads, and the one
#   schema several of them share.
# - `file_sources`: the schemas and lazy sources of CSV, JSON and ORC files.
# - `url_path`: the refusal of a URL where a local file path is read.
# - `parquet_footer_reader`: `ParquetFooterReader`, the footer reads a
#   binding asks of its caller, and `path_has_glob`.
#
# SQL's binder (`sql`) and the library's source calls (`so`) both bind files
# through it. Import the modules by name (`from file_binding.url_path import
# refuse_url_path`). This file exports nothing.
# =============================================================================
