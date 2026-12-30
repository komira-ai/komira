"""Generated sources: how a generated library is built.

`mojo_aws_client`, `mojo_gcp_client`, `mojo_proto_library` and
`mojo_db_proto_library` (tools/build/cloud/{aws,gcp}.bzl, tools/build/mojo/proto.bzl)
generate Mojo from a model or from `.proto` files. A library `<name>` of one of them
is built from its generator's output, a build output nobody commits:

    <name>_gen      the generator's output for the current inputs
    <name>          the library over that output; `<name>[gen]` is the output
                    (a mojo_proto_library with no `test_srcs` is one target,
                    `<name>`, and has no `<name>_gen`)

The model, the `.proto` files, the rule's attributes and the generator are inputs
of the generation action, so a change to one regenerates the output and rebuilds
the library; there is no copy that can be out of date.

Some libraries still commit the output (`library_form` says which: those listed in
transition.bzl, and those of a mopm package that built.bzl does not list). Such a library is built from the directory `generated/<name>/` of its
package (for a `mojo_proto_library` with `dir_is_import_name`,
`generated/<import name>/`), and from nothing else:

    <name>_gen      the generator's output (nothing is compiled from it)
    <name>_fresh    regenerates, compares with `generated/<name>/` file by file
                    and byte by byte, and fails with the command that regenerates
    <name>          a `mojo_library` over `generated/<name>/`, whose first gate
                    is `<name>_fresh`: no `.mojoc` exists, and no test of the
                    library runs, while the committed files are not what the
                    generator writes now

The command is `./buck2 run komira//tools/build/gen:regen -- <library target>`
(regen.zig): it builds `<name>_gen` and makes `generated/<name>/` equal to it,
removing a file the generator no longer writes. `<name>_fresh` is the only reader
of `<name>_gen` there. See README.md.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load(":built.bzl", "BUILT")
load(":transition.bzl", "COMMITTED")

# The directory of a package that holds `<name>/`, the committed sources of
# the library `<name>`. regen.zig reads the directory from `<name>_fresh`'s
# `committed_dir`, never from this name.
GENERATED_DIR = "generated"

# The command that regenerates a library, before its target. The same text is
# in the header of every generated file (tools/build/proto-codegen/src/header.rs,
# tools/build/cloud/aws_act.zig, tools/build/mojo/tools/proto_gen.zig);
# `tools/build/gen:command_agreement` holds them equal.
REGEN_COMMAND = "./buck2 run komira//tools/build/gen:regen --"

def valid_committed_dir(directory):
    """Whether `directory` is a path inside its package: relative, with no `.`, `..` or empty segment. regen.zig holds the same rule (validCommittedDir)."""
    if not directory or directory.startswith("/") or "\\" in directory:
        return False
    return not [seg for seg in directory.split("/") if seg in ["", ".", ".."]]

def _fresh_impl(ctx):
    if not valid_committed_dir(ctx.attrs.committed_dir):
        fail("{}: `committed_dir` `{}` is not a path inside the package: it must be relative, with no `.`, `..` or empty segment, so that regen can never write or delete outside it".format(ctx.label, ctx.attrs.committed_dir))
    gen = ctx.attrs.gen[DefaultInfo].default_outputs[0]

    # The committed files, at their path in the committed directory (a
    # source's `short_path` may or may not start at the package: find the
    # directory's own name in it).
    marker = ctx.attrs.committed_dir + "/"
    staged = {}
    for f in ctx.attrs.committed:
        p = f.short_path
        at = p.find(marker)
        if at < 0:
            fail("{}: {} is not under {}".format(ctx.label, p, ctx.attrs.committed_dir))
        staged[p[at + len(marker):]] = f
    committed = ctx.actions.copied_dir("committed", staged)
    stamp = ctx.actions.declare_output("fresh.passed")
    ctx.actions.run(
        cmd_args(
            ctx.attrs._fresh[RunInfo],
            "--gen",
            gen,
            "--committed",
            committed,
            "--label",
            ctx.attrs.target,
            "--dir",
            ctx.label.package + "/" + ctx.attrs.committed_dir if ctx.label.package else ctx.attrs.committed_dir,
            "--regen",
            "{} {}".format(REGEN_COMMAND, ctx.attrs.target),
            "--out",
            stamp.as_output(),
        ),
        category = "gen_fresh",
    )
    return [DefaultInfo(default_output = stamp)]

# `kind('^gen_fresh$', ...)` is how regen.zig finds the libraries to regenerate:
# the rule is named for it, and carries what regen needs (`gen`, `committed_dir`).
gen_fresh = rule(
    impl = _fresh_impl,
    attrs = {
        # The committed files of the library (a glob of its directory).
        "committed": attrs.list(attrs.source(), default = []),
        # The directory of the committed files, from the package.
        "committed_dir": attrs.string(),
        # The generation target.
        "gen": attrs.dep(),
        # The library's label, for the message.
        "target": attrs.string(),
        "_fresh": attrs.exec_dep(default = "komira//tools/build/gen:fresh", providers = [RunInfo]),
    },
)

def _uncommitted_impl(ctx):
    # The generation is analysed first (a dependency): a refusal of the rule's
    # own, such as an operation the model does not have, is reported as itself.
    fail("{}: no generated sources are committed in {}/. Generate them with `{} {}` and commit the directory; or, if tools/build/gen/transition.bzl lists the library, delete its line there to build it from the generator.".format(
        ctx.label.raw_target(),
        ctx.attrs.committed_dir,
        REGEN_COMMAND,
        ctx.attrs.target,
    ))

_uncommitted = rule(
    impl = _uncommitted_impl,
    attrs = {
        "committed_dir": attrs.string(),
        "gen": attrs.dep(),
        "target": attrs.string(),
    },
)

def _label(name):
    return "{}//{}:{}".format(native.repository_name().lstrip("@"), native.package_name(), name)

def library_form(target, has_files, mopm_package, listed = COMMITTED, built = BUILT):
    """What the generated library `target` is built from: (whether it is its committed directory, why the package is refused or None).

    `has_files` is whether its directory `generated/<name>/` holds a file, and
    `mopm_package` whether its package has a `mopm.toml`. In the cell `komira` a
    library commits its sources only when `listed` (transition.bzl) names it, or
    its package is a mopm package and `built` does not name it, and a committed
    directory of any other is refused. A library of `komira//src/` that commits
    nothing has a line in `built` (built.bzl), which the checks over every library
    read, and one that commits its sources has none. A line in `built` is how a
    library of a mopm package says it is built from its generator: the package's
    library (its `[targets] lib`, from the `[generated.<id>]` of its mopm.toml)
    or a fixture of its tests. In every other cell (`tests`, and a repository
    that uses komira as a cell) the directory decides: a library that has one is
    built from it.
    """
    if target.split("//")[0] != "komira":
        return has_files, None
    committed = (mopm_package and target not in built) or target in listed
    if has_files and not committed:
        return False, "generated sources are build outputs and are not committed: delete the directory (tools/build/gen/README.md)"
    if committed and target in built:
        return True, "the library commits its generated sources and has a line in BUILT (tools/build/gen/built.bzl), the libraries that commit none: delete the line there; or, to build it from the generator, delete its directory and its line in tools/build/gen/transition.bzl"
    if not committed and target.startswith("komira//src/") and target not in built:
        return False, "the library is built from its generator's output and has no line in BUILT (tools/build/gen/built.bzl), so the checks over every library would not see it: add the line, in sorted order"
    return committed, None

def generated_state(name, dir_name = None):
    """What a generated library `name` of this package is built from.

    Its committed directory, if it has one, is `generated/<dir_name>/`,
    `dir_name` being `name` unless given (`mojo_proto_library`'s
    `dir_is_import_name` gives the import name).

    A struct of: `committed` (built from its committed directory; otherwise from
    the generator's output: `library_form`), `dir` (the package-relative
    committed directory), `files` (the committed files, sorted) and `target`
    (its label). Fails when `library_form` refuses the library.
    """
    target = _label(name)
    directory = GENERATED_DIR + "/" + (dir_name or name)
    files = sorted(glob([directory + "/**"]))
    committed, refusal = library_form(target, bool(files), bool(glob(["mopm.toml"])))
    if refusal:
        fail("{} (its committed directory would be `{}/`): {}".format(target, directory, refusal))
    return struct(committed = committed, dir = directory, files = files, target = target)

def committed_data(name, at = "gen", suffix = ""):
    """A test's `data` of the committed generated files of the library `name`, each at `<at>/<path in the committed directory>`.

    A file of a subdirectory (`_parts/x.mojo`) keeps its path, so a test that
    walks the staged tree finds it where the generator put it. `suffix` keeps
    only the files ending so (`.mojo`).

    For a test that reads every generated file (the environment scans): what it
    reads is what the library is built from. For a library that commits its
    sources only: empty for one built from the generator, whose files are
    `<name>_gen`'s.
    """
    directory = GENERATED_DIR + "/" + name
    return {at + "/" + f[len(directory) + 1:]: f for f in sorted(glob([directory + "/**"])) if f.endswith(suffix)}

def committed_sources(state, exclude = []):
    """The `.mojo` files of a committed directory a library is built from, less the named files (their basenames)."""
    return [f for f in state.files if f.endswith(".mojo") and f.rsplit("/", 1)[-1] not in exclude]

def declare_fresh(name, gen, state, visibility = None):
    """Declares `<name>_fresh`, the check of the committed directory against `gen` (a label)."""
    vis = {"visibility": visibility} if visibility != None else {}
    gen_fresh(
        name = name + "_fresh",
        committed = state.files,
        committed_dir = state.dir,
        gen = gen,
        target = state.target,
        **vis
    )

def declare_uncommitted(name, gen, state, visibility = None):
    """Declares `name` as the target that says what to do, for a library that commits its sources and has none committed."""
    vis = {"visibility": visibility} if visibility != None else {}
    _uncommitted(
        name = name,
        committed_dir = state.dir,
        gen = gen,
        target = state.target,
        **vis
    )

def _committed_list_impl(ctx):
    return [DefaultInfo(default_output = ctx.actions.write("committed.txt", "".join([l + "\n" for l in COMMITTED])))]

_committed_list = rule(impl = _committed_list_impl, attrs = {})

# `transition`: the list of transition.bzl as a file, one label per line in the
# list's order, for the lint that holds it (transition_test.zig). Building it
# lists the libraries still to convert.
gen_transition = declares_docs(_committed_list)
