"""The selector's cases of `:docs_readmes` (tools/build/docs_readmes) over the real graph, for cases.bxl.

Two packages of src/ that do not depend on each other, src/atomic_alias and src/json, each with an inline README and so a
`:docs_readmes`, and the root docs.toml, which every `:docs_readmes` reads. The pull request check runs a README's
`:docs_readmes` for a change to its README, its library or docs.toml, and leaves every other one out: a change to one
package's README or sources does not rerun another's comparison.
"""

load("@buildrules//rules/affected:defs.bzl", "AFFECTED", "make_graph", "select")
load(":rules.bzl", "INERT", "WIDEN")

# The roots of the retired source-first model, which ran a README's example files and held the README to them
# outside docblocks: the unit tests of its migration, the fixture packages of its per-file runs and exact output
# compare, and the sub-targets of the freshness check, its patch and the migration.
_RETIRED_NAMES = [
    "readme_examples_fixture_unit",
]
_RETIRED_PACKAGES = [
    "tests//functional/readme_examples/data_source_first",
    "tests//functional/readme_examples/expected_output",
    "tests//functional/readme_examples/source_first",
]
_RETIRED_SUBTARGETS = [
    "[check]",
    "[fill]",
    "[migrated]",
]

def readme_runs_outside_docblocks(labels):
    """The labels of `labels` (roots of the check set) that run README examples another way than the inline gate and
    docblocks: a root of the retired source-first model. Sorted."""
    out = []
    for l in labels:
        package, _, name = l.partition(":")
        if name in _RETIRED_NAMES or package in _RETIRED_PACKAGES or name.partition("[")[0] in _RETIRED_NAMES:
            out.append(l)
            continue
        for s in _RETIRED_SUBTARGETS:
            if "[readme]" + s in name or (name.startswith("pages") and s in name):
                out.append(l)
                break
    return sorted(out)

def docblocks_only_cases(committed):
    """README_blocks_run_through_docblocks_only: the check set's committed roots (`committed`, their labels) hold no
    run of README examples but the inline gate's and docblocks' (`:docs_readmes`); and the case is shown to fail on a
    set that holds one of each retired form."""
    out = []
    got = readme_runs_outside_docblocks(committed)
    if got:
        out.append("README_blocks_run_through_docblocks_only: the check set runs README examples outside docblocks: {}".format(", ".join(got)))
    if not [l for l in committed if l.endswith(":docs_readmes")]:
        out.append("README_blocks_run_through_docblocks_only: the check set holds no `:docs_readmes` root")
    retired = [
        "komira//python/docs/tasks:pages[fill]",
        "komira//src/anomaly:anomaly[tests][readme][migrated]",
        "komira//tools/build/readme_examples:readme_examples_fixture_unit",
        "tests//functional/readme_examples/expected_output:wrong_expected_output",
        "tests//functional/readme_examples/source_first:changed_assert",
    ]
    kept = [
        "komira//python/docs/tasks:pages",
        "komira//src/anomaly:docs_readmes",
        "komira//tools/build/readme_examples:readme_examples_conda",
        "tests//functional/readme_examples/data:not_listed",
    ]
    if readme_runs_outside_docblocks(retired + kept) != sorted(retired):
        out.append("README_blocks_run_through_docblocks_only: a set holding each retired form names them all and nothing else: got {}".format(readme_runs_outside_docblocks(retired + kept)))
    return out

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
