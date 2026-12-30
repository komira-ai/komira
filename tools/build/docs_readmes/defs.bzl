"""`:docs_readmes`: docblocks (the docs tool of buildrules) over a package's README.md, held to the README examples tool block by
block (README.md of this directory).

mojo_library and mojo_adopted_library call `docs_readmes_for` when they take a README, so every package of src/ with an
inline README gate has the target `//src/<package>:docs_readmes`. It is one action: `docs_readmes page` (cli.zig) runs
`docblocks run` over the README with the root docs.toml, each of the README's ```mojo blocks run as the gate's build of that
example, so the action compiles nothing (the gate's `[tests][readme][docblocks]`, shim.zig), and compares its report with
what the README examples tool finds and did (agree.zig); the gate's marker is an input, so the comparison runs after every example passed. The target's
output, `agree.txt`, exists only when the two agree. Its inputs are the package's README, its library, the root docs.toml and
the package's waivers, `docs_readmes_allow.tsv` beside the README when it has any (README.md, "The waivers"), so the pull
request check (tools/build/ci/affected.bxl) selects it for a change to those and leaves it out otherwise: a change to one
package's waivers selects that package's comparison, not every package's.
"""

load("@komira//tools/build/platforms:defs.bzl", "LINUX_X86_64")
load(":providers.bzl", "DocblocksMojoInfo")

# The docblocks the build runs: buildrules' linux-x86_64 release executable, built from the buildrules cell at the commit
# .buckconfig pins (`[external_cell_buildrules] commit_hash`). A docs tool carries no version stamp, so these are the bytes the
# release of that commit ships as `buildrules-docs-docblocks-<version>-linux-x86_64`.
DOCBLOCKS = "buildrules//tools/docs/docblocks:docblocks_linux_x86_64"

_TOOL = "komira//tools/build/docs_readmes:docs_readmes"

def _impl(ctx):
    page = ctx.attrs.page
    mojo = ctx.attrs.mojo[DocblocksMojoInfo]
    work = ctx.actions.declare_output("work", dir = True)
    report = ctx.actions.declare_output("report.json")
    out = ctx.actions.declare_output("agree.txt")
    allow = ["--allow-file", ctx.attrs.allow_file] if ctx.attrs.allow_file else []
    ctx.actions.run(
        cmd_args(
            ctx.attrs._tool[RunInfo],
            "page",
            "--docblocks",
            ctx.attrs._docblocks[RunInfo],
            "--docs",
            ctx.attrs.docs,
            "--page",
            page,
            "--shim-args",
            mojo.args,
            "--work",
            work.as_output(),
            "--report",
            report.as_output(),
            "--out",
            out.as_output(),
            allow,
            hidden = [mojo.inputs, ctx.attrs.readme[DefaultInfo].default_outputs],
        ),
        category = "docs_readmes",
    )
    return [DefaultInfo(default_output = out, other_outputs = [report])]

_docs_readmes = rule(
    impl = _impl,
    doc = "docblocks over a package's README.md, held to the README examples tool block by block (tools/build/docs_readmes/README.md).",
    attrs = {
        "allow_file": attrs.option(attrs.source(), default = None, doc = "The README's waivers, the package's docs_readmes_allow.tsv: one `<line>\\t<reason>` per line, the README lines where docblocks may differ, and why."),
        "docs": attrs.source(doc = "The repository's docs.toml."),
        "mojo": attrs.dep(providers = [DocblocksMojoInfo], doc = "The README gate's `[tests][readme][docblocks]`."),
        "page": attrs.source(doc = "The README."),
        "readme": attrs.dep(doc = "The README gate's `[tests][readme]`: its marker exists only when every example passed."),
        "_docblocks": attrs.exec_dep(providers = [RunInfo], default = DOCBLOCKS),
        "_tool": attrs.exec_dep(providers = [RunInfo], default = _TOOL),
    },
)

def docs_readmes_for(lib, readme):
    """Declares `:docs_readmes` for the library `lib` (its target name) of this package, whose README is `readme` (None
    without one): only for a package of komira's src/ with a README. A package outside src/ (a fixture of tools/build, the
    tests cell) has no README gate to compare with."""
    if readme == None:
        return
    if get_cell_name() != "komira" or not package_name().startswith("src/"):
        return
    # One per package: a second library of the package takes the same README, and the first's gate already holds it.
    if rule_exists("docs_readmes"):
        return
    # The package's waivers, found here and never passed: a source of this target alone, so a change to them selects it.
    waivers = glob(["docs_readmes_allow.tsv"])
    _docs_readmes(
        name = "docs_readmes",
        allow_file = waivers[0] if waivers else None,
        docs = "komira//:docs.toml",
        mojo = ":{}[tests][readme][docblocks]".format(lib),
        page = readme,
        readme = ":{}[tests][readme]".format(lib),
        exec_compatible_with = LINUX_X86_64,
        visibility = ["PUBLIC"],
    )
