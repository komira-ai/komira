# =============================================================================
# app_record -- the app registration record: its types, its strict JSON
#   parser and checks, and its canonical renderer.
# =============================================================================
#
# The record is what an app declares about itself in one environment: who it
# is, where it is, which organization and person or team own it, the public
# keys it proves its own identity with, the notifications it emits and the
# settings it takes as flags (docs/design/app_integration_framework.md, "The
# registration record"). This package holds:
#
#   * `AppRecord`, `Owner`, `Auth`, `CredentialKey`, `NotificationKind`,
#     `SettingDeclaration` and the `SEVERITY_*` and `SETTING_*` values
#     (record.mojo);
#   * `parse_record`, the strict parser, which checks a body in the
#     registry's order and raises the first refusal as a `RecordError` with
#     the registry's code and the JSON Pointer of the member at fault;
#     `render_record`, the canonical form; `check_record`, the same checks for
#     a record built in code (codec.mojo);
#   * the refusal codes (errors.mojo).
#
# The checks refuse what a record must never hold: a member it does not
# define, a value in a setting declaration, a secret-looking member or value,
# a private key, and any name of a cloud provider or a cloud account.
#
# It does no I/O and keeps no state. It depends on `json` alone.
# =============================================================================

from app_record.codec import (
    RECORD_MAX_DOCUMENT_BYTES,
    check_record,
    parse_record,
    render_record,
)
from app_record.errors import (
    BODY_TOO_LARGE,
    CLOUD_FIELD_REFUSED,
    DUPLICATE_ENTRY,
    DUPLICATE_KEY,
    INVALID_JSON,
    INVALID_VALUE,
    MISSING_FIELD,
    POINTER_ONLY_FIELD,
    RESERVED_KIND,
    RESERVED_SETTING,
    RecordError,
    SECRET_FIELD_REFUSED,
    SECRET_SETTING_NOT_REF,
    SECRET_VALUE_REFUSED,
    SETTING_VALUE_REFUSED,
    UNKNOWN_FIELD,
)
from app_record.record import (
    AppRecord,
    Auth,
    CredentialKey,
    NotificationKind,
    Owner,
    RECORD_MAX_CREDENTIAL_KEYS,
    RECORD_MAX_NOTIFICATION_KINDS,
    RECORD_MAX_SETTINGS,
    SETTING_BOOLEAN,
    SETTING_DURATION,
    SETTING_INTEGER,
    SETTING_SECRET_REF,
    SETTING_STRING,
    SETTING_URL,
    SEVERITY_CRITICAL,
    SEVERITY_ERROR,
    SEVERITY_INFO,
    SEVERITY_WARNING,
    SettingDeclaration,
)
