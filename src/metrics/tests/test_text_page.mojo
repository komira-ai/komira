# =============================================================================
# test_text_page.mojo — the Prometheus text page of labelled families
# =============================================================================
#
# What a scrape reads: the `# HELP` and `# TYPE` lines, one sample line per
# series (a histogram's cumulative `_bucket` lines, its `_sum` and `_count`),
# label values escaped, and each number in the form the text format reads.
# The golden page holds every kind at once; the cases after it each pin one
# rule of the page on its own.
#
# Catches: a label value or a help text written unescaped; buckets that are
# not cumulative, an observation at a bound counted in the bucket above, a
# count that differs from the `+Inf` bucket; a NaN observation counted; one
# family's bounds rendered for another; series in the order they were made
# rather than by their label values; a number written as `1.0`, `1e-07`,
# `inf` or `nan`.
# =============================================================================

from std.math import inf, nan
from std.testing import TestSuite, assert_equal, assert_true

from metrics.family import Family
from metrics.text_format import (
    escape_help,
    escape_label_value,
    format_sample_value,
)


comptime GOLDEN_PAGE = (
    "# HELP demo_requests_total Requests answered.\n"
    "# TYPE demo_requests_total counter\n"
    'demo_requests_total{method="GET",code="200"} 3\n'
    'demo_requests_total{method="PUT",code="503"} 1\n'
    "# HELP demo_build_info Built from C:\\\\demo\\none series per build.\n"
    "# TYPE demo_build_info gauge\n"
    'demo_build_info{version="1.0 \\"beta\\""} 1\n'
    "# HELP demo_temperature_ratio A ratio.\n"
    "# TYPE demo_temperature_ratio gauge\n"
    "demo_temperature_ratio -0.25\n"
    "# HELP demo_read_seconds Seconds per read.\n"
    "# TYPE demo_read_seconds histogram\n"
    'demo_read_seconds_bucket{class="hot",le="0.25"} 1\n'
    'demo_read_seconds_bucket{class="hot",le="0.5"} 1\n'
    'demo_read_seconds_bucket{class="hot",le="1"} 2\n'
    'demo_read_seconds_bucket{class="hot",le="2.5"} 2\n'
    'demo_read_seconds_bucket{class="hot",le="+Inf"} 3\n'
    'demo_read_seconds_sum{class="hot"} 5\n'
    'demo_read_seconds_count{class="hot"} 3\n'
    "# HELP demo_batch_records Records per batch.\n"
    "# TYPE demo_batch_records histogram\n"
    'demo_batch_records_bucket{le="1"} 0\n'
    'demo_batch_records_bucket{le="8"} 1\n'
    'demo_batch_records_bucket{le="+Inf"} 1\n'
    "demo_batch_records_sum 8\n"
    "demo_batch_records_count 1\n"
    "# HELP demo_unused_total Never counted.\n"
    "# TYPE demo_unused_total counter\n"
)


def test_golden_text_page() raises:
    """Every kind on one page, rendered family after family, equals the golden
    text byte for byte."""
    var requests = Family.counter(
        "demo_requests_total", "Requests answered.", ["method", "code"], 4
    )
    # Made out of order: the page lists series by their label values.
    var put = requests.series(["PUT", "503"])
    var get = requests.series(["GET", "200"])
    requests.inc(get)
    requests.inc(put)
    requests.inc(get, 2)

    var build = Family.gauge(
        "demo_build_info",
        "Built from C:\\demo\none series per build.",
        ["version"],
        1,
    )
    var beta = build.series(['1.0 "beta"'])
    build.set(beta, 1.0)

    var ratio = Family.gauge(
        "demo_temperature_ratio", "A ratio.", List[String](), 1
    )
    var only = ratio.series(List[String]())
    ratio.set(only, 0.25)
    ratio.add(only, -0.5)

    var reads = Family.histogram(
        "demo_read_seconds",
        "Seconds per read.",
        ["class"],
        [0.25, 0.5, 1.0, 2.5],
        2,
    )
    var hot = reads.series(["hot"])
    reads.observe(hot, 0.25)  # at a bound: that bound's bucket
    reads.observe(hot, 0.75)  # between bounds: the next bound's bucket
    reads.observe(hot, 4.0)  # above every bound: only +Inf
    reads.observe(hot, nan[DType.float64]())  # not counted

    var batches = Family.histogram(
        "demo_batch_records",
        "Records per batch.",
        List[String](),
        [1.0, 8.0],
        1,
    )
    var batch = batches.series(List[String]())
    batches.observe(batch, 8.0)

    var unused = Family.counter(
        "demo_unused_total", "Never counted.", ["x"], 1
    )

    var page = String()
    requests.render(page)
    build.render(page)
    ratio.render(page)
    reads.render(page)
    batches.render(page)
    unused.render(page)
    assert_equal(page, GOLDEN_PAGE)


def test_a_label_value_with_a_quote_is_escaped() raises:
    """A quote in a label value is written `\\"`, so the value ends where the
    text format reads its end."""
    var g = Family.gauge("g", "h", ["path"], 1)
    var said = g.series(['say "hi"'])
    g.set(said, 1.0)
    var page = String()
    g.render(page)
    assert_equal(page, '# HELP g h\n# TYPE g gauge\ng{path="say \\"hi\\""} 1\n')


def test_a_backslash_and_a_newline_in_a_label_value_are_escaped() raises:
    """A backslash is written `\\\\` and a newline `\\n`; other text, UTF-8
    included, is written as it is."""
    assert_equal(escape_label_value("a\\b\nc"), "a\\\\b\\nc")
    assert_equal(escape_label_value('"'), '\\"')
    assert_equal(escape_label_value("é ok"), "é ok")
    assert_equal(escape_label_value(""), "")
    var g = Family.counter("c_total", "h", ["k"], 1)
    var odd = g.series(["a\\b\nc"])
    g.inc(odd)
    var page = String()
    g.render(page)
    assert_equal(
        page, '# HELP c_total h\n# TYPE c_total counter\nc_total{k="a\\\\b\\nc"} 1\n'
    )


def test_help_escapes_a_backslash_and_a_newline_and_keeps_a_quote() raises:
    """The text format escapes `\\` and a newline in help, and not a quote."""
    assert_equal(escape_help('a\\b\n"c"'), 'a\\\\b\\n"c"')
    assert_equal(escape_help(""), "")


def test_sample_values_use_the_forms_the_text_format_reads() raises:
    """Integral values have no `.0`; others are the shortest decimal that reads
    back as the same value, with no exponent; NaN and the infinities have the
    text format's own spelling."""
    assert_equal(format_sample_value(0.0), "0")
    assert_equal(format_sample_value(-Float64(0.0)), "-0")
    assert_equal(format_sample_value(1.0), "1")
    assert_equal(format_sample_value(-3.0), "-3")
    assert_equal(format_sample_value(5004.0), "5004")
    assert_equal(format_sample_value(0.25), "0.25")
    assert_equal(format_sample_value(0.1), "0.1")
    assert_equal(format_sample_value(-0.005), "-0.005")
    assert_equal(format_sample_value(123456.789), "123456.789")
    assert_equal(format_sample_value(1.0e-7), "0.0000001")
    assert_equal(format_sample_value(1.5e-7), "0.00000015")
    assert_equal(format_sample_value(1.0e16), "10000000000000000")
    assert_equal(format_sample_value(1.5e21), "1500000000000000000000")
    assert_equal(format_sample_value(-2.5e20), "-250000000000000000000")
    assert_equal(format_sample_value(nan[DType.float64]()), "NaN")
    assert_equal(format_sample_value(inf[DType.float64]()), "+Inf")
    assert_equal(format_sample_value(-inf[DType.float64]()), "-Inf")


def test_each_histogram_renders_its_own_bounds() raises:
    """Two histograms with different bounds each write their own `le` values,
    in ascending order, and `+Inf` last."""
    var a = Family.histogram("a", "h", List[String](), [0.001, 0.01], 1)
    var b = Family.histogram("b", "h", List[String](), [1.0, 2.0, 4.0], 1)
    _ = a.series(List[String]())
    _ = b.series(List[String]())
    var page = String()
    a.render(page)
    b.render(page)
    assert_equal(
        page,
        "# HELP a h\n# TYPE a histogram\n"
        'a_bucket{le="0.001"} 0\n'
        'a_bucket{le="0.01"} 0\n'
        'a_bucket{le="+Inf"} 0\n'
        "a_sum 0\n"
        "a_count 0\n"
        "# HELP b h\n# TYPE b histogram\n"
        'b_bucket{le="1"} 0\n'
        'b_bucket{le="2"} 0\n'
        'b_bucket{le="4"} 0\n'
        'b_bucket{le="+Inf"} 0\n'
        "b_sum 0\n"
        "b_count 0\n",
    )


def test_histogram_buckets_hold_each_edge() raises:
    """At a bound: that bucket. Just above it: the next. Below the first bound
    and at minus infinity: the first. Plus infinity: only `+Inf`, and the sum
    becomes `+Inf`. The count is the `+Inf` bucket's."""
    var h = Family.histogram("h", "x", List[String](), [1.0, 2.0], 1)
    var s = h.series(List[String]())
    h.observe(s, 1.0)
    h.observe(s, 1.0000001)
    h.observe(s, -5.0)
    h.observe(s, -inf[DType.float64]())
    h.observe(s, 2.0)
    var page = String()
    h.render(page)
    assert_equal(
        page,
        "# HELP h x\n# TYPE h histogram\n"
        'h_bucket{le="1"} 3\n'
        'h_bucket{le="2"} 5\n'
        'h_bucket{le="+Inf"} 5\n'
        "h_sum -Inf\n"
        "h_count 5\n",
    )
    var g = Family.histogram("g", "x", ["k"], [1.0], 1)
    var t = g.series(["v"])
    g.observe(t, inf[DType.float64]())
    g.observe(t, nan[DType.float64]())
    var page2 = String()
    g.render(page2)
    assert_equal(
        page2,
        "# HELP g x\n# TYPE g histogram\n"
        'g_bucket{k="v",le="1"} 0\n'
        'g_bucket{k="v",le="+Inf"} 1\n'
        'g_sum{k="v"} +Inf\n'
        'g_count{k="v"} 1\n',
    )


def test_series_render_in_label_value_order() raises:
    """Series are listed by their label values, the first label first, byte
    order, whatever order they were made in."""
    var c = Family.counter("c_total", "h", ["a", "b"], 5)
    _ = c.series(["y", "1"])
    _ = c.series(["x", "2"])
    _ = c.series(["y", "0"])
    _ = c.series(["X", "9"])
    _ = c.series(["x", "10"])
    var page = String()
    c.render(page)
    assert_equal(
        page,
        "# HELP c_total h\n# TYPE c_total counter\n"
        'c_total{a="X",b="9"} 0\n'
        'c_total{a="x",b="10"} 0\n'
        'c_total{a="x",b="2"} 0\n'
        'c_total{a="y",b="0"} 0\n'
        'c_total{a="y",b="1"} 0\n',
    )


def test_a_series_is_found_again_by_its_label_values() raises:
    """Asking again for the same label values gives the same series: the
    counts add up on one line, and no second series is made."""
    var c = Family.counter("c_total", "h", ["a"], 2)
    var first = c.series(["v"])
    c.inc(first, 4)
    var again = c.series(["v"])
    assert_true(again == first)
    c.inc(again)
    assert_equal(c.series_count(), 1)
    var page = String()
    c.render(page)
    assert_equal(
        page, '# HELP c_total h\n# TYPE c_total counter\nc_total{a="v"} 5\n'
    )


def test_gauge_set_and_add_move_the_value_both_ways() raises:
    """`set` replaces the value; `add` moves it up or down from there; a new
    series starts at zero."""
    var g = Family.gauge("g", "h", ["k"], 2)
    var s = g.series(["a"])
    var t = g.series(["b"])
    g.add(s, 2.5)
    g.add(s, -4.0)
    g.set(t, 7.0)
    g.set(t, 3.0)
    var page = String()
    g.render(page)
    assert_equal(
        page, '# HELP g h\n# TYPE g gauge\ng{k="a"} -1.5\ng{k="b"} 3\n'
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
