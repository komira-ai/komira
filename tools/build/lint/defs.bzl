"""Lints that are part of the build.

Each rule here runs one lint in a remote action and returns its verdict as a
`ValidationInfo`. Buck2 runs a target's validations whenever a `buck2 build`
or `buck2 test` resolves a graph holding that target, and fails the command
when one reports failure. So a lint target is not a separate step: it is
checked by `buck2 build //...`, and by the build of every target that depends
on it. The rule layer depends on the lint of its own scripts
(`_script_lint` in mojo/toolchain.bzl and rust/defs.bzl), so no Mojo or Rust
target builds while a script the rules run has a finding.

A validation is not an input of the targets it guards: adding or fixing a
lint changes no other action's digest.

The lint action is the Zig tool //tools/build/lint/tool:lint (its
src/main.zig says each kind), run with no shell; the linters are pinned
downloads (tools/build/lint/BUCK). pointer_lint and public_boundary each run
a Zig tool of their own (pointer_lint.zig there, and
//tools/build/lint/public_boundary). Each rule's default output is the
validation result, a JSON file whose message holds the findings.
"""

load("@komira//tools/build/platforms:defs.bzl", "TOOL_EXEC")
load(":doc_tree.bzl", "DocTreeInfo", "collect_docs", "declares_docs")

_COMMON = {
    "_lint": attrs.exec_dep(default = "komira//tools/build/lint/tool:lint", providers = [RunInfo]),
}

def _stage(ctx, files):
    """Copies source files into one output directory, keyed by their path in
    the package, and returns {path: the copy}.

    A source file's path in an action is relative to the project root, so it
    differs between a standalone checkout and a repository mounting komira as
    a cell (`komira/tools/...`), and so would the action digest. The copies
    live under buck-out at the same path in both, so the lint actions share
    cache entries across checkouts, as every other action here does.
    """
    staged = ctx.actions.copied_dir("lint_srcs", {f.short_path: f for f in files})
    return staged, {f.short_path: staged.project(f.short_path) for f in files}

def _lint(ctx, kind, tools, args, staged):
    result = ctx.actions.declare_output("validation.json")
    package = ctx.label.package + "/" if ctx.label.package else ""
    ctx.actions.run(
        cmd_args(ctx.attrs._lint[RunInfo], result.as_output(), kind, staged, "{}//{}".format(ctx.label.cell, package), tools, "--", args),
        category = "lint_" + kind,
    )
    return _validation(kind, result)

def _validation(kind, result):
    return [
        DefaultInfo(default_output = result),
        ValidationInfo(validations = [ValidationSpec(name = kind, validation_result = result)]),
    ]

def _tool(dep):
    return dep[DefaultInfo].default_outputs[0]

def _shell_lint_impl(ctx):
    if not ctx.attrs.srcs:
        fail("shell_lint {}: srcs is empty, so it would check nothing".format(ctx.label))
    staged, copy = _stage(ctx, ctx.attrs.srcs)
    excludes = dict(ctx.attrs.excludes)
    pairs = []
    for src in ctx.attrs.srcs:
        pairs.append(copy[src.short_path])
        pairs.append(excludes.pop(src.short_path, "-"))
    if excludes:
        # An exclusion must not outlive the file it was written for.
        fail("shell_lint {}: excludes name {}, which is not in srcs; delete the entry".format(ctx.label, ", ".join(excludes.keys())))
    return _lint(ctx, "shellcheck", [_tool(ctx.attrs._shellcheck)], pairs, staged)

shell_lint_rule = rule(
    impl = _shell_lint_impl,
    doc = "shellcheck (severity warning) over `srcs`. `excludes` maps a src path, relative to the package, to the comma-separated codes excluded for it; the reason belongs in a comment beside the entry.",
    attrs = _COMMON | {
        "excludes": attrs.dict(attrs.string(), attrs.string(), default = {}),
        "srcs": attrs.list(attrs.source()),
        "_shellcheck": attrs.exec_dep(default = "komira//tools/build/lint:shellcheck"),
    },
)

def _workflow_lint_impl(ctx):
    if not ctx.attrs.srcs:
        fail("workflow_lint {}: srcs is empty, so it would check nothing".format(ctx.label))
    staged, copy = _stage(ctx, [ctx.attrs.config] + ctx.attrs.srcs)
    tools = [_tool(ctx.attrs._actionlint), _tool(ctx.attrs._shellcheck), copy[ctx.attrs.config.short_path]]
    return _lint(ctx, "actionlint", tools, [copy[s.short_path] for s in ctx.attrs.srcs], staged)

workflow_lint_rule = rule(
    impl = _workflow_lint_impl,
    doc = "actionlint over GitHub workflow files, with shellcheck over their `run:` steps. `config` is the actionlint configuration (the self-hosted runner labels).",
    attrs = _COMMON | {
        "config": attrs.source(),
        "srcs": attrs.list(attrs.source()),
        "_actionlint": attrs.exec_dep(default = "komira//tools/build/lint:actionlint"),
        "_shellcheck": attrs.exec_dep(default = "komira//tools/build/lint:shellcheck"),
    },
)

def _action_pins_impl(ctx):
    staged, copy = _stage(ctx, ctx.attrs.srcs)
    return _lint(ctx, "action_pins", [], [copy[s.short_path] for s in ctx.attrs.srcs], staged)

action_pins_rule = rule(
    impl = _action_pins_impl,
    doc = "Every `uses:` in the workflow files (and local actions) names a full 40-hex commit SHA, except a local action (`./path`), which is part of the checkout. Refuses a set with no `uses:` at all.",
    attrs = _COMMON | {"srcs": attrs.list(attrs.source())},
)

def _design_index_impl(ctx):
    if not ctx.attrs.docs:
        fail("design_index {}: docs is empty, so it would check nothing".format(ctx.label))
    staged, copy = _stage(ctx, [ctx.attrs.index])
    index = ctx.attrs.index.short_path
    under = index.rpartition("/")[0]
    return _lint(ctx, "design_index", [], [copy[index], under] + [d.short_path for d in ctx.attrs.docs], staged)

design_index_rule = rule(
    impl = _design_index_impl,
    doc = "A table row of `index` (a Markdown file: the docs index, docs/index.md; a row is a line starting `|` outside a code fence) links every file of `docs` (the design docs, docs/design/*.md) by its path relative to the index's directory, as `](<path>)` or `](<path>#<heading>)`. A design doc no row links is a finding, so a new doc fails the build until its row is there.",
    attrs = _COMMON | {
        "docs": attrs.list(attrs.source()),
        "index": attrs.source(),
    },
)

def _no_endpoint_impl(ctx):
    if not ctx.attrs.buckconfigs:
        fail("no_endpoint {}: buckconfigs is empty, so it would check nothing".format(ctx.label))
    files = [ctx.attrs.gitignore] + ctx.attrs.buckconfigs + ctx.attrs.srcs
    staged, copy = _stage(ctx, files)
    args = [copy[ctx.attrs.gitignore.short_path], str(len(ctx.attrs.buckconfigs))]
    args += [copy[f.short_path] for f in ctx.attrs.buckconfigs + ctx.attrs.srcs]
    return _lint(ctx, "no_endpoint", [], args, staged)

no_endpoint_rule = rule(
    impl = _no_endpoint_impl,
    doc = "No committed file configures remote execution: no file in `buckconfigs` (every committed buckconfig) sets an endpoint or instance key, `gitignore` ignores /.buckconfig.local, and no file in `buckconfigs` or `srcs` names a grpc address outside example.* domains.",
    attrs = _COMMON | {
        "buckconfigs": attrs.list(attrs.source()),
        "gitignore": attrs.source(),
        "srcs": attrs.list(attrs.source(), default = []),
    },
)

def _push_verdicts_impl(ctx):
    staged, copy = _stage(ctx, ctx.attrs.srcs)
    return _lint(ctx, "push_verdicts", [], [copy[s.short_path] for s in ctx.attrs.srcs], staged)

push_verdicts_rule = rule(
    impl = _push_verdicts_impl,
    doc = "Every workflow triggered by `push` whose top-level `concurrency` group can hold more than one push keys that group on `github.sha`, so no push loses its run: GitHub keeps one pending run per group and a newer one cancels it. Refuses a set with no push-triggered workflow.",
    attrs = _COMMON | {"srcs": attrs.list(attrs.source())},
)

def _retired_names_impl(ctx):
    if not ctx.attrs.names:
        fail("retired_names {}: names is empty, so it would check nothing".format(ctx.label))
    staged, copy = _stage(ctx, ctx.attrs.srcs)
    tree = ctx.attrs.tree[DefaultInfo].default_outputs[0]
    if ctx.attrs.checked or ctx.attrs.unchecked:
        files = dict(ctx.attrs.tree[DocTreeInfo].files)
        if ctx.attrs.checked:
            kept = {}
            for entry in ctx.attrs.checked:
                hits = [p for p in files if p == entry or (entry.endswith("/") and p.startswith(entry) and p.endswith(".md"))]
                if not hits:
                    # A check must not outlive the files it was written for.
                    fail("retired_names {}: checked names {}, which names no file of the tree; delete the entry".format(ctx.label, entry))
                for p in hits:
                    kept[p] = files[p]
            files = kept
        for path in ctx.attrs.unchecked:
            if path not in files:
                # An exemption must not outlive the file it was written for.
                fail("retired_names {}: unchecked names {}, which is not in the tree; delete the entry".format(ctx.label, path))
            files.pop(path)
        tree = ctx.actions.copied_dir("checked_tree", files)
    args = [tree, "{}//".format(ctx.label.cell)] + ctx.attrs.names + ["--"] + [copy[s.short_path] for s in ctx.attrs.srcs]
    return _lint(ctx, "retired_names", [], args, staged)

retired_names_rule = rule(
    impl = _retired_names_impl,
    doc = "No file of `tree` (a doc_tree target: the root one holds every file of the cell) and no file in `srcs` (the dotfiles a glob skips) holds one of `names`, fixed strings, on a line without a YYYY-MM-DD date: a renamed package or type survives only in a dated history note. Spell each name in parts (`\"kci\" + \"_old\"`) so the BUCK file naming it does not hold it. `checked`, when given, narrows `tree` to the files it names (paths in the cell; an entry ending in `/` names every `.md` file under that directory): a set of documents in which a name is retired while the rest of the cell may still hold it. `unchecked` names files of `tree` (paths in the cell) left out: a fixture that must hold a retired name and cannot carry a date (JSON). An entry of either that names no file of `tree` is refused.",
    attrs = _COMMON | {
        "checked": attrs.list(attrs.string(), default = []),
        "names": attrs.list(attrs.string()),
        "srcs": attrs.list(attrs.source(), default = []),
        "tree": attrs.dep(providers = [DocTreeInfo]),
        "unchecked": attrs.list(attrs.string(), default = []),
    },
)

def _src_layout_impl(ctx):
    staged, copy = _stage(ctx, [ctx.attrs.map] if ctx.attrs.map else [])
    args = [ctx.attrs.root, ",".join(ctx.attrs.shipped) or "-", ctx.label.cell + "//"]
    args.append(copy[ctx.attrs.map.short_path] if ctx.attrs.map else "-")
    return _lint(ctx, "src_layout", [], args + ctx.attrs.packages, staged)

src_layout_rule = rule(
    impl = _src_layout_impl,
    doc = "`root` (src) holds what komira ships: each of `packages` (package paths in the cell) is `<root>/<name>`, or a test-only package `<root>/tests/<kind>/<name>`, kind `e2e` (named `*_e2e` or `*_loopback`), `conformance` (`*_conformance`) or `helpers` (neither). A `test_*` package directly under `root` must be one `shipped` names. With `map` (a Markdown file: the module map, docs/architecture.md), each package under `root` has exactly one table row `| [`<name>`](<link>) |` whose link, less its leading `../`s and trailing `/`, is the package's path and whose `<name>` is its last component, and no such row links a path under `root` that is not one of `packages`; the rows of one table (rows on consecutive lines) are in name order, byte by byte. The `src_layout` macro fills `packages` from the build graph.",
    attrs = _COMMON | {
        "map": attrs.option(attrs.source(), default = None),
        "packages": attrs.list(attrs.string()),
        "root": attrs.string(default = "src"),
        "shipped": attrs.list(attrs.string(), default = []),
    },
)

def _pointer_lint_impl(ctx):
    if (ctx.attrs.tree == None) == (not ctx.attrs.files):
        fail("pointer_lint {}: name the files in exactly one of `tree` and `files`".format(ctx.label))
    if ctx.attrs.tree != None:
        staged = ctx.attrs.tree[DefaultInfo].default_outputs[0]
    else:
        staged = ctx.actions.copied_dir("tree", ctx.attrs.files)
    package = "{}//{}".format(ctx.label.cell, ctx.label.package + "/" if ctx.label.package else "")
    result = ctx.actions.declare_output("validation.json")
    args = [result.as_output(), staged, package, ctx.attrs.public_root]
    for ledger in [ctx.attrs.ffi, ctx.attrs.holds]:
        # Findings name a source of this package by its path in the cell, and a
        # file another package exports by its target.
        args += [ledger, str(ledger.owner.raw_target()) if ledger.owner != None else package + ledger.short_path]
    ctx.actions.run(cmd_args(ctx.attrs._tool[RunInfo], args), category = "lint_pointer_lint")
    return _validation("pointer_lint", result)

pointer_lint_rule = rule(
    impl = _pointer_lint_impl,
    doc = "The Mojo pointer rules (docs/design/mojo_safety_and_idioms.md) over every .mojo file of `tree` (a doc_tree target: the root one holds every file of the cell) or, for a fixture, of `files` ({path in the tree: source}), never both: no wildcard origin outside the FFI modules `ffi` lists, no `unsafe_from_address=`, no partial move through a pointer, no `parallelize[`, no second declaration of libc read/open, and no public function of a library file under `public_root` taking or returning a pointer. `holds` lists the sites that predate the lint, per rule and file with an exact count, and only shrinks. The action is the Zig tool pointer_lint.zig, which says what each rule matches and the ledger formats; it reads Mojo through mojo_tokens.zig.",
    attrs = {
        "ffi": attrs.source(),
        "files": attrs.dict(attrs.string(), attrs.source(), default = {}),
        "holds": attrs.source(),
        "public_root": attrs.string(default = "src"),
        "tree": attrs.option(attrs.dep(providers = [DocTreeInfo]), default = None),
        "_tool": attrs.exec_dep(providers = [RunInfo], default = "komira//tools/build/lint:pointer_lint"),
    },
)

def _public_boundary_impl(ctx):
    if (ctx.attrs.tree == None) == (not ctx.attrs.files):
        fail("public_boundary {}: name the files in exactly one of `tree` and `files`".format(ctx.label))
    files = dict(ctx.attrs.tree[DocTreeInfo].files) if ctx.attrs.tree != None else dict(ctx.attrs.files)
    files.update(collect_docs(ctx.label.package + "/" if ctx.label.package else "", ctx.attrs.srcs, []))
    for prefix, tree in ctx.attrs.cells.items():
        for path, f in tree[DocTreeInfo].files.items():
            files[prefix + "/" + path] = f
    files.update(ctx.attrs.paths)
    staged = ctx.actions.copied_dir("tree", files)
    package = "{}//{}".format(ctx.label.cell, ctx.label.package + "/" if ctx.label.package else "")
    args = [ctx.attrs._tool[RunInfo], "--tree", staged, "--prefix", package]
    for flag, ledger in [("--holds", ctx.attrs.holds), ("--hosts", ctx.attrs.hosts)]:
        # Findings name a ledger of this package by its path in the cell, and
        # one another package exports by its target.
        args += [flag, ledger, flag + "-name", str(ledger.owner.raw_target()) if ledger.owner != None else package + ledger.short_path]
    if ctx.attrs.deny != None:
        args += ["--deny", ctx.attrs.deny]
    result = ctx.actions.declare_output("validation.json")
    args += ["--from", str(ctx.attrs.window_from), "--public", ctx.attrs.public_from, "--out", result.as_output()]
    ctx.actions.run(cmd_args(args), category = "lint_public_boundary")
    return [
        DefaultInfo(default_output = result),
        ValidationInfo(validations = [ValidationSpec(name = "public_boundary", validation_result = result)]),
    ]

public_boundary_rule = rule(
    impl = _public_boundary_impl,
    doc = "What a public repository may not hold, over every file of `tree` (a doc_tree target: the root one holds every file of the cell) or, for a fixture, of `files` ({path in the tree: source}), never both, plus `srcs` (the dotfiles a glob skips), the doc_tree of each other cell in `cells` (at its path), and `paths` ({path in the tree: source}, a file another cell exports, such as its dotfiles): no date from the year `window_from` up to `public_from` (the first day of the public history, YYYY-MM-01), home directory naming a person, private or written-out network address, URL host outside the reserved example names and the domains of `hosts`, email address outside the reserved example domains, or commit id in prose; binary data is not read (its path is), and the path of every file is read for dates, home directories and deny-list words. `holds` holds the findings a file must keep, per rule and file at an exact count, and only shrinks. `deny`, absent by default, is a list of words kept outside the repository (a private consumer's), one per line: a finding no row can hold. The check is the Zig tool //tools/build/lint/public_boundary (src/check.zig says what is read and the ledger formats, src/rules.zig what each rule matches), run with no shell.",
    attrs = {
        "cells": attrs.dict(attrs.string(), attrs.dep(providers = [DocTreeInfo]), default = {}),
        "deny": attrs.option(attrs.source(), default = None),
        "files": attrs.dict(attrs.string(), attrs.source(), default = {}),
        "holds": attrs.source(),
        "hosts": attrs.source(),
        "srcs": attrs.list(attrs.source(), default = []),
        "paths": attrs.dict(attrs.string(), attrs.source(), default = {}),
        "public_from": attrs.string(),
        "tree": attrs.option(attrs.dep(providers = [DocTreeInfo]), default = None),
        "window_from": attrs.int(),
        "_tool": attrs.exec_dep(default = "komira//tools/build/lint/public_boundary:public_boundary", providers = [RunInfo]),
    },
)

def _lint_suite_impl(ctx):
    if not ctx.attrs.lints:
        fail("lint_suite {}: lints is empty".format(ctx.label))
    return [DefaultInfo(default_outputs = [d[DefaultInfo].default_outputs[0] for d in ctx.attrs.lints])]

lint_suite_rule = rule(
    impl = _lint_suite_impl,
    doc = "Depends on lint targets another build graph does not reach, so their validations run in any build holding this target. Its outputs are their results.",
    attrs = {"lints": attrs.list(attrs.dep())},
)

def _target_suite_impl(ctx):
    if not ctx.attrs.targets:
        fail("target_suite {}: targets is empty".format(ctx.label))
    outs = []
    for d in ctx.attrs.targets:
        outs.extend(d[DefaultInfo].default_outputs)
    return [DefaultInfo(default_outputs = outs)]

target_suite_rule = rule(
    impl = _target_suite_impl,
    doc = "Depends on targets that must build but that no unit of the pull-request check builds by itself (sub-targets; targets of tests//negative and tests//src beside the planted defects they serve), so building it builds every default output of each and runs their validations. Its outputs are theirs.",
    attrs = {"targets": attrs.list(attrs.dep())},
)


def _markdown_docs_impl(ctx):
    if not [f for f in ctx.attrs.srcs if f.short_path.endswith(".md")]:
        fail("markdown_docs {}: no Markdown in `srcs`".format(ctx.label))
    if ctx.attrs.packages and ctx.label.package:
        fail("markdown_docs {}: `packages` stages files at their paths in the cell, so it is for a target of the cell's root package".format(ctx.label))
    staged = ctx.actions.copied_dir("doc_tree", collect_docs("", ctx.attrs.srcs + ctx.attrs.tree, ctx.attrs.packages))
    inspect = ctx.attrs._inspect[DefaultInfo].default_outputs[0]
    args = [staged, ",".join(ctx.attrs.unchecked) or "-"]
    for prefix, tree in sorted(ctx.attrs.cells.items()):
        args += [prefix, tree[DefaultInfo].default_outputs[0]]
    return _lint(ctx, "doc_links", [inspect], args, staged)

markdown_docs_rule = rule(
    impl = _markdown_docs_impl,
    doc = "Markdown whose relative links must resolve. Building it does nothing; its validation stages `srcs` and `tree` at their paths in the package, and the files of the doc_tree targets in `packages` at their paths in the cell (so only a target of the cell's root package may name `packages`), and requires every relative link and `#anchor` in every Markdown file there to resolve to a staged file, directory or heading (the Markdown reader of //tools/build/inspect). `cells` places the tree of another cell (a doc_tree target there) at that cell's path. A link leaving the staged tree, or to a file none of them holds, is dead. `unchecked` names Markdown files (paths in the tree) whose links are not read: planted dead links of a negative test.",
    attrs = _COMMON | {
        "srcs": attrs.list(attrs.source()),
        "cells": attrs.dict(attrs.string(), attrs.dep(), default = {}),
        "packages": attrs.list(attrs.dep(providers = [DocTreeInfo]), default = []),
        "tree": attrs.list(attrs.source(), default = []),
        "unchecked": attrs.list(attrs.string(), default = []),
        "_inspect": attrs.exec_dep(default = "komira//tools/build/inspect:inspect[runnable]"),
    },
)
def _tar_member_impl(ctx):
    bb = ctx.attrs._busybox[DefaultInfo].default_outputs[0]
    # The member extracts to its own path below the directory the busybox tar
    # applet (no shell) is given, so the output is declared at that path: its
    # parents are made by Buck2 and the applet is run on the directory above
    # the member's top component. The pinned archives hold the executable
    # bit (tar keeps it).
    parts = ctx.attrs.member.split("/")
    out = ctx.actions.declare_output(ctx.attrs.member)
    ctx.actions.run(
        cmd_args(
            bb,
            "tar",
            "-x",
            "-f",
            ctx.attrs.archive[DefaultInfo].default_outputs[0],
            "-C",
            cmd_args(out.as_output(), parent = len(parts)),
            ctx.attrs.member,
        ),
        category = "tar_member",
    )
    return [DefaultInfo(default_output = out), RunInfo(args = cmd_args(out))]

tar_member_rule = rule(
    impl = _tar_member_impl,
    doc = "One executable member of a pinned tar archive (busybox tar detects xz and gzip).",
    attrs = {
        "archive": attrs.dep(),
        "member": attrs.string(),
        "_busybox": attrs.exec_dep(default = "komira//tools/build/toolchains:busybox"),
    },
)

def _linux(kwargs):
    kwargs.setdefault("exec_compatible_with", TOOL_EXEC)
    return kwargs

# Every lint runs linux x86_64 tools (the lint tool, shellcheck): it reads a few files.
def shell_lint(**kwargs):
    shell_lint_rule(**_linux(kwargs))

def workflow_lint(**kwargs):
    workflow_lint_rule(**_linux(kwargs))

def action_pins(**kwargs):
    action_pins_rule(**_linux(kwargs))

def design_index(**kwargs):
    design_index_rule(**_linux(kwargs))

def no_endpoint(**kwargs):
    no_endpoint_rule(**_linux(kwargs))

def push_verdicts(**kwargs):
    push_verdicts_rule(**_linux(kwargs))

def pointer_lint(**kwargs):
    pointer_lint_rule(**_linux(kwargs))

def public_boundary(**kwargs):
    public_boundary_rule(**_linux(kwargs))

def retired_names(**kwargs):
    retired_names_rule(**_linux(kwargs))

def tar_member(**kwargs):
    tar_member_rule(**_linux(kwargs))

# The layout of src/: see src_layout_rule. Without `packages`, in the cell's
# root package only, they are every package under `root`, as Buck2 lists the
# root package's subpackages: a directory holding a BUCK file, the nearest
# below the root (src/ and src/tests/ hold none, so src/<name> and
# src/tests/<kind>/<name> are listed, and so is any other package a missing
# BUCK file leaves nearest). That call must name `map`, the module map, so
# the map check cannot be dropped by deleting one line. A fixture names
# `packages` instead, and `map` only when it tests the map.
def src_layout(**kwargs):
    if "packages" not in kwargs:
        if package_name():
            fail("src_layout {}: without `packages` it lists the root package's subpackages, so it belongs in the cell's root BUCK".format(kwargs.get("name", "")))
        if not kwargs.get("map"):
            fail("src_layout {}: the cell's src_layout must name `map`, the module map (docs/architecture.md), which must list every package under src/".format(kwargs.get("name", "")))
        root = kwargs.get("root", "src")
        kwargs["packages"] = sorted([p for p in __internal__.sub_packages() if p.startswith(root + "/")])
    src_layout_rule(**_linux(kwargs))

# Markdown: see markdown_docs_rule. The root BUCK applies it to the
# repository's documentation (//:docs).
def markdown_docs(**kwargs):
    markdown_docs_rule(**_linux(kwargs))

# Each rule and macro a BUCK file calls declares its package's doc_tree
# (doc_tree.bzl), so no BUCK file names one.
action_pins = declares_docs(action_pins)
design_index = declares_docs(design_index)
lint_suite = declares_docs(lint_suite_rule)
target_suite = declares_docs(target_suite_rule)
markdown_docs = declares_docs(markdown_docs)
no_endpoint = declares_docs(no_endpoint)
pointer_lint = declares_docs(pointer_lint)
public_boundary = declares_docs(public_boundary)
push_verdicts = declares_docs(push_verdicts)
retired_names = declares_docs(retired_names)
shell_lint = declares_docs(shell_lint)
src_layout = declares_docs(src_layout)
tar_member = declares_docs(tar_member)
workflow_lint = declares_docs(workflow_lint)
