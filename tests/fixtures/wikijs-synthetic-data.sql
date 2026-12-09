-- Synthetic Wiki.js rows for tests/migrate_sql_test.sh: the "legacy" side of the test
-- (fictional TechHealth Inc.; no real names, no patient data). It covers what the migration
-- has to carry over intact:
--   LOBs larger than DMS's 32 KB default (text, json, bytea), and NOT NULL LOB columns
--   foreign keys between tables, and the self-referencing pageTree and assetFolders
--   serial ids with gaps (sequences must end above the highest id, not the row count)
--   brute and sessions, the runtime tables the migration leaves out
-- Loaded with every constraint on, so the data itself is valid.

INSERT INTO locales (code, strings, name, "nativeName", availability, "createdAt", "updatedAt")
SELECT 'en', json_object_agg('synthetic.key.' || i, repeat('synthetic text ', 5)), 'English', 'English', 100,
       '2026-12-01T00:00:00.000Z', '2026-12-01T00:00:00.000Z'
FROM generate_series(1, 800) AS i; -- about 70 KB of json

INSERT INTO editors (key, "isEnabled", config) VALUES
  ('markdown', true, '{}'),
  ('code', false, '{"theme": "light"}');

INSERT INTO authentication (key, "isEnabled", config, "domainWhitelist", "autoEnrollGroups", "strategyKey", "displayName") VALUES
  ('local', true, '{}', '{"v": []}', '{"v": []}', 'local', 'Local');

INSERT INTO groups (id, name, permissions, "pageRules", "isSystem", "createdAt", "updatedAt") VALUES
  (1, 'Administrators', '["manage:system"]', '[]', true, '2026-12-01T00:00:00.000Z', '2026-12-01T00:00:00.000Z'),
  (2, 'Guests', '["read:pages"]', '[{"id": "guest", "deny": false}]', true, '2026-12-01T00:00:00.000Z', '2026-12-01T00:00:00.000Z'),
  (7, 'Charge Nurses', '["read:pages", "write:pages"]', '[]', false, '2026-12-02T00:00:00.000Z', '2026-12-02T00:00:00.000Z');

INSERT INTO users (id, email, name, password, "isSystem", "isActive", "isVerified", "createdAt", "updatedAt") VALUES
  (1, 'admin@techhealth.example', 'Wiki Administrator', 'not-a-real-hash', false, true, true, '2026-12-01T00:00:00.000Z', '2026-12-01T00:00:00.000Z'),
  (2, 'guest@example.com', 'Guest', '', true, true, true, '2026-12-01T00:00:00.000Z', '2026-12-01T00:00:00.000Z'),
  (5, 'oncall-sre@techhealth.example', 'On-call SRE', 'not-a-real-hash', false, true, true, '2026-12-03T00:00:00.000Z', '2026-12-03T00:00:00.000Z');

INSERT INTO "userGroups" (id, "userId", "groupId") VALUES (1, 1, 1), (2, 2, 2), (4, 5, 7);

INSERT INTO pages (id, path, hash, title, description, "isPublished", content, render, toc, "contentType",
                   "createdAt", "updatedAt", "editorKey", "localeCode", "authorId", "creatorId", extra)
SELECT id, path, md5(path), title, 'SYNTHETIC - TechHealth Inc. (fictional)', true,
       repeat(E'SYNTHETIC - TechHealth Inc. (fictional). Step: confirm the checklist with the Charge Nurse.\n', reps),
       repeat('<p>SYNTHETIC - TechHealth Inc. (fictional). Step: confirm the checklist with the Charge Nurse.</p>', reps),
       '[{"title": "Steps", "anchor": "#steps", "children": []}]', 'markdown',
       '2026-12-02T00:00:00.000Z', '2026-12-02T00:00:00.000Z', 'markdown', 'en', 1, 1,
       '{"js": "", "css": ""}'
FROM (VALUES (1, 'sop/hand-hygiene', 'Hand hygiene SOP', 10),
             (2, 'runbooks/ehr-failover', 'EHR failover runbook', 600), -- about 55 KB of text
             (9, 'oncall/escalation', 'On-call escalation', 3)) AS p(id, path, title, reps);

INSERT INTO "pageTree" (id, path, depth, title, "isFolder", parent, "pageId", "localeCode", ancestors) VALUES
  (1, 'sop', 1, 'sop', true, NULL, NULL, 'en', '[]'),
  (2, 'sop/hand-hygiene', 2, 'Hand hygiene SOP', false, 1, 1, 'en', '[1]'),
  (3, 'runbooks', 1, 'runbooks', true, NULL, NULL, 'en', '[]'),
  (4, 'runbooks/ehr-failover', 2, 'EHR failover runbook', false, 3, 2, 'en', '[3]'),
  (5, 'oncall/escalation', 1, 'On-call escalation', false, NULL, 9, 'en', '[]');

INSERT INTO tags (id, tag, title, "createdAt", "updatedAt") VALUES
  (1, 'sop', 'SOP', '2026-12-02T00:00:00.000Z', '2026-12-02T00:00:00.000Z'),
  (3, 'runbook', 'Runbook', '2026-12-02T00:00:00.000Z', '2026-12-02T00:00:00.000Z');

INSERT INTO "pageTags" (id, "pageId", "tagId") VALUES (1, 1, 1), (2, 2, 3), (6, 9, 3);

INSERT INTO settings (key, value, "updatedAt") VALUES
  ('title', '{"v": "TechHealth Wiki (synthetic)"}', '2026-12-01T00:00:00.000Z'),
  ('offline', '{"v": false}', '2026-12-01T00:00:00.000Z'),
  ('lang', '{"code": "en", "autoUpdate": false}', '2026-12-01T00:00:00.000Z');

INSERT INTO "assetFolders" (id, name, slug, "parentId") VALUES (1, 'diagrams', 'diagrams', NULL), (2, 'network', 'network', 1);

INSERT INTO assets (id, filename, hash, ext, kind, mime, "fileSize", metadata, "createdAt", "updatedAt", "folderId", "authorId") VALUES
  (3, 'topology.png', md5('topology.png'), '.png', 'image', 'image/png', 40000, NULL,
   '2026-12-02T00:00:00.000Z', '2026-12-02T00:00:00.000Z', 2, 1);

INSERT INTO "assetData" (id, data) SELECT 3, decode(repeat('89504e470d0a1a0a', 5000), 'hex'); -- 40 KB of bytes

INSERT INTO migrations (id, name, batch, migration_time) VALUES
  (1, '2.0.0.js', 1, '2026-12-01 00:00:00.123456+00'),
  (2, '2.5.1.js', 1, '2026-12-01 00:00:01+00');

INSERT INTO migrations_lock (index, is_locked) VALUES (1, 0);

-- Runtime tables, left out of the migration (brute has no primary key at all).
INSERT INTO brute (key, "firstRequest", "lastRequest", lifetime, count) VALUES ('synthetic-ip', 1, 2, 3, 1);
INSERT INTO sessions (sid, sess, expired) VALUES ('synthetic-sid', '{"cookie": {}}', '2026-12-31 00:00:00+00');
