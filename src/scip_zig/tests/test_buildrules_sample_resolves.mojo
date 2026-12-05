# =============================================================================
# test_buildrules_sample_resolves.mojo -- the buildrules sample (BUCK,
#   `_BUILDRULES_SAMPLE`: Zig of buildrules' `cli/src`) indexes as one set,
#   and what resolves is right.
# =============================================================================
#
#   indexes     every file of `buildrules/files.txt` indexes, with no refusal,
#               as `cli/<path>`.
#   sound       every resolved reference's symbol is the symbol of a
#               definition of the set, and every reference's range holds
#               its name in the file's text.
#   cross-file  uses that reach another file through an `@import` and a
#               const alias resolve there: `main.zig`'s `ctx.say(...)` (a
#               parameter `ctx: *Ctx`, `Ctx` an alias of `ctxm.Ctx`,
#               `ctxm` the import of `ctx.zig`) is Ctx's method, and
#               `ctxm.exit_ok` and `init.usage_text` are the constants of
#               the imported files.
#   counted     each file's references are its resolved and unresolved ones,
#               and the set has references that go to another file.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from scip_zig import ZigFileIndex, ZigSource, zig_index_files

comptime _CLI: String = "scip-zig . . . cli/src/"


def _sample() raises -> List[ZigFileIndex]:
    var listing = String()
    with open("buildrules/files.txt", "r") as f:
        listing = f.read()
    var sources = List[ZigSource]()
    for raw in listing.split("\n"):
        var path = String(raw)
        if path.byte_length() == 0:
            continue
        with open("buildrules/" + path, "r") as f:
            sources.append(ZigSource("cli/" + path, f.read()))
    assert_true(len(sources) > 0)
    var indexes = zig_index_files(sources)
    assert_equal(len(indexes), len(sources))
    return indexes^


def _has(x: ZigFileIndex, name: String, symbol: String) -> Bool:
    for i in range(len(x.references)):
        if x.references[i].name == name and x.references[i].symbol == symbol:
            return True
    return False


def _find(indexes: List[ZigFileIndex], path: String) raises -> Int:
    for i in range(len(indexes)):
        if indexes[i].relative_path == path:
            return i
    raise Error("no file " + path)


def test_resolved_references_name_definitions_of_the_set() raises:
    var indexes = _sample()
    var defined = Dict[String, Int]()
    for i in range(len(indexes)):
        for k in range(len(indexes[i].definitions)):
            defined[indexes[i].definitions[k].symbol] = i
    var elsewhere = 0
    for i in range(len(indexes)):
        ref x = indexes[i]
        assert_equal(x.resolved_count() + x.unresolved_count(), len(x.references))
        for k in range(len(x.references)):
            ref r = x.references[k]
            if r.unresolved == 0:
                assert_true(r.symbol in defined, x.relative_path + ": " + r.symbol)
                if defined[r.symbol] != i:
                    elsewhere += 1
            else:
                assert_equal(r.symbol, "")
    assert_true(elsewhere > 0)


def test_every_reference_range_holds_its_name() raises:
    var indexes = _sample()
    for i in range(len(indexes)):
        ref x = indexes[i]
        var text = String()
        with open("buildrules/" + String(x.relative_path[byte=4:]), "r") as f:
            text = f.read()
        var lines = text.split("\n")
        for k in range(len(x.references)):
            ref r = x.references[k]
            assert_equal(len(r.range), 3)
            var line = String(lines[Int(r.range[0])])
            var got = String(line[byte = Int(r.range[1]) : Int(r.range[2])])
            if got.startswith('@"'):
                var inner = String(got[byte = 2 : got.byte_length() - 1])
                got = inner^
            assert_equal(got, r.name, x.relative_path)


def test_imports_and_aliases_resolve_across_files() raises:
    var indexes = _sample()
    ref main = indexes[_find(indexes, "cli/src/main.zig")]
    assert_true(_has(main, "say", _CLI + "`ctx.zig`/Ctx#say()."))
    assert_true(_has(main, "exit_ok", _CLI + "`ctx.zig`/exit_ok."))
    assert_true(_has(main, "usage_text", _CLI + "`init.zig`/usage_text."))
    assert_true(_has(main, "Ctx", _CLI + "`main.zig`/Ctx."))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
