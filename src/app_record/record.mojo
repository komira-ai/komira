# =============================================================================
# app_record/record.mojo -- the registration record's types.
# =============================================================================
#
# One `AppRecord` is what an app declares about itself in one environment
# (docs/design/app_integration_framework.md, "The registration record"). The
# fields are the record's members, under their JSON names; an optional member
# is an `Optional`. The record holds no setting value, no secret and no
# private key: a setting declaration has a name, a type, whether it is
# required and a description, and nothing else.
#
# The types hold whatever they are given. `parse_record` gives only records
# that passed every check; a record built in code is checked with
# `check_record` before it is trusted (codec.mojo).
# =============================================================================

# The `default_severity` values of a notification kind.
comptime SEVERITY_CRITICAL: StaticString = "critical"
comptime SEVERITY_ERROR: StaticString = "error"
comptime SEVERITY_INFO: StaticString = "info"
comptime SEVERITY_WARNING: StaticString = "warning"

# The `type` values of a setting declaration.
comptime SETTING_BOOLEAN: StaticString = "boolean"
comptime SETTING_DURATION: StaticString = "duration"
comptime SETTING_INTEGER: StaticString = "integer"
comptime SETTING_SECRET_REF: StaticString = "secret_ref"
comptime SETTING_STRING: StaticString = "string"
comptime SETTING_URL: StaticString = "url"

# The limits of the record's arrays.
comptime RECORD_MAX_CREDENTIAL_KEYS: Int = 4
comptime RECORD_MAX_NOTIFICATION_KINDS: Int = 64
comptime RECORD_MAX_SETTINGS: Int = 64


@fieldwise_init
struct Owner(Copyable, Equatable, Movable):
    """Who runs the app and receives its notifications: a person (`is_team`
    false) or a team (true), by the login system's UUID. The JSON form is
    `{"person": ID}` or `{"team": ID}`."""

    var is_team: Bool
    var id: String

    @staticmethod
    def person(var id: String) -> Self:
        return Self(is_team=False, id=id^)

    @staticmethod
    def team(var id: String) -> Self:
        return Self(is_team=True, id=id^)

    def __eq__(self, other: Self) -> Bool:
        return self.is_team == other.is_team and self.id == other.id


@fieldwise_init
struct CredentialKey(Copyable, Equatable, Movable):
    """A P-256 public key the app signs its own credential with: the JWK
    `{"kty": "EC", "crv": "P-256", "x": X, "y": Y}`, each coordinate 43
    base64url characters. There is no private member."""

    var x: String
    var y: String

    def __eq__(self, other: Self) -> Bool:
        return self.x == other.x and self.y == other.y


@fieldwise_init
struct Auth(Copyable, Equatable, Movable):
    """The record's `auth` member: the app takes identity tokens, and with
    credential keys it can also act as itself."""

    var credential_keys: List[CredentialKey]

    def __eq__(self, other: Self) -> Bool:
        return self.credential_keys == other.credential_keys


@fieldwise_init
struct NotificationKind(Copyable, Equatable, Movable):
    """A kind of notification the app emits: its `name`, its
    `default_severity` (a `SEVERITY_*` value) and a one-line
    `description`."""

    var name: String
    var default_severity: String
    var description: String

    def __eq__(self, other: Self) -> Bool:
        return (
            self.name == other.name
            and self.default_severity == other.default_severity
            and self.description == other.description
        )


@fieldwise_init
struct SettingDeclaration(Copyable, Equatable, Movable):
    """A setting the app takes as a flag: its `name`, its value `type` (a
    `SETTING_*` value), whether it is `required`, and a `description`. Never
    a value."""

    var name: String
    var type: String
    var required: Bool
    var description: String

    def __eq__(self, other: Self) -> Bool:
        return (
            self.name == other.name
            and self.type == other.type
            and self.required == other.required
            and self.description == other.description
        )


@fieldwise_init
struct AppRecord(Copyable, Equatable, Movable):
    """The registration record, member for member. `auth` absent makes a
    pointer-only entry; `status_url` is optional."""

    var name: String
    var environment_id: String
    var organization_id: String
    var display_name: String
    var description: String
    var url: String
    var owner: Owner
    var auth: Optional[Auth]
    var notification_kinds: List[NotificationKind]
    var health_url: String
    var status_url: Optional[String]
    var settings: List[SettingDeclaration]

    def is_pointer_only(self) -> Bool:
        """True when the record has no `auth`: a link in the launcher that
        takes no identity tokens."""
        return not self.auth

    def __eq__(self, other: Self) -> Bool:
        if Bool(self.auth) != Bool(other.auth):
            return False
        if self.auth and not (self.auth.value() == other.auth.value()):
            return False
        if Bool(self.status_url) != Bool(other.status_url):
            return False
        if self.status_url and self.status_url.value() != other.status_url.value():
            return False
        return (
            self.name == other.name
            and self.environment_id == other.environment_id
            and self.organization_id == other.organization_id
            and self.display_name == other.display_name
            and self.description == other.description
            and self.url == other.url
            and self.owner == other.owner
            and self.notification_kinds == other.notification_kinds
            and self.health_url == other.health_url
            and self.settings == other.settings
        )
