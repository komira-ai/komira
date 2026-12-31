"""`join`, `join_where` and `concat` as a plan over two inputs or several,
built as komira's Python frames build them (python/komira/pl/_join.py and
`concat` in python/komira/pl/_frame.py), with their refusals, codes and
words.

The plan's join keeps the left names, and the library renames a right name
the left has to `<name>_right`. polars names the output itself, so the right
input is renamed first (a Project), every column to the name polars gives it
(or, for a key polars drops, to a name no column has, `__komira_key_<name>`
or `__komira_right_<name>`), and the plan's join never renames. A Project over
the join then gives polars' columns in polars' order:

- `inner` and `left`: the left columns, then the right ones but the keys,
  which are the left keys' (`coalesce=True`, the default). With
  `coalesce=False` the right keys stay;
- `full`: the left columns, then every right one (`coalesce=False`, the
  default); with `coalesce=True` each key is the left key, or the right one
  where the left is NULL, under the left name, and the right keys go;
- `right`: the left columns but the keys, then every right one. A column of
  one name on both sides but the keys is refused, as is `coalesce=False`;
- `semi` and `anti`: the left columns;
- `cross`: the left columns, then every right one; it takes no keys.

A right column whose name the left output has is named with `suffix`; a name
that is then still taken is refused. Keys are column names; their types must
be equal on both sides. A NULL key matches nothing: `nulls_equal=True` is
refused, as are a `validate` other than "m:m" and a `maintain_order` other
than None or "none", since a join promises no row order. The side an outer
join pads with NULLs is nullable. The frame is unordered.

`join_where` is the cross join of the two inputs, the right columns named as
`join(how="cross", suffix=suffix)` names them, under a Filter of every
predicate (`_plan.filter`, its refusals naming `join_where`).

`concat` is a Union of its inputs (`union_all`), which must have the same
column names in the same order and the same types; the concat of one input
is that input. The Union's inputs must also agree in each column's Arrow
type and nullability, which the engine's union needs: that is refused as
komira's Python encoder refuses it (`Union: ...`).

The refusals are those of komira's Python frames: a ValueError or TypeError
there is ARGUMENT_INVALID at stage SETUP here, an UnsupportedOperation
EXPRESSION_UNSUPPORTED at stage BIND, and a key that is not a column
COLUMN_NOT_FOUND.
"""

from komira_error import KomiraError
from plan_proto.plan import WireExpr, WireField, WireJoinNode, WirePlan, WireUnionNode
from plan_proto.plan_vocabulary import JoinAlgo, JoinBuildSide, JoinType

from ._build import _has, _names, _quoted, keys_of
from ._plan import Node, Typed, _alias, _find, _plan, _project, _renamed, col_ref, filter, item
from ._temporal import polars_type
from ._types import invalid, type_name, unsupported
from ._window import first_aggregate
from .expr import Expr, col


@fieldwise_init
struct JoinOptions(Copyable, Movable):
    """The keywords of a `join`, or of a `join_where` (`verb` "join_where",
    with its `predicates`), as the frame was given them."""

    var verb: String
    var how: String
    var on: Optional[List[String]]
    var left_on: Optional[List[String]]
    var right_on: Optional[List[String]]
    var suffix: String
    var validate: String
    var nulls_equal: Bool
    var coalesce: Optional[Bool]
    var maintain_order: Optional[String]
    var predicates: List[Expr]


def where_options(var predicates: List[Expr], suffix: String) -> JoinOptions:
    """The options of `join_where(other, *predicates, suffix=suffix)`: a cross
    join with polars' other defaults."""
    return JoinOptions(
        "join_where", "cross", None, None, None, suffix, "m:m", False, None, None, predicates^
    )


def _join_type(how: String) -> Int:
    """The JoinType of `how`, or 0 for a `how` polars does not have."""
    var hows: List[String] = ["inner", "left", "right", "full", "semi", "anti", "cross"]
    for i in range(len(hows)):
        if hows[i] == how:
            return i + 1
    return 0


def check_join(o: JoinOptions) raises KomiraError:
    """The refusals of `o` that need no schema, in the order komira's Python
    frames raise them: for `join_where` its predicates first; then `how`,
    `nulls_equal`, `validate`, `maintain_order`, `suffix`, and which keys are
    given."""
    if o.verb == "join_where":
        if len(o.predicates) == 0:
            raise invalid("join_where needs at least one predicate")
        for p in o.predicates:
            if first_aggregate(p):
                raise unsupported(
                    "join_where: a predicate compares a row of each frame, and an aggregate in one is"
                    " not supported; aggregate first, then join"
                )
    if _join_type(o.how) == 0:
        raise invalid(
            "join: how must be one of 'inner', 'left', 'right', 'full', 'semi', 'anti', 'cross', not "
            + _quoted(o.how)
        )
    if o.nulls_equal:
        raise unsupported("join: nulls_equal=True is not supported: in a plan a null key matches nothing")
    if o.validate != "m:m":
        raise unsupported(
            "join: validate=" + _quoted(o.validate) + " checks that keys are unique, which is not supported;"
            " only validate='m:m' is"
        )
    if Bool(o.maintain_order) and o.maintain_order.value() != "none":
        raise unsupported(
            "join: maintain_order=" + _quoted(o.maintain_order.value()) + " keeps an input's row order, and a"
            " join promises none; sort the result"
        )
    if o.suffix == "":
        raise invalid(o.verb + ": suffix must be a non-empty str")
    if o.how == "cross":
        if Bool(o.on) or Bool(o.left_on) or Bool(o.right_on):
            raise invalid("join: a cross join takes no keys")
    elif o.on:
        if Bool(o.left_on) or Bool(o.right_on):
            raise invalid("join: give on=, or left_on= and right_on=, not both")
    elif not o.left_on or not o.right_on:
        raise invalid("join: give the keys with on=, or with left_on= and right_on=")


def _dtype(f: WireField) -> String:
    """polars' name of the type of `f`, for a refusal and for comparing two
    columns' types as polars does (a string and a large string are both
    String)."""
    var name = type_name(f)
    if name.startswith("Arrow type"):
        return polars_type(f.arrow_type_id)
    return name^


def _fresh(base: String, mut taken: List[String]) -> String:
    """`__komira_<base>`, prefixed with `_` until no column has the name."""
    var name = "__komira_" + base
    while _has(taken, name):
        name = "_" + name.copy()
    taken.append(name)
    return name^


def _index(names: List[String], name: String) -> Int:
    for i in range(len(names)):
        if names[i] == name:
            return i
    return -1


def _column(join_fields: List[WireField], inner: String, name: String) raises KomiraError -> Typed:
    """The join's column `inner` as the output column `name`."""
    var f = _find(join_fields, inner)
    if inner == name:
        return Typed(col_ref(inner), f^)
    return Typed(_alias(col_ref(inner), name), _renamed(f, name))


def join(var left: Node, var right: Node, o: JoinOptions) raises KomiraError -> Node:
    """The join of `left` and `right` as `o` says, with polars' output
    columns; for `join_where`, filtered by its predicates."""
    check_join(o)
    var lk: List[String]
    var rk: List[String]
    if o.how == "cross":
        lk = List[String]()
        rk = List[String]()
    elif o.on:
        lk = keys_of("join", o.on.value(), left.fields)
        rk = keys_of("join", o.on.value(), right.fields)
    else:
        lk = keys_of("join", o.left_on.value(), left.fields)
        rk = keys_of("join", o.right_on.value(), right.fields)
        if len(lk) != len(rk):
            raise invalid(
                "join: left_on has " + String(len(lk)) + " columns and right_on " + String(len(rk))
            )
    for i in range(len(lk)):
        var a = _dtype(_find(left.fields, lk[i]))
        var b = _dtype(_find(right.fields, rk[i]))
        if a != b:
            raise unsupported(
                "join: the key " + _quoted(lk[i]) + " is of type " + a + " on the left and " + _quoted(rk[i])
                + " of type " + b + " on the right; cast one side to the other's type first"
            )
    if o.how == "right" and Bool(o.coalesce) and not o.coalesce.value():
        raise unsupported("join: how='right' with coalesce=False is not supported")
    var merged = o.coalesce.value() if o.coalesce else (o.how == "inner" or o.how == "left" or o.how == "right")
    var semi = o.how == "semi" or o.how == "anti"

    var L = _names(left.fields)
    var R = _names(right.fields)
    var taken = L.copy()
    for c in R:
        if not _has(taken, c):
            taken.append(c)
    # Each right column: the name the plan's join gives it (never one of the
    # left's), and its output name, "" when polars drops it.
    var inner = R.copy()
    var output = List[String]()
    for _ in range(len(R)):
        output.append("")
    if o.how == "right":
        var kept_left = List[String]()
        for c in L:
            if not _has(lk, c):
                kept_left.append(c)
        for i in range(len(R)):
            var c = R[i]
            if _has(kept_left, c):
                raise unsupported(
                    "join: how='right' with the column " + _quoted(c) + " on both sides is not supported;"
                    " rename one side's column first"
                )
            inner[i] = _fresh("right_" + c, taken) if _has(L, c) else c
            output[i] = c
    elif not semi:
        var dropped = rk.copy() if merged and o.how != "cross" else List[String]()
        var names = List[String]()
        for i in range(len(R)):
            var c = R[i]
            if _has(dropped, c):
                inner[i] = _fresh("key_" + c, taken)
                continue
            var name = c + o.suffix if _has(L, c) else c
            if _has(L, name) or _has(names, name):
                raise invalid(
                    o.verb + ": the right column " + _quoted(c) + " would be named " + _quoted(name)
                    + ", which the output already has; rename one side's column first"
                )
            names.append(name)
            output[i] = name
        for i in range(len(R)):
            var named = output[i]
            if named != "":
                inner[i] = named if (not _has(R, named) or named == R[i]) else _fresh("right_" + R[i], taken)

    # The right input, every column under the name the join gives it.
    var renamed = False
    var items = List[Typed]()
    for i in range(len(R)):
        renamed = renamed or inner[i] != R[i]
        items.append(_column(right.fields, R[i], inner[i]))
    var right_in = _project(right^, items^) if renamed else right^
    var right_on = List[String]()
    for k in rk:
        right_on.append(inner[_index(R, k)])

    # The join, its fields as the library derives them.
    var fields = List[WireField]()
    for f in left.fields:
        var g = f.copy()
        if o.how == "right" or o.how == "full":
            g.nullable = True
        fields.append(g^)
    if not semi:
        # No right name is a left one: the library's `<name>_right` never
        # applies.
        for f in right_in.fields:
            var g = f.copy()
            if o.how == "left" or o.how == "full":
                g.nullable = True
            fields.append(g^)
    var plan = _plan(fields.copy(), 5)
    var l = List[WirePlan]()
    l.append(left.plan.copy())
    var r = List[WirePlan]()
    r.append(right_in.plan.copy())
    plan.join.append(
        WireJoinNode(
            l^, r^, lk.copy(), right_on^, JoinType(_join_type(o.how)), JoinAlgo(JoinAlgo.JOIN_ALGO_AUTO), False,
            List[WireExpr](), JoinBuildSide(JoinBuildSide.JOIN_BUILD_SIDE_WIRE_UNSPECIFIED),
        )
    )
    var joined = Node(plan^, fields.copy())

    # polars' columns over the join, or the join itself when they are its own.
    var out_items = List[Typed]()
    if o.how == "right":
        for c in L:
            if not _has(lk, c):
                out_items.append(_column(fields, c, c))
        for i in range(len(R)):
            out_items.append(_column(fields, inner[i], R[i]))
    else:
        for c in L:
            var k = _index(lk, c)
            if o.how == "full" and merged and k >= 0:
                out_items.append(item(col(c).fill_null(col(inner[_index(R, rk[k])])), fields))
            else:
                out_items.append(_column(fields, c, c))
        if not semi:
            for i in range(len(R)):
                if output[i] != "":
                    out_items.append(_column(fields, inner[i], output[i]))
    var same = len(out_items) == len(fields)
    if same:
        for i in range(len(fields)):
            var e = out_items[i].expr.copy()
            same = same and e._oneof0_case == 1 and e.col_ref.value().name == fields[i].name
    if not same:
        joined = _project(joined^, out_items^)
    if o.verb == "join_where":
        return filter(joined^, o.predicates, "join_where")
    return joined^


def _same(a: List[String], b: List[String]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def check_concat(how: String, count: Int) raises KomiraError:
    """The refusals of a concat of `count` frames that need no schema: a
    `how` other than "vertical", then no frames."""
    if how != "vertical":
        raise unsupported("concat: how=" + _quoted(how) + " is not supported; only how='vertical' is")
    if count == 0:
        raise invalid("concat needs at least one frame")


def union_all(var inputs: List[Node], how: String) raises KomiraError -> Node:
    """The rows of every input, one after another: a Union, or the one input
    itself."""
    check_concat(how, len(inputs))
    if len(inputs) == 1:
        return inputs[0].copy()
    var first = _names(inputs[0].fields)
    for i in range(1, len(inputs)):
        var theirs = _names(inputs[i].fields)
        if not _same(theirs, first):
            raise unsupported(
                "concat: frame " + String(i) + " has the columns (" + ", ".join(theirs) + ") and frame 0 has ("
                + ", ".join(first) + "); how='vertical' needs the same names in the same order"
            )
        for j in range(len(first)):
            var t = _dtype(inputs[0].fields[j])
            var u = _dtype(inputs[i].fields[j])
            if u != t:
                raise unsupported(
                    "concat: the column " + _quoted(first[j]) + " is of type " + u + " in frame " + String(i)
                    + " and " + t + " in frame 0; cast it to one type first"
                )
    for i in range(1, len(inputs)):
        for j in range(len(first)):
            ref a = inputs[0].fields[j]
            ref b = inputs[i].fields[j]
            if a.arrow_type_id != b.arrow_type_id or a.nullable != b.nullable:
                raise unsupported(
                    "Union: the column " + _quoted(a.name) + " of input " + String(i) + " has Arrow type id "
                    + String(b.arrow_type_id) + " and nullable " + String(b.nullable) + ", and the first input's"
                    " has " + String(a.arrow_type_id) + " and " + String(a.nullable) + "; the engine's union takes"
                    " inputs of one schema, so cast the columns to one type first"
                )
    var children = List[WirePlan]()
    for n in inputs:
        children.append(n.plan.copy())
    var plan = _plan(inputs[0].fields.copy(), 10)
    plan.union_all.append(WireUnionNode(children^))
    return Node(plan^, inputs[0].fields.copy())
