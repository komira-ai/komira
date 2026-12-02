# =============================================================================
# app_record/rules.mojo -- the rules beyond the schema.
# =============================================================================
#
# Step 9 of docs/design/app_integration_framework.md, "Validation order",
# over a record that passed the schema. Each rule is one pass over the record
# in document order, and the passes run in this order:
#
#   1. the Text rules (`invalid_value` at the text): `display_name`, the
#      top-level `description`, and each kind's and setting's `description`
#      * are in Unicode Normalization Form C;
#      * hold no `Cc` code point, except U+000A in the top-level description;
#      * hold no U+2028 or U+2029 in the one-line `display_name`;
#      * neither start nor end with a `White_Space` code point.
#   2. `duplicate_entry`: two kinds, or two settings, with one name; `field`
#      is the second's `name`.
#   3. `reserved_kind`: a kind named `health`.
#   4. `reserved_setting`: a setting named after a flag of the framework
#      library or of `http_auth` (app_record/words.mojo).
#   5. `secret_setting_not_ref`: a setting with a secret-looking name whose
#      type is not `secret_ref` (`field` its `type`), or a `secret_ref` whose
#      name does not end in `_ref` (`field` its `name`).
#   6. `pointer_only_field`: a record with no `auth` that declares kinds.
# =============================================================================

from std.collections import Set

from app_record.errors import (
    DUPLICATE_ENTRY,
    INVALID_VALUE,
    POINTER_ONLY_FIELD,
    RESERVED_KIND,
    RESERVED_SETTING,
    RecordError,
    SECRET_SETTING_NOT_REF,
)
from app_record.nfc import NfcCheck
from app_record.record import AppRecord, SETTING_SECRET_REF
from app_record.text import code_points, is_control, is_white_space
from app_record.words import RESERVED_KIND_NAME, is_reserved_setting, is_secret_looking


def _check_text(
    mut nfc: NfcCheck, s: String, ptr: String, allow_line_feed: Bool, one_line: Bool
) raises RecordError:
    var cps = code_points(s)
    for i in range(len(cps)):
        var cp = cps[i]
        if is_control(cp) and not (allow_line_feed and cp == 0x0A):
            raise RecordError(
                INVALID_VALUE, ptr, "the text holds a control character"
            )
        if one_line and (cp == 0x2028 or cp == 0x2029):
            raise RecordError(
                INVALID_VALUE, ptr, "the text must be one line"
            )
    if len(cps) > 0 and (is_white_space(cps[0]) or is_white_space(cps[len(cps) - 1])):
        raise RecordError(
            INVALID_VALUE, ptr, "the text starts or ends with white space"
        )
    if not nfc.is_nfc(s):
        raise RecordError(
            INVALID_VALUE, ptr, "the text is not in Unicode Normalization Form C"
        )


def _check_texts(record: AppRecord) raises RecordError:
    var nfc = NfcCheck()
    _check_text(nfc, record.display_name, "/display_name", False, True)
    _check_text(nfc, record.description, "/description", True, False)
    for i in range(len(record.notification_kinds)):
        _check_text(
            nfc,
            record.notification_kinds[i].description,
            String("/notification_kinds/") + String(i) + "/description",
            False,
            False,
        )
    for i in range(len(record.settings)):
        _check_text(
            nfc,
            record.settings[i].description,
            String("/settings/") + String(i) + "/description",
            False,
            False,
        )


def _check_unique_names(record: AppRecord) raises RecordError:
    var kinds = Set[String]()
    for i in range(len(record.notification_kinds)):
        ref name = record.notification_kinds[i].name
        if name in kinds:
            raise RecordError(
                DUPLICATE_ENTRY,
                String("/notification_kinds/") + String(i) + "/name",
                "two notification kinds have this name",
            )
        kinds.add(name)
    var settings = Set[String]()
    for i in range(len(record.settings)):
        ref name = record.settings[i].name
        if name in settings:
            raise RecordError(
                DUPLICATE_ENTRY,
                String("/settings/") + String(i) + "/name",
                "two settings have this name",
            )
        settings.add(name)


def _ends_with_ref(name: String) -> Bool:
    var b = name.as_bytes()
    var n = len(b)
    return (
        n >= 4
        and b[n - 4] == UInt8(ord("_"))
        and b[n - 3] == UInt8(ord("r"))
        and b[n - 2] == UInt8(ord("e"))
        and b[n - 1] == UInt8(ord("f"))
    )


def check_rules(record: AppRecord) raises RecordError:
    """Run the rules of the file header over `record`, which passed the
    schema, and raise the first refusal."""
    _check_texts(record)
    _check_unique_names(record)
    for i in range(len(record.notification_kinds)):
        if record.notification_kinds[i].name == RESERVED_KIND_NAME:
            raise RecordError(
                RESERVED_KIND,
                String("/notification_kinds/") + String(i) + "/name",
                "the kind name health is the registry's",
            )
    for i in range(len(record.settings)):
        if is_reserved_setting(record.settings[i].name):
            raise RecordError(
                RESERVED_SETTING,
                String("/settings/") + String(i) + "/name",
                "the setting is named after a flag the framework library owns",
            )
    for i in range(len(record.settings)):
        ref setting = record.settings[i]
        var is_ref = setting.type == SETTING_SECRET_REF
        if is_secret_looking(setting.name) and not is_ref:
            raise RecordError(
                SECRET_SETTING_NOT_REF,
                String("/settings/") + String(i) + "/type",
                "a setting with a secret-looking name must be a secret_ref",
            )
        if is_ref and not _ends_with_ref(setting.name):
            raise RecordError(
                SECRET_SETTING_NOT_REF,
                String("/settings/") + String(i) + "/name",
                "a secret_ref setting's name must end in _ref",
            )
    if record.is_pointer_only() and len(record.notification_kinds) > 0:
        raise RecordError(
            POINTER_ONLY_FIELD,
            "/notification_kinds",
            "a record without auth declares no notification kinds",
        )
