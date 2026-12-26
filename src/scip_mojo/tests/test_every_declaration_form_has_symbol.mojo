# =============================================================================
# test_every_declaration_form_has_symbol.mojo -- the corpus: every declaration
#   form Mojo has, and the symbol each one gets.
# =============================================================================
#
# tests/corpus/<name>.mojo holds hand-written Mojo covering the declaration
# forms, and tests/corpus/<name>.expected lists, by hand, each definition the
# indexer must write for it, in file order: the form, the line:column of the
# name (1-based, the column in UTF-8 bytes), the kind, the symbol id and the
# enclosing symbol id.
#
#   every_declaration_form_has_symbol  each corpus file's definitions are
#       exactly its expected lines: a form the indexer misses, a symbol it
#       adds, a wrong position, kind, id or enclosing symbol fails, naming the
#       file and the form.
#   the_corpus_covers_the_catalog  the forms the expected files list are the
#       catalog below, so a form dropped from the corpus fails too.
#   every_definition_is_well_formed  each occurrence is a definition whose
#       range is its name in the source and lies in its enclosing range, each
#       has one SymbolInformation, and each id parses back to itself.
# =============================================================================

from std.collections import Dict
from std.testing import TestSuite, assert_equal, assert_true

from kg_scip import SCIP_ROLE_DEFINITION, ScipDocument, format_symbol_id, parse_symbol_id
from scip_mojo import index_mojo_source


def _corpus() -> List[String]:
    return ["comptimes", "functions", "legacy", "lexical", "locals", "structs", "traits"]


def _catalog() -> List[String]:
    """Every declaration form the corpus covers, one entry per line in name
    order."""
    return [
        "alias-legacy",
        "alias-legacy-member",
        "comptime-after-semicolon-and-non-ascii",
        "comptime-before-semicolon",
        "comptime-function-type",
        "comptime-local",
        "comptime-local-in-comptime-if",
        "comptime-member",
        "comptime-member-parametric",
        "comptime-member-requirement",
        "comptime-multi-line-string",
        "comptime-non-ascii-name",
        "comptime-parametric",
        "comptime-parametric-multi-line",
        "comptime-plain",
        "comptime-string-of-hash",
        "comptime-string-of-quotes",
        "comptime-typed",
        "def-args-defaults",
        "def-backtick-name",
        "def-compile-time-params",
        "def-conventions",
        "def-decorator-args",
        "def-effects",
        "def-function-type-params",
        "def-infer-only",
        "def-keyword-only",
        "def-line-continuation",
        "def-main",
        "def-multi-line-header",
        "def-overload",
        "def-plain",
        "def-positional-only",
        "def-raises-return",
        "def-same-line-body",
        "def-stacked-decorators",
        "def-stub-body",
        "def-typed-raises",
        "def-unnamed-param",
        "def-variadic",
        "def-where-clause",
        "del-legacy",
        "field",
        "field-parametric-type",
        "fn-legacy",
        "fn-legacy-method",
        "local-comptime-for",
        "local-except",
        "local-for",
        "local-for-ref",
        "local-for-var",
        "local-implicit",
        "local-implicit-annotated",
        "local-nested-def",
        "local-ref",
        "local-var",
        "local-var-after-semicolon",
        "local-var-in-block",
        "local-var-in-nested-def",
        "local-var-same-name-other-function",
        "local-var-shadowing",
        "local-var-tuple",
        "local-var-typed",
        "local-var-uninitialized",
        "local-with-as",
        "method",
        "method-compile-time-params",
        "method-deinit",
        "method-dunder",
        "method-init",
        "method-init-copy",
        "method-init-implicit",
        "method-init-move",
        "method-ref-return",
        "method-same-line-body",
        "method-static",
        "param-after-infer-only",
        "param-bracketed-type",
        "param-compile-time",
        "param-compile-time-default",
        "param-convention-deinit",
        "param-convention-mut",
        "param-convention-out",
        "param-convention-ref-origin",
        "param-convention-var",
        "param-default",
        "param-default-comma-string",
        "param-default-string",
        "param-function-type",
        "param-infer-only",
        "param-keyword-only",
        "param-multi-line",
        "param-of-nested-def",
        "param-of-overload",
        "param-plain",
        "param-positional-only",
        "param-self",
        "param-self-deinit",
        "param-self-mut",
        "param-self-out",
        "param-self-ref",
        "param-variadic",
        "param-variadic-compile-time",
        "param-variadic-owned",
        "struct-conditional-conformance",
        "struct-decorated-conforming",
        "struct-parametric-multi-line",
        "struct-plain",
        "trait-method-default",
        "trait-method-docstring-stub",
        "trait-method-same-line-stub",
        "trait-method-static",
        "trait-parents",
        "trait-plain",
        "var-module",
    ]


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _kind_name(kind: Int32) -> String:
    """SCIP's name of a SymbolInformation.Kind (scip.proto)."""
    if kind == 8:
        return "Constant"
    if kind == 9:
        return "Constructor"
    if kind == 15:
        return "Field"
    if kind == 17:
        return "Function"
    if kind == 26:
        return "Method"
    if kind == 37:
        return "Parameter"
    if kind == 44:
        return "SelfParameter"
    if kind == 49:
        return "Struct"
    if kind == 53:
        return "Trait"
    if kind == 58:
        return "TypeParameter"
    if kind == 61:
        return "Variable"
    if kind == 70:
        return "TraitMethod"
    if kind == 80:
        return "StaticMethod"
    return "Kind" + String(kind)


def _index(name: String) raises -> ScipDocument:
    var text = _read("corpus/" + name + ".mojo")
    return index_mojo_source("corpus/" + name + ".mojo", "corpus." + name, text).document.copy()


def _dump(doc: ScipDocument) raises -> List[String]:
    """One line per definition, as the expected files hold them (without
    the form)."""
    var at = Dict[String, Int]()
    for i in range(len(doc.symbols)):
        at[doc.symbols[i].symbol] = i
    var out = List[String]()
    for i in range(len(doc.occurrences)):
        ref o = doc.occurrences[i]
        var kind = String("-")
        var enclosing = String("-")
        if o.symbol in at:
            ref s = doc.symbols[at[o.symbol]]
            kind = _kind_name(s.kind)
            enclosing = s.enclosing_symbol
        out.append(
            String(o.range[0] + 1) + ":" + String(o.range[1] + 1) + "\t" + kind + "\t" + o.symbol + "\t" + enclosing
        )
    return out^


@fieldwise_init
struct _Expected(Copyable, Movable):
    var form: String
    var line: String


def _expected(name: String) raises -> List[_Expected]:
    var out = List[_Expected]()
    var lines = _read("corpus/" + name + ".expected").split("\n")
    for i in range(len(lines)):
        var l = String(lines[i])
        if l.byte_length() == 0 or l.startswith("#"):
            continue
        var tab = l.find("\t").or_else(-1)
        assert_true(tab > 0, name + ".expected line " + String(i + 1) + " has no form")
        out.append(_Expected(String(l[byte=0:tab]), String(l[byte = tab + 1 : l.byte_length()])))
    return out^


def test_every_declaration_form_has_symbol() raises:
    var files = _corpus()
    for f in range(len(files)):
        var name = files[f]
        var want = _expected(name)
        var got = _dump(_index(name))
        var n = min(len(want), len(got))
        for i in range(n):
            assert_equal(
                got[i],
                want[i].line,
                "corpus/" + name + ".mojo, form " + want[i].form + " (definition " + String(i + 1) + ")",
            )
        for i in range(n, len(want)):
            assert_true(False, "corpus/" + name + ".mojo: no definition for form " + want[i].form + ": " + want[i].line)
        for i in range(n, len(got)):
            assert_true(False, "corpus/" + name + ".mojo: a definition the corpus does not list: " + got[i])


def test_the_corpus_covers_the_catalog() raises:
    var catalog = _catalog()
    var listed = Dict[String, Int]()
    var files = _corpus()
    for f in range(len(files)):
        var want = _expected(files[f])
        for i in range(len(want)):
            listed[want[i].form] = 1
    var in_catalog = Dict[String, Int]()
    for i in range(len(catalog)):
        in_catalog[catalog[i]] = 1
        if i > 0:
            assert_true(catalog[i - 1] < catalog[i], "the catalog is not in name order at " + catalog[i])
        assert_true(catalog[i] in listed, "form " + catalog[i] + " has no definition in the corpus")
    for e in listed.items():
        assert_true(e.key in in_catalog, "form " + e.key + " is in the corpus but not in the catalog")


def _token_at(text: String, line: Int, col: Int, end_col: Int) -> String:
    var lines = text.split("\n")
    var l = String(lines[line])
    return String(l[byte=col:end_col])


def _contains(outer: List[Int32], inner: List[Int32]) -> Bool:
    var o_end_line = outer[2] if len(outer) == 4 else outer[0]
    var o_end_col = outer[3] if len(outer) == 4 else outer[2]
    var i_end_line = inner[2] if len(inner) == 4 else inner[0]
    var i_end_col = inner[3] if len(inner) == 4 else inner[2]
    var starts_before = outer[0] < inner[0] or (outer[0] == inner[0] and outer[1] <= inner[1])
    var ends_after = o_end_line > i_end_line or (o_end_line == i_end_line and o_end_col >= i_end_col)
    return starts_before and ends_after


def test_every_definition_is_well_formed() raises:
    var files = _corpus()
    for f in range(len(files)):
        var name = files[f]
        var text = _read("corpus/" + name + ".mojo")
        var doc = _index(name)
        assert_equal(doc.relative_path, "corpus/" + name + ".mojo")
        assert_equal(doc.language, "mojo")
        assert_equal(doc.position_encoding, 1)
        var infos = Dict[String, Int]()
        for i in range(len(doc.symbols)):
            ref s = doc.symbols[i]
            assert_true(s.symbol not in infos, name + ": two SymbolInformation for " + s.symbol)
            infos[s.symbol] = i
            assert_equal(format_symbol_id(parse_symbol_id(s.symbol)), s.symbol)
        for i in range(len(doc.occurrences)):
            ref o = doc.occurrences[i]
            assert_equal(o.symbol_roles, SCIP_ROLE_DEFINITION, name + ": " + o.symbol)
            assert_equal(len(o.range), 3, name + ": a name spans lines: " + o.symbol)
            assert_true(o.symbol in infos, name + ": no SymbolInformation for " + o.symbol)
            ref s = doc.symbols[infos[o.symbol]]
            var written = _token_at(text, Int(o.range[0]), Int(o.range[1]), Int(o.range[2]))
            assert_true(
                written == s.display_name or written == "`" + s.display_name + "`",
                name + ": the range of " + o.symbol + " holds `" + written + "`",
            )
            assert_true(len(o.enclosing_range) >= 3, name + ": no enclosing range for " + o.symbol)
            assert_true(_contains(o.enclosing_range, o.range), name + ": the enclosing range of " + o.symbol + " does not hold its name")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
