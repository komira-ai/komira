# =============================================================================
# test_library_sample.mojo -- the indexer over real komira libraries, checked
#   against the compiler's own reading of them.
# =============================================================================
#
# The BUCK file stages a sample of komira's libraries: each one's sources (its
# [src] sub-target, at lib/<name>/) and its `mojo doc` JSON (a mojo_doc_json
# target, at doc/<name>.json). Nothing here lists them: the test reads what
# was staged.
#
#   every_documented_declaration_is_defined  kg_code's deriver places each
#       struct, trait, function, method and `comptime` the compiler's JSON
#       lists on the line of its header (the declaration_line scan); the
#       indexer must have a global definition of that name, of that kind, on
#       that line.
#   every_document_is_well_formed  every file of the sample indexes without
#       failing; its document encodes and decodes to the same bytes; each
#       definition's name is the text at its range and lies in its enclosing
#       range; every id parses back to itself.
# =============================================================================

from std.collections import Dict
from std.os import listdir
from std.os.path import isdir
from std.testing import TestSuite, assert_equal, assert_true

from kg_code import (
    CodeGraph,
    CodeGraphBuilder,
    NODE_ALIAS,
    NODE_FUNCTION,
    NODE_METHOD,
    NODE_STRUCT,
    NODE_TRAIT,
)
from kg_scip import ScipDocument, format_symbol_id, parse_symbol_id
from scip_mojo import index_mojo_source


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _libraries() raises -> List[String]:
    var names = listdir(String("lib"))
    var out = List[String]()
    for i in range(len(names)):
        out.append(names[i])
    assert_true(len(out) >= 50, "fewer than 50 libraries are staged")
    return out^


def _sources(dir: String, rel: String, mut out: List[String]) raises:
    """The .mojo files under `dir`, as paths relative to it, recursively."""
    var here = dir if rel.byte_length() == 0 else dir + "/" + rel
    var names = listdir(here)
    for i in range(len(names)):
        var r = names[i] if rel.byte_length() == 0 else rel + "/" + names[i]
        if isdir(dir + "/" + r):
            _sources(dir, r, out)
        elif r.endswith(".mojo"):
            out.append(r)


def _module(lib: String, rel: String) -> String:
    """The dotted module name of `rel` in library `lib`."""
    var stem = String(rel[byte = 0 : rel.byte_length() - 5])
    var parts = stem.split("/")
    var out = lib
    for i in range(len(parts)):
        if i == len(parts) - 1 and parts[i] == "__init__":
            break
        out += "." + String(parts[i])
    return out^


def _label(lib: String) -> String:
    return "komira//src/" + lib + ":" + lib


def _graph(lib: String, files: List[String]) raises -> CodeGraph:
    var srcs = String("")
    for i in range(len(files)):
        if i > 0:
            srcs += ", "
        srcs += '"komira//src/' + lib + "/" + files[i] + '"'
    var b = CodeGraphBuilder()
    b.add_uquery_json(
        '{"'
        + _label(lib)
        + '": {"buck.type": "mojo_library_rule", "deps": [], "import_name": null, "srcs": ['
        + srcs
        + '], "test_srcs": []}}'
    )
    b.add_mojo_doc_json(_label(lib), _read("doc/" + lib + ".json"))
    for i in range(len(files)):
        b.add_source("komira//src/" + lib + "/" + files[i], _read("lib/" + lib + "/" + files[i]))
    return b.build()


def _kind_fits(node_kind: String, kind: Int32) -> Bool:
    if node_kind == NODE_STRUCT:
        return kind == 49
    if node_kind == NODE_TRAIT:
        return kind == 53
    if node_kind == NODE_FUNCTION:
        return kind == 17
    if node_kind == NODE_ALIAS:
        return kind == 8
    # A method: Method, Constructor, TraitMethod or StaticMethod.
    return kind == 26 or kind == 9 or kind == 70 or kind == 80


def test_every_documented_declaration_is_defined() raises:
    var libs = _libraries()
    var checked = 0
    for l in range(len(libs)):
        var lib = libs[l]
        var files = List[String]()
        _sources("lib/" + lib, "", files)
        assert_true(len(files) > 0, lib + ": no source is staged")
        # "<path>\t<line>\t<name>" of every global definition, to its kind.
        var defined = Dict[String, Int32]()
        for f in range(len(files)):
            var doc = index_mojo_source(
                "src/" + lib + "/" + files[f], _module(lib, files[f]), _read("lib/" + lib + "/" + files[f])
            ).document.copy()
            var kinds = Dict[String, Int32]()
            for s in range(len(doc.symbols)):
                kinds[doc.symbols[s].symbol] = doc.symbols[s].kind
            for o in range(len(doc.occurrences)):
                ref occ = doc.occurrences[o]
                if occ.symbol.startswith("local "):
                    continue
                var path = parse_symbol_id(occ.symbol).descriptors.copy()
                var name = path[len(path) - 1].name
                defined[doc.relative_path + "\t" + String(occ.range[0] + 1) + "\t" + name] = kinds[occ.symbol]
        var g = _graph(lib, files)
        for i in range(len(g.nodes)):
            ref n = g.nodes[i]
            var symbol_kind = (
                n.kind == NODE_STRUCT
                or n.kind == NODE_TRAIT
                or n.kind == NODE_FUNCTION
                or n.kind == NODE_METHOD
                or n.kind == NODE_ALIAS
            )
            if not symbol_kind or n.line == 0:
                # No line: a method the JSON lists from a parent trait, with
                # no header in this library.
                continue
            var key = n.path + "\t" + String(n.line) + "\t" + n.label
            assert_true(key in defined, lib + ": no definition of " + n.id + " (" + n.kind + ") at " + n.path + ":" + String(n.line))
            assert_true(_kind_fits(n.kind, defined[key]), lib + ": " + n.id + " has kind " + String(defined[key]))
            checked += 1
    assert_true(checked >= 1000, "fewer than 1000 declarations were checked: " + String(checked))


def _contains(outer: List[Int32], inner: List[Int32]) -> Bool:
    var o_end_line = outer[2] if len(outer) == 4 else outer[0]
    var o_end_col = outer[3] if len(outer) == 4 else outer[2]
    var starts_before = outer[0] < inner[0] or (outer[0] == inner[0] and outer[1] <= inner[1])
    var ends_after = o_end_line > inner[0] or (o_end_line == inner[0] and o_end_col >= inner[2])
    return starts_before and ends_after


def test_every_document_is_well_formed() raises:
    var libs = _libraries()
    var definitions = 0
    for l in range(len(libs)):
        var lib = libs[l]
        var files = List[String]()
        _sources("lib/" + lib, "", files)
        for f in range(len(files)):
            var text = _read("lib/" + lib + "/" + files[f])
            var lines = text.split("\n")
            var doc = index_mojo_source(files[f], _module(lib, files[f]), text).document.copy()
            var bytes = doc.encode()
            assert_equal(ScipDocument.decode(Span(bytes)).encode(), bytes, lib + "/" + files[f])
            var names = Dict[String, String]()
            for s in range(len(doc.symbols)):
                ref sym = doc.symbols[s]
                assert_equal(format_symbol_id(parse_symbol_id(sym.symbol)), sym.symbol)
                names[sym.symbol] = sym.display_name
            for o in range(len(doc.occurrences)):
                ref occ = doc.occurrences[o]
                var where = lib + "/" + files[f] + ":" + String(occ.range[0] + 1)
                assert_equal(len(occ.range), 3, where)
                var line = String(lines[Int(occ.range[0])])
                var written = String(line[byte = Int(occ.range[1]) : Int(occ.range[2])])
                var name = names[occ.symbol]
                assert_true(written == name or written == "`" + name + "`", where + ": `" + written + "` is not " + name)
                assert_true(_contains(occ.enclosing_range, occ.range), where + ": " + occ.symbol + " outside its enclosing range")
                definitions += 1
    assert_true(definitions > 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
