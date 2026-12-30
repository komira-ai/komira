# =============================================================================
# sql/sql_parser.mojo
#   Hand-written recursive-descent parser for the analytical SQL frontend.
# =============================================================================
#
# Consumes the `List[Token]` from `sql_token.tokenize` and produces a
# `SelectStmt` AST (`sql_ast.mojo`). Precedence-climbing expression grammar:
#
#   query   := SELECT select_list FROM table [WHERE pred] [GROUP BY cols]
#              [ORDER BY keys] [LIMIT int] [;]
#   expr    := or_expr
#   or_expr := and_expr (OR and_expr)*
#   and_expr:= cmp_expr (AND cmp_expr)*
#   cmp_expr:= add_expr ((= <> < <= > >=) add_expr)?
#   add_expr:= mul_expr ((+ -) mul_expr)*
#   mul_expr:= unary ((* /) unary)*
#   unary   := ('-')? primary          # a negated literal folds to a literal
#   primary := INT | FLOAT | STRING | agg '(' (expr|'*') ')' | col | '(' expr ')'
#   col     := IDENT ('.' IDENT)?      # qualifier kept on the node
#
# No parser-generator dependency. Every unexpected token raises a clean
# `Error` (never a crash) — the negative-corpus contract.
# =============================================================================

from std.builtin.swap import swap

from containers.slab import Slab

from .sql_copy_format import copy_codec_from_path, copy_format_from_path
from .sql_copy_options import (
    COPY_VALUE_INT,
    COPY_VALUE_NONE,
    COPY_VALUE_STRING,
    COPY_VALUE_WORD,
    CopyOptionValue,
    CopyOptions,
    CopyTarget,
    copy_option_list,
)
from csv.csv_write_dialect import CsvWriteDialect
from .sql_interval_parse import (
    INTERVAL_COUNT_REFUSAL, interval_count_is_expression, interval_literal_starts,
    parse_interval_literal,
)
from .sql_nesting import enter_sql_nesting, primary_opens_a_level
from .sql_parse_star import _parse_star_tail
from .sql_token import (
    Token,
    TK_EOF, TK_IDENT, TK_INT, TK_FLOAT, TK_STRING, TK_LPAREN, TK_RPAREN,
    TK_COMMA, TK_SEMI, TK_STAR, TK_DOT, TK_PLUS, TK_MINUS, TK_SLASH,
    TK_EQ, TK_NE, TK_LT, TK_LE, TK_GT, TK_GE, TK_DCOLON, TK_DSLASH, TK_PERCENT,
    TK_CARET, TK_CARET_AT, TK_AT, TK_DPIPE, TK_LIKE_SYM, TK_TILDE, TK_NTILDE,
    TK_LBRACK, TK_RBRACK,
    signed_decimal_f64, _IDENT_QUOTED, _tok_is_kw, _tok_is_bare_word,
)
from .sql_fn_table import CAST_DESUGAR_NAME as _CAST_DESUGAR_NAME, TRY_CAST_DESUGAR_NAME as _TRY_CAST_DESUGAR_NAME
from .sql_fn_table import LIST_GET_DESUGAR_NAME as _LIST_GET_DESUGAR_NAME
from .sql_fn_table import POSITION_IN_DESUGAR_NAME as _POSITION_IN_DESUGAR_NAME
from .sql_pivot_spec import PivotSpec
from .sql_series_ast import (
    SERIES_ARG_COLUMN, SERIES_ARG_DATE, SERIES_ARG_DECIMAL, SERIES_ARG_INT,
    SERIES_ARG_INTERVAL, SERIES_ARG_NULL, SERIES_ARG_OTHER, SERIES_ARG_STRING,
    SERIES_ARG_TIMESTAMP, SERIES_ARG_TIMESTAMPTZ, SeriesArg, SeriesCall,
)
from .sql_window_keys import _select_is_grouped, _window_key_name
from .sql_tvf_options import (
    TVF_PARQUET, TVF_CSV, TVF_JSON, TVF_AVRO, TVF_ICEBERG, TVF_ORC,
    json_format_value, hive_partitioning_value, _replacement_scan_kind, _file_stem,
)
from .sql_ast import (
    SqlExpr, SelectItem, OrderKey, SelectStmt, FromRelation, CteDef, SubqueryDef,
    JoinClause, SqlWindowData, SqlStatement, TvfOptions, FROM_LESS_RELATION,
    SX_COLUMN, SX_STAR, SX_UNARY, SX_NULL, SX_TIMESTAMP, SX_INTERVAL,
    TSLIT_AWARE, SX_BOOL, SX_AGG, SX_CALL, SX_BINARY,
    SXUN_NOT, SXUN_IS_NULL, SXUN_IS_NOT_NULL, SXUN_NEGATE, SXUN_ABS, SXLIKE_LIKE, SXLIKE_ILIKE,
    SXUN_IS_TRUE, SXUN_IS_NOT_TRUE, SXUN_IS_FALSE, SXUN_IS_NOT_FALSE,
    SXOP_DISTINCT, SXOP_NOT_DISTINCT,
    JK_CROSS, JK_LEFT, JK_RIGHT, JK_FULL, JK_SEMI, JK_ANTI,
    SUBQ_SCALAR, SUBQ_EXISTS, SUBQ_NOT_EXISTS, SUBQ_IN, SUBQ_NOT_IN, SUBQ_DERIVED,
    SUBQ_UNION_ALL, SUBQ_INTERSECT, SUBQ_EXCEPT, SUBQ_UNION, _UNION_RESULT_ALIAS,
    SUBQ_PIVOT,
    SUBQ_UNPIVOT,
    STMT_QUERY, STMT_COPY, STMT_CREATE_TABLE_AS,
    SXOP_EQ, SXOP_NE, SXOP_LT, SXOP_LE, SXOP_GT, SXOP_GE,
    SXOP_AND, SXOP_OR, SXOP_ADD, SXOP_SUB, SXOP_MUL, SXOP_DIV, SXOP_IDIV, SXOP_MOD,
    SXOP_POW, SXOP_CONCAT, SXOP_STARTS_WITH,
    SXAGG_SUM, SXAGG_COUNT, SXAGG_MIN, SXAGG_MAX, SXAGG_AVG,
    SXWIN_ROW_NUMBER, SXWIN_RANK, SXWIN_DENSE_RANK,
    SXWIN_SUM, SXWIN_COUNT, SXWIN_MIN, SXWIN_MAX, SXWIN_AVG,
    SXWIN_LAG, SXWIN_LEAD, SXWIN_FIRST_VALUE, SXWIN_LAST_VALUE, SXWIN_NTH_VALUE,
    SXWIN_PERCENT_RANK, SXWIN_CUME_DIST, SXWIN_NTILE,
    SX_INT, SX_FLOAT, SX_STRING, SX_DATE,
    SXFRAME_ROWS, SXFRAME_RANGE,
    SXFRAME_UNBOUNDED_PRECEDING, SXFRAME_PRECEDING, SXFRAME_CURRENT_ROW,
    SXFRAME_FOLLOWING, SXFRAME_UNBOUNDED_FOLLOWING,
    sql_agg_code, sql_win_ranking_code, sql_win_value_code, sql_win_dist_code,
    sql_call_is_aggregate,
)
# ⚠ THE WRITE VOCABULARY IS `arrow`-OWNED, NOT `sql_ast`-OWNED: it
# crosses `komira.plan.v1.WirePlanEnvelope.write_target`, and a
# wire vocabulary declared outside the codec's `arrow` import closure is
# one the plan-wire coverage lint structurally cannot see.
from arrow.write_target import WFMT_PARQUET, WCOMP_SNAPPY
from .sql_copy_partition import parse_partition_by


comptime INNER_ON_BEFORE_OUTER_REFUSAL = (
    "SQL not supported: a RIGHT or FULL JOIN after an INNER JOIN ... ON in"
    " one FROM. The INNER join's ON is applied as a WHERE over the whole FROM,"
    " which would drop the rows the outer join pads with NULL. Write the"
    " INNER join as a subquery in FROM, or put the outer join first."
)
"""The parser's refusal of an INNER `JOIN ... ON` followed by a RIGHT or
FULL join in one FROM list."""


def _list_literal_refusal() -> Error:
    """The refusal of a DuckDB list literal `[...]`, which this dialect has
    not got, named with the glob form of a list of files: read where an
    expression starts and where a table function's path is read."""
    return Error(
        "SQL not supported: a list `[...]`, such as the list of files"
        " of `read_csv(['a.csv', 'b.csv'])`, is not implemented; name"
        " the files with a glob pattern, as `read_csv('dir/*.csv')`"
    )


struct _Parser(Movable):
    var tokens: List[Token]
    var pos: Int
    # Flat side-table of every parsed subquery body — scalar `(SELECT ...)`,
    # predicate subqueries (`[NOT] EXISTS`, `x [NOT] IN`), and derived tables
    # (`FROM (SELECT ...) a`). Each is a `SubqueryDef` (body + kind + metadata). A
    # SX_SUBQUERY `SqlExpr` stores only its INDEX into this table (not the body),
    # so the `SqlExpr` AST never owns a `SelectStmt` (avoids the recursive-
    # destructor deadlock in the Mojo AOT compiler). Attached to the top-level
    # `SelectStmt` in `parse()`.
    var subqueries: Slab[SubqueryDef]
    # How many UNALIASED derived tables the CURRENT SELECT level has named so
    # far — DuckDB calls them `unnamed_subquery`, `unnamed_subquery2`, ...,
    # counting per FROM clause and restarting in every nested SELECT (measured
    # v1.5.3). Saved / reset / restored by `_parse_select_stmt`; see
    # `_parse_derived_table`.
    var unnamed_derived: Int
    # How many nested constructs the parser is inside right now
    # (`sql_nesting`).
    var nesting: Int
    # The computed window keys of the CURRENT SELECT level, and the refusal
    # each gets if that SELECT turns out not to aggregate. Saved / reset /
    # restored by `_parse_select_stmt`, which hands the keys to its
    # `SelectStmt.window_keys`; see `_parse_window_col`.
    var window_keys: Slab[SqlExpr]
    var window_key_refusals: List[String]

    def __init__(out self, var tokens: List[Token]):
        self.tokens = tokens^
        self.pos = 0
        self.subqueries = Slab[SubqueryDef]()
        self.unnamed_derived = 0
        self.nesting = 0
        self.window_keys = Slab[SqlExpr]()
        self.window_key_refusals = List[String]()

    @always_inline
    def _kind(self) -> UInt8:
        return self.tokens[self.pos].kind

    @always_inline
    def _is_kw(self, word: String) -> Bool:
        """The current token is the bare keyword `word`. A double-quoted
        identifier is a name, never a keyword (`"order"` is not ORDER)."""
        return _tok_is_kw(self.tokens[self.pos], word)

    @always_inline
    def _at_bare_word(self) -> Bool:
        """The current token is an identifier written without quotes, the only
        kind that can be a keyword."""
        return _tok_is_bare_word(self.tokens[self.pos])

    @always_inline
    def _advance(mut self):
        if self.pos + 1 < len(self.tokens):
            self.pos += 1

    def _expect(mut self, kind: UInt8, what: String) raises:
        if self._kind() != kind:
            raise Error("SQL syntax error: expected " + what)
        self._advance()

    def _expect_kw(mut self, word: String) raises:
        if not self._is_kw(word):
            raise Error("SQL syntax error: expected keyword '" + word + "'")
        self._advance()

    # -------------------------------------------------------------------------
    # Top-level statement (dispatch beyond SELECT — COPY / CTAS)
    # -------------------------------------------------------------------------
    def parse(mut self) raises -> SqlStatement:
        """Top-level statement: dispatch on the first keyword into `COPY` /
        `CREATE ... AS ...` / a plain query (`WITH? SELECT`), then finalize
        (trailing `;`/EOF + attach the subquery side-table). Every kind is a thin
        wrapper over a source `SelectStmt` parsed by the SAME re-entrant helpers a
        top-level query uses, so the COPY/CTAS source gets the entire SELECT
        grammar and can never drift from the query path."""
        if self._is_kw("copy"):
            var st = self._parse_copy()
            self._finalize(st)
            return st^
        if self._is_kw("create"):
            var st = self._parse_create_table_as()
            self._finalize(st)
            return st^
        self._refuse_pivot_statement()
        # else: a plain query (WITH... / SELECT...).
        var query = self._parse_query_body()
        var st = SqlStatement(STMT_QUERY, query^)
        self._finalize(st)
        return st^

    def _finalize(mut self, mut st: SqlStatement) raises:
        """Consume the optional trailing `;`, assert EOF, and attach every parsed
        subquery body (CTE bodies + the source SELECT + nested subqueries) as the
        source query's flat side-table. `SX_SUBQUERY` nodes index into it.
        Done LAST (the final use of `self.subqueries`) so the field-move leaves no
        live partial-moved `self`."""
        if self._kind() == TK_SEMI:
            self._advance()
        if self._kind() != TK_EOF:
            raise Error("SQL syntax error: unexpected trailing tokens after query")
        var subs = Slab[SubqueryDef]()
        swap(subs, self.subqueries)
        st.query.subqueries = subs^

    def _parse_nested_select(mut self) raises -> SelectStmt:
        """`_parse_select_stmt` for a SELECT inside a subquery or derived table,
        counted as one level of nesting."""
        enter_sql_nesting(self.nesting)
        var body = self._parse_select_stmt()
        self.nesting -= 1
        return body^

    def _parse_query_body(mut self) raises -> SelectStmt:
        """Parse `WITH? SELECT ...` into a `SelectStmt` (WITHOUT the trailing
        `;`/EOF or the subquery-table attach — those belong to `_finalize`). This
        is the shared query primitive: the top-level query, a `COPY (…)` source,
        and a `CREATE TABLE … AS …` body all reuse it."""
        # WITH name AS (<select>) [, name2 AS (<select>)]*  — parsed first so a
        # `WITH ...` query does not die at `_expect_kw("select")`.
        var ctes = Slab[CteDef]()
        if self._is_kw("with"):
            ctes = self._parse_with_clause()
        var stmt = self._parse_select_stmt()
        self._parse_set_operator_tail(stmt)
        stmt.ctes = ctes^
        return stmt^

    def _parse_set_operator_tail(
        mut self, mut lhs: SelectStmt, in_with_body: Bool = False
    ) raises:
        """★ Set operators. `<select> UNION [ALL | DISTINCT] | INTERSECT |
        EXCEPT <select>`.

        Without a set-operator production `_parse_select_stmt` would return
        after the first SELECT and `_finalize` would report the `UNION` keyword
        as "unexpected trailing tokens after query" — a message that names the
        symptom and not the missing clause.

        Each branch after the head is a subquery-table entry whose kind is the
        operator joining it to the branches before it (`SUBQ_UNION_ALL`,
        `SUBQ_UNION`, `SUBQ_INTERSECT`, `SUBQ_EXCEPT`). The chain is flat here;
        the binder (`sql_bind_set_op`) applies DuckDB's precedence, INTERSECT
        before UNION, UNION ALL and EXCEPT. Bare `UNION` and `UNION DISTINCT`
        are the deduplicating union; `INTERSECT DISTINCT` / `EXCEPT DISTINCT`
        are the set forms spelled out.

        ⛔ `INTERSECT ALL` / `EXCEPT ALL` ARE REFUSED BY NAME. Their bag
        results keep a row min(m, n) or max(m - n, 0) times, which needs the
        rows numbered or repeated; no plan node here does either.

        ⚠ IT LOOPS, so `A UNION ALL B UNION C` is three branches rather
        than a syntax error at the second `UNION`. Each branch is parsed by
        `_parse_select_stmt` — the SAME helper the first branch used — so a
        branch gets the whole SELECT grammar and cannot drift from it.

        ⚠ ORDER BY / LIMIT / OFFSET BELONG TO THE WHOLE CHAIN, as in DuckDB.
        On any branch before the last (the head included) they are a syntax
        error naming the clause. On the last branch they are moved off it by
        `_wrap_union_in_star_select`, which rewrites the query to
        `SELECT * FROM (<union>) <wrapper> ORDER BY ... LIMIT ...`, so the sort
        and the row window bind above the union node. In a WITH body
        (`in_with_body`) they are refused by name instead: the wrapper is a
        derived table, and a CTE body binds before the query's derived tables
        are registered.
        """
        var last = -1
        while (
            self._is_kw("union") or self._is_kw("intersect") or self._is_kw("except")
        ):
            var word = String(self.tokens[self.pos].text).upper()
            var op_name = word
            if word == "UNION" and _tok_is_kw(self.tokens[self.pos + 1], "all"):
                op_name = "UNION ALL"  # the tokens end in TK_EOF
            # ORDER BY / LIMIT / OFFSET apply to the whole set operation, so
            # they may follow only the last branch. DuckDB refuses the same
            # text with `Parser Error: syntax error at or near "<operator>"`.
            var before = String("")
            if last < 0:
                before = _tail_clause_name(lhs)
            else:
                before = _tail_clause_name(self.subqueries[last].body)
            if before != "":
                raise Error(
                    "SQL syntax error: " + before + " before " + op_name + "."
                    " ORDER BY, LIMIT and OFFSET apply to the whole " + op_name
                    + ", so they must follow its last branch."
                )
            var kind = SUBQ_UNION_ALL
            if word != "UNION":
                self._advance()  # 'intersect' / 'except'
                if self._is_kw("all"):
                    raise Error(
                        "SQL not supported: " + word + " ALL. The bag form"
                        " keeps a row min(m, n) (INTERSECT ALL) or"
                        " max(m - n, 0) (EXCEPT ALL) times, which needs the"
                        " rows of each side numbered or repeated, and no plan"
                        " node here does either yet (komira-ai/komira#1229)."
                        " " + word + " without ALL, which returns distinct"
                        " rows, is served."
                    )
                if self._is_kw("distinct"):
                    self._advance()  # 'distinct', the set form's default
                kind = SUBQ_INTERSECT if word == "INTERSECT" else SUBQ_EXCEPT
                self._append_set_branch(lhs, last, kind)
                last = len(self.subqueries) - 1
                continue
            self._advance()  # 'union'
            if self._is_kw("all"):
                self._advance()  # 'all'
            else:  # bare UNION and UNION DISTINCT: the deduplicating union
                if self._is_kw("distinct"):
                    self._advance()
                kind = SUBQ_UNION
            self._append_set_branch(lhs, last, kind)
            last = len(self.subqueries) - 1
        var tail = _tail_clause_name(self.subqueries[last].body) if last >= 0 else String("")
        if tail != "" and in_with_body:
            raise Error(
                "SQL not supported: " + tail + " after the last branch of a set"
                " operation in a WITH body. The clause applies to the whole set"
                " operation; sort or limit the query that reads the CTE instead."
            )
        if tail != "":
            self._wrap_union_in_star_select(lhs, last)

    def _append_set_branch(mut self, mut lhs: SelectStmt, last: Int, kind: UInt8) raises:
        """Parse the next branch of a set-operation chain and append it to the
        subquery table with `kind`, the operator that joins it to the branches
        before it (a `SUBQ_*` set-operator kind). `last`
        is the table index of the chain's previous branch, or -1 when `lhs`, the
        head, is the only one so far."""
        var rhs = self._parse_select_stmt()
        # ⚠ APPENDED **AFTER** THE BRANCH IS PARSED, so a nested subquery
        # inside the branch takes a LOWER index than the branch itself —
        # the same inner-before-outer ordering every other producer here
        # maintains, which is what lets the query binder pre-bind by index.
        var idx = len(self.subqueries)
        self.subqueries.append(SubqueryDef(rhs^, kind, String(""), String("")))
        if last < 0:
            lhs.union_all_idx = idx
        else:
            # Chain: hang each further branch off the PREVIOUS one, so the
            # binder walks a single-linked list from the root and never has
            # to recurse through a branch body.
            self.subqueries[last].body.union_all_idx = idx

    def _wrap_union_in_star_select(mut self, mut lhs: SelectStmt, last: Int):
        """The last branch of the union starting at `lhs` carries ORDER BY /
        LIMIT / OFFSET, which belong to the whole union. Rewrite the query to
        `SELECT * FROM (<union>) <wrapper> ORDER BY ... LIMIT ... OFFSET ...`:
        the union (head `lhs`, which carries the chain's first index) is parked
        as a derived table AFTER every branch, so its index is higher than
        theirs, and `lhs` becomes the star select over it with the clauses moved
        off the last branch. The wrapper's qualifier is `_UNION_RESULT_ALIAS`,
        which no user query can spell."""
        var rel_name = String(_UNION_RESULT_ALIAS) + "#" + String(len(self.subqueries))
        var union_head = SelectStmt()
        swap(union_head, lhs)
        self.subqueries.append(
            SubqueryDef(union_head^, SUBQ_DERIVED, String(""), rel_name, List[String]())
        )
        lhs.select_items.append(SelectItem(SqlExpr.star(), Optional[String](), True))
        lhs.from_tables.append(
            FromRelation.named(rel_name, String(_UNION_RESULT_ALIAS))
        )
        swap(lhs.order_by, self.subqueries[last].body.order_by)
        swap(lhs.limit, self.subqueries[last].body.limit)
        swap(lhs.offset, self.subqueries[last].body.offset)

    def _parse_copy(mut self) raises -> SqlStatement:
        """Parse `COPY <source> TO '<path>' [ (<opt> [, <opt>]*) ]`.
        `<source>` is either a bare table name (synthesized to `SELECT * FROM
        <table>`) or a parenthesized query `(WITH? SELECT …)`. Binds to a
        STMT_COPY statement, which `sdk_exec.engine_sql.run_sql` runs."""
        self._expect_kw("copy")
        var source: SelectStmt
        if self._kind() == TK_LPAREN:
            self._advance()  # '('
            source = self._parse_query_body()
            self._expect(TK_RPAREN, "')' to close the COPY source query")
        else:
            if self._kind() != TK_IDENT:
                raise Error("SQL syntax error: COPY expects a table name or `(SELECT ...)`")
            var tname = String(self.tokens[self.pos].text)
            self._advance()
            if self._kind() == TK_DOT:  # optional schema qualifier s.t
                self._advance()
                if self._kind() != TK_IDENT:
                    raise Error("SQL syntax error: expected identifier after '.'")
                tname = String(self.tokens[self.pos].text)
                self._advance()
            source = _select_star_from(tname)
        self._expect_kw("to")
        if self._kind() != TK_STRING:
            raise Error("SQL syntax error: COPY ... TO expects a string path")
        var dest = String(self.tokens[self.pos].text)
        self._advance()
        var partition_by = List[String]()
        var target = self._parse_copy_options(dest, partition_by)
        return SqlStatement(
            STMT_COPY, source^, dest, String(""), target.fmt, target.codec,
            False, partition_by^, target.csv.copy(),
        )

    def _parse_copy_options(
        mut self, dest: String, mut partition_by: List[String]
    ) raises -> CopyTarget:
        """Parse the parenthesized COPY option list, if any, into its
        `CopyTarget` (format, codec, CSV dialect), with the names of a
        PARTITION_BY option into `partition_by` (`sql_copy_partition` reads
        them). Each other `<name> <value>` is handed to
        `sql_copy_options.CopyOptions`, which validates them together once
        the list is closed (its header lists the options and why the
        validation waits for FORMAT). With no list the format comes from
        `dest`'s extension and the codec from the format and `dest`
        (`sql_copy_format`)."""
        if self._kind() != TK_LPAREN:
            var inferred = copy_format_from_path(dest)
            return CopyTarget(
                inferred, copy_codec_from_path(inferred, dest), CsvWriteDialect()
            )
        self._expect(TK_LPAREN, "'(' to open COPY options")
        var opts = CopyOptions()
        while True:
            if self._kind() != TK_IDENT:
                raise Error(
                    "SQL syntax error: expected a COPY option ("
                    + copy_option_list() + ")"
                )
            var opt = String(self.tokens[self.pos].text)
            self._advance()
            if opt == "partition_by":
                opts.add_partition_by(opt)
                var p = self.pos
                try:
                    parse_partition_by(self.tokens, p, partition_by)
                except e:
                    self.pos = p
                    raise e^
                self.pos = p
            else:
                opts.add(opt, self._copy_option_value())
            if self._kind() == TK_COMMA:
                self._advance()
                continue
            break
        self._expect(TK_RPAREN, "')' to close COPY options")
        return opts.finish(dest)

    def _copy_option_value(mut self) raises -> CopyOptionValue:
        """Read a COPY option VALUE -- a quoted string (as written), a bare
        or double-quoted word (lower-folded: `FORMAT "CSV"` is `FORMAT csv`,
        as in DuckDB) or an integer -- and advance past it. An option
        written with no value (followed by `,` or `)`) has the value
        COPY_VALUE_NONE, which a boolean option reads as true, as in DuckDB;
        nothing is consumed then."""
        var k = self._kind()
        var v: CopyOptionValue
        if k == TK_COMMA or k == TK_RPAREN:
            return CopyOptionValue(COPY_VALUE_NONE, String(""), 0)
        if k == TK_STRING:
            v = CopyOptionValue(COPY_VALUE_STRING, self.tokens[self.pos].text, 0)
        elif k == TK_IDENT:
            v = CopyOptionValue(
                COPY_VALUE_WORD, String(self.tokens[self.pos].text).lower(), 0
            )
        elif k == TK_INT:
            v = CopyOptionValue(
                COPY_VALUE_INT, String(""),
                Int(self._small_int_tok("COPY option value")),
            )
        else:
            raise Error("SQL syntax error: expected a COPY option value")
        self._advance()
        return v^

    def _small_int_tok(
        self,
        what: String,
        duck: String = (
            "DuckDB v1.5.3 raises a Conversion Error: the value is out of"
            " range for the destination type INT64"
        ),
    ) raises -> Int64:
        """The current TK_INT token's value, REFUSED BY NAME when the literal is
        past BIGINT. `tokenize` keeps such a
        literal's DIGITS in `text` and only its WRAPPED bits in `int_val`, so
        a slot that read `int_val` directly would answer with the wrap:
        `LIMIT 18446744073709551616` would return 0 rows, `LIMIT 18446744073709551617`
        one, `lag(v, 1, 18446744073709551615)` would default to -1. DuckDB 1.5.3
        raises `Conversion Error: Type INT128 with value <n> can't be cast
        because the value is out of range for the destination type INT64` for
        every one of these slots (MEASURED: LIMIT, OFFSET, lag/lead offset and
        default, ntile, nth_value, a ROWS frame bound)."""
        ref t = self.tokens[self.pos]
        if t.text.byte_length() > 0:
            raise Error(
                "SQL bind error: the " + what + " " + t.text + " is out of range"
                " for BIGINT (" + duck + ")"
            )
        return t.int_val

    def _parse_create_table_as(mut self) raises -> SqlStatement:
        """Parse `CREATE [OR REPLACE] TABLE [IF NOT EXISTS] <name> AS <select>`.
        The `AS` body is a query (`WITH? SELECT`, optionally parenthesized);
        binds to a STMT_CREATE_TABLE_AS statement the exec layer materializes +
        registers in the catalog under `<name>`."""
        self._expect_kw("create")
        var replace = False
        if self._is_kw("or"):
            self._advance()
            self._expect_kw("replace")
            replace = True
        self._expect_kw("table")
        if self._is_kw("if"):  # optional IF NOT EXISTS
            self._advance()
            self._expect_kw("not")
            self._expect_kw("exists")
        if self._kind() != TK_IDENT:
            raise Error("SQL syntax error: expected a table name after CREATE TABLE")
        var tname = String(self.tokens[self.pos].text)
        self._advance()
        self._expect_kw("as")
        var wrapped = False
        if self._kind() == TK_LPAREN:
            self._advance()
            wrapped = True
        var body = self._parse_query_body()
        if wrapped:
            self._expect(TK_RPAREN, "')' to close the CREATE TABLE AS body")
        return SqlStatement(
            STMT_CREATE_TABLE_AS, body^, String(""), tname, WFMT_PARQUET, WCOMP_SNAPPY, replace
        )

    def _parse_with_clause(mut self) raises -> Slab[CteDef]:
        """Parse `WITH name AS (<select>) [, name2 AS (<select>)]*` — the leading
        WITH is at the current position. Each body is a full nested SELECT parsed
        by `_parse_select_stmt` (reused, so CTE bodies get the entire grammar:
        joins, GROUP BY, HAVING, ORDER BY, LIMIT) and may head a set-operation
        chain (`_parse_set_operator_tail`). `WITH RECURSIVE` is not
        supported (raises cleanly — no recursive-CTE corpus query)."""
        self._expect_kw("with")
        if self._is_kw("recursive"):
            raise Error("SQL not supported: WITH RECURSIVE (recursive CTEs)")
        var ctes = Slab[CteDef]()
        while True:
            if self._kind() != TK_IDENT or self._is_structural_kw():
                raise Error("SQL syntax error: expected CTE name after WITH")
            var cname = String(self.tokens[self.pos].text)
            self._advance()
            self._expect_kw("as")
            self._expect(TK_LPAREN, "'(' after CTE name")
            var body = self._parse_select_stmt()
            self._parse_set_operator_tail(body, in_with_body=True)
            self._expect(TK_RPAREN, "')' to close the CTE body")
            ctes.append(CteDef(cname, body^))
            if self._kind() == TK_COMMA:
                self._advance()
                continue
            break
        return ctes^

    def _select_body_ends_here(self) -> Bool:
        """The select list is followed by the END of a SELECT body — end of
        input, `;`, `)`, or a clause keyword that may follow a FROM-less
        select list in DuckDB (WHERE / GROUP / HAVING / ORDER / LIMIT / OFFSET
        / FETCH / WINDOW / QUALIFY / a set operator)."""
        var k = self._kind()
        if k == TK_EOF or k == TK_SEMI or k == TK_RPAREN:
            return True
        return (
            self._is_kw("where") or self._is_kw("group") or self._is_kw("having")
            or self._is_kw("order") or self._is_kw("limit") or self._is_kw("offset")
            or self._is_kw("fetch") or self._is_kw("window") or self._is_kw("qualify")
            or self._is_kw("union") or self._is_kw("except") or self._is_kw("intersect")
        )

    def _parse_select_stmt(mut self) raises -> SelectStmt:
        """Parse ONE SELECT body (SELECT..LIMIT/FETCH) into a `SelectStmt`,
        WITHOUT consuming a trailing `;`/EOF and WITHOUT a leading WITH — those
        belong to the top-level driver. This is the re-entrant nested-SELECT
        primitive: a CTE body (`(SELECT ...)`) reuses it verbatim, and the
        top-level final SELECT reuses it too."""
        var stmt = SelectStmt()
        # DuckDB numbers unaliased derived tables PER SELECT LEVEL, so a nested
        # SELECT starts its own count and the enclosing one resumes after it.
        var outer_unnamed = self.unnamed_derived
        self.unnamed_derived = 0
        # Computed window keys belong to the SELECT level they are written in.
        var outer_keys = Slab[SqlExpr]()
        swap(outer_keys, self.window_keys)
        var outer_key_refusals = List[String]()
        swap(outer_key_refusals, self.window_key_refusals)
        self._expect_kw("select")
        # SELECT DISTINCT ... — a row-level distinct over the SELECT output.
        # `distinct` here is at the top of the SELECT list, DISTINCT from the
        # COUNT(DISTINCT col) form (which the aggregate parser handles inside `(`).
        if self._is_kw("distinct"):
            self._advance()
            # `DISTINCT ON (k, ...)`: ONE row per key (`sql_bind_distinct_on`).
            # `on` not followed by `(` is a column named `on`, as in DuckDB.
            if (
                self._is_kw("on")
                and self.pos + 1 < len(self.tokens)
                and self.tokens[self.pos + 1].kind == TK_LPAREN
            ):
                self._advance()
                self._expect(TK_LPAREN, "'(' after DISTINCT ON")
                stmt.distinct_on = self._parse_expr_list()
                self._expect(TK_RPAREN, "')' to close DISTINCT ON")
            else:
                stmt.distinct = True
        stmt.select_items = self._parse_select_list()
        # ★ FROM-LESS SELECT: `SELECT 7/2`, `SELECT 1 +
        # 1 AS a WHERE ...`. Recognised ONLY where the select list ends the
        # body (end of input, `;`, `)`, or a clause keyword DuckDB accepts
        # there), so a typo such as `SELECT a b c` still fails on the missing
        # FROM. Recorded as the `FROM_LESS_RELATION` relation — one row, read by
        # the binder, which refuses `SELECT *` over it in DuckDB's own words.
        var from_less = not self._is_kw("from") and self._select_body_ends_here()
        if not from_less:
            self._expect_kw("from")
        # FROM clause: table_ref ( , table_ref
        #   | [NATURAL] [INNER|CROSS] JOIN table_ref [ON pred | USING (c,...)]
        #   | [NATURAL] (LEFT|RIGHT|FULL) [OUTER] JOIN table_ref
        #                                    (ON pred | USING (c,...))
        #   | [NATURAL] (SEMI|ANTI) JOIN table_ref (ON pred | USING (c,...)) )*.
        # (`ASOF` / `POSITIONAL` JOIN are recognised and REFUSED BY NAME.)
        # INNER/CROSS/comma ON predicates are ANDed into where_pred (the binder
        # cross-joins those from_tables + filters the full predicate; the optimizer
        # folds the equi-conjuncts into inner joins). LEFT/RIGHT/FULL ON predicates
        # are kept on the join: they lower to a real OUTER-join node so the
        # unmatched rows null-extend (folding ON into WHERE would collapse that into
        # inner-join semantics). One `JoinClause` is appended per subsequent
        # relation (parallel to `from_tables[1:]`).
        #
        # ⛔ NATURAL / USING DO **NOT** FOLD INTO WHERE AT ANY KIND. Both
        # COALESCE the shared key -- one `k` out, where `ON l.k = r.k` emits `k`
        # AND `k_right` -- so the clause records the INTENT and the binder
        # derives the keys from the two schemas (which the parser cannot see).
        #
        # ⚠ BOTH WORDS ARE STRUCTURAL, OR THE ALIAS ARM EATS THEM AND THE QUERY
        # STILL ANSWERS. `FROM K NATURAL JOIN M` would parse as
        # `FROM K AS natural JOIN M` with no ON -- a bare JOIN, i.e. JK_CROSS
        # with nothing for the optimizer to push down -- and return 3x3 = 9
        # rows where DuckDB v1.5.3 returns 2, with the key emitted twice as
        # ['k','a','k_right','b']. `JOIN M USING (k)` would eat `using` as M's
        # alias and then die on `(k)` with "unexpected trailing tokens after
        # query", and `LEFT JOIN M USING (k)` would die at the ON check instead
        # -- three messages, none naming the missing production. Listing both
        # words in `_is_structural_kw` stops the silent wrong answer; the
        # productions below serve the query.
        #
        # ⚠⚠ THE SAME HOLDS FOR FOUR MORE JOIN KEYWORDS — `semi`, `anti`,
        # `asof`, `positional`. As an alias, `FROM L SEMI JOIN R ON lk = rk`
        # would parse as `FROM L AS semi JOIN R` and answer an INNER join (5
        # fanned-out rows with R's columns appended, where DuckDB v1.5.3
        # answers 3 rows of L's); `L POSITIONAL JOIN R` would answer a CROSS
        # JOIN; and the ALIASED spellings (`L AS a SEMI JOIN ...`) would die on
        # "unexpected trailing tokens" because the alias slot is already full.
        # A derived table and a `read_parquet(...)` take the same alias arm.
        # SEMI / ANTI bind to JOIN_SEMI / JOIN_ANTI; ASOF / POSITIONAL are
        # refused BY NAME.
        var where_acc: Optional[SqlExpr] = None
        # True once an INNER `JOIN ... ON` predicate has been folded into
        # WHERE: a later RIGHT or FULL join would then be filtered by it.
        var folded_inner_on = False
        if from_less:
            stmt.from_tables.append(FromRelation.named(String(FROM_LESS_RELATION)))
        else:
            stmt.from_tables.append(self._parse_table_ref())
        while True:
            if self._kind() == TK_COMMA:
                self._advance()
                stmt.from_tables.append(self._parse_table_ref())
                stmt.joins.append(JoinClause(JK_CROSS, None))
            elif (
                self._is_kw("join") or self._is_kw("inner") or self._is_kw("cross")
                or self._is_kw("left") or self._is_kw("right") or self._is_kw("full")
                or self._is_kw("natural")
                or self._is_kw("semi") or self._is_kw("anti")
                or self._is_kw("asof") or self._is_kw("positional")
            ):
                # ⛔ ASOF / POSITIONAL: refused AT THE KEYWORD, before anything
                # else is consumed — see `_refuse_unserved_join_kind`.
                self._refuse_unserved_join_kind()
                var is_natural = False
                if self._is_kw("natural"):
                    self._advance()
                    is_natural = True
                    self._refuse_unserved_join_kind()
                var jkind = JK_CROSS
                if self._is_kw("semi"):
                    # ★ SEMI / ANTI. DuckDB spells them
                    # `[NATURAL] SEMI|ANTI JOIN r (ON ... | USING (...))`, with no
                    # OUTER / INNER / LEFT in between (all three are Parser
                    # Errors there, measured v1.5.3), so the keyword is followed
                    # by JOIN or it is a syntax error at `_expect_kw` below.
                    self._advance()
                    jkind = JK_SEMI
                elif self._is_kw("anti"):
                    self._advance()
                    jkind = JK_ANTI
                elif self._is_kw("inner"):
                    self._advance()
                elif self._is_kw("cross"):
                    self._advance()
                    if is_natural:
                        raise Error(
                            "SQL syntax error: NATURAL CROSS JOIN is not a join"
                            + " kind — NATURAL derives an equi-predicate from the"
                            + " shared column names and CROSS is the absence of"
                            + " one"
                        )
                elif self._is_kw("left"):
                    self._advance()
                    jkind = JK_LEFT
                    if self._is_kw("outer"):
                        self._advance()
                elif self._is_kw("right"):
                    self._advance()
                    jkind = JK_RIGHT
                    if self._is_kw("outer"):
                        self._advance()
                elif self._is_kw("full"):
                    self._advance()
                    jkind = JK_FULL
                    if self._is_kw("outer"):
                        self._advance()
                self._expect_kw("join")
                stmt.from_tables.append(self._parse_table_ref())
                var on_pred: Optional[SqlExpr] = None
                var using_cols = List[String]()
                if self._is_kw("on"):
                    if is_natural:
                        raise Error(
                            "SQL syntax error: NATURAL JOIN takes no ON condition"
                            + " — its join columns are every name the two"
                            + " relations share. Drop NATURAL to use this ON."
                        )
                    self._advance()
                    on_pred = self._parse_expr()
                elif self._is_kw("using"):
                    if is_natural:
                        raise Error(
                            "SQL syntax error: NATURAL JOIN takes no USING list"
                            + " — its join columns are every name the two"
                            + " relations share. Use one spelling or the other."
                        )
                    self._advance()
                    using_cols = self._parse_using_list()
                if jkind == JK_SEMI or jkind == JK_ANTI:
                    # ⛔ THIS ARM PRECEDES BOTH THE KEYED ONE AND THE JK_CROSS
                    # ONE, AND EITHER ORDER ERROR IS A WRONG ANSWER. The JK_CROSS
                    # arm FOLDS the ON into WHERE — an INNER join's predicate,
                    # i.e. the very `t AS semi JOIN u` answer this arm exists to
                    # remove — and the keyed arm hands the binder a clause whose
                    # key columns it COALESCES into the output, where a SEMI
                    # emits no right column at all. The whole clause (ON, or the
                    # USING list, or NATURAL) rides to the binder unfolded.
                    var kw = String("SEMI") if jkind == JK_SEMI else String("ANTI")
                    if not on_pred and not is_natural and len(using_cols) == 0:
                        raise Error(
                            "SQL syntax error: " + kw + " JOIN requires an ON"
                            + " condition or a USING (...) list — it keeps the"
                            + " left rows that have "
                            + ("a" if jkind == JK_SEMI else "no")
                            + " match, and without a condition there is"
                            + " nothing to match on"
                        )
                    stmt.joins.append(
                        JoinClause(jkind, on_pred^, is_natural, using_cols^)
                    )
                elif is_natural or len(using_cols) > 0:
                    # NATURAL / USING at ANY kind — a KEYED join. Nothing is
                    # folded into WHERE and nothing is carried as a predicate:
                    # the binder resolves the key NAMES against the two schemas
                    # and emits the coalescing projection. ⚠ This arm precedes
                    # the JK_CROSS one deliberately — routing `JOIN M USING (k)`
                    # through it would produce a JOIN_CROSS with no predicate,
                    # which is exactly the 3x3-for-2-rows defect.
                    stmt.joins.append(
                        JoinClause(jkind, None, is_natural, using_cols^)
                    )
                elif jkind == JK_CROSS:
                    # INNER / CROSS / bare JOIN — ON folds into WHERE (as before).
                    if on_pred:
                        where_acc = _and_into(where_acc^, on_pred.take())
                        folded_inner_on = True
                    stmt.joins.append(JoinClause(JK_CROSS, None))
                else:
                    # LEFT / RIGHT / FULL — the ON stays on the OUTER-join node.
                    if not on_pred:
                        raise Error("SQL syntax error: OUTER JOIN requires an ON condition")
                    # ⛔ An INNER ON folded into WHERE is applied above this
                    # join. Above a LEFT join that is the same answer (the
                    # rows it pads keep the earlier relations' columns), but
                    # a RIGHT or FULL join pads the earlier relations with
                    # NULL, and the folded predicate would drop those rows.
                    if folded_inner_on and (jkind == JK_RIGHT or jkind == JK_FULL):
                        raise Error(INNER_ON_BEFORE_OUTER_REFUSAL)
                    stmt.joins.append(JoinClause(jkind, on_pred^))
            else:
                break

        if self._is_kw("where"):
            self._advance()
            where_acc = _and_into(where_acc^, self._parse_expr())
        stmt.where_pred = where_acc^

        if self._is_kw("group"):
            self._advance()
            self._expect_kw("by")
            stmt.group_by = self._parse_expr_list()

        if self._is_kw("having"):
            self._advance()
            stmt.having_pred = self._parse_expr()

        if self._is_kw("qualify"):
            self._advance()
            stmt.qualify_pred = self._parse_expr()

        if self._is_kw("order"):
            self._advance()
            self._expect_kw("by")
            stmt.order_by = self._parse_order_list()

        # ---------------------------------------------------------------------
        # THE ROW-WINDOW CLAUSES: LIMIT / FETCH / OFFSET.
        #
        # ⚠ A LOOP, NOT A LADDER. DuckDB accepts `LIMIT n OFFSET m` AND
        # `OFFSET m LIMIT n` (measured, v1.5.3), so neither clause can be nested
        # inside the other's arm; each may appear at most once, in either order.
        # It does NOT accept MySQL's `LIMIT m, n` — that is a Parser Error there
        # (also measured), so the comma form falls out of the loop and dies at
        # `_finalize` as a trailing token, which is the right answer.
        #
        # ⛔ WITHOUT THE `offset` ARM the `offset` ident falls through to
        # `_finalize` and raises "unexpected trailing tokens after query" — a
        # message naming the symptom, not the clause. ClickBench Q38 Q39 Q40
        # Q41 Q42 each end in `LIMIT 10 OFFSET <m>`.
        # ---------------------------------------------------------------------
        var saw_limit = False
        var saw_offset = False
        while True:
            if self._is_kw("limit"):
                if saw_limit:
                    raise Error("SQL syntax error: duplicate LIMIT clause")
                saw_limit = True
                self._advance()
                if self._kind() != TK_INT:
                    raise Error("SQL syntax error: LIMIT expects an integer")
                stmt.limit = Int(self._small_int_tok("LIMIT"))
                self._advance()
            elif self._is_kw("fetch"):
                # TPC-H spec row-limit form: FETCH FIRST|NEXT <int> ROW[S] ONLY.
                if saw_limit:
                    raise Error(
                        "SQL syntax error: duplicate LIMIT/FETCH clause"
                    )
                saw_limit = True
                self._advance()  # fetch
                if self._is_kw("first") or self._is_kw("next"):
                    self._advance()
                if self._kind() != TK_INT:
                    raise Error(
                        "SQL syntax error: FETCH FIRST expects an integer"
                    )
                stmt.limit = Int(self._small_int_tok("FETCH FIRST count"))
                self._advance()
                if self._is_kw("rows") or self._is_kw("row"):
                    self._advance()
                if self._is_kw("only"):
                    self._advance()
            elif self._is_kw("offset"):
                if saw_offset:
                    raise Error("SQL syntax error: duplicate OFFSET clause")
                saw_offset = True
                self._advance()  # offset
                if self._kind() != TK_INT:
                    # Covers `OFFSET -1` too: the tokenizer emits `-` as its own
                    # token, so a negative literal never reaches TK_INT. DuckDB
                    # refuses the same input one tier later with
                    # "LIMIT/OFFSET cannot be negative"; refusing it here is the
                    # same fail-closed answer.
                    raise Error("SQL syntax error: OFFSET expects an integer")
                stmt.offset = Int(self._small_int_tok("OFFSET"))
                self._advance()
                # `OFFSET m ROW` / `OFFSET m ROWS` — the SQL-standard noise
                # words that pair with FETCH FIRST.
                if self._is_kw("rows") or self._is_kw("row"):
                    self._advance()
            else:
                break

        # A DuckDB clause keyword this grammar has no production for is NAMED
        # here rather than reported as "unexpected trailing tokens" (or as a
        # missing ')' one level up, in a nested SELECT).
        self._refuse_unsupported_clause()
        self.unnamed_derived = outer_unnamed
        # A computed window key is served only where the SELECT aggregates
        # (the window then runs over the groups); elsewhere it is refused here,
        # once the whole SELECT is known.
        swap(stmt.window_keys, self.window_keys)
        if len(stmt.window_keys) > 0 and not _select_is_grouped(stmt):
            raise Error(self.window_key_refusals[0])
        swap(self.window_keys, outer_keys)
        swap(self.window_key_refusals, outer_key_refusals)
        # A nested SELECT body ends at ')' (CTE) or the top-level trailing
        # ';'/EOF — the caller (parse / _parse_with_clause) consumes those.
        return stmt^

    def _refuse_unserved_join_kind(self) raises:
        """⛔ `ASOF` / `POSITIONAL` JOIN — REFUSED BY NAME, at the keyword.

        Without the refusal both are SILENT WRONG ANSWERS: if neither word
        were structural, `L ASOF JOIN R ON lk >= rk` would bind as
        `L AS asof JOIN R` — an ordinary inequality join returning EVERY match
        instead of the nearest one — and `L POSITIONAL JOIN R` as a bare
        CROSS JOIN (30 rows where DuckDB v1.5.3 answers 6).

        ⚠ THE TWO REFUSALS ARE NOT THE SAME CLAIM. POSITIONAL has no operator
        anywhere in this engine. ASOF has a NODE — `PLAN_ASOF_JOIN`, a LEFT
        as-of join (`LogicalPlan.asof_join`) that `run_plan` lowers
        (`lowering.cut_asof`) and runs over CSV and Parquet leaves, held to
        DuckDB's ASOF LEFT JOIN by `test_run_plan_asof`
        (`komira_engine_linked_conformance`) — and
        no SQL LOWERING (ON -> equi-keys + one inequality -> strategy; an
        INNER `ASOF JOIN` -> the LEFT node plus a matched-row filter). The
        message names the node and the missing lowering and claims nothing
        more.
        """
        if self._is_kw("asof"):
            raise Error(
                "SQL not supported: ASOF JOIN at the SQL door. An as-of join"
                " pairs each left row with the NEAREST right row satisfying its"
                " inequality (e.g. the latest price at or before each trade)."
                " The engine's as-of node (PLAN_ASOF_JOIN, built by"
                " LogicalPlan.asof_join) has no SQL lowering yet, and binding"
                " the query as an ordinary join would return EVERY matching"
                " right row instead of the nearest one, under the same column"
                " names. It is refused rather than approximated."
            )
        if self._is_kw("positional"):
            raise Error(
                "SQL not supported: POSITIONAL JOIN. It pairs the n-th row of"
                " each side BY POSITION (padding the shorter side with NULLs);"
                " this engine has no positional-zip operator, and binding it as"
                " an ordinary join would return the CROSS product. It is refused"
                " rather than approximated."
            )

    def _refuse_unsupported_clause(self) raises:
        """Name the DuckDB clause keywords this grammar has NO production for,
        and a QUALIFY written twice or after ORDER BY / LIMIT.

        ⚠ EVERY WORD HERE IS ALSO IN `_is_structural_kw`, AND THAT IS WHAT
        MAKES THIS REACHABLE. Without the stop-list row the implicit-alias grab
        eats the keyword first (`FROM t QUALIFY ...` read as `FROM t AS qualify`)
        and the query dies one token later on a message that names neither the
        clause nor the grab. DuckDB v1.5.3 reserves every one of these words in
        the table-alias position (measured: `SELECT * FROM t qualify` is a
        Parser Error there), so the stop-list rows cost no query DuckDB accepts.
        """
        if not self._at_bare_word():
            return
        ref w = self.tokens[self.pos].text
        if w == "qualify":
            raise Error(
                "SQL syntax error: QUALIFY is written once, before ORDER BY,"
                " LIMIT and OFFSET"
            )
        if w == "window":
            raise Error(
                "SQL not supported: a named WINDOW clause. Write the window"
                " specification inline in each OVER (...)."
            )
        if w == "pivot" or w == "unpivot":
            # `_parse_table_ref` takes a PIVOT / UNPIVOT that follows a FROM
            # relation; one that reaches here follows something else (a JOIN's
            # ON, a WHERE, a GROUP BY).
            var kw = String(w).upper()
            raise Error(
                "SQL not supported: " + kw + " here. It is served directly"
                " after one FROM relation (`FROM t " + kw + " (...)`); to"
                " reshape a join or a filtered relation, put it in a derived"
                " table: `FROM (SELECT ...) " + kw + " (...)`."
            )
        if w == "tablesample" or (
            w == "using"
            and self.pos + 1 < len(self.tokens)
            and _tok_is_kw(self.tokens[self.pos + 1], "sample")
        ):
            raise Error(
                "SQL not supported: TABLESAMPLE / USING SAMPLE (row sampling)."
                " Silently scanning every row instead would answer a different"
                " question, so the sample clause is refused."
            )
        # An operator word a WHERE / HAVING expression stopped on
        # (`WHERE s GLOB 'a*'`) is named the same way the SELECT list names it.
        self._refuse_unserved_operator_word()

    def _parse_table_ref(mut self) raises -> FromRelation:
        """Parse one FROM relation (`_parse_table_ref_base`) and each
        `PIVOT (...)` / `UNPIVOT (...)` clause that follows it, each reshaping
        the relation before it (`_parse_pivot_clause`)."""
        var rel = self._parse_table_ref_base()
        while self._is_kw("pivot") or self._is_kw("unpivot"):
            rel = self._parse_pivot_clause(rel^)
        return rel^

    def _parse_table_ref_base(mut self) raises -> FromRelation:
        """Parse one FROM relation: `ident [. ident] [AS ident]`, a
        `read_parquet('path')` table-valued function, OR a `(SELECT ...) alias`
        derived table. A schema qualifier (`s.t`) keeps the last component;
        the alias (`t AS a` / `t a`) is RECORDED on the `FromRelation` (it is
        load-bearing for correlated-subquery inner/outer column classification)."""
        # Derived table: `(SELECT ...) alias`. Parked in the subquery
        # side-table (SUBQ_DERIVED); the binder inlines it via the CTE scope.
        if self._kind() == TK_LPAREN:
            return self._parse_derived_table()
        if self._kind() == TK_STRING:
            return self._parse_replacement_scan()
        if self._kind() != TK_IDENT:
            raise Error("SQL syntax error: expected table name in FROM")
        var name = String(self.tokens[self.pos].text)
        # ⛔ `LATERAL (...)` — a subquery that may reference the relations to its
        # left. Without this arm `lateral` is read as a TABLE NAME and the
        # query dies one token later on "unexpected trailing tokens".
        if (
            name == "lateral"
            and self._at_bare_word()
            and self.pos + 1 < len(self.tokens)
            and self.tokens[self.pos + 1].kind == TK_LPAREN
        ):
            raise Error(
                "SQL not supported: LATERAL (a subquery that references columns"
                " of the relations before it in FROM). Express the correlation"
                " as a JOIN on the correlated columns, or as a correlated"
                " `WHERE [NOT] EXISTS (...)`."
            )
        # `generate_series(...)` / `range(...)`: a table function that reads no
        # input. Only in FROM: the scalar spelling stays a refused function.
        if (
            (name == "generate_series" or name == "range")
            and self.pos + 1 < len(self.tokens)
            and self.tokens[self.pos + 1].kind == TK_LPAREN
        ):
            return self._parse_series_call(name)
        # Table-valued function: read_parquet('path') / read_csv / read_json /
        # read_avro / read_orc / iceberg_scan. The ident is lower-folded by the tokenizer, so compare
        # directly.
        #
        # ⭐ `read_avro` is the SQL spelling of an Avro file.
        # DuckDB's side resolves the same name once
        # `INSTALL avro; LOAD avro;` has run (verified: a bad path
        # fails at the PATH ARGUMENT, not at the function name — contrast
        # `read_arrow`, which fails at the NAME), so avro is the one non-native
        # format where an apples-to-apples parity arm is buildable.
        if (
            (name == "read_parquet" or name == "read_csv" or name == "read_json"
             or name == "read_ndjson" or name == "read_json_auto"
             or name == "read_csv_auto" or name == "read_avro"
             or name == "read_orc"
             or name == "iceberg_scan")
            and self.pos + 1 < len(self.tokens)
            and self.tokens[self.pos + 1].kind == TK_LPAREN
        ):
            # ⚠ THE AVRO, ORC AND ICEBERG TESTS MUST PRECEDE THE
            # `!= "read_parquet"` CATCH-ALL.
            # That elif is a DEFAULT-TO-JSON, not a JSON test: adding a spelling
            # to the clause above without a branch here would bind
            # `read_avro('f.avro')` as JSONL and hand the JSON prefix inferrer
            # an OCF container header (and `read_orc('f.orc')` as JSONL over an
            # ORC footer, and `iceberg_scan('t')` as JSONL over a table
            # directory).
            var kind: UInt8 = TVF_PARQUET
            if name == "read_csv" or name == "read_csv_auto":
                kind = TVF_CSV
            elif name == "read_avro":
                kind = TVF_AVRO
            elif name == "read_orc":
                kind = TVF_ORC
            elif name == "iceberg_scan":
                kind = TVF_ICEBERG
            elif name != "read_parquet":
                kind = TVF_JSON
            self._advance()  # func name -> now at '('
            self._expect(TK_LPAREN, "'('")
            if self._kind() == TK_LBRACK:
                raise _list_literal_refusal()
            if self._kind() != TK_STRING:
                raise Error(
                    "SQL syntax error: " + name + " expects a string path"
                )
            var path = String(self.tokens[self.pos].text)
            self._advance()  # the quoted path
            # `read_csv` / `read_json` take DuckDB's trailing `name=value`
            # option list. Every option that is a CSV/JSON DIALECT concept is
            # REFUSED BY NAME on the other kinds — see
            # `_refuse_option_for_kind`.
            #
            # ⛔ AN OPTION THE KIND DOES NOT READ MUST NOT PARSE CLEAN. A key in
            # `_parse_tvf_options`' allowlist (`header`, `delim`/`sep`, `skip`,
            # `quote`, `escape`, `parallel`, `compression`, `auto_detect`)
            # that is accepted for ANY kind is recorded on a `TvfOptions` the
            # avro or parquet binder never reads, so
            # `read_avro('f.avro', delim='|')` or
            # `read_parquet('f.parquet', header=false, delim='|')` would PARSE
            # CLEAN and drop the option silently, which is the one outcome the
            # module note at `sql_ast.mojo` says is worse than raising.
            #
            # The blanket avro and orc refusal below stands beside the per-key guards,
            # which would also catch it: it names the whole shape in one
            # sentence and fires before the first option is even read.
            if (kind == TVF_AVRO or kind == TVF_ORC) and self._kind() == TK_COMMA:
                var carrier = String(" an ORC file carries its schema and its codec in its footer,")
                if kind == TVF_AVRO:
                    carrier = String(" an Avro OCF carries its writer schema and its codec in the container header,")
                raise Error(
                    "SQL not supported: " + name + "('" + path + "', ...) takes NO"
                    + " options —" + carrier + " so there is no dialect to"
                    + " steer and nothing an option could mean. It is REJECTED"
                    + " rather than ignored — an ignored option can change the"
                    + " result silently."
                )
            var opts = self._parse_tvf_options(name, kind)
            self._expect(TK_RPAREN, "')'")
            var tvf_alias = self._parse_optional_alias()
            # An unaliased table function answers to the function name as
            # written, as in DuckDB v1.5.3 (`GetAlias` in
            # bind_table_function.cpp): `read_parquet.k` over
            # `FROM read_parquet('p')`. With no name it would answer to
            # nothing, and inside a subquery body `read_parquet.k` would be
            # taken for an outer reference.
            if tvf_alias == "":
                tvf_alias = name
            # ⛔ EVERY KIND CARRIES ITS `opts`, PARQUET INCLUDED. An early
            # `return FromRelation.tvf(path, tvf_alias)` for parquet would drop
            # the parsed `TvfOptions` on the floor. The per-key kind guards in
            # `_parse_tvf_options` refuse every CSV or JSON option BY NAME, so
            # a parquet `opts` holds only `hive_partitioning`; routing it
            # through `tvf_of` keeps that option, and the next one added
            # without a guard, from being silently dropped instead of merely
            # mis-honored. A DROP is
            # invisible; a wrong value is findable.
            return FromRelation.tvf_of(path, kind, opts^, tvf_alias)
        self._advance()
        if self._kind() == TK_DOT:
            self._advance()
            if self._kind() != TK_IDENT:
                raise Error("SQL syntax error: expected identifier after '.'")
            name = String(self.tokens[self.pos].text)
            self._advance()
        var tbl_alias = self._parse_optional_alias()
        return FromRelation.named(name, tbl_alias)

    def _parse_series_call(mut self, name: String) raises -> FromRelation:
        """`generate_series(a [, b [, step]])` / `range(...)` in FROM, with an
        optional alias and, after an explicit alias, a column-name list
        (`AS t(d)`). Each argument is any expression, kept as the literal
        facts of a `SeriesArg` (the binder refuses what is not a literal, by
        name). An unaliased call answers to the function name, as in DuckDB."""
        var call = SeriesCall(name)
        self._advance()  # the function name
        self._expect(TK_LPAREN, "'('")
        if self._kind() != TK_RPAREN:
            while True:
                var e = self._parse_expr()
                call.args.append(_series_arg_of(e))
                if self._kind() == TK_COMMA:
                    self._advance()
                    continue
                break
        self._expect(TK_RPAREN, "')'")
        var rel_alias = self._parse_optional_alias()
        if rel_alias == "":
            rel_alias = name
        elif self._kind() == TK_LPAREN:
            self._advance()  # '('
            while True:
                if self._kind() != TK_IDENT:
                    raise Error(
                        "SQL syntax error: expected column name in a"
                        " table-function column list"
                    )
                call.column_names.append(String(self.tokens[self.pos].text))
                self._advance()
                if self._kind() == TK_COMMA:
                    self._advance()
                    continue
                break
            self._expect(
                TK_RPAREN, "')' to close the table-function column list"
            )
        return FromRelation.series_of(call^, rel_alias)

    def _parse_replacement_scan(mut self) raises -> FromRelation:
        """★ `FROM 'path/f.parquet'` — DuckDB's REPLACEMENT SCAN:
        a quoted FILE PATH in FROM reads the
        file, the reader chosen by its EXTENSION. MEASURED v1.5.3: `SELECT *
        FROM 'rs/t1.parquet'` answers the file, `SELECT t1.k FROM
        'rs/t1.parquet'` resolves — the relation is NAMED after the file STEM —
        and an alias replaces that name, as for any table.

        It is the SAME relation `read_parquet('path')` / `read_csv('path')` /
        `read_json('path')` builds (default options), so it answers what those
        answer.

        ⛔ AN EXTENSION THIS DOOR DOES NOT MAP IS REFUSED BY NAME, NOT GUESSED:
        `.parquet` -> parquet, `.csv` -> csv, `.json` / `.jsonl` / `.ndjson` ->
        json. DuckDB also sniffs `.tsv` (a TAB delimiter this reader does not
        auto-detect) and compressed suffixes (`.csv.gz`); reading either as a
        plain comma CSV would answer a different table."""
        var path = String(self.tokens[self.pos].text)
        var kind = _replacement_scan_kind(path)
        self._advance()  # the quoted path
        var rel_name = self._parse_optional_alias()
        if rel_name == "":
            rel_name = _file_stem(path)
        return FromRelation.tvf_of(path, kind, TvfOptions(), rel_name)

    def _tvf_bool_arg(mut self, fname: String, key: String) raises -> Bool:
        """Consume a `true` / `false` option value (the tokenizer lower-folds
        both to `TK_IDENT`; a double-quoted `"true"` is a name, not a value)."""
        if self._is_kw("true"):
            self._advance()
            return True
        if self._is_kw("false"):
            self._advance()
            return False
        raise Error(
            "SQL syntax error: " + fname + " option '" + key
            + "' expects TRUE or FALSE"
        )

    def _tvf_str_arg(mut self, fname: String, key: String) raises -> String:
        """Consume a single-quoted option value."""
        if self._kind() != TK_STRING:
            raise Error(
                "SQL syntax error: " + fname + " option '" + key
                + "' expects a quoted string"
            )
        var v = String(self.tokens[self.pos].text)
        self._advance()
        return v^

    def _refuse_option_for_kind(
        self, fname: String, key: String, kind: UInt8, belongs_to: String,
    ) raises:
        """Refuse a DIALECT option on a kind that has no dialect, BY NAME.

        ⛔ WITHOUT THIS GUARD AN OPTION IS A SILENT WRONG ANSWER. A key the
        kind does not read would be accepted and then never looked at, so
            SELECT * FROM read_parquet('f.parquet', header=false, delim='|')
        would parse CLEAN and ignore both options. DuckDB v1.5.3 rejects every
        one of them on `read_parquet` ("Invalid named parameter"), so this is
        not a dialect difference — accepting it would be an accept-and-ignore
        where the reference engine refuses.

        The same holds for `read_json`, one layer deeper: the parser DOES hand
        `opts` to the JSON arm, but the JSON schema binder takes a bare `path`
        and has no `TvfOptions` parameter at all.

        REFUSED, NOT PLUMBED, AND THE REASON IS THE FORMAT ITSELF. There is no
        meaning to plumb: a parquet file is SELF-DESCRIBING (its footer carries
        the column names, the physical types and the per-column-CHUNK codec)
        and JSONL records are SELF-DELIMITING (one JSON object per line, values
        tagged by the JSON grammar). Neither has a header line, a delimiter, a
        quote character or a type-inference pass for an option to steer."""
        var why = String("")
        if kind == TVF_PARQUET:
            why = (
                " A parquet file is SELF-DESCRIBING: its footer carries the"
                + " column names, the physical types and the per-column-chunk"
                + " codec, so there is no header line, delimiter, quote"
                + " character or type-inference pass for this option to steer"
                + " (and the codec is per chunk, not per file)."
            )
        elif kind == TVF_JSON:
            why = (
                " JSONL records are SELF-DELIMITING — one JSON object per"
                + " line, with every value tagged by the JSON grammar itself —"
                + " so there is no header line, delimiter or quote character"
                + " for this option to steer."
            )
        elif kind == TVF_AVRO:
            why = (
                " An Avro OCF carries its writer schema and its codec in the"
                + " container header, so there is no dialect to steer."
            )
        elif kind == TVF_ICEBERG:
            why = (
                " An Iceberg table's metadata names its schema and its files,"
                + " so there is no dialect for this option to steer."
            )
        raise Error(
            "SQL not supported: " + fname + " option '" + key + "' is a "
            + belongs_to + " option and means nothing here." + why
            + " It is REJECTED rather than ignored — an ignored option can"
            + " change the result silently."
        )

    def _parse_tvf_options(
        mut self, fname: String, kind: UInt8,
    ) raises -> TvfOptions:
        """Parse the trailing `, name = value` option list of a `read_csv` /
        `read_json` / `read_parquet` / `iceberg_scan` call, positioned just after the path literal and returning
        with the cursor on the closing `')'`.

        THE ALLOWLIST IS THE POINT. Three classes, and every option is in exactly
        one of them:

          1. SEMANTIC — it changes what the result IS (`all_varchar`, `header`,
             `delim`, `skip`, `hive_partitioning`, and for `iceberg_scan`
             `allow_moved_paths` and `snapshot_from_id`). Recorded on `TvfOptions`; the binder honors it.
          2. NEUTRAL-BY-VALUE — it changes only HOW the engine gets there
             (`parallel`, `auto_detect=true`), or it restates something our
             reader derives for itself and AGREES with (`compression=` matching
             the path's own extension; `quote`/`escape` at their RFC-4180
             values; `format='newline_delimited'` for JSONL). Accepted, no field.
             ⚠ `parallel=false` is neutral for the VALUES and is NOT neutral for
             a benchmark: it scope-locks DuckDB to one thread while this engine
             reads with its whole pool. Accepting it here is correct for the
             SEMANTICS and must be stated wherever such a cell's ratio is
             reported — it is not an apples-to-apples wall.
          3. EVERYTHING ELSE — raises, naming the option. Silently dropping an
             unrecognized option is how a reader returns the right row count
             with the wrong values.

        ⛔ AND THE CLASSES ARE PER KIND, NOT GLOBAL. A key in
        class 1 or 2 for one kind can be MEANINGLESS for another, and a
        meaningless option is class 3 — `_refuse_option_for_kind` raises on it,
        naming the option and saying why the format has nothing for it to
        steer. Without the per-kind check `read_parquet('f.parquet',
        header=false)` would parse clean and change nothing.
        """
        var opts = TvfOptions()
        while self._kind() == TK_COMMA:
            self._advance()  # ','
            if self._kind() != TK_IDENT:
                raise Error(
                    "SQL syntax error: expected an option name inside " + fname
                    + "(...)"
                )
            var key = String(self.tokens[self.pos].text)
            self._advance()
            if self._kind() != TK_EQ:
                raise Error(
                    "SQL syntax error: " + fname + " option '" + key
                    + "' must be written name=value"
                )
            self._advance()  # '='

            if key == "all_varchar":
                if kind != TVF_CSV:
                    raise Error(
                        "SQL not supported: 'all_varchar' is a read_csv option"
                    )
                opts.all_varchar = self._tvf_bool_arg(fname, key)
            elif key == "header" or key == "has_header":
                if kind != TVF_CSV:
                    self._refuse_option_for_kind(fname, key, kind, "read_csv")
                opts.has_header = self._tvf_bool_arg(fname, key)
            elif key == "delim" or key == "sep" or key == "delimiter":
                if kind != TVF_CSV:
                    self._refuse_option_for_kind(fname, key, kind, "read_csv")
                var d = self._tvf_str_arg(fname, key)
                if len(d.as_bytes()) != 1:
                    raise Error(
                        "SQL not supported: " + fname + " '" + key + "'='" + d
                        + "' — only a SINGLE-byte delimiter is supported"
                    )
                opts.delimiter = d.as_bytes()[0]
            elif key == "quote":
                if kind != TVF_CSV:
                    self._refuse_option_for_kind(fname, key, kind, "read_csv")
                var q = self._tvf_str_arg(fname, key)
                if q != '"':
                    raise Error(
                        "SQL not supported: " + fname + " quote='" + q
                        + "' — this reader is RFC-4180 (quote='\"') only"
                    )
            elif key == "escape":
                if kind != TVF_CSV:
                    self._refuse_option_for_kind(fname, key, kind, "read_csv")
                var e = self._tvf_str_arg(fname, key)
                if e != '"':
                    raise Error(
                        "SQL not supported: " + fname + " escape='" + e
                        + "' — this reader is RFC-4180 (escape='\"',"
                        + " i.e. doubled quotes) only"
                    )
            elif key == "auto_detect" or key == "autodetect":
                # DuckDB v1.5.3 declares `auto_detect` on read_csv AND on
                # read_json (both infer a schema from a sample). A parquet /
                # avro read has nothing to auto-detect — the schema is in the
                # file — so the option is meaningless there, not merely
                # unimplemented.
                if kind != TVF_CSV and kind != TVF_JSON:
                    self._refuse_option_for_kind(
                        fname, key, kind, "read_csv / read_json"
                    )
                if not self._tvf_bool_arg(fname, key):
                    raise Error(
                        "SQL not supported: " + fname
                        + " auto_detect=false requires an explicit columns={...}"
                        + " list, which this binder does not implement"
                    )
            elif key == "parallel":
                # Class 2: an execution knob on DuckDB's side. See the docstring
                # — accepted for the VALUES, reportable for the WALL.
                #
                # ⚠ read_csv ONLY. DuckDB v1.5.3 declares `parallel` on
                # `read_csv` and NOT on `read_json` / `read_parquet`, so
                # accepting it elsewhere would accept a spelling the reference
                # engine itself rejects. Even where DuckDB has no opinion the
                # refusal is the right call: refusing a knob we do not
                # honor is a graded gap, accepting it is a lie.
                if kind != TVF_CSV:
                    self._refuse_option_for_kind(fname, key, kind, "read_csv")
                _ = self._tvf_bool_arg(fname, key)
            elif key == "compression":
                # ⚠ TEXT FORMATS ONLY. `compression` is a real DuckDB named
                # parameter on `read_csv` and `read_json`, where the WHOLE FILE
                # is wrapped in one codec our readers derive from the path
                # extension. Parquet's codec is per COLUMN CHUNK and lives in
                # the footer, so a file-level `compression=` cannot name it —
                # honoring it is impossible and accepting it is a silent lie.
                if kind != TVF_CSV and kind != TVF_JSON:
                    self._refuse_option_for_kind(
                        fname, key, kind, "read_csv / read_json"
                    )
                # Our readers derive the codec from the path extension. A stated
                # codec that AGREES is redundant; one that disagrees would make
                # two engines read different bytes, so it raises.
                var c = self._tvf_str_arg(fname, key).lower()
                if c != "auto" and c != "none" and c != "uncompressed" \
                        and c != "gzip" and c != "gz" and c != "zstd" \
                        and c != "zst":
                    raise Error(
                        "SQL not supported: " + fname + " compression='" + c
                        + "' — this reader derives the codec from the path"
                        + " extension and handles none / gzip / zstd"
                    )
            elif key == "hive_partitioning":
                if kind != TVF_PARQUET:
                    self._refuse_option_for_kind(
                        fname, key, kind, "read_parquet"
                    )
                opts.hive_partitioning = hive_partitioning_value(
                    self._tvf_bool_arg(fname, key)
                )
            elif key == "allow_moved_paths":
                if kind != TVF_ICEBERG:
                    self._refuse_option_for_kind(
                        fname, key, kind, "iceberg_scan"
                    )
                opts.allow_moved_paths = self._tvf_bool_arg(fname, key)
            elif key == "snapshot_from_id":
                if kind != TVF_ICEBERG:
                    self._refuse_option_for_kind(
                        fname, key, kind, "iceberg_scan"
                    )
                if self._kind() != TK_INT:
                    raise Error(
                        "SQL syntax error: " + fname + " option '" + key
                        + "' expects an integer snapshot id"
                    )
                opts.snapshot_from_id = Optional[Int64](
                    self._small_int_tok("snapshot_from_id")
                )
                self._advance()
            elif key == "skip":
                if kind != TVF_CSV:
                    self._refuse_option_for_kind(fname, key, kind, "read_csv")
                if self._kind() == TK_MINUS:
                    self._advance()  # '-'
                    if self._kind() == TK_INT:
                        var digits = String(self.tokens[self.pos].int_val)
                        if self.tokens[self.pos].text.byte_length() > 0:
                            digits = String(self.tokens[self.pos].text)
                        raise Error(
                            "SQL not supported: " + fname + " skip=-" + digits
                            + " — skip is the number of lines to skip at the"
                            + " start of the file and must be 0 or more"
                            + " (DuckDB refuses a negative skip too)"
                        )
                    raise Error(
                        "SQL syntax error: " + fname + " option 'skip' expects"
                        + " a whole number of lines (0 or more)"
                    )
                if self._kind() != TK_INT:
                    raise Error(
                        "SQL syntax error: " + fname + " option 'skip' expects"
                        + " a whole number of lines (0 or more)"
                    )
                opts.skip = Int(self._small_int_tok("skip"))
                self._advance()
            elif key == "format":
                if kind != TVF_JSON:
                    raise Error(
                        "SQL not supported: 'format' is a read_json option"
                    )
                opts.json_format = json_format_value(self._tvf_str_arg(fname, key))
            else:
                raise Error(
                    "SQL not supported: " + fname + " option '" + key
                    + "' is not implemented. It is REJECTED rather than ignored"
                    + " — an ignored option can change the result silently."
                )
        return opts^

    def _parse_derived_table(mut self) raises -> FromRelation:
        """Parse `(SELECT ...) alias [(c1, c2, ...)]` — a derived table (+the
        optional column-list rename). The body is a full nested SELECT parsed by
        the re-entrant `_parse_select_stmt` (so it gets the entire grammar). It is
        parked in the subquery side-table with kind `SUBQ_DERIVED`, its relation
        key (`<alias>#<subquery index>`, below), and any column-list rename; the
        parser emits a `named(key, alias)` relation, and the query binder binds the
        body into the CTE scope under the key (applying the column-list rename to
        its output columns) so it resolves through the named-derived-relation
        path a CTE uses."""
        self._advance()  # '('
        if not self._is_kw("select"):
            raise Error("SQL syntax error: expected SELECT in a derived table")
        # The level covers the set operations' branches too: each one may
        # hold a derived table of its own.
        enter_sql_nesting(self.nesting)
        var body = self._parse_select_stmt()
        self._parse_set_operator_tail(body)
        self.nesting -= 1
        self._expect(TK_RPAREN, "')' to close the derived table")
        var d_alias = self._parse_optional_alias()
        # ★ AN UNALIASED DERIVED TABLE. DuckDB v1.5.3
        # accepts `FROM (SELECT ...)` and names it `unnamed_subquery`, then
        # `unnamed_subquery2`, ... — counting only the UNALIASED ones of one
        # FROM clause and restarting in every nested SELECT (measured:
        # `SELECT unnamed_subquery2.b FROM (SELECT 1 AS a), (SELECT 2 AS b)` is
        # 2; `... FROM (SELECT 1 AS a) x, (SELECT 2 AS b)` names the second
        # `unnamed_subquery`; `SELECT unnamed_subquery.a FROM (SELECT * FROM
        # (SELECT 1 AS a))` is 1).
        #
        # ⚠ TWO NAMES, ON PURPOSE, for EVERY derived table. The QUALIFIER is
        # the user's alias or DuckDB's synthetic name (`rel_alias`); the
        # RELATION NAME — the key the binder registers the body under in the
        # statement-wide derived-relation scope — is that plus `#<subquery
        # index>`. The scope is ONE per statement while aliases are scoped to
        # their own SELECT level (two nested unaliased tables are BOTH
        # `unnamed_subquery`; a derived `t` inside an IN body is not the `t`
        # of the top FROM), and `#` cannot occur in an identifier (the tokenizer refuses it in
        # a double-quoted one),
        # so the key can neither collide with a twin at another level nor
        # SHADOW a catalog table or CTE outside the FROM entry that declares
        # it. A same-FROM relation that answers to the same qualifier is
        # bound per reference (`BindScope.resolve_qualified`).
        var synthetic = d_alias == ""
        if synthetic:
            self.unnamed_derived += 1
            d_alias = String("unnamed_subquery")
            if self.unnamed_derived > 1:
                d_alias += String(self.unnamed_derived)
        var rel_name = d_alias + "#" + String(len(self.subqueries))
        # Optional column-list rename `(c1, c2, ...)` right after the alias
        # (`(SELECT ...) c_orders (c_custkey, c_count)`, TPC-H q13 shape). It is
        # distinguished from a fresh derived-table `(SELECT ...)` by the parser
        # position: a `(` here follows an alias IDENT, and its contents are bare
        # identifiers (not a SELECT). Applied positionally to the body's output
        # columns by the binder.
        var col_names = List[String]()
        # Only after an EXPLICIT alias: `(SELECT ...) (x)` is a Parser Error in
        # DuckDB v1.5.3 (measured), and here it falls out as a trailing token.
        if not synthetic and self._kind() == TK_LPAREN:
            self._advance()  # '('
            while True:
                if self._kind() != TK_IDENT:
                    raise Error("SQL syntax error: expected column name in a derived-table column list")
                col_names.append(String(self.tokens[self.pos].text))
                self._advance()
                if self._kind() == TK_COMMA:
                    self._advance()
                    continue
                break
            self._expect(TK_RPAREN, "')' to close the derived-table column list")
        self.subqueries.append(SubqueryDef(body^, SUBQ_DERIVED, String(""), rel_name, col_names^))
        return FromRelation.named(rel_name, d_alias)

    def _refuse_pivot_statement(self) raises:
        """Refuse DuckDB's PIVOT / UNPIVOT STATEMENT (`PIVOT t ON c USING
        agg(x)`, `UNPIVOT t ON c1, c2 INTO NAME n VALUE v`) by name. Its
        output columns are read from the data (every distinct value of `c`),
        so the plan's schema would depend on the rows; the SQL-standard clause
        lists them."""
        if self._is_kw("pivot") or self._is_kw("pivot_wider"):
            raise Error(
                "SQL not supported: the PIVOT statement (`PIVOT t ON c USING"
                " agg(x)`), whose output columns are the values found in the"
                " data. List the values with the PIVOT clause: `SELECT * FROM"
                " t PIVOT (agg(x) FOR c IN ('v1', 'v2'))`."
            )
        if self._is_kw("unpivot") or self._is_kw("pivot_longer"):
            raise Error(
                "SQL not supported: the UNPIVOT statement (`UNPIVOT t ON c1,"
                " c2 INTO NAME n VALUE v`). Write the UNPIVOT clause: `SELECT"
                " * FROM t UNPIVOT (v FOR n IN (c1, c2))`."
            )

    def _parse_in_label(mut self) raises -> Optional[String]:
        """An optional `AS name` after a PIVOT value or an UNPIVOT column: the
        name an identifier or a string literal, as DuckDB takes either."""
        if not self._is_kw("as"):
            return None
        self._advance()
        if self._kind() != TK_IDENT and self._kind() != TK_STRING:
            raise Error("SQL syntax error: expected a name after AS in an IN list")
        var name = String(self.tokens[self.pos].text)
        self._advance()
        return name^

    def _parse_pivot_clause(mut self, var rel: FromRelation) raises -> FromRelation:
        """`rel PIVOT (agg(x) [AS a] FOR col IN (v [AS n], ...)) [[AS] alias]`
        or `rel UNPIVOT [INCLUDE | EXCLUDE NULLS] (v FOR n IN (c [AS l], ...))
        [[AS] alias]`, at the PIVOT / UNPIVOT keyword. Parked in the subquery
        side-table as SUBQ_PIVOT / SUBQ_UNPIVOT (`sql_pivot_spec` says what each
        part holds) under the relation key `<alias>#<subquery index>`, the key
        a derived table gets; an unaliased one answers to `__unnamed_pivot`, as
        in DuckDB. The forms DuckDB has beyond one aggregate, one FOR column
        and one value column are refused by name."""
        var unpivot = self._is_kw("unpivot")
        var kw = String("UNPIVOT") if unpivot else String("PIVOT")
        self._advance()
        var spec = PivotSpec()
        var body = SelectStmt()
        body.from_tables.append(rel^)
        if unpivot:
            if self._is_kw("include") or self._is_kw("exclude"):
                spec.include_nulls = self._is_kw("include")
                self._advance()
                self._expect_kw("nulls")
            self._expect(TK_LPAREN, "'(' after UNPIVOT")
            if self._kind() == TK_LPAREN:
                raise Error(
                    "SQL not supported: UNPIVOT into more than one value"
                    " column (`UNPIVOT ((v1, v2) FOR ...)`). Unpivot each value"
                    " column on its own."
                )
            if self._kind() != TK_IDENT:
                raise Error("SQL syntax error: expected the UNPIVOT value column name")
            spec.value_col = String(self.tokens[self.pos].text)
            self._advance()
            body.select_items.append(SelectItem(SqlExpr.star(), Optional[String](), True))
        else:
            self._expect(TK_LPAREN, "'(' after PIVOT")
            var agg = self._parse_expr()
            var agg_alias: Optional[String] = None
            if self._is_kw("as"):
                self._advance()
                # `AS FOR`: the alias is missing, not named `for`.
                if self._kind() != TK_IDENT or self._is_kw("for"):
                    raise Error("SQL syntax error: expected alias after AS")
                agg_alias = String(self.tokens[self.pos].text)
                self._advance()
            if self._kind() == TK_COMMA:
                raise Error(
                    "SQL not supported: PIVOT with more than one aggregate."
                    " Pivot each aggregate on its own and join the results."
                )
            body.select_items.append(SelectItem(agg^, agg_alias^, False))
        self._expect_kw("for")
        if self._kind() != TK_IDENT and self._kind() != TK_LPAREN:
            raise Error("SQL syntax error: expected a column name after FOR")
        if self._kind() == TK_LPAREN:
            raise Error(
                "SQL not supported: " + kw + " FOR a list of columns. Name one"
                " column after FOR."
            )
        spec.name_col = String(self.tokens[self.pos].text)
        self._advance()
        self._expect_kw("in")
        self._expect(TK_LPAREN, "'(' to open the " + kw + " IN list")
        if self._kind() == TK_RPAREN:
            raise Error("SQL syntax error: the " + kw + " IN list is empty")
        while True:
            if unpivot:
                if self._kind() != TK_IDENT:
                    raise Error(
                        "SQL not supported: an UNPIVOT IN list entry that is"
                        " not a column name. List the columns to unpivot by"
                        " name."
                    )
                spec.values.append(String(self.tokens[self.pos].text))
                spec.value_is_string.append(False)
            elif self._kind() == TK_STRING:
                spec.values.append(String(self.tokens[self.pos].text))
                spec.value_is_string.append(True)
            elif self._kind() == TK_INT:
                spec.values.append(String(self._small_int_tok("PIVOT IN value")))
                spec.value_is_string.append(False)
            else:
                raise Error(
                    "SQL not supported: a PIVOT IN list entry that is not a"
                    " string or an unsigned integer literal. List the values"
                    " to pivot as literals: `IN ('a', 'b')` or `IN (1, 2)`."
                )
            self._advance()
            var label = self._parse_in_label()
            if label:
                spec.labels.append(label.value())
            elif unpivot:
                # The binder writes the relation's own spelling of the column.
                spec.labels.append(String(""))
            else:
                spec.labels.append(spec.values[len(spec.values) - 1])
            if self._kind() == TK_COMMA:
                self._advance()
                continue
            break
        self._expect(TK_RPAREN, "')' to close the " + kw + " IN list")
        if self._kind() == TK_IDENT:
            raise Error(
                "SQL not supported: " + kw + " over more than one FOR column."
                " Name one column after FOR."
            )
        self._expect(TK_RPAREN, "')' to close the " + kw + " clause")
        var p_alias = self._parse_optional_alias()
        if p_alias == "":
            p_alias = String("__unnamed_pivot")
        var rel_name = p_alias + "#" + String(len(self.subqueries))
        var kind = SUBQ_UNPIVOT if unpivot else SUBQ_PIVOT
        self.subqueries.append(SubqueryDef(body^, kind, rel_name, spec^))
        return FromRelation.named(rel_name, p_alias)

    def _parse_using_list(mut self) raises -> List[String]:
        """Consume `( col [, col]* )` after USING and RETURN the column names.

        ⛔ `USING ()` IS REFUSED, not accepted as "no keys". A keyless join that
        still returns a table is the 9-rows-for-2 Cartesian this production
        exists to prevent, and an empty list would reintroduce it through a
        spelling that LOOKS like it named keys.

        ⚠ Only bare identifiers are accepted. `USING (t.k)` is not legal SQL --
        a USING column is by definition unqualified, since it names a column on
        BOTH sides -- and it refuses here rather than resolving one side."""
        self._expect(TK_LPAREN, "'(' after USING")
        var cols = List[String]()
        while True:
            if self._kind() != TK_IDENT:
                raise Error(
                    "SQL syntax error: expected an unqualified column name in"
                    + " USING (...)"
                )
            cols.append(String(self.tokens[self.pos].text))
            self._advance()
            if self._kind() == TK_COMMA:
                self._advance()
                continue
            break
        self._expect(TK_RPAREN, "')' to close USING (...)")
        return cols^

    def _parse_optional_alias(mut self) raises -> String:
        """Consume an optional table alias (`AS ident` / a bare non-keyword
        ident) and RETURN it ("" if none)."""
        if self._is_kw("as"):
            self._advance()
            if self._kind() != TK_IDENT:
                raise Error("SQL syntax error: expected alias after AS")
            var a = String(self.tokens[self.pos].text)
            self._advance()
            return a
        elif self._kind() == TK_IDENT and not self._is_structural_kw():
            var a = String(self.tokens[self.pos].text)
            self._advance()
            return a
        return String("")

    def _parse_select_list(mut self) raises -> Slab[SelectItem]:
        var items = Slab[SelectItem]()
        while True:
            if self._kind() == TK_STAR:
                self._advance()
                items.append(self._star_item(String("")))
            elif (
                self._kind() == TK_IDENT
                and self.pos + 2 < len(self.tokens)
                and self.tokens[self.pos + 1].kind == TK_DOT
                and self.tokens[self.pos + 2].kind == TK_STAR
            ):
                # `q.*`: the star of one FROM relation (`_star_out_names`).
                var q = String(self.tokens[self.pos].text)
                self.pos += 3
                items.append(self._star_item(q^))
            else:
                var e = self._parse_expr()
                var out_alias: Optional[String] = None
                if self._is_kw("as"):
                    self._advance()
                    if self._kind() != TK_IDENT:
                        raise Error("SQL syntax error: expected alias after AS")
                    out_alias = String(self.tokens[self.pos].text)
                    self._advance()
                elif self._kind() == TK_IDENT and not self._is_structural_kw():
                    # implicit alias (`expr alias`) — unless the word is a
                    # DuckDB OPERATOR this grammar has no production for.
                    # A call's name rides into the message so two refusals
                    # of one modifier over different aggregates read apart.
                    var after = String("")
                    if e.tag == SX_AGG or e.tag == SX_CALL:
                        after = String(e.text)
                    self._refuse_unserved_operator_word(after)
                    out_alias = String(self.tokens[self.pos].text)
                    self._advance()
                items.append(SelectItem(e^, out_alias^, False))
            if self._kind() == TK_COMMA:
                self._advance()
                continue
            break
        return items^

    def _star_item(mut self, var qualifier: String) raises -> SelectItem:
        """The star item after its `*`: its EXCLUDE list, if any
        (`sql_parse_star`)."""
        var at = self.pos
        var exclude = _parse_star_tail(self.tokens, at)
        self.pos = at
        return SelectItem(
            SqlExpr.star(), Optional[String](), True, qualifier^, exclude^
        )

    def _refuse_unserved_operator_word(self, after: String = String("")) raises:
        """⛔ Refuse, BY NAME, a word DuckDB reads as an OPERATOR on the
        expression before it, when it reaches an implicit-alias position here.

        The SELECT list takes `expr <word>` as `expr AS <word>`. DuckDB v1.5.3
        takes only a plain, non-keyword identifier there (measured:
        `SELECT 1 name` and `SELECT 1 year` are Parser Errors), so for these
        words the alias reading is never DuckDB's reading:

        * `EXPORT_STATE` without this check is a SILENT WRONG ANSWER.
          `SELECT count(*) EXPORT_STATE FROM t` is an AGGREGATE_STATE blob in
          DuckDB (measured); read as an alias it would answer the COUNT under
          the name `export_state`.

        * The rest would fail LOUDLY but one token later, on "expected keyword
          'from'" (or a trailing token), naming neither the operator nor the
          grab: `COLLATE`, `GLOB`, `ESCAPE` after a LIKE pattern, `AT TIME
          ZONE`, an aggregate's `FILTER (WHERE ...)` and an ordered-set
          aggregate's `WITHIN GROUP (...)`. (`ILIKE` and `SIMILAR TO` are not
          on this list: both are productions of `_parse_cmp`, so an expression
          consumes them before any alias position is reached.)

        ⚠ NOT A RESERVED-WORD LIST. A word is refused only where DuckDB would
        read it as the operator (`filter` only before `(`, `at` only before
        `time`, `within` only before `group`), so a column or alias with one of
        these names elsewhere is untouched. `_refuse_unsupported_clause` asks the
        same question of the word a statement stops on.
        """
        if not self._at_bare_word():
            return
        # `after` names the aggregate / function the word follows (the SELECT
        # list passes it); "" where the caller cannot know it.
        var on = String("")
        if after != "":
            on = " on `" + after + "(...)`"
        var w = String(self.tokens[self.pos].text)
        var nxt = String("")
        if (
            self.pos + 1 < len(self.tokens)
            and _tok_is_bare_word(self.tokens[self.pos + 1])
        ):
            nxt = String(self.tokens[self.pos + 1].text)
        var nxt_lparen = (
            self.pos + 1 < len(self.tokens)
            and self.tokens[self.pos + 1].kind == TK_LPAREN
        )
        # `x NOT GLOB p` stops on `not`: the postfix NOT arm admits only IN /
        # LIKE / ILIKE / SIMILAR TO / BETWEEN / NULL after it.
        if w == "not" and nxt == "glob":
            w = nxt
        var what = String("")
        if w == "export_state":
            what = (
                "EXPORT_STATE" + on + " (an aggregate's internal STATE instead"
                " of its value). Taking the word as the column alias would"
                " answer the aggregate's VALUE under the name `export_state`"
            )
        elif w == "collate":
            what = "COLLATE (a collation on the expression before it)"
        elif w == "glob":
            what = "the GLOB pattern operator"
        elif w == "escape":
            what = "a LIKE pattern's ESCAPE character"
        elif w == "filter" and nxt_lparen:
            what = (
                "an aggregate's FILTER (WHERE ...) clause" + on + " (TPC-H's"
                " spelling, an aggregate over `CASE WHEN <cond> THEN <x> ELSE"
                " 0 END`, is served)"
            )
        elif w == "at" and nxt == "time":
            what = "AT TIME ZONE"
        elif w == "within" and nxt == "group":
            what = (
                "an ordered-set aggregate's WITHIN GROUP (ORDER BY ...)" + on
            )
        if what != "":
            raise Error(
                "SQL not supported: " + what + ". `" + w.upper() + "` is an"
                + " operator on the expression before it, and this frontend has"
                + " no production for it (it is refused rather than read as a"
                + " column alias or dropped)."
            )

    @always_inline
    def _is_structural_kw(self) -> Bool:
        """True if the current IDENT is a clause keyword (so it is NOT an
        implicit alias).

        ⚠ `offset` IS LOAD-BEARING HERE, NOT TIDINESS. Without it
        `SELECT * FROM t OFFSET 5` reads `offset` as the table alias of `t` and
        then dies at `5` with the SAME "unexpected trailing tokens after query"
        the OFFSET arm exists to remove — so the clause would look unsupported
        even though the parser has an arm for it. (DuckDB also reserves
        `OFFSET`: `FROM (VALUES (1)) offset(v)` is an error there — measured.)

        ⚠ `natural` / `using` are here for the SAME reason as `offset`: without
    them `FROM K NATURAL JOIN M` reads `natural` as K's alias and answers a 3x3
    CROSS JOIN -- 9 rows where DuckDB v1.5.3 returns 2 -- while `JOIN M USING
    (k)` reads `using` as M's alias and dies at `(k)` with "unexpected trailing
    tokens after query". Both are ANSI reserved words, so neither is usable as
    a bare alias anyway.

    ⚠ `union` / `intersect` / `except` are the same case: without them
    `SELECT k, g, v FROM t UNION ALL SELECT k, g, v FROM t` dies with
    "unexpected trailing tokens after query" even though the set-operator tail
    (`_parse_set_operator_tail`) exists, because `union` is eaten as `t`'s
    implicit ALIAS and the tail never sees its own keyword. Only a branch
    ending in a structural keyword (a `WHERE`) would get through: the
    production would be correct and UNREACHABLE.

    ⭐ SO A NEW STATEMENT-TAIL KEYWORD NEEDS A ROW HERE AS WELL AS A
    PRODUCTION. The alias grab runs FIRST and silently wins; the symptom is
    always this same trailing-token message, which names neither.

    ⛔⛔ `semi` / `anti` / `asof` / `positional` are the worst case, because
    without them the result is a SILENT WRONG ANSWER rather than a refusal:
    `FROM L SEMI JOIN R ON lk = rk` would parse as `FROM L AS semi JOIN R`, an
    INNER join answering 5 fanned-out rows plus R's columns where DuckDB
    v1.5.3 answers 3 rows of L's; `L POSITIONAL JOIN R` would answer a CROSS
    JOIN; `L ASOF [LEFT|RIGHT|INNER] JOIN R ON lk >= rk` would answer an
    ordinary inequality join of that kind. The ALIASED form `L AS a SEMI JOIN
    ...` fails the other way — the alias slot is full, so `semi` falls out of
    the FROM loop as a trailing token. ⚠ THE TWO FAILURES ARE WHY THESE WORDS
    ARE TESTED IN BOTH SPELLINGS: a test of only the aliased form goes RED for
    the right keyword and the wrong reason (a refusal), and hides the bare
    form's wrong answer.

    ⚠ `fetch` is here because its FETCH FIRST arm is otherwise UNREACHABLE
    without an explicit alias (`FROM t FETCH FIRST 1 ROWS ONLY` would eat
    `fetch` as t's alias), and `qualify` for its arm after HAVING. `window` /
    `pivot` / `unpivot` / `tablesample` so `_refuse_unsupported_clause` can NAME them
    instead of dying on the token after. `isnull` / `notnull` are here so the
    SELECT-list grab never takes them as an alias (they are postfix NULL tests
    — `_parse_null_test_suffix`). DuckDB reserves every one of these words in
    the table-alias position (measured: `SELECT * FROM t semi` is a Parser
    Error there), so none of them costs a query DuckDB accepts.

    ★ THE LIST COVERS THE CLASS, NOT A SAMPLE. Every one of DuckDB v1.5.3's 489
    `duckdb_keywords()`, put after a table, after a derived table, after a
    JOIN's right table and after a SELECT expression, each followed by 18
    continuations and graded by DuckDB's own `json_serialize_sql` against this
    parser, finds 82 words this parser takes as a bare table alias that DuckDB
    reserves there; only the rows above have a continuation DuckDB ACCEPTS —
    every other word dies on its next token here. The SELECT-expression
    position is `_refuse_unserved_operator_word`'s.
        """
        if not self._at_bare_word():
            return False
        ref w = self.tokens[self.pos].text
        return (
            w == "from" or w == "where" or w == "group" or w == "order"
            or w == "limit" or w == "offset" or w == "having" or w == "as"
            or w == "and" or w == "or"
            or w == "join" or w == "inner" or w == "cross" or w == "on"
            or w == "left" or w == "right" or w == "full" or w == "outer"
            or w == "natural" or w == "using"
            or w == "union" or w == "intersect" or w == "except"
            or w == "semi" or w == "anti" or w == "asof" or w == "positional"
            or w == "fetch" or w == "qualify" or w == "window"
            or w == "pivot" or w == "unpivot" or w == "tablesample"
            or w == "isnull" or w == "notnull"
        )

    def _parse_expr_list(mut self) raises -> Slab[SqlExpr]:
        var lst = Slab[SqlExpr]()
        while True:
            lst.append(self._parse_expr())
            if self._kind() == TK_COMMA:
                self._advance()
                continue
            break
        return lst^

    def _parse_order_list(mut self) raises -> Slab[OrderKey]:
        var lst = Slab[OrderKey]()
        while True:
            var e = self._parse_expr()
            var desc = False
            if self._is_kw("asc"):
                self._advance()
            elif self._is_kw("desc"):
                self._advance()
                desc = True
            # NULLS FIRST / NULLS LAST:
            # `NULLS FIRST` / `NULLS LAST`, standard SQL and DuckDB-accepted.
            #
            # ⚠ ABSENT IS NOT `LAST`, AND THAT IS WHY THIS IS AN `Optional`.
            # Omitting the clause leaves the plan free to DERIVE the placement
            # from the direction, which is what a query without the clause
            # relies on; spelling it out pins it. The two are the same value on
            # an ascending key and OPPOSITE ones on a descending key.
            #
            # ⛔ `NULLS` ALONE IS A SYNTAX ERROR, NOT A SILENT SKIP. The word
            # only ever appears here followed by FIRST or LAST, so consuming it
            # and shrugging would accept `ORDER BY v NULLS` and answer with a
            # placement the writer did not choose.
            var nf = Optional[Bool](None)
            if self._is_kw("nulls"):
                self._advance()
                if self._is_kw("first"):
                    self._advance()
                    nf = Optional[Bool](True)
                elif self._is_kw("last"):
                    self._advance()
                    nf = Optional[Bool](False)
                else:
                    raise Error(
                        "SQL syntax error: ORDER BY ... NULLS expects FIRST or"
                        " LAST"
                    )
            lst.append(OrderKey(e^, desc, nf^))
            if self._kind() == TK_COMMA:
                self._advance()
                continue
            break
        return lst^

    # -------------------------------------------------------------------------
    # Expression grammar (precedence climbing)
    # -------------------------------------------------------------------------
    def _parse_expr(mut self) raises -> SqlExpr:
        return self._parse_or()

    def _parse_or(mut self) raises -> SqlExpr:
        var left = self._parse_and()
        while self._is_kw("or"):
            self._advance()
            var right = self._parse_and()
            left = SqlExpr.binary(SXOP_OR, left^, right^)
        return left^

    def _parse_and(mut self) raises -> SqlExpr:
        var left = self._parse_not()
        while self._is_kw("and"):
            self._advance()
            var right = self._parse_not()
            left = SqlExpr.binary(SXOP_AND, left^, right^)
        return left^

    def _parse_not(mut self) raises -> SqlExpr:
        """Prefix `NOT <predicate>`, at SQL's precedence: tighter than AND/OR
        and looser than a comparison — so `NOT a = b` is `NOT (a = b)` and
        `NOT a AND b` is `(NOT a) AND b`.

        ⚠ IT MUST NOT SWALLOW `NOT EXISTS`. That form is parsed one level down
        (`_parse_cmp`) into a SUBQ_NOT_EXISTS side-table entry the binder lowers
        to a real ANTI JOIN. Taking it here would instead produce
        `UN_NOT(<semi-join predicate>)` — the same truth value obtained by
        materialising the semi-join and negating it, which is a different and
        much worse plan. The `exists` lookahead is load-bearing, not defensive.

        `x NOT IN (...)` / `x NOT LIKE p` keep their postfix arm in `_parse_cmp`
        (the NOT follows a left operand, so it never reaches here). The PREFIX
        spelling `NOT x IN (...)` does reach here and negates the whole
        predicate, which is what SQL says it means.
        """
        if self._is_kw("not") and self.pos + 1 < len(self.tokens):
            ref nx = self.tokens[self.pos + 1]
            if not _tok_is_kw(nx, "exists"):
                self._advance()  # consume NOT
                enter_sql_nesting(self.nesting)
                var operand = self._parse_not()  # right-associative: NOT NOT x
                self.nesting -= 1
                # `NOT (x IN (...))` is DuckDB's NOT IN:
                # re-mark the IN list's comparisons so the binder keeps a cast.
                _mark_in_list_negated(operand)
                return SqlExpr.unary(SXUN_NOT, operand^)
        return self._parse_cmp()

    def _parse_cmp(mut self, suffix: Bool = True) raises -> SqlExpr:
        """One comparison-level expression. `suffix` False leaves out every
        trailing `IS ...` / `ISNULL` / `NOTNULL` test: the right operand of
        `IS [NOT] DISTINCT FROM` is read that way, since DuckDB takes a
        comparison, IN, LIKE or BETWEEN there but no further test."""
        # Prefix predicate: [NOT] EXISTS (SELECT ...) — no left operand.
        # Parked in the subquery side-table (SUBQ_EXISTS / SUBQ_NOT_EXISTS); the
        # binder lowers it to a correlated subquery Expr (SEMI / ANTI). Checked
        # BEFORE `_parse_add` so the `EXISTS`/`NOT EXISTS` keyword is not mis-read
        # as a column reference.
        if self._is_kw("exists"):
            return self._parse_exists_subquery(False)
        if self._is_kw("not") and self.pos + 1 < len(self.tokens):
            ref nx0 = self.tokens[self.pos + 1]
            if _tok_is_kw(nx0, "exists"):
                self._advance()  # consume NOT
                return self._parse_exists_subquery(True)
        var left = self._parse_op()
        # ★ A NULL TEST DIRECTLY ON THE OPERAND (`x IS NULL`, `x + 1 ISNULL`).
        # Returned as-is: `x IS NULL = y` is not a shape this
        # grammar serves, and it falls out as a trailing token.
        if suffix:
            var at = self.pos
            left = self._parse_null_test_suffix(left^)
            if self.pos != at:
                return left^
        # Postfix keyword predicates: [NOT] IN (...), [NOT] LIKE pat,
        # [NOT] ILIKE pat, [NOT] SIMILAR TO pat, [NOT] BETWEEN a AND b. A
        # leading NOT that prefixes one of those is handled here; a bare prefix
        # `NOT` is `_parse_not`'s, one level up. A NULL test AFTER one tests the
        # whole predicate (see the helper).
        if (
            self._is_kw("in") or self._is_kw("like") or self._is_kw("between")
            or self._is_kw("ilike") or self._is_similar_to_at(self.pos)
        ):
            return self._cmp_suffix(suffix, 
                self._parse_postfix_pred(left^, False)
            )
        # ★ THE SYMBOL SPELLINGS: `~~` / `!~~` /
        # `~~*` / `!~~*` ARE [NOT] LIKE / [NOT] ILIKE — the same node, the
        # same string-literal pattern rule — and `~` / `!~` are [NOT]
        # SIMILAR TO, i.e. `regexp_full_match` (DuckDB v1.5.3 prints exactly
        # those names for them, MEASURED).
        if self._kind() == TK_LIKE_SYM:
            var code = Int(self.tokens[self.pos].int_val)
            self._advance()
            var sym = String("~~")
            if code == 1:
                sym = String("!~~")
            elif code == 2:
                sym = String("~~*")
            elif code == 3:
                sym = String("!~~*")
            if self._kind() != TK_STRING:
                raise Error("SQL syntax error: " + sym + " expects a string pattern")
            var spat = String(self.tokens[self.pos].text)
            self._advance()
            var sflav = SXLIKE_ILIKE if code >= 2 else SXLIKE_LIKE
            return self._cmp_suffix(suffix, 
                SqlExpr.like(left^, spat, code == 1 or code == 3, sflav)
            )
        if self._kind() == TK_TILDE or self._kind() == TK_NTILDE:
            var tneg = self._kind() == TK_NTILDE
            self._advance()
            var tpat = self._parse_op()
            var targs = Slab[SqlExpr]()
            targs.append(left^)
            targs.append(tpat^)
            var tm = SqlExpr.call(String("regexp_full_match"), targs^)
            if tneg:
                return self._cmp_suffix(suffix, SqlExpr.unary(SXUN_NOT, tm^))
            return self._cmp_suffix(suffix, tm^)
        if self._is_kw("not") and self.pos + 1 < len(self.tokens):
            ref nx = self.tokens[self.pos + 1]
            if _tok_is_bare_word(nx) and (
                nx.text == "in" or nx.text == "like" or nx.text == "between"
                or nx.text == "ilike" or self._is_similar_to_at(self.pos + 1)
            ):
                self._advance()  # consume NOT
                return self._cmp_suffix(suffix, 
                    self._parse_postfix_pred(left^, True)
                )
        var k = self._kind()
        var op: UInt8
        if k == TK_EQ:
            op = SXOP_EQ
        elif k == TK_NE:
            op = SXOP_NE
        elif k == TK_LT:
            op = SXOP_LT
        elif k == TK_LE:
            op = SXOP_LE
        elif k == TK_GT:
            op = SXOP_GT
        elif k == TK_GE:
            op = SXOP_GE
        else:
            return left^
        self._advance()
        var right = self._parse_op()
        # ⚠ A NULL TEST AFTER A COMPARISON TESTS THE **COMPARISON**, at DuckDB's
        # (PostgreSQL's) precedence, where IS / ISNULL / NOTNULL bind LOOSER
        # than `=`. Measured v1.5.3: `SELECT NULL = 1 IS NULL` and
        # `SELECT NULL = 1 ISNULL` are both TRUE, i.e. `(NULL = 1) IS NULL`.
        return self._cmp_suffix(suffix, SqlExpr.binary(op, left^, right^))

    def _cmp_suffix(mut self, suffix: Bool, var operand: SqlExpr) raises -> SqlExpr:
        """`_parse_null_test_suffix(operand)` when `suffix`, else `operand`."""
        if suffix:
            return self._parse_null_test_suffix(operand^)
        return operand^

    def _parse_null_test_suffix(mut self, var operand: SqlExpr) raises -> SqlExpr:
        """Apply every postfix NULL test that follows `operand`: `IS NULL`,
        `IS NOT NULL`, `ISNULL`, `NOTNULL`, `NOT NULL`, and the other tests
        that follow `IS [NOT]`: `TRUE`, `FALSE` and `DISTINCT FROM <operand>`.
        Returns `operand` unchanged when none follows. Chains (`x ISNULL IS NULL`), as DuckDB's
        grammar does.

        ★ `IS [NOT] NULL` is how a user asks for missing data, and the only
        reader of a column's VALIDITY. `UN_IS_NULL` / `UN_IS_NOT_NULL` are the
        plan IR nodes it builds.

        ⚠ `IS` IS NOT MADE A RESERVED WORD. The tokenizer lower-folds every
        identifier and the parser classifies by text, so a column named `is`
        keeps working: this arm fires only on `IS` FOLLOWED BY `NULL` or `NOT
        NULL`, `TRUE`, `FALSE` or `DISTINCT FROM`, and anything else after `IS`
        is a syntax error naming what was expected rather than a silently
        mis-parsed column.

        ⛔ `ISNULL` / `NOTNULL` / `x NOT NULL` — the PostgreSQL /
        SQLite spellings of the same two tests, all three accepted by DuckDB
        v1.5.3 (measured: `SELECT 2 NOT NULL, NULL NOT NULL` is `true, false`).
        WITHOUT THIS HELPER `ISNULL` / `NOTNULL` ARE A SILENT WRONG ANSWER, NOT
        A REFUSAL: in the SELECT list the word falls through to the implicit-
        alias grab, so `SELECT k ISNULL FROM t` would answer the column `k`
        itself under the name `isnull` — the right row count and a plausible
        column, holding values instead of booleans — and `SELECT k = 2 ISNULL`
        the COMPARISON under that name. Both words are also in
        `_is_structural_kw`, so a position this helper does not reach
        refuses instead of aliasing.
        """
        var e = operand^
        while True:
            if self._is_kw("is"):
                self._advance()  # consume IS
                var negate = False
                if self._is_kw("not"):
                    self._advance()
                    negate = True
                if self._is_kw("null"):
                    self._advance()  # consume NULL
                    e = SqlExpr.unary(
                        SXUN_IS_NOT_NULL if negate else SXUN_IS_NULL, e^
                    )
                elif self._is_kw("true"):
                    self._advance()
                    e = SqlExpr.unary(
                        SXUN_IS_NOT_TRUE if negate else SXUN_IS_TRUE, e^
                    )
                elif self._is_kw("false"):
                    self._advance()
                    e = SqlExpr.unary(
                        SXUN_IS_NOT_FALSE if negate else SXUN_IS_FALSE, e^
                    )
                elif self._is_kw("distinct"):
                    self._advance()
                    self._expect_kw("from")
                    # The right operand is a comparison-level expression
                    # with no test of its own, as in DuckDB:
                    # `1 IS DISTINCT FROM 2 = 2` is `1 IS DISTINCT FROM (2 = 2)`.
                    # DuckDB refuses any test after it (`a IS DISTINCT FROM b
                    # IS TRUE`), and so does this parser.
                    var other = self._parse_cmp(False)
                    e = SqlExpr.binary(
                        SXOP_NOT_DISTINCT if negate else SXOP_DISTINCT,
                        e^, other^,
                    )
                    if (
                        self._is_kw("is") or self._is_kw("isnull")
                        or self._is_kw("notnull")
                        or (
                            self._is_kw("not")
                            and self.pos + 1 < len(self.tokens)
                            and _tok_is_kw(self.tokens[self.pos + 1], "null")
                        )
                    ):
                        raise Error(
                            "SQL syntax error: a test after IS [NOT] DISTINCT"
                            " FROM <operand> needs parentheses around the"
                            " DISTINCT test"
                        )
                    return e^
                else:
                    raise Error(
                        "SQL syntax error: expected NULL, TRUE, FALSE or"
                        " DISTINCT FROM after IS" + (" NOT" if negate else "")
                    )
            elif self._is_kw("isnull"):
                self._advance()
                e = SqlExpr.unary(SXUN_IS_NULL, e^)
            elif self._is_kw("notnull"):
                self._advance()
                e = SqlExpr.unary(SXUN_IS_NOT_NULL, e^)
            elif (
                self._is_kw("not")
                and self.pos + 1 < len(self.tokens)
                and _tok_is_kw(self.tokens[self.pos + 1], "null")
            ):
                self._advance()  # NOT
                self._advance()  # NULL
                e = SqlExpr.unary(SXUN_IS_NOT_NULL, e^)
            else:
                return e^

    def _parse_postfix_pred(mut self, var left: SqlExpr, negate: Bool) raises -> SqlExpr:
        """Parse `[NOT] IN (...)`, `[NOT] LIKE pat`, or `[NOT] BETWEEN a AND b`
        following an already-parsed `left`. IN and BETWEEN are DESUGARED into
        existing binary ops (no new AST node); LIKE builds an SX_LIKE node."""
        if self._is_kw("in"):
            self._advance()
            self._expect(TK_LPAREN, "'('")
            # `x [NOT] IN (SELECT ...)` — a subquery membership test. Parked
            # in the subquery side-table (SUBQ_IN / SUBQ_NOT_IN) with the LHS
            # column name; the binder rewrites it to an EXISTS / NOT-EXISTS
            # correlated subquery (SEMI / ANTI) with a synthesized
            # `inner_proj = x` equi-key. The LHS must be a column.
            if self._is_kw("select"):
                var sq_body = self._parse_nested_select()
                self._expect(TK_RPAREN, "')' to close IN subquery")
                if left.tag != SX_COLUMN:
                    raise Error("SQL not supported: `IN (subquery)` requires a column on the left")
                var in_kind = SUBQ_NOT_IN if negate else SUBQ_IN
                var idx = len(self.subqueries)
                self.subqueries.append(SubqueryDef(sq_body^, in_kind, String(left.text), String(""), in_lhs_qualifier=String(left.qualifier)))
                return SqlExpr.subquery(idx)
            # IN -> OR-of-EQ ; NOT IN -> AND-of-NE. `left` is reused per element
            # via `.copy()`; the original is dropped when this scope ends.
            var acc: Optional[SqlExpr] = None
            while True:
                enter_sql_nesting(self.nesting)
                var v = self._parse_expr()
                self.nesting -= 1
                var cmp: SqlExpr
                # ⛔ THE DESUGARED COMPARISON REMEMBERS IT CAME FROM AN IN LIST.
                # DuckDB 1.5.3 unwraps
                # `CAST(col AS <int>) IN (...)` but NOT `... NOT IN (...)` nor
                # `NOT (... IN (...))` -- those keep the cast and RAISE its
                # Conversion Error -- so the binder's int-cast unwrap must be
                # able to tell a NOT-IN `<>` from a written one. `text` is unused
                # on SX_BINARY; the space keeps it out of every identifier.
                if negate:
                    cmp = SqlExpr.binary(SXOP_NE, left.copy(), v^)
                    cmp.text = String("not in")
                else:
                    cmp = SqlExpr.binary(SXOP_EQ, left.copy(), v^)
                    cmp.text = String("in")
                if acc:
                    var joiner = SXOP_AND if negate else SXOP_OR
                    var j = SqlExpr.binary(joiner, acc.take(), cmp^)
                    # The desugar's own joiner carries the mark too, so a NOT
                    # can tell ONE IN list from a user-written OR of them.
                    j.text = String("not in") if negate else String("in")
                    acc = Optional(j^)
                else:
                    acc = Optional(cmp^)
                if self._kind() == TK_COMMA:
                    self._advance()
                    continue
                break
            self._expect(TK_RPAREN, "')'")
            if not acc:
                raise Error("SQL syntax error: empty IN list")
            return acc.take()
        if self._is_kw("between"):
            self._advance()
            var lo = self._parse_op()
            self._expect_kw("and")
            var hi = self._parse_op()
            if negate:
                # NOT BETWEEN -> (left < lo) OR (left > hi)
                var lt = SqlExpr.binary(SXOP_LT, left.copy(), lo^)
                var gt = SqlExpr.binary(SXOP_GT, left^, hi^)
                return SqlExpr.binary(SXOP_OR, lt^, gt^)
            # BETWEEN -> (left >= lo) AND (left <= hi)
            var ge = SqlExpr.binary(SXOP_GE, left.copy(), lo^)
            var le = SqlExpr.binary(SXOP_LE, left^, hi^)
            return SqlExpr.binary(SXOP_AND, ge^, le^)
        if self._is_similar_to_at(self.pos):
            # ★ `x [NOT] SIMILAR TO p`. DuckDB v1.5.3
            # does NOT translate the SQL-standard SIMILAR TO syntax (`%` / `_`
            # wildcards): it binds the operator to `regexp_full_match(x, p)`,
            # and so does this — MEASURED: `'abc' SIMILAR TO 'a%'` is FALSE
            # there, `'a%c' SIMILAR TO 'a%c'` TRUE, and the column it prints is
            # `regexp_full_match(s, 'a.*')`. NOT SIMILAR TO prints
            # `(NOT regexp_full_match(...))` — the `SXUN_NOT` wrapper below.
            # The pattern is an ordinary operand here and the regexp binder
            # refuses a non-literal one BY NAME (`_regexp_literal_string`).
            self._advance()  # 'similar'
            self._advance()  # 'to'
            var spat = self._parse_op()
            var sargs = Slab[SqlExpr]()
            sargs.append(left^)
            sargs.append(spat^)
            var sm = SqlExpr.call(String("regexp_full_match"), sargs^)
            if negate:
                return SqlExpr.unary(SXUN_NOT, sm^)
            return sm^
        # LIKE / ILIKE
        var flavour = SXLIKE_LIKE
        var spelled = String("LIKE")
        if self._is_kw("ilike"):
            # ★ `x [NOT] ILIKE 'p'` — the SAME node as
            # LIKE with the case-insensitive flavour; the binder folds BOTH
            # sides with the engine's own `lower()` (see `_bind_like`).
            self._advance()
            flavour = SXLIKE_ILIKE
            spelled = String("ILIKE")
        else:
            self._expect_kw("like")
        if self._kind() != TK_STRING:
            raise Error("SQL syntax error: " + spelled + " expects a string pattern")
        var pat = String(self.tokens[self.pos].text)
        self._advance()
        return SqlExpr.like(left^, pat, negate, flavour)

    def _position_in_form(self, lparen: Int) -> Bool:
        """The parenthesised list opening at `lparen` holds a TOP-LEVEL `IN`
        before its first top-level `,` or its closing `)` — i.e. it is
        `POSITION(x IN y)` and not the call `position(a, b)`. A nested `IN`
        (`position(x IN (1, 2))` would still be the grammar form, as in DuckDB,
        whose parser commits on the keyword) is inside parentheses and so is
        not what makes the decision; only depth 1 counts."""
        return self._top_level_keyword(lparen, "in")

    def _top_level_keyword(self, lparen: Int, kw: String) -> Bool:
        """The parenthesised list opening at `lparen` holds the keyword `kw`
        at depth 1, before its first top-level `,` or its closing `)`."""
        var depth = 0
        var i = lparen
        while i < len(self.tokens):
            ref t = self.tokens[i]
            if t.kind == TK_LPAREN:
                depth += 1
            elif t.kind == TK_RPAREN:
                depth -= 1
                if depth == 0:
                    return False
            elif depth == 1 and t.kind == TK_COMMA:
                return False
            elif depth == 1 and _tok_is_kw(t, kw):
                return True
            elif t.kind == TK_EOF:
                return False
            i += 1
        return False

    def _is_similar_to_at(self, at: Int) -> Bool:
        """The tokens at `at` are `SIMILAR TO`. ⚠ BOTH WORDS: `similar` alone
        is an ordinary identifier (a column may be called `similar`), and only
        the pair is the operator."""
        return (
            at + 1 < len(self.tokens)
            and _tok_is_kw(self.tokens[at], "similar")
            and _tok_is_kw(self.tokens[at + 1], "to")
        )

    def _parse_exists_subquery(mut self, negate: Bool) raises -> SqlExpr:
        """Parse `[NOT] EXISTS (SELECT ...)` — the `EXISTS`/`NOT` keyword is
        already consumed by the caller. Parks the body in the subquery side-table
        (SUBQ_EXISTS / SUBQ_NOT_EXISTS) and returns a SX_SUBQUERY reference node."""
        self._expect_kw("exists")
        self._expect(TK_LPAREN, "'(' after EXISTS")
        if not self._is_kw("select"):
            raise Error("SQL syntax error: EXISTS expects a subquery `(SELECT ...)`")
        var body = self._parse_nested_select()
        self._expect(TK_RPAREN, "')' to close EXISTS subquery")
        var kind = SUBQ_NOT_EXISTS if negate else SUBQ_EXISTS
        var idx = len(self.subqueries)
        self.subqueries.append(SubqueryDef(body^, kind, String(""), String("")))
        return SqlExpr.subquery(idx)

    def _parse_case(mut self) raises -> SqlExpr:
        """Parse a `CASE ... END` expression — the leading `case` keyword is already
        consumed by `_parse_primary`. Two forms:
          searched:  CASE WHEN cond THEN res [WHEN ...]* [ELSE d] END
          simple:    CASE operand WHEN val THEN res [WHEN ...]* [ELSE d] END
        A SIMPLE CASE is DESUGARED here into the searched form: each branch's
        condition becomes the synthesized `operand = val` comparison (the operand
        is `.copy()`-ed per branch, exactly as the desugared IN list reuses its
        LHS), so the AST + binder only ever see the searched shape. Requires at
        least one WHEN. The optional ELSE default is parked in a 0/1-entry Slab —
        an omitted ELSE binds to SQL NULL at the binder."""
        # A leading token that is NOT `when` is the simple-CASE operand.
        var operand: Optional[SqlExpr] = None
        if not self._is_kw("when"):
            operand = self._parse_expr()
        if not self._is_kw("when"):
            raise Error("SQL syntax error: CASE requires at least one WHEN clause")
        var conds = Slab[SqlExpr]()
        var results = Slab[SqlExpr]()
        while self._is_kw("when"):
            self._advance()  # when
            # The WHEN operand: a full boolean condition (searched) or a match
            # value (simple). Parsing stops at `then` (not an operator token).
            var branch = self._parse_expr()
            self._expect_kw("then")
            var res = self._parse_expr()
            if operand:
                # simple CASE -> `operand = branch`
                conds.append(SqlExpr.binary(SXOP_EQ, operand.value().copy(), branch^))
            else:
                conds.append(branch^)
            results.append(res^)
        var otherwise = Slab[SqlExpr]()
        if self._is_kw("else"):
            self._advance()
            otherwise.append(self._parse_expr())
        self._expect_kw("end")
        return SqlExpr.case(conds^, results^, otherwise^)

    def _parse_op(mut self) raises -> SqlExpr:
        """`||` and `^@` — DuckDB's "any other operator" precedence level
        (`%left Op` in its grammar): LOOSER than `+`/`-`, TIGHTER than a
        comparison, left-associative. MEASURED v1.5.3 (the column names are
        DuckDB's own parenthesisation):

            'a' || 1 + 2        -> ('a' || (1 + 2))            'a3'
            1 + 2 || 'x'        -> ((1 + 2) || 'x')            '3x'
            'a' || 'b' = 'ab'   -> (('a' || 'b') = 'ab')       TRUE
            'a' || 'b' ^@ 'a'   -> (('a' || 'b') ^@ 'a')       TRUE

        What each operator MEANS is the binder's (`_bind_sql_operator`)."""
        var left = self._parse_add()
        while self._kind() == TK_DPIPE or self._kind() == TK_CARET_AT:
            var op = SXOP_CONCAT if self._kind() == TK_DPIPE else SXOP_STARTS_WITH
            self._advance()
            var right = self._parse_add()
            left = SqlExpr.binary(op, left^, right^)
        return left^

    def _parse_add(mut self) raises -> SqlExpr:
        var left = self._parse_mul()
        while self._kind() == TK_PLUS or self._kind() == TK_MINUS:
            var op = SXOP_ADD if self._kind() == TK_PLUS else SXOP_SUB
            self._advance()
            var right = self._parse_mul()
            left = SqlExpr.binary(op, left^, right^)
        return left^

    def _parse_mul(mut self) raises -> SqlExpr:
        """`*`, `/`, `//`, `%` — one precedence level, left-associative, as in
        DuckDB v1.5.3 (MEASURED: `7 + 5 // 2` = 9, `2 * 7 % 4` = 2,
        `7 % 4 * 2` = 6, `8 / 2 // 3` prints `((8 / 2) // 3)`). The operands
        are `_parse_pow`'s: `^` binds tighter (`2 * 3 ^ 2` = 18.0).

        ⚠ `/` AND `//` ARE DIFFERENT OPERATORS: `7 / 2` = 3.5 (DOUBLE) and
        `7 // 2` = 3 (INTEGER); the binder decides what each MEANS
        (`_bind_sql_division`). `%` is `mod()` exactly."""
        var left = self._parse_pow()
        while (
            self._kind() == TK_STAR
            or self._kind() == TK_SLASH
            or self._kind() == TK_DSLASH
            or self._kind() == TK_PERCENT
        ):
            var k = self._kind()
            var op = SXOP_MUL
            if k == TK_SLASH:
                op = SXOP_DIV
            elif k == TK_DSLASH:
                op = SXOP_IDIV
            elif k == TK_PERCENT:
                op = SXOP_MOD
            self._advance()
            var right = self._parse_pow()
            left = SqlExpr.binary(op, left^, right^)
        return left^

    def _parse_pow(mut self) raises -> SqlExpr:
        """`^` — power, one level TIGHTER than `*` and LOOSER than unary minus,
        LEFT-associative. MEASURED DuckDB v1.5.3:

            2 ^ 3 ^ 2   -> ((2 ^ 3) ^ 2)   64.0   (left-assoc, NOT PostgreSQL-style right)
            -2 ^ 2      -> 4.0                    (unary minus binds tighter)
            2 * 3 ^ 2   -> (2 * (3 ^ 2))   18.0
            2 ^ 10      -> DOUBLE 1024.0          (`pow()`, even over integers)
        """
        var left = self._parse_unary()
        while self._kind() == TK_CARET:
            self._advance()
            var right = self._parse_unary()
            left = SqlExpr.binary(SXOP_POW, left^, right^)
        return left^

    def _parse_unary(mut self) raises -> SqlExpr:
        """A prefix `+`, `-` or `@` operator counts as one level of nesting."""
        var k = self._kind()
        var prefix = k == TK_PLUS or k == TK_MINUS or k == TK_AT
        if prefix:
            enter_sql_nesting(self.nesting)
        var e = self._parse_unary_body()
        if prefix:
            self.nesting -= 1
        return e^

    def _parse_unary_body(mut self) raises -> SqlExpr:
        if self._kind() == TK_PLUS:
            # Unary plus is the identity (`+0.5` is DECIMAL(2, 1) 0.5, `- +0.5`
            # is -0.5): it binds as its operand does, so a literal stays one.
            self._advance()
            return self._parse_unary()
        if self._kind() == TK_MINUS:
            self._advance()
            # A negative LITERAL stays a literal (`-3` is the constant DuckDB
            # prints as `-3`, and `-1::DOUBLE` is `(-1)::DOUBLE` there).
            if self._kind() == TK_INT:
                var v = self.tokens[self.pos].int_val
                var big = String(self.tokens[self.pos].text)
                self._advance()
                if big.byte_length() > 0 and big != "9223372036854775808":
                    # A literal past BIGINT negated: still past it (DuckDB:
                    # HUGEINT). Kept as a NEGATE over the big literal so the
                    # binder refuses it by name rather than folding its
                    # wrapped bits. `-9223372036854775808` IS BIGINT's minimum
                    # and its wrapped bits are exactly Int64.MIN.
                    var lit = SqlExpr.int_lit(v)
                    lit.text = big^
                    return self._parse_cast_suffix(
                        SqlExpr.unary(SXUN_NEGATE, lit^)
                    )
                return self._parse_cast_suffix(SqlExpr.int_lit(-v))
            elif self._kind() == TK_FLOAT:
                var f = self.tokens[self.pos].float_val
                var digits = String("-") + self.tokens[self.pos].text
                self._advance()
                # A decimal literal meets a DOUBLE through DuckDB's cast of the
                # (negative) DECIMAL, which is not the negation of the cast of
                # its magnitude.
                var value = signed_decimal_f64(digits, -f)
                return self._parse_cast_suffix(SqlExpr.float_lit(value, digits^))
            # ★ UNARY MINUS ON AN EXPRESSION
            # — `-a`, `-(a + 1)`, `ORDER BY -k`. It binds TIGHTER than
            # `^` and `*` (DuckDB: `- a * 2` is `(-(a) * 2)`, `-2 ^ 2` is
            # 4.0), so its operand is another unary, which also serves `- -a`.
            # ⭐ A negated LITERAL folds, as DuckDB's printer does: `- -3`
            # prints `3` there, and the literal arm above cannot see it because
            # the second `-` is not a number token.
            var operand = self._parse_unary()
            if (
                operand.tag == SX_INT
                and operand.int_val != Int64.MIN
                and operand.text.byte_length() == 0
            ):
                return SqlExpr.int_lit(-operand.int_val)
            if operand.tag == SX_FLOAT:
                # The literal's digits are negated with its value: `- -0.5`
                # is `0.5`.
                var negated = String("")
                if operand.text.startswith("-"):
                    negated = String(operand.text[byte=1:])
                elif operand.text.byte_length() > 0:
                    negated = String("-") + operand.text
                var value = -operand.float_val
                if negated.byte_length() > 0:
                    value = signed_decimal_f64(negated, value)
                return SqlExpr.float_lit(value, negated^)
            return SqlExpr.unary(SXUN_NEGATE, operand^)
        if self._kind() == TK_AT:
            # ★ PREFIX `@` — absolute value. ⚠ ITS
            # OPERAND IS A WHOLE ARITHMETIC EXPRESSION, NOT ONE FACTOR: DuckDB
            # gives prefix operators the LOW "Op" precedence, so MEASURED
            # v1.5.3 `@ -3 + 1` is `@((-3 + 1))` = 2, `@ -2 * 3` is 6, and
            # `@ a || b` is `(@(a) || b)` (the `||` is the same level, so it
            # does not join the operand).
            self._advance()
            var aoperand = self._parse_add()
            return SqlExpr.unary(SXUN_ABS, aoperand^)
        var base = self._parse_primary()
        return self._parse_cast_suffix(base^)

    def _parse_cast_suffix(mut self, var base: SqlExpr) raises -> SqlExpr:
        """`<expr>::<type>` — the POSTFIX cast operator — and `<expr>[<index>]`,
        the POSTFIX list subscript, which share this loop.

        A subscript desugars to a call named `LIST_GET_DESUGAR_NAME` over
        (list, index); `x[1][2]` and `x[1]::INT` chain through the loop. A
        slice `x[a:b]` stops at the tokenizer's refusal of the lone colon.

        ⭐ IT BINDS TIGHTER THAN EVERYTHING, INCLUDING UNARY MINUS, which is
        why the two negative-literal arms above route through it as well
        instead of returning directly. DuckDB v1.5.3 parses `-1::DOUBLE` as
        `(-1)::DOUBLE` and this engine folds a negated literal into a
        literal, so the two readings cannot differ in VALUE here — but a `::`
        that simply did not apply after a negative literal would raise
        `expected ')'` from two levels up, which is the wrong layer telling a
        user the wrong thing.

        ⚠ IT LOOPS. `x::BIGINT::DOUBLE` is legal in DuckDB and is two casts;
        a single `if` would parse the first and leave the second to blow up in
        the caller.

        ⛔ IT DESUGARS TO THE SAME CALL NODE THE `CAST(x AS T)` ARM BUILDS, and
        that is the whole reason there is one binder arm. The two spellings ARE
        the same operation in the dialect being copied; giving them two
        lowerings lets one spelling be supported while the other is not, as
        `EXTRACT(DOW FROM x)` and `date_part('dow', x)` could be.
        """
        var e = base^
        while self._kind() == TK_DCOLON or self._kind() == TK_LBRACK:
            if self._kind() == TK_LBRACK:
                self._advance()  # '['
                enter_sql_nesting(self.nesting)
                var index = self._parse_expr()
                self.nesting -= 1
                self._expect(TK_RBRACK, "']' to close the list subscript")
                var sargs = Slab[SqlExpr]()
                sargs.append(e^)
                sargs.append(index^)
                e = SqlExpr.call(String(_LIST_GET_DESUGAR_NAME), sargs^)
                continue
            self._advance()  # '::'
            var ty = self._parse_sql_type_name(String("the '::' cast operator"))
            var cargs = Slab[SqlExpr]()
            cargs.append(e^)
            cargs.append(SqlExpr.string_lit(ty))
            e = SqlExpr.call(String(_CAST_DESUGAR_NAME), cargs^)
        return e^

    def _parse_sql_type_name(mut self, ctx: String) raises -> String:
        """The TARGET TYPE of a cast, as written, lower-folded (by the lexer,
        or here for a double-quoted name: DuckDB resolves `"INTEGER"` as it
        resolves `integer`).

        ⛔ THE PARSER VALIDATES NO TYPE NAME AND THAT IS DELIBERATE — the same
        division of labour the `EXTRACT` arm states one screen up. This knows
        the SHAPE (a word, optionally two words, optionally parameterised);
        WHICH types this engine can convert to is the binder's table, and
        duplicating it here would give an unsupported target two different
        error messages depending on which file noticed first.

        ⭐ THE PARAMETERS TRAVEL **INSIDE** THE TOKEN — `decimal(18,4)`, not
        `decimal` — so the binder's refusal can name the type the user
        actually wrote. A refusal that says DECIMAL when the query said
        DECIMAL(18,4) invites the reader to try a different precision.
        """
        if self._kind() != TK_IDENT:
            raise Error(
                "SQL syntax error: " + ctx + " expects a type name, as in"
                + " CAST(<expr> AS BIGINT) or <expr>::BIGINT"
            )
        var ty = String(self.tokens[self.pos].text).lower()
        self._advance()
        # `DOUBLE PRECISION` is TWO words in the standard and one type. Taken
        # only when the second word is exactly `precision`, so a select list
        # like `CAST(v AS DOUBLE) precision` — an alias that happens to be
        # spelled that way — is not silently swallowed... which it would be,
        # were this not inside the parentheses. Inside them there is no alias
        # position, so the reading is unambiguous.
        if (
            ty == "double"
            and self._is_kw("precision")
        ):
            self._advance()
            ty = String("double precision")
        if self._kind() == TK_LPAREN:
            self._advance()  # '('
            ty += "("
            var first = True
            while self._kind() == TK_INT:
                if not first:
                    ty += ","
                # DuckDB 1.5.3 refuses a type parameter past BIGINT too, but
                # NOT with a Conversion Error (MEASURED: `DECIMAL(<big>, 2)` is
                # a Binder Error on the width, `VARCHAR(<big>)` a Parser Error).
                ty += String(self._small_int_tok(
                    "type parameter",
                    "DuckDB v1.5.3 refuses it too, as a Binder or Parser Error",
                ))
                first = False
                self._advance()
                if self._kind() == TK_COMMA:
                    self._advance()
                else:
                    break
            self._expect(TK_RPAREN, "')' to close the type parameters")
            ty += ")"
        return ty^

    def _parse_primary(mut self) raises -> SqlExpr:
        """A parenthesised expression, a function call and a CASE count as one
        level of nesting each; a parenthesised SELECT counts in
        `_parse_nested_select`."""
        var nests = primary_opens_a_level(self.tokens, self.pos)
        if nests:
            enter_sql_nesting(self.nesting)
        var e = self._parse_primary_body()
        if nests:
            self.nesting -= 1
        return e^

    def _parse_primary_body(mut self) raises -> SqlExpr:
        var k = self._kind()
        if k == TK_INT:
            var v = self.tokens[self.pos].int_val
            var big = String(self.tokens[self.pos].text)
            self._advance()
            var lit = SqlExpr.int_lit(v)
            # Past BIGINT: the digits ride in `text` (see `tokenize`).
            lit.text = big^
            return lit^
        if k == TK_FLOAT:
            var f = self.tokens[self.pos].float_val
            var digits = String(self.tokens[self.pos].text)
            self._advance()
            return SqlExpr.float_lit(f, digits^)
        if k == TK_STRING:
            var s = String(self.tokens[self.pos].text)
            self._advance()
            return SqlExpr.string_lit(s)
        if k == TK_STAR:
            self._advance()
            return SqlExpr.star()
        if k == TK_LPAREN:
            self._advance()
            # A parenthesized SELECT is a scalar subquery operand — reuses
            # the SAME re-entrant nested-SELECT primitive the CTE bodies use, so
            # the subquery gets the entire grammar. The binder lowers it to an
            # uncorrelated `CORR_KIND_SCALAR` subquery -> broadcast cross-join.
            if self._is_kw("select"):
                var body = self._parse_nested_select()
                self._expect(TK_RPAREN, "')' to close subquery")
                # Park the body in the flat side-table; the node carries only
                # its index. A NESTED subquery inside `body` was appended by the
                # recursive `_parse_select_stmt` above, so its index is lower —
                # the append order is inner-before-outer, which the binder walks
                # by index (no dependence on ordering).
                var idx = len(self.subqueries)
                self.subqueries.append(SubqueryDef(body^, SUBQ_SCALAR, String(""), String("")))
                return SqlExpr.subquery(idx)
            var inner = self._parse_expr()
            self._expect(TK_RPAREN, "')'")
            return inner^
        if k == TK_LBRACK:
            # `[` where an expression starts opens a DuckDB list (`[1, 2]`);
            # after an expression it is the list subscript of
            # `_parse_cast_suffix`.
            raise _list_literal_refusal()
        if k == TK_IDENT:
            var name = String(self.tokens[self.pos].text)
            # ⭐ A DOUBLE-QUOTED WORD IS NEVER A KEYWORD. `kw` is the word the
            # grammar arms below match on, and it is empty for a quoted token,
            # so `"case"`, `"true"`, `"date" '...'` and `"extract"(...)` are
            # names. A quoted word followed by `(` is a FUNCTION call whose
            # name resolves case-insensitively, as in DuckDB (`"SUM"(x)` is
            # `sum(x)`), so `name` is lower-folded for that one shape and the
            # aggregate / window / scalar-call arms see the folded spelling.
            var quoted = self.tokens[self.pos].int_val == _IDENT_QUOTED
            var kw = String("") if quoted else name.copy()
            if (
                quoted
                and self.pos + 1 < len(self.tokens)
                and self.tokens[self.pos + 1].kind == TK_LPAREN
            ):
                name = name.lower()
            # CASE expression:  CASE [operand] WHEN c THEN r ... [ELSE d] END.
            # `case` is a reserved word here — the tokenizer lower-folds it, and the
            # corpus never uses `case` as a column name.
            if kw == "case":
                self._advance()  # consume 'case'
                return self._parse_case()
            # ★ boolean literal: TRUE / FALSE.
            #
            # ⚠ ONLY WHEN THE NEXT TOKEN CANNOT MAKE IT A COLUMN. A table is
            # allowed a column called `true`, and without this arm the
            # tokenizer's lower-folded ident binds as exactly that
            # (`WHERE flag = true` raises "unknown column 'true'"). So the
            # keyword reading is taken only where a column reference cannot
            # continue — a `.` would make it a qualifier (`true.x`) and a `(`
            # a function call — and everywhere else the identifier reading
            # survives.
            if kw == "true" or kw == "false":
                var nk = (
                    self.tokens[self.pos + 1].kind
                    if self.pos + 1 < len(self.tokens)
                    else TK_EOF
                )
                if nk != TK_DOT and nk != TK_LPAREN:
                    self._advance()
                    return SqlExpr.bool_lit(kw == "true")
            # ★ the NULL literal (SX_NULL) — the same guard as
            # TRUE / FALSE above, for the same reason: `null.x` and `null(...)`
            # keep their column / call readings.
            if kw == "null":
                var nk2 = (
                    self.tokens[self.pos + 1].kind
                    if self.pos + 1 < len(self.tokens)
                    else TK_EOF
                )
                if nk2 != TK_DOT and nk2 != TK_LPAREN:
                    self._advance()
                    return SqlExpr.null_lit()
            # date literal:  date 'YYYY-MM-DD'
            if kw == "date" and self.pos + 1 < len(self.tokens) and self.tokens[self.pos + 1].kind == TK_STRING:
                self._advance()  # 'date'
                var ds = String(self.tokens[self.pos].text)
                self._advance()  # the quoted date string
                return SqlExpr.date_lit(ds)
            # ★ timestamp literal: `timestamp '...'` / `timestamptz '...'`.
            # THE SAME SHAPE AS THE DATE
            # ARM ABOVE and gated the same way — the keyword reading is taken
            # only when a quoted string follows, so a table with a column
            # called `timestamp` still binds as a column reference everywhere
            # else. Which of the two keywords was written rides the node: see
            # `SX_TIMESTAMP` for the measurement that makes them two
            # questions rather than two spellings.
            if (
                (kw == "timestamp" or kw == "timestamptz")
                and self.pos + 1 < len(self.tokens)
                and self.tokens[self.pos + 1].kind == TK_STRING
            ):
                var aware = kw == "timestamptz"
                self._advance()  # 'timestamp' / 'timestamptz'
                var ts = String(self.tokens[self.pos].text)
                self._advance()  # the quoted timestamp string
                return SqlExpr.timestamp_lit(ts, aware)
            # ★ INTERVAL literal (`sql_interval_parse`); a column called
            # `interval` still binds as a column reference. See `SX_INTERVAL`.
            if interval_literal_starts(self.tokens, self.pos):
                return parse_interval_literal(self.tokens, self.pos)
            if interval_count_is_expression(self.tokens, self.pos):
                raise Error(INTERVAL_COUNT_REFUSAL)
            # ★★ `EXTRACT(<field> FROM <expr>)`.
            #
            # A SEPARATE GRAMMAR ARM AND NOT A FUNCTION NAME, because `FROM`
            # inside the parentheses is not an argument separator: the general
            # call branch below would parse `YEAR` as a column reference and
            # then choke on the `FROM`. SQL's EXTRACT is spelled this way in
            # the standard and in every corpus query that uses it.
            #
            # IT LOWERS TO `date_part('<field>', <expr>)` AND THAT IS
            # DELIBERATE — the two ARE the same function in DuckDB v1.5.3
            # (`EXTRACT(YEAR FROM ts)` and `date_part('year', ts)` both answer
            # 2026 :: BIGINT over the same value), so rewriting here means the
            # binder needs ONE arm and the two spellings cannot drift apart.
            # A second binder arm is how `EXTRACT(DOW FROM x)` ends up
            # supported while `date_part('dow', x)` is not.
            #
            # THE FIELD IS TAKEN VERBATIM AND VALIDATED BY THE BINDER, never
            # here. This arm knows the SHAPE; which field names exist is the
            # binder's name table, and duplicating that list in the parser
            # would give an unsupported field two different error messages.
            if (
                kw == "extract"
                and self.pos + 1 < len(self.tokens)
                and self.tokens[self.pos + 1].kind == TK_LPAREN
            ):
                self._advance()  # 'extract'
                self._advance()  # '('
                # The field is a bare identifier in the standard spelling
                # (`EXTRACT(YEAR FROM ...)`); a quoted string is accepted too
                # so `EXTRACT('year' FROM ...)` does not have to be rewritten
                # by hand. Both reach the binder as the same string.
                var field = String("")
                if self._kind() == TK_IDENT or self._kind() == TK_STRING:
                    field = String(self.tokens[self.pos].text)
                    self._advance()
                else:
                    raise Error(
                        "SQL syntax error: EXTRACT expects a field name, as in"
                        + " EXTRACT(YEAR FROM <expr>)"
                    )
                if not self._is_kw("from"):
                    raise Error(
                        "SQL syntax error: EXTRACT(" + field
                        + " ...) is missing the FROM keyword — the spelling is"
                        + " EXTRACT(" + field + " FROM <expr>)"
                    )
                self._advance()  # 'from'
                var src = self._parse_expr()
                self._expect(TK_RPAREN, "')' to close EXTRACT(...)")
                var ex_args = Slab[SqlExpr]()
                ex_args.append(SqlExpr.string_lit(field))
                ex_args.append(src^)
                return SqlExpr.call(String("date_part"), ex_args^)
            # ★ `POSITION(<needle> IN <haystack>)` — the SQL-standard GRAMMAR
            # form. DuckDB v1.5.3
            # has no CALLABLE `position`: `position('b', 'abc')` is a Parser
            # Error there, and the IN form binds `position(haystack, needle)`
            # = `strpos` (MEASURED: `POSITION('b' IN 'abc')` = 2, `POSITION(''
            # IN 'abc')` = 1, `POSITION(NULL IN 'abc')` NULL, `POSITION('ß' IN
            # 'Straße')` = 5 — a CODEPOINT index). It lowers to the
            # `STRFNN_STRPOS` node under an UNLEXABLE desugar name
            # (`POSITION_IN_DESUGAR_NAME`), exactly as CAST does below.
            #
            # ⚠ IT FIRES ONLY WHEN AN `IN` SITS AT THE TOP LEVEL OF THE
            # PARENTHESES (`_position_in_form`). `position(a, b)` and
            # `position(a)` stay ordinary CALLS, so the fn table's `_R_POSITION`
            # row keeps refusing the comma form with its measured reason, and a
            # UDF declared as `position` is still reached by `position(x)` —
            # this arm takes no name away from the `<name>(<one arg>)` shape
            # `sql_name_claimed_by_grammar` answers for.
            if (
                kw == "position"
                and self.pos + 1 < len(self.tokens)
                and self.tokens[self.pos + 1].kind == TK_LPAREN
                and self._position_in_form(self.pos + 1)
            ):
                self._advance()  # 'position'
                self._advance()  # '('
                var needle = self._parse_op()
                self._expect_kw("in")
                var hay = self._parse_op()
                self._expect(TK_RPAREN, "')' to close POSITION(... IN ...)")
                var pargs = Slab[SqlExpr]()
                pargs.append(hay^)
                pargs.append(needle^)
                return SqlExpr.call(String(_POSITION_IN_DESUGAR_NAME), pargs^)
            # `SUBSTRING(s FROM start [FOR length])`, the standard form DuckDB
            # reads as `substring(s, start[, length])`. A `FROM` at the top
            # level of the parentheses decides it; `substring(a, b)` is a call.
            if (
                kw == "substring"
                and self.pos + 1 < len(self.tokens)
                and self.tokens[self.pos + 1].kind == TK_LPAREN
                and self._top_level_keyword(self.pos + 1, "from")
            ):
                self._advance()  # 'substring'
                self._advance()  # '('
                var sargs = Slab[SqlExpr]()
                sargs.append(self._parse_op())
                self._expect_kw("from")
                sargs.append(self._parse_op())
                if self._is_kw("for"):
                    self._advance()  # 'for'
                    sargs.append(self._parse_op())
                self._expect(TK_RPAREN, "')' to close SUBSTRING(... FROM ...)")
                return SqlExpr.call(String("substring"), sargs^)
            # ★★ `CAST(<expr> AS <type>)` / `TRY_CAST(<expr> AS <type>)`.
            #
            # A SEPARATE GRAMMAR ARM FOR THE SAME REASON `EXTRACT` HAS ONE:
            # `AS` inside the parentheses is not an argument separator, so the
            # general call branch below would parse `<expr>` and then die on
            # the bare identifier `AS` with `expected ')'`. That would be a
            # PARSER fact, not a capability one: the IR carries `EXPR_CAST` and
            # the wire carries `WireCast`.
            #
            # ⚠ IT FIRES ON THE NAME + `(` ONLY, so a column called `cast` is
            # still a column — the same guard the `true`/`false` arm above
            # states in full.
            #
            # ⛔ A MISSING `AS` IS ITS OWN SYNTAX ERROR AND NOT A FALL-THROUGH.
            # `cast(x)` refuses HERE, naming the keyword it is missing, rather
            # than reaching the BINDER as an unknown scalar function. That is a
            # DIFFERENT message from `nosuchfn(x)`'s — a parser that refuses
            # everything with one sentence proves nothing about any of them.
            if (
                (kw == "cast" or kw == "try_cast")
                and self.pos + 1 < len(self.tokens)
                and self.tokens[self.pos + 1].kind == TK_LPAREN
            ):
                var is_try = kw == "try_cast"
                var spelled = String("TRY_CAST") if is_try else String("CAST")
                self._advance()  # 'cast' / 'try_cast'
                self._advance()  # '('
                var csrc = self._parse_expr()
                if not self._is_kw("as"):
                    raise Error(
                        "SQL syntax error: " + spelled + " is missing the AS"
                        + " keyword — the spelling is " + spelled
                        + "(<expr> AS <type>)"
                    )
                self._advance()  # 'as'
                var cty = self._parse_sql_type_name(spelled)
                self._expect(TK_RPAREN, "')' to close " + spelled + "(...)")
                var cargs2 = Slab[SqlExpr]()
                cargs2.append(csrc^)
                cargs2.append(SqlExpr.string_lit(cty))
                return SqlExpr.call(
                    String(_TRY_CAST_DESUGAR_NAME) if is_try
                    else String(_CAST_DESUGAR_NAME),
                    cargs2^,
                )
            # aggregate call?  `sum(...)` / `count(*)` / `avg(...)` ...
            var agg = self._agg_code(name)
            if agg >= 0 and self.pos + 1 < len(self.tokens) and self.tokens[self.pos + 1].kind == TK_LPAREN:
                self._advance()  # func name
                self._advance()  # '('
                # COUNT(DISTINCT col) — the DISTINCT keyword precedes the arg.
                var is_distinct = False
                if self._is_kw("distinct"):
                    self._advance()
                    is_distinct = True
                var arg: SqlExpr
                if self._kind() == TK_STAR:
                    self._advance()  # COUNT(*) — sentinel STAR argument
                    arg = SqlExpr.star()
                else:
                    arg = self._parse_expr()
                self._expect(TK_RPAREN, "')'")
                # `<agg>(...) OVER (...)` — a WINDOWED aggregate. The OVER
                # keyword right after the closing `)` flips this from a plain
                # aggregate (SX_AGG -> GROUP BY) to a window function (SX_WINDOW ->
                # PARTITION BY node). win-running `SUM(value) OVER (...)`,
                # win-rolling `AVG(value) OVER (... ROWS ...)`.
                if self._is_kw("over"):
                    return self._parse_window_agg(UInt8(agg), arg^, is_distinct, name)
                # ⭐ `name` — THE SOURCE TOKEN, lower-folded by the tokenizer,
                # carried onto the node. `SXAGG_*` is a CODE and several names
                # reach one (`avg` and `mean` are both SXAGG_AVG), so the
                # unaliased output-column name cannot be re-derived from `op`
                # without answering `avg(v)` for a query that says `mean(v)`.
                # See `SqlExpr.agg` and `sql_bind_names._duckdb_agg_text`.
                return SqlExpr.agg(UInt8(agg), arg^, is_distinct, name)
            # ranking window function `RANK() / ROW_NUMBER() / DENSE_RANK()` — these
            # are NOT aggregates (no `_agg_code` entry) and are only valid with an
            # OVER clause. Detected BEFORE the general scalar-call branch so the
            # empty `()` + OVER is not mis-read as an unknown zero-arg function.
            var wrank = self._win_ranking_code(name)
            if wrank >= 0 and self.pos + 1 < len(self.tokens) and self.tokens[self.pos + 1].kind == TK_LPAREN:
                self._advance()  # func name
                self._expect(TK_LPAREN, "'('")
                self._expect(TK_RPAREN, "')' (ranking window functions take no arguments)")
                if not self._is_kw("over"):
                    raise Error(
                        "SQL syntax error: the ranking window function '" + name
                        + "' requires an OVER (...) clause"
                    )
                var wr = self._parse_over_clause(UInt8(wrank), String(""))
                wr.func_text = String(name)
                return SqlExpr.window(wr^)
            # VALUE window functions `LAG / LEAD / FIRST_VALUE / LAST_VALUE /
            # NTH_VALUE (col [, k [, default]]) OVER (...)`.
            # ⚠ ONLY WHEN `OVER` FOLLOWS THE ARGUMENT LIST: without
            # it `lag(x)` stays the ordinary scalar call below, which
            # `sql_fn_table` refuses with the `_R_AGGWINVALUE` family reason --
            # so the name is not taken away from the `<name>(<arg>)` shape.
            var wval = sql_win_value_code(name)
            if (
                wval >= 0
                and self.pos + 1 < len(self.tokens)
                and self.tokens[self.pos + 1].kind == TK_LPAREN
                and self._over_follows_call(self.pos + 1)
            ):
                var wv = self._parse_value_window(UInt8(wval), name)
                return SqlExpr.window(wv^)
            # DISTRIBUTION window functions `PERCENT_RANK() / CUME_DIST() /
            # NTILE(k) OVER (...)` -- the same OVER
            # lookahead as the value windows above, for the same reason.
            var wdist = sql_win_dist_code(name)
            if (
                wdist >= 0
                and self.pos + 1 < len(self.tokens)
                and self.tokens[self.pos + 1].kind == TK_LPAREN
                and self._over_follows_call(self.pos + 1)
            ):
                var wd = self._parse_dist_window(UInt8(wdist), name)
                return SqlExpr.window(wd^)
            # general scalar function call `name(arg, ...)` — reached only when
            # `name` is NOT a date-literal keyword or an aggregate name, so it
            # cleanly captures date_diff(...), sqrt(x), year(x), etc. The binder
            # dispatches on the (lower-folded) name and raises a clean Error for
            # any function it does not support (negative-corpus contract).
            if self.pos + 1 < len(self.tokens) and self.tokens[self.pos + 1].kind == TK_LPAREN:
                self._advance()  # func name
                self._advance()  # '('
                # ⭐ `f(DISTINCT x)` — REFUSED BY NAME RATHER THAN AS A SYNTAX
                # ACCIDENT. This branch parses arguments with `_parse_expr`, and
                # `distinct` is an ordinary `TK_IDENT` to the tokenizer — so
                # without this arm `median(DISTINCT q)` would parse `DISTINCT`
                # as a COLUMN REFERENCE, find `q` where it wants `,` or `)`, and
                # refuse with "SQL syntax error: expected ')'". That message is TRUE about
                # the token stream and USELESS to the user: it describes
                # where the parser gave up, not what is unsupported, and it
                # names a construct (`)`) the query already had.
                #
                # ⚠ THE SIX STATISTICAL NAMES RIDE THIS BRANCH, not the
                # `_agg_code` one above, which is the whole reason they land
                # here: `count`/`sum`/`avg`/`min`/`max`/`mean` have an
                # `_agg_code` entry and parse DISTINCT explicitly; `median` /
                # `stddev` / `stddev_samp` / `var_samp` / `variance` / `corr`
                # do not. So this arm gives the SX_CALL half the same ANSWER the
                # SX_AGG half already gives from the binder ("DISTINCT is only
                # supported on COUNT") instead of a parser artifact.
                #
                # ⛔ IT REFUSES; IT DOES NOT IMPLEMENT DISTINCT. The kernels have
                # no per-group distinct set for these statistics, and a parser
                # that ACCEPTED the keyword and dropped it would answer the
                # NON-distinct value — a wrong number wearing a supported
                # query's clothes, which is strictly worse than the artifact.
                #
                # ⚠ AND IT REJECTS NO CALL THAT IS OTHERWISE LEGAL. The guard is
                # `distinct` FOLLOWED BY SOMETHING THAT IS NOT `,` OR `)`, so a
                # (bizarre, but legal in this dialect) column named `distinct`
                # still parses as `f(distinct)` / `f(distinct, x)`, and a
                # quoted `"distinct"` is never the quantifier. Only
                # `DISTINCT <expr>`, the SQL quantifier form, is intercepted,
                # and that form has no other parse.
                if self._is_kw("distinct"):
                    var _dk = self.tokens[self.pos + 1].kind if self.pos + 1 < len(self.tokens) else TK_EOF
                    if _dk != TK_COMMA and _dk != TK_RPAREN:
                        if sql_call_is_aggregate(name):
                            raise Error(
                                "SQL not supported: DISTINCT inside '" + name
                                + "(...)'. DISTINCT is only supported on COUNT"
                                + " on this surface (`count(DISTINCT x)`); the"
                                + " statistical aggregates have no per-group"
                                + " distinct set, and dropping the keyword"
                                + " would answer the NON-distinct value"
                            )
                        raise Error(
                            "SQL syntax error: DISTINCT is not valid inside the"
                            + " scalar function '" + name + "(...)' — the"
                            + " DISTINCT quantifier belongs to an aggregate"
                            + " call, and on this surface only COUNT takes it"
                        )
                var call_args = Slab[SqlExpr]()
                if self._kind() != TK_RPAREN:
                    while True:
                        call_args.append(self._parse_expr())
                        if self._kind() == TK_COMMA:
                            self._advance()
                            continue
                        break
                self._expect(TK_RPAREN, "')'")
                return SqlExpr.call(name, call_args^)
            # plain column ref (optionally `t.col`). The qualifier `t` is
            # PRESERVED (load-bearing for correlated-subquery inner/outer column
            # classification; the ordinary binder ignores it).
            self._advance()
            var qualifier = String("")
            if self._kind() == TK_DOT:
                self._advance()
                if self._kind() != TK_IDENT:
                    raise Error("SQL syntax error: expected column after '.'")
                qualifier = name
                name = String(self.tokens[self.pos].text)
                self._advance()
            return SqlExpr.column(name, qualifier)
        if self._kind() == TK_TILDE:
            # PREFIX `~` is DuckDB's BITWISE NOT (`~5` = -6, MEASURED v1.5.3);
            # the infix `~` above is the regex match. No bitwise operator here.
            raise Error(
                "SQL not supported: the bitwise NOT operator `~` (DuckDB answers"
                " `~5` = -6). This engine has no bitwise operator; an INFIX"
                " `x ~ 'pattern'` is the regular-expression match, which is served"
            )
        raise Error("SQL syntax error: unexpected token in expression")

    @always_inline
    def _agg_code(self, name: String) -> Int:
        """Return the SXAGG_* code for an aggregate function name, or -1.

        ⛔ THE SET LIVES IN `sql_ast.sql_agg_code` AND THIS DELEGATES. Spelled
        here, privately, the only component that could ask "does the grammar
        already claim this name" would be the parser — and the UDF declare
        door, which has to ask exactly that, could not, so those names would be
        declarable and then silently replaced; see
        `sql_name_claimed_by_grammar`."""
        return sql_agg_code(name)

    @always_inline
    def _win_ranking_code(self, name: String) -> Int:
        """Return the SXWIN_* code for a RANKING window function name (which takes
        no argument and is valid only with OVER), or -1. The aggregate window
        functions (SUM/COUNT/MIN/MAX/AVG) are NOT here — they ride the `_agg_code`
        parse path and gain OVER after their argument list.

        ⛔ Delegates to `sql_ast.sql_win_ranking_code` for the reason
        `_agg_code` above states."""
        return sql_win_ranking_code(name)

    @always_inline
    def _agg_to_win_code(self, agg: UInt8) raises -> UInt8:
        """Map an SXAGG_* code to its SXWIN_* window-aggregate counterpart."""
        if agg == SXAGG_SUM:
            return SXWIN_SUM
        if agg == SXAGG_COUNT:
            return SXWIN_COUNT
        if agg == SXAGG_MIN:
            return SXWIN_MIN
        if agg == SXAGG_MAX:
            return SXWIN_MAX
        if agg == SXAGG_AVG:
            return SXWIN_AVG
        raise Error("SQL bind error: unsupported aggregate in an OVER clause")

    def _parse_window_agg(mut self, agg: UInt8, var arg: SqlExpr, is_distinct: Bool, name: String) raises -> SqlExpr:
        """Finalize a `<agg>(<arg>) OVER (...)` windowed aggregate — the `over`
        keyword is at the current position. The argument must be a bare column
        (`SUM(value)`) or `*` (`COUNT(*)`); a complex aggregate argument in an OVER
        clause is not in the corpus and raises cleanly. DISTINCT is not supported in
        a window aggregate."""
        if is_distinct:
            raise Error("SQL not supported: DISTINCT inside an OVER (window) aggregate")
        var win_func = self._agg_to_win_code(agg)
        var arg_col: String
        if arg.tag == SX_STAR:
            arg_col = String("")  # COUNT(*) OVER — no argument column
        elif arg.tag == SX_COLUMN:
            arg_col = String(arg.text)
        else:
            raise Error(
                "SQL not supported: a window aggregate argument must be a plain"
                + " column reference (e.g. `SUM(value) OVER ...`) or `*`"
            )
        var w = self._parse_over_clause(win_func, arg_col)
        w.func_text = String(name)
        if arg.tag == SX_COLUMN:
            w.arg_qual = String(arg.qualifier)
        return SqlExpr.window(w^)

    def _parse_dist_window(mut self, func: UInt8, fname: String) raises -> SqlWindowData:
        """`percent_rank() OVER (...)`, `cume_dist() OVER (...)`, `ntile(k)
        OVER (...)` — the name is at the current position and `OVER` is known
        to follow the argument list.

        ⚠ `ntile`'s bucket count is a POSITIVE INTEGER LITERAL here. DuckDB
        v1.5.3 also takes a column (a per-row bucket count) and raises
        `Argument for ntile must be greater than zero` at run time for 0 or a
        negative literal; both are refused at parse time here, BY NAME, rather
        than handed to a kernel that reads one plan-time count."""
        self._advance()  # function name
        self._expect(TK_LPAREN, "'('")
        var buckets: Int64 = 0
        if func == SXWIN_NTILE:
            if self._kind() != TK_INT:
                raise Error(
                    "SQL not supported: ntile(...)'s bucket count must be a"
                    " positive integer literal here, e.g. `ntile(4) OVER (ORDER"
                    " BY k)` (a column-valued count is a per-row bucket count"
                    " this window node cannot carry)"
                )
            buckets = self._small_int_tok("ntile bucket count")
            self._advance()
            if buckets <= 0:
                raise Error(
                    "SQL bind error: ntile(" + String(buckets) + ") — the bucket"
                    " count must be greater than zero (DuckDB v1.5.3: `Argument"
                    " for ntile must be greater than zero`)"
                )
            self._expect(TK_RPAREN, "')' after ntile's bucket count")
        else:
            self._expect(
                TK_RPAREN, "')' (" + fname + "() takes no arguments)"
            )
        var w = self._parse_over_clause(func, String(""))
        w.value_offset = buckets
        w.func_text = String(fname)
        return w^

    def _over_follows_call(self, lparen: Int) -> Bool:
        """True iff the argument list opening at token `lparen` is closed by a
        `)` that is followed by the keyword OVER. Pure lookahead -- no token is
        consumed -- so a value-window NAME without OVER falls through to the
        scalar-call branch like any other name."""
        var depth = 0
        var j = lparen
        while j < len(self.tokens):
            var k = self.tokens[j].kind
            if k == TK_EOF:
                return False
            if k == TK_LPAREN:
                depth += 1
            elif k == TK_RPAREN:
                depth -= 1
                if depth == 0:
                    return (
                        j + 1 < len(self.tokens)
                        and _tok_is_kw(self.tokens[j + 1], "over")
                    )
            j += 1
        return False

    def _parse_value_window_int(mut self, fname: String, what: String) raises -> Int64:
        """A SIGNED integer literal argument (LAG / LEAD offset, NTH_VALUE n).

        ⚠ ONLY A LITERAL, AND ONLY AN INTEGER. DuckDB v1.5.3 also accepts
        `lag(v, 1.5)` (it rounds to 2) and `lag(v, NULL)` (every row NULL); the
        window IR carries an `Int` offset and no cast, so those REFUSE by name
        rather than truncate."""
        var neg = False
        if self._kind() == TK_MINUS:
            neg = True
            self._advance()
        if self._kind() != TK_INT:
            raise Error(
                "SQL not supported: the " + what + " of " + fname + "(...) OVER"
                + " must be an INTEGER literal (e.g. `" + fname + "(v, 2)`) --"
                + " an expression, a NULL or a fractional offset is not lowered to"
                + " the window operator"
            )
        var v = self._small_int_tok(what + " of " + fname + "()")
        self._advance()
        return -v if neg else v

    def _parse_value_window(mut self, func: UInt8, fname: String) raises -> SqlWindowData:
        """`LAG / LEAD (col [, offset [, default]])`, `FIRST_VALUE / LAST_VALUE
        (col)`, `NTH_VALUE (col, n)`, then the OVER clause -- the name token is
        at the current position and `_over_follows_call` has already seen the
        OVER.

        The argument must be a plain column (the window IR names its input by
        column, as for the aggregate windows); the DEFAULT must be a literal --
        INT, FLOAT, STRING, `DATE '...'` or NULL (a NULL default is no default:
        `LAG(x, 1, NULL)` is `LAG(x, 1)` in SQL). `RESPECT NULLS` is the SQL
        default and is accepted; `IGNORE NULLS` refuses by name."""
        self._advance()  # function name
        self._expect(TK_LPAREN, "'('")
        if self._kind() != TK_IDENT:
            raise Error(
                "SQL not supported: the argument of " + fname + "(...) OVER must"
                + " be a plain column reference (e.g. `" + fname + "(v) OVER"
                + " (...)`) -- an expression argument is not lowered to the window"
                + " operator"
            )
        var col = String(self.tokens[self.pos].text)
        var col_qual = String("")
        self._advance()
        if self._kind() == TK_DOT:
            self._advance()
            if self._kind() != TK_IDENT:
                raise Error("SQL syntax error: expected column after '.' in " + fname + "(...)")
            col_qual = col^
            col = String(self.tokens[self.pos].text)
            self._advance()
        if not (
            self._kind() == TK_COMMA
            or self._kind() == TK_RPAREN
            or self._is_kw("ignore")
            or self._is_kw("respect")
        ):
            raise Error(
                "SQL not supported: the argument of " + fname + "(...) OVER must"
                + " be a plain column reference (e.g. `" + fname + "(v) OVER"
                + " (...)`) -- an expression argument is not lowered to the window"
                + " operator"
            )
        var is_shift = func == SXWIN_LAG or func == SXWIN_LEAD
        var offset: Int64 = 1 if is_shift else 0
        var has_default = False
        var dkind = SX_INT
        var dint: Int64 = 0
        var dfloat: Float64 = 0.0
        var dtext = String("")
        var offset_written = False
        var null_default = False
        if self._kind() == TK_COMMA:
            if func == SXWIN_FIRST_VALUE or func == SXWIN_LAST_VALUE:
                raise Error(
                    "SQL syntax error: " + fname + "() takes exactly ONE argument,"
                    + " the column (DuckDB v1.5.3: 'Incorrect number of parameters')"
                )
            self._advance()
            var what = String("offset") if is_shift else String("n")
            offset = self._parse_value_window_int(fname, what)
            offset_written = True
            if self._kind() == TK_COMMA:
                if not is_shift:
                    raise Error(
                        "SQL syntax error: " + fname + "() takes two arguments,"
                        + " the column and n"
                    )
                self._advance()
                var neg = False
                if self._kind() == TK_MINUS:
                    neg = True
                    self._advance()
                if self._kind() == TK_INT:
                    has_default = True
                    dkind = SX_INT
                    if neg and self.tokens[self.pos].text == "9223372036854775808":
                        # `-9223372036854775808` IS a BIGINT (Int64.MIN): its
                        # magnitude alone is past BIGINT, so it must not reach
                        # the out-of-range refusal below.
                        dint = Int64.MIN
                    else:
                        dint = self._small_int_tok("default of " + fname + "()")
                        if neg:
                            dint = -dint
                    self._advance()
                elif self._kind() == TK_FLOAT:
                    has_default = True
                    dkind = SX_FLOAT
                    dfloat = self.tokens[self.pos].float_val
                    if neg:
                        dfloat = -dfloat
                    self._advance()
                elif not neg and self._kind() == TK_STRING:
                    has_default = True
                    dkind = SX_STRING
                    dtext = String(self.tokens[self.pos].text)
                    self._advance()
                elif (
                    not neg
                    and self._is_kw("date")
                    and self.pos + 1 < len(self.tokens)
                    and self.tokens[self.pos + 1].kind == TK_STRING
                ):
                    self._advance()
                    has_default = True
                    dkind = SX_DATE
                    dtext = String(self.tokens[self.pos].text)
                    self._advance()
                elif not neg and self._is_kw("null"):
                    self._advance()  # a NULL default IS no default
                    null_default = True
                else:
                    raise Error(
                        "SQL not supported: the DEFAULT of " + fname + "(col, k,"
                        + " default) OVER must be a literal -- an INTEGER, a FLOAT,"
                        + " a STRING, DATE '...' or NULL; an expression default is"
                        + " not lowered to the window operator"
                    )
        elif func == SXWIN_NTH_VALUE:
            raise Error(
                "SQL syntax error: NTH_VALUE needs 2 parameters, the column and n"
                + " (e.g. `nth_value(v, 2) OVER (...)`)"
            )
        if self._is_kw("ignore"):
            raise Error(
                "SQL not supported: " + fname + "(... IGNORE NULLS) -- the window"
                + " operator copies a NULL cell as NULL (RESPECT NULLS, the SQL"
                + " default) and has no arm that skips it"
            )
        if self._is_kw("respect"):
            self._advance()
            self._expect_kw("nulls")
        self._expect(TK_RPAREN, "')' to close " + fname + "(...)")
        var w = self._parse_over_clause(func, col)
        w.arg_qual = col_qual^
        w.value_offset = offset
        w.has_default = has_default
        w.default_kind = dkind
        w.default_int = dint
        w.default_float = dfloat
        w.default_text = dtext^
        w.offset_written = offset_written
        w.null_default = null_default
        w.func_text = String(fname)
        return w^

    def _parse_over_clause(mut self, func: UInt8, arg_col: String) raises -> SqlWindowData:
        """Parse `OVER ( [PARTITION BY col, ...]
        [ORDER BY col [ASC|DESC] [NULLS FIRST|LAST], ...] [ROWS|RANGE <frame>] )` — the `over` keyword is at the current position.
        Returns the fully-populated `SqlWindowData` (function + arg + keys + frame).
        A partition / order operand is a column name, or a computed key that
        `_parse_window_col` parks in `window_keys`."""
        self._expect_kw("over")
        # ⛔ A NAMED WINDOW IS USED BEFORE IT IS DEFINED, so the `WINDOW`
        # clause refusal in `_refuse_unserved_clause_word` cannot see the
        # spelling a user actually writes: `sum(v) OVER w ... WINDOW w AS (...)`
        # would die HERE on "expected '(' after OVER", and `OVER (w ORDER BY k)`
        # on "expected ')' to close the OVER clause" -- paren messages for queries
        # DuckDB v1.5.3 answers. Nothing but `(` may follow OVER in this
        # grammar, and inside the parentheses only PARTITION / ORDER / a frame
        # unit may open the specification, so any other identifier IS a window
        # name. `groups` is excluded on purpose: it is an (unserved) frame UNIT
        # and keeps its own message rather than being misnamed as a window.
        if self._kind() == TK_IDENT:
            self._refuse_named_window_ref(self.tokens[self.pos].text, False)
        self._expect(TK_LPAREN, "'(' after OVER")
        if self._kind() == TK_IDENT and not (
            self._is_kw("partition")
            or self._is_kw("order")
            or self._is_kw("rows")
            or self._is_kw("range")
            or self._is_kw("groups")
        ):
            self._refuse_named_window_ref(self.tokens[self.pos].text, True)
        var pby = List[String]()
        var oby = List[String]()
        var desc = List[Bool]()
        var pqual = List[String]()
        var oqual = List[String]()
        var nfirst = List[Optional[Bool]]()
        var pexpr = List[Int]()
        var oexpr = List[Int]()
        var ascw = List[Bool]()  # parallel to `oby`: an `ASC` was written
        if self._is_kw("partition"):
            self._advance()
            self._expect_kw("by")
            while True:
                var pq = String("")
                var pe = -1
                pby.append(self._parse_window_col(String("PARTITION BY"), pq, pe))
                pqual.append(pq^)
                pexpr.append(pe)
                if self._kind() == TK_COMMA:
                    self._advance()
                    continue
                break
        if self._is_kw("order"):
            self._advance()
            self._expect_kw("by")
            while True:
                var oq = String("")
                var oe = -1
                var c = self._parse_window_col(String("ORDER BY"), oq, oe)
                oqual.append(oq^)
                oexpr.append(oe)
                var d = False
                var asc = False
                if self._is_kw("asc"):
                    self._advance()
                    asc = True
                elif self._is_kw("desc"):
                    self._advance()
                    d = True
                ascw.append(asc)
                var nf = Optional[Bool](None)
                if self._is_kw("nulls"):
                    self._advance()
                    if self._is_kw("first"):
                        self._advance()
                        nf = Optional[Bool](True)
                    elif self._is_kw("last"):
                        self._advance()
                        nf = Optional[Bool](False)
                    else:
                        raise Error(
                            "SQL syntax error: ORDER BY ... NULLS expects FIRST"
                            " or LAST"
                        )
                nfirst.append(nf^)
                oby.append(c)
                desc.append(d)
                if self._kind() == TK_COMMA:
                    self._advance()
                    continue
                break
        var w = SqlWindowData(func, arg_col, pby^, oby^, desc^)
        w.partition_qual = pqual^
        w.order_qual = oqual^
        w.nulls_first = nfirst^
        w.partition_key_expr = pexpr^
        w.order_key_expr = oexpr^
        w.asc_written = ascw^
        if self._is_kw("rows") or self._is_kw("range"):
            self._parse_frame(w)
        self._expect(TK_RPAREN, "')' to close the OVER clause")
        return w^

    def _refuse_named_window_ref(self, name: String, in_parens: Bool) raises:
        """Refuse `OVER <name>` / `OVER (<name> ...)` BY NAME. Serving it is a
        frontend substitution (every inline specification it can name is
        served), but the reference precedes the `WINDOW` clause that defines
        it, so it needs the specification resolved after the SELECT is parsed;
        until then it is refused rather than guessed."""
        var spelled = String("OVER ") + name
        if in_parens:
            spelled = String("OVER (") + name + " ...)"
        raise Error(
            "SQL not supported: a named window reference `" + spelled + "` (a"
            " window defined by a WINDOW clause). Write the window specification"
            " inline in each OVER (...), e.g. `OVER (PARTITION BY k ORDER BY t)`."
        )

    def _parse_window_col(
        mut self, clause: String, mut qual: String, mut key_expr: Int
    ) raises -> String:
        """Parse one key inside an OVER clause: a column reference `ident [.
        ident]`, whose (last-component) name is returned with its qualifier in
        `qual` ("" when none was written), or a computed key that starts as a
        call, `count(*)` or `sum(q) / count(*)`. ⛔ Dropping the qualifier here
        would make `PARTITION BY Q.k`, over a join whose sides share a column
        name, read the LEFT `k` — a silent wrong answer (see
        `SqlWindowData.partition_qual`). `clause` is "PARTITION BY" or "ORDER
        BY", and exists ONLY so the refusal below can name the clause the
        reader actually wrote.

        A COMPUTED KEY is recognised by the `(` after its first identifier (the
        token after a column key is always `,`, ORDER, ROWS, RANGE, ASC, DESC,
        NULLS or `)`). It is parsed from that identifier as a whole expression
        and appended to `window_keys`; `key_expr` gets its index there, `qual`
        is "", and the name returned is its hidden `_window_key_name`. The
        window holds only that index, so the AST stays acyclic through
        SX_WINDOW. The key is served where the SELECT aggregates; elsewhere
        `_parse_select_stmt` raises the refusal recorded here, which names the
        clause and the call. Without that refusal `OVER (PARTITION BY
        affine(g))` would die in `_parse_over_clause` with "expected ')' to
        close the OVER clause", a message about parentheses that are balanced.
        """
        if self._kind() != TK_IDENT:
            raise Error("SQL syntax error: expected a column name in the OVER clause")
        var start = self.pos
        var nm = String(self.tokens[self.pos].text)
        self._advance()
        if self._kind() == TK_DOT:
            self._advance()
            if self._kind() != TK_IDENT:
                raise Error("SQL syntax error: expected column after '.' in OVER clause")
            qual = nm^
            nm = String(self.tokens[self.pos].text)
            self._advance()
        if self._kind() == TK_LPAREN:
            self.window_key_refusals.append(
                "SQL not supported: a window " + clause + " key must be a plain"
                + " column reference (e.g. `OVER (" + clause + " g)`) — `" + nm
                + "(...)` computes the key, which this engine cannot lower yet"
            )
            self.pos = start
            var e = self._parse_expr()
            key_expr = len(self.window_keys)
            self.window_keys.append(e^)
            qual = String("")
            return _window_key_name(key_expr)
        return nm

    def _parse_frame(mut self, mut w: SqlWindowData) raises:
        """Parse a `ROWS|RANGE (BETWEEN <start> AND <end> | <start>)` frame and set
        it on `w`. The single-bound shorthand `ROWS <start>` means
        `BETWEEN <start> AND CURRENT ROW`."""
        var units = SXFRAME_ROWS if self._is_kw("rows") else SXFRAME_RANGE
        self._advance()  # rows / range
        var start_tag: UInt8
        var start_off: Int64
        var end_tag: UInt8
        var end_off: Int64
        if self._is_kw("between"):
            self._advance()
            var s = self._parse_frame_bound(units)
            start_tag = s[0]
            start_off = s[1]
            self._expect_kw("and")
            var e = self._parse_frame_bound(units)
            end_tag = e[0]
            end_off = e[1]
        else:
            var s = self._parse_frame_bound(units)
            start_tag = s[0]
            start_off = s[1]
            end_tag = SXFRAME_CURRENT_ROW
            end_off = Int64(0)
        w.set_frame(units, start_tag, start_off, end_tag, end_off)

    def _parse_frame_bound(mut self, units: UInt8) raises -> Tuple[UInt8, Int64]:
        """Parse one frame bound -> (bound_tag, offset). Forms: `UNBOUNDED
        PRECEDING`, `UNBOUNDED FOLLOWING`, `CURRENT ROW`, `<n> PRECEDING`,
        `<n> FOLLOWING`."""
        if self._is_kw("unbounded"):
            self._advance()
            if self._is_kw("preceding"):
                self._advance()
                return (SXFRAME_UNBOUNDED_PRECEDING, Int64(0))
            if self._is_kw("following"):
                self._advance()
                return (SXFRAME_UNBOUNDED_FOLLOWING, Int64(0))
            raise Error("SQL syntax error: expected PRECEDING / FOLLOWING after UNBOUNDED")
        if self._is_kw("current"):
            self._advance()
            self._expect_kw("row")
            return (SXFRAME_CURRENT_ROW, Int64(0))
        if self._kind() == TK_INT:
            if units == SXFRAME_RANGE and self.tokens[self.pos].text.byte_length() > 0:
                # ⛔ NOT `_small_int_tok`'s sentence:
                # DuckDB 1.5.3 ANSWERS a RANGE offset past BIGINT
                # (MEASURED: `sum(k) OVER (ORDER BY k RANGE BETWEEN
                # 18446744073709551617 PRECEDING AND CURRENT ROW)` is the
                # running sum), so "DuckDB raises" would be false here. The
                # ROWS offset DOES raise in DuckDB and keeps that sentence.
                raise Error(
                    "SQL not supported: the RANGE frame offset "
                    + self.tokens[self.pos].text
                    + " is past BIGINT, and this engine's frame offsets are"
                    + " BIGINT. DuckDB v1.5.3 answers it (it compares a RANGE"
                    + " offset with the ORDER BY key widened to HUGEINT). An"
                    + " offset at least as wide as the ORDER BY key's range is"
                    + " the same frame as UNBOUNDED PRECEDING / FOLLOWING,"
                    + " which is served."
                )
            var n = self._small_int_tok("window frame offset")
            self._advance()
            if self._is_kw("preceding"):
                self._advance()
                return (SXFRAME_PRECEDING, n)
            if self._is_kw("following"):
                self._advance()
                return (SXFRAME_FOLLOWING, n)
            raise Error("SQL syntax error: expected PRECEDING / FOLLOWING after a frame offset")
        raise Error(
            "SQL syntax error: expected a frame bound (UNBOUNDED PRECEDING/FOLLOWING,"
            + " CURRENT ROW, or `<n> PRECEDING/FOLLOWING`)"
        )


def _series_arg_of(e: SqlExpr) -> SeriesArg:
    """The literal facts of one `generate_series` / `range` argument. An
    integer literal past BIGINT (its digits kept in `text`) is `OTHER`."""
    if e.tag == SX_INT and e.text.byte_length() == 0:
        return SeriesArg(SERIES_ARG_INT, e.int_val)
    if e.tag == SX_NULL:
        return SeriesArg(SERIES_ARG_NULL)
    if e.tag == SX_DATE:
        return SeriesArg(SERIES_ARG_DATE, 0, e.text)
    if e.tag == SX_TIMESTAMP:
        if e.op == TSLIT_AWARE:
            return SeriesArg(SERIES_ARG_TIMESTAMPTZ, 0, e.text)
        return SeriesArg(SERIES_ARG_TIMESTAMP, 0, e.text)
    if e.tag == SX_INTERVAL:
        return SeriesArg(SERIES_ARG_INTERVAL, e.int_val, String(""), e.op)
    if e.tag == SX_COLUMN:
        return SeriesArg(SERIES_ARG_COLUMN, 0, e.text)
    if e.tag == SX_STRING:
        return SeriesArg(SERIES_ARG_STRING, 0, e.text)
    if e.tag == SX_FLOAT:
        return SeriesArg(SERIES_ARG_DECIMAL, 0, e.text)
    return SeriesArg(SERIES_ARG_OTHER)


def _and_into(var acc: Optional[SqlExpr], var p: SqlExpr) -> Optional[SqlExpr]:
    """Conjoin `p` into `acc` (`acc AND p`), or seed `acc` with `p` if empty."""
    if acc:
        return Optional(SqlExpr.binary(SXOP_AND, acc.take(), p^))
    return Optional(p^)


def _tail_clause_name(stmt: SelectStmt) -> String:
    """The first of ORDER BY / LIMIT / OFFSET that `stmt` carries, spelled as
    the clause is written, or "" when it carries none. (FETCH FIRST parses onto
    `limit`.)"""
    if len(stmt.order_by) > 0:
        return String("ORDER BY")
    if stmt.limit:
        return String("LIMIT")
    if stmt.offset:
        return String("OFFSET")
    return String("")


def _select_star_from(name: String) raises -> SelectStmt:
    """Synthesize the `SELECT * FROM <name>` source for a bare-table `COPY <table>
    TO ...` — so a COPY of a catalog/CTAS table binds through the SAME select binder
    path a `COPY (SELECT * FROM <table>) TO ...` subquery source would."""
    var stmt = SelectStmt()
    stmt.select_items.append(SelectItem(SqlExpr.star(), Optional[String](), True))
    stmt.from_tables.append(FromRelation.named(name, String("")))
    return stmt^


def parse_sql(var tokens: List[Token]) raises -> SqlStatement:
    """Parse a tokenized analytical statement (SELECT / COPY / CREATE ... AS) into
    a `SqlStatement`."""
    var p = _Parser(tokens^)
    return p.parse()


def _mark_in_list_negated(mut e: SqlExpr):
    """`e` is the operand of a prefix NOT. When it is ONE desugared `x IN (...)`
    (an `in`-marked EQ, or an `in`-marked OR joiner over them), re-mark the
    whole list `not in` -- DuckDB binds `NOT (x IN (...))` as NOT IN. A
    user-written OR (unmarked) is NOT descended: DuckDB keeps each IN inside
    `NOT (a IN (5) OR a = 7)` an IN, and unwraps it (MEASURED 1.5.3)."""
    if e.tag != SX_BINARY or e.text != "in":
        return
    e.text = String("not in")
    if e.op == SXOP_OR and e._binary:
        _mark_in_list_negated(e._binary.value().left[])
        _mark_in_list_negated(e._binary.value().right[])
