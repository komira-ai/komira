"""Linked coverage runs: the lines a test runs inside a shared library it loads.

A test that loads a mojo_shared_lib of this build through `lib_dirs` runs code
of the Mojo libraries compiled into it. The test's own coverage run
(`[coverage][tests][<test>]`, coverage.bzl) loads the shipped library, which has
no line tables, so it counts none of that code. With coverage on, a
mojo_library whose runs are given the directory of such a library (its own
`lib_dirs`, or one its `deps` or `test_deps` carry) has, per `test_srcs` entry,
one more run of the same coverage binary, with the shared library's coverage
build (`[coverage][bin][<file>]` of the mojo_shared_lib, one compile whichever
tests load it) in place of the shipped one:

    [coverage][linked][<test>]    category `mojo_cov_run`, `linked/<test>`

Its report, in repository paths, holds the lines of the test, of the library
under test, of the shared library's own sources and of every Mojo library
compiled into it (kcov/README.md, "A linked test"). A file's repository path says which package owns it,
as in every other report, so covcheck counts a line for the library that owns
the source, whichever test ran it.

A library whose tests are there to run such a shared library sets
`coverage_at_test_level` (coverage.bzl), so their coverage binaries are
compiled at the tests' own level, with line tables, not at -O0: what they run
in the shared library is measured by its coverage build, whatever level the
test was built at. A library that loads none with a coverage build is refused
it, at analysis with coverage on (with it off the attribute does nothing).

Reported, never enforced: nothing waits for a linked run, no gate reads one,
and `[coverage]` does not build it. `covcheck linked`
(tools/build/coverage/README.md, "The linked census") adds the reports up.

The sources come from MojoSourcesInfo, which mojo_library and
mojo_adopted_library return. The code of a Mojo dependency that returns none is
in the shared library but in no report; its import name is listed
(MojoCoverageSharedInfo's `unattributed`), so the census says what it leaves
out. The README's examples have no linked run.
"""

load(":coverage.bzl", "cov_run", "coverage_sources", "pkg_dir", "run_facts")
load(":providers.bzl", "MojoSourcesInfo")
load(":system_libs.bzl", "run_args")

# A mojo_shared_lib with coverage builds, as a linked run needs it: `label`;
# `package`, the repository directory of its package;
# `release`, the directory `lib_dirs` names (its `[mojo_host_dist]`); `dir`, the
# same directory holding its coverage build; `srcs`, its own non-generated
# sources as [(path in the package, artifact, repository path)], `main` first;
# `owners`, MojoSourcesInfo's {import name: struct} of the Mojo libraries
# compiled into it; `unattributed`, the import names of those with no such
# entry.
MojoCoverageSharedInfo = provider(fields = {
    "dir": provider_field(Artifact),
    "label": provider_field(str),
    "owners": provider_field(typing.Any),
    "package": provider_field(str),
    "release": provider_field(Artifact),
    "srcs": provider_field(typing.Any),
    "unattributed": provider_field(list[str]),
})

# The shared libraries a mojo_library's runs load, each a
# MojoCoverageSharedInfo: those of its `lib_dirs`, its `deps` and its
# `test_deps`. Returned with coverage on, [] when it loads none. `carried`
# leaves out those of `test_deps`, as MojoInfo.system_libs does: what a
# dependent's runs load. `runs` is {test: report} of its linked runs.
MojoCoverageLoadsInfo = provider(fields = {
    "carried": provider_field(typing.Any),
    "libs": provider_field(typing.Any),
    "runs": provider_field(typing.Any),
})

def mojo_sources(ctx, import_name, src_dir, root):
    """The MojoSourcesInfo of this library: its sources, staged in `src_dir`
    from the package directory `root`, and those its `deps` carry."""
    libs = {}
    for d in ctx.attrs.deps:
        if MojoSourcesInfo in d:
            libs.update(d[MojoSourcesInfo].libs)
    repo, gen = coverage_sources(ctx, root)
    libs[import_name] = struct(dir = src_dir, gen = gen, package = pkg_dir(ctx.label) or "(root)", repo = repo)
    return MojoSourcesInfo(libs = libs)

def coverage_shared_info(ctx, so, so_file, out_name, srcs, main, closure, release, owner_files):
    """The MojoCoverageSharedInfo of a mojo_shared_lib, as a list; [] when it
    has no coverage build (`so` None). `srcs` and `main` are its sources,
    `closure` the closure of its Mojo dependencies, `release` its
    `[mojo_host_dist]`, and `owner_files` what that directory holds beside the
    library."""
    if so == None:
        return []
    owners = {}
    for d in ctx.attrs.deps:
        if MojoSourcesInfo in d:
            owners.update(d[MojoSourcesInfo].libs)
    compiled = {}
    for t in closure:
        for pkg in t.traverse():
            compiled[pkg.basename.removesuffix(".mojoc")] = True
    pkg = pkg_dir(ctx.label)
    prefix = pkg + "/" if pkg else ""
    own = [main] + sorted([s for s in srcs if s != main], key = lambda s: s.short_path)
    return [MojoCoverageSharedInfo(
        dir = ctx.actions.copied_dir("cov/" + out_name + ".mojo_host_dist", {so_file: so} | owner_files),
        label = str(ctx.label.raw_target()),
        owners = owners,
        package = pkg or "(root)",
        release = release,
        srcs = [(s.short_path, s, prefix + s.short_path) for s in own if s.is_source],
        unattributed = sorted([n for n in compiled if n not in owners]),
    )]

def _merge(lists):
    """The shared libraries of `lists`, in the order met, none twice."""
    out = {}
    for libs in lists:
        for l in libs:
            out.setdefault(l.label, l)
    return out.values()

def _linked_args(libs):
    """cov_run's `--linked` arguments: the sources of `libs` and of the Mojo
    libraries compiled into them. The library under test is none of these: it
    loads them, so they cannot depend on it."""
    args = ["--linked"]
    owners = {}
    for l in libs:
        for path, src, repo in l.srcs:
            args += ["--linked-src", path, src, repo]
        owners.update(l.owners)
    for name in sorted(owners):
        o = owners[name]
        args += ["--owner", name, o.dir, o.repo]
        for g in o.gen:
            args += ["--owner-gen", name + "/" + g]
    return args

def coverage_linked(ctx, tc, tests, bins, src_dir, import_name, root, env_args, run_libs):
    """The linked runs of a mojo_library with coverage on: ({"linked": its
    sub-target}, [MojoCoverageLoadsInfo]). `tests` is {stem: (source, its
    data)} and `bins` their coverage binaries; `src_dir`, `import_name` and
    `root` as coverage_run's; `env_args` the runs' `--env` arguments and
    `run_libs` the directories they are given, in which the directory of each
    shared library with a coverage build is replaced. The sub-target exists,
    with no output, for a library that loads none."""
    carried = _merge(
        [[d[MojoCoverageSharedInfo]] for d in ctx.attrs.coverage_solibs if MojoCoverageSharedInfo in d] +
        [d[MojoCoverageLoadsInfo].carried for d in ctx.attrs.deps if MojoCoverageLoadsInfo in d],
    )
    libs = _merge([carried] + [d[MojoCoverageLoadsInfo].carried for d in ctx.attrs.test_deps if MojoCoverageLoadsInfo in d])
    if ctx.attrs.coverage_at_test_level and not libs:
        fail("{}: `coverage_at_test_level` is for a library whose tests load a shared library of this build (`lib_dirs`, its own or one its `deps` or `test_deps` carry), which measures what they run in it; this one loads none with a coverage build, so its coverage binaries measure its own sources and are built at -O0".format(ctx.label.raw_target()))
    runs = {}
    if libs:
        facts = run_facts(ctx, src_dir, import_name, root, ctx.attrs.coverage_linked_run)
        measured = {str(l.release): l.dir for l in libs}
        args = run_args(env_args, [measured.get(str(d), d) for d in run_libs])
        linked = _linked_args(libs)
        prefix = facts.pkg_dir + "/" if facts.pkg_dir else ""
        for stem, (t, data) in tests.items():
            where = "{}: linked coverage run of {}".format(ctx.label.raw_target(), t.short_path)
            label = "{}:{} [coverage linked]".format(ctx.label.raw_target(), t.short_path)
            runs[stem] = cov_run(ctx.actions, tc, facts, label, where, t, t.short_path, stem, bins[stem], prefix + t.short_path, data, args, linked = linked)
    sub = DefaultInfo(
        default_outputs = [runs[k][0] for k in sorted(runs)],
        other_outputs = [runs[k][1] for k in sorted(runs)],
        sub_targets = {k: [DefaultInfo(default_output = v[0], other_outputs = [v[1]])] for k, v in runs.items()},
    )
    return {"linked": [sub]}, [MojoCoverageLoadsInfo(carried = carried, libs = libs, runs = {k: v[0] for k, v in runs.items()})]
