"""The selector's cases of `:docs_readmes` (tools/build/docs_readmes) over the real graph, for cases.bxl.

Two packages of src/ that do not depend on each other, src/atomic_alias and src/json, each with an inline README and so a
`:docs_readmes`, and the root docs.toml, which every `:docs_readmes` reads. The pull request check runs a README's
`:docs_readmes` for a change to its README, its library or docs.toml, and leaves every other one out: a change to one
package's README or sources does not rerun another's comparison.
"""

load("@buildrules//rules/affected:defs.bzl", "AFFECTED", "make_graph", "select")
load(":rules.bzl", "INERT", "WIDEN")

_ALIAS = "komira//src/atomic_alias:docs_readmes"
_JSON = "komira//src/json:docs_readmes"
_SCOPE = [
    "komira//:docs.toml",
    "komira//src/atomic_alias/...",
    "komira//src/json/...",
]

def _case(g, name, changed, want, not_want):
    v = select(struct(widen = WIDEN, inert = INERT), changed, g, "ci")
    if v.kind != AFFECTED:
        return ["docs_readmes: {}: kind {} (reason: {}), wanted {}".format(name, v.kind, v.reason, AFFECTED)]
    problems = []
    for t in want:
        if t not in v.targets:
            problems.append("{} is not selected".format(t))
    for t in not_want:
        if t in v.targets:
            problems.append("{} is selected".format(t))
    return [] if not problems else ["docs_readmes: {}: {}".format(name, "; ".join(problems))]

def docs_readmes_cases(ctx):
    """The failures of the cases, none when every case holds."""
    g = make_graph(ctx, _SCOPE, "komira//ci:")
    out = []
    out += _case(g, "unrelated_change_does_not_rerun_docs_readmes: a change to one README reruns its own comparison and not another package's", ["src/atomic_alias/README.md"], [_ALIAS], [_JSON])
    out += _case(g, "unrelated_change_does_not_rerun_docs_readmes: a change to one library's sources reruns its README's comparison and not another package's", ["src/json/src/json/duplicates.mojo"], [_JSON], [_ALIAS])
    out += _case(g, "a change to docs.toml reruns every README's comparison", ["docs.toml"], [_ALIAS, _JSON], [])
    return out
