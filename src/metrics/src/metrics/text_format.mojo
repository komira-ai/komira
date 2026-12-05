# =============================================================================
# text_format.mojo — the Prometheus text format: lines, escapes and numbers
# =============================================================================
#
# The pieces of a text page that a scrape reads (the Prometheus text
# exposition format, version 0.0.4):
#
#   # HELP <name> <help, with \ and newline escaped>
#   # TYPE <name> counter|gauge|histogram
#   <name><suffix>{<label>="<value, with \ " and newline escaped>",...} <number>
#
# `family.mojo` writes a whole family with these. This module writes text into
# a `String` the caller owns; it serves nothing, opens nothing, and holds no
# state.
#
# A number is written in a form the format reads and that reads back as the
# same Float64: `NaN`, `+Inf`, `-Inf`, an integral value without `.0`, and any
# other value as the shortest decimal that round-trips, with no exponent
# (`0.0000001`, not `1e-07`). That is the text tierstore's Rust renderer
# writes for the same value, so a page reads the same from either.
#
# Every refusal of `family.mojo` is a `MetricsTextError`: a
# `MetricsTextRefusal` that names the rule broken, and a message.
# =============================================================================

from std.math import isinf, isnan


@fieldwise_init
struct MetricKind(Equatable, ImplicitlyCopyable, Writable):
    """The kind of a family, as its `# TYPE` line names it. It writes
    `counter`, `gauge` or `histogram`."""

    var _value: Int

    comptime COUNTER = MetricKind(0)
    """Goes up and never down while the process runs."""
    comptime GAUGE = MetricKind(1)
    """A value that is set, or moved up and down."""
    comptime HISTOGRAM = MetricKind(2)
    """Observations counted into the buckets of the family's bounds, with
    their sum and count."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def __ne__(self, other: Self) -> Bool:
        return self._value != other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("counter")
        elif self._value == 1:
            writer.write("gauge")
        else:
            writer.write("histogram")


@fieldwise_init
struct MetricsTextRefusal(Equatable, ImplicitlyCopyable, Writable):
    """The rule a family or a call broke: one of the values below. It writes
    its name (`BAD_METRIC_NAME`, `SERIES_FULL`, ...)."""

    var _value: Int

    comptime BAD_METRIC_NAME = MetricsTextRefusal(0)
    """A family name that is not `[a-zA-Z_:][a-zA-Z0-9_:]*`."""
    comptime BAD_LABEL_NAME = MetricsTextRefusal(1)
    """A label name that is not `[a-zA-Z_][a-zA-Z0-9_]*`."""
    comptime RESERVED_LABEL_NAME = MetricsTextRefusal(2)
    """A label name that starts with `__`, or `le` on a histogram."""
    comptime DUPLICATE_LABEL_NAME = MetricsTextRefusal(3)
    """A label name given twice to one family."""
    comptime BAD_BOUNDS = MetricsTextRefusal(4)
    """Histogram bounds that are empty, not finite, or not strictly
    ascending."""
    comptime BAD_CAPACITY = MetricsTextRefusal(5)
    """A series bound below one."""
    comptime LABEL_COUNT = MetricsTextRefusal(6)
    """A number of label values other than the family's number of labels."""
    comptime SERIES_FULL = MetricsTextRefusal(7)
    """A new series asked of a family that holds its bound of series."""
    comptime WRONG_KIND = MetricsTextRefusal(8)
    """A call for another kind of family (`inc` on a gauge, ...)."""
    comptime UNKNOWN_SERIES = MetricsTextRefusal(9)
    """A series id of another family, or outside the family's series."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def __ne__(self, other: Self) -> Bool:
        return self._value != other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("BAD_METRIC_NAME")
        elif self._value == 1:
            writer.write("BAD_LABEL_NAME")
        elif self._value == 2:
            writer.write("RESERVED_LABEL_NAME")
        elif self._value == 3:
            writer.write("DUPLICATE_LABEL_NAME")
        elif self._value == 4:
            writer.write("BAD_BOUNDS")
        elif self._value == 5:
            writer.write("BAD_CAPACITY")
        elif self._value == 6:
            writer.write("LABEL_COUNT")
        elif self._value == 7:
            writer.write("SERIES_FULL")
        elif self._value == 8:
            writer.write("WRONG_KIND")
        else:
            writer.write("UNKNOWN_SERIES")


struct MetricsTextError(Copyable, Movable, Writable):
    """The error every refusal of a family raises: `refusal` is the rule
    broken, and it writes `message`, which names the family and the value
    refused."""

    var refusal: MetricsTextRefusal
    var message: String

    def __init__(out self, refusal: MetricsTextRefusal, var message: String):
        self.refusal = refusal
        self.message = message^

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.message)


def escape_label_value(value: String) -> String:
    """`value` as a label value is written between its quotes: `\\` as
    `\\\\`, `"` as `\\"`, a newline as `\\n`, and everything else, UTF-8
    included, as it is."""
    return _escaped(value, quote=True)


def escape_help(help: String) -> String:
    """`help` as the `# HELP` line writes it: `\\` as `\\\\` and a newline as
    `\\n`. A quote is written as it is."""
    return _escaped(help, quote=False)


def _escaped(text: String, quote: Bool) -> String:
    """`text` with a backslash, a newline and, when `quote`, a double quote
    escaped. Each is one ASCII byte, which never occurs inside a multi-byte
    UTF-8 sequence, so the runs copied between them are whole characters."""
    var out = String()
    var b = text.as_bytes()
    var start = 0
    for i in range(len(b)):
        var c = Int(b[i])
        var escape = String()
        if c == 92:
            escape = "\\\\"
        elif c == 10:
            escape = "\\n"
        elif c == 34 and quote:
            escape = '\\"'
        else:
            continue
        out += String(StringSlice(unsafe_from_utf8=b[start:i]))
        out += escape
        start = i + 1
    out += String(StringSlice(unsafe_from_utf8=b[start : len(b)]))
    return out^


def format_sample_value(value: Float64) -> String:
    """`value` as a sample line writes it: `NaN`, `+Inf` or `-Inf`; an
    integral value with no fraction (`5004`, `-0`); any other value as the
    shortest decimal that reads back as `value`, with no exponent (`0.25`,
    `0.0000001`)."""
    if isnan(value):
        return "NaN"
    if isinf(value):
        if value > 0:
            return "+Inf"
        return "-Inf"
    return _plain_decimal(String(value))


def _plain_decimal(shortest: String) -> String:
    """`shortest`, a finite Float64 as the standard library writes it (the
    shortest digits that round-trip, as `0.25`, `5004.0` or `1e-07`), moved
    into plain decimal form: no exponent, no trailing fraction zeros, no
    point when the value is integral. The text is ASCII."""
    var negative = False
    var digits = List[Int]()
    var point = -1
    var exponent = 0
    var exponent_negative = False
    var in_exponent = False
    var b = shortest.as_bytes()
    for i in range(len(b)):
        var c = Int(b[i])
        if c == 45:  # `-`: of the value, or of the exponent
            if in_exponent:
                exponent_negative = True
            else:
                negative = True
        elif c == 46:  # `.`
            point = len(digits)
        elif c == 101:  # `e`
            in_exponent = True
        elif c >= 48:  # a digit (`+` of the exponent is below `0`)
            if in_exponent:
                exponent = exponent * 10 + (c - 48)
            else:
                digits.append(c - 48)
    if point < 0:
        point = len(digits)
    if exponent_negative:
        exponent = -exponent
    point += exponent

    # The digit at position i has the place value 10^(point - 1 - i):
    # positions [0, point) are the whole part, [point, ...) the fraction, and
    # a position outside `digits` (before the first, after the last) is a
    # zero.
    var out = String()
    if negative:
        out += "-"
    if point <= 0:
        out += "0"
    else:
        # The standard library writes no leading zero before a whole part
        # other than a lone `0`, so the whole part is written as it is.
        for i in range(point):
            out += String(_digit(digits, i))
    var last = len(digits)
    while last > point and _digit(digits, last - 1) == 0:
        last -= 1
    if last > point:
        out += "."
        for i in range(point, last):
            out += String(_digit(digits, i))
    return out^


def _digit(digits: List[Int], i: Int) -> Int:
    """The digit at position `i`: zero before the first and after the
    last."""
    if i < 0 or i >= len(digits):
        return 0
    return digits[i]


def _write_header(
    mut out: String, name: String, help: String, kind: MetricKind
):
    """Appends a family's `# HELP` and `# TYPE` lines."""
    out += "# HELP "
    out += name
    out += " "
    out += escape_help(help)
    out += "\n# TYPE "
    out += name
    out += " "
    out += String(kind)
    out += "\n"


def _write_sample(
    mut out: String,
    name: String,
    suffix: StaticString,
    pairs: String,
    value: String,
):
    """Appends one sample line: `name` and `suffix`, `{pairs}` unless there
    are none, and `value`."""
    out += name
    out += suffix
    if pairs.byte_length() > 0:
        out += "{"
        out += pairs
        out += "}"
    out += " "
    out += value
    out += "\n"


def _write_pair(mut out: String, name: String, value: String):
    """Appends `name="value"`, the value escaped."""
    out += name
    out += '="'
    out += escape_label_value(value)
    out += '"'
