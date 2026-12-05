# =============================================================================
# app_registry_http -- the app registry's `/v1/apps` wire: register, update,
#   retire, list, get, history and report health, over a `RegistryStore`.
# =============================================================================
#
# The calls and their rules are docs/design/app_integration_framework.md,
# "The v1 wire" and "Errors". This package holds:
#
#   * `RegistryService`, the dispatcher: each request is checked in the
#     design's validation order, its token by http_auth's
#     `BearerJwtMiddleware` over `app_framework.token_verifier`, its
#     permission by the login service's live check
#     (`app_framework.permission_check`), its state by the store
#     (service.mojo);
#   * the shape of a request: its call, name, query and body (request.mojo,
#     body.mojo), the page cursor (cursor.mojo), and the JSON replies and
#     error envelope (replies.mojo, wire_error.mojo);
#   * the health each app last reported (health.mojo);
#   * the registry's settings and configuration (flags.mojo, config.mojo),
#     and the clock and app id sources (sources.mojo).
#
# A token says only who the caller is: no role is read from it. Every call
# but Report health is asked of the login service, and a deny is never kept.
# The registry returns no secret: a record holds public keys only.
# =============================================================================

from app_registry_http.config import (
    RESOURCE_TYPE_APP,
    RESOURCE_TYPE_APP_LIST,
    RegistryConfig,
    resource_id,
)
from app_registry_http.cursor import CURSOR_LIFETIME_S
from app_registry_http.flags import (
    SETTING_ENVIRONMENT_ID,
    SETTING_ORGANIZATION_ID,
    registry_config,
    registry_settings,
)
from app_registry_http.health import HEALTH_UNKNOWN, Health, HealthBoard
from app_registry_http.request import OTHER_BODY_MAX_BYTES, RECORD_BODY_MAX_BYTES
from app_registry_http.service import RegistryService
from app_registry_http.sources import (
    AppIdSource,
    FixedRegistryClock,
    RegistryClock,
    SystemRegistryClock,
    UuidV7AppIds,
)
from app_registry_http.wire_error import WireError
