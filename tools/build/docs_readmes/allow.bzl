"""The disagreements of docblocks with the README examples tool that `:docs_readmes` waives, each with its reason
(tools/build/docs_readmes/README.md, "The allow list").

Keyed by the README's path from the repository root, then by the README line of the block. One README per entry and one
line per entry, each in its sorted place: a change that adds or deletes one edits its own lines. An entry whose line the two
tools agree on fails that README's `:docs_readmes`, so the list holds only what still differs.
"""

ALLOW = {
    "src/async_rt/README.md": {
        164: "The block opens a TCP socket on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback.",
        209: "The block opens TCP sockets on ::1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback.",
        312: "The block opens a UDP socket on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback.",
        947: "The block opens a TCP socket on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback.",
    },
    "src/broker_coordinator/README.md": {129: "The block opens a TCP listener on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback."},
    "src/http_core/README.md": {
        165: "The block opens a TCP socket on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback.",
        292: "The block opens a TCP socket on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback.",
        435: "The block opens a TCP socket on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback.",
    },
    "src/http_server/README.md": {
        118: "The block opens a TCP socket on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback.",
        368: "The block opens a TCP socket on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback.",
    },
    "src/libc/README.md": {760: "The block opens a UDP socket on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback."},
    "src/mysql_wire/README.md": {62: "The block opens a TCP socket on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback."},
    "src/net/README.md": {108: "The block opens TCP sockets on ::1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback."},
    "src/op_spill_rows/README.md": {69: "The block's hidden setup reads TEST_TMPDIR; docblocks gives a block only PATH, HOME, LC_ALL and NO_COLOR, so the spill directory is not there."},
    "src/operator_api/README.md": {41: "A fence with no language: docblocks refuses the page (fence-no-lang), and the README examples tool shows the block without running it."},
    "src/relay/README.md": {233: "The block opens a TCP socket on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback."},
    "src/s3_server/README.md": {114: "The block opens a TCP socket on 127.0.0.1; the docblocks sandbox refuses every socket but a unix one, and the README examples tool runs it with loopback."},
    "src/supervisor/README.md": {136: "The block runs `exec sleep 30` through the shell; the PATH docblocks gives a block holds only the tools docs.toml binds, so sleep is not found and the run is not timed out."},
    "src/tests/conformance/komira_sql_conformance/README.md": {88: "A fence with no language: docblocks refuses the page (fence-no-lang), and the README examples tool shows the block without running it."},
}
