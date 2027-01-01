# =============================================================================
# toml/datetime.mojo — `TomlDateTime`, the four date and time kinds of TOML.
# =============================================================================
#
# One struct holds all four: an offset date-time (date, time and offset), a
# local date-time (date and time), a local date and a local time. Which fields
# are set is said by `has_date`, `has_time` and `has_offset`; the value's
# `TomlKind` says the same. The parser checks every field before it builds one
# (a day that exists in its month, hours 0 to 23, minutes and seconds 0 to 59,
# offsets up to 23:59), so a parsed value always names a real instant, date or
# time. A fraction of a second keeps nine digits (nanoseconds); further digits
# are dropped, as TOML allows.
# =============================================================================


struct TomlDateTime(Equatable, ImplicitlyCopyable, Writable):
    """A TOML date, time or date-time. Fields a kind does not carry are 0.

    It writes its RFC 3339 form: `YYYY-MM-DD`, `HH:MM:SS`, the two joined by
    `T`, then `Z` for a zero offset or `+HH:MM`/`-HH:MM`. A fraction is
    written with its trailing zeros removed, and not at all when it is 0."""

    var year: Int
    var month: Int
    var day: Int
    var hour: Int
    var minute: Int
    var second: Int
    var nanosecond: Int
    var offset_minutes: Int
    """Minutes east of UTC: `+05:30` is 330, `-08:00` is -480, `Z` is 0."""
    var has_date: Bool
    var has_time: Bool
    var has_offset: Bool

    def __init__(out self):
        """No date, no time: the value the parser fills in."""
        self.year = 0
        self.month = 0
        self.day = 0
        self.hour = 0
        self.minute = 0
        self.second = 0
        self.nanosecond = 0
        self.offset_minutes = 0
        self.has_date = False
        self.has_time = False
        self.has_offset = False

    def __eq__(self, other: Self) -> Bool:
        """Equal when every field is: the same text, not the same instant
        (`00:00:00Z` and `01:00:00+01:00` differ)."""
        return (
            self.year == other.year
            and self.month == other.month
            and self.day == other.day
            and self.hour == other.hour
            and self.minute == other.minute
            and self.second == other.second
            and self.nanosecond == other.nanosecond
            and self.offset_minutes == other.offset_minutes
            and self.has_date == other.has_date
            and self.has_time == other.has_time
            and self.has_offset == other.has_offset
        )

    def write_to(self, mut writer: Some[Writer]):
        if self.has_date:
            _write_padded(writer, self.year, 4)
            writer.write("-")
            _write_padded(writer, self.month, 2)
            writer.write("-")
            _write_padded(writer, self.day, 2)
            if self.has_time:
                writer.write("T")
        if self.has_time:
            _write_padded(writer, self.hour, 2)
            writer.write(":")
            _write_padded(writer, self.minute, 2)
            writer.write(":")
            _write_padded(writer, self.second, 2)
            if self.nanosecond != 0:
                var digits = 9
                var ns = self.nanosecond
                while ns % 10 == 0:
                    ns //= 10
                    digits -= 1
                writer.write(".")
                _write_padded(writer, ns, digits)
        if self.has_offset:
            if self.offset_minutes == 0:
                writer.write("Z")
            else:
                var off = self.offset_minutes
                if off < 0:
                    writer.write("-")
                    off = -off
                else:
                    writer.write("+")
                _write_padded(writer, off // 60, 2)
                writer.write(":")
                _write_padded(writer, off % 60, 2)


def _write_padded(mut writer: Some[Writer], value: Int, width: Int):
    """`value` (not negative) in decimal, with leading zeros to `width`."""
    var text = String(value)
    for _ in range(width - text.byte_length()):
        writer.write("0")
    writer.write(text)
