"""The komira.dev site as one directory (python/site/BUCK, `:dist`).

`site_dist(name, catalogue, tasks, home, install, performance, see_it_work,
changelog, reference, names, docstrings, script, pages_check, runs, macos_runs,
see_it_work_runs, see_it_work_macos_runs, results, base_url, cname)` runs the
site generator (//tools/build/site:generate) and writes its `--out` as the
target's directory: `index.html`, the pages below it, `reference/`, `site.js`,
`search.json`, `llms.txt`, `sitemap.xml` and `CNAME`
(docs/design/komira_dev.md, "Built by one target").

What the generator reads, as its flags:

- `catalogue` (docs/tasks/catalogue.json), `tasks` (the directory of task
  folders, python/docs/tasks), `home`, `install` and `performance` (the three
  Markdown pages), `see_it_work` (the directory of the three programs of the
  landing page, python/site/see_it_work), `results` (the committed run of the
  performance comparison; empty until one is committed, and the pages then say
  that no run is recorded),
  `changelog` (python/CHANGELOG.md);
- `reference` (the Sphinx HTML directory), `names` (its names list), and
  `script` (the browser script, site.js);
- `base_url` and `cname`, the address the site is served at.

What it does not read but needs: `docstrings` (the check that every public
name has a docstring), `pages_check` (the check of the task pages against the
catalogue), `runs` (the aggregates of every example's run on Linux x86_64, one
per supported CPython) and `macos_runs` (the same on macOS arm64), and
`see_it_work_runs` and `see_it_work_macos_runs` (the same for the three programs
of the landing page). They are
hidden inputs of the generator's action: each is an output that exists only
when its check or run passed, so the site is built only when all of them did,
and a page's "Run on Linux x86_64 and macOS arm64" is a fact of the build.
`macos_runs` and `see_it_work_macos_runs` are configured for darwin-arm64 by a transition, as
release/npm_packages.bzl configures its macOS package, so their actions run on
the farm's macOS workers; building `site_dist` needs the macOS execution
platform registered (farm-connect's macOS inputs, docs/ci.md).

The generator runs on linux x86_64 and writes nothing outside the directory.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/platforms:defs.bzl", "LINUX_X86_64")

def _outputs(dep):
    info = dep[DefaultInfo]
    return info.default_outputs + info.other_outputs

def _site_dist_impl(ctx):
    out = ctx.actions.declare_output(ctx.label.name, dir = True)
    hidden = []
    for dep in [ctx.attrs.docstrings, ctx.attrs.pages_check] + ctx.attrs.runs + ctx.attrs.macos_runs + ctx.attrs.see_it_work_runs + ctx.attrs.see_it_work_macos_runs:
        hidden += _outputs(dep)
    results = cmd_args("--results", ctx.attrs.results[0]) if ctx.attrs.results else cmd_args()
    ctx.actions.run(
        cmd_args(
            ctx.attrs._generate[RunInfo],
            "--catalogue",
            ctx.attrs.catalogue,
            "--tasks",
            ctx.attrs.tasks[DefaultInfo].default_outputs[0],
            "--home",
            ctx.attrs.home,
            "--install",
            ctx.attrs.install,
            "--see-it-work",
            ctx.attrs.see_it_work[DefaultInfo].default_outputs[0],
            "--performance",
            ctx.attrs.performance,
            "--changelog",
            ctx.attrs.changelog,
            "--reference",
            ctx.attrs.reference[DefaultInfo].default_outputs[0],
            "--names",
            ctx.attrs.names[DefaultInfo].default_outputs[0],
            "--script",
            ctx.attrs.script[DefaultInfo].default_outputs[0],
            results,
            "--base-url",
            ctx.attrs.base_url,
            "--cname",
            ctx.attrs.cname,
            "--out",
            out.as_output(),
            hidden = hidden,
        ),
        category = "site_dist",
    )
    return [DefaultInfo(default_output = out)]

def _darwin_arm64_impl(platform, refs):
    # The platform `--target-platforms komira//tools/build/platforms:darwin-arm64` names, unchanged
    # (release/npm_packages.bzl, release/mopm_artifacts.bzl): the runs are the actions the macOS part
    # of the pull request check and release-macos.yml build; `platform` is not read.
    _ = platform
    return refs.darwin_arm64[PlatformInfo]

_DARWIN_ARM64 = transition(impl = _darwin_arm64_impl, refs = {"darwin_arm64": "komira//tools/build/platforms:darwin-arm64"})

_site_dist = rule(
    impl = _site_dist_impl,
    doc = "The site generator over the task folders, the pages, the reference and the browser script, written as a directory; built only when the docstring check, the pages check and every example's Linux and macOS run passed (python/site/defs.bzl).",
    attrs = {
        "base_url": attrs.string(),
        "catalogue": attrs.source(),
        "changelog": attrs.source(),
        "cname": attrs.string(),
        "docstrings": attrs.dep(),
        "home": attrs.source(),
        "install": attrs.source(),
        "macos_runs": attrs.list(attrs.transition_dep(cfg = _DARWIN_ARM64)),
        "names": attrs.dep(),
        "pages_check": attrs.dep(),
        "performance": attrs.source(),
        "reference": attrs.dep(),
        "results": attrs.list(attrs.source(), default = []),
        "runs": attrs.list(attrs.dep()),
        "script": attrs.dep(),
        "see_it_work": attrs.dep(),
        "see_it_work_macos_runs": attrs.list(attrs.transition_dep(cfg = _DARWIN_ARM64)),
        "see_it_work_runs": attrs.list(attrs.dep()),
        "tasks": attrs.dep(),
        "_generate": attrs.exec_dep(default = "komira//tools/build/site:generate", providers = [RunInfo]),
    },
)

def _site_dist_macro(**kwargs):
    kwargs.setdefault("exec_compatible_with", LINUX_X86_64)
    _site_dist(**kwargs)

site_dist = declares_docs(_site_dist_macro)
