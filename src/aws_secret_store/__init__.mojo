# =============================================================================
# aws_secret_store: the resolve seam over AWS Secrets Manager.
# =============================================================================
#
# `AwsSecretsManagerStore` (a `secret_store.SecretStore`) resolves a
# handle with GetSecretValue, through the generated
# `aws_secretsmanager.SecretsManagerClient` it is given, which carries
# the endpoint, the region, the credential source and the HTTP time budget;
# the package reads no environment and holds no credential.
#
# It holds no write verb, and nothing it depends on does: a target that
# resolves secrets and depends on this package has no writer in its closure.
#
#   * `AwsSecretsManagerStore[C, T]`   the resolve seam (aws_store.mojo).
#   * `AwsSecretRef`, `parse_aws_secret_ref`
#                                      the handle grammar: `<SecretId>` (a
#                                      name or a full ARN), or
#                                      `<SecretId>?versionStage=<label>` /
#                                      `?versionId=<id>` for a resolve
#                                      (aws_secret_ref.mojo).
#   * `AWS_STAGE_CURRENT`, `AWS_SELECTOR_VERSION_ID`,
#     `AWS_SELECTOR_VERSION_STAGE`     the grammar's words.
#
# RUNTIME. `resolve` takes the caller's reactor, as the trait says, and leaves
# it untouched: the generated client's aws_core transport builds and drives a
# `BlockingRuntime` of its own, so the call blocks its thread. Until aws_core
# takes its reactor from its caller, the store cannot be used on a worker
# thread of `WorkStealingRuntime`, where building a `BlockingRuntime` raises
# `NestedRuntimeError`.
#
# DEPENDENCIES: async_rt (the runtime trait and the reactor `resolve` takes),
# aws_secretsmanager (the client), aws_core (the
# credential-source trait), http_core (the connector trait),
# secret_store, crypto (the buffer wipe).
# =============================================================================

from .aws_secret_ref import (
    AWS_SELECTOR_VERSION_ID,
    AWS_SELECTOR_VERSION_STAGE,
    AWS_STAGE_CURRENT,
    AwsSecretRef,
    parse_aws_secret_ref,
)
from .aws_store import AwsSecretsManagerStore
