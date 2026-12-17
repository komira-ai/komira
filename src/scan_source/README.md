# scan_source

What a scan is: SourceLike, ScanBinding identity, scan params, per-format source descriptors, pushdown gate, Sink trait, in-memory registry.

## Examples

Every `ScanRegistry` takes a process-unique, nonzero epoch from a counter in
this package's C (`native/komira_scan_source_inmem_id.c`), so a handle minted
by one registry is never valid in another; the unbound registry has none:

<!-- mojo-hidden from std.testing import assert_true, assert_false -->
```mojo
from scan_source.scan_binding import SCAN_EPOCH_NONE
from scan_source.scan_registry import ScanRegistry

var first = ScanRegistry()
var second = ScanRegistry()
assert_true(first.epoch() != SCAN_EPOCH_NONE)
assert_true(second.epoch() > first.epoch())  # strictly increasing
assert_false(first.is_bound(0, 0))  # a live registry that holds nothing yet
assert_true(ScanRegistry(unbound=True).epoch() == SCAN_EPOCH_NONE)
```

A `JsonSource` is a JSON Lines file unless it is built with `is_array=True`,
the file being one JSON array of records. The flag enters the source's
fingerprint only when set, so every JSON Lines source keeps its identity, and
the `komira.json` binding carries the string param `format` = `"array"` only
for an array file (a binding without it is JSON Lines):

<!-- mojo-hidden from std.testing import assert_true, assert_false -->
```mojo
from arrow.schema import Schema
from scan_source.json_source import JsonSource
from scan_source.source_variant import SourceVariant

var lines = SourceVariant(JsonSource(String("/t/a.json"), Schema()))
var array = SourceVariant(
    JsonSource(String("/t/a.json"), Schema(), is_array=True)
)
assert_false(lines.binding_ref().params.has(String("format")))
assert_true(array.binding_ref().params.get_str(String("format")) == "array")
assert_true(lines.fingerprint() != array.fingerprint())
```
