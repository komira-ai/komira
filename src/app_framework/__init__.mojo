"""The library an app links to hook into its environment's central services
(docs/design/app_integration_framework.md, "The framework library").

| name | does |
|---|---|
| `AppFlags.parse` | reads the command line: the four environment settings, `--app-id`, `--credential-key-ref`, `--help`, `--version` and the declared settings; gives an `AppStart` (`app_flags.mojo`) |
| `AppFlags` | the accepted values, with typed getters for the declared settings (`app_flags.mojo`) |
| `AppStart` | run, or what to print where and the exit status (`app_flags.mojo`) |
| `SettingDeclaration`, `SettingType` | a setting the app declares and its type (`settings.mojo`) |
| `credential_key` | the app credential's private key, read through `--credential-key-ref` (`credential.mojo`) |
| `credential_source` | the app credential's refreshing source (`credential.mojo`) |
| `token_verifier` | the ES256 verifier of the app's own API (`token_verifier.mojo`) |
| `permission_check` | the live permission check bound to this app (`permission_check.mojo`) |
| `ServiceTokens` | one service token per target, from the login service, refreshed 60 s before it expires (`service_tokens.mojo`) |
| `ServiceTokenCall`, `ServiceTokenReply`, `ServiceTokenTransport` | the service token call on the wire and its transport (`service_tokens.mojo`) |

Nothing here reads an environment variable or a file, and nothing signs or
verifies outside `jose` (through `http_auth`, `identity_token` and
`authz_live`).
"""

from .app_flags import (
    EXIT_REFUSED,
    FLAG_APP_ID,
    FLAG_CREDENTIAL_KEY_REF,
    FLAG_HELP,
    FLAG_ISSUER_URL,
    FLAG_NOTIFICATIONS_URL,
    FLAG_REGISTRY_URL,
    FLAG_RELAY_URL,
    FLAG_VERSION,
    AppFlags,
    AppStart,
    reserved_setting_names,
)
from .credential import (
    CREDENTIAL_KEY_BYTES,
    CREDENTIAL_ORG,
    credential_key,
    credential_source,
)
from .permission_check import permission_check
from .service_tokens import (
    APP_CREDENTIAL_HEADER,
    SERVICE_TOKEN_METHOD,
    SERVICE_TOKEN_PATH,
    SERVICE_TOKEN_TARGET_MAX_BYTES,
    ServiceTokenCall,
    ServiceTokenReply,
    ServiceTokens,
    ServiceTokenTransport,
)
from .settings import (
    ENVIRONMENT_URL_MAX_BYTES,
    SETTING_DESCRIPTION_MAX_CODE_POINTS,
    SETTING_DURATION_MAX_S,
    SETTING_NAME_MAX_BYTES,
    SETTING_SECRET_REF_MAX_BYTES,
    SETTING_STRING_MAX_BYTES,
    SETTING_URL_MAX_BYTES,
    SettingDeclaration,
    SettingType,
)
from .token_verifier import (
    IDENTITY_JWKS_PATH,
    TOKEN_ANCHOR_NAME,
    token_verifier,
)
