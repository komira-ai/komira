# leanreadme

A fixture of the linked coverage tests
([tools/build/tests/coverage_runs.md](../../../coverage_runs.md)): a library
with no code of its own and `coverage_at_test_level`, whose only test is this
example. It opens covduo by its file name and runs its code, so its README's
coverage binary is built at the tests' level, not at -O0.

```mojo
from std.ffi import OwnedDLHandle
from std.testing import assert_equal

# FFI-BOUNDARY: the handle owns the open library and closes it when it is
# dropped; the call passes and returns plain integers, so there is no pointer
# for either side to free.
var lib = OwnedDLHandle("covduo.so")
assert_equal(Int(lib.call["duo_ran", Int32](Int32(5))), 20)
```
