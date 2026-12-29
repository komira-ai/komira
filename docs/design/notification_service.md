# The notification service: the port of the earlier tree's notifications, and what is new

Status: design, not built. It ports the earlier tree's notification system and adds what that system
never had. Where the earlier tree and an earlier draft of this spec disagreed, **the earlier tree's rule
wins**; each such rule below names the case that made it, from the earlier tree's code, tests and design
notes. The work is split by repository in [Where each part lives](#where-each-part-lives), and the
[slice list](#slices) at the end is the order of the pull requests.

## What is it for, and what is out of scope?

An environment is one deployment of a small set of central services: an app registry, an OIDC issuer,
the notification service, and a relay that pushes signals to open browsers. Many registered apps run in
it. Each app has events a person should see: a host that went silent, a review waiting for them, a
branch whose CI went red. The notification service is the one place in an environment where those land,
where each person reads them, where a fault is acknowledged and resolved, and where the history is kept.

In scope: the notification and the inbox row, dedupe, recipients, read state, the states for faults,
history, the push and mail channels, push devices, ids, how a producer proves which app it is, the HTTP
API, and how existing producers map onto kinds. Out of scope: the login system (a separate design;
this one needs from it only a person's token on each call), the app registration record beyond the
fields below, the relay's own protocol, any user interface (the API comes first; a UI waits for komira's
Mojo UI libraries), reminders, digests, quiet hours, and fan-out across environments, which never
happens.

"The earlier tree" is the code base komira was ported from (as in the [port audit](port_audit.md)).
Paths into it are relative to its `komira` source directory. Its design notes are cited by what they
say, not by file name.

### What this doc assumes from the registry and the issuer

| Record field | Used for |
|---|---|
| `name` | the app's name, unique within the environment; the notification's `app` |
| `owner` | a person or a team: the default recipient when a publish names none |
| `auth.client_id` | finding the app from a producer's token |
| `notification_kinds` | the kinds the app may publish, each with a default severity |
| `retired` | a retired app cannot publish |
| `environment_id` | the environment the record belongs to |

From the environment: the `issuer_url` setting, the issuer's published keys, and three reads of the
environment's directory (the members of a team, whether a person is still a member, the people who hold
a role on an app). A person is the pair (issuer, subject). A person's roles on a call are the `roles`
claim of their token: app name to role names.

## The rules, and where each comes from

Each rule is marked **ported** (the earlier tree built it; the rule and its tests come across),
**earlier design** (the earlier tree designed it and did not build it; it is built here as designed), or
**new** (the earlier tree had nothing; this doc decides it, with the reason under
[Decisions](#decisions)). Where an earlier draft of this spec said otherwise, the row says what changed.

### The notification and the inbox row

| # | Rule | Kind | The case that made it | Earlier file; earlier tests |
|---|---|---|---|---|
| N1 | A notification is written once and is the record. Every channel (the inbox list, push, mail) is a view of it; losing a push or a mail loses no notification. | ported | A wake is a hint about a durable row: losing it costs one poll interval, losing the row costs the message. | `komira_notify/domain/notification.mojo`; `komira_job_manager/tests/test_komira_notifications.mojo` |
| N2 | **One dedupe key makes one notification, ever.** A publish is an insert-if-absent on `(environment, app, dedupeKey)` and answers whether it made a new one. A repeat with the same key changes nothing: no count, no new time, no new text; it only adds an inbox row for a named recipient who has none yet (N9). *Changed:* the earlier draft counted repeats and opened a new notification after an acknowledgement or a resolve. *Changed from the earlier tree:* its unique key was one global column and each row had one owner, so the recipient was part of the key (`review_pending:<review>:<reviewer>`); here the scope is per environment and app, because many apps share one service and one app's key must not suppress another's, and one notification holds many inbox rows. | ported | One logical failure seen by a thousand workers must be exactly one notification and one push. | `komira_notify/oltp/notification_store.mojo` (`insert`); `test_notification_store_surface`, `test_the_dedupe_collapse_is_the_databases` |
| N3 | **A condition that comes back is a new key.** The producer puts what separates one occurrence from the next into the key: an event id (a comment id, a job id), or a time bucket. *Changed:* the service no longer decides when a repeat is news; the producer's key does. | ported | A key without the comment id would make the second comment on a review dedupe against the first, and nobody is told. | `komira_board/domain/notification.mojo` (key helpers); `test_review_comment_notification_e2e` |
| N4 | **A time bucket is the floor of the time over a fixed window** (`floor(now_us / window_us)`, a true floor for negative times), and the window is one constant shared by whatever detects the condition and the key. A loop that crosses a bucket line may be told twice; the bound is one per bucket. A sliding window is refused. | ported | Truncation toward zero puts -1 and +1 in one bucket and silently drops a real notification; two copies of the window let the detector and the rate limit disagree; a sliding window needs a read the store does not have. | `komira_notify/domain/notification.mojo` (`service_event_bucket`); `test_the_bucket_is_a_floor_over_300_seconds`, `test_crossing_a_bucket_boundary_writes_a_second_notification`, `test_twelve_restarts_in_one_bucket_still_write_one_notification` |
| N5 | **A key starts with its kind and a colon** (`<kind>:<parts>`), and the service refuses a key that does not (400 `invalid_dedupe_key`). Within one app this keeps two kinds apart, the case the earlier global key also covered; the scope (N2) keeps apps apart. *Changed:* the earlier draft refused only a key that collided with another kind's live notification. | ported (the service now enforces it) | Two kinds keyed alike collide, and the survivor suppresses the other: a crash-loop notice would hide the job's terminal failure. | `komira_notify/domain/notification.mojo` (kind constants, key builders) |
| N6 | **No customer-authored text.** A title and a body are the producer's own fixed words plus ids, counts and tags; the subject's own text (a review title, a comment, a job's name, a mail subject) is never copied. The client shows real content by fetching the subject (`sourceRef`, `link`) with its own token. A length cap is not a mitigation. | ported | A review title copied into a row put customer content in a central store and in every push made from it; "240 bytes of a customer's words is customer content". The one producer that still copied a job name was a standing finding. | `komira_api/handlers/review_handlers.mojo`; `test_review_pending_notification_carries_no_review_title`, `test_review_comment_notification_carries_no_comment_body`, `test_the_notification_carries_no_customer_authored_text` |
| N7 | A notification carries `sourceRef`, an opaque reference to its subject that the producer's own client resolves (a review id, a room, a mailbox, a job's log location), next to an optional `link`. | ported | The client renders the subject from where it lives; the row carries only where to look. | `komira_notify/domain/notification.mojo` (`source_ref`) |
| N8 | **Each recipient has an inbox row** (notification, person) with `readAt` (absent until read) and a `version`. Reading is per person: `read` sets `readAt` by a compare-and-set on `version`, and the server reads the row and checks its owner first. | ported (the store), earlier design (the route) | Read state is server-authoritative on the one row, so it clears on every device; the route must confirm the row is the caller's before it changes it. | `komira_notify/oltp/notification_store.mojo` (`mark_read`, `get_by_id`); `test_notification_store_surface` |
| N9 | **A producer may name the recipients** (`recipients`: people), and when it does they are the recipients; the producer leaves out the person who caused the event. The list is de-duplicated and an empty subject is dropped; an explicit empty list writes nothing (200 `{notification: null, created: false}`). A repeat of the key that names someone with no inbox row yet adds that row and wakes that person only, so a reviewer added after the first publish is still told. When it names none, the recipients are the app's owner and its subscribers ([Recipients](#recipients)). | ported (named recipients), new (owner and subscribers) | "Nobody is notified of their own comment"; only required reviewers get a review's pending notice; a chat message goes to every member but its sender. | `komira_api/handlers/review_handlers.mojo`, `komira_chat_delivery/chat_push_notifier.mojo`; `test_review_comment_notification_e2e`, `test_fanout_writes_notification_per_other_member`, `test_republish_no_duplicate_no_repoke` |
| N10 | A named recipient the producer cannot resolve to a person is skipped and counted, and never stops the others. | ported | One unresolvable chat member must not deny the rest. | `komira_chat_delivery/chat_push_notifier.mojo`; `test_unresolvable_recipient_skipped_failsoft` |
| N11 | **A notification with no recipient is still written** (unattributed), and is never guessed into someone's inbox. It is never a push target. | ported | Every failure of a job with no known owner is still a valid record. A guessed owner routes a stranger's wake into a real person's inbox; a lookup for the empty owner matched every unattributed device across tenants, 212 failed lookups in a day. | `komira_job_manager/job_manager_service.mojo` (owner resolution, `run_push_trigger`); `test_nil_owner_makes_no_store_query_and_no_edge_call`, `test_nil_owner_does_not_wake_an_unattributed_device` |
| N12 | Kinds are text, never ordinals: adding one needs no migration. Each app declares its own; a shared package declares none of an app's kinds. | ported | Dragging one product's kinds into the shared package re-creates the coupling it exists to remove. | `komira_notify/domain/notification.mojo` |
| N13 | The store depends on komira's `db` only and uses its backend-neutral operations (insert-if-absent, conditional update, query), never raw SQL, so it behaves the same on SQLite and Postgres. Tables are created by tail-appended migration steps; an index is its own step, so a fresh and a live database agree. | ported | A SQL-only `INSERT ... WHERE NOT EXISTS` forced one backend and a second adapter; an index created with the table made fresh and upgraded databases differ. | `komira_notify/oltp/notification_store.mojo`, `komira_board/oltp/migration.mojo` |
| N14 | **A fresh store reads empty, never 500.** The service's migrations run at its boot, before it serves. | ported | A fresh deployment answered the inbox read with 500 "relation does not exist" because its tables were not in the boot chain. | `test_fresh_user_notifications_read_is_empty_not_500`, `test_pgstore_chain_idempotent_rerun_applies_nothing` |

### States, severity and history (new; the earlier tree had none)

| # | Rule | Kind |
|---|---|---|
| S1 | Four severities, in order: `info`, `warning`, `error`, `critical`. | new |
| S2 | Three states, shared by every recipient: `open`, `acknowledged`, `resolved`. A new notification is `open`; `resolved` is final. They exist for faults that a team owns; reading is the per-person mark (N8). | new |
| S3 | A person with a role on the app acknowledges an `open` notification, with an optional note; a `critical` one needs a note. A second acknowledgement is 409. | new |
| S4 | The producer resolves its notification by publishing the same key with `resolve: true`; a person with a role on the app resolves it by id. Resolving a resolved one, or a key with nothing live, changes nothing and answers 200. **A producer's resolve also marks every still-unread inbox row of it read** (a `read` history row by the app for each, none for a row already read): this is the earlier tree's drain by key, `mark_read_by_dedupe` in `komira_notify/oltp/notification_store.mojo`, made for a reviewer's verdict, which drains that reviewer's pending row from their unread count while the row stays in the full inbox (`test_review_pending_notification_flow`). | new (the shared state); ported (the drain) |
| S5 | Retiring an app resolves its live notifications with the note `app retired`. A publish by a retired app is 403. | new |
| S6 | Every event on a notification (opened, acknowledged, resolved, read) is a history row, never edited, kept forever. | new |

### Push

| # | Rule | Kind | The case that made it | Earlier file; earlier tests |
|---|---|---|---|---|
| P1 | **A push is content-blind:** its data is exactly `{id, kind}`, the notification's id and kind, and nothing else; the device fetches the notification with its person's token. The provider seam has no content parameter. *Changed:* the earlier draft added the environment id as a third field. *Changed from the earlier tree:* its key was `notifId`; here it is `id`, the spelling komira's `gcp_fcm` already uses, because the API and its clients are new. | ported | "Only {notifId, kind} ever enters send_one: no title, no body, no PII." A lock screen never shows what a notification says. | `komira_push/delivery_provider.mojo`, `komira_push/fcm_client.mojo`; `test_content_blind_only_notif_id_and_kind_reach_the_wire`, ported as `test_content_blind_only_id_and_kind_reach_the_wire`, asserting the key set is exactly `{id, kind}` |
| P2 | **One wake per device of each recipient, for a new notification only**, sent after the notification is committed. A repeat (N2) sends nothing, except to a named recipient it adds (N9). A resolve, an acknowledgement or a read sends nothing. *Changed:* the earlier draft pushed again on resolve. | ported | One push per logical event, by the same dedupe that makes one notification. | `komira_job_manager/job_manager_service.mojo` (`if is_new`); `test_idempotent_refire_no_duplicate_no_repoke`, `test_republish_no_duplicate_no_repoke` |
| P3 | **A push is best-effort and never retried.** It never fails, blocks or undoes the publish. A failure is named in one log line (owner, notification id, kind, the error verbatim) under the push channel's own tag; a success logs nothing. *Changed:* the earlier draft retried push from a delivery row; a lost wake now costs one poll of the inbox. | ported | A bare swallow hid a fan-out that failed on every wake, so whether any push ever fired was unknowable; a log of a fixed sentence with no error text was equally useless. | `komira_job_manager/job_manager_service.mojo` (`try_push_trigger`); `test_failed_push_is_named_not_swallowed`, `test_successful_push_reports_nothing`, `test_raising_edge_leaves_store_intact` |
| P4 | **The fan-out counts balance:** accepted + dead + transient = sent, and `sent = 0` is a distinct outcome. | ported | A reply of only {accepted, dead} could not tell "every credential was transiently refused" from "nothing was sent". | `komira_push/push_notify_handler.mojo`; `test_notify_response_ledger_balances`, `test_notify_response_zero_sent_is_a_distinguishable_world` |
| P5 | **Delivery goes through a provider seam:** `serves(transport)` and `send_one(credential, id, kind, reactor)`, on the caller's reactor; a credential goes to the first provider that serves its transport. A new transport is a new provider, never a branch at the call site. | ported | Every transport signals a dead credential differently; each provider maps its own signal to the common outcome. | `komira_push/delivery_provider.mojo`, `komira_push/push_notify_handler.mojo`; `test_registry_routes_fcm_credential_to_fcm_provider`, `test_fcm_provider_serves_only_fcm` |
| P6 | A credential whose transport no provider serves is reported dead, never dropped silently and never a crash. | ported | Surfaced, so the device re-registers. | `test_registry_reports_unserved_transport_as_dead_not_crash` |
| P7 | **A dead credential is deleted by (credential, owner)**, never by the credential alone; a provider's own "transient" (400, 401, 429, 5xx) deletes nothing. | ported | The same opaque token under two owners must survive the other owner's reap; a 401 is an auth blip, not a dead device. | `komira_notify/oltp/push_device_store.mojo` (`delete_by_token`); `test_delete_by_token_is_owner_scoped`, `test_fcm_401_is_transient_not_dead` |
| P8 | A failure to get the provider's own access token fails the whole fan-out loudly (named, P3); a per-credential failure never does. | ported | A provider that cannot authenticate must not fall back to anonymous and fail every call quietly. | `komira_push/fcm_client.mojo`, `komira_push/push_token_source.mojo` |
| P9 | The FCM message wakes a backgrounded app on every platform: Android priority high; APNs push type background, priority 5, content available; Web Push urgency high and a TTL of 3600 seconds. | ported | Priority 5 is the only legal priority for an iOS background push. | `komira_push/fcm_client.mojo`; `test_build_fcm_message_json_background_wake_shape` |
| P10 | Push is optional: with no provider configured, or a recipient with no device, the push step does nothing and logs nothing per notification; "no provider configured" is said once at boot. | ported | Logging each one rebuilt hundreds of lines a day of noise, and a person with no device would look like an outage. | `test_no_devices_makes_no_call`, `test_no_devices_is_not_a_fault`, `test_no_directory_installed_means_no_query_and_no_wake` |
| P11 | Push runs inside the service, which holds the device registry. *Changed from the earlier tree:* its separate push edge (stateless, addressed by credentials, behind a shared secret) is not carried. | new | The earlier edge existed because the earlier control plane could not hold customer device rows; here the service that owns the devices is the one that fans out, which is the earlier rule ("only the deployment that holds the device directory may fan out"). | (the edge: `komira_push/push_notify_handler.mojo`, `komira_push/bin/push_serve.mojo`) |
| P12 | **Each provider call has a deadline**, the `--push-timeout` flag, 5 seconds by default; an empty, non-numeric, zero or negative value falls back to 5 seconds, never to no deadline. A call past it counts as transient and deletes nothing. | ported | A hung push edge held the earlier caller for its 600-second default while ticks ran on the serving reactor. The earlier tree had no test of the parsing; the test here is new, with an injected clock. | `komira_job_manager/push_sender_client.mojo` |

### Push devices

| # | Rule | Kind | The case that made it | Earlier file; earlier tests |
|---|---|---|---|---|
| D1 | A device is (owner, platform, transport, credential, Web Push keys, label, user agent, created, last seen). `platform` is one of `web`, `desktop`, `ios`, `android`, `windows`; `transport` one of `fcm`, `apns`, `webpush`, `wns`, absent meaning `fcm`; anything else, or an empty credential, is 422. | ported | Text columns, so a new platform or transport is additive; an absent transport is an FCM credential. | `komira_notify/domain/push_device.mojo`, `komira_api/handlers/push_device_handlers.mojo`; `test_register_rejects_bad_body`, `test_register_rejects_bad_transport` |
| D2 | **Register is an upsert on (owner, credential)** and answers 200 with the stable device id. A repeat bumps `lastSeenAt` and the version and changes nothing else. *Changed:* the earlier draft keyed on transport too, answered 201 for a new device and updated the label. | ported | The client registers on every start; the same token from two logins is one device, and the client keeps the id to delete it at logout. | `komira_notify/oltp/push_device_store.mojo` (`upsert`); `test_upsert_insert_then_reupsert_is_idempotent`, `test_second_token_is_a_second_device`, `test_register_returns_200_and_device_id` |
| D3 | **The credential and the Web Push keys are never returned.** The list is the caller's devices, newest first, each with its id, platform, label and times only. | ported | The credential is a credential, held to the same rule as an API key's token. | `komira_api/handlers/push_device_handlers.mojo`; `test_list_hides_fcm_token`, `test_list_for_user_scopes_to_owner` |
| D4 | **Delete reads the row first:** absent id 404, another person's 403 and the row stays, the owner's 204. A client takes 404 as done. *Changed:* the earlier draft answered 204 in every case. | ported | A caller can never delete another person's device by guessing its id. | `komira_api/handlers/push_device_handlers.mojo`; `test_unregister_owner_204_other_user_403` |
| D5 | Every device call is the caller's own: the owner is always the caller; identity is the authorization. | ported | No workspace or membership question arises for one's own device. | `test_unauthenticated_401` |
| D6 | A Web Push device must carry both keys (`p256dh`, `auth`), and no other transport may. | new | The earlier tree stored a Web Push device without keys, which could never be sent to. | |
| D7 | Replace: a rotated credential for the same device id. Erase on removal: a member-removal notice deletes all of a person's devices and subscriptions and suppresses their pending mail. A person holds at most 20 devices (409 `too_many_devices`). | new | The earlier tree had no cap, so one client could grow the fan-out without bound, and no removal path. | |

### Mail (new; built to the earlier tree's delivery design)

| # | Rule | Kind | The case that made it |
|---|---|---|---|
| M1 | **Mail is delivered from an outbox, never inline:** each (notification, person, channel, purpose) has one delivery row, written in the transaction that opens the notification; a separate tick sends due rows. | earlier design | A down mail sender must not stall or fail the publish. |
| M2 | A delivery row is `pending`, `sent`, `failed` (with `attempts`, `nextAttemptAt` and the last error) or `suppressed` (final, for a person who left or a kind suppressed). | earlier design | The earlier delivery design's states, with `delivered` dropped: mail has no receipt. |
| M3 | **A sender claims a due row before sending**, ordered by `nextAttemptAt`, by a compare-and-set; only the claimant sends, then sets `sent`, or `failed` with backoff. At least once, never twice at the same time. | earlier design | SMTP has no idempotency key, and an error after the end of data may mean the mail was delivered, so the claim is the guard. |
| M3a | The claim sets a 60-second lease, and a lapsed lease makes the row due again; backoff starts at 5 seconds and doubles to at most 10 minutes. A row is per (notification, person, channel, purpose). The earlier design's per-device push attempts (`deliver:<notification>:<device>`) are not carried: push stays a single best-effort send (P3). | new | The earlier design gave no lease or backoff numbers; these bound a crashed sender's row to one minute and a failing mail server to one try in ten minutes. |
| M4 | The mail is built once with `mail_message`, with a `Message-ID` derived from the delivery's key, and sent as those bytes: over `smtp_client`, or over `aws_sesv2` as raw content, never simple content. | new | Only raw content keeps the derived `Message-ID`, so a mailbox can fold the one resend after a crash. |
| M5 | A mail carries the notification's own fields and no customer text (N6). An open-purpose row is written for each recipient whose mail rule matches ([Recipients](#recipients)), in the transaction that opens the notification or adds the recipient; a resolve by the producer or a person writes a resolve-purpose row for each person who has an open-purpose row; a retire mails nobody, because the app is gone. | new | |

### The service itself

| # | Rule | Kind | The case that made it | Earlier file; earlier tests |
|---|---|---|---|---|
| C1 | **Configuration is flags; there is no environment variable** but the platform-set port and the providers' standard credentials. An unknown, empty, repeated or missing required flag refuses to start before the port is bound. | ported | A default project id made an unconfigured service boot healthy and send every push nowhere; the failure showed as silence, never as a failed health check. | `komira_push/push_params.mojo`; `test_both_push_parameters_are_required_with_no_default`, `test_the_app_refuses_to_start_without_a_required_parameter` |
| C2 | A secret is named by a flag (a file or a secret store reference), never passed as a value, and is resolved once at boot with a deadline of 30 seconds. An error, a missing or empty payload, a zero-length value or an empty set stops the boot. A secret is not reloaded: a rotation needs a restart. | ported | Command lines are world-readable; an empty secret set fails closed while the health check stays green, which is indistinguishable from never configured. | `komira_push/push_secret_resolve.mojo`; `test_the_secret_parameter_carries_a_handle_never_a_value` |
| C3 | `GET /health` and `GET /healthz` answer 200 without auth; every other unknown path is 404. | ported | A startup probe that asked for `/healthz` got 404 eighteen times and the healthy instance never started. | `komira_push/push_notify_handler.mojo`; `test_the_edge_route_set_is_closed` |
| C4 | Any periodic tick (the mail sender) does at most a fixed number of store round trips per tick (a flag, 16 by default; a non-positive value is clamped to 1, never 0 or unbounded), and remembers each row it has finished on either answer ("done now" and "already done"), recorded only after the call returns so a call that raised is retried; bounding delays work and never drops it. A test starts from a store that already holds finished rows, so the "already done" answer is reached, and does not depend on row order. | ported | A tick that re-read every row it had ever seen outgrew its interval and the instance was killed by its startup probe. | `komira_job_manager/job_manager_service.mojo` (`run_notify`); `test_notify_tick_is_bounded_and_memoized`, `test_notify_memo_records_the_already_present_answer_too` |
| C5 | A store fault on a read is a logged 500 under the surface's own tag, never a raise; the connection is given back on every path. | ported | A fault logged under another surface's tag sent the search to the wrong service. | `komira_api/handlers/notification_handlers.mojo` |

### Not carried

- The earlier tree's kinds (a job failure, a crash loop, a held restart, and its product's review, chat,
  mail and calendar kinds): each producer declares its own.
- Its separate push edge, its shared-secret header and its per-tenant secret map (P11).
- Its legacy device body (`fcmToken`), its tagged body's field name `token` (here `credential`), and its
  `/api/v1` prefix (here `/v1`): the API here is new and has no older client, so the ported tests change
  their request bodies and paths to match.
- Its inbox read handlers: they were never served by a deployment, and the API here replaces them.
- Its tests' driving of a database through an environment variable, and the notes in test headers about
  injected defects: the behaviours are ported, not that bookkeeping.

## The notification

| Field | Type | Set by |
|---|---|---|
| `id` | `<environment_id>.n.<uuid>`, the UUID a version 7 UUID from komira's `uuid` | the service |
| `environmentId`, `app` | strings | the service; `app` from the token |
| `kind` | `[a-z][a-z0-9_]{0,62}`, declared in the app's record | the producer |
| `severity` | `info`, `warning`, `error` or `critical`; the kind's default when left out | the producer |
| `title` | 1 to 200 bytes, one line, the producer's own words (N6) | the producer |
| `body` | 0 to 4000 bytes, the producer's own words, ids and counts (N6) | the producer |
| `sourceRef` | 0 to 500 bytes, opaque (N7) | the producer |
| `link` | an absolute `https` URL up to 2000 bytes, or absent | the producer |
| `dedupeKey` | `<kind>:<parts>`, 1 to 200 bytes of printable ASCII (N5), or absent | the producer |
| `state` | `open`, `acknowledged`, `resolved` | the transitions below |
| `createdAt` | microseconds since the epoch, as a decimal string | the service's clock |
| `acknowledged` | `{by, at, note}` or absent | the service |
| `resolved` | `{by, at, note, cause}` or absent; `cause` is `producer`, `person` or `appRetired` | the service |

An inbox row is (notification, person, `readAt`, `version`). `by` is `{"person": {"iss", "sub"}}`,
`{"app": name}` or `{"service": "registry"}`.

## Publish, and every transition

A publish is `kind`, `severity`?, `title`, `body`?, `sourceRef`?, `link`?, `dedupeKey`?,
`recipients`? (people, each `{"iss", "sub"}`), and `resolve`? (default false). It is one transaction:
the insert-if-absent of the notification (N2), its inbox rows, its mail delivery rows and its history
row (the mail rows from slice 14 on); push follows after the commit (P2).

| # | Before | Event | `by` | After | History | Reply |
|---|---|---|---|---|---|---|
| 1 | no key given | publish | the app | new, `open` | `opened` | 201 `{notification, created: true}` |
| 2 | no notification with this key | publish | the app | new, `open` | `opened` | 201 `{notification, created: true}` |
| 3 | a notification with this key, any state | publish | the app | unchanged (N2), except an inbox row (and a wake) for each named recipient who has none yet (N9) | none | 200 `{notification, created: false}` |
| 3a | none | publish with an explicit empty `recipients` | the app | nothing written | none | 200 `{notification: null, created: false}` |
| 4 | a key not starting with `<kind>:` | publish | the app | nothing | none | 400 `invalid_dedupe_key` |
| 5 | `open` or `acknowledged` | publish `resolve: true` with its key | the app | `resolved`, cause `producer`; every unread inbox row read (S4); resolve-purpose mail rows (M5) | `resolved`, and `read` per drained row | 200 `{notification}` |
| 6 | `resolved`, or no notification with the key | publish `resolve: true` | the app | unchanged | none | 200 `{notification}` or `{notification: null}` |
| 7 | any | publish `resolve: true` without a key | the app | nothing | none | 400 `resolve_needs_dedupe_key` |
| 8 | `open`, below `critical` | acknowledge, note optional | a person with a role on the app | `acknowledged` | `acknowledged` | 200 |
| 9 | `open`, `critical` | acknowledge without a non-blank note | the same | unchanged | none | 400 `note_required` |
| 10 | `acknowledged` or `resolved` | acknowledge | the same | unchanged | none | 409 `not_open` |
| 11 | `open` or `acknowledged` | resolve by id, note optional | the same | `resolved`, cause `person`; resolve-purpose mail rows (M5) | `resolved` | 200 |
| 12 | `resolved` | resolve by id | the same | unchanged | none | 200 |
| 13 | an inbox row, unread | read | its person | `readAt` set, `version` + 1 | `read` | 200 |
| 14 | an inbox row, already read | read | its person | unchanged | none | 200 |
| 15 | someone else's inbox row, or none | read | a person | unchanged | none | 404 `not_found` |
| 16 | `open` or `acknowledged` | the app is retired | the registry (`{"service": "registry"}`) | `resolved`, cause `appRetired`, note `app retired` | `resolved` | 200 to the retire hook |
| 17 | any | publish by a retired app | | nothing | none | 403 `app_retired` |

Two publishes with one key at the same time make one notification: the store's unique constraint on
`(environment, app, dedupeKey)` decides, and the loser gets row 3. A resolve racing an acknowledgement
or another resolve applies in the order the store serialises them; the second gets row 10 or 12.

## Recipients

A publish that names `recipients` gets exactly those (N9), less any the directory does not know (N10).
A publish that names none gets the app's owner (a person, or each member of a team when the rows are
written) and every subscriber whose subscription matches: a subscription is (person, app, kind or all
kinds, channel, minimum severity), and matches at or above that severity. A subscriber with no role on
the app is dropped, and so is anyone no longer a member of the environment. The owner always gets the
inbox row; mail for the owner defaults to `error` and above, and an owner's own mail subscription for a
kind replaces that default. Any recipient, named or not, is mailed when their own mail subscription
for the app and kind matches; a named recipient has no mail default. Push goes to every device of every recipient that has an inbox row (P2).
With neither recipients nor an owner the notification is written with no inbox row (N11).

## History

A history row is (`notificationId`, `seq` from 1 with no gaps, `event`: `opened`, `acknowledged`,
`resolved` or `read`, `at`, `by`, `note`, `cause` on `resolved`). Rows are never edited and kept forever.
A notification equals the replay of its rows. A reader skips an event name it does not know, so new
events are additive. History is read by app, kind and time, for apps the caller has a role on.

## Push devices

A person's devices are where their pushes go (rules D1 to D7). The calls, each on the caller's own
devices: register (`POST /v1/push/devices`), replace (`PUT /v1/push/devices/{id}`), delete
(`DELETE /v1/push/devices/{id}`), list mine (`GET /v1/push/devices`). A device id is
`<environment_id>.d.<uuid>`. Erase on removal is the internal removal hook below.

## How a producer proves which app it is

1. The app holds its OIDC client's credential (a client secret, or a `private_key_jwt` key as
   [HTTP auth](http_auth.md) describes), read from a file named by a flag.
2. It gets an access token with the client-credentials grant; its `sub` and `client_id` are its client
   id, and its `roles` claim holds `{"<app>": ["publisher"]}`, granted at registration.
3. The service checks, in order: `iss` equals its `issuer_url` (else 401 `wrong_issuer`); the signature
   against that issuer's keys (else 401 `invalid_token`); `aud`, `exp`, `nbf` (else 401
   `invalid_token`); `sub` equals `client_id` and is the `auth.client_id` of a record of this
   environment (else 403 `not_an_app`); the record is not retired (else 403 `app_retired`);
   `roles[<record name>]` holds `publisher` (else 403 `role_missing`); the body is valid (else 400);
   `kind` is not `health` (else 403 `reserved_kind`); `kind` is declared (else 422 `unknown_kind`).
4. The producer is that record's name; the request has no app field, and an unknown field is ignored.

The registry publishes kind `health` once per outage for an app whose `health_url` fails, key
`health:<app>:<episode>`, the episode being the time of the first failed poll in microseconds (N3),
which the registry keeps until the app is up and then resolves that key. Its `by` is
`{"service": "registry"}`. It and the retire and removal hooks are
internal calls under `/internal/`: the registry's two take the registry's own client token (its client
id named by the `--registry-client-id` flag; any other is 403 `not_registry`); the removal hook takes
the issuer's member-removal notice, a compact JWS with `iss`, `sub`, `removedAt` and `jti`, verified
against the issuer's keys (else 401 `invalid_notice`), which deletes the person's devices and
subscriptions and suppresses their pending mail. The issuer must add that notice; it is specified here.

A person's call carries a person's token from the login system; checks 1 to 3 above apply, and an app's
token on a person's call is 403 `not_a_person`.

## The API

HTTP/JSON under `/v1`, every call with a bearer token. JSON names are camelCase and times are
microseconds since the epoch as decimal strings, as the earlier tree's API was; an error is
`{code, message}`. The API comes before any UI and serves any client.

| Call | Path | Who | Request | Reply |
|---|---|---|---|---|
| Publish | `POST /v1/notifications` | an app's `publisher` token | as [Publish](#publish-and-every-transition) | 201 or 200 `{notification, created}` (`notification` null for an explicit empty `recipients`); on resolve 200 `{notification}` |
| List my inbox | `GET /v1/notifications?since=&kind=&unread=&state=` | a person | all optional | 200 `{notifications}`: the caller's own, newest first, at most 100 |
| Get | `GET /v1/notifications/{id}` | a recipient, or a person with a role on the app | | 200 `{notification, readAt}` |
| Read | `POST /v1/notifications/{id}/read` | the recipient | | 200 |
| Acknowledge | `POST /v1/notifications/{id}/ack` | a person with a role on the app | `note` (required for `critical`) | 200 `{notification}` |
| Resolve | `POST /v1/notifications/{id}/resolve` | the same | `note`? | 200 `{notification}` |
| History | `GET /v1/notifications/history?app=&kind=&since=&until=` | a person | | 200 `{events}`, at most 100, for apps the caller has a role on |
| Subscriptions | `GET`, `PUT`, `DELETE /v1/subscriptions` | a person, for an app they hold a role on | `app`, `kind`?, `channel`, `minSeverity` | 200 / 204 |
| Register device | `POST /v1/push/devices` | a person | `platform`, `transport`?, `credential`, `keys`? (`{p256dh, auth}`), `label`?, `userAgent`? | 200 `{deviceId}` |
| Replace device | `PUT /v1/push/devices/{id}` | its owner | `credential`, `keys`? | 200 `{deviceId}`; 404, 403 as delete |
| Delete device | `DELETE /v1/push/devices/{id}` | a person | | 204; 404 absent; 403 another person's |
| List my devices | `GET /v1/push/devices` | a person | | 200 `{devices}`: `deviceId`, `platform`, `label`, `createdAt`, `lastSeenAt` |

**Listing (ported).** The list is the caller's own inbox, newest first by `createdAt`, at most 100 rows;
`since` is an inclusive lower bound on `createdAt` and is the only paging device: a client asks for
what is new since its last read. `since` is read leniently: absent, empty, negative or malformed means
"from the beginning", never an error, because a malformed watermark from a polling client must not turn
into an error on every poll. `kind` filters by equality; `unread=true` keeps rows with no `readAt`.
Each item is `id`, `app`, `kind`, `severity`, `state`, `title`, `body`, `sourceRef`, `link`,
`createdAt` and `readAt`; the dedupe key and the version are not shown.

**Request rules.** A body is a JSON object of at most 16 KiB with no duplicate keys; a field over its
limit is refused, never cut; a field of the wrong type is 400 `invalid_request`. Order: the token
checks, then the body, then the kind, then the state.

### Errors

| Code | Status | When |
|---|---|---|
| `invalid_token`, `wrong_issuer`, `invalid_notice` | 401 | as the producer checks and the removal hook say |
| `not_an_app`, `not_a_person`, `app_retired`, `role_missing`, `reserved_kind`, `not_registry` | 403 | as above; `role_missing` also for acknowledge, resolve or a subscription without a role on the app, existing or not |
| `forbidden` | 403 | deleting or replacing another person's device (D4) |
| `invalid_request`, `field_too_long`, `invalid_severity`, `invalid_link`, `invalid_dedupe_key`, `resolve_needs_dedupe_key`, `note_required` | 400 | the request rules and the transition table |
| `unknown_kind`, `unknown_channel`, `invalid_device` | 422 | an undeclared kind; a channel other than `inbox` or `mail`; a bad platform, transport, credential or key pair (D1, D6) |
| `not_found` | 404 | an id not of this environment's shape, or of nothing the caller may see; an absent device |
| `not_open`, `too_many_devices` | 409 | row 10 (acknowledge when not open); a 21st device (D7) |

**Versioning.** Additive only: a new optional field, a new reply field, a new history event, a new error
code. Severities and states are closed sets; changing them is a `/v2`.

## Producer mapping

This section maps the alert sources of five open-source projects onto kinds: hostkeeper, jobscheduler,
kbf and mopm (each in its own `komira-ai` repository) and this repository's own main-red alert. It is
marked to move out of this doc into a home of its own; the rest of the doc does not depend on it, and
nothing in it names a deployment, a host or an account.

The rows come from each producer's source on its `main` branch at the time of writing; the files each
table was read from are named under its heading, as paths in that project's repository. A producer
adopts its rows in its own change, with a publish client behind a flag; until then nothing here changes
what it does.

Rules every row follows:

- **The app is the producer's registered name**, and its record declares every kind in its table.
- **The dedupe key is `<kind>:<parts>`** (N5), the parts naming one instance, joined by `:`. A
  condition that clears and can come back adds `:<episode>`, the time the producer first saw this
  occurrence, in microseconds (N3), which the producer keeps until the clear; the tables show the key
  without it. A one-time event (a job's end, a red-main issue) needs none. Where the producer already
  has a key that starts with its kind, that key is used as is.
- **A clear is `resolve: true` with the same key.** A producer whose source has no clear event today
  needs one added: the producer's section says so.
- **`sourceRef` and `link`** point at the producer's own record and page for the instance (its console, status page or issue),
  never at the notification service.
- **`error` is a level a producer may leave unused.** hostkeeper's alerts have only `critical` and
  `warning`, and they map one to one.

### hostkeeper: host alerts and the host-health kinds

Source, in `komira-ai/hostkeeper`: `crates:hostkeeper-coordinator:src:alerts_kind.rs` and `alerts.rs`
(the built kinds and their severities), `crates:hostkeeper-proto:proto:hostkeeper:operator:v1:operator.proto`
(`AlertKind`), `docs:design:host-health-alerts.md` sections 5.1 and 5.2 (the host-health kinds, designed,
not built).

Today the coordinator derives alerts on every observation and forgets one silently when its condition
ends; nothing is sent anywhere. The host-health design adds an `alert_raised` and an `alert_cleared`
record for every alert that names a host. The publish client publishes on `alert_raised` (or, for an
alert that names no host, when the derivation first finds it) and resolves on `alert_cleared` (or
when the derivation stops finding it). A coordinator restart re-finds a standing condition and
publishes it again with the same key, which changes nothing (N2): the episode is the time of the
alert's `alert_raised` record, which the design writes once per condition. An alert that names no host
has no record; its episode is the time the derivation first found it, so after a restart that loses
that time it is a new notification.

| hostkeeper kind | Severity | Dedupe key | Fires | Clears |
|---|---|---|---|---|
| `halt` | critical | `halt:<service>` (the groups sharing the halt go in the body) | a service of the rollout file is halted | the halt is cleared |
| `waiting_for_operator` | warning | `waiting_for_operator:<request>` | an enrollment request waits | the request is approved or removed |
| `duplicate` | critical | `duplicate:<host>` | two live daemons report one identity | the store no longer marks the host duplicate |
| `duplicate_claim_pending` | warning | `duplicate_claim_pending:<request>` | a request claims another host's or request's identity | the request is resolved |
| `failed_canary` | critical | `failed_canary:<service>:<version>:<host>` | a canary failed a release | the version is no longer marked bad |
| `held_on_bad_version` | warning | `held_on_bad_version:<service>:<host>` | a held host runs a version marked bad | the hold is released or the mark removed |
| `abandoned_while_updating` | warning | `abandoned_while_updating:<service>:<host>` | a host stays excluded after an abandoned update | the host is no longer excluded |
| `silent_host` | warning today; critical with the host-health change | `silent_host:<host>` | no heartbeat for the silence limit | the host beats again |
| `cert_near_expiry` | warning | `cert_near_expiry` | the certificate served to hosts is near expiry or expired | it is renewed |
| `store_unreachable` | critical | `store_unreachable` | the coordinator lost its database session | the link is back |
| `trusted_root` | warning | `trusted_root:<host>` | a host's trusted root is stale, missing or unreadable | its heartbeat no longer says so |
| `prerequisite_failed` | warning | `prerequisite_failed:<host>` | a host's prerequisite failed | none is failed |
| `xcode_release_waiting` | warning | `xcode_release_waiting:<version>` | a newer Xcode release is not in the store | the store holds it |
| `xcode_version_taken` | warning | `xcode_version_taken:<version>` | a second build under a held version was refused | the held archive is removed |
| `updates_due` | warning | `updates_due:<group>`, or `updates_due:-` for hosts in no group | a group's hosts report maintenance due | none is due |
| `failed_update` | critical | `failed_update:<service>:<host>` | a host failed to reach the version its group wants | the host reports another outcome, or another version is wanted |
| `host_halt` | critical | `host_halt:<service>:<host>` | a host holds a halt of its own | the host no longer reports it |
| `maintenance_halted` | critical | `maintenance_halted:<host>` | a maintenance step failed and the host stays cordoned | the turn moves on after a retry or put back |
| `maintenance_not_back` | critical | `maintenance_not_back:<host>` | a host rebooting in maintenance is not back | the host reports again |
| `repeated_deferral` | critical | `repeated_deferral:<service>:<host>` | a host declined the wanted version three times in a row | the host updates, gives another reason, or another version is wanted |
| `hardware_fault` (designed) | the record's: warning, or critical, which cordons | `hardware_fault:<host>:<finding>` | a memory, CPU, PCIe, thermal, power or board record at warning or above | the record is deasserted or leaves the 7-day window |
| `capacity_regressed` (designed) | warning | `capacity_regressed:<host>:<finding>` | installed capacity is below the baseline | the record is deasserted (a rebaseline does this) |
| `storage_failing` (designed) | the record's; a nearly full file system is warning at 90% and critical at 97% | `storage_failing:<host>:<finding>` | a disk or file-system record, or a nearly full file system | the record is deasserted or ages out |
| `unexpected_reboot` (designed) | warning | `unexpected_reboot:<host>:<boot id>` | a reboot with no clean-shutdown marker in the last 24 hours | it leaves the 24-hour window |
| `service_unhealthy` (designed) | warning; critical after 30 minutes | `service_unhealthy:<service>:<host>`, or `service_unhealthy:<service>:group:<group>` for the collapsed alert | a managed service is unhealthy past the limit | it is healthy again |
| `service_crash_loop` (designed) | critical | `service_crash_loop:<service>:<host>` | restarts past the limit in 10 minutes | the derivation no longer finds it |
| `host_not_monitored` (designed) | warning | `host_not_monitored:<host>:<source>` | an expected source is unsupported or unreadable | the source reports again |
| `bmc_missing` (designed) | warning | `bmc_missing:<host>` | a Linux host's BMC is absent or does not answer | the BMC answers |

Not mapped: `AlertKind` values 12 to 15. They are kept in the proto because a shipped value is never
removed, and no coordinator raises them since the coordinator's device management was removed.

`service_unhealthy` rising to `critical` after 30 minutes is a second notification, its key ending
`:critical`, because a repeat changes nothing (N2); the clear resolves both.

hostkeeper's own acknowledgement (`hk alerts ack`, with notes) and this service's acknowledgement are
separate for now: acknowledging in one does not acknowledge in the other. The console banner stays.

### jobscheduler: `js-alert`

Source, in `komira-ai/jobscheduler`: `crates:js-alert` (the webhook sender, its dedupe and retry), and
its three callers: `crates:js-lease-server` (the scaler's alerts in `scaler:alert.rs`, and
`store_health.rs`) and `crates:js-watch` (`watcher.rs`).

`js-alert` posts `{source, key, text}` to a webhook with an optional bearer token. It has no kind, no
severity and no clear: it sends a key on first appearance, resends it every `repeat_after` while the
condition holds, and forgets it silently when the condition ends. Its key already starts with its kind
(the part before the first `:`), so the mapping keeps the key as is. Adopting the service needs four
changes in `js-alert`:

1. A body in the API's fields: `kind` from the key's prefix, `dedupeKey` the key followed by
   `:<episode>` (N3), `title` the text, and a severity per prefix (the table below). The text names
   hosts, pools and instances, which are the scheduler's own words, not a customer's (N6).
2. A clear when a key leaves the set of holding alerts, sent as `resolve: true`.
3. No resend while a condition holds. Today it resends every `repeat_after`; against this service a
   resend with the same key changes nothing (N2), so it only costs a call, and the client publishes on
   first appearance and on clear only.
4. A client-credentials token from the issuer in place of the optional static bearer token. The
   sender already posts to `https` URLs, so the transport needs no other change.

The lease server and the watcher publish as one app, `jobscheduler`; their keys never collide, because each starts with its own kind (N5). The severities are assigned here: the source has none.

| `js-alert` key | Kind | Severity | Fires | Clears |
|---|---|---|---|---|
| `orphan:<pool>:<name>:<cloud id>` | `orphan` | warning | a machine of ours that no record knows; counted against the caps and never released | the record goes or stops being an orphan |
| `pool:<pool>:<name>:<cloud id>` | `pool` | warning | a counted record of a pool the server no longer has | the pool returns or the record goes |
| `silent:<host>` | `silent` | warning | a host silent past twice the unknown hold, with its lease given up, not busy, and not marked for release | the condition stops holding |
| `releasing:<pool>:<name>:<cloud id>` | `releasing` | warning | a release the provider does not confirm in time | the record leaves releasing |
| `revoke:<host>` | `revoke` | error | a host's join token could not be revoked, so its machine is kept | the revoke succeeds |
| `remove:<host>` | `remove` | warning | the registry refuses to remove a gone machine's host | the removal succeeds |
| `brake:<pool>` | `brake` | error | too many boots failed in a row; the pool launches nothing until an operator resets the brake | the brake is reset |
| `offer:<provider>:<offer>:<zone or ->` | `offer` | info | an offer whose machine did not match was cooled down | the cool-down ends |
| `store:unreachable` | `store` | critical | the lease server's store has failed for its window | the first good tick |
| `heartbeat:<pool>` | `heartbeat` | error | a pool that must tick has not ticked for the stale limit | the tick moves or the pool goes |
| `heartbeat` | `heartbeat` | error | the watcher cannot read the server's status for the stale limit | the status reads again |
| `list:<cloud>` | `list` | warning | the watcher cannot list a cloud's instances, so nothing is checked | the listing succeeds |
| `unexplained:<cloud>:<instance id>` | `unexplained` | error | an instance the server's status does not explain, for the confirm ticks | it is explained or gone |
| `sweep:<cloud>` | `sweep` | warning | the leftover sweep failed | a later sweep succeeds |
| `stray:<kind>:<region>:<id>` | `stray` | warning | the sweep found a leftover with the scheduler's marks | a later sweep no longer lists it |

The two `heartbeat` keys share a kind and differ in key, so they are two conditions.

### kbf: `kbf-alert`

Source, in `komira-ai/kbf`: `crates:kbf-alert` (`alert.rs`, `book.rs`, `outbox.rs`, `webhook.rs`), and
the alerts kbf's design docs plan.

`kbf-alert` is a library with no caller yet. It already has what the service needs: an alert book
keyed by `(rule, subject)` with hysteresis, a `raised` and a `resolved` transition, a severity of
`info`, `warning` or `critical`, and a durable outbox delivered at least once. It defines no rule names:
each caller chooses them. So the mapping is one rule, not a list:

| `kbf-alert` field | Notification field |
|---|---|
| `rule` | `kind` (the caller's rule names are the kinds kbf's record declares) |
| `rule`, `subject` and `first_seen` | `dedupeKey`: `<rule>:<subject>:<first_seen>` (the episode, N3) |
| `severity` (`info`, `warning`, `critical`) | the same `severity`; kbf leaves `error` unused |
| `transition: raised` | a publish |
| `transition: resolved` | a publish with `resolve: true` |
| `summary` | `title` |
| `fix` | `body` |

Three changes are needed in `kbf-alert` to adopt the service:

1. The webhook sender refuses `https` today, and the service is `https` only.
2. The sender's static bearer token becomes a client-credentials token from the issuer.
3. The outbox sends strictly in order and retries its head forever, so one event the service refuses
   for good would hold every later one, resolves included. The sender treats a 400, 403, 404, 409 or 422 as a
   refusal: it logs it, drops that event and moves on. A 401 (a credential to fix), other statuses and
   network errors keep retrying.

The alerts its design docs plan (a capability withdrawn, a farm fault without a probe, a node
suspected, a farm verdict memoised, a lost blob, a held rollout, a client gate waiting, a node not
back, a credential near expiry) each become a kind when their caller lands.

### jobscheduler: job completion callbacks

Source, in `komira-ai/jobscheduler`: `crates:js-callback`, `crates:js-lease-server` (the delivery of
callbacks), `docs:design:job-retry-and-completion-callback.md`, and `JobState` in the job proto.

A completion callback is not a notification. It is a bare POST with an empty body, signed with the
submitter's per-job key (Standard Webhooks v1: `webhook-id`, `webhook-timestamp`,
`webhook-signature`), sent once when a job has finally ended, at least once, and identical for every
end state. The server refuses a job with a callback today, so none is sent yet. The callback stays as
designed. A small registered bridge app receives callbacks for the jobs it submitted or was given,
reads the job with its own token to learn how it ended, and publishes (the kinds and severities are
assigned here):

| Job end state | Kind | Severity | Dedupe key |
|---|---|---|---|
| `SUCCEEDED` | `job_succeeded` | info | `job_succeeded:<job id>` |
| `FAILED` | `job_failed` | error | `job_failed:<job id>` |
| `CANCELLED` | `job_cancelled` | info | `job_cancelled:<job id>` |
| `LOST` | `job_lost` | error | `job_lost:<job id>` |
| `FAILED_TO_START` | `job_failed_to_start` | error | `job_failed_to_start:<job id>` |

A job ends once, so the bridge never resolves these; a person acknowledges or resolves them. A
repeated callback (the same `webhook-id`) publishes the same key, which changes nothing (N2). Which job kinds the bridge maps, and
what it does on a callback that expires undelivered, belong to the bridge's own design.

### mopm

Source, in `komira-ai/mopm`: `service:infra:stacks:lib:publish-stack.ts` (the alarms),
`docs:what-mopm-stores.md`.

mopm sends no mail today, and no mopm doc plans one. mopm stores no email address, so it has no
recipient to mail. Its alert-like producers are eight registry alarms defined in its infrastructure
stack, each wired to no action. They map as below (the kinds and severities are assigned here; one
deployment of mopm is one app in its environment, so the deployment's stage is not in the key):

| mopm alarm | Kind | Severity | Fires | Clears |
|---|---|---|---|---|
| `native-mirror-failed` | `native_mirror_failed` | error | the native mirror failed at least once in its 6-hour period | a period with no errors |
| `validate-dlq-depth` | `dead_letters` | error | a validate message failed 3 times and sits in the dead-letter queue | the queue is redriven or emptied |
| `index-dlq-depth` | `dead_letters` | error | the same, for the index queue | the same |
| `group-dlq-depth` | `dead_letters` | error | the same, for the group queue | the same |
| `group-invariant` | `group_invariant` | critical | a committed group has a member a reader cannot account for | a period with no such reading |
| `group-pending-rows` | `group_pending_rows` | warning | a package holds 100 or more pending version rows | the maximum drops below 100 |
| `group-oldest-active` | `group_stalled` | warning | a validating or committed group shows no sign of life for 30 minutes | the age drops below 30 minutes |
| `group-stalled` | `group_stalled` | error | the sweeper gave up resending a group; a person decides | the group is ended or left |

The dedupe key is `<kind>:<alarm name>:<episode>`, the episode being the time of the alarm's
`ALARM` transition, so the three dead-letter alarms are three conditions of one
kind. Publishing needs a small forwarder from the alarm's state changes (`ALARM` publishes, `OK`
resolves); the mail and account events a person might want from mopm (a namespace claimed, a version
published, a member changed) are mopm's own design to add as kinds.

### komira: main red

Source, in this repository: [`release:ci:main_red.zig`](../../release/ci/main_red.zig) and
`release:ci:main_red:`, the `main-red` workflow, [ci.md](../ci.md).

When a watched workflow's push run on `main` fails, the `main-red` workflow opens one issue labelled
`main-red` or, when one is open, comments on the oldest open one; a green run closes every open one
with `Fixed: main is green at ...`. A red run whose head a later green run already contains writes
nothing.

| Event | Publish |
|---|---|
| a red run, no open issue (the issue is opened) | kind `main_red`, severity `error`, key `main_red:<repository>:<issue number>`, published after the workflow's duplicate check so the number is the oldest open issue's, title the issue's title, body the run's fields (`Run`, `Head`, `Last green`, `Culprits`, `Failing`), link the issue |
| a red run, an issue is open (a comment) | the same key, which changes nothing (N2) |
| a green run (the issues are closed) | `resolve: true` with the same key |
| a duplicate issue from a race, closed at once | nothing: the publish waits for the duplicate check and uses the oldest issue's number |

Severity `error`, not `critical`: the rule for a red main is to fix forward or revert within the hour
([ci.md](../ci.md)), which a person does from the issue; nothing is lost while it is red. To publish,
the workflow needs an app credential of its own, which is the main-red adopter's change to design.

## Where each part lives

Generic libraries are Mojo packages in **komira**, which every repository consumes. The service is
**komira-work**, an open-source repository that consumes komira's libraries and publishes no Mojo
library of its own; its packages are internal to it. Each producer's adoption lands in that producer's
repository. The API is separate from any user interface: the API is built first, and a UI waits for
komira's Mojo UI libraries.

| Part | Repository | Package | From the earlier tree |
|---|---|---|---|
| A claim ordered by a due time, with a lease | komira | `db` (an extension) | new; the earlier delivery design's claim |
| The push provider seam: the trait, the credential, the outcome, the registry, the balanced counts | komira | `push_provider` (new) | ported: `komira_push/delivery_provider.mojo`, the fan-out of `komira_push/push_notify_handler.mojo` |
| The FCM wake shape for every platform, and `source` optional | komira | `gcp_fcm` (an extension) | ported: `komira_push/fcm_client.mojo` (`build_fcm_message_json`) |
| The FCM provider | komira | `push_fcm` (new) | ported: `FcmProvider` in `komira_push/fcm_client.mojo` |
| The producer's publish client and the time-bucket helper | komira | `notify_client` (new) | ported: `service_event_bucket` and the key builders of `komira_notify/domain/notification.mojo`; the never-raise rule of the producers |
| Web Push sending with VAPID; APNs; WNS | komira | `webpush` (an extension), `apns`, `wns` (new) | earlier design only (the earlier tree served FCM alone) |
| The notification, inbox and history store | komira-work | `notify_store` | the pattern of `komira_notify/domain/notification.mojo` and `komira_notify/oltp/notification_store.mojo` |
| The device store | komira-work | `notify_devices` | ported: `komira_notify/domain/push_device.mojo`, `komira_notify/oltp/push_device_store.mojo` |
| Subscriptions and the recipient resolver | komira-work | `notify_recipients` | new |
| The HTTP API, the flags, the boot | komira-work | `notify_api` and the `notify_service` binary | ported rules of `komira_api/handlers/push_device_handlers.mojo`, `komira_api/handlers/notification_handlers.mojo`, `komira_push/push_params.mojo`, `komira_push/push_secret_resolve.mojo` |
| The push channel | komira-work | `notify_push` | ported: `run_push_trigger` and `try_push_trigger` of `komira_job_manager/job_manager_service.mojo` |
| The mail channel | komira-work | `notify_mail` | earlier design (the outbox) |
| A UI | komira-work, later | | not carried: the earlier tree's TypeScript UI is not ported |

Every ported line meets komira's rules: no date before the public history, no name of the earlier
tree's products or deployments, the Mojo pointer rules, tests in each library's `test_srcs`, the
coverage floor, configuration as flags. A ported test keeps its behaviour and its name where the name
says the behaviour; it drops any note about injected defects and any environment variable that drove
it.

## Slices

One pull request each, in dependency order. A slice names its repository, the earlier files it ports,
and the tests it brings (earlier tests by name; new ones by what they hold).

| # | Slice | Repo | Ports | Tests | After |
|---|---|---|---|---|---|
| 1 | `db`: claim the next due row ordered by a time column, with a lease and a compare-and-set release | komira | none (earlier design) | the earliest due row is claimed first; a row under a live lease is not claimable and one past it is; two claimants of one row, one wins; a stale release changes nothing; SQLite and Postgres | |
| 2 | `push_provider`: `PushDeliveryProvider`, `DeviceCredential`, `DeliveryOutcome`, the registry and its fan-out with balanced counts | komira | `komira_push/delivery_provider.mojo`; the fan-out of `komira_push/push_notify_handler.mojo` | `test_registry_routes_fcm_credential_to_fcm_provider`, `test_registry_reports_unserved_transport_as_dead_not_crash`, `test_notify_response_ledger_balances`, `test_notify_response_zero_sent_is_a_distinguishable_world`, `test_content_blind_only_id_and_kind_reach_the_wire` (ported from `test_content_blind_only_notif_id_and_kind_reach_the_wire`; the seam takes no content, and the key set is exactly `{id, kind}`) | |
| 3 | `gcp_fcm`: the APNs and Web Push stanzas of the wake, and `source` optional | komira | `build_fcm_message_json` of `komira_push/fcm_client.mojo` | `test_build_fcm_message_json_background_wake_shape`; a wake without `source` sends no `source` key | |
| 4 | `push_fcm`: the FCM provider over `gcp_fcm` | komira | `FcmProvider` of `komira_push/fcm_client.mojo` | `test_fcm_provider_serves_only_fcm`, `test_fcm_send_ok_is_accepted`, `test_fcm_unregistered_404_is_dead`, `test_fcm_401_is_transient_not_dead`, `test_fcm_500_is_transient_not_dead`; a token failure raises | 2, 3 |
| 5 | `notify_client`: publish and resolve as an app, never raising into the caller, naming a failure; the time-bucket helper | komira | `service_event_bucket` and the key builders of `komira_notify/domain/notification.mojo` | `test_the_bucket_is_a_floor_over_300_seconds`, `test_crossing_a_bucket_boundary_writes_a_second_notification`; a failing service never raises into the caller and is named once | |
| 6 | The repository, if not there yet: `AGENTS.md` with the shared core, a Buck2 workspace consuming komira, no published library | komira-work | none | the shared-core check | |
| 7 | `notify_store`: the notification, inbox rows, history, the insert-if-absent, read by compare-and-set, the state transitions, the migrations | komira-work | the pattern of `komira_notify/domain/notification.mojo`, `komira_notify/oltp/notification_store.mojo`; the migration rule of `komira_board/oltp/migration.mojo` | `test_notification_store_surface`, `test_the_dedupe_collapse_is_the_databases`, `test_fresh_user_notifications_read_is_empty_not_500`, `test_pgstore_chain_idempotent_rerun_applies_nothing`; one test per row of the transition table; replay equals the row | 6 |
| 8 | `notify_devices`: the device row and store | komira-work | `komira_notify/domain/push_device.mojo`, `komira_notify/oltp/push_device_store.mojo` | `test_upsert_insert_then_reupsert_is_idempotent`, `test_second_token_is_a_second_device`, `test_delete_by_id_removes_the_device`, `test_delete_by_token_reaps_dead_token`, `test_delete_by_token_is_owner_scoped`, `test_list_for_user_scopes_to_owner`; the cap, replace, erase | 6 |
| 9 | `notify_recipients`: subscriptions and the resolver | komira-work | none | the owner always gets the inbox; named recipients replace owner and subscribers; a subscriber below the minimum gets nothing; deleting a subscription stops delivery; a person who left, or a subscriber without a role, is dropped | 6 |
| 10 | `notify_api` and `notify_service`: publish, inbox, get, read, acknowledge, resolve, history; the producer checks; the generic flag parsing, boot secrets and health. Its publish transaction writes the notification, inbox rows and history; slice 14 adds the mail rows | komira-work | the rules of `komira_api/handlers/notification_handlers.mojo`; the flag and secret rules of `komira_push/push_params.mojo` and `komira_push/push_secret_resolve.mojo`, with this slice's own flags (port, issuer URL, registry client id, database) | `test_health_ok`, `test_the_edge_route_set_is_closed`; a missing, empty, repeated or unknown flag refuses to start before the port is bound; a secret flag carries a handle, never a value; an empty or zero-length secret stops the boot (a fake secret store); each producer check's refusal; `since` read leniently; the list is the caller's own; a repeat that names a new reviewer adds one row; a producer's resolve drains the unread rows | 7, 9 |
| 11 | Device and subscription calls | komira-work | the rules of `komira_api/handlers/push_device_handlers.mojo` | `test_register_returns_200_and_device_id`, `test_register_rejects_bad_body`, `test_register_rejects_bad_transport`, `test_list_hides_fcm_token`, `test_unregister_owner_204_other_user_403`, `test_unauthenticated_401` (bodies and paths as here) | 8, 10 |
| 12 | Internal hooks: the registry's `health` and retire, the issuer's removal notice | komira-work | none | a non-registry token is 403; retire resolves every live one with the note and `by` the registry; one `health` notification per outage, resolved by its key; an unverified notice changes nothing; a verified one erases the person's devices and subscriptions | 9, 10, 11 |
| 13 | `notify_push`: the push channel, its provider flags (`--push-provider`, the provider's project and credential, `--push-timeout`) | komira-work | `run_push_trigger`, `try_push_trigger` of `komira_job_manager/job_manager_service.mojo`; the push flags of `komira_push/push_params.mojo` | `test_republish_no_duplicate_no_repoke`, `test_failed_push_is_named_not_swallowed`, `test_successful_push_reports_nothing`, `test_no_devices_makes_no_call`, `test_no_devices_is_not_a_fault`, `test_nil_owner_makes_no_store_query_and_no_edge_call`, `test_happy_path_reaps_dead_token`, `test_both_push_parameters_are_required_with_no_default` (for the push flags); a hung provider (an injected clock) counts transient and the publish reply is unchanged; the wake data is exactly `{id, kind}` | 2, 4, 10, 11 |
| 14 | `notify_mail`: the mail outbox, its writes in the publish and resolve transactions, its tick and the two senders | komira-work | none (earlier design); the bounded tick of `run_notify` in `komira_job_manager/job_manager_service.mojo` | the tick's ceiling and memo (C4), from a store that already holds sent rows; two senders send a row once; a lapsed lease resends with the same `Message-ID`; the SES v2 request is raw content; a resolve mails each person mailed the open; the removal notice suppresses the person's pending rows; a suppressed row is never sent | 1, 7, 9, 10, 12 |
| 15 | hostkeeper publishes its alerts ([mapping](#hostkeeper-host-alerts-and-the-host-health-kinds)) | `komira-ai/hostkeeper` | none | a fault publishes once; a restart's republish changes nothing; a clear resolves; a publish failure never blocks the banner | 5, 10 |
| 16 | jobscheduler `js-alert` publishes ([mapping](#jobscheduler-js-alert)) | `komira-ai/jobscheduler` | none | first appearance publishes with the episode; a clear resolves; no resend while a condition holds | 5, 10 |
| 17 | kbf `kbf-alert` publishes ([mapping](#kbf-kbf-alert)) | `komira-ai/kbf` | none | raised publishes and resolved resolves; a refused event is dropped and the outbox moves on | 5, 10 |
| 18 | mopm's alarms publish ([mapping](#mopm)) | `komira-ai/mopm` | none | an alarm's `ALARM` publishes and its `OK` resolves | 5, 10 |
| 19 | komira's main red publishes ([mapping](#komira-main-red)) | komira | none | a red run publishes once per issue; a green run resolves; a race duplicate publishes nothing | 5, 10 |
| 20 | The completion-callback bridge ([mapping](#jobscheduler-job-completion-callbacks)) | its own repository, by its design | none | each job end state maps to its kind; a repeated callback changes nothing | 5, 10 |
| 21 | Web Push sending with VAPID, as a provider | komira (`webpush`) | none | the outcome map (accepted, dead on 404 and 410, transient otherwise); a key failure raises | 2 |
| 22 | `apns`, as a provider; it settles background against alert pushes for iOS | komira | none | the outcome map, its dead signals (410, `BadDeviceToken`); a signing-key failure raises | 2 |
| 23 | `wns`, as a provider, with the client-secret authentication `oauth` lacks | komira | none | the outcome map, its dead signal (410); a credential failure raises | 2 |

## Decisions

The choices this doc makes where the earlier tree has no rule, each with its reason:

- **States and acknowledgement are shared; reading is per person.** The earlier tree's read mark (N8) is
  each person's; a fault a team owns needs one shared answer to "has someone taken this", which the
  states give (S2, S3).
- **The service enforces the earlier tree's key convention (N5)** instead of leaving it to each
  producer: a collision between two kinds was silent there, and a refusal makes it a producer's error
  at once.
- **A producer resolves by key, and a person by id (S4).** It is the earlier tree's drain by key
  (`mark_read_by_dedupe`) made shared, so a producer that knows the condition ended can say so.
- **Named recipients replace the owner and subscribers (N9)**, because the producers that name them
  (a review, a chat) know exactly who should hear and who must not.
- **Subscriptions name the inbox or mail, not push.** Push follows every inbox row (P2), as every new row
  woke its owner's devices in the earlier tree.
- **The owner's mail defaults to `error` and above**, so an app's owner hears of faults by mail without
  subscribing, and not of every event.
- **Push runs inside the service (P11).** The earlier edge's reason, a control plane that could not hold
  device rows, does not arise: the service that holds them fans out.
- **Ids are `<environment_id>.<letter>.<UUID version 7>`.** The earlier tree's ids were version 7 UUIDs
  (time-ordered); komira's `uuid` makes them; the environment prefix makes them unique across
  environments and routable by prefix.
- **JSON in camelCase and times as microsecond strings**, as the earlier tree's API was, so a client
  written to its conventions reads these replies the same way; the paths and some field names are new
  (see Not carried).
- **A device cap of 20 (D7) and both Web Push keys required (D6)** close the two gaps the earlier tree's
  device registry had.
- **Mail is built to the earlier delivery design (M1 to M3)** with its states and its claim; the lease
  and the backoff numbers are new (M3a), and `delivered` is dropped because mail has no receipt.
- **The `health` key carries the outage's episode**, so an app that goes down again after it came back
  is a new notification (N3).
- **komira gains `push_provider`, `push_fcm` and `notify_client`**, because every producer and any later
  service share them; the stores stay in komira-work, which uses them alone.
- **`gcp_fcm` makes `source` optional** so the push carries the id and kind only (P1). That changes a
  public komira function: the slice says so and keeps every current call valid.
- **The severities assigned to producers whose sources carry none** (js-alert, the completion callbacks,
  mopm's alarms, main red) are in the mapping; hostkeeper's and kbf's map one to one.

## Open questions

- Reminders, digests and quiet hours: the earlier design deferred them; so does this doc.
- A live stream of the inbox (server-sent events, resuming from `since`): the earlier design wanted one,
  and komira's `http_server` has no streaming response yet. Until then a client polls with `since` and
  the relay's signal tells it when to poll.
- Reliable iOS delivery: the earlier design found that a background push is capped at a few an hour and
  that an alert push (priority 10, a generic body) is needed; it was never sent to verify. The APNs
  slice (slice 22) decides it.
- Whether erasing a person replaces `by` in history with a pseudonymous id.
