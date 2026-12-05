# The probe of docs/design/komira_direct.md, section 2: a toy typed plan that
# checks its arguments at compile time with `reflect[S]` and `comptime assert`,
# and with the types of its parameters. It uses no komira code. probe_main.mojo
# builds a plan that passes every check; each file of fixtures/ is that program
# with one line changed, which the compiler must refuse with the check's
# message (BUCK).


def _same[A: AnyType, B: AnyType]() -> Bool:
    return A == B


def _index_of[S: AnyType, name: StringLiteral]() -> Int:
    comptime r = reflect[S]
    var names = List[String]()
    comptime for i in range(r.field_count()):
        names.append(String(r.field_names()[i]))
    for i in range(len(names)):
        if names[i] == String(name):
            return i
    return -1


def _has_typed[S: AnyType, T: AnyType](name: String) -> Bool:
    """Whether `S` has a field called `name` of type `T`."""
    comptime r = reflect[S]
    comptime ts = r.field_types()
    comptime for i in range(r.field_count()):
        if String(r.field_names()[i]) == name and _same[ts[i], T]():
            return True
    return False


def _field_is[S: AnyType, i: Int, T: AnyType]() -> Bool:
    comptime ts = reflect[S].field_types()
    return _same[ts[i], T]()


def _is_numeric[T: AnyType]() -> Bool:
    return T == Int64 or T == Float64


def _join_fields_ok[Out: AnyType, P: AnyType, B: AnyType]() -> Bool:
    """Whether each field of `Out` is a field of `P` or of `B`, by name and type."""
    comptime r = reflect[Out]
    comptime ts = r.field_types()
    comptime for i in range(r.field_count()):
        var name = String(r.field_names()[i])
        if not (_has_typed[P, ts[i]](name) or _has_typed[B, ts[i]](name)):
            return False
    return True


@fieldwise_init
struct Expr[S: AnyType, T: Writable & Copyable](Copyable, Movable):
    """A column expression over a pipeline of schema `S`, of type `T`."""

    var text: String

    def __gt__(self, rhs: Self.T) -> Expr[Self.S, Bool]:
        return Expr[Self.S, Bool]("(" + self.text + " > " + String(rhs) + ")")

    def __gt__(self, rhs: Expr[Self.S, Self.T]) -> Expr[Self.S, Bool]:
        return Expr[Self.S, Bool]("(" + self.text + " > " + rhs.text + ")")


@fieldwise_init
struct Agg[S: AnyType, T: AnyType](Copyable, Movable):
    """An aggregate over a pipeline of schema `S`, of type `T`."""

    var text: String


def sum_of[S: AnyType, T: Writable & Copyable](e: Expr[S, T]) -> Agg[S, T]:
    comptime assert _is_numeric[T](), "komira_direct: sum_of needs a numeric column"
    return Agg[S, T]("sum(" + e.text + ")")


@fieldwise_init
struct Pipeline[S: AnyType](Copyable, Movable):
    """A pipeline whose rows are `S`, numbered by the plan line that opened it."""

    var id: Int

    def col[name: StringLiteral, T: Writable & Copyable](self) -> Expr[Self.S, T]:
        comptime assert _index_of[Self.S, name]() >= 0, "komira_direct: the schema has no column of this name"
        comptime assert _has_typed[Self.S, T](String(name)), "komira_direct: the column does not have this type"
        return Expr[Self.S, T](String(name))


struct Plan(Movable):
    """The plan, one line per operator."""

    var lines: List[String]

    def __init__(out self):
        self.lines = List[String]()

    def scan[S: AnyType](mut self, path: String) -> Pipeline[S]:
        comptime n = reflect[S].field_count()
        self.lines.append("scan " + path + " fields=" + String(n))
        return Pipeline[S](len(self.lines) - 1)

    def filter[S: AnyType](mut self, p: Pipeline[S], pred: Expr[S, Bool]):
        self.lines.append("filter p" + String(p.id) + " " + pred.text)

    def group_by[S: AnyType, K: Writable & Copyable, A: AnyType, //, Out: AnyType](
        mut self, p: Pipeline[S], key: Expr[S, K], agg: Agg[S, A]
    ) -> Pipeline[Out]:
        comptime assert reflect[Out].field_count() == 2, "komira_direct: the output has one field for the key and one for the aggregate"
        comptime assert _field_is[Out, 0, K](), "komira_direct: output field 0 does not have the key's type"
        comptime assert _field_is[Out, 1, A](), "komira_direct: output field 1 does not have the aggregate's type"
        comptime total = reflect[Out].field_names()[1]
        self.lines.append("hash_aggregate p" + String(p.id) + " key=" + key.text + " " + agg.text + " as " + String(total))
        return Pipeline[Out](p.id)

    def inner_join[P: AnyType, B: AnyType, K: Writable & Copyable, //, Out: AnyType](
        mut self,
        probe: Pipeline[P],
        build: Pipeline[B],
        probe_key: Expr[P, K],
        build_key: Expr[B, K],
    ) -> Pipeline[Out]:
        comptime assert _join_fields_ok[Out, P, B](), "komira_direct: an output field is in neither input with that type"
        self.lines.append("join probe=p" + String(probe.id) + " build=p" + String(build.id) + " on " + probe_key.text + "=" + build_key.text)
        return Pipeline[Out](len(self.lines) - 1)


# The schemas.


@fieldwise_init
struct Orders(Copyable, Movable):
    var order_id: Int64
    var customer_id: Int64
    var region: String
    var amount: Float64


@fieldwise_init
struct Customers(Copyable, Movable):
    var customer_id: Int64
    var name: String


@fieldwise_init
struct Totals(Copyable, Movable):
    var region: String
    var total: Float64


@fieldwise_init
struct TotalsAsInt(Copyable, Movable):
    """Totals with the sum's field given the wrong type."""

    var region: String
    var total: Int64


@fieldwise_init
struct TotalsAsText(Copyable, Movable):
    """Totals whose sum is a String: what a sum over the region would give."""

    var region: String
    var total: String


@fieldwise_init
struct OrderCustomer(Copyable, Movable):
    var order_id: Int64
    var name: String


@fieldwise_init
struct OrderCustomerRegion(Copyable, Movable):
    """A join output with a field in neither input: `region` is in Orders, but as a String."""

    var order_id: Int64
    var region: Int64
