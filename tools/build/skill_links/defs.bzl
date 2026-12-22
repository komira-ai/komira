"""The two checks of a skill (README.md) that buildrules' `docs_site` does not make.

`skill_examples`: the skill's text links only files of tested examples (each `doc_examples` target of `examples`,
whose marker exists only once its run passed) and anchors of its own page, and links each of those examples at least
once. It depends on the examples' runs, so it is declared where they are: a Python example's runs are of the Python
surface, which no target outside it may depend on (//:python_closure).

`skill_in_dist`: the site's `skills/` is the bundle `skillbundle assemble` wrote, byte for byte, with the skill's
`SKILL.md` and tarball in it.

Both run `skill_links` on a linux x86_64 execution platform, where it is built.
"""

load("@buildrules//rules/docs:defs.bzl", "DocExamplesInfo")
load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/platforms:defs.bzl", "LINUX_X86_64")

_TOOL = "komira//tools/build/skill_links:skill_links"

def _skill_examples_impl(ctx):
    out = ctx.actions.declare_output(ctx.label.name + ".txt")
    args = ["links", "--text", ctx.attrs.text, "--display", ctx.attrs.text_display, "--repo", ctx.attrs.repo, "--out", out.as_output()]
    markers = []
    for e in ctx.attrs.examples:
        info = e[DocExamplesInfo]
        if not info.files:
            fail("{}: the tested example {} has no files, so no link can name one".format(ctx.label, e.label))
        markers.append(info.marker)
        for f in info.files:
            args += ["--example", "{}={}".format(e.label.name, f)]
    ctx.actions.run(cmd_args(ctx.attrs._tool[RunInfo], args, hidden = markers), category = "skill_examples")
    return [DefaultInfo(default_output = out)]

_skill_examples = rule(
    impl = _skill_examples_impl,
    doc = "The skill's text links only files of the tested examples and its own anchors, and each example at least once (tools/build/skill_links).",
    attrs = {
        # The tested examples the text links: doc_examples targets, each a marker and its files' repository paths.
        "examples": attrs.list(attrs.dep(providers = [DocExamplesInfo])),
        # What a link puts before a file's repository path: the repository's files on its default branch.
        "repo": attrs.string(),
        # The skill's text, the page docs.toml's `[skill] text` names (an exported file of the skill's package).
        "text": attrs.source(),
        # The text's path in the repository, as a refusal names it.
        "text_display": attrs.string(),
        "_tool": attrs.exec_dep(default = _TOOL, providers = [RunInfo]),
    },
)

def skill_examples(**kwargs):
    """The check above, on a linux x86_64 execution platform."""
    declares_docs(_skill_examples)(exec_compatible_with = LINUX_X86_64, **kwargs)

def _skill_in_dist_impl(ctx):
    out = ctx.actions.declare_output(ctx.label.name + ".files")
    ctx.actions.run(
        cmd_args(
            ctx.attrs._tool[RunInfo],
            "in-dist",
            "--dist",
            ctx.attrs.dist[DefaultInfo].default_outputs[0],
            "--bundle",
            ctx.attrs.bundle[DefaultInfo].default_outputs[0],
            "--skill",
            ctx.attrs.skill,
            "--out",
            out.as_output(),
        ),
        category = "skill_in_dist",
    )
    return [DefaultInfo(default_output = out)]

_skill_in_dist = rule(
    impl = _skill_in_dist_impl,
    doc = "The site's skills/ is the bundle skillbundle assemble wrote, byte for byte (tools/build/skill_links).",
    attrs = {
        # The `:<name>_skill` target of the site: the directory holding the tree `<skill>/` and the tarball `<skill>.tar.gz`.
        "bundle": attrs.dep(),
        # The `:<name>` target of the site: the directory `docsite render` wrote.
        "dist": attrs.dep(),
        # The name of the skill (`[skill] name` of docs.toml).
        "skill": attrs.string(),
        "_tool": attrs.exec_dep(default = _TOOL, providers = [RunInfo]),
    },
)

def skill_in_dist(**kwargs):
    """The check above, on a linux x86_64 execution platform."""
    declares_docs(_skill_in_dist)(exec_compatible_with = LINUX_X86_64, **kwargs)
