"""The `[graph]` sub-target of a Mojo library and of its tests (graph.md).

A `mojo_library` `//p:L` has `//p:L[graph]`, and its welded tests `//p:L[tests][graph]`; a `mojo_test` and a
`mojo_adopted_library` have `[graph]` too. Each is one action of the pinned `graph_index` driver (graph/README.md),
which runs an indexer over the sources and writes three outputs below `<prefix>.graph/`:

    files/       one `<source name>.kgfi` per source, the source named by its path in its cell
    public.syms  the symbols the sources make public, one per line, sorted
    graph.key    the digests the outputs follow: the indexer, each source, and the `public.syms` of each direct dependency

The action reads the `public.syms` of the direct dependencies and nothing else of them, so a change to a
dependency that leaves its public symbols as they were leaves the key of every dependent as it was. The
tests' `[graph]` has the library itself as a dependency, beside `test_deps`.

The driver and the default indexer are executables built from one pinned file, a source archive of the
buildrules repository (graph/BUCK); nothing here loads from that repository's cell.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")

# The attributes of a rule that has a `[graph]`.
GRAPH_ATTRS = {
    # The indexer, in place of the default one (`_graph_syntactic`): any program of the indexer protocol
    # (graph/README.md).
    "graph_indexer": attrs.option(attrs.exec_dep(providers = [RunInfo]), default = None),
    "_graph_index": attrs.exec_dep(default = "komira//tools/build/mojo/graph:graph_index", providers = [RunInfo]),
    "_graph_syntactic": attrs.exec_dep(default = "komira//tools/build/mojo/graph:syntactic", providers = [RunInfo]),
}

def dep_public_syms(dep):
    """The `public.syms` artifact of the `[graph]` of the dependency `dep`, or None when it has none (a C library, say)."""
    subs = dep[DefaultInfo].sub_targets
    if "graph" not in subs:
        return None
    return subs["graph"][DefaultInfo].sub_targets["public.syms"][DefaultInfo].default_outputs[0]

def deps_public_syms(deps):
    """The `public.syms` of each of `deps` that has a `[graph]`, in the order given."""
    return [s for s in [dep_public_syms(d) for d in deps] if s != None]

def _source_name(ctx, artifact):
    """The path of a source in its cell: its package's directory and its path in the package."""
    if artifact.is_source and ctx.label.package:
        return ctx.label.package + "/" + artifact.short_path
    return artifact.short_path

def graph_outputs(ctx, prefix, package, srcs, dep_syms):
    """One `graph_index` action over `srcs` (the `.mojo` files among them), as the `[graph]` entry of a `sub_targets` dict.

    `prefix` names the outputs (`<prefix>.graph/...`) and the action; `package` is the name the symbol ids carry
    (the label without its cell, `[tests]` added for the tests); `dep_syms` are the `public.syms` artifacts the
    key follows. Two different files of one path in the cell fail analysis: the graph names a source by it.
    """
    named = {}
    for s in srcs:
        if not s.short_path.endswith(".mojo"):
            continue
        n = _source_name(ctx, s)
        if n in named and named[n] != s:
            fail("{}: two sources are both named {}: {} and {}; the graph names a source by its path in its cell".format(ctx.label.raw_target(), n, named[n], s))
        named[n] = s
    indexer = ctx.attrs._graph_syntactic if ctx.attrs.graph_indexer == None else ctx.attrs.graph_indexer
    files = ctx.actions.declare_output(prefix + ".graph/files", dir = True)
    syms = ctx.actions.declare_output(prefix + ".graph/public.syms")
    key = ctx.actions.declare_output(prefix + ".graph/graph.key")
    cmd = cmd_args(
        ctx.attrs._graph_index[RunInfo],
        "--language",
        "mojo",
        "--package",
        package,
        "--indexer",
        indexer[DefaultInfo].default_outputs[0],
    )
    for n in sorted(named.keys()):
        cmd.add("--src", cmd_args(n, named[n], delimiter = "="))
    for s in dep_syms:
        cmd.add("--dep-syms", s)
    cmd.add("--files-out", files.as_output(), "--syms-out", syms.as_output(), "--key-out", key.as_output())
    ctx.actions.run(cmd, category = "graph_index", identifier = prefix)
    return {"graph": [DefaultInfo(
        default_output = files,
        other_outputs = [syms, key],
        sub_targets = {
            "key": [DefaultInfo(default_output = key)],
            "public.syms": [DefaultInfo(default_output = syms)],
        },
    )]}

def _package(ctx):
    """The name the symbol ids of `ctx` carry: its label without the cell (`//src/json:json`)."""
    return "//{}:{}".format(ctx.label.package, ctx.label.name)

def library_graph(ctx, srcs, deps):
    """The `[graph]` of the library `ctx`: its sources, keyed on the `public.syms` of its `deps`."""
    return graph_outputs(ctx, ctx.label.name, _package(ctx), srcs, deps_public_syms(deps))

def tests_graph(ctx, lib_graph, test_srcs, test_deps):
    """The `[graph]` of the welded tests of the library `ctx`, whose own `[graph]` is `lib_graph`: the test files,
    keyed on the library's `public.syms` and those of `test_deps`. None when there is no test file."""
    if not test_srcs:
        return None
    own = lib_graph["graph"][0].sub_targets["public.syms"][DefaultInfo].default_outputs[0]
    return graph_outputs(ctx, ctx.label.name + ".tests", _package(ctx) + "[tests]", test_srcs, [own] + deps_public_syms(test_deps))["graph"]

# ---- The tools, from the pinned archive -------------------------------------------------------------------------

def _graph_source_impl(ctx):
    bb = ctx.attrs.busybox[DefaultInfo].default_outputs[0]
    if "/" in ctx.attrs.strip_prefix:
        fail("{}: strip_prefix {} is not one directory name".format(ctx.label, repr(ctx.attrs.strip_prefix)))
    # The archive unpacks into a directory named `strip_prefix`: the busybox tar applet (no shell) extracts
    # the member directories `members` into the parent of an output declared with that name, so a wrong prefix
    # or member leaves it missing or fails the action.
    raw = ctx.actions.declare_output(ctx.attrs.strip_prefix, dir = True)
    ctx.actions.run(
        cmd_args(
            bb,
            "tar",
            "-xzf",
            ctx.attrs.archive[DefaultInfo].default_outputs[0],
            "-C",
            cmd_args(raw.as_output(), parent = 1),
            [ctx.attrs.strip_prefix + "/" + m for m in ctx.attrs.members],
        ),
        category = "graph_source_unpack",
    )
    return [DefaultInfo(default_output = raw)]

graph_source_rule = rule(
    impl = _graph_source_impl,
    doc = "The directories `members` (paths below `strip_prefix`) of a pinned `.tar.gz` source archive (`archive`, a pinned_file) whose entries are all below the one directory `strip_prefix`, unpacked by the busybox tar applet into a tree rooted at `strip_prefix`.",
    attrs = {
        "archive": attrs.dep(),
        "busybox": attrs.dep(),
        "members": attrs.list(attrs.string()),
        "strip_prefix": attrs.string(),
    },
)

def _graph_tool_impl(ctx):
    bb = ctx.attrs.busybox[DefaultInfo].default_outputs[0]
    zig = ctx.attrs.zig[DefaultInfo].default_outputs[0]
    tree = ctx.attrs.tree[DefaultInfo].default_outputs[0]
    if not regex_match("^[a-z0-9_.-]+$", ctx.attrs.target):
        fail("{}: target {} is not a zig target triple".format(ctx.label, repr(ctx.attrs.target)))
    out = ctx.actions.declare_output(ctx.label.name)
    # The root file's siblings in the tree are the files it imports by a relative name.
    ctx.actions.run(
        cmd_args(
            ctx.attrs._launcher[RunInfo],
            "zig",
            "--busybox",
            bb,
            "--zig",
            zig,
            "--",
            "build-exe",
            "-OReleaseSafe",
            "-target",
            ctx.attrs.target,
            "-fstrip",
            cmd_args(tree, format = "{}/" + ctx.attrs.main),
            cmd_args(out.as_output(), format = "-femit-bin={}"),
            hidden = tree,
        ),
        category = "graph_tool_build",
    )
    return [DefaultInfo(default_output = out), RunInfo(args = cmd_args(out))]

graph_tool_rule = rule(
    impl = _graph_tool_impl,
    doc = "A static executable built by the pinned zig from `main`, a Zig file at that path in `tree` (a graph_source), for the zig target `target`.",
    attrs = {
        "busybox": attrs.dep(),
        "main": attrs.string(),
        "target": attrs.string(),
        "tree": attrs.dep(),
        "zig": attrs.dep(),
        "_launcher": attrs.exec_dep(default = "komira//tools/build/mojo:zig_launch"),
    },
)

# ---- The snapshot of a repository -------------------------------------------------------------------------------

def _graph_repo_impl(ctx):
    entries = {}
    index = []
    owner = {}
    for lib in ctx.attrs.libs:
        subs = lib[DefaultInfo].sub_targets
        label = str(lib.label.raw_target())
        if "graph" not in subs:
            fail("graph_repo {}: {} has no [graph] sub-target".format(ctx.label, label))
        # A label's directory in the snapshot: its package path, then its name.
        where = lib.label.package + "/" + lib.label.name if lib.label.package else lib.label.name
        units = [("", subs["graph"][DefaultInfo])]
        tests = subs["tests"][DefaultInfo].sub_targets.get("graph") if "tests" in subs else None
        if tests != None:
            units.append(("[tests]", tests[DefaultInfo]))
        for suffix, info in units:
            d = where + ("/tests" if suffix else "")
            unit = label + suffix
            if d in owner:
                if owner[d] == unit:
                    fail("graph_repo {}: {} is listed twice".format(ctx.label, label))
                fail("graph_repo {}: {} and {} both take the directory {}".format(ctx.label, owner[d], unit, d))
            owner[d] = unit
            entries[d + "/files"] = info.default_outputs[0]
            entries[d + "/public.syms"] = info.sub_targets["public.syms"][DefaultInfo].default_outputs[0]
            entries[d + "/graph.key"] = info.sub_targets["key"][DefaultInfo].default_outputs[0]
            index.append("{}{}\t{}".format(label, suffix, d))
    entries["index.tsv"] = ctx.actions.write("index.tsv", "graph_repo 1\n" + "".join([line + "\n" for line in sorted(index)]))
    return [DefaultInfo(default_output = ctx.actions.copied_dir(ctx.label.name, entries))]

graph_repo_rule = rule(
    impl = _graph_repo_impl,
    doc = "The `[graph]` of every library of `libs` and of its tests, as one directory: `<package>/<name>/` holds a library's `files/`, `public.syms` and `graph.key`, `<package>/<name>/tests/` those of its welded tests, and `index.tsv` names each unit (graph.md). An output only: nothing in the build reads it.",
    attrs = {
        "libs": attrs.list(attrs.dep()),
    },
)

graph_source = declares_docs(graph_source_rule)
graph_tool = declares_docs(graph_tool_rule)
graph_repo = declares_docs(graph_repo_rule)
