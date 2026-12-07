# The app integration framework: the registration record, the environment settings, the registry's v1 wire and its errors

Status: design; the record, the registry's store and its wire are built (the `app_record`, `app_registry` and
`app_registry_http` packages). This document is the contract for how an app hooks into an environment's central
services. It defines:

- the **registration record**: what an app declares about itself, with its JSON schema;
- the **settings**: the four every app takes from its environment, and the ones an app declares, as flags;
- the **registry's wire**, `/v1/apps`: register, update, retire, list, read, history and health;
- the **errors** of that wire, and the **framework library** an app links.

It does not define login or notifications. Those have their own designs, and this one builds on them without
restating them:

- **Login** is `docs/design/login_system.md` (komira-ai/komira#2310): sessions, identity tokens, service tokens and
  live permission checks. Identity tokens say only who the caller is and last 300 seconds; every permission is
  checked on each call. There is no OpenID Connect issuer, no client-credentials grant, no roles in a token and no
  removal notice.
- **Notifications** are `docs/design/notification_service.md` (komira-ai/komira#2311): publish, the inbox,
  acknowledge, resolve, history, subscriptions and push.

None of the pieces is built but the record, the registry's store and its wire: the Mojo package `app_record` holds
the record's types, its strict parser (steps 6 to 9 of [Validation order](#validation-order)) and its canonical form;
`app_registry` holds the registry's append-only store of record versions (in memory, and on Postgres or SQLite through
`db`), which applies step 12 and [the base_version rule](#the-base_version-rule) and passes a Retire on through two
ports, the issuer's and the notification service's; and `app_registry_http` serves the `/v1/apps` calls over that
store, in the validation order, with the token checked by `app_framework`'s verifier and every call but Report health
asked of the login service. Its health is what each app last pushed, kept in memory: the poller and the health
notifications are not built. The pieces build on komira packages
in the states [HTTP authentication](http_auth.md) gives:
`jwks`, `json` and `jose` (verify, sign, the key ring, the EC key id) are built, and so is `http_auth`'s ES256
trust anchor with `typ` `JWT` and leeway 0.

**Tags.** Every shape here is a **[proposal]** that waits on decision **D12** of the project's maintainers, unless a
line names another decision. [Open decisions](#open-decisions) lists each decision, what it governs and whether it
is settled. A line marked **[decided here]** is a choice this document makes where nothing else decides the case;
each says why.

## What is it for, and what is out of scope?

An organization runs several services ("apps") and wants one sign-in, one place where alerts land, and one list of
what exists. The framework is how an app hooks into that:

1. The app declares itself once, in a **registration record**: who it is, where it is, which organization and
   person own it, the keys it proves its own identity with, the alerts it emits and the settings it needs.
2. The app takes **four environment settings** that point it at the central services, as command-line flags.
3. The app, and the people and tools that manage it, call the **registry's wire under `/v1/apps`**. Identity and
   permissions come from the login system; alerts go to the notification service.

An **environment** is one deployment of the central services: the login service, the registry, the notification
service and the relay. An app is registered in exactly one environment and talks only to that environment's
services. Several environments are several independent instances of the same model.

**One registry.** The registry here is the login system's app registry (its slice W10: "apps, the public keys
registered for each, and app grants"). This document defines that registry's record and its `/v1/apps` wire; the
login system defines how it uses the record to mint tokens and check permissions. There is no second store of apps.
[decided here: two stores of apps would disagree about which apps exist]

Two clients of the wire are named below. The **hub** is the web app where a person signs in once and finds every
app: its **launcher** lists the active records (name, link, health) and its inbox shows the person's notifications.
The hub is an ordinary registered app. A **command-line tool** for administrators signs in with the login
system's device login, then exchanges that session for an identity token for the registry
(`POST /v1/identity/token` with `appName` `registry`), and calls the same wire with it.

Out of scope here: how an app is deployed (the registry is a catalog; it never deploys, starts, stops or upgrades
anything), sign-in, sessions, identity and service tokens, grants and the permission check (all the login system's),
the notification calls (the notification service's), the relay's own wire, any user interface, and fan-out across
environments.

## The registration record

The record is one JSON object. Its members, in the order the registry renders them:

| member | type | required | per environment | rule |
|---|---|---|---|---|
| `name` | string | yes | no | the app's name ([Names](#names)). Immutable |
| `environment_id` | string | yes | yes | the environment the record belongs to; must equal the registry's own id. Immutable |
| `organization_id` | string | yes | yes | the login system's id of the organization that owns the app: a hyphenated lowercase UUID. Immutable. It is the `org` of every identity token minted for the app |
| `display_name` | string | yes | no | 1 to 64 code points, one line ([Text](#text)) |
| `description` | string | yes | no | 0 to 500 code points ([Text](#text)) |
| `url` | string | yes | yes | where a person opens the app ([URLs](#urls)) |
| `owner` | object | yes | yes | exactly one of `{"person": USER_ID}` or `{"team": ORG_ID}`, login-system ids: who runs the app and receives its notifications |
| `auth` | object | no | yes | the app takes identity tokens. Absent means a [pointer-only entry](#pointer-only-entries) |
| `notification_kinds` | array | yes | yes | 0 to 64 kinds, each `{name, default_severity, description}` |
| `health_url` | string | yes | yes | a URL whose 2xx reply means the app is up ([Health](#health)) |
| `status_url` | string | no | yes | a page a person reads for status; shown in the launcher, never polled |
| `settings` | array | yes | no | 0 to 64 declarations, each `{name, type, required, description}`: names and types only, never values |

The registry gives each app an **app id** at Register: a UUID, never reused, carried in the
[version envelope](#the-v1-wire) as `app_id`, never inside the record. It is the `aud` of every identity token for
the app and the `sub` of the app's own service tokens (login system, "Identity tokens"). The name is for people and
paths; the id is for tokens.

`auth` holds one member:

| member | type | rule |
|---|---|---|
| `credential_keys` | array | 0 to 4 public keys the app signs its own credential with, each a JWK `{"kty": "EC", "crv": "P-256", "x", "y"}` with `x` and `y` 43 base64url characters. The key id is not stored: it is derived, `base64url(SHA-256(x \|\| y))`, as the login system derives it |

- A record **with `auth`** is an app people sign in to: the login service mints identity tokens whose `aud` is its
  app id (the login system's `POST /v1/identity/token`), and the app verifies them.
- With **one or more `credential_keys`** the app can also act as itself: it signs its own credential with one of
  these keys, and the login service mints it service tokens (`POST /v1/identity/service-token`) for the targets an
  administrator of each target's organization has granted it. That is how it publishes notifications and reports
  its health. Up to four keys let an app publish its next key before it switches to it.
- Only public keys are accepted. A key with a private member (`d`) is refused (`secret_field_refused`).

**[decided here]** The record carries public keys, not a URL the login service fetches them from. The login system
says the keys are "registered for each" app; carrying them in the record makes the registry their one source and
keeps a fetch, its timeouts and its failures out of the login path.

**[decided here]** The record has no roles member. The login system gives each membership one role and checks every
permission live, so an app-declared role list would have no reader. If one is needed later it is an additive
member.

### Which members are per environment

`environment_id`, `organization_id`, `url`, `owner`, `auth`, `notification_kinds` (it must be empty without
`auth`), `health_url` and `status_url` differ from one environment to the next. Everything else is the same for the app in every environment. The record is not split in
two: with one environment there is nothing to share yet. Marking the members now keeps a later split additive (a
shared part and a per-environment part, each a subset of today's members).

### Names

| what | grammar | length |
|---|---|---|
| app `name`, `environment_id` | `^[a-z][a-z0-9]*(-[a-z0-9]+)*$`: lowercase ASCII letters and digits, single hyphens between them, starting with a letter | name 2 to 40, environment id 2 to 32 |
| kind and setting `name` | `^[a-z][a-z0-9]*(_[a-z0-9]+)*$`: the same with single underscores | kinds 1 to 63 (the notification service's limit), settings 1 to 64 |
| `organization_id`, `owner.person`, `owner.team` | a UUID: `^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$` | 36 |

- An app `name` is unique in its environment and is **never reused**, not even after Retire: notifications and
  history name it. A Register of a retired name is refused (`name_retired`). [decided here]
- The central services are registered like any app, under the names `registry`, `notifications` and `relay`
  ([Bootstrap](#bootstrap)). Only `registry` exists from the first start; the other two are ordinary names, which
  the bootstrap's administrator registers first.
- The kind name `health` is reserved: the registry publishes it for the app ([Health](#health)).
- The setting names of [the library's flags](#the-flags-the-library-owns) are reserved.
- Kind and setting names are each unique within their array.

### Text

Every text member (`display_name`, `description`, the nested `description`s, and a Report health `detail`) is a
UTF-8 string, counted in Unicode code points, that:

- is in Unicode Normalization Form C, so two equal-looking texts are equal code point for code point;
- holds no character of general category `Cc` (U+0000 to U+001F, U+007F to U+009F), except U+000A (line feed) in
  the record's top-level `description`;
- holds no U+2028 or U+2029 in a one-line member (`display_name`, `detail`);
- has no leading or trailing character with the Unicode `White_Space` property.

The nested `description` of a kind or setting is 1 to 200 code points. [decided here: NFC makes record equality,
which Register and Update idempotency rest on, well defined]

### URLs

Every URL member (`url`, `health_url`, `status_url`) matches this grammar, which the schema's `https_url` pattern
holds:

- `https://`, then a host of DNS labels: each label 1 to 63 of `a-z`, `0-9`, `-`, not starting or ending with `-`,
  labels joined by `.`, the last label starting with a letter. No IP literal, no userinfo, no uppercase.
- An optional port `:1` to `:65535`, no leading zero.
- An optional path from `/` and an optional query from `?`, both of RFC 3986's unreserved characters, its reserved
  characters but `#`, `@`, `[` and `]` (and `?` in the path), and `%`, exactly the classes of the schema's pattern:
  a `%` is not checked for two hex digits after it.
- At most 2048 characters; the grammar is ASCII, so that is also 2048 bytes.

A URL is stored as sent and compared byte for byte; nothing is normalized. Nothing in a record names a cloud
provider or a cloud account: a URL is where the app is, not how it was deployed. [decided here: DNS names only keeps
the registry's poller off addresses nobody registered by name, and no normalization keeps comparison exact]

### Settings

A setting declaration says that the app needs a value, what kind of value, and whether it may be left out:

| member | type | rule |
|---|---|---|
| `name` | string | see [Names](#names); the flag is the name with `_` turned into `-`: `database_url` is `--database-url` |
| `type` | string | one of `string`, `integer`, `boolean`, `duration`, `url`, `secret_ref` |
| `required` | boolean | `false` means the app starts without it and turns the feature off (an environment with no job service leaves `jobs_url` out) |
| `description` | string | what the value is, 1 to 200 code points |

The value types, as the library's flag parser reads them:

| type | value on the flag |
|---|---|
| `string` | 1 to 4096 bytes of UTF-8 holding no `Cc` character |
| `integer` | `-?(0\|[1-9][0-9]*)` within the signed 64-bit range; `-0` is refused |
| `boolean` | `true` or `false` |
| `duration` | `(0\|[1-9][0-9]*)` and one unit, `s`, `m` or `h` (`0s`, `90s`, `30m`, `1h`), at most 2<sup>31</sup> seconds; no compound forms like `1h30m` |
| `url` | an absolute URI (RFC 3986: a scheme, `:`, and the rest), at most 4096 bytes; the scheme is the app's to check. A password in it (`user:pass@`) is refused: a credential is a `secret_ref` |
| `secret_ref` | a reference the app resolves in its secret store, 1 to 1024 bytes of printable ASCII; never the secret itself |

**The record holds no values.** Any signed-in member of the environment can list records, so a database URL, a
password or a key never enters the registry. Whoever deploys the app (a person today) passes the values as flags. A
setting whose value is a credential is a `secret_ref`, and its name ends in `_ref`, so the flag that carries it
says it carries a reference: `--database-password-ref=...`.

### What the registry refuses as secret-looking

A **secret-looking word** is, exactly, one of `secret`, `secrets`, `password`, `passwords`, `passwd`,
`passphrase`, `passphrases`, `token`, `credential`, `credentials`, `apikey`, `privatekey`; or two adjacent words
`api key`, `private key`, `access key`, `client secret`. A name is split into words at `_`, `-` and before an
uppercase letter that follows a lowercase one, and each word is lowercased: `client_secret`, `privateKey` and
`DB-Password` each hold one. Plural and compound forms not in the list do not: `max_tokens` and `tokenizer` hold
none.

The checks, by code (all 400):

| code | refused | where it applies |
|---|---|---|
| `secret_field_refused` | an object member with a secret-looking name **that the call's schema does not define**; and a member `d` in a `credential_keys` item (a private key) | every object in a Register or Update body. The schema's own members (`credential_keys` among them) are defined, so they pass; this code exists so a stray `client_secret` or a private key is refused with a reason, before it would be `unknown_field` |
| `setting_value_refused` | a member `value`, `values`, `default` or `example` in a setting declaration | `/settings/*` |
| `secret_value_refused` | a string that contains PEM armour (the substring `-----BEGIN `), a JWT-shaped substring (`eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+`), or a URL with userinfo (`[A-Za-z][A-Za-z0-9+.-]*://[^/?#\s@]+@`) | every string member of a Register or Update body; a Report health `detail` |
| `secret_setting_not_ref` | a setting with a secret-looking `name` whose `type` is not `secret_ref`, or a `secret_ref` whose name does not end in `_ref` | `/settings/*`, checked after the schema |

The message of each names the member's JSON pointer and never repeats the value. Adding a word or a pattern later
is not additive, since a stored record could start to fail; the list grows only with a migration that re-checks
every stored version, and a stored version is never refused on read. [the word list and patterns are decided here]

### What the registry refuses as cloud-looking

Nothing in a record names a cloud provider or a cloud account ([URLs](#urls)). A **cloud-looking word** is,
exactly, one of `alibabacloud`, `aliyun`, `amazon`, `amazonaws`, `aws`, `azure`, `digitalocean`, `gcloud`, `gcp`,
`googlecloud`, `ibmcloud`; or two adjacent words `alibaba cloud`, `cloud account`, `cloud project`,
`cloud provider`, `cloud subscription`, `cloud tenant`, `google cloud`, `ibm cloud`, `oracle cloud`. Names are split
into words as for secret-looking words: `aws_account_id`, `awsRegion` and `cloud-provider` each hold one; `laws`,
`clouds` and `cloud_region` hold none.

| code | refused | where it applies |
|---|---|---|
| `cloud_field_refused` | an object member with a cloud-looking name, defined or not; the app `name`, a kind `name` or a setting `name` whose value is cloud-looking | every object in a Register or Update body |

URLs and free text are not checked: a URL is where the app is, and a description may say anything that is not a
credential. The message names the member's JSON pointer and never repeats the value. The list grows as the
secret-looking list does, only with a migration that re-checks every stored version. [decided here: the
rule that a record names no cloud provider needs a code, and member names are where a deployment detail would
be declared]

### Pointer-only entries

A record with no `auth` member is a **pointer-only entry**: a link in the launcher, with a `health_url`, for
something that does not take identity tokens (a static docs site, a service with its own sign-in).

- The login service mints no identity token for it, and it has no credential keys, so it gets no service token: it
  cannot publish notifications or push health.
- Its `notification_kinds` must be empty (`pointer_only_field`, checked after the schema), because nothing could
  publish those kinds.
- It may declare `settings`: a pointer-only service may still be deployed with flags.
- The registry polls its `health_url` and publishes its `health` notifications like any other app's.
- An Update may add `auth` later; the app id stays the same. An Update that removes `auth` must also empty
  `notification_kinds`; from then the login service mints no token for the app, and the app stays listed. Its
  existing notifications stay as they are.

### The JSON schema

The schema is JSON Schema 2020-12 (a validator reads it in that dialect; the block leaves out `$schema` so the
document names no outside host) and holds the rules a schema can say. The rest are checked before or after it, in the order
of [Validation order](#validation-order): before it, the secret-looking checks and the cloud-looking check; after
it, the [Text](#text) rules beyond length, uniqueness of names within the kind and setting arrays, reserved names,
`secret_setting_not_ref`, `pointer_only_field`, and `environment_id` against the registry. How a schema failure becomes an error code is in
[Errors from the schema](#errors-from-the-schema).

```json
{
  "$id": "app_integration_framework/v1/record.schema.json",
  "title": "App registration record, v1",
  "type": "object",
  "additionalProperties": false,
  "required": ["name", "environment_id", "organization_id", "display_name", "description", "url", "owner",
               "notification_kinds", "health_url", "settings"],
  "properties": {
    "name": {"type": "string", "minLength": 2, "maxLength": 40,
             "pattern": "^[a-z][a-z0-9]*(-[a-z0-9]+)*$"},
    "environment_id": {"type": "string", "minLength": 2, "maxLength": 32,
                       "pattern": "^[a-z][a-z0-9]*(-[a-z0-9]+)*$"},
    "organization_id": {"$ref": "#/$defs/uuid"},
    "display_name": {"type": "string", "minLength": 1, "maxLength": 64},
    "description": {"type": "string", "minLength": 0, "maxLength": 500},
    "url": {"$ref": "#/$defs/https_url"},
    "owner": {
      "oneOf": [
        {"type": "object", "additionalProperties": false, "required": ["person"],
         "properties": {"person": {"$ref": "#/$defs/uuid"}}},
        {"type": "object", "additionalProperties": false, "required": ["team"],
         "properties": {"team": {"$ref": "#/$defs/uuid"}}}
      ]
    },
    "auth": {
      "type": "object", "additionalProperties": false, "required": ["credential_keys"],
      "properties": {
        "credential_keys": {"type": "array", "maxItems": 4, "uniqueItems": true,
                            "items": {"$ref": "#/$defs/ec_public_key"}}
      }
    },
    "notification_kinds": {"type": "array", "maxItems": 64, "items": {"$ref": "#/$defs/kind"}},
    "health_url": {"$ref": "#/$defs/https_url"},
    "status_url": {"$ref": "#/$defs/https_url"},
    "settings": {"type": "array", "maxItems": 64, "items": {"$ref": "#/$defs/setting"}}
  },
  "$defs": {
    "uuid": {"type": "string", "pattern": "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"},
    "member_name": {"type": "string", "minLength": 1, "maxLength": 64,
                    "pattern": "^[a-z][a-z0-9]*(_[a-z0-9]+)*$"},
    "short_text": {"type": "string", "minLength": 1, "maxLength": 200},
    "https_url": {
      "type": "string", "maxLength": 2048,
      "pattern": "^https://([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)*[a-z]([a-z0-9-]{0,61}[a-z0-9])?(:([1-9][0-9]{0,3}|[1-5][0-9]{4}|6[0-4][0-9]{3}|65[0-4][0-9]{2}|655[0-2][0-9]|6553[0-5]))?(/[A-Za-z0-9._~!$&'()*+,;=:/%-]*)?(\\?[A-Za-z0-9._~!$&'()*+,;=:/?%-]*)?$"
    },
    "ec_public_key": {
      "type": "object", "additionalProperties": false, "required": ["kty", "crv", "x", "y"],
      "properties": {
        "kty": {"const": "EC"},
        "crv": {"const": "P-256"},
        "x": {"type": "string", "pattern": "^[A-Za-z0-9_-]{43}$"},
        "y": {"type": "string", "pattern": "^[A-Za-z0-9_-]{43}$"}
      }
    },
    "kind": {
      "type": "object", "additionalProperties": false,
      "required": ["name", "default_severity", "description"],
      "properties": {
        "name": {"type": "string", "minLength": 1, "maxLength": 63,
                 "pattern": "^[a-z][a-z0-9]*(_[a-z0-9]+)*$"},
        "default_severity": {"enum": ["info", "warning", "error", "critical"]},
        "description": {"$ref": "#/$defs/short_text"}
      }
    },
    "setting": {
      "type": "object", "additionalProperties": false,
      "required": ["name", "type", "required", "description"],
      "properties": {
        "name": {"$ref": "#/$defs/member_name"},
        "type": {"enum": ["string", "integer", "boolean", "duration", "url", "secret_ref"]},
        "required": {"type": "boolean"},
        "description": {"$ref": "#/$defs/short_text"}
      }
    }
  }
}
```

### A full record

The worked examples use the environment `demo`, the app `ledger`, hosts under the reserved `example` top-level
domain, and made-up UUIDs.

```json
{
  "name": "ledger",
  "environment_id": "demo",
  "organization_id": "5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90",
  "display_name": "Ledger",
  "description": "Expense reports and approvals.",
  "url": "https://ledger.demo.example/",
  "owner": {"person": "0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"},
  "auth": {
    "credential_keys": [
      {"kty": "EC", "crv": "P-256",
       "x": "f83OJ3D2xF1Bg8vub9tLe1gHMzV76e8Tus9uPHvRVEU",
       "y": "x_FEzRu9m36HLN_tue659LNpXW6pCyStikYjKIWI5a0"}
    ]
  },
  "notification_kinds": [
    {"name": "export_failed", "default_severity": "error", "description": "A nightly export did not finish."},
    {"name": "approval_overdue", "default_severity": "warning", "description": "A report waited over five days."}
  ],
  "health_url": "https://ledger.demo.example/healthz",
  "status_url": "https://ledger.demo.example/status",
  "settings": [
    {"name": "listen", "type": "string", "required": true, "description": "The address and port the app serves on."},
    {"name": "database_url", "type": "url", "required": true, "description": "The Postgres database, without a password."},
    {"name": "database_password_ref", "type": "secret_ref", "required": true, "description": "The database password in the secret store."},
    {"name": "object_store_url", "type": "url", "required": true, "description": "Where exports are written."},
    {"name": "jobs_url", "type": "url", "required": false, "description": "The job service; nightly exports are off without it."}
  ]
}
```

### A pointer-only record

```json
{
  "name": "docs",
  "environment_id": "demo",
  "organization_id": "5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90",
  "display_name": "Docs",
  "description": "The product documentation site.",
  "url": "https://docs.demo.example/",
  "owner": {"team": "5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90"},
  "notification_kinds": [],
  "health_url": "https://docs.demo.example/",
  "settings": []
}
```

### Versioning the record

- The record is data. A change to its shape is additive only: a new **optional** member with a stated meaning when
  absent, a new enum value, a new member in a nested object, a new form of `owner`. Never a new required member, a
  renamed or removed member, a changed meaning, a tightened limit (a stored version could stop being valid), or a
  new secret-looking word without a migration that re-checks stored versions.
- Readers (the library, the hub, the login and notification services, tools) **ignore** members they do not know
  in a reply, and show an enum value they do not know as text and otherwise skip it.
- The registry **refuses** members it does not know in a write (`unknown_field`). It is the one writer and the gate
  in front of stored data: a member dropped silently would be a lost declaration, and a member stored unread could
  carry a value past the secret checks. So a new member ships in every registry instance of an environment before
  any writer sends it. This is the write side of the rule that formats change additively; no reader refuses stored
  or replied data it does not know. [decided here]
- Every stored version stays readable by every later registry: versions are never rewritten.
- There is no `v2`. The wire and the record grow under `/v1`.

## The four environment settings

Every app takes four settings from its environment, with the same names in every environment, so no host name is in
app code. They are not declared in the record (the names are reserved there); the library parses them.

| setting | flag | value | used for |
|---|---|---|---|
| `issuer_url` | `--issuer-url=URL` | the login service's issuer, exactly the `iss` of its identity tokens, with no path | the `iss` check; the key set at `{issuer_url}/.well-known/identity-jwks.json`; the login routes (`/v1/identity/service-token`, `/v1/authz/check`) under it |
| `registry_url` | `--registry-url=URL` | the base URL of the registry | the `/v1/apps` calls |
| `notifications_url` | `--notifications-url=URL` | the base URL of the notification service | the notification calls |
| `relay_url` | `--relay-url=URL` | the base URL of the relay | the relay calls (their wire is out of scope here) |

The four values are `https` URLs as in [URLs](#urls), with no query and no trailing `/`. `issuer_url` has no path,
since the login service serves its routes at its root; the other three may have one (`https://central.demo.example/registry`), and `/v1/...` is appended to it. `issuer_url` is
compared with `iss` byte for byte, so it must be exactly the issuer the login service is configured with (the
login system trims it and removes every trailing `/`). The registry may run in the login service, in which case
`registry_url` and `issuer_url` name the same service. All four are required: an app without one does not start.

### Flags, never environment variables

- The library reads no environment variable for these four, for its own flags, or for any declared setting. A value
  reaches the app only on its command line. There is no config file. (The login service itself reads its signing
  key from the environment, which the secret-material exception allows; that is the login system's, not an app's.)
- Every flag is `--name=value`, the name in lowercase with `-`; only `--help` and `--version` take no value. A bare
  word, any other flag without `=` (a boolean too), an empty value, an unknown flag (`--database_url` with an
  underscore is unknown), a repeated flag, or a value that does not parse as its type is refused at start: the app
  writes one line naming the flag (never the value) to standard error and exits with status 2. The same grammar as
  [HTTP authentication](http_auth.md#flags).
- The app's flags are exactly the library's own ([below](#the-flags-the-library-owns)) and its declared settings.
  An app knob that is not one of those is declared as a setting; that is what the declaration is for.
- A declared setting with `required: true` that is missing stops the start the same way. One with `required: false`
  that is missing turns its feature off, and the app logs one line naming the flag.

### The flags the library owns

| flag | value |
|---|---|
| `--issuer-url`, `--registry-url`, `--notifications-url`, `--relay-url` | the four environment settings |
| `--app-id` | the app's id, which Register returned; required when the record has `auth` |
| `--credential-key-ref` | a `secret_ref` to the private key of one of the record's `credential_keys`; required when that list is not empty |
| `--help` | prints every flag with its declaration's description and exits 0 |
| `--version` | prints the app's version and exits 0 |

These names, with `_` for `-` (`issuer_url`, `registry_url`, `notifications_url`, `relay_url`, `app_id`,
`credential_key_ref`, `help`, `version`), are refused as setting names (`reserved_setting`). The library configures
`http_auth` itself from them ([The framework library](#the-framework-library)), so `http_auth`'s flag names are
reserved too: `issuer`, `audience`, `jwks_url`, `jwks_alg`, `accept_typ`, `max_ttl`, `trust_anchor`, `copy_claim`,
`leeway_s` and `jwks_max_stale`.

An app's start line in the `demo` environment:

```text
ledger \
  --issuer-url=https://login.demo.example \
  --registry-url=https://login.demo.example \
  --notifications-url=https://notify.demo.example \
  --relay-url=https://relay.demo.example \
  --app-id=8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06 \
  --credential-key-ref=store:ledger/credential-key \
  --listen=0.0.0.0:8443 \
  --database-url=postgres://ledger@db.demo.example:5432/ledger \
  --database-password-ref=store:ledger/database \
  --object-store-url=https://objects.demo.example/ledger-exports
```

`--jobs-url` is left out, so nightly exports are off.

## Identity and permissions

All of this is the login system's (komira-ai/komira#2310); this section says only how the registry's wire and the
library use it. [settled: login system]

- **Tokens say who, nothing more.** An identity token is an ES256 JWT, header `typ` `JWT`, with exactly the claims
  `iss`, `sub`, `sub_kind`, `aud`, `org`, `iat`, `exp`. It lasts exactly 300 seconds and is verified with no
  leeway, against the key set at `{issuer_url}/.well-known/identity-jwks.json`. It carries no role, scope or other
  claim that grants anything.
- **A person's token** for an app has `sub_kind` `user`, `sub` the person's id, `aud` the app's id and `org` the
  app's `organization_id`. The login service mints it only for an active record with `auth`.
- **An app's own token** (a service token) has `sub_kind` `service` and `sub` the app's id. The app gets it from
  `POST /v1/identity/service-token` with the request and the app credential the login design gives: its own
  credential, a token whose `sub` and `aud` are both its app id, signed with its `--credential-key-ref` key and
  sent in `x-komira-app-credential`, which the login service verifies against the record's `credential_keys`; the
  app's id is its `callerDeploymentId`. A service token for a target exists only when an administrator of the
  target's organization has granted the calling app access.
- **Permissions are checked on each call.** A service that receives a call asks the login service
  (`POST /v1/authz/check`) with the caller's token, its own credential, and a resource type, resource id and
  action (`read`, `write` or `delete`). The caller's token is the check's bearer whether it is a person's or an
  app's service token; the login service reads `sub_kind`. The service may keep an allow for up to 300 seconds and
  never keeps a deny. A login service that cannot answer is an outage: the call fails closed.
- **One issuer.** The login service is the environment's only issuer. Nothing in this document mints a token.

The central services are registered apps: the registry under `registry`, the notification service under
`notifications` and the relay under `relay`. So an app's token for the registry is a service token whose target is
the `registry` app, and the registry's permission checks name its own app id as their `audience`.

### Bootstrap

The registry's own record cannot be registered through the registry, because every Register is checked against the
registry's app id. So the registry writes its own record at its first start on an empty store, from its flags
([Service flags](#service-flags)), and writes its app id in its start log. On every later start it reads its app id
and record from its store; the record flags are then ignored, and a change is an Update. An administrator of that organization
then registers `notifications`, `relay` and every other app through Register, and writes the grants (the login
system's grant route) that let each app reach `registry` and `notifications`. [decided here]

## The v1 wire

HTTP/JSON over HTTPS, under `registry_url`. The notification calls are under `notifications_url` and are
the notification service's ([Notification calls](#notification-calls)).

**Common to every call.**

- Every call carries `Authorization: Bearer` with an identity token whose `aud` is the registry's app id. The
  registry verifies it as the login system says (ES256, `typ` `JWT`, leeway 0, `iss` equal to `issuer_url`).
- A request body is UTF-8 JSON, one object, with `Content-Type: application/json` (an optional `; charset=utf-8`,
  any case, is accepted). Another content type is 415 `unsupported_media_type`. A body over its limit is 413
  `body_too_large`: 256 KiB for Register and Update, 64 KiB for every other call, counted in bytes after any
  transfer coding is removed, and refused as soon as the count passes the limit. A body that is not one JSON object
  is `invalid_json`; duplicate object keys are `duplicate_key` (`json.refuse_duplicate_keys`).
- A call that takes no body accepts an empty body (with any or no content type) or `{}`. Any member is
  `unknown_field`.
- Paths match exactly: no trailing `/`, case as written. A `{name}` that does not match the name grammar is 404
  `app_not_found`. A path that exists with a method it does not take (`HEAD` and `OPTIONS` included) is 405 with
  `Allow`.
- There are no CORS headers: browser code reaches these calls through its own app's server. Adding CORS later is
  additive. [decided here]
- Query parameters are for `GET` calls only. Each appears at most once; a repeated, empty or unknown parameter, or a
  parameter on a `POST`, `PUT` or `DELETE`, is `invalid_param`.
- Timestamps are RFC 3339 in UTC, exactly `YYYY-MM-DDTHH:MM:SS.mmmZ`: `2026-11-30T09:15:02.118Z`.
- **Lists are paged.** Every list call takes `?limit=` (1 to 200, default 50) and `?cursor=`, and its reply carries
  `next_cursor`: a string, or `null` exactly when no item follows. A cursor is opaque, valid for 24 hours, and
  belongs to one call with the same filters; another is `invalid_cursor`. Paging is by a key that does not change
  (named per call), so a page never repeats or skips an item that existed when the first page was read.
- Every JSON reply body of a 2xx carries `environment_id`, the environment that served it. 204 replies have no body.
- v1 sets no rate limits and no quotas. A service that cannot serve replies 503 `unavailable`.

A record in a reply is wrapped in a **version envelope**:

| member | value |
|---|---|
| `app_id` | the app's id, the same in every version |
| `version` | the record's version, from 1 up, one per change |
| `state` | `active` or `retired` |
| `changed_by` | `{"person": USER_ID}`; `{"app": "registry"}` for the version the registry wrote at its first start |
| `changed_at` | the timestamp of this version |
| `health` | the current health, on List and Get of the current version only: `{"state", "since"}`, `state` one of `unknown`, `up`, `degraded`, `down` ([Health](#health)) |
| `record` | the record as stored at that version |

### Calls

The **check** column is the resource type, resource id and action the registry sends to the login service's
permission check for the call; the login service's rules decide (for example, that an administrator of the
organization may write its apps). [proposal, D12; the resource names are decided here]

| call | method and path | caller | check | request | reply | idempotent |
|---|---|---|---|---|---|---|
| Register | `POST /v1/apps` | a person | `app`, the record's `name`, `write`, in the record's `organization_id` | the record | 201, the envelope of version 1 | an identical repeat is 200 |
| Update | `PUT /v1/apps/{name}` | a person | `app`, `{name}`, `write` | `{"base_version", "record"}` | 200, the new envelope | see [the base_version rule](#the-base_version-rule) |
| Retire | `DELETE /v1/apps/{name}` | a person | `app`, `{name}`, `delete` | none | 204 | a repeat is 204 |
| List | `GET /v1/apps` | a person or an app | `app_list`, the `environment_id`, `read` | `?include_retired=` | 200, `{"apps", "next_cursor"}` | read |
| Get | `GET /v1/apps/{name}` | a person or an app | `app`, `{name}`, `read` | `?version=` | 200, one envelope | read |
| History | `GET /v1/apps/{name}/versions` | a person | `app`, `{name}`, `read` | none | 200, `{"versions", "next_cursor"}` | read |
| Report health | `POST /v1/apps/{name}/health` | the app itself | none beyond identity: `sub` must be `{name}`'s app id | `{"state", "detail"}` | 204 | yes |

**One organization per environment, in v1.** A person's token for the registry carries the registry's own
organization as `org`, and the login service takes a new resource's organization from that claim. So in v1 every
record's `organization_id` must be the registry's own organization (else 400 `organization_mismatch`), and the
people who manage apps are that organization's members. Allowing other organizations later relaxes a refusal, which
is additive. [decided here]

Which role may do what is the login service's rule; this document recommends, for the organization's membership
roles [proposal, D3]:

| action on `app` and `app_list` | who |
|---|---|
| `read` | every member |
| `write`, `delete` | administrators |

Who may open an app (get an identity token for it) is the login service's entitlement rule; this document
recommends every member of the record's organization. [proposal, D3]

The check's replies map so: an allow goes on; `200 {allow: false}` is 403 `permission_denied`, its `message` the
reply's `reason`; `401 unauthenticated` is 401 `invalid_token`; a `401 app_unauthenticated`, a `422` (both mean the
registry's own request is wrong), a `503` or no reply is 503 `unavailable`, and the registry logs the cause.

### Notification calls

The notification calls (Publish, Acknowledge, Resolve, List inbox, Query history) are specified in `docs/design/notification_service.md` (komira-ai/komira#2311), with its own
fields, dedupe rules, recipients and errors. This document does not restate them, so the two cannot disagree. From
this document that service reads only the record: `name`, `organization_id`, `owner`, `notification_kinds`,
`environment_id`, the envelope's `app_id` and `state`, through List and Get with its own service token, which a grant
from `registry`'s organization allows. A producer is found by its service token's `sub`, the app id. [decided here]

### Register

The registry checks the record ([Validation order](#validation-order)), gives it an app id and stores it as
version 1. Nothing else is called: the login service and the notification service read the record from the
registry.

- A `name` that exists and is active, with a record equal to its current version: 200 with the current envelope,
  and nothing changes. A retry after a lost reply is safe.
- A `name` that exists and is active, with a different record: 409 `name_taken`.
- A `name` that was retired: 409 `name_retired`.
- Two Registers of one name at once: the store makes one version 1; the other is then one of the cases above.

Records are equal when they are equal as JSON values: the same members with equal values, arrays in the same
order, strings code point for code point (they are NFC, [Text](#text)).

```http
POST /v1/apps HTTP/1.1
Host: login.demo.example
Authorization: Bearer eyJhbGciOi...
Content-Type: application/json

{ ...the full record above... }
```

```json
{
  "environment_id": "demo",
  "app_id": "8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06",
  "version": 1,
  "state": "active",
  "changed_by": {"person": "0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"},
  "changed_at": "2026-11-30T09:15:02.118Z",
  "record": {"name": "ledger", "environment_id": "demo", "...": "the record as sent"}
}
```

### Update

The request is `{"base_version": n, "record": {...}}`: `base_version` is the version the caller read and changed.
The whole record is replaced; there is no patch.

- The body is checked against this schema, and every `field` pointer starts at the body's root
  (`/record/settings/1/name`):

  ```text
  {"type": "object", "additionalProperties": false, "required": ["base_version", "record"],
   "properties": {"base_version": {"type": "integer", "minimum": 1},
                  "record": {"$ref": "record.schema.json"}}}
  ```

- `record.name` must equal `{name}` (`name_mismatch`); `record.environment_id` must equal the registry's id
  (`environment_mismatch`); `record.organization_id` must equal the stored one (`immutable_field`).
- An Update of a retired app is 409 `app_retired`, whatever well-formed `base_version` it sends. This is checked
  before the base_version rule, so a retried Update that arrives after a Retire gets `app_retired`, not 200.
- Every write to one record (Update or Retire) is a compare-and-swap on its current version: two writes at once
  are applied one after the other, and the second is judged against the version the first made.
- A change to `auth` or the kinds takes effect at the next read: the login service and the notification service
  read the record when they need it. Tokens already minted live out their 300 seconds.

#### The base_version rule

`base_version` is required and is an integer of at least 1; anything else is refused by the schema step
(`missing_field` or `invalid_value`, `field` `/base_version`). The rest is checked after the app is known to exist
and be active:

| `base_version` | submitted record | reply |
|---|---|---|
| above the current version | any | 400 `invalid_value`, `field` `/base_version` |
| equals the current version | differs from the current record | 200, the new version `n + 1` |
| equals the current version | equals the current record | 200, the current envelope; no new version |
| is older than the current version | equals the current record | 200, the current envelope (the change already happened: a retry after a lost reply) |
| is older than the current version | differs from the current record | 409 `version_conflict` with `current_version` |

On a 409 the caller reads the current version (Get), applies its change to it and sends it again with the new
`base_version`. [the retry rows are decided here]

```json
{
  "base_version": 1,
  "record": {"name": "ledger", "...": "the full record, with a second credential key"}
}
```

```json
{
  "environment_id": "demo",
  "app_id": "8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06",
  "version": 2,
  "state": "active",
  "changed_by": {"person": "0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"},
  "changed_at": "2026-11-30T14:40:51.006Z",
  "record": {"name": "ledger", "...": "the record as sent"}
}
```

A conflict:

```json
{
  "error": {
    "code": "version_conflict",
    "message": "the record changed since version 1; read version 3 and send the change again",
    "current_version": 3
  }
}
```

### Retire

Retire stores a new version with `state` `retired` and the record unchanged. From then:

- the login service mints no identity or service token for the app, since it reads the record's `state`;
- List leaves it out unless `?include_retired=true`, so it drops from the launcher;
- the registry stops polling it;
- the registry tells the notification service, which resolves the app's live notifications with the note
  `app retired` (its internal retire hook). The retired version is stored first and marked as not yet passed on;
  the registry repeats the call, after 1 minute and then doubling to once an hour, until it gets a 2xx, and
  resumes after a restart. The hook is idempotent.
- a Report health with a token minted before Retire gets 409 `app_retired`.

Its versions and its notifications stay. A repeat Retire is 204 and adds no version; Retire of an unknown name is
404 `app_not_found`.

```http
DELETE /v1/apps/ledger HTTP/1.1
Host: login.demo.example
Authorization: Bearer eyJhbGciOi...
```

The reply is `204 No Content` with no body.

### List

Current versions of active records, sorted by `name` (the paging key). `?include_retired=true` adds retired ones;
the default is `false`; any other value is `invalid_param`.

```json
{
  "environment_id": "demo",
  "apps": [
    {"app_id": "2f9a6c13-7d48-4e5b-8a01-c4b7e2d96f35", "version": 1, "state": "active",
     "changed_by": {"person": "0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"},
     "changed_at": "2026-11-30T09:20:44.310Z", "health": {"state": "up", "since": "2026-11-30T09:21:40.002Z"},
     "record": {"name": "docs", "...": "the record"}},
    {"app_id": "8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06", "version": 2, "state": "active",
     "changed_by": {"person": "0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"},
     "changed_at": "2026-11-30T14:40:51.006Z", "health": {"state": "up", "since": "2026-11-30T09:16:01.550Z"},
     "record": {"name": "ledger", "...": "the record"}}
  ],
  "next_cursor": null
}
```

### Get

The current version, retired or not, with `health`. `?version=n` (digits, no sign, no leading zero, at least 1)
reads version `n`, without `health`; a version that does not exist is 404 `version_not_found`; any other value is
`invalid_param`.

```http
GET /v1/apps/ledger?version=1 HTTP/1.1
Host: login.demo.example
Authorization: Bearer eyJhbGciOi...
```

The reply is one envelope, as under Register.

### History

Every version of one record, oldest first (the paging key is `version`), each as an envelope without `health`.

```json
{
  "environment_id": "demo",
  "versions": [
    {"app_id": "8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06", "version": 1, "state": "active",
     "changed_by": {"person": "0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"},
     "changed_at": "2026-11-30T09:15:02.118Z", "record": {"name": "ledger", "...": "the record"}},
    {"app_id": "8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06", "version": 2, "state": "active",
     "changed_by": {"person": "0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"},
     "changed_at": "2026-11-30T14:40:51.006Z", "record": {"name": "ledger", "...": "the record"}}
  ],
  "next_cursor": null
}
```

### Report health

The app pushes its own state. The token must be a service token (`sub_kind` `service`) whose `sub` is `{name}`'s
app id, or 403 `wrong_app`: an app reports only its own health. `state` is `up`, `degraded` or `down` (required);
`detail` is optional one-line text of 1 to 500 code points. The reply is 204. [Health](#health) says what the
registry does with it.

```json
{"state": "degraded", "detail": "export queue is 40 minutes behind"}
```

## Health

How the registry knows an app is up. [proposal, D10]

**Poll.** One poller per environment sends
`GET {health_url}` with no token, from inside the app's environment. It starts a poll every 60 seconds from the
start of the last one, the first within 60 seconds of Register or of the poller starting. The poller is the
registry instance that holds the poller lease in the registry's store: a lease of 30 seconds, renewed every 10. [the
60 seconds is inferred; the rest is decided here] A poll's result:

| reply | result |
|---|---|
| 2xx in 2 seconds or less, and not a JSON `degraded` reply (next row) | success |
| 2xx in over 2 seconds, up to 10; or a 2xx with `Content-Type: application/json` whose body (read up to 4 KiB) is `{"state": "degraded"}` | degraded |
| any other status (a redirect included: none is followed), a TLS or connection failure, or no complete reply in 10 seconds | failure |

**Push.** An app may push its state instead ([Report health](#report-health)). While the latest push is under
3 minutes old the registry does not poll that app; when pushes stop for 3 minutes, polling starts again and the
failure count starts from zero.

**State.** Each app's state, its count of failures in a row and the episode of its open `health` notification are
kept in the registry's store, so a new poller carries on where the last stopped. An app never polled is `unknown`.

| from | event | to | notification |
|---|---|---|---|
| any | a success, or a push of `up` | `up` | resolve the open `health` notification, if any |
| any | a degraded result, or a push of `degraded` | `degraded` | resolve the open `health` notification, if any (the app is serving) |
| `unknown`, `up`, `degraded` | a failure, the third in a row | `down` | publish `health` |
| `unknown`, `up`, `degraded` | a failure, the first or second in a row | unchanged | none |
| any but `down` | a push of `down` | `down` | publish `health` |
| `down` | a failure, or a push of `down` | `down` | none |

The registry publishes and resolves `health` through the notification service's internal health hook, with the
dedupe key and severity that service's design gives (`health:<app>:<episode>`, one notification per outage). A
retired app is not polled.

## Errors

Every reply of the registry's wire with a status of 400 or above has a JSON body of one member, `error`, an object.
This is the envelope [HTTP authentication](http_auth.md#failure-modes-at-the-service) gives as the target for every
komira service, so the 401, 400 and 503 replies its middleware writes before the call runs take the same shape. The
login routes and the notification calls keep the replies their own designs give.

| member | value |
|---|---|
| `code` | a stable lowercase code from the table below |
| `message` | English text for a person. Not stable, never parsed. It never holds a token, a submitted value or a secret |
| `field` | optional: the RFC 6901 JSON Pointer of the request member at fault (`/settings/1/name`) |
| `param` | optional: the query parameter at fault (`version`) |
| `current_version` | with `version_conflict` only: the record's current version |

A 401 carries `WWW-Authenticate`: a bare `Bearer` challenge for `missing_token`, and
`Bearer error="invalid_token"` for `invalid_token`, with no detail of why (RFC 6750 section 3.1). A 503 carries
`Retry-After`, 1 to 300 seconds. A client that meets a code it does not know acts on the status alone, so a new code
is additive.

| status | code | when |
|---|---|---|
| 400 | `invalid_request` | the `Authorization` header is malformed or there is more than one credential |
| 400 | `invalid_json` | the body is not one UTF-8 JSON object |
| 400 | `duplicate_key` | an object in the body has a key twice |
| 400 | `secret_field_refused` | an undefined member has a secret-looking name, or a credential key has a private member ([What the registry refuses](#what-the-registry-refuses-as-secret-looking)) |
| 400 | `setting_value_refused` | a setting declaration carries a value |
| 400 | `secret_value_refused` | a string looks like a credential |
| 400 | `cloud_field_refused` | a member, or an app, kind or setting name, names a cloud provider or a cloud account ([What the registry refuses](#what-the-registry-refuses-as-cloud-looking)) |
| 400 | `unknown_field` | a member the call does not define |
| 400 | `missing_field` | a required member is absent |
| 400 | `invalid_value` | a member has the wrong type, breaks its grammar or limits, or breaks a cross-member rule |
| 400 | `duplicate_entry` | two credential keys, kinds or settings are the same |
| 400 | `reserved_kind` | a kind named `health` |
| 400 | `reserved_setting` | a setting named after a [library flag](#the-flags-the-library-owns) or an `http_auth` flag |
| 400 | `secret_setting_not_ref` | a secret-looking setting is not a `secret_ref`, or a `secret_ref` name does not end in `_ref` |
| 400 | `pointer_only_field` | a record without `auth` declares notification kinds |
| 400 | `environment_mismatch` | `environment_id` is not the registry's |
| 400 | `organization_mismatch` | `organization_id` is not the registry's own organization |
| 400 | `name_mismatch` | the record's `name` is not the path's |
| 400 | `immutable_field` | an Update changes `organization_id` |
| 400 | `invalid_param` | a query parameter is unknown, repeated, empty, out of its range, or on a call that takes none |
| 400 | `invalid_cursor` | the cursor is expired or is not one this call with these filters issued |
| 401 | `missing_token` | no `Authorization: Bearer` header |
| 401 | `invalid_token` | the token failed any check (signature, `iss`, `aud`, `exp`, `typ`, `sub_kind`, algorithm) |
| 403 | `permission_denied` | the login service's check denied the call, or a Register's token `org` is not the record's `organization_id`; the message gives the reason |
| 403 | `wrong_app` | a Report health whose token is not the path app's own service token |
| 404 | `route_not_found` | no such path |
| 404 | `app_not_found` | no record with that name, or a name that breaks the grammar |
| 404 | `version_not_found` | the record has no such version |
| 405 | `method_not_allowed` | the path exists and the method does not; `Allow` lists the methods |
| 409 | `version_conflict` | an Update's `base_version` is older and its record differs |
| 409 | `name_taken` | a Register of an active name with a different record |
| 409 | `name_retired` | a Register of a retired name |
| 409 | `app_retired` | an Update or Report health for a retired app |
| 413 | `body_too_large` | the body is over its limit |
| 415 | `unsupported_media_type` | a body with a content type other than JSON |
| 500 | `internal` | a fault in the service |
| 503 | `unavailable` | the registry cannot serve now: its store is down, the login service cannot answer a permission check, or the identity key set is past its stale bound |

An example:

```json
{
  "error": {
    "code": "secret_value_refused",
    "message": "the member holds a value that looks like a credential; pass credentials as a secret_ref setting",
    "field": "/settings/1/description"
  }
}
```

### Errors from the schema

A schema failure maps to one code, with `field` the pointer of the member at fault:

| schema keyword | code | `field` points at |
|---|---|---|
| `additionalProperties` | `unknown_field` | the unknown member |
| `required` | `missing_field` | the absent member (`/organization_id`) |
| `uniqueItems` | `duplicate_entry` | the second of the two equal items |
| `type`, `enum`, `const`, `pattern`, `minLength`, `maxLength`, `maxItems` | `invalid_value` | the member |
| `oneOf` of `owner` | `invalid_value` | `/owner` |

### Validation order

A request is checked in this order, and the reply names the first failure only, so the same bad request always
gets the same error:

1. the route and method (404 `route_not_found`, 405);
2. the token (400 `invalid_request`, 401);
3. for a call on `{name}`: the name grammar (404 `app_not_found`);
4. for Report health, the token's `sub` against the app's id (403 `wrong_app`, or 404 `app_not_found` when no
   record has the name);
5. the query parameters (`invalid_param`, `invalid_cursor`);
6. the body: its content type (415), its size (413), then JSON and duplicate keys;
7. the secret checks: `secret_field_refused`, then `setting_value_refused`, then `secret_value_refused`, then the
   cloud check, `cloud_field_refused`, each over the body in document order;
8. the schema of the call, object by object from the root in document order: in each object, first its unknown
   members (in body order), then its missing required members (in the order of its table), then each present
   member in the order of its table (an object member or array item is checked fully before the next);
9. the rules beyond the schema: the [Text](#text) rules, `duplicate_entry` for names, `reserved_kind`,
   `reserved_setting`, `secret_setting_not_ref`, `pointer_only_field`;
10. the match with the path, the environment and the organization (`name_mismatch`, `environment_mismatch`,
    `organization_mismatch`);
11. the permission check (403 `permission_denied`, 503 `unavailable`), for every call but Report health;
12. the stored state: `app_not_found`, then `app_retired` (Update, Report health), then `name_taken` or
    `name_retired` (Register), then `immutable_field`, then the base_version rule.

The permission check comes after the body, because Register's check needs the record's `name`; a caller without
permission learns at most that its body was well formed.

## The framework library

The Mojo library an app links. Its operations, by what they do; the names are the ones the library uses. [proposal,
D12]

| operation | what it does |
|---|---|
| `AppFlags.parse(args, declaration)` | parses the command line against the library's flags and the app's declared settings ([Flags](#flags-never-environment-variables)); refuses as there; gives typed values (`get_string`, `get_integer`, `get_boolean`, `get_duration`, `get_url`, `get_secret_ref`), an absent optional one as no value |
| `token_verifier(flags)` | an `http_auth` ES256 trust anchor for the app's own API: issuer `issuer_url`, key set `{issuer_url}/.well-known/identity-jwks.json`, audience `--app-id`, `typ` `JWT`, longest lifetime 300 s, leeway 0. The principal carries `sub`, `sub_kind` and `org`, and nothing that grants |
| `permission_check(...)` | the login system's live-check client with its allow-only cache (its slice K15), with the app's own credential |
| `ServiceTokens` | the login system's refreshing token source (its slice K14): one service token per target app, from the app's credential signed with the `--credential-key-ref` key; a token is reused while `now + 60 < exp`, and a failed refresh serves nothing |
| `publish(...)` | the notification service's producer client (its `notify_client`), with a service token for `notifications` |
| `report_health(state, detail)` | Report health with a service token for `registry` |

What the library does on each reply of Report health:

| reply | action |
|---|---|
| 2xx | done |
| 401 | drop the cached token, get a new one, send once more |
| 500, 503, a connection failure, no reply in 10 seconds | send again after 1 s, doubling to 60 s, or after `Retry-After` when it is longer; 5 attempts in all |
| any other 4xx, 409 | a typed error naming the `code`; not sent again |

## Service flags

The registry takes its configuration as flags and refuses at start, with exit status 2, what an app's library
refuses. The login service's and the notification service's flags are in their own designs.

| flag | value |
|---|---|
| `--environment-id=ID` | the environment's id; every record must carry it |
| `--issuer-url=URL`, `--registry-url=URL`, `--notifications-url=URL` | as for an app; `--registry-url` is the registry's own base URL |
| `--listen=ADDRESS` | where it serves |
| `--store-url=URL`, `--store-password-ref=REF` | its own store |
| `--credential-key-ref=REF` | the private key of its own credential |
| `--organization-id=UUID`, `--owner-person=UUID`, `--url=URL`, `--health-url=URL`, `--credential-public-key=JWK` | the members of its own record, used only at the first start on an empty store ([Bootstrap](#bootstrap)); later changes are an Update |

## Compatibility

- The wire and the record follow [Versioning the record](#versioning-the-record): additive only under `/v1`;
  readers ignore unknown reply members; error codes and enum values only grow.
- A shipped implementation names its cross-version test: the registry reads a corpus of every record shape any
  release wrote, and an earlier library reads the replies of the current registry. No release has written a
  record yet, so the record's package, `app_record`, names no such test; the first registry change adds the corpus,
  with the records here as its first entries.
- The `environment_id` on every record and reply lets a later system that spans environments tell them apart
  without a change to any app.

## Failure modes

| what fails | what the caller sees |
|---|---|
| the identity key set cannot be fetched past a verifier's stale bound | 503 `unavailable`, as in [HTTP authentication](http_auth.md#failure-modes-at-the-service) |
| the login service cannot answer a permission check | 503 `unavailable`; the call fails closed, nothing is cached |
| a token from another environment | 401 `invalid_token` (`iss` does not match) |
| a lost reply to Register or Update | the retry gets 200 with the current envelope |
| the notification service is down at Retire | the app is retired; its notifications are resolved when the hook next succeeds |
| an app's health poll fails three times | a `health` notification to its owner |
| a retired app's token, still within its 300 seconds | 409 `app_retired` on Report health; the login service mints no new one |

## Open decisions

The shapes here wait on, or follow, these decisions. Settled ones are settled by the login and notification
designs named above.

| id | question | state | written here as | governs |
|---|---|---|---|---|
| D1 | which login system issues identity | settled | the login system of komira-ai/komira#2310; no OpenID Connect issuer | [Identity and permissions](#identity-and-permissions) |
| D2 | roles global, per app, or both | settled | one role per membership in the login system, every permission checked live; the record declares no roles | [Identity and permissions](#identity-and-permissions), [Calls](#calls) |
| D3 | who may register an app | open | whoever the login service's check allows to write `app` in the organization; recommended: its administrators, by hand | Register, Update, Retire |
| D4, D5, D6, D7 | notification channels, history length, acknowledgement rules, where the service runs | in the notification design | not restated here | [Notification calls](#notification-calls) |
| D10 | health by poll or by push | open | poll from inside the environment, with push as a normal path | [Health](#health) |
| D12 | the record, the registry's wire and the environment model | open | as written here | everything not tagged otherwise |

## What must always hold

- The registry never stores or returns a setting value, a secret or a private key.
- A token says only who the caller is; every call on the registry is checked live, and a deny is never cached.
- An app is registered in one environment and talks only to that environment's services; nothing in a record names
  a cloud provider or account.
- No app setting or registry setting is read from an environment variable.
- A record version is never edited.
- An app name and an app id are never reused in their environment.
- Every refusal is a named code; no call answers a bad request with a different success.
