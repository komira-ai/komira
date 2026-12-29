# =============================================================================
# gcp_secret_store: the resolve seam over GCP Secret Manager.
# =============================================================================
#
# `GcpSecretManagerStore` resolves a handle with AccessSecretVersion, on
# the reactor its caller passes, and checks the payload's CRC32C, through
# the generated `gcp_secretmanager.SecretManagerServiceClient` it is
# given, which carries the endpoint, the token source and the HTTP time
# budget; the package reads no environment and holds no credential.
#
# It holds no write verb, and nothing it depends on does: a target that
# resolves secrets and depends on this package has no writer in its closure.
#
#   * `GcpSecretManagerStore[C, T]`   the resolve seam (gcp_store.mojo).
#   * `GcpSecretRef`, `parse_gcp_secret_ref`, `GCP_VERSION_LATEST`
#                                     the handle grammar: a secret or version
#                                     resource name, global or regional
#                                     (gcp_secret_ref.mojo).
#   * `crc32c`                        the payload checksum.
#
# DEPENDENCIES: gcp_secretmanager (the client), gcp_core (the
# token-source trait), async_rt (the `Runtime` trait and the `Reactor`
# a resolve takes from its caller), http_core (the connector trait), secret_store,
# crypto (the buffer wipe).
# =============================================================================

from .gcp_secret_ref import (
    GCP_VERSION_LATEST,
    GcpSecretRef,
    crc32c,
    parse_gcp_secret_ref,
)
from .gcp_store import GcpSecretManagerStore
