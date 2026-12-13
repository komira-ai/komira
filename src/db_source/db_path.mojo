# =============================================================================
# db_path — the check of a database file path.
# =============================================================================

from db_source.db_codes import DATABASE_LOCATION_REFUSED


def check_sqlite_path(path: String) raises:
    """Refuse a path that names no file, or that SQLite would read as a URI.

    Raises:
        DATABASE_LOCATION_REFUSED: `path` is empty, or starts with `file:`
            (SQLite reads that as a URI, with options komira does not read).
    """
    if path == String(""):
        raise Error(
            String(DATABASE_LOCATION_REFUSED)
            + String(": open sqlite:: the path is empty")
        )
    if path.startswith("file:"):
        raise Error(
            String(DATABASE_LOCATION_REFUSED)
            + String(": open sqlite:")
            + path
            + String(
                ": a path that starts with 'file:' is a SQLite URI, which"
                " komira does not read"
            )
        )
