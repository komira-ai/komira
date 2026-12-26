"""`side_by_side_tools`: the directory the side-by-side check runs from (README.md).

It holds each of `tools` under its name, `no_gate_ledger.tsv` (a line `ledger<TAB><label>` for each row
of `ledger` and `ceiling<TAB><label>` for each of `ceiling`, the file no_gate_check reads in place of
policy.bzl), and `twins_data.tsv`, the data file the twins of the target-list scripts read
(twinkit.zig): one line per row of `data`, its fields joined by tabs. A field that holds a tab or a
line break fails the analysis, naming the row. One output, so a check builds one target and runs
`<dir>/side_by_side`.
"""

load("@komira//release:darwin_libs.bzl", "DARWIN_NPM", "DARWIN_NPM_SET", "DARWIN_PYTHON_HARNESS")
load(
    "@komira//release:darwin_src.bzl",
    "DARWIN_SRC_EXCLUDED",
    "DARWIN_SRC_KINDS",
    "DARWIN_SRC_ONE_OF_EACH",
    "DARWIN_SRC_PATH",
    "DARWIN_SRC_REGENERATE",
    "DARWIN_SRC_SCOPE",
)
load("@komira//release/readme_e2e:staged_choice.bzl", "STAGED")
load("@komira//tools/build/ci:ci_graph.bzl", "NAMING_KINDS", "REGENERATE", "REGISTRATION_KINDS")
load("@komira//tools/build/ci:rules.bzl", "AGGREGATE", "EXCLUDED", "SOURCE_KINDS", "UNIVERSE")
load("@komira//tools/build/ci:tasks_cases.bzl", "TASKS_REAL_ROOTS", "TASK_TREE_AFTER_CHECKS", "TASK_TREE_BEFORE_CHECKS")

def data_lines(rows):
    """The lines of the data file: each row's fields joined by tabs; fails on a field that holds a
    tab or a line break, which would make the row read as another."""
    lines = []
    for row in rows:
        for field in row:
            if "\t" in field or "\n" in field:
                fail("side_by_side_tools: the data row {} has a field with a tab or a line break".format(row))
        lines.append("\t".join(row))
    return lines

def _side_by_side_tools_impl(ctx):
    files = {name: dep[DefaultInfo].default_outputs[0] for name, dep in ctx.attrs.tools.items()}
    lines = ["ledger\t" + k for k in ctx.attrs.ledger] + ["ceiling\t" + k for k in ctx.attrs.ceiling]
    files["no_gate_ledger.tsv"] = ctx.actions.write("no_gate_ledger.tsv", "".join([line + "\n" for line in lines]))
    files["twins_data.tsv"] = ctx.actions.write("twins_data.tsv", "".join([line + "\n" for line in data_lines(ctx.attrs.data)]))
    return [DefaultInfo(default_output = ctx.actions.copied_dir(ctx.label.name, files))]

side_by_side_tools = rule(
    impl = _side_by_side_tools_impl,
    doc = "The directory the side-by-side check runs from: its tools, the coverage ledger and the twins' data file (tools/build/side_by_side/README.md).",
    attrs = {
        "ceiling": attrs.list(attrs.string()),
        "data": attrs.list(attrs.list(attrs.string())),
        "ledger": attrs.list(attrs.string()),
        "tools": attrs.dict(attrs.string(), attrs.dep()),
    },
)

def _platform():
    """The platform the root cell's targets are configured for: the last of
    `[parser] target_platform_detector_spec`'s `target:komira//...-><platform>` entries."""
    spec = read_config("parser", "target_platform_detector_spec", "")
    found = [entry.split("->")[1] for entry in spec.split(" ") if entry.startswith("target:komira//...->")]
    if not found:
        fail("tools/build/side_by_side: [parser] target_platform_detector_spec names no platform of komira//...")
    return found[-1]

def twins_data():
    """The rows of twins_data.tsv: the constants the scripts load, under the keys the twins read
    (tools/build/ci/query/README.md, release/query/README.md, tools/build/readme_e2e/query/README.md)."""
    return (
        [["aggregate", AGGREGATE]] +
        [["ci_excluded", pattern] for pattern, _ in EXCLUDED] +
        [["ci_regenerate", REGENERATE]] +
        [["excluded", label, why] for label, why in DARWIN_SRC_EXCLUDED.items()] +
        [["harness", label] for label in DARWIN_PYTHON_HARNESS] +
        [["kinds", DARWIN_SRC_KINDS]] +
        [["naming_kind", kind] for kind in NAMING_KINDS] +
        [["npm", label] for label in DARWIN_NPM] +
        [["npm_set", DARWIN_NPM_SET]] +
        [["one_of_each", kind, label] for kind, label in DARWIN_SRC_ONE_OF_EACH.items()] +
        [["path", DARWIN_SRC_PATH]] +
        [["platform", _platform()]] +
        [["regenerate", DARWIN_SRC_REGENERATE]] +
        [["registration_kind", kind] for kind in REGISTRATION_KINDS] +
        [["scope", DARWIN_SRC_SCOPE]] +
        [["source_kind", kind] for kind in SOURCE_KINDS] +
        [["staged", key, value] for key, value in STAGED.items()] +
        [["task_tree_after_check", name] for name in TASK_TREE_AFTER_CHECKS] +
        [["task_tree_before_check", name] for name in TASK_TREE_BEFORE_CHECKS] +
        [["tasks_real_root", name] for name in TASKS_REAL_ROOTS] +
        [["universe", pattern] for pattern in UNIVERSE]
    )
