"""The disagreements of docblocks with the README examples tool that `:docs_readmes` waives, each with its reason
(tools/build/docs_readmes/README.md, "The allow list").

Keyed by the README's path from the repository root, then by the README line of the block. One README per entry and one
line per entry, each in its sorted place: a change that adds or deletes one edits its own lines. An entry whose line the two
tools agree on fails that README's `:docs_readmes`, so the list holds only what still differs.
"""

ALLOW = {
    "src/async_rt/README.md": {
        142: "The block opens a TCP socket on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback.",
        176: "The block opens a TCP socket on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback.",
    },
    "src/batch_eval/README.md": {73: "A fence with no language: docblocks refuses the page (fence-no-lang), and the README examples tool shows the block without running it."},
    "src/eval/README.md": {38: "A fence with no language: docblocks refuses the page (fence-no-lang), and the README examples tool shows the block without running it."},
    "src/mysql_wire/README.md": {55: "The block opens a TCP socket on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback."},
    "src/op_spill_rows/README.md": {69: "The block's hidden setup reads TEST_TMPDIR; docblocks gives a block only PATH, HOME, LC_ALL and NO_COLOR, so the spill directory is not there."},
    "src/operator_api/README.md": {41: "A fence with no language: docblocks refuses the page (fence-no-lang), and the README examples tool shows the block without running it."},
    "src/relay/README.md": {233: "The block opens a TCP socket on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback."},
    "src/supervisor/README.md": {132: "The block runs `exec sleep 30` through the shell; the PATH docblocks gives a block holds only the tools docs.toml binds, so sleep is not found and the run is not timed out."},
    "src/tests/conformance/komira_sql_conformance/README.md": {88: "A fence with no language: docblocks refuses the page (fence-no-lang), and the README examples tool shows the block without running it."},
}

# The READMEs no `:docs_readmes` is declared for, each with its reason: the comparison of one cannot run as one build
# action. One README per line, in sorted order.
NOT_COMPARED = {
    "src/so/README.md": "Each of its mojo blocks links the whole engine, and docblocks compiles them one after another in one action, which the build farm ends (exit 137) before the last; the README examples tool builds each block in an action of its own.",
}
