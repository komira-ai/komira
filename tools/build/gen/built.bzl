"""The generated libraries of //src that are built from their generator's output and commit none of it.

`library_form` (defs.bzl) refuses to load a generated library of //src that commits nothing and has no line here,
and one that commits its sources and has a line. So this list is what a check reads that looks at every Mojo
library, or at every Mojo file, of the checkout and would not see a library whose sources are a build output:

- //:pointer_lint_generated and //:runtime_choice_lint_generated read the output of each (//:mojo_tree, the root BUCK);
- //release:unpublished_cases counts each as a Mojo library (release/unpublished.bzl).

One label per line, sorted (form_cases.bzl).
"""

BUILT = [
    "komira//src/aws_apigatewayv2:aws_apigatewayv2",
    "komira//src/aws_dynamodb:aws_dynamodb",
    "komira//src/aws_dynamodbstreams:aws_dynamodbstreams",
    "komira//src/aws_ec2:aws_ec2",
    "komira//src/aws_ecr:aws_ecr",
    "komira//src/aws_ecs:aws_ecs",
    "komira//src/aws_iam:aws_iam",
    "komira//src/aws_lambda:aws_lambda",
    "komira//src/aws_logs:aws_logs",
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
    "komira//src/broker_proto:komira_broker_proto_generated",
    "komira//src/calendar_proto:komira_calendar_proto_generated",
    "komira//src/chat_proto:komira_chat_proto_generated",
    "komira//src/contacts_proto:komira_contacts_proto_generated",
    "komira//src/crm_proto:komira_crm_proto_generated",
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
    "komira//src/job_report_proto:komira_job_report_proto_generated",
    "komira//src/managed_mail_proto:komira_managed_mail_proto_generated",
    "komira//src/plan_proto:komira_plan_proto_generated",
    "komira//src/proto_codec:copy_hazard_proto",
    "komira//src/proto_codec:implicit_presence_proto",
    "komira//src/proto_codec:keyword_fields_proto",
    "komira//src/supervisor_proto:komira_supervisor_proto_generated",
    "komira//src/wkt:value_null_proto",
]

def built_outputs(built = BUILT):
    """`{path in the cell: generator target}` of `built`: each output at the directory a library that commits it has."""
    out = {}
    for label in built:
        package, name = label.removeprefix("komira//").split(":")
        out["{}/generated/{}".format(package, name)] = label + "_gen"
    return out
