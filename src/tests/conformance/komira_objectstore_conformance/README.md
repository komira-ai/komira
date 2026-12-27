# komira_objectstore_conformance

What a create-only object store must do, as ten cases written once and generic
over any `ConformingStore`: claims, create-only, identical-put, create-race,
streamed, range, head, delete, list and pages. Each module header says what its
cases check and which defect each catches. `ConformingStore` is the verbs the
cases call: objectstore's `CloneableConditionalWriteStore`, `PagedListStore`
and `StreamingStore`. Every `RefinedStore` is one, and so is a store that has
those verbs and not yet multipart, copy or `delete_if_match`.

The package is test-only (`conda = False`) and ships nothing. Its welded tests
run the suite on `SharedInMemoryConditionalStore` (and the `FaultStore` and
`GateStore` wrappers over it) and on `LocalFsConditionalStore`, and on
`DefectStore`, a store broken one way at a time, so that each case is shown
to find its defect. objectstore_s3's welded tests run it on
`S3ConditionalStore` over komira's fake S3.

## Running the suite on a store

`run_suite` runs every case under `<root><case>/`, deletes what each case
wrote, and returns a `Report` with one line per case. The third argument says
how the store answers a create of the bytes a key already holds.

```mojo module
from objectstore.shared_in_memory_conditional_store import SharedInMemoryConditionalStore
from komira_objectstore_conformance import IdenticalPut, run_suite

def main() raises:
    var store = SharedInMemoryConditionalStore()
    var report = run_suite(store, String("conformance/"), IdenticalPut.refused())
    if not report.passed():
        raise Error(String(report))  # "FAIL <case>: <call> of <key>: wanted ..., got ..."
```

## Running one case

`check_case` runs one case directly under its prefix and raises its first
`Violation`: the case, the call, the key (with the range, for a ranged read),
what was wanted and what the store did.

```mojo module
from objectstore.shared_in_memory_conditional_store import SharedInMemoryConditionalStore
from komira_objectstore_conformance import CASE_CREATE_ONLY, IdenticalPut, check_case

def main() raises:
    var store = SharedInMemoryConditionalStore()
    try:
        check_case(CASE_CREATE_ONLY, store, String("one/"), IdenticalPut.refused())
    except v:
        print(v)  # not reached: this store passes. A store that broke the case
        # would print "create-only: conditional_put of one/object: wanted ..."
```

## Showing a case finds its defect

`DefectStore[S]` passes every call to the store it wraps except where its one
defect (`DEFECT_*`) changes the answer. With `DEFECT_NONE` it is the store it
wraps.

```mojo module
from objectstore.shared_in_memory_conditional_store import SharedInMemoryConditionalStore
from komira_objectstore_conformance import DEFECT_OVERWRITES, DefectStore, IdenticalPut, run_suite

def main() raises:
    var store = DefectStore(SharedInMemoryConditionalStore(), DEFECT_OVERWRITES)
    var report = run_suite(store, String("d/"), IdenticalPut.refused())
    for name in report.failed_cases():
        print(name)  # create-only, identical-put, create-race
```
