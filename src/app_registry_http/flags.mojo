# =============================================================================
# app_registry_http/flags.mojo -- the registry's settings, as an app declares
#   them to app_framework.
# =============================================================================
#
# The registry is an app of its environment, registered under the name
# `registry` (docs/design/app_integration_framework.md, "Identity and
# permissions"), so it takes its command line through `app_framework`'s
# `AppFlags` like every app: the four environment settings (`--issuer-url`
# among them), `--app-id` and `--credential-key-ref` are the library's, and
# the registry declares its own two, both required, with no default:
#
#   --environment-id=ID     the environment's id: the name grammar with `-`,
#                           2 to 32 characters; every record must carry it
#   --organization-id=UUID  the registry's own organization, a hyphenated
#                           lowercase UUID; every record must name it
#
# `AppFlags.parse` refuses a bare word, a flag without `=`, an empty value, an
# unknown or repeated flag and a missing required one, with one line naming
# the flag and exit status 2. `registry_config` then refuses a value that
# breaks its grammar the same way: the error names the flag, never the value.
# Nothing is read from an environment variable or a file.
# =============================================================================

from app_framework import AppFlags, SettingDeclaration, SettingType
from app_record.text import is_joined_name, is_uuid

from app_registry_http.config import RegistryConfig

comptime SETTING_ENVIRONMENT_ID: StaticString = "environment_id"
comptime SETTING_ORGANIZATION_ID: StaticString = "organization_id"

comptime ENVIRONMENT_ID_MIN_LENGTH: Int = 2
comptime ENVIRONMENT_ID_MAX_LENGTH: Int = 32


def registry_settings() raises -> List[SettingDeclaration]:
    """The registry's declared settings, for `AppFlags.parse`."""
    var out = List[SettingDeclaration]()
    out.append(
        SettingDeclaration(
            name=String(SETTING_ENVIRONMENT_ID),
            kind=SettingType.string(),
            required=True,
            description=String("the id of the environment this registry serves"),
        )
    )
    out.append(
        SettingDeclaration(
            name=String(SETTING_ORGANIZATION_ID),
            kind=SettingType.string(),
            required=True,
            description=String("the registry's own organization; every record must name it"),
        )
    )
    return out^


def is_environment_id(s: String) -> Bool:
    """True when `s` is an environment id."""
    var n = s.byte_length()
    return n >= ENVIRONMENT_ID_MIN_LENGTH and n <= ENVIRONMENT_ID_MAX_LENGTH and is_joined_name(s, ord("-"))


def registry_config(flags: AppFlags) raises -> RegistryConfig:
    """The service's configuration from a line `AppFlags.parse` accepted with
    `registry_settings()`; raises naming the flag whose value breaks its
    grammar, or `--app-id` when it is missing."""
    var environment_id = flags.get_string(String(SETTING_ENVIRONMENT_ID)).value()
    if not is_environment_id(environment_id):
        raise Error("app_registry_http: invalid value for --environment-id=")
    var organization_id = flags.get_string(String(SETTING_ORGANIZATION_ID)).value()
    if not is_uuid(organization_id):
        raise Error("app_registry_http: invalid value for --organization-id=")
    return RegistryConfig(
        environment_id=environment_id^,
        organization_id=organization_id^,
        app_id=flags.app_id(),
    )
