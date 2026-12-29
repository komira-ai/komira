# =============================================================================
# app_registry_http/config.mojo -- what the service knows about its
#   environment, and the resources it asks the login service about.
# =============================================================================
#
# `RegistryConfig` is the environment's id, the registry's own organization
# and the registry's own app id (flags.mojo reads them from the command
# line). The tokens that reach the registry are verified by
# `app_framework.token_verifier`: issuer exactly `--issuer-url`, audience the
# registry's app id, ES256, at most 300 s of life, no leeway; a token from
# another environment's login service fails its `iss` check.
#
# Every call but Report health is checked live with the login service
# (`POST /v1/authz/check`), whose wire names a resource by an integer type
# and a UUID. The registry's resources are `app` (one app, by its name) and
# `app_list` (the environment's list of apps). Their ids are derived, never
# stored: a name-based UUID (version 8) of SHA-256 over the resource type,
# the environment id and the name, so an app has its id before it is
# registered, the same in every call, and two environments never share one.
# =============================================================================

from crypto import sha256
from uuid import Uuid

# The resource types this service asks about, on the login service's wire.
comptime RESOURCE_TYPE_APP: Int = 1
comptime RESOURCE_TYPE_APP_LIST: Int = 2


@fieldwise_init
struct RegistryConfig(Copyable, Movable):
    """The registry's environment (see the module header)."""

    var environment_id: String
    var organization_id: String
    var app_id: Uuid


def resource_id(resource_type: Int, environment_id: String, name: String) -> Uuid:
    """The id of a resource on the login service's wire (see the module
    header); `name` is empty for `app_list`."""
    var text = String("app_registry\x00") + String(resource_type) + "\x00" + environment_id + "\x00" + name
    var digest = sha256(Span(text.as_bytes()))
    var bytes = Array[UInt8, 16](fill=0)
    for i in range(16):
        bytes[i] = digest[i]
    bytes[6] = (bytes[6] & 0x0F) | 0x80  # version 8
    bytes[8] = (bytes[8] & 0x3F) | 0x80  # the RFC 9562 variant
    return Uuid(bytes)
