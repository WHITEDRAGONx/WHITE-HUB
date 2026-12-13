-- WHITE HUB Remote Control 2.7.0
-- Run once in the D1 Console for the database bound to white-hub-remote.
-- This migration is additive: it preserves linked devices and existing decisions.

ALTER TABLE hub_accounts
ADD COLUMN applied_revision INTEGER NOT NULL DEFAULT 0;

CREATE TABLE IF NOT EXISTS hub_remote_settings (
    device_id TEXT PRIMARY KEY NOT NULL
        REFERENCES linked_devices(device_id),
    roblox_id TEXT NOT NULL,
    desired_states TEXT NOT NULL DEFAULT '{}'
        CHECK (json_valid(desired_states)),
    revision INTEGER NOT NULL DEFAULT 0,
    updated_at INTEGER NOT NULL,
    updated_by TEXT NOT NULL DEFAULT 'migration'
);

CREATE INDEX IF NOT EXISTS idx_hub_remote_settings_roblox_id
ON hub_remote_settings(roblox_id);

INSERT OR IGNORE INTO hub_remote_settings (
    device_id, roblox_id, desired_states, revision, updated_at, updated_by
)
SELECT device_id, roblox_id,
       CASE WHEN json_valid(states) THEN states ELSE '{}' END,
       0, COALESCE(heartbeat, CAST(strftime('%s', 'now') AS INTEGER)), 'migration'
FROM hub_accounts
WHERE roblox_id IS NOT NULL AND roblox_id <> '';
