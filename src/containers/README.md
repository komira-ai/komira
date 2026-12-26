# containers

Generic containers with no dependency beyond `atomic_alias`.
`Slab[T]` (`containers.slab`) is a growable array for any movable
type, including one that cannot be copied: values are moved in with `append`,
borrowed in place with `get`, and moved out with `pop`, `take_at` (order kept)
or `swap_remove` (O(1), the last value fills the hole). `VariadicPack`
(`containers.variadic_pack`) stores a compile-time list of values of
different types that share the `VariadicElement` trait, and a `comptime for`
over it calls each one's trait method directly, with no dynamic dispatch.
`DynValue` (`containers.dyn_value`) holds one value of any type up to a
fixed size inline, without a heap allocation. `HyperLogLog`
(`containers.hyperloglog`) estimates how many distinct values it has
seen in a fixed 4 KiB sketch, and two sketches merge into the sketch of their
union. `SortedMap[K, V]` (`containers.sorted_map`) and `SortedSet[K]`
(`containers.sorted_set`) keep their keys in ascending order, whatever the
order they were inserted in, hold at most the capacity given when they are
made, and visit their keys in order over a range: all of them, from a lower
bound up, or a half-open interval `[lo, hi)`. A range is opened and closed on
the map or set, and while one is open every insert and removal is refused
(raises), so a range never skips or repeats a key.

`LruIndex[K]` (`containers.lru_index`) keeps keys in the order they were last
used, each with a size in bytes, within a count budget and a byte budget fixed
when it is made. It holds no values: a cache keeps those itself, and `insert`
hands the cache the keys it evicts, least recently used first, so it can drop
their values.

## Examples

A slab of values that cannot be copied:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo module
from containers.slab import Slab


struct Job(Deinitable, Movable):
    var name: String
    var steps: List[Int]

    def __init__(out self, var name: String, var steps: List[Int]):
        self.name = name^
        self.steps = steps^


def main() raises:
    var jobs = Slab[Job]()
    jobs.append(Job("build", [1, 2, 3]))
    jobs.append(Job("test", [4]))
    jobs.append(Job("ship", [5, 6]))
    assert_equal(len(jobs), 3)
    assert_equal(len(jobs.get(0).steps), 3)

    var first = jobs.swap_remove(0)  # "ship" moves into slot 0
    assert_equal(first.name, "build")
    assert_equal(jobs.get(0).name, "ship")
    var second = jobs.take_at(1)
    assert_equal(second.name, "test")
    assert_equal(len(jobs), 1)
    assert_true(Bool(jobs.pop()))
    assert_true(not jobs.pop())
```

A pack of values of different types, visited at compile time:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo module
from containers.variadic_pack import VariadicElement, VariadicPack


@fieldwise_init
struct Width(VariadicElement):
    var px: Int

    def variadic_tag(self) -> Int:
        return self.px


@fieldwise_init
struct Margin(VariadicElement):
    var px: Int

    def variadic_tag(self) -> Int:
        return 2 * self.px


def total[*Ts: VariadicElement](pack: VariadicPack[*Ts]) -> Int:
    var sum = 0
    comptime for k in range(VariadicPack[*Ts].arity()):
        sum += pack.get[k]().variadic_tag()  # a direct call per element
    return sum


def main() raises:
    var pack = VariadicPack[Width, Margin, Width](Width(100), Margin(8), Width(20))
    assert_equal(total(pack), 136)
    assert_equal(pack.get[1]().px, 8)
```

Counting distinct values, and merging two sketches:

<!-- mojo-hidden from std.testing import assert_true -->
```mojo
from containers.hyperloglog import HyperLogLog

var evens = HyperLogLog()
var odds = HyperLogLog()
for i in range(10_000):
    if i % 2 == 0:
        evens.add_int64(Int64(i))
    else:
        odds.add_int64(Int64(i))
    evens.add_int64(Int64(0))  # repeats do not count again

var seen = evens.estimate()
assert_true(seen > 4_750 and seen < 5_250)  # about 1.6% standard error
evens.merge(odds)
var both = evens.estimate()
assert_true(both > 9_500 and both < 10_500)
```

A recency index within two budgets. `insert` evicts the least recently used
keys until the new key fits both, and refuses an entry larger than the whole
byte budget; `touch` makes a key the most recently used:

```mojo module
from containers.lru_index import LruIndex
from std.testing import assert_equal, assert_false, assert_true


def main() raises:
    var index = LruIndex[String](3, 100)  # at most 3 keys and 100 bytes
    var evicted = List[String]()
    _ = index.insert("a", 40, evicted)
    _ = index.insert("b", 40, evicted)
    assert_true(index.touch("a"))  # "b" is now the least recently used
    assert_true(index.insert("c", 30, evicted))  # 110 bytes: "b" goes
    assert_equal(len(evicted), 1)
    assert_equal(evicted[0], "b")
    assert_equal(len(index), 2)
    assert_equal(index.used_bytes(), 70)
    assert_equal(index.max_count(), 3)
    assert_equal(index.max_bytes(), 100)

    assert_false(index.insert("d", 101, evicted))  # larger than the budget
    assert_false("d" in index)
    assert_true(index.remove("c"))
    assert_equal(index.pop_oldest().value(), "a")
    assert_false(Bool(index.pop_oldest()))  # empty
```

One value of any type, stored inline, and read back only as that type. `DynValue[MAX_SIZE]` holds one value of any `Movable` type of at most
`MAX_SIZE` bytes, with no heap allocation, and destroys it when dropped.
`get[T]()` returns a reference to the value, mutable when the `DynValue` is.
It is checked: it raises when the `DynValue` is empty or holds another type.
The identity compared is the symbol name of a per-type instantiation, which
is unique per type (a type's printed name is not: every function type prints
the same). `holds[T]()` asks the same question without raising. `create[T]`
refuses, at compile time, a type larger than `MAX_SIZE`, more aligned than 8
bytes, or with a move constructor that is not trivial.

```mojo module
from containers.dyn_value import DynValue
from std.testing import assert_equal, assert_false, assert_raises, assert_true


@fieldwise_init
struct Point(Movable):
    var x: Int
    var y: Int


def main() raises:
    var dv = DynValue[32].create[Point](Point(3, 4))
    assert_true(dv.holds[Point]())
    assert_equal(dv.get[Point]().x, 3)

    dv.get[Point]().y = 10
    assert_equal(dv.get[Point]().y, 10)

    assert_false(dv.holds[Int]())
    with assert_raises(contains="asked for"):
        _ = dv.get[Int]()
```

An ordered map, visited over a range of keys:

<!-- mojo-hidden from std.testing import assert_equal, assert_raises, assert_true -->
```mojo module
from containers.sorted_map import SortedMap
from containers.sorted_set import SortedSet


def main() raises:
    var leases = SortedMap[Int, String](capacity=8)
    assert_true(leases.is_empty())
    _ = leases.insert(30, "c")  # inserted in any order,
    _ = leases.insert(10, "a")
    _ = leases.insert(20, "b")
    assert_equal(len(leases), 3)
    assert_equal(leases.capacity(), 8)  # fixed when made: a 9th key raises
    assert_true(leases.contains(10))

    var seen = String()
    var cursor = leases.open_range(10, 30)  # keys 10 <= k < 30
    while leases.next(cursor):  # visited in key order
        seen += String(leases.key(cursor)) + leases.value(cursor) + " "
        with assert_raises(contains="refused while a range is open"):
            _ = leases.remove(30)
    leases.close_range(cursor^)
    assert_equal(seen, "10a 20b ")
    assert_equal(leases.get(20).value(), "b")
    assert_true(not leases.get(25))

    var from_20 = leases.open_range_from(20)  # keys 20 <= k
    _ = leases.next(from_20)
    assert_equal(leases.key(from_20), 20)
    leases.close_range(from_20^)
    assert_equal(leases.remove(30).value(), "c")  # closed: removal works

    var all = leases.open_range_all()  # every key
    var keys = String()
    while leases.next(all):
        keys += String(leases.key(all)) + " "
    leases.close_range(all^)
    assert_equal(keys, "10 20 ")

    var hosts = SortedSet[String](capacity=4)
    assert_true(hosts.is_empty())
    assert_equal(hosts.capacity(), 4)
    assert_true(hosts.insert("c"))
    assert_true(hosts.insert("a"))
    assert_true(hosts.insert("b"))
    assert_true(not hosts.insert("a"))  # already there
    assert_true(hosts.contains("b"))

    var first = hosts.open_range("a", "c")  # keys "a" <= k < "c"
    var names = String()
    while hosts.next(first):
        names += hosts.key(first)
    hosts.close_range(first^)
    assert_equal(names, "ab")

    var tail = hosts.open_range_from("b")  # keys "b" <= k
    _ = hosts.next(tail)
    assert_equal(hosts.key(tail), "b")
    hosts.close_range(tail^)

    assert_true(hosts.remove("a"))
    assert_true(not hosts.contains("a"))
    var rest = hosts.open_range_all()
    _ = hosts.next(rest)
    assert_equal(hosts.key(rest), "b")
    hosts.close_range(rest^)
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `containers`, version 0.1.0
(`mopm.toml`). The library is `src/containers/` (a module per type, named after it, and the `__init__.mojo` that
ties them together), its tests are `tests/`. It depends on one
package, `atomic_alias`, a sibling directory (`[dependencies]` of `mopm.toml`: `{ path =
"../atomic_alias", version = "0.1" }`), so the `.conda` of this package records
`mojo-komira-ai.atomic_alias >=0.1,<0.2` as a dependency and holds none of that package's files: installing
`containers` installs `atomic_alias` with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependency and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependency, as `mopm lock` writes them (no registry is reached: the only dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses (written by hand) |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure; `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifest of the sibling; `buildrules mojo check` fails when they are stale |

`:lib` is the library file, built from the `:lib` of `atomic_alias`, and exists only once the tests of
`tests/` have passed. After any change to a source, a test, a manifest of this package or of the sibling, run
`buildrules mojo sync` with both packages staged, commit what it writes, and build
`komira//src/containers:lib` on the farm. A test file that the sync has not listed is not run: run the sync
after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package
(`mojo-komira-ai.containers-0.1.0-mojo1.1.0_0.conda`), packed with the sibling's manifest beside its own (`members`),
which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a
CI job that takes that file, not a build action.

`:containers` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`): its `deps` are the adopted
target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built
from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not
run again.
