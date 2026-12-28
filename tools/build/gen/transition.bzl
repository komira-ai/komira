"""The generated libraries whose sources are still committed.

`mojo_aws_client`, `mojo_gcp_client`, `mojo_proto_library` and
`mojo_db_proto_library` build a library from its generator's output, which the
build produces and nobody commits (defs.bzl). A library listed here is built
from its committed directory `generated/<name>/` instead, held to the
generator by `<name>_fresh`. The list only shrinks, and when it is empty it is
deleted.

Never add a line: a new generated library commits nothing and needs no entry.

To convert a library: delete its line here and its `generated/<name>/`
directory, in one commit. Either half alone is refused: a committed directory
of a library that is not listed fails at load, and a listed library with no
directory fails when it is built. The same commit adds the library's line to
//:mojo_tree (the root BUCK), so that the lints over every Mojo file go on
reading its generated sources.

Not listed: a library of a package with a `mopm.toml`. mopm reads a package's
sources from its committed files, so such a library commits its directory
(defs.bzl, `library_form`). Nor the libraries of the `tests` cell, whose
fixtures cover both forms: the form of one is whether it has a directory.

One label per line, sorted (`:transition_lint`).
"""

COMMITTED = [
    "komira//src/aws_apigatewayv2:aws_apigatewayv2",
    "komira//src/aws_dynamodb:aws_dynamodb",
    "komira//src/aws_dynamodbstreams:aws_dynamodbstreams",
    "komira//src/aws_ec2:aws_ec2",
    "komira//src/aws_ecr:aws_ecr",
    "komira//src/aws_ecs:aws_ecs",
    "komira//src/aws_iam:aws_iam",
    "komira//src/aws_lambda:aws_lambda",
    "komira//src/aws_pricing:aws_pricing",
    "komira//src/aws_route53:aws_route53",
    "komira//src/aws_s3:aws_s3",
    "komira//src/aws_scheduler:aws_scheduler",
    "komira//src/aws_secretsmanager:aws_secretsmanager",
    "komira//src/aws_servicequotas:aws_servicequotas",
    "komira//src/aws_ses:aws_ses",
    "komira//src/aws_sesv2:aws_sesv2",
    "komira//src/aws_sns:aws_sns",
    "komira//src/aws_sqs:aws_sqs",
    "komira//src/db_sqlite:records_db",
    "komira//src/gcp_apigateway:gcp_apigateway",
    "komira//src/gcp_artifactregistry:gcp_artifactregistry",
    "komira//src/gcp_cloudbilling:gcp_cloudbilling",
    "komira//src/gcp_cloudresourcemanager:gcp_cloudresourcemanager",
    "komira//src/gcp_cloudscheduler:gcp_cloudscheduler",
    "komira//src/gcp_compute:gcp_compute",
    "komira//src/gcp_firestore:komira_gcp_firestore_listen",
    "komira//src/gcp_firestore:komira_gcp_firestore_v1",
    "komira//src/gcp_iam:gcp_iam",
    "komira//src/gcp_logging:gcp_logging",
    "komira//src/gcp_monitoring_client:gcp_monitoring_client",
    "komira//src/gcp_run:gcp_run",
    "komira//src/gcp_secretmanager:gcp_secretmanager",
    "komira//src/gcp_serviceusage:gcp_serviceusage",
    "komira//src/gcp_storage:gcp_storage",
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
