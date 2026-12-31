# scalar_arithmetic

Scalar decimal and integer arithmetic. A decimal is an unscaled integer plus a
scale: `I128` (`SIMD[DType.int128, 1]`) for Decimal128 (at most 38 digits) and
`I256` for Decimal256 (at most 76 digits). `decimal_arith` and
`decimal256_arith` add, subtract, multiply and divide them, computing in a
wider intermediate and raising on overflow; division rounds half away from
zero, and the `*_result_ps` functions give the precision and scale of a
result. `decimal_cast` converts between decimals and integers, floats and
strings, `decimal_compare` compares two decimals at different scales,
`decimal_avg` finishes an average of an exact integer or decimal total the way DuckDB
does (80-bit long double steps, emulated in integers), and
`int_overflow` holds the overflow predicates and the checked `+ - *` for
fixed-width integers, which raise `Out of Range Error: Overflow in ...`
instead of wrapping.

## Examples

Add and divide Decimal128 values at different scales:

```mojo module
from std.testing import assert_equal
from scalar_arithmetic.decimal_arith import I128, decimal_add_i128, decimal_add_result_ps, decimal_div_i128


def main() raises:
    # 123.45 (DECIMAL(5,2)) + 6.789 (DECIMAL(4,3))
    var ps = decimal_add_result_ps(5, 2, 4, 3)
    assert_equal(ps[0], 7)
    assert_equal(ps[1], 3)
    assert_equal(decimal_add_i128(I128(12345), 2, I128(6789), 3, 3), I128(130239))

    # 1.00 / 3.00 at scale 6 is 0.333333; 2.00 / 3.00 rounds half up to 0.666667
    assert_equal(decimal_div_i128(I128(100), 2, I128(300), 2, 6), I128(333333))
    assert_equal(decimal_div_i128(I128(200), 2, I128(300), 2, 6), I128(666667))
```

Parse, format and compare decimals:

```mojo module
from std.testing import assert_equal, assert_true
from scalar_arithmetic.decimal_arith import I128
from scalar_arithmetic.decimal_cast import decimal_to_string, string_to_decimal_i128
from scalar_arithmetic.decimal_compare import DEC_CMP_EQ, DEC_CMP_LT, decimal_cmp_i128


def main() raises:
    var v = string_to_decimal_i128(" -1.255 ", 10, 2)
    assert_equal(v, I128(-126))
    assert_equal(decimal_to_string(v, 2), "-1.26")
    assert_equal(decimal_to_string(I128(5), 3), "0.005")
    # 1.5 (scale 1) equals 1.50 (scale 2); 1.5 is less than 1.51
    assert_true(decimal_cmp_i128(I128(15), 1, I128(150), 2, DEC_CMP_EQ))
    assert_true(decimal_cmp_i128(I128(15), 1, I128(151), 2, DEC_CMP_LT))
```

Integer `+` raises instead of wrapping:

```mojo module
from std.testing import assert_equal, assert_true, assert_false
from scalar_arithmetic.int_overflow import add_overflows, checked_add, is_int_overflow_error


def main() raises:
    assert_true(add_overflows[DType.int64](Int64.MAX, Int64(1)))
    assert_false(add_overflows[DType.int64](Int64(2), Int64(3)))
    assert_equal(checked_add[DType.int64](Int64(2), Int64(3)), Int64(5))
    var message = String()
    try:
        _ = checked_add[DType.int64](Int64.MAX, Int64(1))
    except e:
        message = String(e)
    assert_equal(message, "Out of Range Error: Overflow in addition of INT64 (9223372036854775807 + 1)!")
    assert_true(is_int_overflow_error(message))
```

Decimal256 multiplication raises when the product leaves 76 digits:

```mojo module
from std.testing import assert_equal, assert_true
from scalar_arithmetic.decimal256_arith import I256, decimal256_mul_i256, max_dec256_i256


def main() raises:
    assert_equal(decimal256_mul_i256(I256(-25), I256(4)), I256(-100))
    var refused = False
    try:
        _ = decimal256_mul_i256(max_dec256_i256(), I256(2))
    except:
        refused = True
    assert_true(refused)
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `scalar_arithmetic`, version
0.1.0 (`mopm.toml`). The library is `src/scalar_arithmetic/` (`decimal_arith`, `decimal256_arith`,
`decimal_cast`, `decimal_avg`, `decimal_compare`, `int_overflow`), its tests are `tests/`. The package has no native archive and
calls no foreign function: it is Mojo over `SIMD` integers and `String`. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, where the library and its tests are |
| `mopm.lock` | what `mopm lock` writes (with no registry reachable); the package has no dependencies, so it pins the toolchain only |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses (written by hand) |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure (the branches are the compiler's IR decisions of the library's sources, `:coverage[branches]`); `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source,
a test, `mopm.toml`, `mopm.lock` or `mopm-toolchain.toml`, run `buildrules mojo sync`, commit what it
writes, and build `komira//src/scalar_arithmetic:lib` on the farm. (The sync writes the toolchain pins,
`mojo_pins.bzl` and `mopm_pins.bzl`, to the directory the `[cells] toolchains` line of `.buckconfig` names:
`tools/build/cells/toolchains/` here.) A test file that `buildrules mojo sync` has not listed is not
run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package
(`mojo-komira-ai.scalar_arithmetic-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed.
Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:scalar_arithmetic` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). It also compiles and
runs the README's examples above (`[tests][readme]`) against `:lib`, which `:lib` does not do; the tests are not run
again.
