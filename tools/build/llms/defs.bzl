"""The rules of the llms tool (//tools/build/llms:tool; docs/design/komira_dev_for_machines.md).

`site_text(name, base, pages, head, head_display, catalogue, catalogue_display, tree, tree_display, checks)`
runs `site-text`: from the catalogue of common tasks `catalogue` and the
task directories of `tree` (a directory whose subdirectories are the task
directories, python/docs/tasks/BUCK's `:tree`), with the head `head`, it
writes the directory `<name>/`: llms.txt, llms-full.txt, sitemap.xml,
robots.txt, tasks/<slug>/index.md and each file of a task directory its
page links, tasks/<slug>/<file>, the files of the site at their paths
from its root `base` (`https://<host>`). `pages` are the site's own pages
besides the task pages, for the sitemap. `checks` are targets the text
stands on, the pages check of the tree first: their outputs are inputs of
the action, so the text is not written unless they built. The `_display`
names are the files' paths in the repository, for refusals.

`answers_check(name, questions, catalogue, catalogue_display, rounds)` runs
`answers-check` on the fixed questions `questions` and each round of
answers in `rounds` (`rounds/<YYYY-MM-DD>.tsv`): the output, `<name>.md`, is
the summary of every round, and a refusal fails the build.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/platforms:defs.bzl", "LINUX_X86_64")

def _site_text_impl(ctx):
    out = ctx.actions.declare_output(ctx.label.name, dir = True)
    checks = []
    for c in ctx.attrs.checks:
        checks += c[DefaultInfo].default_outputs + c[DefaultInfo].other_outputs
    cmd = cmd_args(
        ctx.attrs._tool[RunInfo],
        "site-text",
        "--base",
        ctx.attrs.base,
        "--head",
        ctx.attrs.head,
        "--head-display",
        ctx.attrs.head_display,
        "--catalogue",
        ctx.attrs.catalogue,
        "--catalogue-display",
        ctx.attrs.catalogue_display,
        "--root",
        ctx.attrs.tree[DefaultInfo].default_outputs[0],
        "--tree-display",
        ctx.attrs.tree_display,
        "--out-dir",
        out.as_output(),
        hidden = checks,
    )
    for p in ctx.attrs.pages:
        cmd.add("--page", p)
    ctx.actions.run(cmd, category = "site_text")
    return [DefaultInfo(default_output = out)]

_site_text = rule(
    impl = _site_text_impl,
    doc = "The site's text for machines from the task catalogue and one tree's pages (tools/build/llms/defs.bzl); the output is the directory of its files.",
    attrs = {
        "base": attrs.string(),
        "catalogue": attrs.source(),
        "catalogue_display": attrs.string(),
        "checks": attrs.list(attrs.dep(), default = []),
        "head": attrs.source(),
        "head_display": attrs.string(),
        "pages": attrs.list(attrs.string(), default = []),
        "tree": attrs.dep(),
        "tree_display": attrs.string(),
        "_tool": attrs.exec_dep(default = "komira//tools/build/llms:tool", providers = [RunInfo]),
    },
)

def _answers_check_impl(ctx):
    out = ctx.actions.declare_output(ctx.label.name + ".md")
    package = ctx.label.package + "/"
    cmd = cmd_args(
        ctx.attrs._tool[RunInfo],
        "answers-check",
        "--questions",
        ctx.attrs.questions,
        "--questions-display",
        package + ctx.attrs.questions.short_path,
        "--catalogue",
        ctx.attrs.catalogue,
        "--catalogue-display",
        ctx.attrs.catalogue_display,
        "--out",
        out.as_output(),
    )
    for r in ctx.attrs.rounds:
        cmd.add("--round", cmd_args(package + r.short_path, "=", r, delimiter = ""))
    ctx.actions.run(cmd, category = "answers_check")
    return [DefaultInfo(default_output = out)]

_answers_check = rule(
    impl = _answers_check_impl,
    doc = "The check of the fixed data-task questions and each round of assistants' answers (tools/build/llms/defs.bzl); the output is the summary of the rounds.",
    attrs = {
        "catalogue": attrs.source(),
        "catalogue_display": attrs.string(),
        "questions": attrs.source(),
        "rounds": attrs.list(attrs.source(), default = []),
        "_tool": attrs.exec_dep(default = "komira//tools/build/llms:tool", providers = [RunInfo]),
    },
)

def _linux(rule_fn):
    def macro(**kwargs):
        kwargs.setdefault("exec_compatible_with", LINUX_X86_64)
        rule_fn(**kwargs)

    return macro

# Each rule a BUCK file calls declares its package's doc_tree.
site_text = declares_docs(_linux(_site_text))
answers_check = declares_docs(_linux(_answers_check))
