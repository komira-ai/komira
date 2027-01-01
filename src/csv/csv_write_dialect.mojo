# =============================================================================
# csv/csv_write_dialect.mojo -- a cell of a COPY's CSV file
# =============================================================================
#
# The dialect of `COPY ... TO '<file>.csv' (...)`, `CsvWriteDialect`, and its
# checks (`make_csv_write_dialect`, `CSV_DIALECT_INVALID`,
# `CSV_DIALECT_UNSUPPORTED`) are `arrow.csv_write_dialect`'s, imported here so
# the CSV writer and the SQL frontend name them from one place; they live in
# `arrow` because a write target (`arrow.write_target.WriteTarget`) carries a
# dialect and the plan wire's codec, which imports `arrow` and not `csv`,
# reads and writes it.
#
# A cell is written by `csv_field`, DuckDB's rule: it is quoted when a quote
# character is set and the text equals the NULL text or holds the delimiter,
# the quote, `\n` or `\r`; inside the quotes each escape character and each
# quote is preceded by the escape character (with the default `"` for both, a
# quote is doubled). DATEFORMAT and TIMESTAMPFORMAT are kept as written: the
# writer parses each with `csv_temporal_format.TemporalFormat` only when the
# result has a column it applies to, as DuckDB does, so a format no column uses
# is never refused.

from arrow.csv_write_dialect import (
    CSV_DIALECT_INVALID,
    CSV_DIALECT_UNSUPPORTED,
    CsvWriteDialect,
    make_csv_write_dialect,
)

comptime _NEWLINE: UInt8 = 0x0A
comptime _RETURN: UInt8 = 0x0D


def csv_field(text: String, dialect: CsvWriteDialect) -> List[UInt8]:
    """`text` as a cell of a file in `dialect`: quoted and escaped by DuckDB's
    rule (the module header says how), or as it is."""
    var out = List[UInt8](capacity=text.byte_length() + 2)
    csv_field_into(out, text, dialect)
    return out^


def csv_field_into(mut out: List[UInt8], text: String, dialect: CsvWriteDialect):
    """Append `csv_field(text, dialect)` to `out`."""
    var src = text.as_bytes()
    if not dialect.quote:
        out.extend(src)
        return
    var q = dialect.quote.value()
    var needs = text == dialect.null_text
    if not needs:
        for i in range(len(src)):
            var b = src[i]
            if b == dialect.delimiter or b == q or b == _NEWLINE or b == _RETURN:
                needs = True
                break
    if not needs:
        out.extend(src)
        return
    out.append(q)
    for i in range(len(src)):
        var b = src[i]
        if dialect.escape and (b == dialect.escape.value() or b == q):
            out.append(dialect.escape.value())
        out.append(b)
    out.append(q)
