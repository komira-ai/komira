# =============================================================================
# komira_corpus_answer/difference.mojo -- the line of differences.tsv for two
# answers in the corpus's spelling, and the rule a host holds a cell to.
# =============================================================================
#
# `answer_difference` states how an answer differs from DuckDB's the way the
# TypeScript runner's `difference()` (node/tests/conformance/corpus.ts) does.
# By default every line is held byte for byte. An `AnswerRule` says what
# else a row cell may be, for a host that is not the oracle's:
#
# - The expected answers are DuckDB's on linux-x86_64 (`sql_oracle`), and
#   there every cell is held byte for byte, a NaN's sign included
#   (`AnswerRule()`, `is_reference_host`).
# - On any other host (`AnswerRule.of_case(query, False)`):
#   - a NaN cell is alike a NaN cell whatever the sign either spelling holds
#     (`nan`, `-nan`). IEEE 754 leaves the sign of the NaN an invalid
#     operation makes (0 * inf, inf - inf, 0 / 0) to the CPU: x86 sets it,
#     ARM clears it, in DuckDB as in the engine;
#   - in a case whose query calls a transcendental function
#     (`komira_plan_harness.libm_rule`), a DOUBLE cell is alike a DOUBLE cell
#     within `OFF_ORACLE_HOST_ULPS` units in the last place: the platform's
#     libm is not glibc.
#   Nothing else is alike: -0.0 and 0.0, inf and -inf, a NaN and a number,
#   digits further apart, digits apart in a case that calls no transcendental
#   function, a cell that is not a DOUBLE as the corpus spells one (an integer,
#   a decimal, text), and the header line all stay byte for byte.
# =============================================================================

from std.memory import bitcast
from std.sys.info import CompilationTarget

from komira_plan_harness import (
    FloatCell,
    FloatTolerance,
    float_cells_match,
    transcendental_tolerance,
)

from ._reads import _text_of
from .corpus_answer import corpus_float_text


# ---------------------------------------------------------------------------
# The rule a cell is held to
# ---------------------------------------------------------------------------


def is_reference_host() -> Bool:
    """Is this build's platform the oracle's, linux-x86_64, where every cell
    of an answer is held byte for byte?"""
    return CompilationTarget.is_linux() and CompilationTarget.is_x86()


struct AnswerRule(Copyable, Movable):
    """What a row cell of an answer may be beside DuckDB's, other than the
    same bytes: a NaN of the other sign (`nan_any_sign`), and a DOUBLE within
    `tolerance`."""

    var nan_any_sign: Bool
    var tolerance: FloatTolerance

    def __init__(out self):
        """Byte for byte: the rule on the reference host."""
        self.nan_any_sign = False
        self.tolerance = FloatTolerance()

    def __init__(out self, nan_any_sign: Bool, var tolerance: FloatTolerance):
        self.nan_any_sign = nan_any_sign
        self.tolerance = tolerance^

    @staticmethod
    def of_case(query: String, reference_host: Bool) -> AnswerRule:
        """The rule for the answer to `query`: byte for byte on the reference
        host; elsewhere a NaN of either sign, and the transcendental tolerance
        of `komira_plan_harness.libm_rule` for the query."""
        if reference_host:
            return AnswerRule()
        return AnswerRule(True, transcendental_tolerance(query, False))


def _is_nan_cell(cell: String) -> Bool:
    return cell == "nan" or cell == "-nan"


def _double_bits(cell: String) -> Optional[UInt64]:
    """The bits of a cell that is a DOUBLE as the corpus spells one (a finite
    number at its shortest digits, `inf` or `-inf`): the cell reads as a
    DOUBLE that is not a NaN, and the corpus spells that DOUBLE as the cell,
    so the cell names those bits and no others. None for any other cell."""
    var value: Float64
    try:
        value = atof(cell)
    except:
        return None
    if value != value:
        return None
    var bits = bitcast[DType.uint64](value)
    if corpus_float_text(bits, False) != cell:
        return None
    return bits


def cells_alike(got: String, want: String, rule: AnswerRule) -> Bool:
    """Is the cell `got` alike DuckDB's `want` under `rule`?"""
    if got == want:
        return True
    if rule.nan_any_sign and _is_nan_cell(got) and _is_nan_cell(want):
        return True
    if rule.tolerance.ulps == 0:
        return False
    var g = _double_bits(got)
    var w = _double_bits(want)
    if not g or not w:
        return False
    return float_cells_match(
        FloatCell(False, False, w.value()),
        FloatCell(False, False, g.value()),
        rule.tolerance,
        64,
    )


def _split_tab(line: String) -> List[String]:
    var cells = List[String]()
    for c in line.split("\t"):
        cells.append(String(c))
    return cells^


def _lines_alike(got: String, want: String, rule: AnswerRule) -> Bool:
    """Do two row lines hold as many cells, each alike under `rule`?"""
    if got == want:
        return True
    var g = _split_tab(got)
    var w = _split_tab(want)
    if len(g) != len(w):
        return False
    for i in range(len(g)):
        if not cells_alike(g[i], w[i], rule):
            return False
    return True


# ---------------------------------------------------------------------------
# The difference line
# ---------------------------------------------------------------------------


def _split_lf(text: String) -> List[String]:
    """JavaScript's `text.split("\\n")`: n LFs make n + 1 pieces."""
    var parts = List[String]()
    var raw = text.as_bytes()
    var start = 0
    for i in range(len(raw)):
        if raw[i] == 10:
            parts.append(String(text[byte = start : i]))
            start = i + 1
    parts.append(String(text[byte = start : len(raw)]))
    return parts^


def _json_string(text: String) -> String:
    """`JSON.stringify(text)` of a well-formed string: `"` and `\\` escaped,
    the controls as `\\b \\f \\r \\t` or `\\u00xx` (lower-case hex), all
    else as is. (A line holds no LF, so there is no `\\n`.)"""
    var digits = "0123456789abcdef".as_bytes()
    var out = List[UInt8]()
    out.append(34)
    for b in text.as_bytes():
        if b == 34 or b == 92:
            out.append(92)
            out.append(b)
        elif b == 8:
            out.append(92)
            out.append(98)
        elif b == 12:
            out.append(92)
            out.append(102)
        elif b == 13:
            out.append(92)
            out.append(114)
        elif b == 9:
            out.append(92)
            out.append(116)
        elif b < 0x20:
            out.append(92)
            out.append(117)
            out.append(48)
            out.append(48)
            out.append(digits[Int(b >> 4)])
            out.append(digits[Int(b & 0xF)])
        else:
            out.append(b)
    out.append(34)
    return _text_of(out)


def _show(lines: List[String], n: Int) -> String:
    if n < len(lines):
        return _json_string(lines[n])
    return String("no line")


def answer_difference(
    got: String, want: String, rule: AnswerRule = AnswerRule()
) -> Optional[String]:
    """How the answer `got` differs from DuckDB's `want`, or None when the
    texts are alike: equal byte for byte, or every row line alike under
    `rule`. The header line and the rows are compared apart, so a column
    named otherwise does not hide a wrong value: `header: got "<line>", want
    "<line>"` when the headers differ (byte for byte under every rule), `line
    <n>: got "<line>", want "<line>"` at the first row line that is not alike
    (`no line` past the end of one text; the final LF counts), and both,
    joined by `; `. A line is shown as a JSON string, so the text holds no
    TAB or LF of its own."""
    if got == want:
        return None
    var g = _split_lf(got)
    var w = _split_lf(want)
    var out = String()
    if g[0] != w[0]:
        out += "header: got " + _show(g, 0) + ", want " + _show(w, 0)
    var n = 1
    while n < len(g) and n < len(w) and _lines_alike(g[n], w[n], rule):
        n += 1
    if n < len(g) or n < len(w):
        if out.byte_length() > 0:
            out += "; "
        out += (
            "line " + String(n + 1) + ": got " + _show(g, n) + ", want "
            + _show(w, n)
        )
    if out.byte_length() == 0:
        return None
    return out^
