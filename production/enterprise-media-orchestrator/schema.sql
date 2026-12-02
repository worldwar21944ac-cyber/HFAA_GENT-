
CREATE TABLE IF NOT EXISTS enterprise_partner_registry (
 partner_id TEXT PRIMARY KEY, partner_name TEXT NOT NULL UNIQUE,
 vertical TEXT NOT NULL CHECK(vertical IN ('PUBLISHING','RADIO_SYNDICATION','LIVE_TOURING','FESTIVAL_BRAND','SYNC_FILM_TV_GAMING')),
 partner_role TEXT NOT NULL, owner_entity TEXT NOT NULL, commercial_trigger TEXT NOT NULL,
 integration_class TEXT NOT NULL DEFAULT 'UNVERIFIED' CHECK(integration_class IN ('PUBLIC_API_VERIFIED','PRIVATE_API_CREDENTIALS','SFTP_EDI','PORTAL_MANUAL','UNVERIFIED')),
 integration_status TEXT NOT NULL DEFAULT 'RESEARCH_REQUIRED' CHECK(integration_status IN ('RESEARCH_REQUIRED','ACCESS_REQUESTED','CREDENTIALS_PENDING','CONFIGURED','TESTED','ACTIVE','DECLINED','NOT_APPLICABLE')),
 submission_url TEXT, api_docs_url TEXT, notes TEXT,
 created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP, updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE IF NOT EXISTS enterprise_partner_capabilities (
 capability_id TEXT PRIMARY KEY, partner_id TEXT NOT NULL REFERENCES enterprise_partner_registry(partner_id),
 capability_code TEXT NOT NULL, direction TEXT NOT NULL CHECK(direction IN ('INBOUND','OUTBOUND','BIDIRECTIONAL')),
 protocol TEXT NOT NULL, endpoint_or_feed TEXT, verification_status TEXT NOT NULL DEFAULT 'UNVERIFIED',
 auth_method TEXT, notes TEXT, UNIQUE(partner_id,capability_code)
);
CREATE TABLE IF NOT EXISTS enterprise_commercial_opportunities (
 opportunity_id TEXT PRIMARY KEY, vertical TEXT NOT NULL, owner_entity TEXT NOT NULL,
 partner_id TEXT REFERENCES enterprise_partner_registry(partner_id), opportunity_type TEXT NOT NULL,
 title TEXT NOT NULL, asset_refs_json TEXT NOT NULL DEFAULT '[]', territory TEXT, rights_scope TEXT,
 status TEXT NOT NULL DEFAULT 'DISCOVERED' CHECK(status IN ('DISCOVERED','ELIGIBILITY_CHECKED','SUBMISSION_READY','SUBMITTED','ACCEPTED','AGREEMENT_EXECUTED','USAGE_VERIFIED','REVENUE_REPORTED','PAYMENT_RECEIVED','RECONCILED','REJECTED','ON_HOLD')),
 expected_amount_minor INTEGER, currency TEXT, actual_amount_minor INTEGER,
 source_evidence_ref TEXT, created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP, updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE IF NOT EXISTS enterprise_partner_submissions (
 submission_id TEXT PRIMARY KEY, opportunity_id TEXT NOT NULL REFERENCES enterprise_commercial_opportunities(opportunity_id),
 partner_id TEXT NOT NULL REFERENCES enterprise_partner_registry(partner_id), submission_type TEXT NOT NULL,
 submitted_at TEXT, external_reference TEXT, package_manifest_json TEXT NOT NULL DEFAULT '{}',
 status TEXT NOT NULL DEFAULT 'DRAFT' CHECK(status IN ('DRAFT','READY','SUBMITTED','ACKNOWLEDGED','ACCEPTED','REJECTED','WITHDRAWN')),
 response_evidence_ref TEXT, created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE IF NOT EXISTS enterprise_workflow_events (
 event_id TEXT PRIMARY KEY, idempotency_key TEXT NOT NULL UNIQUE, event_type TEXT NOT NULL,
 source_system TEXT NOT NULL, partner_id TEXT, correlation_id TEXT NOT NULL,
 payload_json TEXT NOT NULL DEFAULT '{}',
 status TEXT NOT NULL DEFAULT 'QUEUED' CHECK(status IN ('QUEUED','PROCESSING','WAITING_CREDENTIALS','SUCCEEDED','RETRY','DEAD','IGNORED')),
 attempts INTEGER NOT NULL DEFAULT 0, last_error TEXT,
 received_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP, processed_at TEXT
);
CREATE TABLE IF NOT EXISTS enterprise_api_outbox (
 outbox_id TEXT PRIMARY KEY, idempotency_key TEXT NOT NULL UNIQUE,
 event_id TEXT NOT NULL REFERENCES enterprise_workflow_events(event_id),
 payload_json TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'PENDING'
 CHECK(status IN ('PENDING','QUEUED','SENT','ACKNOWLEDGED','FAILED','BLOCKED','RETRY')),
 attempts INTEGER NOT NULL DEFAULT 0, next_attempt_at TEXT,
 last_error TEXT, created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP, updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE IF NOT EXISTS enterprise_api_attempts (
 attempt_id TEXT PRIMARY KEY, event_id TEXT NOT NULL REFERENCES enterprise_workflow_events(event_id),
 partner_id TEXT, capability_code TEXT, direction TEXT NOT NULL CHECK(direction IN ('OUTBOUND','INBOUND')),
 endpoint TEXT, request_sha256 TEXT, response_status INTEGER, response_sha256 TEXT,
 outcome TEXT NOT NULL CHECK(outcome IN ('STARTED','SUCCEEDED','FAILED','BLOCKED','RETRY')),
 error_class TEXT, started_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP, finished_at TEXT
);
CREATE TABLE IF NOT EXISTS hfa_agreement_opportunities (
 agreement_id TEXT PRIMARY KEY, publisher_name TEXT NOT NULL, agreement_title TEXT NOT NULL,
 portal_section TEXT NOT NULL CHECK(portal_section IN ('NEW','OPEN','CLOSED')),
 portal_display_date TEXT, participation_status TEXT NOT NULL,
 action_required INTEGER NOT NULL DEFAULT 0 CHECK(action_required IN (0,1)),
 source_portal TEXT NOT NULL DEFAULT 'HFA Agreements Portal',
 source_note TEXT, captured_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(publisher_name,agreement_title,portal_section)
);
CREATE INDEX IF NOT EXISTS idx_enterprise_events_status ON enterprise_workflow_events(status,received_at);
CREATE INDEX IF NOT EXISTS idx_enterprise_outbox_status ON enterprise_api_outbox(status,next_attempt_at);
CREATE INDEX IF NOT EXISTS idx_enterprise_opportunities_status ON enterprise_commercial_opportunities(status,vertical);
CREATE INDEX IF NOT EXISTS idx_hfa_opportunities_action ON hfa_agreement_opportunities(action_required,portal_section);
INSERT OR IGNORE INTO enterprise_partner_registry
(partner_id,partner_name,vertical,partner_role,owner_entity,commercial_trigger,integration_class,integration_status,submission_url,notes)
VALUES
('HFA','Harry Fox Agency','PUBLISHING','Publisher licensing and opt-in portal','Knockout Universal Music Publishing LLC','Publisher opt-in agreements, licensing statements and royalty reporting','PORTAL_MANUAL','CONFIGURED','https://www.harryfox.com/','Publisher portal access is evidenced by the supplied Agreements Portal listing; this is a manual portal integration, not a verified public API.');
INSERT OR IGNORE INTO enterprise_partner_capabilities
(capability_id,partner_id,capability_code,direction,protocol,verification_status,auth_method,notes)
VALUES
('hfa-portal-review','HFA','AGREEMENT_OPT_IN_REVIEW','BIDIRECTIONAL','PORTAL_MANUAL','PORTAL_ACCESS_CONFIRMED','HUMAN_LOGIN_REQUIRED','Human review and acceptance must occur in the HFA Agreements Portal; no HFA API credential or endpoint was supplied.');
INSERT OR IGNORE INTO hfa_agreement_opportunities
(agreement_id,publisher_name,agreement_title,portal_section,portal_display_date,participation_status,action_required,source_note)
VALUES
('hfa-adobe-2026','KNOCKOUT UNIVERSAL MUSIC PUBLISHING','Adobe 2026 Solicitation','NEW','12-11-2026','REVIEW_REQUIRED',1,'Date copied exactly from the New Agreements row; date meaning and terms require portal review.'),
('hfa-udio-2026','KNOCKOUT UNIVERSAL MUSIC PUBLISHING','Udio 2026 Solicitation','OPEN','10-18-2028','REVIEW_REQUIRED',1,'Date copied exactly from the Open Agreements row; terms require review.'),
('hfa-tiktok-2026','KNOCKOUT UNIVERSAL MUSIC PUBLISHING','TikTok Direct License Agreement (eff. 2026)','CLOSED','12-31-2025','PARTICIPATING',0,'Portal row reports Participating.'),
('hfa-spotify-av-2026','KNOCKOUT UNIVERSAL MUSIC PUBLISHING','SPOTIFY USA, INC - AUDIOVISUAL AND GENERAL ENTERTAINMENT LICENSE AGREEMENT','CLOSED','01-16-2026','PARTICIPATING',0,'Portal row reports Participating.'),
('hfa-music-inc-2026','KNOCKOUT UNIVERSAL MUSIC PUBLISHING','Music Inc. 2026 Solicitation','CLOSED','10-26-2026','PARTICIPATING',0,'Portal row reports Participating.'),
('hfa-hook-tunes-2026','KNOCKOUT UNIVERSAL MUSIC PUBLISHING','Hook Tunes Inc. 2026 Solicitation','CLOSED','09-18-2026','PARTICIPATING',0,'Portal row reports Participating.'),
('hfa-meta-2026','KNOCKOUT UNIVERSAL MUSIC PUBLISHING','Meta 2026 Musical Works License Agreement','CLOSED','11-20-2026','STATUS_UNSPECIFIED',1,'Portal row has None/None fields; do not infer participation.');
