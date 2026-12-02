# =============================================================================
# sql/sql_window_text.mojo
#   The printed form of a window function `f(...) OVER (...)`: the name
#   DuckDB gives an unaliased SELECT item holding one, and the hidden column a
#   window nested in an expression is computed under; and `contains_window`,
#   the walk that finds a window anywhere in an expression.
# =============================================================================
#
# DuckDB v1.5.5 prints a window the way it was written, lower-cased, with the
# OVER clause after it (measured):
#
#   sum(n) OVER (PARTITION BY g)
#   row_number() OVER (PARTITION BY g ORDER BY k DESC)
#   count() OVER ()                          COUNT(*) prints no argument
#   lag(n, 2, 0) OVER (ORDER BY k)           offset and DEFAULT as written
#   avg(t.n) OVER (PARTITION BY t.g)         qualifiers kept
#   sum(n) OVER (ORDER BY k DESC NULLS FIRST, g)
#   sum(n) OVER (ORDER BY k ROWS BETWEEN 2 PRECEDING AND CURRENT ROW)
#   sum(n) OVER (ORDER BY k)                 a written `RANGE BETWEEN UNBOUNDED
#                                            PRECEDING AND CURRENT ROW`, the
#                                            default frame, is not printed
#   sum(n) OVER (ORDER BY k ASC NULLS FIRST, g DESC)
#                                            a written ASC is printed
#   lag(n, 1) OVER (ORDER BY k)              a written offset of 1 is printed,
#   lag(n) OVER (ORDER BY k)                 an unwritten one is not
#   lead(n, 1, NULL) OVER (ORDER BY k)       a written NULL DEFAULT is printed
#   mean(n) OVER ()                          the name as written: `mean`, not
#   rank_dense() OVER (ORDER BY k)           `avg`; `rank_dense`, not
#                                            `dense_rank`
#   lag(n) OVER (ORDER BY k)                 `lag(n RESPECT NULLS)`: RESPECT
#                                            NULLS, the default, is not printed
#
# The parse records each of these (`SqlWindowData.func_text`, `asc_written`,
# `offset_written`, `null_default`). The hidden name (`exact`) ignores them:
# each spells the same window, which is computed once.

from sql.sql_ast import (
    SXFRAME_CURRENT_ROW, SXFRAME_FOLLOWING, SXFRAME_PRECEDING, SXFRAME_RANGE,
    SXFRAME_UNBOUNDED_FOLLOWING, SXFRAME_UNBOUNDED_PRECEDING,
    SXWIN_AVG, SXWIN_COUNT, SXWIN_CUME_DIST, SXWIN_DENSE_RANK, SXWIN_FIRST_VALUE,
    SXWIN_LAG, SXWIN_LAST_VALUE, SXWIN_LEAD, SXWIN_MAX, SXWIN_MIN, SXWIN_NTH_VALUE,
    SXWIN_NTILE, SXWIN_PERCENT_RANK, SXWIN_RANK, SXWIN_ROW_NUMBER, SXWIN_SUM,
    SX_DATE, SX_FLOAT, SX_STRING, SX_WINDOW, SqlExpr, SqlWindowData,
)


def contains_window(sx: SqlExpr) -> Bool:
    """True iff the expression tree `sx` holds a window function `f(...) OVER
    (...)` anywhere: top-level, nested in arithmetic, a CASE, a call's
    argument, or an aggregate's argument (an SX_AGG's `_agg` slot is walked
    too, unlike `SqlExpr.contains_aggregate`). A subquery is not looked into:
    its windows belong to its own SELECT."""
    if sx.tag == SX_WINDOW:
        return True
    if sx._binary:
        if contains_window(sx._binary.value().left[]):
            return True
        if contains_window(sx._binary.value().right[]):
            return True
    if sx._agg:
        if contains_window(sx._agg.value().arg[]):
            return True
    if sx._call:
        ref ca = sx._call.value().args
        for i in range(len(ca)):
            if contains_window(ca[i]):
                return True
    if sx._case:
        ref cd = sx._case.value()
        for i in range(len(cd.conds)):
            if contains_window(cd.conds[i]):
                return True
        for i in range(len(cd.results)):
            if contains_window(cd.results[i]):
                return True
        for i in range(len(cd.otherwise)):
            if contains_window(cd.otherwise[i]):
                return True
    return False


# The prefix of the hidden column a nested window is computed under. No
# column the binder or a table names starts with it and a space.
comptime WINDOW_HIDDEN_PREFIX = "__window "


def _win_func_name(func: UInt8) -> String:
    """The lower-case name DuckDB prints for a SXWIN_* function."""
    if func == SXWIN_ROW_NUMBER:
        return String("row_number")
    if func == SXWIN_RANK:
        return String("rank")
    if func == SXWIN_DENSE_RANK:
        return String("dense_rank")
    if func == SXWIN_SUM:
        return String("sum")
    if func == SXWIN_COUNT:
        return String("count")
    if func == SXWIN_MIN:
        return String("min")
    if func == SXWIN_MAX:
        return String("max")
    if func == SXWIN_AVG:
        return String("avg")
    if func == SXWIN_LAG:
        return String("lag")
    if func == SXWIN_LEAD:
        return String("lead")
    if func == SXWIN_FIRST_VALUE:
        return String("first_value")
    if func == SXWIN_LAST_VALUE:
        return String("last_value")
    if func == SXWIN_NTH_VALUE:
        return String("nth_value")
    if func == SXWIN_PERCENT_RANK:
        return String("percent_rank")
    if func == SXWIN_CUME_DIST:
        return String("cume_dist")
    # SXWIN_NTILE, the last code the parser builds.
    return String("ntile")


def _duckdb_ident_text(name: String) -> String:
    """An identifier as DuckDB v1.1.3 prints it inside a derived column name
    (`sum("Total Amount")`, `t."a b"`): as written, and in double quotes, with
    an inner `"` doubled, when it starts with a digit or holds a character
    other than a letter, a digit or `_`. A name that is a keyword in DuckDB's
    grammar is quoted there as well (`sum("name")`, `sum("order")`); that rule
    is NOT applied here, for a bare word or a quoted one, so such a name
    prints unquoted."""
    var b = name.as_bytes()
    var plain = True
    for i in range(len(b)):
        var c = b[i]
        var digit = c >= UInt8(ord("0")) and c <= UInt8(ord("9"))
        var letter = (
            (c >= UInt8(ord("a")) and c <= UInt8(ord("z")))
            or (c >= UInt8(ord("A")) and c <= UInt8(ord("Z")))
            or c == UInt8(ord("_"))
        )
        if not (letter or (digit and i > 0)):
            plain = False
    if plain:
        return name.copy()
    return '"' + name.replace('"', '""') + '"'


def _qualified(qual: String, name: String) -> String:
    """A column reference as DuckDB prints it in a window's name: each part
    through `_duckdb_ident_text` (`PARTITION BY t."My Key"`)."""
    if qual != "":
        return _duckdb_ident_text(qual) + "." + _duckdb_ident_text(name)
    return _duckdb_ident_text(name)


def _frame_bound(tag: UInt8, offset: Int64) -> String:
    if tag == SXFRAME_UNBOUNDED_PRECEDING:
        return String("UNBOUNDED PRECEDING")
    if tag == SXFRAME_PRECEDING:
        return String(offset) + " PRECEDING"
    if tag == SXFRAME_CURRENT_ROW:
        return String("CURRENT ROW")
    if tag == SXFRAME_FOLLOWING:
        return String(offset) + " FOLLOWING"
    return String("UNBOUNDED FOLLOWING")


def _hex_bytes(text: String) -> String:
    comptime digits = "0123456789abcdef"
    var out = String("x'")
    for b in text.as_bytes():
        var v = Int(b)
        out += String(digits[byte = v >> 4]) + String(digits[byte = v & 15])
    return out + "'"


def _default_text(w: SqlWindowData, exact: Bool) -> String:
    """The LAG / LEAD DEFAULT literal as DuckDB prints it. With `exact` a
    string is spelled by its bytes: column names compare case-insensitively,
    and `'A'` and `'a'` are two different defaults."""
    if w.default_kind == SX_FLOAT:
        return String(w.default_float)
    if w.default_kind == SX_STRING:
        if exact:
            return _hex_bytes(w.default_text)
        return "'" + w.default_text + "'"
    if w.default_kind == SX_DATE:
        return "CAST('" + w.default_text + "' AS \"DATE\")"
    return String(w.default_int)


def _window_spelling(w: SqlWindowData, exact: Bool) -> String:
    """`f(args) OVER (...)`. With `exact`, every field the parse recorded is
    printed, the default frame and a LAG / LEAD offset of 1 included, so two
    windows print alike only when they are the same window."""
    var out: String
    if not exact and w.func_text != "":
        out = String(w.func_text)
    else:
        out = _win_func_name(w.func)
    out += "("
    var is_lag_lead = w.func == SXWIN_LAG or w.func == SXWIN_LEAD
    if w.arg_col != "":
        out += _qualified(w.arg_qual, w.arg_col)
        if is_lag_lead:
            var show_null = not exact and w.null_default
            if (
                exact or w.has_default or show_null or w.offset_written
                or w.value_offset != 1
            ):
                out += ", " + String(w.value_offset)
            if w.has_default:
                out += ", " + _default_text(w, exact)
            elif show_null:
                out += ", NULL"
        elif w.func == SXWIN_NTH_VALUE:
            out += ", " + String(w.value_offset)
    elif w.func == SXWIN_NTILE:
        out += String(w.value_offset)
    out += ") OVER ("
    var parts = List[String]()
    if len(w.partition_by) > 0:
        var p = String("PARTITION BY ")
        for i in range(len(w.partition_by)):
            if i > 0:
                p += ", "
            p += _qualified(w.partition_qual[i], w.partition_by[i])
        parts.append(p^)
    if len(w.order_by) > 0:
        var o = String("ORDER BY ")
        for i in range(len(w.order_by)):
            if i > 0:
                o += ", "
            o += _qualified(w.order_qual[i], w.order_by[i])
            if w.descending[i]:
                o += " DESC"
            elif not exact and i < len(w.asc_written) and w.asc_written[i]:
                o += " ASC"
            if w.nulls_first[i]:
                o += " NULLS FIRST" if w.nulls_first[i].value() else " NULLS LAST"
        parts.append(o^)
    var default_frame = (
        w.frame_units == SXFRAME_RANGE
        and w.frame_start_tag == SXFRAME_UNBOUNDED_PRECEDING
        and w.frame_end_tag == SXFRAME_CURRENT_ROW
    )
    if w.has_frame and (exact or not default_frame):
        var f = String("RANGE") if w.frame_units == SXFRAME_RANGE else String("ROWS")
        f += " BETWEEN " + _frame_bound(w.frame_start_tag, w.frame_start_offset)
        f += " AND " + _frame_bound(w.frame_end_tag, w.frame_end_offset)
        parts.append(f^)
    for i in range(len(parts)):
        if i > 0:
            out += " "
        out += parts[i]
    out += ")"
    return out^


def window_duckdb_text(sx: SqlExpr) -> String:
    """The name DuckDB gives a window function `sx` (an SX_WINDOW node)."""
    return _window_spelling(sx._window.value(), False)


def window_hidden_name(sx: SqlExpr) -> String:
    """The hidden column a window nested in an expression is computed under:
    the prefix and the window's exact spelling, so one window written twice in
    a SELECT is computed once and two different windows never share a
    column."""
    return String(WINDOW_HIDDEN_PREFIX) + _window_spelling(sx._window.value(), True)
