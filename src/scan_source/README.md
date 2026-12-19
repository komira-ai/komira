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

A `ScanBinding` of a database source carries the name of the credential its
session sealed, `credential` (empty for a source that needs none). The name is
part of the binding's identity and text only when it is not empty, so two users
of one location never share a cached plan and a binding without one keeps its
id:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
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

var none = binding("")
var named = binding("uri.0123456789abcdef")
assert_true(named.identity_hash() != none.identity_hash())
assert_equal(named.render(), none.render() + " credential=uri.0123456789abcdef")
assert_equal(named.copy().credential, "uri.0123456789abcdef")
```
