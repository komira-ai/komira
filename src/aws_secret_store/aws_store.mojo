# =============================================================================
# aws_secret_store/aws_store.mojo: `AwsSecretsManagerStore`, a
#   `SecretStore` over the generated Secrets Manager client.
# =============================================================================
#
# `resolve[RT](secret_ref, reactor)` parses the handle (aws_secret_ref.mojo) and sends one
# GetSecretValue for its SecretId, with its VersionId or VersionStage when
# the handle pins one (none: the service answers the AWSCURRENT version). The
# answer's SecretString bytes, or its SecretBinary bytes when it has no
# SecretString, become the `SecretValue`; an answer with neither raises.
#
# The reactor. `resolve` takes the caller's reactor, as the trait says, and
# leaves it untouched. The generated client (aws_secretsmanager, over
# aws_core) sends through an aws_core transport that builds and drives a
# `BlockingRuntime` of its own, so the call blocks its thread. Until aws_core
# takes its reactor from its caller, the store cannot be used on a worker
# thread of `WorkStealingRuntime`, where building a `BlockingRuntime` raises
# `NestedRuntimeError`.
#
# Every failure raises: a handle outside the grammar (not quoted), a request
# the client refuses, an error answer (`ResourceNotFoundException` for a
# missing secret or version, `InvalidRequestException` for one scheduled for
# deletion, `AccessDeniedException`, ...), a transport failure, a value over
# `MAX_SECRET_LEN`. The text names the handle and carries the generated
# client's error, which holds the status, the code and the service's message
# and never the response body; no text holds the value.
#
# Custody. The generated response holds the value as a `String` (or a
# `List[UInt8]`) the adapter cannot reach before it is parsed; the adapter
# copies it into the zeroizing `SecretValue`, wipes a SecretBinary buffer it
# owns, and lets the response drop. The response's `String` is not wiped
# (`String` has no secure wipe), and neither are the client's transport
# buffers.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from aws_core import AwsCredsSource
from aws_secretsmanager.aws_secretsmanager import (
    SecretsManagerClient,
    SecretsManagerGetSecretValueRequest,
    SecretsManagerGetSecretValueResponse,
)
from crypto import zeroize_list
from http_core.transport.io_stream import Connector
from secret_store import SecretStore, SecretValue

from .aws_secret_ref import AwsSecretRef, parse_aws_secret_ref


struct AwsSecretsManagerStore[C: Connector, T: AwsCredsSource](
    SecretStore, Movable, Deinitable
):
    """A `SecretStore` whose handle names a Secrets Manager secret, and
    optionally a version of it (module header). It owns the generated client
    it sends through; the client carries the endpoint, the region, the
    credential source and the HTTP time budget."""

    var _client: SecretsManagerClient[Self.C, Self.T]

    def __init__(out self, var client: SecretsManagerClient[Self.C, Self.T]):
        self._client = client^

    def resolve[
        RT: Runtime
    ](
        mut self, secret_ref: String, mut reactor: Reactor[RT.Sink]
    ) raises -> SecretValue:
        """The value of the version `secret_ref` names. Raises as the module
        header says. `reactor` is left untouched: the client's transport
        drives the call on a `BlockingRuntime` of its own (module header)."""
        var parsed: AwsSecretRef
        try:
            parsed = parse_aws_secret_ref(secret_ref)
        except e:
            raise Error(String("AwsSecretsManagerStore: ") + String(e))
        var req = SecretsManagerGetSecretValueRequest(parsed.secret_id.copy())
        req.version_id = parsed.version_id.copy()
        req.version_stage = parsed.version_stage.copy()
        var got: SecretsManagerGetSecretValueResponse
        try:
            got = self._client.get_secret_value(req)
        except e:
            raise Error(
                String("AwsSecretsManagerStore: resolve of secret_ref ")
                + secret_ref
                + " failed: "
                + String(e)
            )
        try:
            if got.secret_string:
                return SecretValue(got.secret_string.value().as_bytes())
            if got.secret_binary:
                var value = SecretValue(Span(got.secret_binary.value()))
                zeroize_list(got.secret_binary.value())
                return value^
        except e:
            if got.secret_binary:
                zeroize_list(got.secret_binary.value())
            raise Error(
                String("AwsSecretsManagerStore: resolve of secret_ref ")
                + secret_ref
                + " failed: "
                + String(e)
            )
        raise Error(
            String("AwsSecretsManagerStore: resolve of secret_ref ")
            + secret_ref
            + " failed: the answer holds neither a SecretString nor a"
            " SecretBinary"
        )
