"""The rule of the site's output (python/site/BUCK, README.md).

`site_dir(name, dirs)` writes the directory `<name>/`: each built directory of
`dirs` ({path: target}) copied whole to its path from the site's root. The
directories are built from source by their own targets; nothing here reads a
checked-in copy.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")

def _site_dir_impl(ctx):
    out = ctx.actions.copied_dir(ctx.label.name, {
        path: dep[DefaultInfo].default_outputs[0]
        for path, dep in ctx.attrs.dirs.items()
    })
    return [DefaultInfo(default_output = out)]

_site_dir = rule(
    impl = _site_dir_impl,
    doc = "The site's output (python/site/site.bzl): each built directory at its path from the site's root.",
    attrs = {
        "dirs": attrs.dict(attrs.string(), attrs.dep(), default = {}),
    },
)

site_dir = declares_docs(_site_dir)
