"""The `[sbom]` sub-target of a `mojo_binary`: a CycloneDX SBOM of the program from its build graph.

`//p:prog[sbom]` is `prog.cdx.json`, a CycloneDX 1.5 JSON document: the program is `metadata.component`
(type `application`), and each package of the closure of its `deps` (every Mojo package its compile reads
through `-I`, direct and transitive) is one entry of `components` (type `library`, named by its import name),
in name order. It holds no timestamp and no serial number, so one build graph always gives the same bytes.

Two steps. The document is written at analysis from the closure's transitive set (`MojoPkgTSet`). Then
`sbom_check` (tools/sbom_check.zig) reads it back and holds it to the closure's `.mojoc` files, the `pkg`
projection of the same set, which are what the compile reads: a package of the closure that is not a
component, a component that is no package of the closure, a component listed twice, or a document that is
not CycloneDX 1.5 of this program fails the action, naming each, and there is no `[sbom]`. Only a document
that passes is copied to `prog.cdx.json`.
"""

load(":providers.bzl", "MojoPkgTSet")

# The attribute of a rule that has an `[sbom]`.
SBOM_ATTRS = {
    "_sbom_check": attrs.exec_dep(default = "komira//tools/build/mojo:sbom_check", providers = [RunInfo]),
}

# The CycloneDX version of the document; sbom_check.zig's SPEC_VERSION is the same.
_SPEC_VERSION = "1.5"

def sbom_names(closure):
    """The import names of the packages of `closure` (a MojoPkgTSet), sorted, each once."""
    names = {}
    for pkg in closure.traverse():
        names[pkg.basename[:-len(".mojoc")]] = True
    return sorted(names.keys())

def sbom_document(program, names):
    """The CycloneDX document of the program `program` over the packages `names`, as the JSON text written."""
    return json.encode({
        "bomFormat": "CycloneDX",
        "specVersion": _SPEC_VERSION,
        "version": 1,
        "metadata": {"component": {"type": "application", "bom-ref": "program:" + program, "name": program}},
        "components": [{"type": "library", "bom-ref": "package:" + n, "name": n} for n in names],
    }) + "\n"

def program_sbom(ctx, deps):
    """The `[sbom]` entry of a `sub_targets` dict for the program `ctx`, whose closure is the MojoPkgTSet children `deps`."""
    closure = ctx.actions.tset(MojoPkgTSet, children = deps)
    program = ctx.label.name
    unchecked = ctx.actions.write("sbom/unchecked.cdx.json", sbom_document(program, sbom_names(closure)))
    out = ctx.actions.declare_output(program + ".cdx.json")
    ctx.actions.run(
        cmd_args(
            ctx.attrs._sbom_check[RunInfo],
            "--program",
            program,
            "--sbom",
            unchecked,
            "--out",
            out.as_output(),
            closure.project_as_args("pkg"),
        ),
        category = "mojo_sbom_check",
    )
    return {"sbom": [DefaultInfo(default_output = out)]}
