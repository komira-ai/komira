"""The generated libraries whose sources are still committed.

`mojo_aws_client`, `mojo_gcp_client`, `mojo_proto_library` and
`mojo_db_proto_library` build a library from its generator's output, which the
build produces and nobody commits (defs.bzl). A library listed here is built
from its committed directory `generated/<name>/` instead, held to the
generator by `<name>_fresh`. The list only shrinks, and when it is empty it is
deleted.

Never add a line: a new generated library commits nothing, and one of `src/` has
its line in built.bzl. A line of a library of `src/` is refused when this package
loads (form_cases.bzl).

To convert a library: delete its line here and its `generated/<name>/` directory,
in one commit. Either half alone is refused: a
committed directory of a library that is not listed fails at load, and a listed
library with no directory fails when it is built.

Not listed: a library of a package with a `mopm.toml`. mopm reads a package's
sources from its committed files, so such a library commits its directory
(defs.bzl, `library_form`). Nor the libraries of the `tests` cell, whose
fixtures cover both forms: the form of one is whether it has a directory.

One label per line, sorted (`:transition_lint`).
"""

COMMITTED = [
    "komira//tools/build/proto-codegen/aws_endpoint_rules:endpoint_bindings",
    "komira//tools/build/proto-codegen/aws_query:komira_aws_tiny_ec2",
    "komira//tools/build/proto-codegen/aws_query:komira_aws_tiny_query",
    "komira//tools/build/proto-codegen/aws_query:komira_aws_tiny_query_client",
    "komira//tools/build/proto-codegen/aws_rest_json:komira_aws_tiny_rest",
    "komira//tools/build/proto-codegen/aws_rest_xml:komira_aws_tiny_xml",
    "komira//tools/build/proto-codegen/gcp_grpc:komira_gcp_tiny_grpc",
    "komira//tools/build/proto-codegen/gcp_rest:komira_gcp_nohost_rest",
    "komira//tools/build/proto-codegen/routes:komira_routes_fixture_messages",
]
