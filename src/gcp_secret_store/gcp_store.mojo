# =============================================================================
# gcp_secret_store/gcp_store.mojo: `GcpSecretManagerStore`, the resolve
#   seam over the generated Secret Manager client.
# =============================================================================
#
# `resolve[RT](secret_ref, reactor)` parses the handle (gcp_secret_ref.mojo) and sends one
# AccessSecretVersion for the version it names, `latest` when it names the
# secret. The payload's bytes become the `SecretValue`. The answer must
# carry the payload's `dataCrc32c`, and the bytes' CRC32C must equal it, or
# the resolve raises: a value damaged on the way is never handed to a
# connector. The service keeps a checksum for every version (the one the
# writer sent, or one it computes when AddSecretVersion carried none, per
# the SecretPayload reference) and returns it with each access, so an
# answer without one is not the service's and is refused rather than read
# unchecked. An answer with no payload raises.
#
# Every failure raises: a handle outside the grammar (not quoted), an error
# answer (NOT_FOUND for a missing secret or version, PERMISSION_DENIED,
# UNAUTHENTICATED, ...), a transport failure, a value over
# `MAX_SECRET_LEN`, a missing checksum or a mismatched one. The text names
# the handle and carries the generated client's error (gcp_core's
# `gcp_status_error`: the verb, the method, the status and its code, never
# the body); no text holds the value.
#
# The store starts no runtime (docs/design/work_stealing_runtime.md, "A
# library never picks or starts a runtime"). Each resolve takes the reactor
# from its caller and sends on it; it returns with the answer, or at the
# client's own deadline (the `HttpClientConfig` the caller built it with). A
# synchronous program passes the reactor of the `BlockingRuntime` it built.
# The generated client drives the per-core `Reactor` (the `ReactorHandle`
# that `HttpClient` sends on), so that is what a resolve takes, and it is the
# reactor secret_store's `SecretStore.resolve` takes: the store conforms to
# that trait.
#
# Custody: the adapter wipes the payload buffer it reads the value from
# (`zeroize_list`) once the `SecretValue` holds it. The client's response
# text and transport buffers are not wiped.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from crypto import zeroize_list
from gcp_core import GcpTokenSource
from gcp_secretmanager.service import (
    AccessSecretVersionRequest,
    AccessSecretVersionResponse,
    SecretManagerServiceClient,
)
from http_core.transport.io_stream import Connector
from secret_store import SecretStore, SecretValue

from .gcp_secret_ref import GcpSecretRef, crc32c, parse_gcp_secret_ref

comptime _STORE = "GcpSecretManagerStore: "


struct GcpSecretManagerStore[C: Connector, T: GcpTokenSource](
    SecretStore, Movable, Deinitable
):
    """A `SecretStore` whose handle is a Secret Manager secret or version name
    (module header). It owns the generated client it sends through; the
    client carries the endpoint, the token source and the HTTP time budget.
    It owns no runtime: each resolve sends on the caller's reactor."""

    var _client: SecretManagerServiceClient[Self.C, Self.T]

    def __init__(
        out self, var client: SecretManagerServiceClient[Self.C, Self.T]
    ):
        self._client = client^

    def resolve[
        RT: Runtime
    ](
        mut self, secret_ref: String, mut reactor: Reactor[RT.Sink]
    ) raises -> SecretValue:
        """The value of the version `secret_ref` names (`latest` for a
        secret), sent on `reactor`, the reactor of the caller's runtime `RT`.
        Raises as the module header says."""
        var parsed: GcpSecretRef
        try:
            parsed = parse_gcp_secret_ref(secret_ref)
        except e:
            raise Error(String(_STORE) + String(e))
        var got: AccessSecretVersionResponse
        try:
            got = self._client.access_secret_version[RT](
                AccessSecretVersionRequest(parsed.version_name()), reactor
            )
        except e:
            raise Error(
                String(_STORE)
                + "resolve of secret_ref "
                + secret_ref
                + " failed: "
                + String(e)
            )
        if not got.payload:
            raise Error(
                String(_STORE)
                + "resolve of secret_ref "
                + secret_ref
                + " failed: the answer has no payload"
            )
        ref payload = got.payload.value()
        if not payload.data_crc32c:
            zeroize_list(payload.data)
            raise Error(
                String(_STORE)
                + "resolve of secret_ref "
                + secret_ref
                + " failed: the answer carries no dataCrc32c to check the"
                " payload against"
            )
        if Int64(Int(crc32c(Span(payload.data)))) != payload.data_crc32c.value():
            zeroize_list(payload.data)
            raise Error(
                String(_STORE)
                + "resolve of secret_ref "
                + secret_ref
                + " failed: the payload's CRC32C is not the dataCrc32c the"
                " answer carries"
            )
        try:
            var value = SecretValue(Span(payload.data))
            zeroize_list(payload.data)
            return value^
        except e:
            zeroize_list(payload.data)
            raise Error(
                String(_STORE)
                + "resolve of secret_ref "
                + secret_ref
                + " failed: "
                + String(e)
            )
