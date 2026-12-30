# metrics

The metrics model for code that runs on a fixed set of worker threads.

- `MetricsSet` is one operator's registry of at most 8 counters, 4 times
  (nanosecond totals) and 4 gauges, each named by a compile-time string. Every
  metric keeps one slot per worker (up to 64), so a worker records without a
  lock: `inc_in_pipeline(n, worker_id=...)`. `reduce` folds the slots
  (counters and times sum, gauges take the maximum) into a `MetricsSnapshot`
  keyed by the name's FNV-1a id. A registration past capacity is refused and
  counted, never a crash.
- `HistogramValue` is a fixed-bucket distribution (bounds 0, 5, 10, 25, 50,
  75, 100, 250, 500, 750, 1000, then +Inf) with count, sum, min and max;
  bucket counts add, so per-worker values merge exactly.
- `Family` is a labelled metric family (a counter, a gauge, or a histogram
  over bucket bounds of its own) with a fixed bound of series set when it is
  made, and `render` appends it to a page in the Prometheus text format
  (`# HELP`, `# TYPE`, labels, `_bucket`, `_sum`, `_count`). A name the
  format cannot read, and a series past the bound, are refused by name.
- Attribute-set interning, per-worker series and histogram tables with a
  delta export sweep, and the EXPLAIN ANALYZE collector and text renderer.

It does not export anything over a network and holds no process-global
metric registry: the embedder constructs a `MetricsSet` and hands it on by
reference, and holds its `Family` values itself. `render` writes text into a
`String`; serving that page is the embedder's. The one piece of process-global state is the EXPLAIN ANALYZE
collector (`explain_analyze_collect`): a slot table plus an armed flag kept
in a small C file. It records only while a caller has armed it around one
query, and costs one relaxed atomic load per instrumented point otherwise.
`MetricsSet` is not movable (its slots hold atomics); put one behind an
`OwnedPointer` with `new_owned_metrics_set` to store it in a field.

There is no facade: import from the sub-modules (`metrics.metrics_set`,
`metrics.histogram`, `metrics.series_table`, `metrics.family`, and so on).

## Examples

Register metrics, record from two workers, and reduce:

```mojo module
from std.testing import assert_equal, assert_true, assert_false
from metrics.metrics_set import MAX_COUNTERS, MetricsSet


def main() raises:
    var ms = MetricsSet()
    assert_true(ms.register_counter["rows_consumed"]())
    assert_true(ms.register_time["elapsed_compute"]())
    assert_true(ms.register_gauge["peak_groups"]())
    assert_false(ms.register_counter["rows_consumed"]())  # already registered

    ms.counter["rows_consumed"]().inc_in_pipeline(Int64(5), worker_id=0)
    ms.counter["rows_consumed"]().inc_in_pipeline(Int64(7), worker_id=3)
    ms.time["elapsed_compute"]().record_ns_in_pipeline(Int64(1_500), worker_id=0)
    ms.gauge["peak_groups"]().set_in_pipeline(Int64(40), worker_id=0)
    ms.gauge["peak_groups"]().set_in_pipeline(Int64(99), worker_id=1)

    assert_equal(ms.counter["rows_consumed"]().reduce(), 12)  # sum of worker slots
    assert_equal(ms.gauge["peak_groups"]().reduce(), 99)      # max of worker slots
    var snapshot = ms.reduce()
    assert_equal(snapshot.count(), 3)
    assert_equal(ms.num_counters(), 1)
    assert_equal(MAX_COUNTERS, 8)
```

A registration past capacity is refused and counted:

```mojo module
from std.testing import assert_equal, assert_true, assert_false
from metrics.metrics_set import MetricsSet


def main() raises:
    var ms = MetricsSet()
    assert_true(ms.register_gauge["g0"]())
    assert_true(ms.register_gauge["g1"]())
    assert_true(ms.register_gauge["g2"]())
    assert_true(ms.register_gauge["g3"]())
    assert_false(ms.register_gauge["g4"]())  # 4 gauges at most
    assert_equal(ms.num_gauges(), 4)
    assert_equal(ms.num_dropped_registrations(), 1)
```

A histogram per worker, merged:

```mojo module
from std.testing import assert_equal
from metrics.histogram import HISTOGRAM_BOUNDS, HistogramValue, histogram_bound
from metrics.histogram import histogram_bucket_index


def main() raises:
    var w0 = HistogramValue()
    w0.record(3)
    w0.record(40)
    var w1 = HistogramValue()
    w1.record(2_000)  # above the last bound: the +Inf bucket
    w0.merge(w1)

    assert_equal(w0.count, 3)
    assert_equal(w0.sum, 2_043)
    assert_equal(w0.min, 3)
    assert_equal(w0.max, 2_000)
    assert_equal(histogram_bucket_index(3), 1)  # 3 <= 5
    assert_equal(histogram_bound(1), 5)
    assert_equal(w0.buckets[1], 1)
    assert_equal(w0.buckets[histogram_bucket_index(40)], 1)  # 40 <= 50
    assert_equal(w0.buckets[HISTOGRAM_BOUNDS], 1)  # +Inf
```

A labelled histogram with its own bounds, rendered as a text page. Label
values are escaped; numbers are written as the format reads them:

```mojo module
from std.testing import assert_equal, assert_true
from metrics.family import Family, SeriesId
from metrics.text_format import MetricKind, MetricsTextError, MetricsTextRefusal
from metrics.text_format import escape_help, escape_label_value, format_sample_value


def main() raises:
    var reads = Family.histogram(
        "demo_read_seconds", "Seconds per read.", ["class"], [0.25, 1.0], 4
    )
    var hot: SeriesId = reads.series(['hot "a"'])
    reads.observe(hot, 0.25)  # at a bound: that bound's bucket
    reads.observe(hot, 2.0)  # above every bound: only +Inf
    var requests = Family.counter("demo_requests_total", "Requests.", List[String](), 1)
    var total = requests.series(List[String]())
    requests.inc(total, 3)
    assert_equal(requests.series_count(), 1)
    # `Family(kind, ...)` checks as the named makers do; a gauge's bounds are unused.
    var depth = Family(MetricKind.GAUGE, "demo_queue_depth", "Queue depth.", List[String](), List[Float64](), 1)
    var d = depth.series(List[String]())
    depth.set(d, 5.0)
    depth.add(d, -1.5)

    var page = String()
    reads.render(page)
    requests.render(page)
    depth.render(page)
    assert_equal(
        page,
        "# HELP demo_read_seconds Seconds per read.\n"
        "# TYPE demo_read_seconds histogram\n"
        'demo_read_seconds_bucket{class="hot \\"a\\"",le="0.25"} 1\n'
        'demo_read_seconds_bucket{class="hot \\"a\\"",le="1"} 1\n'
        'demo_read_seconds_bucket{class="hot \\"a\\"",le="+Inf"} 2\n'
        'demo_read_seconds_sum{class="hot \\"a\\""} 2.25\n'
        'demo_read_seconds_count{class="hot \\"a\\""} 2\n'
        "# HELP demo_requests_total Requests.\n"
        "# TYPE demo_requests_total counter\n"
        "demo_requests_total 3\n"
        "# HELP demo_queue_depth Queue depth.\n"
        "# TYPE demo_queue_depth gauge\n"
        "demo_queue_depth 3.5\n",
    )
    assert_equal(escape_label_value('say "hi"'), 'say \\"hi\\"')
    assert_equal(escape_help("two\nlines"), "two\\nlines")
    assert_equal(format_sample_value(1.0e-7), "0.0000001")
    assert_equal(String(MetricKind.COUNTER), "counter")
    assert_equal(String(MetricKind.GAUGE), "gauge")
    assert_equal(String(MetricKind.HISTOGRAM), "histogram")

    # A wrong number of label values, and a name the format cannot read, are
    # refused by name.
    var refusal = MetricsTextRefusal.WRONG_KIND
    try:
        _ = requests.series(["unexpected"])
    except e:
        refusal = e.refusal
    assert_true(refusal == MetricsTextRefusal.LABEL_COUNT)
    var message = String()
    try:
        _ = Family.counter("bad-name", "h", List[String](), 1)
    except e:
        var err: MetricsTextError = e.copy()
        refusal = err.refusal
        message = err.message
    assert_true(refusal == MetricsTextRefusal.BAD_METRIC_NAME)
    assert_equal(message, 'metric name "bad-name" is not [a-zA-Z_:][a-zA-Z0-9_:]*')
```

EXPLAIN ANALYZE collection is armed around one query; the armed flag lives
in this package's C (`native/komira_metrics_ea_flag.c`), so this example
calls the package's shared library when it runs from an installed package:

```mojo module
from std.testing import assert_equal, assert_true, assert_false
from metrics.explain_analyze_collect import EA_F_CALLS, EA_F_ROWS, EA_SORT
from metrics.explain_analyze_collect import ea_arm, ea_armed, ea_disarm, ea_record, ea_reset, ea_slot


def main() raises:
    ea_reset()
    assert_false(ea_armed())
    ea_arm()
    assert_true(ea_armed())
    if ea_armed():  # every recording site checks the flag first
        ea_record(EA_SORT, rows=10, elapsed_ns=1_000)
    ea_disarm()
    assert_false(ea_armed())
    assert_equal(ea_slot(EA_SORT, EA_F_CALLS), 1)
    assert_equal(ea_slot(EA_SORT, EA_F_ROWS), 10)
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `metrics`, version 0.1.0
(`mopm.toml`). The library is `src/metrics/`, its tests are `tests/`. It depends on five sibling packages
(`[dependencies]` of `mopm.toml`, each `{ path = "../<name>", version = "0.1" }`): `atomic_alias`,
`clock`, `containers`, `hashing` and `name_registry`. `containers` and
`name_registry` have dependencies of their own, so `mopm.lock` lists the whole closure, direct and transitive,
while the `.conda` of this package records only the five direct ones (`mojo-komira-ai.<name> >=0.1,<0.2`) and holds none of
their files. `fork_join`, which the tests use to fork real threads, is under `[dev-dependencies]`: it reaches
the tests, never `:lib` or a consumer. The C file `native/komira_metrics_ea_flag.c` is a native library of the
package, `[native.komira_metrics_ea_flag]` in `mopm.toml`: `mojo_package` compiles it into
`libkomira_metrics_ea_flag.a`, links it into the tests of this package and of every package that depends on it,
and packs it into the `.conda` under `lib/`. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies, the native library, where the library and its tests are |
| `mopm.lock` | the toolchain pins and every path dependency of the closure (no registry is reached: all are siblings) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses (written by hand) |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure; `:coverage_floor` fails when either falls below |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the siblings; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a
test, the C file, a manifest of this package or of a sibling, or `mopm.lock`, run `buildrules mojo sync` with the
workspaces of the five direct dependencies staged, commit what it writes, and build `komira//src/metrics:lib`
on the farm.

`:conda` is the `.conda` of the mopm package (`mojo-komira-ai.metrics-0.1.0-mojo1.3.0_0.conda`): the `.mojoc` and
`lib/libkomira_metrics_ea_flag.a`. `:metrics` is `:lib` as komira's Mojo rules take it
(`mojo_adopted_library`): its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses
a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above
(`[tests][readme]`) against `:lib` and the archive. The shared library `libkomira_metrics_native.so.1`
(`:komira_metrics_native`) is the release set's packaging of the same C file.
