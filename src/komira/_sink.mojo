"""The argument checks of LazyFrame's write terminals, `sink_parquet`,
`sink_csv` and `sink_ndjson`, with polars' parameter names and defaults, as
komira's Python frames check them (python/komira/pl/_sink.py).

Each check returns what the library is given, the path and the codec,
or raises before the library is called: a value komira writes otherwise is
refused by name (ARGUMENT_INVALID at stage SETUP), with the text
`<verb>(<name>=<value>) is not supported: <what komira writes>`. A string
value is shown between double quotes, with `\\`, `"`, a newline, a carriage
return and a tab escaped.
"""

from komira_error import ARGUMENT_INVALID, KomiraError, Stage
from plan_proto.plan_vocabulary import WriteCompression

from .files import _scheme_length, files


def shown(value: String) -> String:
    """`value` as a refusal shows it: between double quotes, escaped."""
    var escaped = value.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\r", "\\r").replace("\t", "\\t")
    return '"' + escaped + '"'


def unsupported(verb: String, name: String, value: String, what: String) -> KomiraError:
    """The refusal of `verb`'s argument `name` at `value` (as it is shown),
    which komira does not write: `what` says what komira writes instead."""
    return KomiraError(
        Stage.SETUP,
        verb + "(" + name + "=" + value + ") is not supported: " + what,
        code=String(ARGUMENT_INVALID),
    )


def path_of(path: String) raises KomiraError -> String:
    """The path a CSV or JSON scan reads or a sink writes, as the library is
    given it: a URL (`<scheme>://...`) as written, for the library to refuse
    by name (STORAGE_URL_REFUSED), and a local path made absolute now as
    `files` makes it. An empty path and one holding a NUL byte are refused
    (ARGUMENT_INVALID)."""
    if path.find("\0").or_else(-1) < 0 and _scheme_length(path) > 0:
        return path.copy()
    return files(path).location()


def write_options(verb: String, compression_level: Optional[Int], mkdir: Bool, lazy: Bool) raises KomiraError:
    """The keywords every sink takes. `maintain_order` takes either value and
    is not checked here."""
    if compression_level:
        raise unsupported(
            verb, "compression_level", String(compression_level.value()), "komira writes each codec at its default level"
        )
    if mkdir:
        raise unsupported(verb, "mkdir", "True", "komira writes into a directory that exists")
    if lazy:
        raise unsupported(verb, "lazy", "True", "komira writes the file at the call and returns None")


def csv_options(
    include_header: Bool,
    separator: String,
    line_terminator: String,
    quote_char: String,
    null_value: Optional[String],
    include_bom: Bool,
) raises KomiraError:
    """The CSV keywords of `sink_csv`: each is taken at the value komira's CSV
    writer writes, which is polars' default (`null_value` also as "")."""
    if not include_header:
        raise unsupported("sink_csv", "include_header", "False", "komira always writes the header line")
    if separator != ",":
        raise unsupported("sink_csv", "separator", shown(separator), "komira writes ',' between cells")
    if line_terminator != "\n":
        raise unsupported("sink_csv", "line_terminator", shown(line_terminator), "komira ends each line with '\\n'")
    if quote_char != '"':
        raise unsupported("sink_csv", "quote_char", shown(quote_char), "komira quotes a cell with '\"'")
    if null_value and null_value.value() != "":
        raise unsupported("sink_csv", "null_value", shown(null_value.value()), "komira writes NULL as an empty cell")
    if include_bom:
        raise unsupported("sink_csv", "include_bom", "True", "komira writes no byte order mark")


def text_codec(verb: String, compression: String) raises KomiraError -> Int:
    """The codec (a WriteCompression) of a CSV or NDJSON file for polars'
    `compression`: "uncompressed", "gzip" or "zstd". The file's extension is
    not read."""
    if compression == "uncompressed":
        return WriteCompression.WCOMP_UNCOMPRESSED
    if compression == "gzip":
        return WriteCompression.WCOMP_GZIP
    if compression == "zstd":
        return WriteCompression.WCOMP_ZSTD
    raise unsupported(verb, "compression", shown(compression), "komira writes 'uncompressed', 'gzip' or 'zstd'")


def parquet_codec(compression: String) raises KomiraError -> Int:
    """The codec (a WriteCompression) of a Parquet file for polars'
    `compression`: "zstd", "snappy", "gzip", "lz4" or "uncompressed"."""
    if compression == "zstd":
        return WriteCompression.WCOMP_ZSTD
    if compression == "snappy":
        return WriteCompression.WCOMP_SNAPPY
    if compression == "gzip":
        return WriteCompression.WCOMP_GZIP
    if compression == "lz4":
        return WriteCompression.WCOMP_LZ4
    if compression == "uncompressed":
        return WriteCompression.WCOMP_UNCOMPRESSED
    raise unsupported(
        "sink_parquet", "compression", shown(compression), "komira writes 'zstd', 'snappy', 'gzip', 'lz4' or 'uncompressed'"
    )
