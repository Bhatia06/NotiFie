CREATE TABLE IF NOT EXISTS installations (
    id text PRIMARY KEY,
    credential_hash bytea NOT NULL UNIQUE,
    fcm_token text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE installations ADD COLUMN IF NOT EXISTS display_name text NOT NULL DEFAULT '';
ALTER TABLE installations ADD COLUMN IF NOT EXISTS phone_number text NOT NULL DEFAULT '';
ALTER TABLE installations ADD COLUMN IF NOT EXISTS email text NOT NULL DEFAULT '';

CREATE TABLE IF NOT EXISTS send_keys (
    key_hash bytea PRIMARY KEY,
    installation_id text NOT NULL REFERENCES installations(id),
    label text NOT NULL,
    revoked_at timestamptz
);

CREATE TABLE IF NOT EXISTS topics (
    id text PRIMARY KEY,
    name text NOT NULL,
    owner_id text NOT NULL REFERENCES installations(id),
    join_hash bytea NOT NULL,
    send_hash bytea NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE topics ADD COLUMN IF NOT EXISTS sound_id text NOT NULL DEFAULT '';

CREATE TABLE IF NOT EXISTS topic_members (
    topic_id text NOT NULL REFERENCES topics(id),
    installation_id text NOT NULL REFERENCES installations(id),
    joined_at timestamptz NOT NULL DEFAULT now(),
    removed_at timestamptz,
    blocked_join_hash bytea,
    PRIMARY KEY(topic_id, installation_id)
);
ALTER TABLE topic_members ADD COLUMN IF NOT EXISTS blocked_join_hash bytea;

CREATE TABLE IF NOT EXISTS topic_invites (
    token_hash bytea PRIMARY KEY,
    topic_id text NOT NULL REFERENCES topics(id),
    expires_at timestamptz NOT NULL,
    used_at timestamptz
);

CREATE TABLE IF NOT EXISTS topic_events (
    id text PRIMARY KEY,
    topic_id text NOT NULL REFERENCES topics(id),
    idempotency_key text,
    payload_hash bytea NOT NULL,
    expires_at timestamptz NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE(topic_id, idempotency_key)
);

CREATE TABLE IF NOT EXISTS alerts (
    id text PRIMARY KEY,
    installation_id text NOT NULL REFERENCES installations(id),
    sender_hash bytea REFERENCES send_keys(key_hash),
    topic_event_id text REFERENCES topic_events(id),
    idempotency_key text,
    payload_hash bytea NOT NULL,
    title text NOT NULL,
    body text NOT NULL,
    expires_at timestamptz NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    delivered_at timestamptz,
    failed_at timestamptz,
    acknowledged_at timestamptz,
    attempts integer NOT NULL DEFAULT 0,
    next_attempt timestamptz NOT NULL DEFAULT now(),
    lease_until timestamptz,
    UNIQUE(sender_hash, idempotency_key)
);
ALTER TABLE alerts ADD COLUMN IF NOT EXISTS sound_id text NOT NULL DEFAULT '';
ALTER TABLE alerts ALTER COLUMN sender_hash DROP NOT NULL;
ALTER TABLE alerts ADD COLUMN IF NOT EXISTS topic_event_id text REFERENCES topic_events(id);
CREATE UNIQUE INDEX IF NOT EXISTS alerts_topic_recipient ON alerts(topic_event_id, installation_id) WHERE topic_event_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS alerts_dispatch_queue ON alerts(next_attempt, created_at) WHERE delivered_at IS NULL AND failed_at IS NULL AND acknowledged_at IS NULL;
