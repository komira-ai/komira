# =============================================================================
# test_family_refusals.mojo — what a family refuses, and its fixed bound
# =============================================================================
#
# A family is checked once, when it is made: a name or a label name the text
# format cannot read, a label a histogram reserves, a repeated label, bounds
# that are empty, not finite or not strictly ascending, a series bound below
# one. Each is refused by name. After that, a family never holds more series
# than the bound it was made with: one more is refused, the ones it has keep
# working, and the page lists exactly those. A call of the wrong kind, a wrong
# number of label values and a series the family does not have are refused
# too.
#
# Catches: a page a scrape cannot parse because a name was let through; a
# histogram whose own `le` label collides with the bucket label; buckets
# rendered out of order; a family that grows past its bound; a counter moved
# down through a gauge call; a series of one family written through another.
# =============================================================================

from std.math import inf, nan
from std.testing import TestSuite, assert_equal, assert_true

from metrics.family import Family, SeriesId
from metrics.text_format import MetricKind, MetricsTextError, MetricsTextRefusal


def _counter_refusal(
    name: String, var labels: List[String], max_series: Int = 1
) -> MetricsTextError:
    try:
        _ = Family.counter(name, "h", labels^, max_series)
    except e:
        return e.copy()
    return MetricsTextError(MetricsTextRefusal.WRONG_KIND, "accepted")


def _histogram_refusal(
    var labels: List[String], var bounds: List[Float64]
) -> MetricsTextError:
    try:
        _ = Family.histogram("demo", "h", labels^, bounds^, 1)
    except e:
        return e.copy()
    return MetricsTextError(MetricsTextRefusal.WRONG_KIND, "accepted")


def _assert_refused(
    err: MetricsTextError, refusal: StaticString, message: String
) raises:
    assert_equal(String(err.refusal), String(refusal), message)
    assert_equal(err.message, message)


def test_a_metric_name_the_format_cannot_read_is_refused() raises:
    """A name is `[a-zA-Z_:][a-zA-Z0-9_:]*`: empty, a leading digit, or any
    other byte is refused; letters, digits, `_` and `:` are accepted."""
    _assert_refused(
        _counter_refusal("", List[String]()),
        "BAD_METRIC_NAME",
        'metric name "" is not [a-zA-Z_:][a-zA-Z0-9_:]*',
    )
    _assert_refused(
        _counter_refusal("1abc", List[String]()),
        "BAD_METRIC_NAME",
        'metric name "1abc" is not [a-zA-Z_:][a-zA-Z0-9_:]*',
    )
    _assert_refused(
        _counter_refusal("a-b", List[String]()),
        "BAD_METRIC_NAME",
        'metric name "a-b" is not [a-zA-Z_:][a-zA-Z0-9_:]*',
    )
    _assert_refused(
        _counter_refusal("a b", List[String]()),
        "BAD_METRIC_NAME",
        'metric name "a b" is not [a-zA-Z_:][a-zA-Z0-9_:]*',
    )
    var ok = Family.counter(":Az_09:z", "h", List[String](), 1)
    _ = ok.series(List[String]())
    var page = String()
    ok.render(page)
    assert_equal(
        page, "# HELP :Az_09:z h\n# TYPE :Az_09:z counter\n:Az_09:z 0\n"
    )


def test_a_label_name_the_format_cannot_read_is_refused() raises:
    """A label name is `[a-zA-Z_][a-zA-Z0-9_]*` (no `:`), and one that starts
    with `__` is reserved."""
    _assert_refused(
        _counter_refusal("demo", [""]),
        "BAD_LABEL_NAME",
        'label name "" of demo is not [a-zA-Z_][a-zA-Z0-9_]*',
    )
    _assert_refused(
        _counter_refusal("demo", ["9x"]),
        "BAD_LABEL_NAME",
        'label name "9x" of demo is not [a-zA-Z_][a-zA-Z0-9_]*',
    )
    _assert_refused(
        _counter_refusal("demo", ["ok", "a:b"]),
        "BAD_LABEL_NAME",
        'label name "a:b" of demo is not [a-zA-Z_][a-zA-Z0-9_]*',
    )
    _assert_refused(
        _counter_refusal("demo", ["__name__"]),
        "RESERVED_LABEL_NAME",
        'label name "__name__" of demo is reserved',
    )
    # One underscore, and `le` outside a histogram, are ordinary names.
    var ok = Family.counter("demo", "h", ["_a", "Z9", "le"], 1)
    _ = ok.series(["1", "2", "3"])
    var page = String()
    ok.render(page)
    assert_equal(
        page,
        "# HELP demo h\n# TYPE demo counter\n"
        'demo{_a="1",Z9="2",le="3"} 0\n',
    )


def test_a_repeated_label_name_is_refused() raises:
    _assert_refused(
        _counter_refusal("demo", ["a", "b", "a"]),
        "DUPLICATE_LABEL_NAME",
        'label name "a" of demo appears twice',
    )


def test_a_histogram_refuses_the_le_label() raises:
    """`le` is the label of a histogram's buckets, so a histogram may not
    name it itself."""
    _assert_refused(
        _histogram_refusal(["class", "le"], [1.0]),
        "RESERVED_LABEL_NAME",
        'label name "le" of demo is reserved for the buckets of a histogram',
    )


def test_bounds_must_be_finite_strictly_ascending_and_not_empty() raises:
    _assert_refused(
        _histogram_refusal(List[String](), List[Float64]()),
        "BAD_BOUNDS",
        "bounds of demo: a histogram needs at least one bound",
    )
    comptime ASCENDING = "bounds of demo are not finite and strictly ascending"
    _assert_refused(
        _histogram_refusal(List[String](), [1.0, 1.0]), "BAD_BOUNDS", ASCENDING
    )
    _assert_refused(
        _histogram_refusal(List[String](), [2.0, 1.0]), "BAD_BOUNDS", ASCENDING
    )
    _assert_refused(
        _histogram_refusal(List[String](), [1.0, nan[DType.float64]()]),
        "BAD_BOUNDS",
        ASCENDING,
    )
    _assert_refused(
        _histogram_refusal(List[String](), [nan[DType.float64](), 1.0]),
        "BAD_BOUNDS",
        ASCENDING,
    )
    _assert_refused(
        _histogram_refusal(List[String](), [1.0, inf[DType.float64]()]),
        "BAD_BOUNDS",
        ASCENDING,
    )
    _assert_refused(
        _histogram_refusal(List[String](), [-inf[DType.float64](), 1.0]),
        "BAD_BOUNDS",
        ASCENDING,
    )
    # Negative and fractional bounds are accepted.
    var h = Family.histogram("h", "x", List[String](), [-1.0, 0.0, 0.5], 1)
    var s = h.series(List[String]())
    h.observe(s, -1.0)
    var page = String()
    h.render(page)
    assert_equal(
        page,
        "# HELP h x\n# TYPE h histogram\n"
        'h_bucket{le="-1"} 1\n'
        'h_bucket{le="0"} 1\n'
        'h_bucket{le="0.5"} 1\n'
        'h_bucket{le="+Inf"} 1\n'
        "h_sum -1\n"
        "h_count 1\n",
    )


def test_a_series_bound_below_one_is_refused() raises:
    _assert_refused(
        _counter_refusal("demo", List[String](), 0),
        "BAD_CAPACITY",
        "max_series of demo is 0; it must be at least 1",
    )
    _assert_refused(
        _counter_refusal("demo", List[String](), -3),
        "BAD_CAPACITY",
        "max_series of demo is -3; it must be at least 1",
    )


def test_a_family_never_holds_more_series_than_its_bound() raises:
    """With its bound reached, a new series is refused, the ones it has are
    still found and still count, and the page lists exactly those."""
    var c = Family.counter("demo", "h", ["k"], 2)
    var a = c.series(["a"])
    var b = c.series(["b"])
    var err = MetricsTextError(MetricsTextRefusal.WRONG_KIND, "accepted")
    try:
        _ = c.series(["c"])
    except e:
        err = e.copy()
    _assert_refused(err, "SERIES_FULL", "demo holds its 2 series already")
    assert_equal(c.series_count(), 2)
    assert_true(c.series(["a"]) == a)
    c.inc(b, 3)
    var page = String()
    c.render(page)
    assert_equal(
        page,
        "# HELP demo h\n# TYPE demo counter\n"
        'demo{k="a"} 0\n'
        'demo{k="b"} 3\n',
    )


def test_a_wrong_number_of_label_values_is_refused() raises:
    var c = Family.counter("demo", "h", ["a", "b"], 2)
    var err = MetricsTextError(MetricsTextRefusal.WRONG_KIND, "accepted")
    try:
        _ = c.series(["x"])
    except e:
        err = e.copy()
    _assert_refused(err, "LABEL_COUNT", "demo takes 2 label values, given 1")
    try:
        _ = c.series(["x", "y", "z"])
    except e:
        err = e.copy()
    _assert_refused(err, "LABEL_COUNT", "demo takes 2 label values, given 3")
    assert_equal(c.series_count(), 0)


def _call_refusal(mut f: Family, call: Int, id: SeriesId) -> MetricsTextError:
    try:
        if call == 0:
            f.inc(id)
        elif call == 1:
            f.set(id, 1.0)
        elif call == 2:
            f.add(id, 1.0)
        else:
            f.observe(id, 1.0)
    except e:
        return e.copy()
    return MetricsTextError(MetricsTextRefusal.WRONG_KIND, "accepted")


def test_a_call_for_another_kind_is_refused() raises:
    """`inc` is a counter's, `set` and `add` a gauge's, `observe` a
    histogram's; each other call is refused and changes nothing."""
    var c = Family.counter("c", "h", List[String](), 1)
    var cs = c.series(List[String]())
    var g = Family.gauge("g", "h", List[String](), 1)
    var gs = g.series(List[String]())
    var h = Family.histogram("h", "h", List[String](), [1.0], 1)
    var hs = h.series(List[String]())
    _assert_refused(
        _call_refusal(c, 1, cs), "WRONG_KIND", "c is a counter; set is for a gauge"
    )
    _assert_refused(
        _call_refusal(c, 2, cs), "WRONG_KIND", "c is a counter; add is for a gauge"
    )
    _assert_refused(
        _call_refusal(c, 3, cs),
        "WRONG_KIND",
        "c is a counter; observe is for a histogram",
    )
    _assert_refused(
        _call_refusal(g, 0, gs), "WRONG_KIND", "g is a gauge; inc is for a counter"
    )
    _assert_refused(
        _call_refusal(g, 3, gs),
        "WRONG_KIND",
        "g is a gauge; observe is for a histogram",
    )
    _assert_refused(
        _call_refusal(h, 0, hs),
        "WRONG_KIND",
        "h is a histogram; inc is for a counter",
    )
    _assert_refused(
        _call_refusal(h, 1, hs),
        "WRONG_KIND",
        "h is a histogram; set is for a gauge",
    )
    _assert_refused(
        _call_refusal(h, 2, hs),
        "WRONG_KIND",
        "h is a histogram; add is for a gauge",
    )
    var page = String()
    c.render(page)
    g.render(page)
    h.render(page)
    assert_equal(
        page,
        "# HELP c h\n# TYPE c counter\nc 0\n"
        "# HELP g h\n# TYPE g gauge\ng 0\n"
        "# HELP h h\n# TYPE h histogram\n"
        'h_bucket{le="1"} 0\nh_bucket{le="+Inf"} 0\nh_sum 0\nh_count 0\n',
    )


def test_a_series_of_another_family_is_refused() raises:
    """An id another family gave is refused by each call, even when this
    family has a series at the same index, and that series does not move."""
    var a = Family.counter("a_total", "h", ["k"], 1)
    var b = Family.counter("b_total", "h", ["k"], 1)
    var from_a = a.series(["x"])
    _ = b.series(["x"])
    _assert_refused(
        _call_refusal(b, 0, from_a),
        "UNKNOWN_SERIES",
        "b_total did not give series 0",
    )
    var g = Family.gauge("g", "h", ["k"], 1)
    _ = g.series(["x"])
    _assert_refused(
        _call_refusal(g, 1, from_a), "UNKNOWN_SERIES", "g did not give series 0"
    )
    _assert_refused(
        _call_refusal(g, 2, from_a), "UNKNOWN_SERIES", "g did not give series 0"
    )
    var h = Family.histogram("h", "h", ["k"], [1.0], 1)
    _ = h.series(["x"])
    _assert_refused(
        _call_refusal(h, 3, from_a), "UNKNOWN_SERIES", "h did not give series 0"
    )
    var page = String()
    b.render(page)
    assert_equal(
        page, '# HELP b_total h\n# TYPE b_total counter\nb_total{k="x"} 0\n'
    )


def test_an_id_outside_the_family_series_is_refused() raises:
    """An index past the last series, or below zero, is refused, not read
    from another slot or from the end."""
    var c = Family.counter("small", "h", ["k"], 3)
    var real = c.series(["a"])
    _assert_refused(
        _call_refusal(c, 0, SeriesId(real._family, 2)),
        "UNKNOWN_SERIES",
        "small has no series 2",
    )
    _assert_refused(
        _call_refusal(c, 0, SeriesId(real._family, -1)),
        "UNKNOWN_SERIES",
        "small has no series -1",
    )


def test_the_constructor_checks_what_the_named_makers_check() raises:
    """`Family(kind, ...)` refuses as `counter`, `gauge` and `histogram` do,
    so no family skips the checks."""
    var err = MetricsTextError(MetricsTextRefusal.WRONG_KIND, "accepted")
    try:
        _ = Family(
            MetricKind.HISTOGRAM, "demo", "h", List[String](), List[Float64](), 1
        )
    except e:
        err = e.copy()
    _assert_refused(
        err, "BAD_BOUNDS", "bounds of demo: a histogram needs at least one bound"
    )
    try:
        _ = Family(MetricKind.GAUGE, "demo", "h", List[String](), [1.0], 0)
    except e:
        err = e.copy()
    _assert_refused(
        err, "BAD_CAPACITY", "max_series of demo is 0; it must be at least 1"
    )
    # A gauge made directly is a gauge; bounds given to it are not read.
    var g = Family(MetricKind.GAUGE, "g", "h", List[String](), [1.0], 1)
    var s = g.series(List[String]())
    g.set(s, 2.0)
    var page = String()
    g.render(page)
    assert_equal(page, "# HELP g h\n# TYPE g gauge\ng 2\n")


def test_each_refusal_writes_its_name() raises:
    """The refusal kinds write the names the cases above compare."""
    assert_equal(String(MetricsTextRefusal.BAD_METRIC_NAME), "BAD_METRIC_NAME")
    assert_equal(String(MetricsTextRefusal.BAD_LABEL_NAME), "BAD_LABEL_NAME")
    assert_equal(
        String(MetricsTextRefusal.RESERVED_LABEL_NAME), "RESERVED_LABEL_NAME"
    )
    assert_equal(
        String(MetricsTextRefusal.DUPLICATE_LABEL_NAME), "DUPLICATE_LABEL_NAME"
    )
    assert_equal(String(MetricsTextRefusal.BAD_BOUNDS), "BAD_BOUNDS")
    assert_equal(String(MetricsTextRefusal.BAD_CAPACITY), "BAD_CAPACITY")
    assert_equal(String(MetricsTextRefusal.LABEL_COUNT), "LABEL_COUNT")
    assert_equal(String(MetricsTextRefusal.SERIES_FULL), "SERIES_FULL")
    assert_equal(String(MetricsTextRefusal.WRONG_KIND), "WRONG_KIND")
    assert_equal(String(MetricsTextRefusal.UNKNOWN_SERIES), "UNKNOWN_SERIES")
    assert_true(MetricsTextRefusal.SERIES_FULL != MetricsTextRefusal.LABEL_COUNT)
    assert_true(MetricsTextRefusal.SERIES_FULL == MetricsTextRefusal.SERIES_FULL)
    var err = MetricsTextError(MetricsTextRefusal.SERIES_FULL, "the message")
    assert_equal(String(err), "the message")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
