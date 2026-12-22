"""The disagreements of docblocks with the README examples tool that `:docs_readmes` waives, each with its reason
(tools/build/docs_readmes/README.md, "The allow list").

Keyed by the README's path from the repository root, then by the README line of the block. One README per entry and one
line per entry, each in its sorted place: a change that adds or deletes one edits its own lines. An entry whose line the two
tools agree on fails that README's `:docs_readmes`, so the list holds only what still differs.
"""

ALLOW = {
    "src/async_rt/README.md": {
        145: "The block opens a TCP socket on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback.",
        178: "The block opens TCP sockets on ::1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback.",
    },
    "src/batch_eval/README.md": {73: "A fence with no language: docblocks refuses the page (fence-no-lang), and the README examples tool shows the block without running it."},
    "src/eval/README.md": {38: "A fence with no language: docblocks refuses the page (fence-no-lang), and the README examples tool shows the block without running it."},
    "src/http_core/README.md": {
        230: "The block opens a TCP socket on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback.",
        372: "The block opens a TCP socket on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback.",
    },
    "src/mysql_wire/README.md": {55: "The block opens a TCP socket on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback."},
    "src/net/README.md": {105: "The block opens TCP sockets on ::1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback."},
    "src/op_spill_rows/README.md": {69: "The block's hidden setup reads TEST_TMPDIR; docblocks gives a block only PATH, HOME, LC_ALL and NO_COLOR, so the spill directory is not there."},
    "src/operator_api/README.md": {41: "A fence with no language: docblocks refuses the page (fence-no-lang), and the README examples tool shows the block without running it."},
    "src/relay/README.md": {233: "The block opens a TCP socket on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback."},
    "src/so/README.md": {
        350: "The block reads test_tmpdir(), which reads TEST_TMPDIR; docblocks gives a block only PATH, HOME, LC_ALL and NO_COLOR, so the directory is not there.",
        381: "The block reads test_tmpdir(), which reads TEST_TMPDIR; docblocks gives a block only PATH, HOME, LC_ALL and NO_COLOR, so the directory is not there.",
        603: "The block reads test_tmpdir(), which reads TEST_TMPDIR; docblocks gives a block only PATH, HOME, LC_ALL and NO_COLOR, so the directory is not there.",
    },
    "src/supervisor/README.md": {132: "The block runs `exec sleep 30` through the shell; the PATH docblocks gives a block holds only the tools docs.toml binds, so sleep is not found and the run is not timed out."},
    "src/tests/conformance/komira_sql_conformance/README.md": {88: "A fence with no language: docblocks refuses the page (fence-no-lang), and the README examples tool shows the block without running it."},
}
