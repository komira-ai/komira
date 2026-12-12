"""The `[sbom]` sub-target of a `mojo_binary`: a CycloneDX SBOM of the program from its build graph.

`//p:prog[sbom]` is `prog.cdx.json`, a CycloneDX 1.5 JSON document: the program is `metadata.component`
(type `application`), and `components` holds, in `bom-ref` order:

- `native:<name>`: each vendored C library the program's link takes an archive of (the static archives of
  its C deps and of its Mojo packages' C deps), with the version, the source archive's SHA-256 and the URL
  of its pin in THIRD_PARTY_PINS (tools/build/one_definition/libraries.bzl), the pin its BUCK file
  downloads. An archive of a `third_party` package with no pin fails the analysis.
- `package:<import name>`: each Mojo package of the closure of its `deps` (every package its compile reads
  through `-I`, direct and transitive).
- `toolchain:mojo-compiler`: the Mojo compiler package the program is compiled with and its runtime
  libraries are cut from, with the version, SHA-256 and URL of the toolchain's pin
  (MojoToolchainInfo, from tools/build/platforms/table.bzl).

It holds no timestamp and no serial number, so one build graph always gives the same bytes.

Two steps. The document is written at analysis. Then `sbom_check` (tools/sbom_check.zig) reads it back and
holds it to what the build reads: its packages to the closure's `.mojoc` files (the `pkg` projection of the
same set), its native libraries to the link inputs of the program (`link_tail`, the arguments the link of
`mojo build` appends), each mapped to a library by the package its path lies in, and every native and
toolchain component to having a version and a SHA-256. A finding fails the action, naming each, and there
is no `[sbom]`. Only a document that passes is copied to `prog.cdx.json`.
"""

load("@komira//tools/build/one_definition:libraries.bzl", "THIRD_PARTY_PINS")
load(":compile.bzl", "link_tail", "toolchain")
load(":native_reach.bzl", "archive_owners")
load(":providers.bzl", "MojoPkgTSet")

# The attribute of a rule that has an `[sbom]`.
SBOM_ATTRS = {
    "_sbom_check": attrs.exec_dep(default = "komira//tools/build/mojo:sbom_check", providers = [RunInfo]),
}

# The CycloneDX version of the document; sbom_check.zig's SPEC_VERSION is the same.
_SPEC_VERSION = "1.5"

# The name of the toolchain's component.
_TOOLCHAIN_COMPONENT = "mojo-compiler"

def _vendored():
    # {package that builds a vendored library from its pinned archive: its pin}.
    out = {}
    for package, pin in THIRD_PARTY_PINS.items():
        out[package] = pin
        for other in pin.built_in:
            out[other] = pin
    return out

# Every package an archive of a vendored library comes from, with its pin.
VENDORED_PACKAGES = _vendored()

def sbom_names(closure):
    """The import names of the packages of `closure` (a MojoPkgTSet), sorted, each once."""
    names = {}
    for pkg in closure.traverse():
        names[pkg.basename[:-len(".mojoc")]] = True
    return sorted(names.keys())

def sbom_natives(c_link):
    """The pins of the vendored C libraries `c_link` (a MergedLinkInfo, or None) links an archive of,
    sorted by name, each once. Fails for an archive of a `third_party` package with no pin."""
    if c_link == None:
        return []
    found = {}
    for label in archive_owners(c_link):
        if label.cell != "komira":
            continue
        pin = VENDORED_PACKAGES.get(label.package)
        if pin != None:
            found[pin.name] = pin
        elif label.package.split("/")[0] == "third_party":
            fail("{}: links {}, of a third_party package with no pin in THIRD_PARTY_PINS (tools/build/one_definition/libraries.bzl), so its SBOM cannot name it".format(label.package, label))
    return [found[n] for n in sorted(found.keys())]

def _pinned(kind, name, version, sha256, url):
    return {
        "type": "library",
        "bom-ref": kind + ":" + name,
        "name": name,
        "version": version,
        "hashes": [{"alg": "SHA-256", "content": sha256}],
        "externalReferences": [{"type": "distribution", "url": url}],
    }

def sbom_document(program, names, natives = [], compiler = None):
    """The CycloneDX document of the program `program`, as the JSON text written: the Mojo packages `names`,
    the vendored libraries `natives` (THIRD_PARTY_PINS rows) and the toolchain `compiler` (a
    MojoToolchainInfo, or None for none)."""
    components = [_pinned("native", p.name, p.version, p.sha256, p.url) for p in natives]
    components += [{"type": "library", "bom-ref": "package:" + n, "name": n} for n in names]
    if compiler != None:
        components.append(_pinned("toolchain", _TOOLCHAIN_COMPONENT, compiler.mojo_version, compiler.mojo_sha256, compiler.mojo_url))
    return json.encode({
        "bomFormat": "CycloneDX",
        "specVersion": _SPEC_VERSION,
        "version": 1,
        "metadata": {"component": {"type": "application", "bom-ref": "program:" + program, "name": program}},
        "components": components,
    }) + "\n"

def program_sbom(ctx, deps, c_link):
    """The `[sbom]` entry of a `sub_targets` dict for the program `ctx`, whose closure is the MojoPkgTSet
    children `deps` and whose C libraries are `c_link` (the MergedLinkInfo its link takes, or None)."""
    closure = ctx.actions.tset(MojoPkgTSet, children = deps)
    program = ctx.label.name
    text = sbom_document(program, sbom_names(closure), sbom_natives(c_link), toolchain(ctx))
    unchecked = ctx.actions.write("sbom/unchecked.cdx.json", text)
    out = ctx.actions.declare_output(program + ".cdx.json")
    tail = link_tail(c_link)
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
            ["--vendor={}={}".format(p, VENDORED_PACKAGES[p].name) for p in sorted(VENDORED_PACKAGES.keys())],
            [cmd_args(tail, format = "--link-input={}")] if tail else [],
        ),
        category = "mojo_sbom_check",
    )
    return {"sbom": [DefaultInfo(default_output = out)]}
