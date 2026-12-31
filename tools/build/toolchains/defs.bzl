"""The Mojo, C/C++, Rust and protobuf toolchains, declared in the `toolchains` cell of whichever repository is at the project root.

The Mojo rules take their toolchain from `toolchains//:mojo`, the prelude's
convention: the `toolchains` cell belongs to the root repository, so a
repository using komira as a cell can override any toolchain attribute. A
standalone komira checkout declares them in tools/build/cells/toolchains/BUCK;
a repository using komira as a cell copies that file
(tools/build/consumer.buckconfig).

Each toolchain states the OS and CPU its actions run on
(`exec_compatible_with`), which picks the one execution platform of that OS.
It states nothing else about the worker: which machine of a remote service
runs an action is the service's choice.
"""

load("@komira//tools/build/platforms:defs.bzl", "LINUX_X86_64")
load("@komira//tools/build/platforms:isa_variants.bzl", "extra_variants", "floor_variant", "variant_label_name")
load("@komira//tools/build/platforms:table.bzl", "row", "static_setting_name")

load("@komira//tools/build/mojo:cxx.bzl", "no_python_bootstrap_toolchain", "zig_cxx_toolchain")
load("@komira//tools/build/mojo:proto.bzl", "mojo_proto_toolchain")
load("@komira//tools/build/mojo:toolchain.bzl", "mojo_toolchain")
load("@komira//tools/build/rust:defs.bzl", "rust_toolchain")

_TOOLCHAINS = "komira//tools/build/toolchains:"
_TOOLCHAINS_RUST = "komira//tools/build/toolchains/rust:"

MOJO_TOOLCHAIN_ATTRS = dict(
    busybox = _TOOLCHAINS + "busybox",
    cc_target = row("linux-x86_64")["zig_triple"],
    compiler = _TOOLCHAINS + "mojo_compiler",
    runtime = _TOOLCHAINS + "mojo_runtime",
    # Every compile targets this CPU, whatever worker runs it. x86-64-v3
    # (AVX2, BMI2, FMA): built binaries and gated tests need a worker, and a
    # deployment host, that implements it.
    target_cpu = row("linux-x86_64")["target_cpu"],
    zig = _TOOLCHAINS + "zig",
)

# What a linux x86_64 toolchain compiles for, and where its actions run: a
# target for any other platform that reaches it is incompatible rather than
# built for the wrong one.
_LINUX_X86_64 = LINUX_X86_64

def compiler_override_refusal(overrides):
    """Why the `komira_mojo_toolchains` overrides `overrides` are refused, or None: an override of
    `compiler` without `mojo_version`, `mojo_sha256` and `mojo_url`, the pin of the package it unpacks,
    would leave the table's compiler in every program's SBOM (tools/build/mojo/sbom.bzl).
    tests//functional/mojo_sbom (cases.bzl) holds it to its cases."""
    if "compiler" not in overrides:
        return None
    unset = [k for k in ("mojo_sha256", "mojo_url", "mojo_version") if k not in overrides]
    if not unset:
        return None
    return "komira_mojo_toolchains: `compiler` is overridden without {}: the SBOM of every program would name the table's compiler".format(", ".join(unset))

def komira_mojo_toolchains(darwin = "komira//tools/build/toolchains/darwin:mojo", **overrides):
    """Declare `:mojo` in the calling package.

    Each keyword in `overrides` replaces the `mojo_toolchain` attribute of that
    name (see MOJO_TOOLCHAIN_ATTRS), e.g. `compiler = ...` to pin a different
    compiler for every Mojo target of the repository. They apply to the linux
    x86_64 toolchain; `darwin` names the toolchain `:mojo` selects for a macOS
    target platform. An override of `compiler` sets `mojo_version`,
    `mojo_sha256` and `mojo_url` with it, the pin of the package it unpacks,
    which every program's SBOM names (tools/build/mojo/sbom.bzl).
    """
    refusal = compiler_override_refusal(overrides)
    if refusal:
        fail(refusal)
    attrs = dict(MOJO_TOOLCHAIN_ATTRS)
    attrs.update(overrides)

    # The toolchain of mojo_library, mojo_binary and mojo_test, chosen by the
    # target platform's os. A target platform with neither os fails to
    # configure.
    native.toolchain_alias(
        name = "mojo",
        actual = select({
            "prelude//os/constraints:linux": ":mojo_linux_x86_64",
            "prelude//os/constraints:macos": darwin,
        }),
        visibility = ["PUBLIC"],
    )

    # linux x86_64: compiles, gated tests and run checks.
    mojo_toolchain(
        name = "mojo_linux_x86_64",
        target_compatible_with = _LINUX_X86_64,  # komira-limit:mojo-toolchain-x86-64
        exec_compatible_with = _LINUX_X86_64,
        visibility = ["PUBLIC"],
        **attrs
    )

    # One more linux x86_64 toolchain per CPU level libkomira also ships at
    # (`isa_variants` of the row, tools/build/platforms/isa_variants.bzl):
    # `:mojo_linux_x86_64_<level>`, the same toolchain with that level's CPU.
    # Only a target that names it in `toolchain` builds with it (each variant's
    # link of libkomira, src/so/BUCK); every other target, and every `.mojoc`
    # the link reads, stays on `:mojo`.
    # The table refuses an extra variant with `target_features` (variant_refusals), so its CPU is
    # all a level's toolchain sets.
    for v in extra_variants(row("linux-x86_64")):
        mojo_toolchain(
            name = "mojo_linux_x86_64_" + variant_label_name(v),
            target_compatible_with = _LINUX_X86_64,  # komira-limit:mojo-toolchain-x86-64
            exec_compatible_with = _LINUX_X86_64,
            visibility = ["PUBLIC"],
            **(attrs | {"target_cpu": v["target_cpu"]})
        )

def variant_toolchain(v):
    """The Mojo toolchain a link of variant `v` of the linux-x86_64 row's `isa_variants` names in `toolchain`.

    The row's own build is `toolchains//:mojo_linux_x86_64`, the toolchain `:mojo`
    selects there; another level is the toolchain of that level that
    komira_mojo_toolchains declares. Linux x86_64 is the one row with more than
    one variant, and the only one komira_mojo_toolchains declares levels for.
    """
    if v in extra_variants(row("linux-x86_64")):
        return "toolchains//:mojo_linux_x86_64_" + variant_label_name(v)
    return "toolchains//:mojo_linux_x86_64"

CXX_TOOLCHAIN_ATTRS = dict(
    busybox = _TOOLCHAINS + "busybox",
    launcher = _TOOLCHAINS + "zig_cc_launcher",
    # The same target as the Mojo link steps, so C objects link into Mojo
    # binaries. The CPU is the row's floor variant (x86-64-v2), not the Mojo
    # `target_cpu`: the C a Mojo link embeds, libkomira's C archives among it,
    # is in every variant, so C must run on the lowest CPU the row ships for.
    # The closure of a static program (tools/build/mojo/static.bzl) compiles for the row's musl
    # triple instead, at the same CPU.
    static_target = row("linux-x86_64")["static_zig_triple"],
    target = MOJO_TOOLCHAIN_ATTRS["cc_target"],
    target_cpu = floor_variant(row("linux-x86_64"))["target_cpu"],
    zig = _TOOLCHAINS + "zig",
)

def komira_cxx_toolchains(**overrides):
    """Declare `:cxx`, `:cxx_no_default_deps` and `:python_bootstrap` in the calling package.

    The prelude's `cxx_library` looks its toolchain up as `toolchains//:cxx`,
    and configures a tool that needs `toolchains//:python_bootstrap`. This
    declares both: a C/C++ toolchain on zig's clang, and a Python bootstrap
    toolchain that refuses when run (workers have no Python; nothing komira
    builds runs it), plus `:cxx_no_default_deps`, an alias of `:cxx` that
    unconfigured queries need (see below). A repository that already has its
    own `:cxx` does not call this, and declares its own `:cxx_no_default_deps`.
    Each keyword in `overrides` replaces the `zig_cxx_toolchain` attribute of
    that name (see CXX_TOOLCHAIN_ATTRS).
    """
    attrs = dict(CXX_TOOLCHAIN_ATTRS)
    attrs.update(overrides)
    zig_cxx_toolchain(
        name = "cxx",
        # macOS arm64 is the platform that has both constraints (`is_macos_arm64`): the pinned
        # zig, running on the linux execution platform, compiles and archives C for it
        # (`macos`), and links nothing. A platform that is macOS on another CPU, or arm64 on
        # another OS, matches neither key and stays incompatible. Every other platform
        # builds for linux x86_64 only (see _LINUX_X86_64).
        macos = select({
            _TOOLCHAINS + "is_macos_arm64": True,
            "DEFAULT": False,
        }),
        # The closure of a static program: linux x86_64 with the prelude's `abi` at musl, which
        # only the transition of tools/build/mojo/static.bzl sets (`STATIC_ABI` of the platform
        # table). Every other configuration keeps the glibc `target`.
        static = select({
            _TOOLCHAINS + static_setting_name("linux-x86_64"): True,
            "DEFAULT": False,
        }),
        target_compatible_with = select({  # komira-limit:cxx-toolchain-x86-64
            _TOOLCHAINS + "is_macos_arm64": [],
            "DEFAULT": _LINUX_X86_64,
        }),
        exec_compatible_with = _LINUX_X86_64,
        visibility = ["PUBLIC"],
        **attrs
    )
    # The prelude's C/C++ rules take their toolchain from a select whose
    # other branch, never taken in a configured graph, is
    # `toolchains//:cxx_no_default_deps` (prelude/decls/toolchains_common.bzl,
    # `_cxx_toolchain`): the C/C++ toolchain without the default deps a
    # repository's macros may add to every target. An unconfigured query
    # (`buck2 uquery deps(...)`, `rdeps(...)`) follows every branch and fails
    # on a label no package declares. `:cxx` adds no default deps, so the
    # variant is `:cxx` itself; an alias adds no action, and configured builds
    # never reach it, so no action digest changes.
    native.toolchain_alias(
        name = "cxx_no_default_deps",
        actual = ":cxx",
        visibility = ["PUBLIC"],
    )
    no_python_bootstrap_toolchain(
        name = "python_bootstrap",
        exec_compatible_with = _LINUX_X86_64,
        busybox = attrs["busybox"],
        visibility = ["PUBLIC"],
    )

RUST_TOOLCHAIN_ATTRS = dict(
    busybox = _TOOLCHAINS + "busybox",
    # Links go through zig to the same glibc floor as the Mojo link steps.
    cc_target = MOJO_TOOLCHAIN_ATTRS["cc_target"],
    sysroot = _TOOLCHAINS_RUST + "sysroot",
    zig = _TOOLCHAINS + "zig",
)

def komira_rust_toolchains(**overrides):
    """Declare `:komira_rust`, the toolchain of rust_library and rust_binary, in the calling package.

    The name is komira's own, not the prelude's `:rust`: a repository using
    komira as a cell keeps its own `toolchains//:rust` (another Rust
    toolchain, such as buildrules') beside it, and komira's Rust rules, and
    so the protobuf plugins they build, never read that name.

    rustc 1.99.0 from `komira//tools/build/toolchains/rust:sysroot`. Compiles
    run on the linux execution platform, like Mojo compiles. rustc loads only glibc from the worker (everything
    else it needs is in the sysroot); links target glibc 2.34 through zig, so
    the binaries run on any worker with glibc 2.34 or newer. Each keyword in
    `overrides` replaces the `rust_toolchain` attribute of that name (see
    RUST_TOOLCHAIN_ATTRS).
    """
    attrs = dict(RUST_TOOLCHAIN_ATTRS)
    attrs.update(overrides)
    rust_toolchain(
        name = "komira_rust",
        # It builds for linux x86_64 only (see _LINUX_X86_64).
        target_compatible_with = _LINUX_X86_64,  # komira-limit:rust-toolchain-x86-64
        exec_compatible_with = _LINUX_X86_64,
        visibility = ["PUBLIC"],
        **attrs
    )

PROTO_TOOLCHAIN_ATTRS = dict(
    busybox = _TOOLCHAINS + "busybox",
    db_plugin = "komira//tools/build/proto-codegen:protoc-gen-mojo-db",
    plugin = "komira//tools/build/proto-codegen:protoc-gen-mojo",
    protoc = "komira//tools/build/toolchains/proto:protoc",
    routes_plugin = "komira//tools/build/proto-codegen:protoc-gen-mojo-routes",
)

def komira_proto_toolchains(**overrides):
    """Declare `:mojo_proto`, the toolchain of mojo_proto_library, in the calling package.

    protoc 29.1, protoc-gen-mojo, protoc-gen-mojo-db and protoc-gen-mojo-routes, built from source with `:komira_rust`. It
    states no execution constraint: a mojo_proto_library also precompiles the
    generated package, and one target has one execution platform, so code
    generation runs where the Mojo toolchain puts that target (the linux
    execution platform). Each keyword in `overrides` replaces the `mojo_proto_toolchain`
    attribute of that name (see PROTO_TOOLCHAIN_ATTRS).

    Every tool it carries is an execution dependency, and what those tools write
    (Mojo source, a descriptor set, a fixture check's report) is the same for any
    target platform, so it is compatible with every target platform komira builds
    for: linux x86_64 and macOS arm64. A macOS arm64 target that reaches it, such as
    a package whose welded tests read a proto_fixture_check report, runs protoc on
    the linux execution platform; a mojo_proto_library's precompile takes its
    platform from the Mojo toolchain.
    """
    attrs = dict(PROTO_TOOLCHAIN_ATTRS)
    attrs.update(overrides)
    mojo_proto_toolchain(
        name = "mojo_proto",
        # macOS arm64 (`is_macos_arm64`, as for `:cxx`) and linux x86_64; any other
        # platform stays incompatible (see _LINUX_X86_64).
        target_compatible_with = select({  # komira-limit:proto-toolchain-x86-64
            _TOOLCHAINS + "is_macos_arm64": [],
            "DEFAULT": _LINUX_X86_64,
        }),
        visibility = ["PUBLIC"],
        **attrs
    )

# The toolchain families komira_toolchains declares, each by its own macro.
_FAMILIES = {
    "cxx": komira_cxx_toolchains,
    "mojo": komira_mojo_toolchains,
    "proto": komira_proto_toolchains,
    "rust": komira_rust_toolchains,
}

def komira_toolchains(mojo = None, cxx = None, rust = None, proto = None, omit = []):
    """Declare every komira toolchain in the calling package: the whole `toolchains/BUCK` of a repository.

    A standalone checkout, and a repository using komira as a cell, calls
    this and nothing else, so a family komira adds later is declared without
    editing the copied file. Each family keyword is a dict of overrides for
    that family's macro, e.g. `mojo = {"compiler": "//third_party/mojo:compiler"}`
    or `mojo = {"darwin": ...}` for komira_mojo_toolchains, `cxx = {...}` for
    komira_cxx_toolchains, `rust = {...}`, `proto = {...}`. `omit` names the
    families the repository declares itself, e.g. `omit = ["cxx"]` to keep
    its own `:cxx`, `:cxx_no_default_deps` and `:python_bootstrap`. The
    family `rust` declares `:komira_rust`, never `:rust`, so a repository's
    own `:rust` stands beside it without omitting anything; `proto` builds
    its plugin with `:komira_rust`, so omitting `rust` needs a `:komira_rust`
    of the repository's own.
    Calling it with no arguments gives the same action digests as a
    standalone checkout.
    """
    overrides = {"cxx": cxx, "mojo": mojo, "proto": proto, "rust": rust}
    for family in omit:
        if family not in _FAMILIES:
            fail("komira_toolchains: omit names {}, which is not a toolchain family ({})".format(
                repr(family),
                ", ".join(sorted(_FAMILIES)),
            ))
        if overrides[family] != None:
            fail("komira_toolchains: {} is both omitted and given overrides".format(family))
    for family in sorted(_FAMILIES):
        if family not in omit:
            _FAMILIES[family](**(overrides[family] or {}))
