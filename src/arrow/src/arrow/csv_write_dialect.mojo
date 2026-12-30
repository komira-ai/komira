# =============================================================================
# arrow/csv_write_dialect.mojo -- the CSV options of `COPY ... TO`
# =============================================================================
#
# `CsvWriteDialect` is what `COPY ... TO '<file>.csv' (...)` says about the
# bytes of the file: the delimiter, the quote and escape characters, the text
# of a NULL, whether a header line is written, and the DATEFORMAT and
# TIMESTAMPFORMAT a date or timestamp cell is written with. The defaults are
# DuckDB's: `,`, `"`, `"`, the empty string, a header, no formats.
# `make_csv_write_dialect` builds one from the option values a COPY spells and
# refuses the ones DuckDB refuses, with DuckDB's reason, in DuckDB's order:
#
#   1. DELIMITER longer than 4 bytes (after `\t` is read as a tab, as DuckDB
#      reads it), then QUOTE or ESCAPE longer than 1 byte.
#   2. QUOTE in DELIMITER, then ESCAPE in DELIMITER.
#   3. A non-empty NULL holding DELIMITER, QUOTE or ESCAPE (or held by it), in
#      that order.
#
# Each is `CSV_DIALECT_INVALID`. Two delimiters DuckDB accepts and writes
# unreadably are `CSV_DIALECT_UNSUPPORTED` instead: an empty one (DuckDB puts
# nothing between the cells) and one of 2 to 4 bytes (DuckDB writes only the
# first byte between cells). An empty QUOTE means no cell is ever quoted and an
# empty ESCAPE that nothing is escaped, as in DuckDB. Steps 2 and 3 are
# `check_csv_write_dialect`, which the plan wire's decoder also runs on a
# dialect it reads (`plan_wire.plan_wire_csv_options`).
#
# DATEFORMAT and TIMESTAMPFORMAT are kept as written: the writer parses each
# (csv.csv_temporal_format) only when the result has a column it applies to,
# as DuckDB does, so a format no column uses is never refused. A cell is
# written by `csv.csv_write_dialect.csv_field`.
#
# The type is here, below the CSV reader and writer, because a write target
# (`write_target.WriteTarget`) carries one, and the plan wire's codec, which
# reads and writes write targets, imports `arrow` and not `csv`.

comptime CSV_DIALECT_INVALID = "CSV_DIALECT_INVALID"
"""Refusal: a CSV option value DuckDB refuses too (the message carries
DuckDB's reason)."""

comptime CSV_DIALECT_UNSUPPORTED = "CSV_DIALECT_UNSUPPORTED"
"""Refusal: a CSV option value DuckDB accepts and writes a file of that this
writer does not write (the message says what DuckDB would write)."""

comptime _COMMA: UInt8 = 0x2C
comptime _DOUBLE_QUOTE: UInt8 = 0x22


struct CsvWriteDialect(Copyable, Movable):
    """The CSV options of a COPY: how its cells are separated, quoted and
    escaped, how a NULL reads, whether the header line is written, and the
    formats of dates and timestamps.

    Fields:
        delimiter:        the byte between two cells.
        quote:            the byte a cell is quoted with, or none (QUOTE '').
        escape:           the byte put before a quote or an escape inside a
                          quoted cell, or none (ESCAPE '').
        null_text:        the text of a NULL cell.
        header:           whether the first line holds the column names.
        date_format:      DATEFORMAT as written, or none.
        timestamp_format: TIMESTAMPFORMAT as written, or none.
    """

    var delimiter: UInt8
    var quote: Optional[UInt8]
    var escape: Optional[UInt8]
    var null_text: String
    var header: Bool
    var date_format: Optional[String]
    var timestamp_format: Optional[String]

    def __init__(out self):
        """DuckDB's defaults: `,`, `"`, `"`, NULL as nothing, a header, no
        formats."""
        self.delimiter = _COMMA
        self.quote = Optional[UInt8](_DOUBLE_QUOTE)
        self.escape = Optional[UInt8](_DOUBLE_QUOTE)
        self.null_text = String("")
        self.header = True
        self.date_format = Optional[String]()
        self.timestamp_format = Optional[String]()

    def is_default(self) -> Bool:
        """True when every option is DuckDB's default (`CsvWriteDialect()`)."""
        return (
            self.delimiter == _COMMA
            and _is_byte(self.quote, _DOUBLE_QUOTE)
            and _is_byte(self.escape, _DOUBLE_QUOTE)
            and self.null_text.byte_length() == 0
            and self.header
            and not self.date_format
            and not self.timestamp_format
        )

    def options(self) -> String:
        """The options that are not DuckDB's defaults, as a COPY spells them,
        in this order: `DELIMITER ';', QUOTE '', ESCAPE '\\', NULL 'NA',
        HEADER false, DATEFORMAT '...', TIMESTAMPFORMAT '...'`; empty for the
        default dialect. For diagnostics (`WriteTarget.describe`)."""
        var parts = List[String]()
        if self.delimiter != _COMMA:
            parts.append(_shown("DELIMITER", _byte_text(self.delimiter)))
        if not _is_byte(self.quote, _DOUBLE_QUOTE):
            parts.append(_shown("QUOTE", _opt_byte_text(self.quote)))
        if not _is_byte(self.escape, _DOUBLE_QUOTE):
            parts.append(_shown("ESCAPE", _opt_byte_text(self.escape)))
        if self.null_text.byte_length() > 0:
            parts.append(_shown("NULL", self.null_text))
        if not self.header:
            parts.append(String("HEADER false"))
        if self.date_format:
            parts.append(_shown("DATEFORMAT", self.date_format.value()))
        if self.timestamp_format:
            parts.append(_shown("TIMESTAMPFORMAT", self.timestamp_format.value()))
        var s = String("")
        for i in range(len(parts)):
            if i > 0:
                s += ", "
            s += parts[i]
        return s^


def _is_byte(v: Optional[UInt8], b: UInt8) -> Bool:
    return Bool(v) and v.value() == b


def _byte_text(b: UInt8) -> String:
    """The one byte `b` as text (its character when it is ASCII)."""
    return chr(Int(b))


def _opt_byte_text(v: Optional[UInt8]) -> String:
    if not v:
        return String("")
    return _byte_text(v.value())


def _shown(name: String, value: String) -> String:
    """`NAME 'value'`, the option as a COPY spells it, for a message."""
    return name + " '" + value.replace("'", "''") + "'"


def _invalid(option: String, reason: String) -> Error:
    return Error(
        String(CSV_DIALECT_INVALID) + ": COPY ... (" + option + "): " + reason
    )


def _single_byte(
    name: String, value: Optional[String], default: UInt8
) raises -> Optional[UInt8]:
    """The byte of QUOTE or ESCAPE: `default` when it is not given, none when
    it is empty, its one byte otherwise."""
    if not value:
        return Optional[UInt8](default)
    var b = value.value().as_bytes()
    if len(b) == 0:
        return Optional[UInt8]()
    if len(b) > 1:
        raise _invalid(
            _shown(name, value.value()),
            "the " + name.lower() + " option cannot exceed a size of 1 byte,"
            " as DuckDB refuses it",
        )
    return Optional[UInt8](b[0])


def _holds(text: String, b: UInt8) -> Bool:
    var s = text.as_bytes()
    for i in range(len(s)):
        if s[i] == b:
            return True
    return False


def make_csv_write_dialect(
    delimiter: Optional[String],
    quote: Optional[String],
    escape: Optional[String],
    null_text: Optional[String],
    header: Bool,
    date_format: Optional[String],
    timestamp_format: Optional[String],
) raises -> CsvWriteDialect:
    """The dialect of the option values a COPY gives (none for an option it
    leaves out), checked as DuckDB checks them (the module header lists the
    checks and their order).

    Raises:
        `CSV_DIALECT_INVALID` naming the option and DuckDB's reason for a
        value DuckDB refuses; `CSV_DIALECT_UNSUPPORTED` for an empty delimiter
        or one longer than a byte.
    """
    var d = CsvWriteDialect()
    d.header = header
    d.date_format = date_format.copy()
    d.timestamp_format = timestamp_format.copy()
    if delimiter:
        var raw = delimiter.value()
        var delim_shown = _shown("DELIMITER", raw)
        var delim = raw.replace("\\t", "\t")
        var n = delim.byte_length()
        if n > 4:
            raise _invalid(
                delim_shown,
                "the delimiter option cannot exceed a size of 4 bytes, as"
                " DuckDB refuses it",
            )
        if n == 0:
            raise Error(
                String(CSV_DIALECT_UNSUPPORTED) + ": COPY ... (" + delim_shown
                + "): an empty delimiter; DuckDB writes the cells with"
                " nothing between them"
            )
        if n > 1:
            raise Error(
                String(CSV_DIALECT_UNSUPPORTED) + ": COPY ... (" + delim_shown
                + "): a delimiter of " + String(n) + " bytes; DuckDB writes"
                " only its first byte between the cells, so the delimiter is"
                " one byte"
            )
        d.delimiter = delim.as_bytes()[0]
    d.quote = _single_byte("QUOTE", quote, _DOUBLE_QUOTE)
    d.escape = _single_byte("ESCAPE", escape, _DOUBLE_QUOTE)
    if null_text:
        d.null_text = null_text.value()
    # A refusal names the delimiter as the COPY typed it (`DELIMITER '\t'`).
    var shown = _shown("DELIMITER", _byte_text(d.delimiter))
    if delimiter:
        shown = _shown("DELIMITER", delimiter.value())
    _check(d, shown)
    return d^


def check_csv_write_dialect(d: CsvWriteDialect) raises:
    """Steps 2 and 3 of the module header on a dialect whose delimiter, quote
    and escape are each one byte (or none): QUOTE, then ESCAPE, in DELIMITER;
    then a non-empty NULL holding DELIMITER, QUOTE or ESCAPE.

    Raises:
        `CSV_DIALECT_INVALID` naming the option and DuckDB's reason.
    """
    _check(d, _shown("DELIMITER", _byte_text(d.delimiter)))


def _check(d: CsvWriteDialect, delim_shown: String) raises:
    """`check_csv_write_dialect`, naming the delimiter as `delim_shown` (a
    COPY's own spelling of it, such as `DELIMITER '\\t'`)."""
    if d.quote and d.quote.value() == d.delimiter:
        raise _invalid(
            delim_shown,
            "QUOTE must not appear in the DELIMITER specification and vice"
            " versa",
        )
    if d.escape and d.escape.value() == d.delimiter:
        raise _invalid(
            delim_shown,
            "ESCAPE must not appear in the DELIMITER specification and vice"
            " versa",
        )
    if d.null_text.byte_length() > 0:
        var shown = _shown("NULL", d.null_text)
        if _holds(d.null_text, d.delimiter):
            raise _invalid(
                shown,
                "DELIMITER must not appear in the NULL specification and vice"
                " versa",
            )
        if d.quote and _holds(d.null_text, d.quote.value()):
            raise _invalid(
                shown,
                "QUOTE must not appear in the NULL specification and vice"
                " versa",
            )
        if d.escape and _holds(d.null_text, d.escape.value()):
            raise _invalid(
                shown,
                "ESCAPE must not appear in the NULL specification and vice"
                " versa",
            )
