# =============================================================================
# file_binding/url_path.mojo
#   The refusal of a URL given where a local file path is read.
# =============================================================================
#
# A string that starts with a scheme, `<letter>[letters, digits, + . -]*://`,
# is a URL. A door that reads a local file by path (a `read_*` call or a
# `FROM '<path>'` in the SQL text, and the library's `register_*`, schema and
# binding calls) refuses one with `STORAGE_URL_REFUSED` instead of reading it
# as a local path. The rule is the one the Python package's `komira.files`
# uses to tell a URL from a path (`_URL` in python/komira/_sources.py), so a
# local path that holds `://` after a slash (`data/a://b`) is still a path.
# This module imports nothing, so the SQL binder and `so` both use it
# without `so` depending on the SQL front end.
# =============================================================================

comptime STORAGE_URL_REFUSED = "STORAGE_URL_REFUSED"
"""Refusal (step `bind`): a URL where a local file path is read."""


def _is_letter(b: UInt8) -> Bool:
    return (b >= 65 and b <= 90) or (b >= 97 and b <= 122)


def _is_scheme_byte(b: UInt8) -> Bool:
    return _is_letter(b) or (b >= 48 and b <= 57) or b == 43 or b == 45 or b == 46


def url_scheme(path: String) -> String:
    """The lower-cased scheme of `path` when it starts with
    `<letter>[letters, digits, + . -]*://`; empty when it does not."""
    var bytes = path.as_bytes()
    var n = len(bytes)
    if n == 0 or not _is_letter(bytes[0]):
        return String()
    var i = 1
    while i < n and _is_scheme_byte(bytes[i]):
        i += 1
    if i + 2 >= n or bytes[i] != 58 or bytes[i + 1] != 47 or bytes[i + 2] != 47:
        return String()
    return String(path[byte=0:i]).lower()


def _is_store_scheme(scheme: String) -> Bool:
    """A scheme a files source of this library reads (`add_sql_binding`)."""
    return (
        scheme == "s3"
        or scheme == "s3a"
        or scheme == "gs"
        or scheme == "gcs"
        or scheme == "az"
        or scheme == "abfs"
        or scheme == "abfss"
    )


def refuse_url_path(path: String, format: String) raises:
    """Raise `STORAGE_URL_REFUSED` when `path` is a URL (`url_scheme`), and
    return otherwise. `format` names what the door reads (`Parquet`, `CSV`,
    `JSON`, `Avro`, `ORC`). The message names the URL and the spelling that reads
    it: a name bound with `add_sql_binding` to a files source of the URL for
    Parquet on a store this library reads; for any other format on such a
    store, that its objects are not read yet; for any other scheme, that no
    store reads it."""
    var scheme = url_scheme(path)
    if scheme.byte_length() == 0:
        return
    var head = (
        String(STORAGE_URL_REFUSED)
        + ": '"
        + path
        + "' is a URL, and a local file path is read here; "
    )
    if not _is_store_scheme(scheme):
        raise Error(
            head
            + "no store of this library reads '"
            + scheme
            + "://' locations"
        )
    if format != "Parquet":
        raise Error(
            head + format + " objects are not read from an object store yet"
        )
    raise Error(
        head
        + "bind the objects to a name with add_sql_binding and a files source"
        " of this URL (komira.files in Python), then query the name"
    )
