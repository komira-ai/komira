"""The reader of an ORC file: `read_orc`, in the shape of pandas' `read_orc`.

The binding comes from libkomira (`komira_orc_binding`, ABI 1.16), the binding
of the very source SQL's `read_orc('f.orc')` scans: the columns and their
types are read from the file's footer when the frame is made, and the rows
when it runs. `columns` keeps the named columns in the file's order, as pandas
does ("output always follows the ordering of the file and not the columns
list"), through the frame's projection.
"""

from __future__ import annotations

import os

from . import _ops
from ._db import _NO_DEFAULT
from ._errors import UnsupportedOperation
from ._frame import DataFrame, _encoder, _scan_frame, _session_of, _wire
from ._session import Session, _local_path


def read_orc(
    path: str | os.PathLike[str],
    columns: list[str] | tuple[str, ...] | None = None,
    dtype_backend: object = _NO_DEFAULT,
    filesystem: object = None,
    *,
    session: Session | None = None,
) -> DataFrame:
    """A frame of the local ORC file at `path`. Its columns and their types
    are read from the footer now, so a missing, empty or non-ORC file raises
    `KomiraError` (step "bind") here, and a glob, a Hive ACID file, a file of no column or of
    two columns alike and a file with a column komira does not read (a
    timestamp, decimal, binary or nested column) raise `UnsupportedOperation`,
    each with the engine's message naming the file; the rows are read when
    the frame runs. `columns` keeps only those columns, in the file's order and not the
    list's, as pandas' `read_orc` does; a name the file lacks raises
    `KeyError`. `dtype_backend` and `filesystem` other than their defaults
    raise `UnsupportedOperation` before the file is touched. Paths and
    `session` are as for `read_parquet`."""
    if dtype_backend is not _NO_DEFAULT:
        raise UnsupportedOperation(
            f"read_orc(dtype_backend={dtype_backend!r}) is not read: a frame's types are Arrow types until "
            "to_pandas(); leave dtype_backend out"
        )
    if filesystem is not None:
        raise UnsupportedOperation(
            f"read_orc(filesystem={filesystem!r}) reads through a filesystem object, which komira does not "
            "take: pass the path of a local file"
        )
    if columns is not None:
        if not isinstance(columns, (list, tuple)):
            raise TypeError(f"read_orc: columns must be a list of column names, not a {type(columns).__name__}")
        for name in columns:
            if not isinstance(name, str):
                raise TypeError(f"read_orc: a column name is a str, not a {type(name).__name__}")
        if not columns:
            raise ValueError(
                "read_orc(columns=[]) selects no column, and a komira frame has at least one: "
                "leave columns out to read every column"
            )
    session = _session_of(session)
    path = _local_path(path)
    binding = session._orc_binding(path)
    schema = _wire().pb.WireScanBinding.FromString(binding).schema
    frame = _scan_frame(session, path, "orc", schema, _encoder().binding_source(binding))
    if columns is None:
        return frame
    _ops.require_columns(columns, tuple(frame.columns))
    wanted = set(columns)
    return frame[[name for name in frame.columns if name in wanted]]
