"""The table cases of selector agreement (agreement.bzl), run by agreement.bxl before the real check: a check
that holds nothing would pass every commit, so these hold that each set is what its definition says and that a
unit the selector misses is reported.

The table: library `//a` (a.mojo, tested by a_test.mojo), `//b` over `//a` (b.mojo, tested by b_test.mojo),
`//c` (c.mojo, no dependency on the others), and the `mojo_test` `//t` (t.mojo) over `//b`.
"""

load(":agreement.bzl", "agreement_problems", "conservative_units", "emptiness_problems", "index_graph", "parse_changes", "precise_units", "selected_units")

_LIBS = {
    "//a": struct(srcs = ["a.mojo"], deps = []),
    "//b": struct(srcs = ["b.mojo"], deps = ["//a"]),
    "//c": struct(srcs = ["c.mojo"], deps = []),
}

_UNITS = {
    "//a[tests]": struct(target = "//a", srcs = ["a_test.mojo"], deps = ["//a"]),
    "//b[tests]": struct(target = "//b", srcs = ["b_test.mojo"], deps = ["//b"]),
    "//c[tests]": struct(target = "//c", srcs = ["c_test.mojo"], deps = ["//c"]),
    "//t": struct(target = "//t", srcs = ["t.mojo"], deps = ["//b"]),
}

# (name, files, precise, conservative)
_SETS = [
    ("a body edit reaches every dependent's tests and keys none", [("body", "a.mojo")], [], ["//a[tests]", "//b[tests]", "//t"]),
    ("a public edit keys the direct dependents only", [("public", "a.mojo")], ["//a[tests]"], ["//a[tests]", "//b[tests]", "//t"]),
    ("a public edit of b keys b's tests and the mojo_test over it", [("public", "b.mojo")], ["//b[tests]", "//t"], ["//b[tests]", "//t"]),
    ("a test file keys its own unit", [("body", "a_test.mojo")], ["//a[tests]"], ["//a[tests]"]),
    ("a file no unit reads reaches none", [("other", "docs/x.md"), ("body", "elsewhere.mojo")], [], []),
    ("a commit's files reach the union of what each reaches", [("public", "c.mojo"), ("body", "t.mojo")], ["//c[tests]", "//t"], ["//c[tests]", "//t"]),
]

def _keys(d):
    return sorted(d.keys())

def _set_cases():
    graph = index_graph(_LIBS, _UNITS)
    out = []
    for name, files, precise, conservative in _SETS:
        got_p = _keys(precise_units(graph, files))
        got_c = _keys(conservative_units(graph, files))
        if got_p != sorted(precise):
            out.append("agreement case {}: precise {} != {}".format(name, got_p, sorted(precise)))
        if got_c != sorted(conservative):
            out.append("agreement case {}: conservative {} != {}".format(name, got_c, sorted(conservative)))
    return out

def _selected_cases():
    out = []
    for verdict, labels, want in [
        ("WIDENED", [], _keys(_UNITS)),
        ("AFFECTED", ["//b", "//t", "//x"], ["//b[tests]", "//t"]),
        ("VACUOUS", ["//a"], []),
        ("EMPTY", [], []),
    ]:
        got = _keys(selected_units(_UNITS, verdict, labels))
        if got != want:
            out.append("agreement case selected {}: {} != {}".format(verdict, got, want))
    return out

def _problem_cases():
    out = []
    agree = agreement_problems("c0", {"//a[tests]": True}, {"//a[tests]": True, "//t": True}, {"//a[tests]": True, "//t": True}, "AFFECTED")
    if agree != []:
        out.append("agreement case problems: agreeing sets gave {}".format(agree))

    # The selector misses a conservative unit, and a precise unit is not conservative: both are named.
    missed = agreement_problems("c1", {"//a[tests]": True, "//c[tests]": True}, {"//a[tests]": True, "//t": True}, {"//a[tests]": True}, "AFFECTED")
    want = [
        "c1: //c[tests] is precise (its key changes) but not conservative",
        "c1: //t is conservative but the selector (AFFECTED) does not select it",
    ]
    if missed != want:
        out.append("agreement case problems: {} != {}".format(missed, want))

    # End to end over the table: a body edit of a, with a selector that names only //a.
    graph = index_graph(_LIBS, _UNITS)
    files = [("body", "a.mojo")]
    e2e = agreement_problems("c2", precise_units(graph, files), conservative_units(graph, files), selected_units(_UNITS, "AFFECTED", ["//a"]), "AFFECTED")
    want = [
        "c2: //b[tests] is conservative but the selector (AFFECTED) does not select it",
        "c2: //t is conservative but the selector (AFFECTED) does not select it",
    ]
    if e2e != want:
        out.append("agreement case end to end: {} != {}".format(e2e, want))
    return out

def _parse_cases():
    out = []
    for lines, want in [
        (
            ["commit c1", "file public src/a.mojo", "file other docs/x y.md", "commit c2"],
            ([("c1", [("public", "src/a.mojo"), ("other", "docs/x y.md")]), ("c2", [])], None),
        ),
        ([], ([], None)),
        (["file body a.mojo"], (None, "agreement: line 1 is a file before any commit: file body a.mojo")),
        (["commit c1", "file new a.mojo"], (None, "agreement: line 2 has the kind new, not one of body, other, public: file new a.mojo")),
        (["commit c1", "file body"], (None, "agreement: line 2 is neither `commit <id>` nor `file <kind> <path>`: file body")),
        (["commit"], (None, "agreement: line 1 is neither `commit <id>` nor `file <kind> <path>`: commit")),
        (["commit c1", ""], (None, "agreement: line 2 is neither `commit <id>` nor `file <kind> <path>`: ")),
    ]:
        got = parse_changes(lines)
        if got != want:
            out.append("agreement case parse {}: {} != {}".format(lines, got, want))
    return out

def _emptiness_cases():
    out = []
    no_src = {"//n": struct(srcs = [], deps = [])}
    no_unit_src = {"//n[tests]": struct(target = "//n", srcs = [], deps = ["//n"])}
    for name, libs, units, total, want in [
        ("the table graph is not empty", _LIBS, _UNITS, 1, []),
        ("an empty graph", {}, {}, 0, [
            "agreement: no library of the universe has a .mojo source in the repository",
            "agreement: no test unit is in the aggregate",
            "agreement: no commit reaches any test unit",
        ]),
        ("sources read as none", no_src, no_unit_src, 0, [
            "agreement: no library of the universe has a .mojo source in the repository",
            "agreement: no test unit has a .mojo source in the repository",
            "agreement: no commit reaches any test unit",
        ]),
        ("commits that reach nothing", _LIBS, _UNITS, 0, ["agreement: no commit reaches any test unit"]),
    ]:
        got = emptiness_problems(libs, units, total)
        if got != want:
            out.append("agreement case emptiness {}: {} != {}".format(name, got, want))
    return out

def agreement_cases():
    """The failures of the table cases, or []."""
    return _parse_cases() + _set_cases() + _selected_cases() + _problem_cases() + _emptiness_cases()
