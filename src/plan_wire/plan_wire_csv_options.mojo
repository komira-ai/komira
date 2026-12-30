# =============================================================================
# plan_wire/plan_wire_csv_options.mojo -- a write target's CSV options on the wire
# =============================================================================
#
# `WireWriteTarget.csv` (field 6) is the CSV dialect a write to a CSV file is
# written in (`arrow.csv_write_dialect.CsvWriteDialect`): `COPY ... TO
# '<file>.csv' (DELIMITER ';', HEADER false, ...)`. Each field of
# `WireCsvWriteOptions` left out is DuckDB's default, so a dialect whose every
# option is the default is written as no field at all, and the bytes of such a
# write are the bytes every earlier producer wrote.
#
# A reader that skips field 6 writes the file in DuckDB's default dialect and
# says nothing, so an envelope that carries the field declares
# `PLAN_WIRE_CSV_OPTIONS_MIN_VERSION` (9), and the decoder refuses the field
# under a lower version (`PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED`,
# `check_csv_options_floor`).
#
# On decode the options are checked before anything runs: the delimiter is
# exactly one byte, the quote and the escape one byte or empty (none), and then
# DuckDB's checks of `check_csv_write_dialect` (a quote or an escape equal to
# the delimiter, a NULL text holding any of the three). A failure is
# `PLAN_WIRE_CSV_OPTIONS_INVALID`; the encoder runs the same checks, and
# refuses a delimiter, quote or escape byte that is not ASCII (a wire string
# would hold it as two bytes), so a dialect no COPY can spell is refused where
# it was built. The options are for
# a CSV file only: field 6 on a Parquet or JSON target, even empty, is
# `PLAN_WIRE_UNSUPPORTED_WRITE_TARGET` (`plan_wire_codec._check_write_target`).

from arrow.csv_write_dialect import CsvWriteDialect, check_csv_write_dialect
from plan_proto.plan import WireCsvWriteOptions, WireWriteTarget

from .plan_wire_admit import (
    PLAN_WIRE_CSV_OPTIONS_MIN_VERSION,
    PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED,
)

comptime PLAN_WIRE_CSV_OPTIONS_INVALID: String = "PLAN_WIRE_CSV_OPTIONS_INVALID"
"""A write target's CSV options (`WireWriteTarget.csv`) that no CSV file is
written with: a delimiter that is not one byte, a quote or an escape of more
than one byte, or a dialect DuckDB refuses (the message carries DuckDB's
reason). Refused when the envelope is encoded and when it is decoded."""

comptime _COMMA: UInt8 = 0x2C
comptime _DOUBLE_QUOTE: UInt8 = 0x22


def _invalid(var what: String) -> Error:
    return Error(PLAN_WIRE_CSV_OPTIONS_INVALID + ": " + what^)


def _byte_text(b: UInt8) -> String:
    return chr(Int(b))


def _opt_byte_to_wire(v: Optional[UInt8]) -> Optional[String]:
    """A quote or an escape that is not the default `"`: its byte, or the
    empty string for none."""
    if v and v.value() == _DOUBLE_QUOTE:
        return None
    if not v:
        return Optional(String(""))
    return Optional(_byte_text(v.value()))


def _ascii(name: String, v: Optional[UInt8]) raises:
    """A delimiter, a quote or an escape byte is one character of a wire
    string only when it is ASCII: a byte of 0x80 or above would be written as
    two bytes of UTF-8 and read back as a different option."""
    if v and v.value() >= 0x80:
        raise _invalid(
            "the " + name + " byte " + hex(Int(v.value())) + " is not ASCII;"
            " the wire carries a delimiter, a quote and an escape as one ASCII"
            " character"
        )


def csv_options_to_wire(d: CsvWriteDialect) raises -> Optional[WireCsvWriteOptions]:
    """`d` as `WireWriteTarget.csv`: none for DuckDB's default dialect,
    otherwise a message holding each option that is not the default.

    Raises:
        `PLAN_WIRE_CSV_OPTIONS_INVALID` for a dialect DuckDB refuses, and for
        a delimiter, a quote or an escape byte that is not ASCII.
    """
    if d.is_default():
        return None
    try:
        check_csv_write_dialect(d)
    except e:
        raise _invalid(String(e))
    _ascii("delimiter", Optional[UInt8](d.delimiter))
    _ascii("quote", d.quote)
    _ascii("escape", d.escape)
    var delimiter = Optional[String](None)
    if d.delimiter != _COMMA:
        delimiter = Optional(_byte_text(d.delimiter))
    var null_text = Optional[String](None)
    if d.null_text.byte_length() > 0:
        null_text = Optional(d.null_text)
    var header = Optional[Bool](None)
    if not d.header:
        header = Optional(False)
    return Optional(
        WireCsvWriteOptions(
            delimiter^,
            _opt_byte_to_wire(d.quote),
            _opt_byte_to_wire(d.escape),
            null_text^,
            header^,
            d.date_format.copy(),
            d.timestamp_format.copy(),
        )
    )


def _one_byte(field: String, number: Int, text: String) raises -> Optional[UInt8]:
    """The byte of a quote or an escape on the wire: none when it is empty."""
    var b = text.as_bytes()
    if len(b) == 0:
        return Optional[UInt8]()
    if len(b) > 1:
        raise _invalid(
            "`WireCsvWriteOptions." + field + "` (field " + String(number)
            + ") is " + String(len(b)) + " bytes; it is one byte, or empty"
            " for none"
        )
    return Optional[UInt8](b[0])


def csv_options_from_wire(w: Optional[WireCsvWriteOptions]) raises -> CsvWriteDialect:
    """The dialect `WireWriteTarget.csv` holds: DuckDB's default when it is
    absent, and each field it leaves out the default.

    Raises:
        `PLAN_WIRE_CSV_OPTIONS_INVALID` naming the field for a delimiter that
        is not one byte or a quote or an escape of more than one byte, and
        with DuckDB's reason for a dialect DuckDB refuses.
    """
    var d = CsvWriteDialect()
    if not w:
        return d^
    ref o = w.value()
    if o.delimiter:
        var b = o.delimiter.value().as_bytes()
        if len(b) != 1:
            raise _invalid(
                "`WireCsvWriteOptions.delimiter` (field 1) is "
                + String(len(b)) + " bytes; the delimiter is exactly one byte"
            )
        d.delimiter = b[0]
    if o.quote:
        d.quote = _one_byte("quote", 2, o.quote.value())
    if o.escape:
        d.escape = _one_byte("escape", 3, o.escape.value())
    if o.null_text:
        d.null_text = o.null_text.value()
    if o.header:
        d.header = o.header.value()
    d.date_format = o.date_format.copy()
    d.timestamp_format = o.timestamp_format.copy()
    try:
        check_csv_write_dialect(d)
    except e:
        raise _invalid(String(e))
    return d^


def check_csv_options_floor(
    target: Optional[WireWriteTarget], format_version: UInt32
) raises:
    """Refuse `WireWriteTarget.csv` under a `format_version` below
    `PLAN_WIRE_CSV_OPTIONS_MIN_VERSION`. Field 6 is inside the envelope's field
    3, where the prescan does not look, so the floor is checked on what the
    decoder bound, before the target is read and before anything runs.

    Raises:
        `PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED` naming the field and the
        version to declare.
    """
    if not target or not target.value().csv:
        return
    if format_version >= PLAN_WIRE_CSV_OPTIONS_MIN_VERSION:
        return
    var floor = String(Int(PLAN_WIRE_CSV_OPTIONS_MIN_VERSION))
    raise Error(
        PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED
        + ": these bytes carry `WireWriteTarget.csv` (field 6) and declare"
        " format_version="
        + String(Int(format_version))
        + ", but a write with CSV options MUST declare at least "
        + floor
        + ": a reader of an earlier version skips the field and writes the"
        " file in DuckDB's default CSV dialect. Set format_version="
        + floor
        + " on the envelope."
    )
