"""The argument checks of komira.pl's write terminals, `sink_csv`,
`sink_parquet` and `sink_ndjson` (komira/pl/_frame.py), with polars' own
parameter names and defaults, and `PartitionBy`, the path polars'
`sink_parquet` takes to write a partitioned dataset.

Each check returns what the engine is given, the destination and the codec, or
raises before the library is called: a value komira writes otherwise is
refused by name with `UnsupportedOperation` (komira/_write.py, `unsupported`),
a value of the wrong type with `TypeError`. A keyword polars has and these do
not take is Python's own `TypeError`.
"""

from __future__ import annotations

import os

from komira import _write
from komira._errors import UnsupportedOperation

__all__ = [
    "PartitionBy",
    "csv_options",
    "destination",
    "parquet_codec",
    "partitioned",
    "text_codec",
    "write_options",
]

_TEXT_NAMES = ("uncompressed", "gzip", "zstd")
_PARQUET_NAMES = ("zstd", "snappy", "gzip", "lz4", "uncompressed")

_KEYS_OUT = (
    "komira keeps the partition columns out of the files, as SQL COPY ... PARTITION_BY writes them: "
    "pass include_key=False"
)


class PartitionBy:
    """Where `sink_parquet` writes a partitioned dataset, with polars'
    `pl.PartitionBy` parameters: `sink_parquet(PartitionBy(base_path,
    key=..., include_key=False))` writes `base_path` as a Hive-partitioned
    directory, the tree SQL `COPY ... (PARTITION_BY (...))` writes: one
    `column=value` level per name of `key`, in order, and one
    `data_0.parquet` in each directory, which holds the other columns.

    `key` is a column name or a list of them; an expression or a mapping is
    a `TypeError`. `include_key` must be False, since the files leave the
    partition columns out. komira does not split files by size or name them
    by a callable, so `file_path_provider`, `max_rows_per_file` and
    `approximate_bytes_per_file` other than their defaults are refused by
    name with `UnsupportedOperation`. polars' own `ValueError`s are kept: a
    `PartitionBy` with no key and no limit, and `include_key` without a key.
    The columns of `key` are checked against the frame when it is written."""

    def __init__(
        self,
        base_path: str | os.PathLike[str],
        *,
        file_path_provider: object = None,
        key: str | list[str] | tuple[str, ...] | None = None,
        include_key: bool | None = None,
        max_rows_per_file: int | None = None,
        approximate_bytes_per_file: int | str | None = "auto",
    ) -> None:
        if key is None and max_rows_per_file is None and approximate_bytes_per_file == "auto":
            raise ValueError(
                "at least one of ('key', 'max_rows_per_file', 'approximate_bytes_per_file') "
                "must be specified for PartitionBy"
            )
        if key is None and include_key is not None:
            raise ValueError("cannot use 'include_key' without specifying 'key'")
        if file_path_provider is not None:
            raise _write.unsupported(
                "PartitionBy", "file_path_provider", file_path_provider, "komira names each file data_0.parquet"
            )
        if max_rows_per_file is not None:
            raise _write.unsupported(
                "PartitionBy", "max_rows_per_file", max_rows_per_file, "komira writes one file per partition"
            )
        if approximate_bytes_per_file != "auto":
            raise _write.unsupported(
                "PartitionBy",
                "approximate_bytes_per_file",
                approximate_bytes_per_file,
                "komira writes one file per partition",
            )
        if include_key is not False:
            raise _write.unsupported("PartitionBy", "include_key", include_key, _KEYS_OUT)
        self._base_path = base_path
        self._key = key


def partitioned(path: object, columns: tuple[str, ...]) -> tuple[object, tuple[str, ...]]:
    """`sink_parquet`'s `path` and its partition columns over a frame of
    `columns`: a `PartitionBy`'s base path and key, checked as the
    pandas-shaped `to_parquet(partition_cols=...)` checks its own
    (komira/_write.py, `partition_columns`), or `path` itself and none."""
    if not isinstance(path, PartitionBy):
        return path, ()
    return path._base_path, _write.partition_columns("PartitionBy", "key", path._key, columns)


def destination(verb: str, path: object) -> str:
    """The path a `verb` writes to: a `str` or `os.PathLike[str]`, made
    absolute now (komira/_write.py, `destination`). A file object, which
    polars writes into, is refused; any other value is a `TypeError`."""
    if path is None:
        raise TypeError("path must be a str or os.PathLike[str], not NoneType")
    if isinstance(path, PartitionBy):
        raise UnsupportedOperation(
            f"{verb}() of a PartitionBy is not supported: komira writes a partitioned dataset with sink_parquet"
        )
    if not isinstance(path, (str, os.PathLike)) and hasattr(path, "write"):
        raise UnsupportedOperation(
            f"{verb}() of a {type(path).__name__} is not supported: komira writes to a file path, "
            "not into a file object"
        )
    return _write.destination(path, verb)


def _flag(verb: str, name: str, value: object) -> bool:
    if not isinstance(value, bool):
        raise TypeError(f"{verb} {name} must be a bool, not {type(value).__name__}")
    return value


def write_options(verb: str, compression_level: object, maintain_order: object, mkdir: object, lazy: object) -> None:
    """The keywords every sink takes. `maintain_order` is honoured either way:
    an ordered frame is written in its order, and False only allows another."""
    if compression_level is not None:
        raise _write.unsupported(
            verb, "compression_level", compression_level, "komira writes each codec at its default level"
        )
    _flag(verb, "maintain_order", maintain_order)
    if _flag(verb, "mkdir", mkdir):
        raise _write.unsupported(verb, "mkdir", True, "komira writes into a directory that exists")
    if _flag(verb, "lazy", lazy):
        raise _write.unsupported(verb, "lazy", True, "komira writes the file at the call and returns None")


def csv_options(
    include_header: object,
    separator: object,
    line_terminator: object,
    quote_char: object,
    null_value: object,
    include_bom: object,
) -> None:
    """The CSV keywords of `sink_csv`: each is taken at the value komira's CSV
    writer writes, which is polars' default (`null_value` also as "")."""
    if not _flag("sink_csv", "include_header", include_header):
        raise _write.unsupported("sink_csv", "include_header", False, _write.ALWAYS_HEADER)
    if separator != ",":
        raise _write.unsupported("sink_csv", "separator", separator, _write.COMMA)
    if line_terminator != "\n":
        raise _write.unsupported("sink_csv", "line_terminator", line_terminator, "komira ends each line with '\\n'")
    if quote_char != '"':
        raise _write.unsupported("sink_csv", "quote_char", quote_char, "komira quotes a cell with '\"'")
    if null_value is not None and null_value != "":
        raise _write.unsupported("sink_csv", "null_value", null_value, "komira writes NULL as an empty cell")
    if _flag("sink_csv", "include_bom", include_bom):
        raise _write.unsupported("sink_csv", "include_bom", True, "komira writes no byte order mark")


def text_codec(verb: str, compression: object) -> str:
    """The codec of a CSV or NDJSON file for polars' `compression`:
    "uncompressed", "gzip" or "zstd". The file's extension is not read."""
    if not isinstance(compression, str):
        raise TypeError(f"{verb} compression must be a str, not {type(compression).__name__}")
    if compression not in _TEXT_NAMES:
        raise _write.unsupported(
            verb, "compression", compression, "komira writes 'uncompressed', 'gzip' or 'zstd'"
        )
    return compression


def parquet_codec(compression: object) -> str:
    """The codec of a Parquet file for polars' `compression`: "zstd",
    "snappy", "gzip", "lz4" or "uncompressed"."""
    if not isinstance(compression, str):
        raise TypeError(f"sink_parquet compression must be a str, not {type(compression).__name__}")
    if compression not in _PARQUET_NAMES:
        raise _write.unsupported(
            "sink_parquet",
            "compression",
            compression,
            "komira writes 'zstd', 'snappy', 'gzip', 'lz4' or 'uncompressed'",
        )
    return compression
