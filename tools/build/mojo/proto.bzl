"""mojo_proto_library: Mojo generated from `.proto` files, compiled to a `.mojoc`.

`mojo_proto_library(name, srcs, deps, proto_deps, ...)` runs protoc with the
protoc-gen-mojo plugin, writing one `<stem>.mojo` per `.proto` plus an
`__init__.mojo` into gen/<import_name>/, and precompiles that directory like
a mojo_library: other Mojo targets name it in `deps`, and it provides the
same MojoInfo.

  * The generated code imports its runtime (for example `proto_codec`), a
    Mojo library like any other: list it in `deps`.
  * A `.proto` is found by protoc at its import path, `import_prefix`
    joined with its path (`proto_import_path`): a file of the package is at
    its path in the package, a file of another package (a label in `srcs`)
    at its path in the outputs of that target, and `strip_import_prefix`
    removes a leading directory from that path first. Each library's
    `.proto` files are staged at their import paths in one directory; every
    directory of the `proto_deps` closure, and protoc's well-known types, is
    a `--proto_path`.
  * The generated package is flat, and the plugin writes a reference to a
    message of another `.proto` as `<package_name>.<stem>`: that file's
    module must be in the same package. So an imported file whose messages
    are used is either listed in `srcs`, or brought in with
    `bundle_proto_deps = True`, which generates the whole `proto_deps`
    closure into this package too. Without it, `proto_deps` only let protoc
    resolve the imports (options, for example). Each generated file is the
    module `<stem>`, unless `module_names` (import path -> module) names
    another: two files with one basename need it, since the flat package
    cannot hold two modules of one name (`check_module_names`).
  * `messages_only = True` generates the messages and no service client, so
    the package imports only the message runtime (`proto_codec`); without
    it, a file that declares a `service` also gets its client, which imports
    the transport (grpc, http_core, async_rt).

  * `test_srcs` welds the package to its tests, as on a `mojo_library`:
    see "mojo_proto_library with test_srcs" below.

The library is built from what the generator writes in the build; nothing
generated is committed (tools/build/gen/README.md). A library that still commits
its sources (one listed in tools/build/gen/transition.bzl, or of a mopm package
that tools/build/gen/built.bzl does not list) is built from `generated/<name>/`
of its package and nothing else: `<name>_gen` generates, `<name>_fresh` compares
it with the committed files and is the library's first gate, and `<name>` is a
`mojo_library` over the committed files. That form is the welded one below, and
takes bundling too. With `dir_is_import_name = True` the committed directory is
`generated/<import name>/` instead: the library of a mopm package (`[targets]
lib`) is a directory named like the module Mojo imports, which the target cannot
be when the package's own adopted library already has that name. A library
built from the generator takes the keyword too, and then it only names the
directory that must not be committed: the generator's output is always
`gen/<import name>/`.

A library of built.bzl is always the welded form's two targets, `test_srcs` or
not, since the checks of every such library (tools/build/gen/built_checks.bzl)
read `<name>[src]`, `<name>[gen]` and `<name>_gen[inputs]`. A mopm package's
`mojo_package(generated = ...)` names `<name>_gen`, whose default output is the
directory its `[generated.<id>]` table's `out` becomes.

Output layout of a target `L` with import name `I`:

    L/proto/...            the staged `.proto` files (sub-target `[proto]`)
    L/gen/I/...            the generated package (sub-target per file name, and
                           `[_parts]`, the directory of the parts of a module
                           too large for one file)
    L/pkg/I.mojoc          the precompiled package

`mojo_routes_proto_library` generates the HTTP route table, handler trait and
dispatcher of each service from its `(google.api.http)` rules; see its
section below.

The generation half (`stage_proto_srcs`, `proto_closure`, `select_generated`,
`generate_proto_dir`) is public, for rules that compile the generated files
themselves through `mojo_library` (mojo_gcp_client, tools/build/cloud/gcp.bzl).

protoc and the plugin come from `toolchains//:mojo_proto`. Options reach
the plugin as `--mojo_opt` arguments, never from a file, so they are part of
the action key.
"""

load(":defs.bzl", "mojo_library", "mojo_precompile_cmd")
load(":dlopen.bzl", "merge_opens")
load(":providers.bzl", "MojoInfo", "MojoPkgTSet", "mojo_pkg_children", "MojoToolchainInfo")
load(":system_libs.bzl", "dep_system_libs")
load("@komira//tools/build/gen:built.bzl", "BUILT")
load("@komira//tools/build/gen:defs.bzl", "committed_sources", "declare_fresh", "declare_uncommitted", "generated_state")
load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/bench_salt:bench_salt.bzl", "salted")

# The directory of a generated package that holds the parts of a module the
# generator split to keep every file under the line limit (komira_proto_codegen's
# `split`). It is a name of every generated package, with an `__init__.mojo` the
# generation action writes, so a rule can list it among a library's sources
# before the generator has run; a module's facade imports its parts from it.
PARTS_DIR = "_parts"

MojoProtoToolchainInfo = provider(fields = {
    "busybox": provider_field(typing.Any),
    # Directory: bin/protoc and include/ (the well-known types).
    "protoc": provider_field(typing.Any),
    # The protoc-gen-mojo executable.
    "plugin": provider_field(typing.Any),
    # The protoc-gen-mojo-db executable (mojo_db_proto_library).
    "db_plugin": provider_field(typing.Any),
    # The protoc-gen-mojo-routes executable (mojo_routes_proto_library).
    "routes_plugin": provider_field(typing.Any),
    # tools/build/mojo:proto_gen, the generation action's program.
    "gen": provider_field(typing.Any),
})

# What a mojo_proto_library gives the libraries that import from it. Lists,
# not transitive sets: a transitive set's type is per loading cell.
ProtoSrcsInfo = provider(fields = {
    # Staged `.proto` directories of this library and its proto_deps closure.
    "trees": provider_field(list),
    # Import paths of the `.proto` files of this library and its closure.
    "import_paths": provider_field(list),
})

# ---- toolchain ---------------------------------------------------------------

def _protoc_dist_impl(ctx):
    out = ctx.actions.declare_output("protoc", dir = True)
    # archive_files unpack (tools/archive_files.zig): the release zip, bin/protoc
    # executable, the well-known types present. No shell.
    ctx.actions.run(
        cmd_args(
            ctx.attrs._tool[RunInfo],
            "unpack",
            ctx.attrs.archive[DefaultInfo].default_outputs[0],
            out.as_output(),
            "--exec",
            "bin/protoc",
            "--nonempty",
            "include/google/protobuf/descriptor.proto",
        ),
        category = "protoc_unpack",
    )
    return [DefaultInfo(default_output = out)]

protoc_dist_rule = rule(
    impl = _protoc_dist_impl,
    attrs = {
        "archive": attrs.dep(),
        # Unused: kept so the toolchain BUCK file that passes it still loads.
        "busybox": attrs.dep(),
        "_tool": attrs.exec_dep(default = "komira//tools/build/mojo:archive_files"),
    },
)

def _mojo_proto_toolchain_impl(ctx):
    return [
        DefaultInfo(),
        MojoProtoToolchainInfo(
            busybox = ctx.attrs.busybox[DefaultInfo].default_outputs[0],
            protoc = ctx.attrs.protoc[DefaultInfo].default_outputs[0],
            plugin = ctx.attrs.plugin[DefaultInfo].default_outputs[0],
            db_plugin = ctx.attrs.db_plugin[DefaultInfo].default_outputs[0],
            routes_plugin = ctx.attrs.routes_plugin[DefaultInfo].default_outputs[0],
            gen = ctx.attrs._gen[DefaultInfo].default_outputs[0],
        ),
    ]

mojo_proto_toolchain = rule(
    impl = _mojo_proto_toolchain_impl,
    is_toolchain_rule = True,
    attrs = {
        "busybox": attrs.exec_dep(),
        "db_plugin": attrs.exec_dep(),
        "plugin": attrs.exec_dep(),
        "protoc": attrs.exec_dep(),
        "routes_plugin": attrs.exec_dep(),
        "_gen": attrs.exec_dep(default = "komira//tools/build/mojo:proto_gen"),
    },
)

# ---- .proto sources ------------------------------------------------------------

def proto_import_path(where, path, strip_import_prefix, import_prefix):
    """The import path of the `.proto` at `path`: `strip_import_prefix` removed from it, then `import_prefix` joined before it.

    `path` is a file's path in its package, or, for a label, in the outputs
    of the target it names (an `export_file` named by the file's path: that
    path). A file that does not lie under `strip_import_prefix` is refused,
    naming both. The rules call this with each source's `short_path`, and the
    welded form's macro with the path its `srcs` entry names, so the two
    derive the same `<stem>.mojo` names. `where` names the target in the
    message.
    """
    strip = strip_import_prefix.strip("/")
    if strip:
        if not path.startswith(strip + "/"):
            fail("{}: `{}` does not lie under `strip_import_prefix` `{}`; every `.proto` of `srcs` must".format(where, path, strip))
        path = path[len(strip) + 1:]
    prefix = import_prefix.strip("/")
    return prefix + "/" + path if prefix else path

def stage_proto_srcs(ctx, strip_import_prefix = ""):
    """Stage `srcs` at their import paths (proto_import_path): (directory, import paths)."""
    staged = {}
    own_paths = []
    for s in ctx.attrs.srcs:
        path = proto_import_path(ctx.label, s.short_path, strip_import_prefix, ctx.attrs.import_prefix)
        staged[path] = s
        own_paths.append(path)
    return ctx.actions.copied_dir("proto", staged), own_paths

def proto_closure(ctx, tree, own_paths):
    """The staged directories of this target and its proto_deps closure, and the closure's import paths."""
    trees = [tree]
    dep_paths = []
    seen = {}
    for d in ctx.attrs.proto_deps:
        info = d[ProtoSrcsInfo]
        for t in info.trees:
            if t not in seen:
                seen[t] = True
                trees.append(t)
        for p in info.import_paths:
            if p not in seen and p not in own_paths:
                seen[p] = True
                dep_paths.append(p)
    return trees, dep_paths

def _proto_srcs_impl(ctx):
    tree, own_paths = stage_proto_srcs(ctx)
    trees, dep_paths = proto_closure(ctx, tree, own_paths)
    return [
        DefaultInfo(default_output = tree),
        ProtoSrcsInfo(trees = trees, import_paths = own_paths + dep_paths),
    ]

# `.proto` files that other `.proto` files import but no Mojo is generated
# from, for example a file declaring custom options: a `proto_deps` entry
# of the proto rules.
proto_srcs_rule = rule(
    impl = _proto_srcs_impl,
    attrs = {
        "import_prefix": attrs.string(default = ""),
        "proto_deps": attrs.list(attrs.dep(providers = [ProtoSrcsInfo]), default = []),
        "srcs": attrs.list(attrs.source()),
    },
)

# ---- generation and precompile, shared by the two library rules ------------------

def check_proto_import_name(ctx, name):
    if not regex_match("^[A-Za-z_][A-Za-z0-9_]*$", name):
        fail("{}: import name `{}` is not a Mojo identifier; set `import_name`".format(ctx.label, name))

def proto_inputs(ctx, trees, generate):
    """The providers of a generation target's `[inputs]`: a directory of one file, `descriptors.binpb`, the FileDescriptorSet protoc writes of `generate` and what those files import.

    The generated files pin the sha256 of each file's descriptor (tools/build/proto-codegen/src/plugin.rs,
    InputPins), so a test can hold those digests to the `.proto` files of the build it runs in.
    """
    protoc = ctx.attrs.proto_toolchain[MojoProtoToolchainInfo].protoc
    descriptors = ctx.actions.declare_output("input_descriptors.binpb")
    ctx.actions.run(
        cmd_args(
            protoc.project("bin/protoc"),
            cmd_args(trees, format = "--proto_path={}"),
            cmd_args(protoc.project("include"), format = "--proto_path={}"),
            "--include_imports",
            cmd_args(descriptors.as_output(), format = "--descriptor_set_out={}"),
            generate,
        ),
        category = "proto_input_descriptors",
    )
    return [DefaultInfo(default_output = ctx.actions.copied_dir("inputs", {"descriptors.binpb": descriptors}))]

def generate_proto_dir(ctx, plugin, plugin_name, opt, trees, generate, names, import_name):
    """Run protoc with `plugin` over `generate`: the generation half, no compile.

    Writes `gen/<import_name>/`: `__init__.mojo`, exactly `names` (the
    files the plugin must write), none empty, and `_parts` (PARTS_DIR: the
    parts of each of them the plugin split, holding only `.mojo` files; see
    the plugin's `split`). Returns that directory. Reads
    `ctx.attrs.proto_toolchain`. Shared by the proto library rules here and
    by rules that compile the result themselves (tools/build/cloud/gcp.bzl).
    """
    ptc = ctx.attrs.proto_toolchain[MojoProtoToolchainInfo]

    # One directory output: every file of a package must share one
    # directory, and separately declared outputs need not.
    gen_dir = ctx.actions.declare_output("gen/" + import_name, dir = True)
    ctx.actions.run(
        cmd_args(
            ptc.gen,
            ptc.busybox,
            ptc.protoc,
            plugin,
            plugin_name,
            gen_dir.as_output(),
            opt,
            str(len(trees)),
            trees,
            str(len(names)),
            names,
            generate,
        ),
        env = salted(),
        category = plugin_name + "_proto_gen",
    )
    return gen_dir

def _generate_package(ctx, plugin, plugin_name, opt, tree, trees, generate, names):
    """Run protoc with `plugin` over `generate` and precompile the result.

    `names` are the files the plugin must write (without `__init__.mojo`).
    Returns the providers of a generated Mojo package.
    """
    tc = ctx.attrs.toolchain[MojoToolchainInfo]
    import_name = ctx.attrs.import_name or ctx.label.name
    check_proto_import_name(ctx, import_name)
    gen_dir = generate_proto_dir(ctx, plugin, plugin_name, opt, trees, generate, names, import_name)

    # Precompile the generated directory, as mojo_library does.
    deps = mojo_pkg_children(ctx, [d[MojoInfo] for d in ctx.attrs.deps])
    pkg = ctx.actions.declare_output("pkg/" + import_name + ".mojoc")
    dep_closure = ctx.actions.tset(MojoPkgTSet, children = deps)
    ctx.actions.run(
        mojo_precompile_cmd(tc, dep_closure.project_as_args("include"), gen_dir, pkg.as_output()),
        env = salted(),
        category = "mojo_precompile",
    )

    files = {n: gen_dir.project(n) for n in ["__init__.mojo", PARTS_DIR] + names}
    return [
        DefaultInfo(
            default_output = pkg,
            sub_targets = {
                "gen": [DefaultInfo(default_output = gen_dir)],
                "proto": [DefaultInfo(default_output = tree)],
            } | {k: [DefaultInfo(default_output = v)] for k, v in files.items()},
        ),
        MojoInfo(
            direct = sorted([d[MojoInfo].import_name for d in ctx.attrs.deps]),
            import_name = import_name,
            # Declares no `dlopen` of its own; its dependencies' are its closure's.
            opens = merge_opens(import_name, [], [d[MojoInfo].opens for d in ctx.attrs.deps]),
            pkgs = ctx.actions.tset(MojoPkgTSet, value = pkg, children = deps),
            pkgs_def = MojoPkgTSet,
            system_libs = dep_system_libs(ctx.attrs.deps),
        ),
    ]

def proto_stem(ctx, path):
    b = path.rsplit("/", 1)[-1]
    if not b.endswith(".proto"):
        fail("{}: `{}` is not a .proto file".format(ctx.label, path))
    return b[:-len(".proto")]

_COMMON_ATTRS = {
    # Mojo libraries the generated code imports (its runtime).
    "deps": attrs.list(attrs.dep(providers = [MojoInfo]), default = []),
    # The Mojo package name; default: the target name.
    "import_name": attrs.option(attrs.string(), default = None),
    "import_prefix": attrs.string(default = ""),
    # The plugin's `package_prefix`; default: the import name.
    "package_name": attrs.option(attrs.string(), default = None),
    # Targets (mojo_proto_library, proto_srcs) whose .proto files these import.
    "proto_deps": attrs.list(attrs.dep(providers = [ProtoSrcsInfo]), default = []),
    "proto_toolchain": attrs.toolchain_dep(default = "toolchains//:mojo_proto", providers = [MojoProtoToolchainInfo]),
    "srcs": attrs.list(attrs.source()),
    "toolchain": attrs.toolchain_dep(default = "toolchains//:mojo", providers = [MojoToolchainInfo]),
}

# ---- module names, shared with mojo_gcp_client -------------------------------------

# protoc-gen-mojo's list separator (tools/build/proto-codegen/src/lib.rs,
# LIST_SEPARATOR): the items of a list-valued plugin option are joined with it.
PLUGIN_LIST_SEPARATOR = "+"

_MODULE_NAME = "^[A-Za-z_][A-Za-z0-9_]*$"

# Mojo keywords: an identifier no import can name. The plugin refuses the
# same list (proto-codegen's mojo_names.rs `KEYWORDS`); this one reports it
# at analysis, against the target's own attribute.
_MOJO_KEYWORDS = [
    "alias", "and", "as",
    "assert",
    "async", "await", "break",
    "case",
    "class",
    "comptime", "continue",
    "def", "del", "elif", "else",
    "enum",
    "except", "False", "fieldwise_init",
    "finally", "fn", "for", "from", "global",
    "guard",
    "if", "import", "in", "is",
    "lambda",
    "match",
    "mut", "None", "nonlocal", "not", "or", "out", "owned", "pass",
    "raise", "raises", "read", "ref", "return", "self", "struct", "trait",
    "True", "try",
    "union",
    "var", "while", "with", "yield",
    "imm", "deinit",
]

def _is_module_name(m):
    return regex_match(_MODULE_NAME, m) and m not in _MOJO_KEYWORDS

def check_module_names(ctx, generate, module_names, reserved):
    """Refuse a `module_names` (import path -> module) the generated package cannot hold.

    Refused: an entry for a file not in `generate` (it would rename nothing),
    a module that is not a Mojo module name or is one of `reserved` (the
    names the package's own files take, `__init__` among them), a path the
    plugin option cannot carry, and a generated file whose stem is not a
    module name and that no entry renames. mojo_proto_library and
    mojo_gcp_client (tools/build/cloud/gcp.bzl) both call it.
    """
    for p, m in module_names.items():
        if p not in generate:
            fail("{}: `module_names` names `{}`, which this target does not generate".format(ctx.label, p))
        if not _is_module_name(m) or m in reserved:
            fail("{}: `module_names` gives `{}` the module `{}`, which is not a Mojo module name the generated package can hold".format(ctx.label, p, m))
        if PLUGIN_LIST_SEPARATOR in p or "," in p or ":" in p:
            fail("{}: `module_names` path `{}` holds `{}`, `,` or `:`, which the plugin option cannot carry".format(ctx.label, p, PLUGIN_LIST_SEPARATOR))
    for p in generate:
        if p in module_names:
            continue
        stem = p.rsplit("/", 1)[-1][:-len(".proto")]
        if not _is_module_name(stem):
            fail("{}: `{}` would be generated as module `{}`, which is not a Mojo module name: give it one in `module_names`".format(ctx.label, p, stem))

def module_names_opt(module_names):
    """The plugin option `module_names=<path>:<module>+...`, the entries in path order."""
    return "module_names=" + PLUGIN_LIST_SEPARATOR.join(["{}:{}".format(p, m) for p, m in sorted(module_names.items())])

# ---- mojo_proto_library --------------------------------------------------------

def select_generated(ctx, own_paths, dep_paths, module_names = {}):
    """The import paths to generate code for, and the `<stem>.mojo` each writes.

    `own_paths`, then the files `ctx.attrs.bundle_proto_deps` and
    `ctx.attrs.bundle_only` select from the proto_deps closure `dep_paths`.
    A file named in `module_names` (import path -> module) writes
    `<module>.mojo` instead of its stem's (the plugin's `module_names`).
    """
    bundled = []
    if ctx.attrs.bundle_only:
        if not ctx.attrs.bundle_proto_deps:
            fail("{}: `bundle_only` selects files of the bundled closure; set `bundle_proto_deps = True`".format(ctx.label))
        for p in ctx.attrs.bundle_only:
            if p not in dep_paths:
                fail("{}: `bundle_only` names `{}`, which is not a .proto of the proto_deps closure: {}".format(
                    ctx.label,
                    p,
                    ", ".join(dep_paths) or "(empty)",
                ))
            if p in bundled:
                fail("{}: `bundle_only` names `{}` twice".format(ctx.label, p))
            bundled.append(p)
    elif ctx.attrs.bundle_proto_deps:
        bundled = dep_paths
    generate = own_paths + bundled

    # One `<stem>.mojo` per `.proto`, the directory dropped (the plugin's
    # output is flat).
    names = []
    for p in generate:
        name = module_names.get(p, proto_stem(ctx, p)) + ".mojo"
        if name in names:
            fail("{}: two .proto files generate `{}`; the generated package is flat".format(ctx.label, name))
        names.append(name)
    return generate, names

def _select_mojo(ctx):
    """What protoc-gen-mojo generates for a mojo_proto_library (either form), checked: (tree, trees, own paths, dep paths, generate, names, option string)."""
    tree, own_paths = stage_proto_srcs(ctx, ctx.attrs.strip_import_prefix)
    trees, dep_paths = proto_closure(ctx, tree, own_paths)
    module_names = ctx.attrs.module_names
    generate, names = select_generated(ctx, own_paths, dep_paths, module_names)
    check_module_names(ctx, generate, module_names, ["__init__", PARTS_DIR])

    # An option is passed only when set, so a library that sets neither keeps
    # the command line, and so the action digest, it had before they existed.
    opt = [
        "default_wire=" + ctx.attrs.default_wire,
        "default_protocol=" + ctx.attrs.default_protocol,
        "package_prefix=" + (ctx.attrs.package_name or ctx.attrs.import_name or ctx.label.name),
    ]
    if ctx.attrs.messages_only:
        opt.append("messages_only=true")
    if ctx.attrs.one_declaration_per_file:
        opt.append("one_declaration_per_file=true")
    if module_names:
        opt.append(module_names_opt(module_names))
    return tree, trees, own_paths, dep_paths, generate, names, ",".join(opt)

def _mojo_proto_library_impl(ctx):
    ptc = ctx.attrs.proto_toolchain[MojoProtoToolchainInfo]
    tree, trees, own_paths, dep_paths, generate, names, opt = _select_mojo(ctx)
    return _generate_package(ctx, ptc.plugin, "mojo", opt, tree, trees, generate, names) + [
        ProtoSrcsInfo(trees = trees, import_paths = own_paths + dep_paths),
    ]

# The attributes of protoc-gen-mojo's options and of where the `.proto` files
# are, which both forms of mojo_proto_library take.
_MOJO_ATTRS = {
    # Generate code for the proto_deps closure into this package too.
    "bundle_proto_deps": attrs.bool(default = False),
    # With bundle_proto_deps: generate only these files of the closure
    # (import paths), not all of it.
    "bundle_only": attrs.list(attrs.string(), default = []),
    # Plugin options.
    "default_protocol": attrs.string(default = "connect"),
    "default_wire": attrs.string(default = "proto"),
    # The messages only, no service client (the plugin's `messages_only`).
    "messages_only": attrs.bool(default = False),
    # Import path -> the module that file is generated as (check_module_names).
    "module_names": attrs.dict(attrs.string(), attrs.string(), default = {}),
    # Write each module as a facade and two files per declaration, whatever its size, so that
    # changes of different declarations change different files (README.md,
    # "Generated files under 1000 lines").
    "one_declaration_per_file": attrs.bool(default = False),
    # A leading directory removed from each source's path (proto_import_path).
    "strip_import_prefix": attrs.string(default = ""),
}

mojo_proto_library_rule = rule(
    impl = _mojo_proto_library_impl,
    attrs = _COMMON_ATTRS | _MOJO_ATTRS,
)

# ---- mojo_proto_library with test_srcs: the welded form ------------------------
#
# `mojo_proto_library(name, ..., test_srcs = [...])` is two targets, the shape
# gcp_client (tools/build/cloud/gcp.bzl) already uses:
#
#   * `<name>_gen`: the generation half only (protoc + protoc-gen-mojo writing
#     `gen/<import name>/`), nothing compiled. It carries the ProtoSrcsInfo, so
#     another proto library that imports these `.proto` files names
#     `:<name>_gen` in its `proto_deps`.
#   * `<name>`: an ordinary `mojo_library` over those files, so its
#     `test_srcs` gate its `.mojoc` exactly as a hand-written library's do: the
#     package cannot be built unless every test passes.
#
# Without `test_srcs` the call is the single mojo_proto_library rule above,
# unless tools/build/gen/built.bzl lists the library: the checks of every such
# library read the two targets, so it is the two with no tests. Bundling (`bundle_proto_deps`, `bundle_only`)
# is not supported in the welded form yet and is refused at load time, naming
# the gap, rather than silently generating a different file set.

def _mojo_proto_gen_impl(ctx):
    ptc = ctx.attrs.proto_toolchain[MojoProtoToolchainInfo]
    import_name = ctx.attrs.import_name
    check_proto_import_name(ctx, import_name)
    tree, trees, own_paths, dep_paths, generate, names, opt = _select_mojo(ctx)

    # The macro of a library built from this output named the library's
    # sources before analysis, from the same paths; hold it to what is
    # generated so the two can never disagree. A library of committed sources
    # has none: `<name>_fresh` holds its directory to what is generated.
    if ctx.attrs.expected != None and sorted(names) != sorted(ctx.attrs.expected):
        fail("{}: the welded library names {} but the generation writes {}".format(
            ctx.label,
            ", ".join(sorted(ctx.attrs.expected)),
            ", ".join(sorted(names)),
        ))
    gen_dir = generate_proto_dir(ctx, ptc.plugin, "mojo", opt, trees, generate, names, import_name)
    files = ["__init__.mojo", PARTS_DIR] + names
    return [
        DefaultInfo(
            default_output = gen_dir,
            sub_targets = {
                              "inputs": proto_inputs(ctx, trees, generate),
                              "proto": [DefaultInfo(default_output = tree)],
                          } |
                          {f: [DefaultInfo(default_output = gen_dir.project(f))] for f in files},
        ),
        ProtoSrcsInfo(trees = trees, import_paths = own_paths + dep_paths),
    ]

_mojo_proto_gen = rule(
    impl = _mojo_proto_gen_impl,
    # `bundle_only` and `bundle_proto_deps` are empty for a library built from
    # this output (its macro refuses bundling); select_generated reads them.
    attrs = _MOJO_ATTRS | {
        # The `<stem>.mojo` names the macro gave the library built from this
        # output; none for a library of committed sources.
        "expected": attrs.option(attrs.list(attrs.string()), default = None),
        "import_name": attrs.string(),
        "import_prefix": attrs.string(default = ""),
        "package_name": attrs.option(attrs.string(), default = None),
        "proto_deps": attrs.list(attrs.dep(providers = [ProtoSrcsInfo]), default = []),
        "proto_toolchain": attrs.toolchain_dep(default = "toolchains//:mojo_proto", providers = [MojoProtoToolchainInfo]),
        "srcs": attrs.list(attrs.source()),
    },
)

# Every other keyword is refused in the welded form rather than dropped.
_WELDED_KWARGS = [
    "default_protocol",
    "default_wire",
    "deps",
    "import_name",
    "import_prefix",
    "messages_only",
    "module_names",
    "one_declaration_per_file",
    "package_name",
    "proto_deps",
    "readme",
    "strip_import_prefix",
    "visibility",
]

# What a library of committed sources takes beside `_WELDED_KWARGS`: bundling,
# since `<name>_fresh` holds the generated set to the committed one.
_COMMITTED_KWARGS = _WELDED_KWARGS + ["bundle_only", "bundle_proto_deps"]

def _src_path(name, s):
    """The path of the `.proto` a `srcs` entry names, as the macro sees it: a source path, or a label's target name (an `export_file` named by the file's path in its package)."""
    if not s.endswith(".proto"):
        fail("//{}:{}: `srcs` takes `.proto` files, by their path in the package or by a label of another package's file named by its path, not `{}`".format(native.package_name(), name, s))
    return s.rsplit(":", 1)[-1] if ":" in s else s

def _gen_kwargs(kwargs):
    """The keywords `<name>_gen` takes from either welded form's call, defaults as the rule's."""
    return {
        "default_protocol": kwargs.get("default_protocol", "connect"),
        "default_wire": kwargs.get("default_wire", "proto"),
        "import_prefix": kwargs.get("import_prefix", ""),
        "messages_only": kwargs.get("messages_only", False),
        "module_names": kwargs.get("module_names", {}),
        "one_declaration_per_file": kwargs.get("one_declaration_per_file", False),
        "package_name": kwargs.get("package_name"),
        "proto_deps": kwargs.get("proto_deps", []),
        "strip_import_prefix": kwargs.get("strip_import_prefix", ""),
    }

def _committed_proto_library(name, srcs, state, test_srcs, test_data, test_env, kwargs):
    """A mojo_proto_library whose generated sources are committed (tools/build/gen/defs.bzl): `<name>_gen`, `<name>_fresh` and the library."""
    for k in kwargs:
        if k not in _COMMITTED_KWARGS:
            fail("//{}:{}: `{}` is not taken by a library of committed sources; it takes {}".format(native.package_name(), name, k, ", ".join(_COMMITTED_KWARGS)))
    for s in srcs:
        _src_path(name, s)
    gen = name + "_gen"
    vis = {"visibility": kwargs["visibility"]} if kwargs.get("visibility") != None else {}
    _mojo_proto_gen(
        name = gen,
        srcs = srcs,
        bundle_only = kwargs.get("bundle_only", []),
        bundle_proto_deps = kwargs.get("bundle_proto_deps", False),
        import_name = kwargs.get("import_name") or name,
        **(_gen_kwargs(kwargs) | vis)
    )
    declare_fresh(name, ":" + gen, state, kwargs.get("visibility"))
    committed = committed_sources(state)
    if not committed:
        declare_uncommitted(name, ":" + gen, state, kwargs.get("visibility"))
        return
    lib = {}
    if test_data != None:
        lib["test_data"] = test_data
    if test_env != None:
        lib["test_env"] = test_env
    if "readme" in kwargs:
        lib["readme"] = kwargs["readme"]
    mojo_library(
        name = name,
        srcs = committed,
        deps = kwargs.get("deps", []),
        fresh_gate = ":" + name + "_fresh",
        import_name = kwargs.get("import_name"),
        test_srcs = test_srcs,
        **(vis | lib)
    )

def _mojo_proto_library(
        name,
        srcs,
        test_srcs = [],
        test_data = None,
        test_env = None,
        **kwargs):
    # The committed directory is named like the module when the library is a mopm package's
    # `[targets] lib` (see the docstring): the directory a library built from the generator must not commit.
    by_import = kwargs.pop("dir_is_import_name", False)
    state = generated_state(name, (kwargs.get("import_name") or name) if by_import else name)
    if state.committed:
        _committed_proto_library(name, srcs, state, test_srcs, test_data, test_env, kwargs)
        return

    if not test_srcs:
        if test_data or test_env:
            fail("//{}:{}: `test_data` / `test_env` without `test_srcs`".format(native.package_name(), name))
        # A library of built.bzl is the two targets below whatever its tests (the docstring).
        if state.target not in BUILT:
            mojo_proto_library_rule(name = name, srcs = srcs, **kwargs)
            return
    if kwargs.get("bundle_proto_deps") or kwargs.get("bundle_only"):
        fail("//{}:{}: `test_srcs` with `bundle_proto_deps` / `bundle_only` is not supported yet; the welded form generates only this target's own `srcs`".format(native.package_name(), name))
    for k in kwargs:
        if k not in _WELDED_KWARGS:
            fail("//{}:{}: `{}` is not taken by the welded form (`test_srcs` set); it takes {}".format(native.package_name(), name, k, ", ".join(_WELDED_KWARGS)))
    import_name = kwargs.get("import_name") or name

    # The library's `<module>.mojo` names, derived as the generation derives
    # them (proto_import_path, then `module_names`); `expected` holds the two
    # equal. A source outside `strip_import_prefix` is left out here rather
    # than refused at load: `<name>_gen` refuses it at analysis, naming it,
    # so the rest of the BUCK file still loads.
    where = "//{}:{}".format(native.package_name(), name)
    strip = kwargs.get("strip_import_prefix", "").strip("/")
    module_names = kwargs.get("module_names", {})
    modules = []
    for s in srcs:
        path = _src_path(name, s)
        if strip and not path.startswith(strip + "/"):
            continue
        path = proto_import_path(where, path, strip, kwargs.get("import_prefix", ""))
        modules.append(module_names.get(path, path.rsplit("/", 1)[-1][:-len(".proto")]) + ".mojo")
    gen = name + "_gen"
    vis = {"visibility": kwargs["visibility"]} if kwargs.get("visibility") != None else {}
    _mojo_proto_gen(
        name = gen,
        srcs = srcs,
        expected = modules,
        import_name = import_name,
        **(_gen_kwargs(kwargs) | vis)
    )
    lib = {}
    if test_data != None:
        lib["test_data"] = test_data
    if test_env != None:
        lib["test_env"] = test_env
    if "readme" in kwargs:
        lib["readme"] = kwargs["readme"]
    mojo_library(
        name = name,
        srcs = [":{}[__init__.mojo]".format(gen), ":{}[{}]".format(gen, PARTS_DIR)] + [":{}[{}]".format(gen, m) for m in modules],
        deps = kwargs.get("deps", []),
        gen = ":" + gen,
        import_name = kwargs.get("import_name"),
        test_srcs = test_srcs,
        **(vis | lib)
    )

# ---- mojo_db_proto_library -----------------------------------------------------
#
# Two targets, as the welded mojo_proto_library: `<name>_gen` (generation only)
# and `<name>`, a mojo_library over the generated files (or over the committed
# ones: tools/build/gen/defs.bzl).

def _db_checked(ctx):
    """The staged inputs of a db proto library, after its checks: (toolchain, tree, trees, own paths)."""
    ptc = ctx.attrs.proto_toolchain[MojoProtoToolchainInfo]
    tree, own_paths = stage_proto_srcs(ctx)
    trees, _dep_paths = proto_closure(ctx, tree, own_paths)

    # protoc-gen-mojo-db writes `<stem>_db.mojo` only for a .proto declaring
    # a `(komira.db.table)` message, so the outputs are stated, not derived.
    if not ctx.attrs.outs:
        fail("{}: `outs` must list the `<stem>_db.mojo` files, one per .proto of `srcs` that declares a table".format(ctx.label))
    stems = [proto_stem(ctx, p) for p in own_paths]
    seen = {}
    for o in ctx.attrs.outs:
        if "/" in o or not o.endswith("_db.mojo") or o[:-len("_db.mojo")] not in stems:
            fail("{}: `outs` entry `{}` is not `<stem>_db.mojo` for a .proto of `srcs` ({})".format(
                ctx.label,
                o,
                ", ".join([s + ".proto" for s in stems]),
            ))
        if o in seen:
            fail("{}: `outs` lists `{}` twice".format(ctx.label, o))
        seen[o] = True
    return ptc, tree, trees, own_paths

# The generation half of a db proto library: protoc-gen-mojo-db writes
# `gen/<import name>/`, nothing is compiled.
def _mojo_db_gen_impl(ctx):
    ptc, tree, trees, own_paths = _db_checked(ctx)
    check_proto_import_name(ctx, ctx.attrs.import_name)
    opt = "package_prefix=" + (ctx.attrs.package_name or ctx.attrs.import_name)
    gen_dir = generate_proto_dir(ctx, ptc.db_plugin, "mojo_db", opt, trees, own_paths, ctx.attrs.outs, ctx.attrs.import_name)
    files = ["__init__.mojo", PARTS_DIR] + ctx.attrs.outs
    return [DefaultInfo(
        default_output = gen_dir,
        sub_targets = {
                          "inputs": proto_inputs(ctx, trees, own_paths),
                          "proto": [DefaultInfo(default_output = tree)],
                      } |
                      {f: [DefaultInfo(default_output = gen_dir.project(f))] for f in files},
    )]

_mojo_db_gen = rule(
    impl = _mojo_db_gen_impl,
    attrs = {
        "import_name": attrs.string(),
        "import_prefix": attrs.string(default = ""),
        "outs": attrs.list(attrs.string()),
        "package_name": attrs.option(attrs.string(), default = None),
        "proto_deps": attrs.list(attrs.dep(providers = [ProtoSrcsInfo]), default = []),
        "proto_toolchain": attrs.toolchain_dep(default = "toolchains//:mojo_proto", providers = [MojoProtoToolchainInfo]),
        "srcs": attrs.list(attrs.source()),
    },
)

# What a db proto library takes beside `srcs` and `outs`.
_DB_KWARGS = ["deps", "import_name", "import_prefix", "package_name", "proto_deps", "visibility"]

def _mojo_db_proto_library(name, srcs, outs, **kwargs):
    for k in kwargs:
        if k not in _DB_KWARGS:
            fail("//{}:{}: `{}` is not taken by a mojo_db_proto_library; it takes {}".format(native.package_name(), name, k, ", ".join(_DB_KWARGS)))
    state = generated_state(name)
    import_name = kwargs.get("import_name")
    visibility = kwargs.get("visibility")
    vis = {"visibility": visibility} if visibility != None else {}
    gen = name + "_gen"
    _mojo_db_gen(
        name = gen,
        srcs = srcs,
        outs = outs,
        import_name = import_name or name,
        import_prefix = kwargs.get("import_prefix", ""),
        package_name = kwargs.get("package_name"),
        proto_deps = kwargs.get("proto_deps", []),
        **vis
    )
    if state.committed:
        declare_fresh(name, ":" + gen, state, visibility)
        committed = committed_sources(state)
        if not committed:
            declare_uncommitted(name, ":" + gen, state, visibility)
            return
        lib = {"fresh_gate": ":" + name + "_fresh", "srcs": committed}
    else:
        lib = {
            "gen": ":" + gen,
            "srcs": [":{}[{}]".format(gen, f) for f in ["__init__.mojo", PARTS_DIR] + outs],
        }

    # No test and no README of its own: its package is gated by the tests of
    # the packages that use it (and by `<name>_fresh`, when its sources are
    # committed).
    mojo_library(
        name = name,
        deps = kwargs.get("deps", []),
        import_name = import_name,
        conda = False,
        readme = False,
        **(lib | vis)
    )

# ---- mojo_routes_proto_library -------------------------------------------------
#
# `mojo_routes_proto_library(name, srcs, outs, messages, deps, ...)`: the HTTP
# side of the services `srcs` declare, from their RPCs' `(google.api.http)`
# rules. protoc-gen-mojo-routes (tools/build/proto-codegen/src/routes/) writes
# `<stem>_routes.mojo` for each `.proto` of `srcs` that declares a service: per
# service a handler trait, a http_server `Router` table and a
# `RequestDispatcher`. `outs` states those files, as mojo_db_proto_library's
# does. The request and response messages come from `messages`, the Mojo
# proto library generated from the same `.proto` files or from the files they
# import: its import name is the plugin's `package_prefix`, and it is added
# to `deps`. `proto_deps` must let protoc resolve every import (`messages`'s
# own `.proto` files and google/api/annotations.proto included).
#
# Two targets, as the welded mojo_proto_library: `<name>_gen` (generation
# only) and `<name>`, a mojo_library over the generated files, so `test_srcs`
# gate the package exactly as a hand-written library's do.

_ROUTES_SUFFIX = "_routes.mojo"

def _mojo_routes_gen_impl(ctx):
    ptc = ctx.attrs.proto_toolchain[MojoProtoToolchainInfo]
    check_proto_import_name(ctx, ctx.attrs.import_name)
    tree, own_paths = stage_proto_srcs(ctx)
    trees, _dep_paths = proto_closure(ctx, tree, own_paths)
    if not ctx.attrs.outs:
        fail("{}: `outs` must list the `<stem>{}` files, one per .proto of `srcs` that declares a service".format(ctx.label, _ROUTES_SUFFIX))
    stems = [proto_stem(ctx, p) for p in own_paths]
    seen = {}
    for o in ctx.attrs.outs:
        if "/" in o or not o.endswith(_ROUTES_SUFFIX) or o[:-len(_ROUTES_SUFFIX)] not in stems:
            fail("{}: `outs` entry `{}` is not `<stem>{}` for a .proto of `srcs` ({})".format(
                ctx.label,
                o,
                _ROUTES_SUFFIX,
                ", ".join([s + ".proto" for s in stems]),
            ))
        if o in seen:
            fail("{}: `outs` lists `{}` twice".format(ctx.label, o))
        seen[o] = True
    opt = "package_prefix=" + ctx.attrs.messages[MojoInfo].import_name
    gen_dir = generate_proto_dir(ctx, ptc.routes_plugin, "mojo_routes", opt, trees, own_paths, ctx.attrs.outs, ctx.attrs.import_name)
    files = ["__init__.mojo", PARTS_DIR] + ctx.attrs.outs
    return [DefaultInfo(
        default_output = gen_dir,
        sub_targets = {"proto": [DefaultInfo(default_output = tree)]} |
                      {f: [DefaultInfo(default_output = gen_dir.project(f))] for f in files},
    )]

_mojo_routes_gen = rule(
    impl = _mojo_routes_gen_impl,
    attrs = {
        "import_name": attrs.string(),
        "import_prefix": attrs.string(default = ""),
        # The Mojo proto library holding the request and response messages.
        "messages": attrs.dep(providers = [MojoInfo]),
        "outs": attrs.list(attrs.string()),
        "proto_deps": attrs.list(attrs.dep(providers = [ProtoSrcsInfo]), default = []),
        "proto_toolchain": attrs.toolchain_dep(default = "toolchains//:mojo_proto", providers = [MojoProtoToolchainInfo]),
        "srcs": attrs.list(attrs.source()),
    },
)

def _mojo_routes_proto_library(
        name,
        srcs,
        outs,
        messages,
        deps = [],
        proto_deps = [],
        import_name = None,
        import_prefix = "",
        test_srcs = [],
        test_data = None,
        test_env = None,
        visibility = None):
    if messages in deps:
        fail("//{}:{}: `messages` is added to `deps`; do not list it there too".format(native.package_name(), name))
    gen = name + "_gen"
    vis = {"visibility": visibility} if visibility != None else {}
    _mojo_routes_gen(
        name = gen,
        srcs = srcs,
        outs = outs,
        messages = messages,
        import_name = import_name or name,
        import_prefix = import_prefix,
        proto_deps = proto_deps,
        **vis
    )
    lib = {}
    if test_data != None:
        lib["test_data"] = test_data
    if test_env != None:
        lib["test_env"] = test_env
    mojo_library(
        name = name,
        srcs = [":{}[__init__.mojo]".format(gen), ":{}[{}]".format(gen, PARTS_DIR)] + [":{}[{}]".format(gen, o) for o in outs],
        deps = deps + [messages],
        gen = ":" + gen,
        import_name = import_name,
        test_srcs = test_srcs,
        **(vis | lib)
    )

# Each rule and macro a BUCK file calls declares its package's doc_tree
# (tools/build/lint/doc_tree.bzl), so no BUCK file names one.
mojo_db_proto_library = declares_docs(_mojo_db_proto_library)
mojo_proto_library = declares_docs(_mojo_proto_library)
mojo_routes_proto_library = declares_docs(_mojo_routes_proto_library)
proto_srcs = declares_docs(proto_srcs_rule)
protoc_dist = declares_docs(protoc_dist_rule)
