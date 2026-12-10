# Android alert relay MVP

**Status — implementation in progress.** A single-phone FCM test succeeded. Private topics and deployment readiness are in progress.

## 1. Product contract

A developer's script, service, or terminal sends one HTTPS POST when its own condition is met. The relay routes the supplied title and message to the specified Android installation. On supported devices and settings, the phone displays the message and loops the recipient's chosen sound until they press **Stop**. The service runs continuously even when the phone is offline.

| Actor | Responsibility |
| --- | --- |
| Developer | Decide when to alert. Enter the destination ID and send the message with an authorized key. |
| Relay | Register installations, authorize senders, persist accepted alerts, dispatch promptly, handle retries and expiry, and record acknowledgements. |
| Recipient | Copy or read the ID, authorize a sender, choose a sound, grant notification permission, read alerts, and stop playback. |
| Flutter and native Android | Flutter provides setup and display. Kotlin receives push messages, posts notifications, and controls playback even when the Flutter UI is absent, subject to Android restrictions. |

The MVP covers Android devices with Google Play services. QR pairing, server-side condition evaluation, iOS, team accounts, fallback calls, and a sender application are outside this release.

### Private topics

An installation creates and owns a named topic. The server issues a random topic ID, an independently rotatable join key, and an independently rotatable send key. The owner shares the join key with recipients through a trusted channel. A recipient submits the topic ID and join key from the app to follow. The owner adds or removes members and rotates either key using the owner's authenticated installation credential. Join-key rotation blocks future joins using the previous key while current followers remain. Send-key rotation immediately invalidates the previous send key without changing membership. Removing a member also rotates the join key and returns the replacement once to the owner. Existing followers remain. The owner must keep the new key from removed recipients. A topic send key authorizes publishing only.

A developer POSTs title, body and TTL to `/v1/topics/{topic_id}/alerts` with the topic send key. In one transaction the relay creates a logical topic event and one durable per-installation delivery for each active member at acceptance time. The owner is included as a follower on creation. Repeated idempotency keys return the original event and do not create extra deliveries. Concurrent membership or key rotation uses transactional locking so a send has a well-defined membership snapshot. Each phone acknowledges its own delivery. Member removal prevents future fanout and cancels jobs that have not been claimed. A message already being dispatched or accepted by FCM can still arrive. Rotation does not discard previously accepted events.

Topic keys are high-entropy random secrets. Store only digests, display newly issued keys once, redact them from logs, and protect all requests with TLS. Topic privacy means access control and encrypted transport. The relay processes message content, and end-to-end encryption is outside this iteration.

Topic tests cover distinct join and send permissions, wrong and rotated keys, owner authorization, following twice, removal, independent acknowledgements, one fanout per member, concurrent idempotent sends and membership changes.

## 2. Registration and manual addressing

1. On first launch, create an installation credential using secure random bytes, protect it with Android Keystore-backed storage, and register over TLS. Design registration retries to return the same installation after a lost response. Register for FCM and associate the current push token with the installation. Show a pending setup state if either step is incomplete.
2. The relay assigns eight cryptographically random characters from an uppercase alphabet excluding visually ambiguous letters and digits. Display them in two groups, for example **7K3M-9R4T**. Normalize case and the optional hyphen on input. Enforce uniqueness in the database and retry collisions. An ID identifies one installation, including after a token refresh.
3. Show **Copy ID**, notification permission status, a sound selector with preview, and sender access in a compact setup view. Preinstall a small set of sounds so playback needs no network fetch. Use Android's effective alarm volume and respect the user's audio settings.
4. Proposed account-free authorization: the recipient taps **Create send key**, gives it a label such as “Backup server,” and copies the credential once to the developer through a trusted channel. The developer types the readable ID and stores the key locally. Each sender can be revoked independently. This setup action grants permission to ring the device. Only the developer's external system sends alert requests.
5. On FCM token rotation, upsert the new token using the installation credential. Exclude installation secrets from Android backups. Reinstall or clearing app data creates a new installation and ID. Retire stale registrations and reject sends to revoked installations.

**Developer ownership for this iteration.** A sender is represented by a labeled credential scoped to one installation. A developer targeting three phones keeps three ID/key pairs. This supports individual revocation without a workspace, login, or pairing dashboard. A short, memorable ID alone would allow anyone who guessed it to ring the phone.

## 3. Runtime architecture

~~~text
curl / developer backend
        │ HTTPS POST
        ▼
      NGINX ──────► Go relay API ──────► PostgreSQL
        │                                  alert + delivery job
        │                                  committed together
        │                                        │
        │                              immediate worker wake-up
        │                                        ▼
        └── foreground WebSocket ◄──────── Dispatch worker ───► FCM
                       │                                         │
                       └─────────► Android native receiver ◄──────┘
                                            │
                                 display + playback + Stop
                                            │
                                    acknowledgement API
~~~

Use one Go codebase with an API, foreground socket registry, and dispatch worker in the initial deployment. Keep sockets in process and durable state in PostgreSQL. Co-locate the relay and database in a region near the intended senders and recipients. NGINX handles TLS, request size limits, HTTP keep-alive, and WebSocket upgrade forwarding. The phone connects outbound to the relay. The sender needs only HTTPS.

### Send contract

~~~http
POST /v1/phones/7K3M-9R4T/alerts
Authorization: Bearer <device-scoped-send-key>
Idempotency-Key: backup-run-842
Content-Type: application/json

{"title":"Backup failed","body":"Production backup 842 needs attention.","ttl_seconds":120}
~~~

Return **202 Accepted** with an alert ID and expiry after the alert and delivery job commit. A repeated idempotency key with the same normalized payload returns the original result. A changed payload under the same key returns 409. Scope idempotency to the sender and destination. Make the header optional for a one-off manual POST and document its use for safe retries. Use bounded title/body lengths and a bounded TTL so the complete payload fits FCM and an offline phone cannot receive an arbitrarily old alarm. Suggested defaults for review are 100 title characters, 500 body characters, and 120 seconds TTL with a 1–3600 second range. Also check final UTF-8 payload size.

Return 400 for malformed requests, a uniform authorization failure for invalid destination/key combinations, 429 for rate limits, and a retryable 503 when durable acceptance is unavailable. Apply per-sender, per-destination, and registration rate limits. Treat caller-supplied text as plain text.

### Receiver and management interfaces

| Operation | Caller and effect |
| --- | --- |
| Register installation / update push token | Android app establishes its identity and keeps delivery routing current. |
| Create / revoke send key | Authenticated recipient manages access for this installation. Show only labels and creation dates after issuance. |
| Connect foreground WebSocket | Authenticated installation subscribes to its own alerts. Authenticate during upgrade without query-string secrets. |
| Post receipt / acknowledgement | Authenticated installation records receipt or Stop for one of its alerts. Replays are safe. |
| Read alert status | Sending credential can inspect its own alert's accepted time, attempts, expiry, receipt if observed, and acknowledgement. |

### Durable records

| Record | Key fields and constraints |
| --- | --- |
| Installation | Internal ID, unique normalized public ID, installation credential digest, current protected FCM token, token version, last registration time. |
| Sender credential | Indexed public key prefix, secret digest, installation ID, label, creation and revocation times. Verify the secret before accepting a send. |
| Alert | Alert ID, installation and sender IDs, title, body, request hash, optional idempotency key, acceptance time, expiry, first receipt and Stop times. Unique scoped idempotency key. |
| Delivery job | Alert ID, transport, attempt count, next attempt, lease deadline, provider result, terminal reason. Index claimable jobs by due time. |

Keep service credentials outside the repository. Use TLS to public endpoints, restrict database access, redact tokens, authorization headers and message bodies from logs, and document retention. Proposed retention is 24 hours for message content and seven days for minimal delivery and idempotency metadata.

## 4. Dispatch and latency

1. Authenticate and persist once. Reuse database and FCM connections. Signal the worker immediately after commit. A periodic database scan recovers work after a crash or missed signal. Use leased jobs so an interrupted worker cannot strand an alert.
2. With an authenticated foreground socket, send the complete payload immediately. For urgent sends, start the high-priority Android data push concurrently when device-side deduplication is available. With no live socket, dispatch directly to FCM. Use data messages to route both transports through the same native handler. Set provider TTL to the alert's remaining lifetime.
3. Atomically claim the alert ID in local storage before presentation. Route both transports into the same serialized alarm controller. Persist enough state to recover after a crash between claim and playback. Receipt means the handset processed an alert. Provider acceptance alone cannot confirm display, audibility, or human response.
4. Retry transient provider failures with bounded backoff, jitter and provider retry hints. Drop expired work. When FCM reports an invalid token, invalidate only the matching token version. Display pending/expired status for offline delivery. Expiry limits when a new alarm may start. Once ringing, Stop controls playback.
5. Maintain the socket only while the app is active. Use authenticated reconnect with jitter, heartbeat and idle timeouts. Avoid polling or a permanent background Flutter service. Measure dual-path traffic and FCM priority downgrades on real devices. If duplicate FCM sends offer little benefit, benchmark a short receipt-based fallback against simultaneous dispatch before selecting the release default.

**Latency measurement.** Instrument sender POST start, relay ingress, DB commit, worker dispatch, native receipt, notification post, playback start, and Stop. Use monotonic timers within each process. Cross-device comparisons require measured clock offset and uncertainty. For true end-to-end sound onset, use a controlled sender and a microphone timestamped on the same host. Report p50/p95/p99, sample count, missing/expired deliveries, and cold versus warm paths. Separate foreground Wi-Fi, foreground cellular, locked idle, and reconnect results. Benchmark a **5 ms relay processing target** from ingress to first dispatch attempt under a declared load. Set external delivery targets after collecting baseline data. Internet transit, device wake-up, and OS scheduling prevent a guaranteed 5 ms trigger-to-sound promise.

## 5. Android behavior

- Use Flutter for the installation ID, permissions, sound selection, incoming alert view and Stop control. Expose the native alarm controller to Flutter through platform channels. Persist the sound choice where Kotlin can access it before Flutter starts.
- Implement a native Firebase messaging receiver and high-importance notification channel. Post the user-visible alert promptly. Include title, body, and an explicit Stop action. Set lock-screen visibility according to user privacy settings. Avoid double audio from notification sound and looping playback.
- Prototype a native foreground playback service with the appropriate service type and permissions for the selected Android targets. On background FCM delivery, check actual message priority and eligibility before attempting service startup. If Android denies startup, keep a visible notification with the permitted channel sound. Validate the fallback's sound/channel behavior independently. A full-screen takeover is optional and subject to platform and distribution eligibility.
- Use a single audio loop. When distinct alerts overlap, keep their IDs separately, update the visible pending count, and label any batch action **Stop all (N)**. A batch action acknowledges only the IDs visible to the user when invoked. A later alert can ring again. Make single-alert Stop available from the notification and Flutter view.
- Stop playback immediately on the device and store acknowledgement locally before attempting upload. Retry pending acknowledgements after reconnect. Retain stopped IDs across process restarts beyond the maximum delivery lifetime. A duplicate after Stop must stay silent.

| Device state | Release expectation |
| --- | --- |
| App open | WebSocket or push triggers the alert view and a single loop. |
| Locked, app backgrounded, or ordinary process death | FCM attempts delivery. Show a notification and start playback where permitted. Test each state independently. |
| Explicit Android Settings force-stop | Delivery resumes after manual reopen. Expired alerts stay silent. The relay continues accepting requests. |
| Notifications denied, DND active, volume muted, or vendor battery restrictions | Respect platform controls. Show the observable permission/channel status during setup and explain what affects audibility. |
| Offline | Retain accepted work within TTL. On reconnect suppress expired or already acknowledged alerts. |

Verify the platform rules against the selected target SDK before implementing playback. [Android foreground service restrictions](https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start) · [Foreground service types](https://developer.android.com/develop/background-work/services/fgs/service-types) · [FCM message priority](https://firebase.google.com/docs/cloud-messaging/android/message-priority) · [Firebase app-state behavior](https://firebase.google.com/docs/cloud-messaging/flutter/receive-messages)

## 6. Deployment and operation

Package NGINX, the relay and PostgreSQL for a reproducible single-host MVP deployment. Configure a DNS name, renewable TLS certificate, durable database volume, backups with a restore drill, database migrations, process restart policies and graceful connection draining. Provision a Firebase project, Android app registration and narrowly scoped server-side FCM credentials. Select supported Android versions and a physical test handset before feature development.

Provide liveness and readiness endpoints. Measure queue age, failed attempts by reason, token invalidation, registration errors, socket connections, receipt latency and Stop acknowledgement latency. Use an external uptime probe and a periodic synthetic send to a dedicated test destination. Alert operators through an independent channel if dispatch stalls. One host provides continuous operation with restart recovery, but has downtime during host failures. A higher-availability rollout needs multiple instances, shared socket routing or cross-instance fanout, and database failover.

## 7. Build sequence and review gates

| Phase | Implementation | Exit check |
| --- | --- | --- |
| 1. Prove Android behavior | Minimal Flutter shell, native push receiver, one bundled sound, notification action and native playback. Use a real device and test FCM sender. | Document behavior on locked, backgrounded, process-killed and force-stopped devices. Stop works without Flutter running wherever looping is supported. |
| 2. Build relay and manual setup | Registration, readable IDs, sender keys, migrations, POST contract, durable jobs, FCM dispatch, acknowledgement and expiry. | A manual POST with ID/key rings the registered phone through NGINX. Wrong or revoked keys cannot trigger it. |
| 3. Complete recipient experience | Sound selection, permission state, foreground display, duplicate suppression, concurrent alerts and offline Stop. | Chosen sound survives restart. Duplicate sends and late acknowledgements are harmless. |
| 4. Optimize delivery | Foreground socket, immediate worker signal, connection reuse, telemetry and comparative benchmarks. | Publish measured latency and failure rates for FCM-only and dual-path delivery. Confirm the faster path introduces no double rings. |
| 5. Exercise operations and package | HTTPS deployment, restart recovery, backups, manual request examples and Android installation instructions. | Restore the database, restart during dispatch, verify delivery/expiry, and complete a proposed 24-hour soak with failures accounted for. |

## 8. Acceptance tests before calling the MVP ready

- Install, register, type the readable ID in lowercase without its hyphen, and send from a terminal using only the issued key and endpoint. Verify destination isolation using a second installation.
- Send the same request concurrently with the same idempotency key. Confirm a single alert record, one audible loop, and a stable response. Resend a changed body under that key and verify rejection.
- Push and socket deliveries arrive in either order, including after Stop and after process restart. Confirm the same alert never reopens. Verify stopping one alarm does not silence a later distinct alert.
- Disconnect the phone, send one short-lived and one longer-lived alert, then reconnect. Confirm expired content stays silent. Disconnect during Stop and verify immediate silence plus eventual acknowledgement.
- Rotate the push token while an older delivery is failing. Confirm the new token remains usable. Revoke one sender key and verify the other sender still works.
- Restart the relay immediately after acceptance and after provider handoff. Verify accepted work is recovered, retries are bounded and duplicate delivery stays silent.
- Exercise permission denial, silent/DND settings, lock screen, idle mode, actual Settings force-stop and manual reopen on physical Android devices. Record OS version, vendor and observed outcome. Verify first audible sound with an external measurement for benchmark runs.

**Items for review.** The proposed defaults are one revocable key per sender per installation, eight-character readable IDs, bundled sounds, a two-minute default delivery lifetime, concurrent socket/push delivery for the first latency comparison, and a single-host deployment for the pilot. These decisions can be revised before implementation.
