"""The check and the fill of documents that show files, one implementation for every kind.

A package README (tools/build/mojo/readme.bzl, a source-first library's
`[tests][readme]`) and the task pages of a language
(tools/build/readme_examples/task_pages.bzl, `:pages`) are held by the same
two commands of the README examples tool
(//tools/build/readme_examples:tool, include.zig): `check`, the freshness
check, and `fill`: a README's README.md as generation writes it from its
README.source.md, or for a task page the patch that mends it. The kind (`readme` or
`task`, with the profile of the language for `task`) is the row of the
tool's rule table that says where a page's files are and how each is
fenced; every rule is the same.
Both callers expose the two outputs as the sub-targets `[check]` and
`[fill]` (docs/design/documentation_tests.md, "Include, `fill` and
freshness").

This module loads nothing, so any rule file can load it.
"""

def page(src, display, files, source = None, command = None):
    """One page: `src` (an artifact), the name a refusal gives it
    (`display`, its path from the repository root), and `files`, a list of
    (path, artifact): each file it may show, `path` as an include names it,
    relative to the page. A generated page (a README) also gives its
    `source` (README.source.md, an artifact beside it) and the `command` that
    writes it, which its first line names."""
    return struct(src = src, display = display, files = files, source = source, command = command)

def _pages_args(pages):
    args = []
    for p in pages:
        args.extend(["--page", p.src, "--display", p.display])
        if p.source != None:
            args.extend(["--source", p.source, "--command", p.command])
        for path, f in p.files:
            args.append(cmd_args("--example", cmd_args(path, f, delimiter = "=")))
    return args

def pages_check_and_fill(ctx, tool, kind, pages, check_out, fill_out, env = {}, category = "pages", profile = None):
    """Declares `check` and `fill` of `pages` (each made by `page`), of the
    kind `kind`, with the tool `tool` (a RunInfo): the check writes
    `check_out` (one line per page; a refusal fails the action, naming
    `<display>:<line>`), and `fill` writes `fill_out`: the generated page of
    a README (one page, with its source), or for task pages the patch
    `git apply` takes from the repository root (empty when every page is
    fresh).
    `profile` names the form of the pages of the kind `task` (the tool's
    `--profile`, tools/build/readme_examples/profiles.zig); it is None for a
    README, which has none.
    Returns struct(check, fill), the two outputs."""
    args = _pages_args(pages)
    kind_args = ["--kind", kind] if profile == None else ["--kind", kind, "--profile", profile]
    check = ctx.actions.declare_output(check_out)
    ctx.actions.run(
        cmd_args(tool, "check", kind_args, args, "--out", check.as_output()),
        env = env,
        category = category + "_check",
    )
    fill = ctx.actions.declare_output(fill_out)
    ctx.actions.run(
        cmd_args(tool, "fill", kind_args, args, "--out", fill.as_output()),
        env = env,
        category = category + "_fill",
    )
    return struct(check = check, fill = fill)
