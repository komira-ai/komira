# =============================================================================
# sql/sql_interval_parse.mojo
#   The INTERVAL literal grammar: `INTERVAL '<n>' <unit>` and
#   `INTERVAL [+|-]<n> <unit>`. See `SX_INTERVAL` in sql_ast.
# =============================================================================

from sql.sql_ast import (
    SXIVL_DAY, SXIVL_HOUR, SXIVL_MINUTE, SXIVL_MONTH, SXIVL_SECOND,
    SXIVL_WEEK, SXIVL_YEAR, SqlExpr,
)
from sql.sql_token import (
    TK_DOT, TK_IDENT, TK_INT, TK_LPAREN, TK_MINUS, TK_PLUS, TK_RPAREN, TK_STRING,
    Token, _tok_is_bare_word, _tok_is_kw,
)

comptime INTERVAL_COUNT_REFUSAL: String = (
    "SQL not supported: an INTERVAL with a non-constant count (`INTERVAL (x)"
    " DAY`, `INTERVAL col DAY`); the count must be an integer literal,"
    " `INTERVAL '<n>' <unit>`, because the INTERVAL is folded into the DATE"
    " shift at bind time"
)


def _is_unit_word(w: String) -> Bool:
    """Every word the grammar reads as an INTERVAL unit, accepted or refused,
    so `interval -3 quarter` is refused by the unit and not read as a column."""
    if (
        w == "year" or w == "years" or w == "month" or w == "months"
        or w == "week" or w == "weeks" or w == "day" or w == "days"
        or w == "hour" or w == "hours" or w == "minute" or w == "minutes"
        or w == "second" or w == "seconds"
    ):
        return True
    return (
        w == "quarter" or w == "quarters"
        or w == "millisecond" or w == "milliseconds" or w == "microsecond"
        or w == "microseconds" or w == "decade" or w == "decades"
        or w == "century" or w == "centuries" or w == "millennium"
        or w == "millennia"
    )


def interval_literal_starts(tokens: List[Token], pos: Int) -> Bool:
    """True when the token at `pos` is the bare word `interval` (a
    double-quoted `"interval"` is a name) and what follows is an
    INTERVAL literal rather than a column named `interval`: a string, an
    integer, or a sign then an integer then a unit word (`interval -3 day`;
    without the unit word `interval - 3` is a column minus 3)."""
    if pos + 1 >= len(tokens):
        return False
    if not _tok_is_kw(tokens[pos], "interval"):
        return False
    var k = tokens[pos + 1].kind
    if k == TK_STRING or k == TK_INT:
        return True
    if (k == TK_MINUS or k == TK_PLUS) and pos + 3 < len(tokens):
        return (
            tokens[pos + 2].kind == TK_INT
            and _tok_is_bare_word(tokens[pos + 3])
            and _is_unit_word(tokens[pos + 3].text)
        )
    return False


def _is_clause_word(word: String) -> Bool:
    """Whether `word` is a keyword that can follow a column named `interval`
    (`interval AS day`, `interval FROM days`), so it is never read as an
    interval count."""
    for w in [
        "as", "from", "where", "group", "order", "by", "having", "limit",
        "offset", "union", "except", "intersect", "on", "using", "join",
        "inner", "left", "right", "full", "cross", "natural", "outer", "and",
        "or", "not", "is", "in", "between", "like", "ilike", "then", "else",
        "end", "when", "asc", "desc", "nulls", "over", "filter", "window",
        "qualify", "collate",
    ]:
        if word == w:
            return True
    return False


def interval_count_is_expression(tokens: List[Token], pos: Int) -> Bool:
    """True when the token at `pos` is `interval` followed by a count that is
    not a literal and then a unit word: a parenthesised expression
    (`interval (x) day`) or a column reference (`interval x day`,
    `interval t.x day`). Such a count is refused by name; a column called
    `interval` followed by anything else, a keyword such as `AS` or `FROM`
    included (`SELECT interval AS day`), is still a column. A double-quoted
    word is a name: `"interval"` never starts an interval, `"day"` is never a
    unit, and `interval "day" week` reads the column `"day"` as the count."""
    if pos + 2 >= len(tokens):
        return False
    if not _tok_is_kw(tokens[pos], "interval"):
        return False
    var k = pos + 1
    if tokens[k].kind == TK_LPAREN:
        var depth = 0
        while k < len(tokens):
            if tokens[k].kind == TK_LPAREN:
                depth += 1
            elif tokens[k].kind == TK_RPAREN:
                depth -= 1
                if depth == 0:
                    break
            k += 1
        k += 1
    elif (
        tokens[k].kind == TK_IDENT
        and (
            not _tok_is_bare_word(tokens[k])
            or (
                not _is_unit_word(tokens[k].text)
                and not _is_clause_word(tokens[k].text)
            )
        )
    ):
        k += 1
        while (
            k + 1 < len(tokens) and tokens[k].kind == TK_DOT
            and tokens[k + 1].kind == TK_IDENT
        ):
            k += 2
    else:
        return False
    return (
        k < len(tokens) and _tok_is_bare_word(tokens[k])
        and _is_unit_word(tokens[k].text)
    )


def parse_interval_literal(tokens: List[Token], mut pos: Int) raises -> SqlExpr:
    """`INTERVAL '<n>' <unit>` or `INTERVAL [+|-]<n> <unit>` with `pos` on
    `interval`; leaves `pos` after the unit. The count is an optionally signed
    decimal integer, quoted or bare, of magnitude at most 10^9. Units accepted:
    YEAR, MONTH, WEEK, DAY, HOUR, MINUTE, SECOND (and plurals). Refused by name: every other unit, a
    unit written inside the string (`'3 month'`), a non-integer count, a count
    beyond 10^9 and a missing unit."""
    pos += 1  # 'interval'
    var count: Int64 = 0
    if tokens[pos].kind == TK_STRING:
        var raw = String(tokens[pos].text)
        var b = raw.as_bytes()
        var neg = False
        var start = 0
        if len(b) > 0 and (b[0] == UInt8(ord("-")) or b[0] == UInt8(ord("+"))):
            neg = b[0] == UInt8(ord("-"))
            start = 1
        var ok = start < len(b) and len(b) - start <= 10
        for k in range(start, len(b)):
            if b[k] < UInt8(ord("0")) or b[k] > UInt8(ord("9")):
                ok = False
        if not ok:
            raise Error(
                "SQL not supported: INTERVAL '" + raw + "' is not a plain"
                " integer count; write INTERVAL '<n>' <unit> with the unit"
                " outside the quotes (units YEAR, MONTH, WEEK, DAY, HOUR, MINUTE,"
                " SECOND)"
            )
        for k in range(start, len(b)):
            count = count * 10 + Int64(Int(b[k] - UInt8(ord("0"))))
        if neg:
            count = -count
    else:
        var neg = False
        if tokens[pos].kind == TK_MINUS or tokens[pos].kind == TK_PLUS:
            neg = tokens[pos].kind == TK_MINUS
            pos += 1
        if tokens[pos].text.byte_length() > 0:
            raise Error("SQL not supported: INTERVAL count beyond 10^9")
        count = tokens[pos].int_val
        if neg:
            count = -count
    if count > 1000000000 or count < -1000000000:
        raise Error(
            "SQL not supported: INTERVAL count " + String(count)
            + " is beyond +/-10^9"
        )
    pos += 1  # the count
    if pos >= len(tokens) or not _tok_is_bare_word(tokens[pos]):
        raise Error(
            "SQL syntax error: INTERVAL needs a unit after the count"
            " (YEAR, MONTH, WEEK, DAY, HOUR, MINUTE or SECOND)"
        )
    var u = String(tokens[pos].text)
    var unit: UInt8
    if u == "year" or u == "years":
        unit = SXIVL_YEAR
    elif u == "month" or u == "months":
        unit = SXIVL_MONTH
    elif u == "week" or u == "weeks":
        unit = SXIVL_WEEK
    elif u == "day" or u == "days":
        unit = SXIVL_DAY
    elif u == "hour" or u == "hours":
        unit = SXIVL_HOUR
    elif u == "minute" or u == "minutes":
        unit = SXIVL_MINUTE
    elif u == "second" or u == "seconds":
        unit = SXIVL_SECOND
    else:
        raise Error(
            "SQL not supported: INTERVAL unit '" + u + "' (only YEAR,"
            " MONTH, WEEK, DAY, HOUR, MINUTE and SECOND are accepted; QUARTER"
            " and the sub-second and multi-year units are refused)"
        )
    pos += 1  # the unit
    return SqlExpr.interval_lit(count, unit)
