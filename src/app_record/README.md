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

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/app_record`, version 0.1.0 (`mopm.toml`). The library is `src/app_record/`, its tests are `tests/`. It depends on json, a sibling directory (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.json >=0.1,<0.2` as a dependency and holds none of that package's files: installing `app_record` installs it with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_held` | the coverage metrics this package holds at the 99% target, one per line (`line`, `branch`), read by the coverage gate |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/app_record:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.app_record-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:app_record` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
