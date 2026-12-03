# =============================================================================
# test_symbol_id.mojo -- the symbol id profile: SCIP's symbol string with the
#   version always `.`, one spelling per symbol.
# =============================================================================
#
#   goldens     each golden id is what format_symbol_id writes for its symbol,
#               and parse_symbol_id gives that symbol back: namespaces, types,
#               terms, methods with and without a disambiguator, type
#               parameters, parameters, meta, macros, a local symbol, an empty
#               and a present manager and package, a space in a part, a name
#               that needs backticks, a backtick in a name and a name that is
#               not ASCII.
#   version     no id holds a version: every id's version part is `.`, and an
#               id with any other version is refused, saying why.
#   format      the formatter refuses a symbol that has no id, naming what is
#               wrong.
#   parse       the parser refuses text that is not an id, and any spelling
#               of a symbol but the one the formatter writes.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from kg_scip import (
    SCIP_SUFFIX_MACRO,
    SCIP_SUFFIX_META,
    SCIP_SUFFIX_METHOD,
    SCIP_SUFFIX_NAMESPACE,
    SCIP_SUFFIX_PARAMETER,
    SCIP_SUFFIX_TERM,
    SCIP_SUFFIX_TYPE,
    SCIP_SUFFIX_TYPE_PARAMETER,
    SCIP_SYMBOL_ID,
    ScipDescriptor,
    ScipSymbol,
    format_symbol_id,
    parse_symbol_id,
)


def _d(name: String, suffix: Int) -> ScipDescriptor:
    return ScipDescriptor(name, suffix)


def _sym(scheme: String, manager: String, package: String, var ds: List[ScipDescriptor]) -> ScipSymbol:
    return ScipSymbol(scheme, manager, package, ds^)


def _goldens() -> List[Tuple[String, ScipSymbol]]:
    var g = List[Tuple[String, ScipSymbol]]()
    g.append(
        (
            String("scip-mojo . . . app/Point#"),
            _sym("scip-mojo", "", "", [_d("app", SCIP_SUFFIX_NAMESPACE), _d("Point", SCIP_SUFFIX_TYPE)]),
        )
    )
    g.append(
        (
            String("scip-python python numpy . numpy/linalg/norm()."),
            _sym(
                "scip-python",
                "python",
                "numpy",
                [
                    _d("numpy", SCIP_SUFFIX_NAMESPACE),
                    _d("linalg", SCIP_SUFFIX_NAMESPACE),
                    _d("norm", SCIP_SUFFIX_METHOD),
                ],
            ),
        )
    )
    g.append(
        (
            String("scip-typescript npm @types/node . `fs.d.ts`/readFile(+1)."),
            _sym(
                "scip-typescript",
                "npm",
                "@types/node",
                [
                    _d("fs.d.ts", SCIP_SUFFIX_NAMESPACE),
                    ScipDescriptor("readFile", SCIP_SUFFIX_METHOD, "+1"),
                ],
            ),
        )
    )
    g.append(
        (
            String("scip-java maven org.example . Box#[T]get().(index)"),
            _sym(
                "scip-java",
                "maven",
                "org.example",
                [
                    _d("Box", SCIP_SUFFIX_TYPE),
                    _d("T", SCIP_SUFFIX_TYPE_PARAMETER),
                    _d("get", SCIP_SUFFIX_METHOD),
                    _d("index", SCIP_SUFFIX_PARAMETER),
                ],
            ),
        )
    )
    g.append(
        (
            String("rust-analyzer cargo . . lib/vec!Vec#len.meta:"),
            _sym(
                "rust-analyzer",
                "cargo",
                "",
                [
                    _d("lib", SCIP_SUFFIX_NAMESPACE),
                    _d("vec", SCIP_SUFFIX_MACRO),
                    _d("Vec", SCIP_SUFFIX_TYPE),
                    _d("len", SCIP_SUFFIX_TERM),
                    _d("meta", SCIP_SUFFIX_META),
                ],
            ),
        )
    )
    g.append(
        (
            String("my  scheme . my  pkg . `x``y`.`é`#"),
            _sym("my scheme", "", "my pkg", [_d("x`y", SCIP_SUFFIX_TERM), _d("é", SCIP_SUFFIX_TYPE)]),
        )
    )
    g.append(
        (
            String("s . . . a_b-c$d+e.`a/b`.`a:b`.`a@b`.`a[b`.`a{b`.0#"),
            _sym(
                "s",
                "",
                "",
                [
                    _d("a_b-c$d+e", SCIP_SUFFIX_TERM),
                    _d("a/b", SCIP_SUFFIX_TERM),
                    _d("a:b", SCIP_SUFFIX_TERM),
                    _d("a@b", SCIP_SUFFIX_TERM),
                    _d("a[b", SCIP_SUFFIX_TERM),
                    _d("a{b", SCIP_SUFFIX_TERM),
                    _d("0", SCIP_SUFFIX_TYPE),
                ],
            ),
        )
    )
    g.append((String("local 42"), ScipSymbol.local("42")))
    g.append((String("local a_b-1$+"), ScipSymbol.local("a_b-1$+")))
    return g^


def _same(a: ScipSymbol, b: ScipSymbol) raises:
    assert_equal(a.scheme, b.scheme)
    assert_equal(a.manager, b.manager)
    assert_equal(a.package_name, b.package_name)
    assert_equal(a.local_id, b.local_id)
    assert_equal(len(a.descriptors), len(b.descriptors))
    for i in range(len(a.descriptors)):
        assert_equal(a.descriptors[i].name, b.descriptors[i].name)
        assert_equal(a.descriptors[i].suffix, b.descriptors[i].suffix)
        assert_equal(a.descriptors[i].disambiguator, b.descriptors[i].disambiguator)


def test_the_goldens_format_and_parse() raises:
    var g = _goldens()
    for i in range(len(g)):
        ref text = g[i][0]
        ref sym = g[i][1]
        assert_equal(format_symbol_id(sym), text)
        _same(parse_symbol_id(text), sym)


def test_a_local_symbol_is_local_and_a_global_one_is_not() raises:
    assert_true(parse_symbol_id("local 42").is_local())
    assert_false(parse_symbol_id("scip-mojo . . . app/Point#").is_local())


def _version_part(text: String) -> String:
    """The fourth space-separated part of a global id (no doubled spaces in
    the goldens' first three parts but the one handled here)."""
    var parts = text.replace("  ", "\x01").split(" ")
    return String(parts[3])


def _parse_error(text: String) -> String:
    try:
        _ = parse_symbol_id(text)
    except e:
        return String(e)
    return "accepted"


def _format_error(sym: ScipSymbol) -> String:
    try:
        _ = format_symbol_id(sym)
    except e:
        return String(e)
    return "accepted"


def test_symbol_id_never_holds_a_version() raises:
    var g = _goldens()
    for i in range(len(g)):
        var text = format_symbol_id(g[i][1])
        if not g[i][1].is_local():
            assert_equal(_version_part(text), ".")
    assert_equal(
        _parse_error("scip-go gomod example.com/m v1.2.3 m/F#"),
        "ScipError.SYMBOL_ID: version `v1.2.3` is not `.`: a symbol id never holds a version",
    )
    assert_equal(
        _parse_error("rust-analyzer cargo std 1.80.0 io/Read#read()."),
        "ScipError.SYMBOL_ID: version `1.80.0` is not `.`: a symbol id never holds a version",
    )
    # The id a versioned symbol keeps is the one with `.` in its place.
    var kept = parse_symbol_id("scip-go gomod example.com/m . m/F#")
    assert_equal(kept.package_name, "example.com/m")


def test_the_formatter_refuses_a_symbol_with_no_id() raises:
    var local_with_scheme = ScipSymbol.local("1")
    local_with_scheme.scheme = "s"
    assert_equal(
        _format_error(local_with_scheme),
        "ScipError.SYMBOL_ID: a local symbol has no scheme, package or descriptors",
    )
    assert_equal(
        _format_error(ScipSymbol.local("a b")),
        "ScipError.SYMBOL_ID: local id `a b` is not a simple identifier",
    )
    assert_equal(
        _format_error(_sym("", "", "", [_d("x", SCIP_SUFFIX_TERM)])),
        "ScipError.SYMBOL_ID: a global symbol has an empty scheme",
    )
    assert_equal(
        _format_error(_sym("localx", "", "", [_d("x", SCIP_SUFFIX_TERM)])),
        "ScipError.SYMBOL_ID: scheme `localx` begins with `local`",
    )
    assert_equal(
        _format_error(_sym("s", "", "", List[ScipDescriptor]())),
        "ScipError.SYMBOL_ID: a global symbol has no descriptors",
    )
    assert_equal(
        _format_error(_sym("s", ".", "", [_d("x", SCIP_SUFFIX_TERM)])),
        "ScipError.SYMBOL_ID: manager `.` is the placeholder for an empty manager",
    )
    assert_equal(
        _format_error(_sym("s", "", ".", [_d("x", SCIP_SUFFIX_TERM)])),
        "ScipError.SYMBOL_ID: package name `.` is the placeholder for an empty package name",
    )
    assert_equal(
        _format_error(_sym(" s", "", "", [_d("x", SCIP_SUFFIX_TERM)])),
        "ScipError.SYMBOL_ID: scheme ` s` begins or ends with a space",
    )
    assert_equal(
        _format_error(_sym("s", "m ", "", [_d("x", SCIP_SUFFIX_TERM)])),
        "ScipError.SYMBOL_ID: manager `m ` begins or ends with a space",
    )
    assert_equal(
        _format_error(_sym("s", "", "", [_d("", SCIP_SUFFIX_TERM)])),
        "ScipError.SYMBOL_ID: a descriptor has an empty name",
    )
    assert_equal(
        _format_error(_sym("s", "", "", [ScipDescriptor("T", SCIP_SUFFIX_TYPE, "1")])),
        "ScipError.SYMBOL_ID: only a method descriptor has a disambiguator",
    )
    assert_equal(
        _format_error(_sym("s", "", "", [ScipDescriptor("f", SCIP_SUFFIX_METHOD, "a b")])),
        "ScipError.SYMBOL_ID: disambiguator `a b` is not a simple identifier",
    )
    assert_equal(
        _format_error(_sym("s", "", "", [_d("x", 8)])),
        "ScipError.SYMBOL_ID: descriptor suffix 8 is not one a symbol id takes",
    )


def test_the_parser_refuses_text_that_is_not_an_id() raises:
    assert_equal(_parse_error("scip"), "ScipError.SYMBOL_ID: the id ends inside its scheme")
    assert_equal(_parse_error("s m"), "ScipError.SYMBOL_ID: the id ends inside its manager")
    assert_equal(_parse_error("s m p"), "ScipError.SYMBOL_ID: the id ends inside its package name")
    assert_equal(_parse_error("s m p ."), "ScipError.SYMBOL_ID: the id ends inside its version")
    assert_equal(_parse_error(" s . . . x."), "ScipError.SYMBOL_ID: the scheme is empty")
    assert_equal(_parse_error("s . . . "), "ScipError.SYMBOL_ID: a global symbol has no descriptors")
    assert_equal(_parse_error("s . . . `x."), "ScipError.SYMBOL_ID: a backtick-quoted name is not closed")
    assert_equal(_parse_error("s . . . x"), "ScipError.SYMBOL_ID: descriptor `x` has no suffix")
    assert_equal(_parse_error("s . . . x?"), "ScipError.SYMBOL_ID: byte 9 is not a descriptor suffix")
    assert_equal(_parse_error("s . . . [x"), "ScipError.SYMBOL_ID: expected `]` at byte 10")
    assert_equal(_parse_error("s . . . (x"), "ScipError.SYMBOL_ID: expected `)` at byte 10")
    assert_equal(_parse_error("s . . . x("), "ScipError.SYMBOL_ID: expected `)` at byte 10")
    assert_equal(_parse_error("s . . . x()"), "ScipError.SYMBOL_ID: expected `.` at byte 11")
    assert_equal(_parse_error("s . . . #"), "ScipError.SYMBOL_ID: a descriptor has no name at byte 8")
    assert_equal(
        _parse_error("localfoo . . . x."),
        "ScipError.SYMBOL_ID: scheme `localfoo` begins with `local`",
    )
    assert_equal(_parse_error("local a b"), "ScipError.SYMBOL_ID: local id `a b` is not a simple identifier")
    assert_equal(_parse_error("local "), "ScipError.SYMBOL_ID: a local symbol has an empty id")
    assert_equal(_parse_error(""), "ScipError.SYMBOL_ID: the id ends inside its scheme")
    assert_equal(_parse_error("s . . . [x)"), "ScipError.SYMBOL_ID: expected `]` at byte 10")
    assert_equal(_parse_error("s . . . (x]"), "ScipError.SYMBOL_ID: expected `)` at byte 10")
    assert_equal(_parse_error("s . . . x(a b)."), "ScipError.SYMBOL_ID: expected `)` at byte 11")


def test_the_parser_takes_only_the_one_spelling() raises:
    assert_equal(
        _parse_error("s . . . `x`."),
        "ScipError.SYMBOL_ID: `s . . . `x`.` is not the canonical spelling `s . . . x.`",
    )
    # Three spaces read as a doubled space and a separator, which leaves the
    # scheme ending in a space: not an id the formatter writes.
    assert_equal(
        _parse_error("s   m . . x."),
        "ScipError.SYMBOL_ID: scheme `s ` begins or ends with a space",
    )


def test_every_refusal_begins_with_the_token() raises:
    assert_true(_parse_error("scip").startswith(SCIP_SYMBOL_ID + ": "))
    assert_true(_format_error(ScipSymbol.local("a b")).startswith(SCIP_SYMBOL_ID + ": "))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
