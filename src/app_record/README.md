# app_record

The registration record of the app integration framework: what an app
declares about itself in one environment (who it is, where it is, which
organization and person or team own it, the public keys it proves its own
identity with, the notifications it emits and the settings it takes as
flags), its strict JSON parser and checks, and its canonical form. The
record's shape and every rule are in
[docs/design/app_integration_framework.md](https://github.com/komira-ai/komira/blob/main/docs/design/app_integration_framework.md),
"The registration record".

The package does no I/O and keeps no state. It depends on `json` alone.

Every example below runs as a test when the package is built.

## Parse and render

`parse_record` takes a record body and gives an `AppRecord`, or raises the
first refusal. `render_record` writes the canonical form: one line of JSON with
no white space between tokens, the members in the order of the record's table
(`auth` and `status_url` left out when absent). The canonical form of a valid
record parses back to the same record and renders to the same bytes, so two
records are equal exactly when their canonical forms are.

```mojo
from std.testing import assert_equal, assert_true
from app_record import parse_record, render_record

var body = String(
    '{\n  "settings": [],\n  "name": "docs",\n  "environment_id": "demo",\n'
    '  "organization_id": "5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90",\n'
    '  "display_name": "Docs",\n  "description": "The product documentation site.",\n'
    '  "url": "https://docs.demo.example/",\n'
    '  "owner": {"team": "5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90"},\n'
    '  "notification_kinds": [],\n  "health_url": "https://docs.demo.example/"\n}'
)
var record = parse_record(body)
assert_true(record.is_pointer_only())

var canonical = render_record(record)
assert_equal(
    canonical,
    '{"name":"docs","environment_id":"demo",'
    '"organization_id":"5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90",'
    '"display_name":"Docs","description":"The product documentation site.",'
    '"url":"https://docs.demo.example/",'
    '"owner":{"team":"5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90"},'
    '"notification_kinds":[],"health_url":"https://docs.demo.example/","settings":[]}',
)
assert_equal(render_record(parse_record(canonical)), canonical)
```

## Refusals

A refusal is a `RecordError`: the registry's error `code`, the RFC 6901 JSON
Pointer `field` of the member at fault, and a `message` that never repeats the
submitted value. The checks run in the registry's order, so a body always gets
the same first refusal:

1. `body_too_large`, then `invalid_json` (not one JSON object);
2. `duplicate_key`, then the secret checks (`secret_field_refused`,
   `setting_value_refused`, `secret_value_refused`), then
   `cloud_field_refused`, each over the body in document order;
3. the schema (`unknown_field`, `missing_field`, `invalid_value`,
   `duplicate_entry` for equal credential keys), object by object;
4. the rules beyond the schema: the text rules (NFC, no control character,
   one line, no white space at either end), `duplicate_entry` for names,
   `reserved_kind`, `reserved_setting`, `secret_setting_not_ref`,
   `pointer_only_field`.

A record names no cloud provider and no cloud account: a member or an app,
kind or setting name holding `aws`, `azure`, `gcp`, `cloud account` and the
like is `cloud_field_refused`. `check_record` runs the same checks on a record
built in code.

```mojo
from std.testing import assert_equal
from app_record import (
    AppRecord,
    NotificationKind,
    Owner,
    SETTING_STRING,
    SettingDeclaration,
    check_record,
)

var settings = List[SettingDeclaration]()
settings.append(
    SettingDeclaration(
        name="database_password",
        type=String(SETTING_STRING),
        required=True,
        description="The database password.",
    )
)
var record = AppRecord(
    name="ledger",
    environment_id="demo",
    organization_id="5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90",
    display_name="Ledger",
    description="Expense reports and approvals.",
    url="https://ledger.demo.example/",
    owner=Owner.person("0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"),
    auth=None,
    notification_kinds=List[NotificationKind](),
    health_url="https://ledger.demo.example/healthz",
    status_url=None,
    settings=settings^,
)

var code = String("")
var field = String("")
try:
    check_record(record)
except e:
    code = e.code
    field = e.field
# A setting whose name says it holds a password must be a reference to it.
assert_equal(code, "secret_setting_not_ref")
assert_equal(field, "/settings/0/type")
```
