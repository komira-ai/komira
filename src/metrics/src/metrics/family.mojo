# =============================================================================
# family.mojo — a labelled metric family and its text
# =============================================================================
#
# A `Family` is one metric name, its help and kind, its label names, and one
# series per set of label values: a counter, a gauge, or a histogram over the
# family's own bucket bounds. `render` appends the family to a text page in
# the Prometheus text format (`text_format.mojo`).
#
# WHO HOLDS IT. The service that updates the family holds it, as a value; this
# package keeps no registry and no process-global family. A page is the
# families the service renders one after another into one `String`.
#
# BOUNDED BY CONSTRUCTION. A family is made with `max_series`, the most series
# it will ever hold, and reserves that many slots then. A new set of label
# values past it is refused (`SERIES_FULL`); the series it has keep counting.
# A histogram series holds one count per bucket, `len(bounds) + 1`, sized when
# the series is made. Nothing grows after that.
#
# CHECKED ONCE, WHEN MADE. A name or a label name the text format cannot read,
# a label `__`-prefixed or (on a histogram) `le`, a repeated label, bounds that
# are empty, not finite or not strictly ascending, and a `max_series` below
# one are refused by name, so a page never carries a line a scrape rejects.
#
# ONE OWNER. Updates take `mut self`: the holder updates and renders the
# family from one thread, or under its own lock. `series` returns a
# `SeriesId`, which a hot path keeps and updates without looking the label
# values up again. The id carries the FNV-1a hash of the family's name, so an
# id of another family is refused (`UNKNOWN_SERIES`) rather than counted into
# whichever series has its index; the names of a page are distinct, so their
# hashes are too, short of a 64-bit collision.
#
# THE TEXT. `# HELP` and `# TYPE`, then the series in the order of their label
# values (the first label first, byte order), whatever order they were made
# in. A histogram writes its cumulative `_bucket` lines, the family's labels
# first and `le` last, `+Inf` after the last bound, then `_sum` and `_count`;
# the count is the `+Inf` bucket's. A NaN observation is not counted.
# =============================================================================

from std.math import isinf, isnan

from hashing import fnv1a_64

from metrics.text_format import (
    MetricKind,
    MetricsTextError,
    MetricsTextRefusal,
    _write_header,
    _write_pair,
    _write_sample,
    format_sample_value,
)


@fieldwise_init
struct SeriesId(Equatable, ImplicitlyCopyable):
    """One series of the family that returned it, from `Family.series`."""

    var _family: UInt64
    """The FNV-1a hash of the name of the family that gave it."""
    var _index: Int

    def __eq__(self, other: Self) -> Bool:
        return self._family == other._family and self._index == other._index


struct _Series(Copyable, Movable):
    """One series: its label values, and the value of its family's kind."""

    var labels: List[String]
    var count: UInt64
    """A counter's count."""
    var value: Float64
    """A gauge's value."""
    var buckets: List[UInt64]
    """A histogram's observations per bucket (not cumulative): those at or
    below each bound and above the one before, then those above every
    bound. Empty for the other kinds."""
    var sum: Float64
    """A histogram's sum of observations."""

    def __init__(out self, var labels: List[String], buckets: Int):
        self.labels = labels^
        self.count = 0
        self.value = 0.0
        self.buckets = List[UInt64](length=buckets, fill=0)
        self.sum = 0.0


struct Family(Movable):
    """A metric family: a name, help, kind, label names, a fixed bound of
    series, and for a histogram its bucket bounds. Every way to make one
    refuses what the text format cannot carry."""

    var _kind: MetricKind
    var _name: String
    var _tag: UInt64
    """The FNV-1a hash of `_name`, carried by every `SeriesId` it gives."""
    var _help: String
    var _label_names: List[String]
    var _bounds: List[Float64]
    var _max_series: Int
    var _series: List[_Series]
    """Each series at its `SeriesId`, in the order they were made."""
    var _order: List[Int]
    """The indices of `_series`, in the order of their label values."""

    def __init__(
        out self,
        kind: MetricKind,
        var name: String,
        var help: String,
        var label_names: List[String],
        var bounds: List[Float64],
        max_series: Int,
    ) raises MetricsTextError:
        """A family of `kind`; `counter`, `gauge` and `histogram` name the
        kind. Refused: a name that is not `[a-zA-Z_:][a-zA-Z0-9_:]*`
        (`BAD_METRIC_NAME`); a label name that is not `[a-zA-Z_][a-zA-Z0-9_]*`
        (`BAD_LABEL_NAME`), starts with `__` or is `le` on a histogram
        (`RESERVED_LABEL_NAME`), or is given twice (`DUPLICATE_LABEL_NAME`);
        for a histogram, `bounds` empty, not finite or not strictly ascending
        (`BAD_BOUNDS`); `max_series` below one (`BAD_CAPACITY`). The bounds of
        a counter or a gauge are not read."""
        _check_family(kind, name, label_names, bounds, max_series)
        self._kind = kind
        self._tag = fnv1a_64(name.as_bytes())
        self._name = name^
        self._help = help^
        self._label_names = label_names^
        self._bounds = bounds^
        self._max_series = max_series
        self._series = List[_Series](capacity=max_series)
        self._order = List[Int](capacity=max_series)

    @staticmethod
    def counter(
        name: String,
        help: String,
        var label_names: List[String],
        max_series: Int,
    ) raises MetricsTextError -> Family:
        """A counter family of at most `max_series` series, labelled
        `label_names` in that order."""
        return Family(
            MetricKind.COUNTER,
            name.copy(),
            help.copy(),
            label_names^,
            List[Float64](),
            max_series,
        )

    @staticmethod
    def gauge(
        name: String,
        help: String,
        var label_names: List[String],
        max_series: Int,
    ) raises MetricsTextError -> Family:
        """A gauge family of at most `max_series` series, labelled
        `label_names` in that order."""
        return Family(
            MetricKind.GAUGE,
            name.copy(),
            help.copy(),
            label_names^,
            List[Float64](),
            max_series,
        )

    @staticmethod
    def histogram(
        name: String,
        help: String,
        var label_names: List[String],
        var bounds: List[Float64],
        max_series: Int,
    ) raises MetricsTextError -> Family:
        """A histogram family of at most `max_series` series, labelled
        `label_names` in that order, counting into buckets whose upper bounds
        are `bounds` (finite, strictly ascending) and `+Inf`."""
        return Family(
            MetricKind.HISTOGRAM,
            name.copy(),
            help.copy(),
            label_names^,
            bounds^,
            max_series,
        )

    def series_count(self) -> Int:
        """The series the family holds."""
        return len(self._series)

    def series(
        mut self, label_values: List[String]
    ) raises MetricsTextError -> SeriesId:
        """The series of `label_values` (one per label name, in order), made
        now at zero if the family has none yet. Refused when the number of
        values is not the number of labels (`LABEL_COUNT`), or when the series
        is new and the family holds `max_series` already (`SERIES_FULL`)."""
        if len(label_values) != len(self._label_names):
            raise MetricsTextError(
                MetricsTextRefusal.LABEL_COUNT,
                self._name
                + " takes "
                + String(len(self._label_names))
                + " label values, given "
                + String(len(label_values)),
            )
        var lo = 0
        var hi = len(self._order)
        while lo < hi:
            var mid = (lo + hi) // 2
            var order = _compare(
                self._series[self._order[mid]].labels, label_values
            )
            if order == 0:
                return SeriesId(self._tag, self._order[mid])
            if order < 0:
                lo = mid + 1
            else:
                hi = mid
        if len(self._series) >= self._max_series:
            raise MetricsTextError(
                MetricsTextRefusal.SERIES_FULL,
                self._name
                + " holds its "
                + String(self._max_series)
                + " series already",
            )
        var index = len(self._series)
        var buckets = 0
        if self._kind == MetricKind.HISTOGRAM:
            buckets = len(self._bounds) + 1
        self._series.append(_Series(label_values.copy(), buckets))
        self._order.insert(lo, index)
        return SeriesId(self._tag, index)

    def inc(mut self, id: SeriesId, by: UInt64 = 1) raises MetricsTextError:
        """Adds `by` to the counter series `id`."""
        self._check(id, MetricKind.COUNTER, "inc")
        self._series[id._index].count += by

    def set(mut self, id: SeriesId, value: Float64) raises MetricsTextError:
        """Sets the gauge series `id` to `value`."""
        self._check(id, MetricKind.GAUGE, "set")
        self._series[id._index].value = value

    def add(mut self, id: SeriesId, by: Float64) raises MetricsTextError:
        """Adds `by` (negative to subtract) to the gauge series `id`."""
        self._check(id, MetricKind.GAUGE, "add")
        self._series[id._index].value += by

    def observe(mut self, id: SeriesId, value: Float64) raises MetricsTextError:
        """Counts one observation of `value` into the histogram series `id`:
        into the bucket of the first bound at or above it, or `+Inf` above
        every bound, and into the sum. A NaN is not counted."""
        self._check(id, MetricKind.HISTOGRAM, "observe")
        if isnan(value):
            return
        var slot = len(self._bounds)
        for i in range(len(self._bounds)):
            if value <= self._bounds[i]:
                slot = i
                break
        self._series[id._index].buckets[slot] += 1
        self._series[id._index].sum += value

    def render(self, mut out: String):
        """Appends the family's `# HELP` and `# TYPE` lines and the sample
        lines of every series, in the order of their label values."""
        _write_header(out, self._name, self._help, self._kind)
        for k in range(len(self._order)):
            var index = self._order[k]
            var pairs = String()
            for i in range(len(self._label_names)):
                if i > 0:
                    pairs += ","
                _write_pair(
                    pairs, self._label_names[i], self._series[index].labels[i]
                )
            if self._kind == MetricKind.COUNTER:
                _write_sample(
                    out,
                    self._name,
                    "",
                    pairs,
                    String(self._series[index].count),
                )
            elif self._kind == MetricKind.GAUGE:
                _write_sample(
                    out,
                    self._name,
                    "",
                    pairs,
                    format_sample_value(self._series[index].value),
                )
            else:
                self._render_histogram(out, index, pairs)

    def _render_histogram(self, mut out: String, index: Int, pairs: String):
        """Appends the cumulative `_bucket` lines, `_sum` and `_count` of the
        histogram series at `index`."""
        var total: UInt64 = 0
        for b in range(len(self._bounds) + 1):
            total += self._series[index].buckets[b]
            var le = String("+Inf")
            if b < len(self._bounds):
                le = format_sample_value(self._bounds[b])
            var labels = String()
            labels += pairs
            if pairs.byte_length() > 0:
                labels += ","
            _write_pair(labels, "le", le)
            _write_sample(out, self._name, "_bucket", labels, String(total))
        _write_sample(
            out,
            self._name,
            "_sum",
            pairs,
            format_sample_value(self._series[index].sum),
        )
        _write_sample(out, self._name, "_count", pairs, String(total))

    def _check(
        self, id: SeriesId, kind: MetricKind, call: StaticString
    ) raises MetricsTextError:
        """Refuses a `call` of a kind other than the family's (`WRONG_KIND`),
        and an `id` of another family or outside this one's series
        (`UNKNOWN_SERIES`)."""
        if self._kind != kind:
            raise MetricsTextError(
                MetricsTextRefusal.WRONG_KIND,
                self._name
                + " is a "
                + String(self._kind)
                + "; "
                + String(call)
                + " is for a "
                + String(kind),
            )
        if id._family != self._tag:
            raise MetricsTextError(
                MetricsTextRefusal.UNKNOWN_SERIES,
                self._name + " did not give series " + String(id._index),
            )
        if id._index < 0 or id._index >= len(self._series):
            raise MetricsTextError(
                MetricsTextRefusal.UNKNOWN_SERIES,
                self._name + " has no series " + String(id._index),
            )


def _check_family(
    kind: MetricKind,
    name: String,
    label_names: List[String],
    bounds: List[Float64],
    max_series: Int,
) raises MetricsTextError:
    """Refuses what `Family.__init__` says it refuses."""
    if not _is_name(name, colon=True):
        raise MetricsTextError(
            MetricsTextRefusal.BAD_METRIC_NAME,
            'metric name "' + name + '" is not [a-zA-Z_:][a-zA-Z0-9_:]*',
        )
    for i in range(len(label_names)):
        ref label = label_names[i]
        if not _is_name(label, colon=False):
            raise MetricsTextError(
                MetricsTextRefusal.BAD_LABEL_NAME,
                'label name "'
                + label
                + '" of '
                + name
                + " is not [a-zA-Z_][a-zA-Z0-9_]*",
            )
        if label.startswith("__"):
            raise MetricsTextError(
                MetricsTextRefusal.RESERVED_LABEL_NAME,
                'label name "' + label + '" of ' + name + " is reserved",
            )
        if kind == MetricKind.HISTOGRAM and label == "le":
            raise MetricsTextError(
                MetricsTextRefusal.RESERVED_LABEL_NAME,
                'label name "'
                + label
                + '" of '
                + name
                + " is reserved for the buckets of a histogram",
            )
        for j in range(i):
            if label_names[j] == label:
                raise MetricsTextError(
                    MetricsTextRefusal.DUPLICATE_LABEL_NAME,
                    'label name "' + label + '" of ' + name + " appears twice",
                )
    if kind == MetricKind.HISTOGRAM:
        if len(bounds) == 0:
            raise MetricsTextError(
                MetricsTextRefusal.BAD_BOUNDS,
                "bounds of " + name + ": a histogram needs at least one bound",
            )
        for i in range(len(bounds)):
            var bound = bounds[i]
            if isnan(bound) or isinf(bound) or (i > 0 and bound <= bounds[i - 1]):
                raise MetricsTextError(
                    MetricsTextRefusal.BAD_BOUNDS,
                    "bounds of "
                    + name
                    + " are not finite and strictly ascending",
                )
    if max_series < 1:
        raise MetricsTextError(
            MetricsTextRefusal.BAD_CAPACITY,
            "max_series of "
            + name
            + " is "
            + String(max_series)
            + "; it must be at least 1",
        )


def _is_name(text: String, colon: Bool) -> Bool:
    """Whether `text` is `[a-zA-Z_:][a-zA-Z0-9_:]*` (with `colon`) or
    `[a-zA-Z_][a-zA-Z0-9_]*` (without)."""
    var b = text.as_bytes()
    if len(b) == 0:
        return False
    for i in range(len(b)):
        var c = Int(b[i])
        var letter = (c >= 65 and c <= 90) or (c >= 97 and c <= 122)
        var digit = c >= 48 and c <= 57
        var allowed = letter or c == 95 or (colon and c == 58)
        if not allowed and not (digit and i > 0):
            return False
    return True


def _compare(a: List[String], b: List[String]) -> Int:
    """-1, 0 or 1 as the label values `a` sort before, with or after `b`:
    the first value that differs decides, in byte order. Both have the
    family's number of labels."""
    for i in range(len(a)):
        if a[i] < b[i]:
            return -1
        if a[i] != b[i]:
            return 1
    return 0
