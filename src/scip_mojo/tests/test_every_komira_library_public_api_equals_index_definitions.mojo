# =============================================================================
# test_every_komira_library_public_api_equals_index_definitions.mojo -- the
#   indexer over every komira library, held to the compiler's reading of it.
# =============================================================================
#
# The BUCK file stages every library of libraries.bzl's LIBRARIES at
# libraries/: `<i>/src` (its sources), `<i>/doc.json` (its `mojo doc` JSON)
# and libraries.tsv (`<i>`, label, import name, deps closure per line).
#
#   every_komira_library_public_api_equals_index_definitions  per library,
#       the public API the compiler's JSON lists (each struct, trait,
#       function, method, field and `comptime`, as `<kind> <dotted path>`)
#       is exactly the set of the index's global definitions of those kinds
#       whose every name is public (no leading `_`, but a dunder method),
#       less what a struct or trait inherits: the JSON lists under a type
#       the `comptime`s and methods it takes from a parent trait without
#       writing them, and the index defines those where the trait writes
#       them. Nothing else listed is missing, nothing defined is extra.
#   every_komira_library_references_are_counted  every file of every
#       library indexed in one workspace with its deps closure: each use is
#       resolved, possible or unresolved exactly once (one range, one
#       outcome), each reference's range holds a name, each possible or
#       unresolved use's range holds its name, and the per-library counts
#       are printed with a total and the unresolved ratio.
# =============================================================================

from std.collections import Dict
from std.os import listdir
from std.os.path import isdir
from std.testing import TestSuite, assert_equal, assert_true

from json import JsonValue, parse_json_value
from kg_scip import SCIP_ROLE_DEFINITION, parse_symbol_id
from scip_mojo import (
    SCIP_MOJO_UNRESOLVED_EXTERNAL,
    SCIP_MOJO_UNRESOLVED_MISSING,
    SCIP_MOJO_UNRESOLVED_UNBOUND,
    MojoIndex,
    MojoWorkspace,
    index_mojo_source,
    index_references,
)

comptime _ROOT = "libraries"


@fieldwise_init
struct _Lib(Copyable, Movable):
    var dir: String
    var label: String
    var import_name: String
    var closure: List[String]


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _staged() raises -> List[_Lib]:
    var out = List[_Lib]()
    var text = _read(_ROOT + "/libraries.tsv")
    var rows = text.split("\n")
    for r in range(len(rows)):
        if rows[r].byte_length() == 0:
            continue
        var row = String(rows[r])
        var cols = row.split("\t")
        assert_equal(len(cols), 4, "libraries.tsv row " + String(r + 1))
        var closure = List[String]()
        if cols[3].byte_length() > 0:
            var deps = cols[3].split(",")
            for d in range(len(deps)):
                closure.append(String(deps[d]))
        out.append(_Lib(_ROOT + "/" + String(cols[0]), String(cols[1]), String(cols[2]), closure^))
    assert_true(len(out) >= 300, "fewer than 300 libraries are staged: " + String(len(out)))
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
    """The dotted module name of `rel` in the package `lib`."""
    var stem = String(rel[byte = 0 : rel.byte_length() - 5])
    var parts = stem.split("/")
    var out = lib
    for i in range(len(parts)):
        if i == len(parts) - 1 and parts[i] == "__init__":
            break
        out += "." + String(parts[i])
    return out^


# -- the compiler's public API ---------------------------------------------------


struct _Api(Movable):
    """The JSON of every library: per library its entries; for every type
    its parent traits; for every trait its members."""

    var entries: List[Dict[String, Bool]]
    var parents: Dict[String, List[String]]
    var trait_members: Dict[String, Bool]

    def __init__(out self):
        self.entries = List[Dict[String, Bool]]()
        self.parents = Dict[String, List[String]]()
        self.trait_members = Dict[String, Bool]()

    def inherited(self, entry: String) raises -> Bool:
        """Whether `entry` (`<kind> <type path>.<name>`) is a member its type
        takes from a parent trait (or a parent's parent) that declares it."""
        var space = entry.find(" ").or_else(-1)
        var kind = String(entry[byte = 0:space])
        var path = String(entry[byte = space + 1 :])
        var dot = path.rfind(".").or_else(-1)
        var owner = String(path[byte = 0:dot])
        var name = String(path[byte = dot + 1 :])
        # The JSON names some parents with no path; their members come
        # through a parent that names them with one, so parents are followed.
        var queue: List[String] = [owner]
        var seen = Dict[String, Bool]()
        var k = 0
        while k < len(queue):
            var at = queue[k]
            k += 1
            if at not in self.parents:
                continue
            ref parents = self.parents[at]
            for p in range(len(parents)):
                if parents[p] + "\x00" + kind + " " + name in self.trait_members:
                    return True
                if parents[p] not in seen:
                    seen[parents[p]] = True
                    queue.append(parents[p])
        return False


def _member(v: JsonValue, key: String) -> Int:
    for i in range(len(v.obj_keys)):
        if v.obj_keys[i] == key:
            return i
    return -1


def _name(v: JsonValue) raises -> String:
    var i = _member(v, "name")
    assert_true(i >= 0, "a declaration with no name")
    return v.children[i].text


def _trait_path(path: String) -> String:
    """A `parentTraits` path (`/pkg/module/Trait`) as a dotted path, with no
    `__init__` part."""
    var parts = path.split("/")
    var out = String()
    for i in range(len(parts)):
        if parts[i].byte_length() == 0 or parts[i] == "__init__":
            continue
        if out.byte_length() > 0:
            out += "."
        out += String(parts[i])
    return out^


def _each(v: JsonValue, key: String, kind: String, prefix: String, mut api: Dict[String, Bool], mut names: List[String]) raises:
    """`<kind> <prefix>.<name>` for each item of the array `key` of `v`; each
    `<kind> <name>` is added to `names`."""
    var i = _member(v, key)
    if i < 0:
        return
    for k in range(len(v.children[i].children)):
        var name = _name(v.children[i].children[k])
        api[kind + " " + prefix + "." + name] = True
        names.append(kind + " " + name)


def _api_package(pkg: JsonValue, prefix: String, mut api: Dict[String, Bool], mut all: _Api) raises:
    var mi = _member(pkg, "modules")
    if mi >= 0:
        for m in range(len(pkg.children[mi].children)):
            ref mod = pkg.children[mi].children[m]
            var name = _name(mod)
            var mp = prefix if name == "__init__" else prefix + "." + name
            var ignored = List[String]()
            _each(mod, "functions", "function", mp, api, ignored)
            _each(mod, "aliases", "comptime", mp, api, ignored)
            for which in range(2):
                var key = String("structs") if which == 0 else String("traits")
                var kind = String("struct") if which == 0 else String("trait")
                var ti = _member(mod, key)
                if ti < 0:
                    continue
                for t in range(len(mod.children[ti].children)):
                    ref ty = mod.children[ti].children[t]
                    var tp = mp + "." + _name(ty)
                    api[kind + " " + tp] = True
                    var members = List[String]()
                    _each(ty, "functions", "method", tp, api, members)
                    _each(ty, "fields", "field", tp, api, members)
                    _each(ty, "aliases", "comptime", tp, api, members)
                    if which == 1:
                        for k in range(len(members)):
                            all.trait_members[tp + "\x00" + members[k]] = True
                    var pi = _member(ty, "parentTraits")
                    var parents = List[String]()
                    if pi >= 0:
                        for p in range(len(ty.children[pi].children)):
                            var at = _member(ty.children[pi].children[p], "path")
                            if at >= 0:
                                parents.append(_trait_path(ty.children[pi].children[p].children[at].text))
                    all.parents[tp] = parents^
    var pi = _member(pkg, "packages")
    if pi >= 0:
        for p in range(len(pkg.children[pi].children)):
            ref sub = pkg.children[pi].children[p]
            _api_package(sub, prefix + "." + _name(sub), api, all)


def _read_api(libs: List[_Lib]) raises -> _Api:
    var all = _Api()
    for l in range(len(libs)):
        var root = parse_json_value(_read(libs[l].dir + "/doc.json"))
        var di = _member(root, "decl")
        assert_true(di >= 0, libs[l].label + ": the JSON has no `decl`")
        var api = Dict[String, Bool]()
        _api_package(root.children[di], libs[l].import_name, api, all)
        all.entries.append(api^)
    return all^


# -- the index's definitions ---------------------------------------------------------


def _category(kind: Int32) -> String:
    """The JSON's word for a SymbolInformation kind; "" for one it does not
    list (a module-level `var`, a local)."""
    if kind == 49:
        return "struct"
    if kind == 53:
        return "trait"
    if kind == 17:
        return "function"
    if kind == 26 or kind == 9 or kind == 70 or kind == 80:
        return "method"
    if kind == 15:
        return "field"
    if kind == 8:
        return "comptime"
    return ""


def _public(name: String, is_method: Bool) -> Bool:
    if not name.startswith("_"):
        return True
    return is_method and name.startswith("__") and name.endswith("__") and name.byte_length() > 4


def _definitions(lib: _Lib, files: List[String]) raises -> Dict[String, Bool]:
    var defined = Dict[String, Bool]()
    for f in range(len(files)):
        var text = _read(lib.dir + "/src/" + files[f])
        var doc = index_mojo_source(files[f], _module(lib.import_name, files[f]), text).document.copy()
        for s in range(len(doc.symbols)):
            ref info = doc.symbols[s]
            var category = _category(info.kind)
            if info.symbol.startswith("local ") or category.byte_length() == 0:
                continue
            var path = parse_symbol_id(info.symbol).descriptors.copy()
            var dotted = String()
            var public = True
            for d in range(len(path)):
                if d > 0:
                    dotted += "."
                dotted += path[d].name
                if not _public(path[d].name, d == len(path) - 1 and category == "method"):
                    public = False
            if public:
                defined[category + " " + dotted] = True
    return defined^


def test_every_komira_library_public_api_equals_index_definitions() raises:
    var libs = _staged()
    var all = _read_api(libs)
    var failures = List[String]()
    var compared = 0
    var inherited = 0
    for l in range(len(libs)):
        var files = List[String]()
        _sources(libs[l].dir + "/src", "", files)
        var defined = _definitions(libs[l], files)
        for e in all.entries[l].items():
            if e.key in defined:
                compared += 1
            elif all.inherited(e.key):
                inherited += 1
            else:
                failures.append(libs[l].label + ": the compiler lists " + e.key + ", the index does not define it")
        for e in defined.items():
            if e.key not in all.entries[l]:
                failures.append(libs[l].label + ": the index defines " + e.key + ", the compiler does not list it")
    var report = String()
    for i in range(len(failures)):
        report += failures[i] + "\n"
    print(
        "public API: "
        + String(compared)
        + " declarations of "
        + String(len(libs))
        + " libraries equal, "
        + String(inherited)
        + " inherited from a trait"
    )
    assert_equal(len(failures), 0, String(len(failures)) + " differences:\n" + report)
    assert_true(compared >= 10000, "fewer than 10000 declarations were compared: " + String(compared))


# -- references ----------------------------------------------------------------------


def _range_key(r: List[Int32]) -> String:
    var out = String()
    for k in range(len(r)):
        out += String(r[k]) + ","
    return out^


def _text_at(lines: List[String], r: List[Int32]) -> String:
    var line = lines[Int(r[0])]
    return String(line[byte = Int(r[1]) : Int(r[2])])


def _is_name(s: String) -> Bool:
    """Whether `s` is one name as a token holds it (a backtick name too)."""
    var b = s.as_bytes()
    if len(b) == 0:
        return False
    if b[0] == UInt8(ord("`")):
        return len(b) >= 2 and b[len(b) - 1] == UInt8(ord("`"))
    for i in range(len(b)):
        if b[i] == UInt8(ord(" ")) or b[i] == UInt8(ord(".")) or b[i] == UInt8(ord("(")):
            return False
    return True


def test_every_komira_library_references_are_counted() raises:
    var libs = _staged()
    var ws = MojoWorkspace()
    var files = List[List[String]]()
    for l in range(len(libs)):
        ws.add_library(libs[l].label, libs[l].import_name, libs[l].closure)
        var mine = List[String]()
        _sources(libs[l].dir + "/src", "", mine)
        for f in range(len(mine)):
            ws.add_source(libs[l].label, mine[f], _read(libs[l].dir + "/src/" + mine[f]), mine[f])
        files.append(mine^)
    var total = List[Int]()
    for _ in range(6):
        total.append(0)
    for l in range(len(libs)):
        var counts = List[Int]()
        for _ in range(6):
            counts.append(0)
        for f in range(len(files[l])):
            var where = libs[l].label + " " + files[l][f]
            var text = _read(libs[l].dir + "/src/" + files[l][f])
            var lines = List[String]()
            var split = text.split("\n")
            for k in range(len(split)):
                lines.append(String(split[k]))
            var ix = index_references(ws, libs[l].label, files[l][f])
            # Each use is one range with one outcome.
            var seen = Dict[String, String]()
            var references = 0
            for o in range(len(ix.document.occurrences)):
                ref occ = ix.document.occurrences[o]
                if occ.symbol_roles & SCIP_ROLE_DEFINITION != 0:
                    continue
                assert_equal(len(occ.range), 3, where)
                # The name written may be an import's alias of the symbol's.
                var written = _text_at(lines, occ.range)
                assert_true(_is_name(written), where + ":" + String(occ.range[0] + 1) + ": `" + written + "` references " + occ.symbol)
                var key = _range_key(occ.range)
                if key not in seen:
                    seen[key] = "resolved"
                    references += 1
            assert_equal(references, ix.resolved, where + ": references")
            var uses = ix.possible.copy()
            uses.extend(ix.unresolved.copy())
            for u in range(len(uses)):
                var key = _range_key(uses[u].range)
                assert_true(key not in seen, where + ": the use at " + key + " is counted twice")
                seen[key] = "use"
                var written = _text_at(lines, uses[u].range)
                assert_true(
                    written == uses[u].name or written == "`" + uses[u].name + "`",
                    where + ":" + String(uses[u].range[0] + 1) + ": `" + written + "` is not " + uses[u].name,
                )
            counts[0] += ix.resolved
            counts[1] += len(ix.possible)
            for u in range(len(ix.unresolved)):
                ref reason = ix.unresolved[u].reason
                if reason == SCIP_MOJO_UNRESOLVED_UNBOUND:
                    counts[3] += 1
                elif reason == SCIP_MOJO_UNRESOLVED_EXTERNAL:
                    counts[4] += 1
                else:
                    assert_equal(reason, SCIP_MOJO_UNRESOLVED_MISSING, where)
                    counts[5] += 1
            counts[2] += len(ix.unresolved)
        print(
            "references\t"
            + libs[l].label
            + "\tresolved "
            + String(counts[0])
            + "\tpossible "
            + String(counts[1])
            + "\tunresolved "
            + String(counts[2])
            + " (unbound "
            + String(counts[3])
            + ", external "
            + String(counts[4])
            + ", missing "
            + String(counts[5])
            + ")"
        )
        for k in range(6):
            total[k] += counts[k]
    var all_uses = total[0] + total[1] + total[2]
    print(
        "references\tall "
        + String(len(libs))
        + " libraries\tuses "
        + String(all_uses)
        + "\tresolved "
        + String(total[0])
        + "\tpossible "
        + String(total[1])
        + "\tunresolved "
        + String(total[2])
        + " (unbound "
        + String(total[3])
        + ", external "
        + String(total[4])
        + ", missing "
        + String(total[5])
        + ")\tunresolved ratio "
        + String(Float64(total[2]) / Float64(all_uses))
    )
    assert_true(total[0] > total[2], "fewer uses resolved than unresolved")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
