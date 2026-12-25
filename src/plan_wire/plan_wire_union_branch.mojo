# =============================================================================
# plan_wire_union_branch.mojo -- a union branch's schema, read under the union
# =============================================================================
#
# The decoder holds every branch of a `PLAN_UNION` to the union's own output
# schema (`plan_wire_codec._check_union_branches`): the same column names, in
# the same order, of the same types. Nullability is the one property that may
# be narrower in a branch than in the union: a column a branch never leaves
# NULL is still a column of values the union's nullable column holds, so the
# rows the branch produces are rows the union promised. The other direction is
# refused: a branch that may produce a NULL under a union column that promises
# none.
#
# A SQL `UNION ALL` of a nullable column and a literal (`SELECT id, ti FROM A
# UNION ALL SELECT id, 1 FROM B`) is a union whose second branch is narrower:
# its `ti` is a literal, never NULL, and the union's `ti` is nullable, since
# the first branch's is.

from arrow.schema import Schema, SchemaBuilder


def branch_schema_under_union(branch: Schema, `union`: Schema) raises -> Schema:
    """`branch` with every column the union holds as nullable read as
    nullable, so a branch whose column is narrower than the union's compares
    equal to the union's schema. A branch with another column count is
    returned as it is: the comparison then refuses it by its columns."""
    if branch.num_columns() != `union`.num_columns():
        return branch.copy()
    var out = SchemaBuilder()
    for i in range(branch.num_columns()):
        var f = branch.field_at(i)
        if `union`.field_at(i).nullable:
            f.nullable = True
        out.add_field(f)
    return out.build()
