"""The libraries of mopm packages that are their generator's output, held to their unit graphs. gen/BUCK runs the cases at load.

A mopm package whose library sits in a directory named `generated` (`[targets] lib = { path =
"generated/<name>" }`, the nine proto packages) commits none of it: its `mopm.toml` has a
`[generated.<id>]` table whose `out` is that directory, the build writes it (`mojo_package(generated =
...)`), and mopm's graph says so: the library unit names a `generate` unit whose `out` is the library's
root, and lists no source of its own. Each package's graph is mopm's output for its manifest
(`buildrules.mojo.lock.bzl`, `GRAPH`, written by `buildrules mojo sync` and held by the package's
`:table`), so the cases read the graph and nothing re-parses a `mopm.toml`.
"""

load("//release:mopm_native_ids.bzl", "PACKAGE_GRAPHS")

def _in_generated(root):
    return "/generated/" in "/" + root + "/"

def generated_library_problems(graph):
    """What is wrong with the libraries of `graph` (a package's unit graph) that sit in a directory named `generated`, as messages; empty when nothing is."""
    package = graph["package"].partition("@")[0]
    units = {u["id"]: u for u in graph["units"]}
    problems = []
    for u in graph["units"]:
        if u["kind"] != "lib" or u["package"] != package or not _in_generated(u.get("root", "")):
            continue
        outs = [units[g]["out"] for g in u.get("generated", []) if g in units and units[g]["kind"] == "generate"]
        if u["root"] not in outs:
            problems.append("{}: the library {} is in a generated directory, and no [generated.<id>] of its mopm.toml has it as `out` (it compiles {}): add the table, with `out` its `[targets] lib`, and run `buildrules mojo sync`".format(package, u["root"], outs or "no generated source"))
        if u.get("srcs"):
            problems.append("{}: the library {} is its generator's output, and the checkout commits {} files of it ({} first): delete them".format(package, u["root"], len(u["srcs"]), u["srcs"][0]["path"]))
    return problems

def _graph(units):
    return {"package": "komira-ai/p@0.1.0", "units": units}

def _lib(root, srcs = [], generated = []):
    u = {"id": "komira-ai/p@0.1.0#mojo1.1.0/lib", "kind": "lib", "package": "komira-ai/p", "root": root}
    if srcs:
        u["srcs"] = [{"path": root + "/" + s, "sha256": "0"} for s in srcs]
    if generated:
        u["generated"] = generated
    return u

def _generate(out, package = "komira-ai/p"):
    return {"id": "generate:" + package + "/p", "kind": "generate", "out": out, "package": package}

_ROOT = "src/p/generated/p"
_GEN = ["generate:komira-ai/p/p"]

# (what the case holds, graph, how many problems)
_CASES = [
    ("a library that is wholly its generator's output has no problem", _graph([_lib(_ROOT, generated = _GEN), _generate(_ROOT)]), 0),
    ("a library in a generated directory with no table, its files committed, has both problems", _graph([_lib(_ROOT, srcs = ["__init__.mojo", "p.mojo"])]), 2),
    ("a table whose out is below the root leaves the root's own files committed", _graph([_lib(_ROOT, srcs = ["__init__.mojo"], generated = _GEN), _generate(_ROOT + "/sub")]), 2),
    ("a library in a generated directory that commits nothing but names no table", _graph([_lib(_ROOT)]), 1),
    ("committed files beside a table whose out is the root", _graph([_lib(_ROOT, srcs = ["p.mojo"], generated = _GEN), _generate(_ROOT)]), 1),
    ("a name in `generated` that is no generate unit of the graph", _graph([_lib(_ROOT, generated = _GEN)]), 1),
    ("a hand-written library is not held", _graph([_lib("src/p/src/p", srcs = ["__init__.mojo"])]), 0),
    ("a directory only named like it is not held", _graph([_lib("src/p/src/generated_p", srcs = ["__init__.mojo"])]), 0),
    ("a path dependency's library is its own package's to hold", _graph([dict(_lib(_ROOT, srcs = ["p.mojo"]), package = "komira-ai/q")]), 0),
]

def mopm_generated_cases():
    for name, graph, want in _CASES:
        got = generated_library_problems(graph)
        if len(got) != want:
            fail("generated_library_problems, case '{}': want {} problems, got {}".format(name, want, got))

    problems = []
    for package in sorted(PACKAGE_GRAPHS.keys()):
        problems += generated_library_problems(PACKAGE_GRAPHS[package])
    if problems:
        fail("\n".join(problems))
