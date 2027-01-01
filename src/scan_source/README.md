# scan_source

What a scan is: SourceLike, ScanBinding identity, scan params, per-format source descriptors, pushdown gate, Sink trait, in-memory registry.

## Examples

Every `ScanRegistry` takes a process-unique, nonzero epoch from a counter in
this package's C (`native/komira_scan_source_inmem_id.c`), so a handle minted
by one registry is never valid in another; the unbound registry has none:

```mojo module
from std.testing import assert_true, assert_false
from scan_source.scan_binding import SCAN_EPOCH_NONE
from scan_source.scan_registry import ScanRegistry


def main() raises:
    var first = ScanRegistry()
    var second = ScanRegistry()
    assert_true(first.epoch() != SCAN_EPOCH_NONE)
    assert_true(second.epoch() > first.epoch())  # strictly increasing
    assert_false(first.is_bound(0, 0))  # a live registry that holds nothing yet
    assert_true(ScanRegistry(unbound=True).epoch() == SCAN_EPOCH_NONE)
```

A `ScanBinding` of a database source carries the name of the credential its
session sealed, `credential` (empty for a source that needs none). The name is
part of the binding's identity and text only when it is not empty, so two users
of one location never share a cached plan and a binding without one keeps its
id:

```mojo module
from std.testing import assert_equal, assert_true
from arrow.schema import SchemaBuilder
from scan_source.pushdown_gate import PushdownGate
from scan_source.scan_binding import ScanBinding, scan_kind_id
from scan_source.scan_params import ScanParams


def binding(credential: String) raises -> ScanBinding:
    var sb = SchemaBuilder()
    return ScanBinding(
        kind_id=scan_kind_id("komira.postgres.table"),
        kind_name="komira.postgres.table",
        name="postgres://db.example.com:5432/d table=public.t",
        params=ScanParams(),
        schema=sb.build(),
        fingerprint=UInt64(7),
        structural_id=UInt64(7),
        gate=PushdownGate.reject_all(),
        credential=credential.copy(),
    )


def main() raises:
    var none = binding("")
    var named = binding("uri.0123456789abcdef")
    assert_true(named.identity_hash() != none.identity_hash())
    assert_equal(named.render(), none.render() + " credential=uri.0123456789abcdef")
    assert_equal(named.copy().credential, "uri.0123456789abcdef")
```

The rows of `generate_series` and `range` in FROM are a scan of the
`komira.generate_series` kind (`series_scan`): a `SeriesSpec` names the one
column, its bounds and its step, the binding carries it as parameters, and the
values are computed a window at a time, so a long series is never held whole:

```mojo module
from std.testing import assert_equal, assert_true
from scan_source.series_scan import (
    SeriesSpec, series_scan_binding, series_spec_of, series_values,
)


def main() raises:
    # range(1, 10, 3): the bound is exclusive, so 1, 4, 7.
    var spec = SeriesSpec("range", False, 1, 10, 3, 0, False)
    var rows = series_values(spec, 0, 100)
    assert_equal(len(rows), 3)
    assert_equal(rows[2], 7)
    # The binding round-trips the spec; a window past the end is empty.
    assert_equal(series_spec_of(series_scan_binding(spec, "range")).stop, 10)
    assert_true(len(series_values(spec, 3, 100)) == 0)
```

A `JsonSource` is a JSON Lines file unless it is built with `is_array=True`,
the file being one JSON array of records. The flag enters the source's
fingerprint only when set, so every JSON Lines source keeps its identity, and
the `komira.json` binding carries the string param `format` = `"array"` only
for an array file (a binding without it is JSON Lines):

```mojo module
from std.testing import assert_true, assert_false
from arrow.schema import Schema
from scan_source.json_source import JsonSource
from scan_source.source_variant import SourceVariant


def main() raises:
    var lines = SourceVariant(JsonSource(String("/t/a.json"), Schema()))
    var array = SourceVariant(
        JsonSource(String("/t/a.json"), Schema(), is_array=True)
    )
    assert_false(lines.binding_ref().params.has(String("format")))
    assert_true(array.binding_ref().params.get_str(String("format")) == "array")
    assert_true(lines.fingerprint() != array.fingerprint())
```
