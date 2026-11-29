-- =============================================================================
-- crm_v2.sql
-- CRM v2: a high-ticket setter -> closer sales funnel data model.
--
-- What this file contains (in load order):
--   0. Setup: schema, extension, enums, helper functions
--   1. Reference tables (stages, reason codes, channels, offers)
--   2. People (reps, teams, role assignments, contacts)
--   3. Marketing (campaigns, daily ad spend, touchpoints)
--   4. Sales process (opportunities, assignments, stage history,
--      outreach attempts, appointments)
--   5. Money (contracts, payment plans, installments, payments)
--   6. Audit (generic append-only change log)
--   7. Triggers (updated_at, stage sync, reason validation, audit)
--   8. Seed rows for configuration tables only (no synthetic business data)
--   9. Analytics views
--  10. Row level security (Supabase)
--
-- Conventions
--   * Every timestamp is timestamptz (stored in UTC, shown in any time zone).
--   * Money is numeric(12,2) in a single currency (see docs/open_questions.md).
--   * Surrogate keys are bigint identity columns. Lookup tables use readable
--     text codes as keys (for example reason_code = 'ns_forgot') so queries
--     stay easy to read.
--   * Mutable tables have created_at and updated_at. Event tables are
--     append-only and only have the event timestamp plus created_at.
--   * Every important change is captured twice on purpose:
--       - specific history tables where analytics need them
--         (opportunity_stage_history, opportunity_assignments,
--          payment_plans versions, payments as an event ledger)
--       - crm_v2.change_log, a generic before/after audit log of every
--         insert, update and delete on operational tables.
--
-- Safe to run on an empty database. Do NOT run on top of the v1 crm schema
-- expecting a migration: v2 lives in its own schema, crm_v2.
-- =============================================================================

create schema if not exists crm_v2;
create schema if not exists extensions;          -- already exists on Supabase
create extension if not exists btree_gist with schema extensions;  -- for no-overlap rules

comment on schema crm_v2 is
  'CRM v2: setter -> closer funnel with appointments, attribution, payments, reasons and full change history.';

-- -----------------------------------------------------------------------------
-- 0. Enums (small, stable value sets). Values that change often are lookup
--    tables instead (stages, reason codes, channels).
-- -----------------------------------------------------------------------------
create type crm_v2.rep_role            as enum ('setter', 'closer', 'manager');
create type crm_v2.appointment_type    as enum ('setter_call', 'closer_call');
create type crm_v2.appointment_status  as enum ('scheduled', 'showed', 'no_show', 'canceled', 'rescheduled');
create type crm_v2.reason_category     as enum (
  'disqualification',      -- lead does not fit (budget, ICP, timing...)
  'lost',                  -- qualified lead said no
  'nurture',               -- not now, follow up later
  'stage_regression',      -- an opportunity moved backwards or was reopened
  'no_show',
  'cancellation',
  'reschedule',
  'reassignment',          -- setter or closer changed on an opportunity
  'discount',
  'payment_failure',
  'refund',
  'chargeback',
  'plan_change',           -- payment plan restructured
  'contract_cancellation'  -- signed contract canceled or defaulted
);
create type crm_v2.payment_txn_type    as enum ('charge', 'refund', 'chargeback', 'chargeback_reversal');
create type crm_v2.payment_txn_status  as enum ('pending', 'succeeded', 'failed');
create type crm_v2.contract_status     as enum ('active', 'paid_off', 'canceled', 'defaulted');

-- Business time zone used to bucket timestamps into days and months.
-- One place to change it (see docs/open_questions.md).
create function crm_v2.biz_date(ts timestamptz) returns date
language sql immutable parallel safe
as $$ select (ts at time zone 'America/New_York')::date $$;

create function crm_v2.biz_month(ts timestamptz) returns date
language sql immutable parallel safe
as $$ select date_trunc('month', ts at time zone 'America/New_York')::date $$;

comment on function crm_v2.biz_month(timestamptz) is
  'First day of the business month (America/New_York) for a timestamp. All monthly views use it.';

-- =============================================================================
-- 1. REFERENCE TABLES
-- =============================================================================

-- Pipeline stage definitions. Configuration, not data: the rows are seeded below.
create table crm_v2.pipeline_stages (
  stage_code      text primary key,
  stage_order     smallint not null unique,
  display_name    text not null,
  description     text not null,
  entry_criteria  text not null,
  exit_criteria   text not null,
  is_progression  boolean not null,   -- true = a step on the happy path, used for funnel "reached" logic
  is_closed       boolean not null,
  is_won          boolean not null,
  owner_role      crm_v2.rep_role,    -- who is accountable while the opportunity sits here
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  constraint won_implies_closed check (not is_won or is_closed)
);
comment on table crm_v2.pipeline_stages is
  'One row per pipeline stage. Grain: stage. Defines order, entry/exit criteria and closed/won flags.';

-- Reason codes for every important decision.
create table crm_v2.reason_codes (
  reason_code  text primary key,
  category     crm_v2.reason_category not null,
  label        text not null,
  description  text,
  is_active    boolean not null default true,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  constraint reason_code_format check (reason_code ~ '^[a-z][a-z0-9_]*$')
);
create index on crm_v2.reason_codes (category);
comment on table crm_v2.reason_codes is
  'Controlled list of reasons. Grain: reason. Triggers check that each decision uses a reason of the right category.';

-- Marketing channels (the level attribution reports roll up to).
create table crm_v2.marketing_channels (
  channel_code  text primary key,
  display_name  text not null,
  is_paid       boolean not null,     -- paid channels count toward paid CAC
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
comment on table crm_v2.marketing_channels is
  'Channel taxonomy used by campaigns and touchpoints. Grain: channel.';

-- What we sell.
create table crm_v2.offers (
  offer_id          bigint generated always as identity primary key,
  offer_code        text not null unique,
  name              text not null,
  list_price        numeric(12,2) not null check (list_price > 0),
  program_weeks     smallint check (program_weeks > 0),
  is_active         boolean not null default true,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);
comment on table crm_v2.offers is
  'Products or programs sold. Grain: offer. list_price is the current price; the price actually sold is frozen on contracts.';

-- =============================================================================
-- 2. PEOPLE
-- =============================================================================

create table crm_v2.teams (
  team_id     bigint generated always as identity primary key,
  name        text not null unique,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
comment on table crm_v2.teams is 'Sales teams. Grain: team. The manager is whoever holds the manager role on the team (rep_role_assignments).';

create table crm_v2.reps (
  rep_id          bigint generated always as identity primary key,
  full_name       text not null,
  email           text not null unique,
  hired_at        date not null,
  terminated_at   date,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  constraint rep_dates check (terminated_at is null or terminated_at >= hired_at)
);
comment on table crm_v2.reps is 'Every sales employee (setters, closers, managers). Grain: person. Roles live in rep_role_assignments.';

-- Effective-dated roles: a setter promoted to closer keeps their history.
create table crm_v2.rep_role_assignments (
  rep_role_assignment_id  bigint generated always as identity primary key,
  rep_id                  bigint not null references crm_v2.reps,
  team_id                 bigint not null references crm_v2.teams,
  role                    crm_v2.rep_role not null,
  valid_from              date not null,
  valid_to                date,                       -- exclusive; null = current
  created_at              timestamptz not null default now(),
  updated_at              timestamptz not null default now(),
  constraint role_dates check (valid_to is null or valid_to > valid_from),
  -- the same rep cannot hold the same role twice in overlapping periods
  constraint no_overlapping_role exclude using gist (
    rep_id with =, role with =, daterange(valid_from, valid_to, '[)') with &&)
);
create index on crm_v2.rep_role_assignments (team_id, role);
comment on table crm_v2.rep_role_assignments is
  'Which role a rep holds on which team, and when. Grain: rep x role x period. valid_to is exclusive.';

-- People who could buy. Minimal PII on purpose.
create table crm_v2.contacts (
  contact_id    bigint generated always as identity primary key,
  full_name     text not null,
  email         text not null unique,
  phone         text,
  country_code  char(2),
  timezone      text,                                -- IANA name, for "calls booked in lead's evening" analysis
  created_at    timestamptz not null default now(),  -- first time we ever saw this person
  updated_at    timestamptz not null default now()
);
comment on table crm_v2.contacts is
  'A person (lead or customer). Grain: person. One contact can have several opportunities over time (for example a repeat buyer).';

-- =============================================================================
-- 3. MARKETING
-- =============================================================================

create table crm_v2.campaigns (
  campaign_id            bigint generated always as identity primary key,
  channel_code           text not null references crm_v2.marketing_channels,
  platform               text not null,          -- meta, google, youtube, tiktok, newsletter...
  platform_campaign_id   text,                   -- the id inside the ad platform
  name                   text not null,
  utm_campaign           text unique,            -- value we expect in touchpoint UTMs
  started_on             date not null,
  ended_on               date,
  created_at             timestamptz not null default now(),
  updated_at             timestamptz not null default now(),
  constraint campaign_dates check (ended_on is null or ended_on >= started_on),
  unique (platform, platform_campaign_id)
);
create index on crm_v2.campaigns (channel_code);
comment on table crm_v2.campaigns is 'Marketing campaigns, paid or organic. Grain: campaign.';

create table crm_v2.ad_spend_daily (
  campaign_id   bigint not null references crm_v2.campaigns,
  spend_date    date not null,                 -- business date (same zone as biz_date)
  spend_amount  numeric(12,2) not null check (spend_amount >= 0),
  impressions   integer check (impressions >= 0),
  clicks        integer check (clicks >= 0),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),   -- ad platforms restate spend; the audit log keeps old values
  primary key (campaign_id, spend_date)
);
comment on table crm_v2.ad_spend_daily is
  'Spend per campaign per day. Grain: campaign x day. Source for CAC and ROAS denominators.';

-- Every marketing interaction we can see before or around lead creation.
create table crm_v2.touchpoints (
  touchpoint_id     bigint generated always as identity primary key,
  contact_id        bigint not null references crm_v2.contacts,
  touched_at        timestamptz not null,
  touch_type        text not null check (touch_type in
                      ('ad_click', 'page_view', 'content_view', 'form_submit',
                       'calendar_booking', 'dm', 'email_click', 'referral', 'webinar')),
  channel_code      text not null references crm_v2.marketing_channels,
  campaign_id       bigint references crm_v2.campaigns,   -- null for organic or unknown
  utm_source        text,
  utm_medium        text,
  utm_campaign      text,
  utm_content       text,      -- usually the ad or creative id
  utm_term          text,
  landing_page_url  text,
  referrer_url      text,
  created_at        timestamptz not null default now()
);
create index on crm_v2.touchpoints (contact_id, touched_at);
create index on crm_v2.touchpoints (campaign_id);
comment on table crm_v2.touchpoints is
  'Append-only marketing touches. Grain: one interaction by one contact. The action that creates a lead (form submit or calendar booking) is itself logged as a touchpoint, so every opportunity has at least one.';

-- =============================================================================
-- 4. SALES PROCESS
-- =============================================================================

create table crm_v2.opportunities (
  opportunity_id    bigint generated always as identity primary key,
  contact_id        bigint not null references crm_v2.contacts,
  offer_id          bigint references crm_v2.offers,   -- offer pitched; may be unknown early
  created_at        timestamptz not null default now(),  -- = lead created time, start of speed-to-lead clock
  -- Current state. Maintained ONLY by the stage-history trigger (a deliberate,
  -- controlled copy so "where is this deal now" does not need a window function).
  current_stage     text not null default 'new_lead' references crm_v2.pipeline_stages,
  stage_changed_at  timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);
create index on crm_v2.opportunities (contact_id);
create index on crm_v2.opportunities (current_stage);
create index on crm_v2.opportunities (created_at);
comment on table crm_v2.opportunities is
  'One sales cycle for one contact (a lead becomes an opportunity the moment it is created). Grain: sales cycle. current_stage is synced from opportunity_stage_history.';

-- Who owns the opportunity as setter or closer, over time.
create table crm_v2.opportunity_assignments (
  assignment_id     bigint generated always as identity primary key,
  opportunity_id    bigint not null references crm_v2.opportunities,
  role              crm_v2.rep_role not null check (role in ('setter', 'closer')),
  rep_id            bigint not null references crm_v2.reps,
  assigned_at       timestamptz not null,
  unassigned_at     timestamptz,
  reason_code       text references crm_v2.reason_codes,  -- why this (re)assignment happened; required for reassignments
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  constraint assignment_dates check (unassigned_at is null or unassigned_at >= assigned_at)
);
create unique index one_open_assignment_per_role
  on crm_v2.opportunity_assignments (opportunity_id, role) where unassigned_at is null;
create index on crm_v2.opportunity_assignments (rep_id, role);
comment on table crm_v2.opportunity_assignments is
  'Setter and closer ownership history. Grain: opportunity x role x ownership period. Current owner = row with unassigned_at null.';

-- Every stage change, timestamped, with who and why.
create table crm_v2.opportunity_stage_history (
  stage_change_id    bigint generated always as identity primary key,
  opportunity_id     bigint not null references crm_v2.opportunities,
  from_stage         text references crm_v2.pipeline_stages,   -- null only for the first row
  to_stage           text not null references crm_v2.pipeline_stages,
  changed_at         timestamptz not null,
  changed_by_rep_id  bigint references crm_v2.reps,             -- null = system or automation
  change_source      text not null default 'manual'
                       check (change_source in ('manual', 'automation', 'appointment_outcome', 'payment', 'import')),
  reason_code        text references crm_v2.reason_codes,
  note               text,
  created_at         timestamptz not null default now(),
  constraint real_transition check (from_stage is distinct from to_stage)
);
create index on crm_v2.opportunity_stage_history (opportunity_id, changed_at);
create index on crm_v2.opportunity_stage_history (to_stage, changed_at);
comment on table crm_v2.opportunity_stage_history is
  'Append-only log of stage transitions. Grain: one transition. Source of truth for stage timing; triggers enforce sequence and reasons.';

-- Dials, texts, DMs, emails by setters (speed to lead lives here).
create table crm_v2.outreach_attempts (
  attempt_id        bigint generated always as identity primary key,
  opportunity_id    bigint not null references crm_v2.opportunities,
  rep_id            bigint references crm_v2.reps,           -- null for automated sequences
  channel           text not null check (channel in ('phone', 'sms', 'whatsapp', 'email', 'dm')),
  direction         text not null check (direction in ('outbound', 'inbound')),
  attempted_at      timestamptz not null,
  connected         boolean not null,                         -- two-way conversation happened
  duration_seconds  integer check (duration_seconds >= 0),
  created_at        timestamptz not null default now()
);
create index on crm_v2.outreach_attempts (opportunity_id, attempted_at);
create index on crm_v2.outreach_attempts (rep_id, attempted_at);
comment on table crm_v2.outreach_attempts is
  'Append-only contact attempts. Grain: one attempt. Feeds speed to lead and attempts-to-connect.';

-- Setter calls (triage/qualification) and closer calls (sales calls).
create table crm_v2.appointments (
  appointment_id                   bigint generated always as identity primary key,
  opportunity_id                   bigint not null references crm_v2.opportunities,
  appointment_type                 crm_v2.appointment_type not null,
  host_rep_id                      bigint not null references crm_v2.reps,   -- who runs the call
  booking_method                   text not null check (booking_method in ('self_scheduled', 'rep_booked')),
  booked_by_rep_id                 bigint references crm_v2.reps,            -- setter credited with the booking
  booked_at                        timestamptz not null,
  scheduled_start                  timestamptz not null,
  scheduled_end                    timestamptz not null,
  status                           crm_v2.appointment_status not null default 'scheduled',
  actual_start                     timestamptz,                              -- when both sides were on the call
  ended_at                         timestamptz,
  canceled_at                      timestamptz,   -- when the slot was given up (canceled or rescheduled)
  canceled_by                      text check (canceled_by in ('lead', 'rep', 'system')),
  status_reason_code               text references crm_v2.reason_codes,     -- why no_show / canceled / rescheduled
  outcome                          text check (outcome in ('qualified', 'disqualified', 'follow_up', 'nurture', 'won', 'lost')),
  rescheduled_from_appointment_id  bigint unique references crm_v2.appointments,
  created_at                       timestamptz not null default now(),
  updated_at                       timestamptz not null default now(),
  constraint slot_order          check (scheduled_end > scheduled_start),
  constraint booked_before_slot  check (booked_at <= scheduled_start),
  constraint rep_booked_has_rep  check (booking_method = 'self_scheduled' or booked_by_rep_id is not null),
  constraint showed_has_start    check ((status = 'showed') = (actual_start is not null)),
  constraint outcome_only_if_showed check (outcome is null or status = 'showed'),
  constraint end_after_start     check (ended_at is null or (actual_start is not null and ended_at >= actual_start)),
  constraint cancel_fields       check ((status in ('canceled', 'rescheduled')) = (canceled_at is not null and canceled_by is not null)),
  constraint cancel_after_booking check (canceled_at is null or canceled_at >= booked_at),
  constraint reason_when_missed  check (status not in ('no_show', 'canceled', 'rescheduled') or status_reason_code is not null)
);
create index on crm_v2.appointments (opportunity_id, appointment_type, scheduled_start);
create index on crm_v2.appointments (host_rep_id, scheduled_start);
create index on crm_v2.appointments (booked_by_rep_id) where booked_by_rep_id is not null;
create index on crm_v2.appointments (status, scheduled_start);
comment on table crm_v2.appointments is
  'One booked call slot. Grain: booking. A reschedule closes the old row (status rescheduled) and creates a new row that points back via rescheduled_from_appointment_id.';
comment on column crm_v2.appointments.status is
  'scheduled = not happened yet; showed = call held; no_show = lead did not attend; canceled = slot dropped with no replacement; rescheduled = slot moved to a new appointment row.';

-- =============================================================================
-- 5. MONEY
-- =============================================================================

-- A won opportunity produces exactly one contract.
create table crm_v2.contracts (
  contract_id            bigint generated always as identity primary key,
  opportunity_id         bigint not null unique references crm_v2.opportunities,
  offer_id               bigint not null references crm_v2.offers,
  closer_rep_id          bigint not null references crm_v2.reps,   -- frozen credit for the sale
  signed_at              timestamptz not null,
  list_price_at_sale     numeric(12,2) not null check (list_price_at_sale > 0),
  discount_amount        numeric(12,2) not null default 0 check (discount_amount >= 0),
  discount_reason_code   text references crm_v2.reason_codes,
  contracted_value       numeric(12,2) generated always as (list_price_at_sale - discount_amount) stored,
  status                 crm_v2.contract_status not null default 'active',
  status_changed_at      timestamptz,
  status_reason_code     text references crm_v2.reason_codes,
  created_at             timestamptz not null default now(),
  updated_at             timestamptz not null default now(),
  constraint discount_le_price      check (discount_amount < list_price_at_sale),
  constraint discount_needs_reason  check (discount_amount = 0 or discount_reason_code is not null),
  constraint ended_needs_reason     check (status not in ('canceled', 'defaulted')
                                           or (status_changed_at is not null and status_reason_code is not null))
);
create index on crm_v2.contracts (signed_at);
create index on crm_v2.contracts (closer_rep_id);
comment on table crm_v2.contracts is
  'The agreement created when a deal is won. Grain: won opportunity. contracted_value = list_price_at_sale - discount_amount (frozen at signing).';

-- How the contract will be paid. Restructuring creates a new version.
create table crm_v2.payment_plans (
  payment_plan_id     bigint generated always as identity primary key,
  contract_id         bigint not null references crm_v2.contracts,
  version             smallint not null check (version >= 1),
  plan_type           text not null check (plan_type in ('paid_in_full', 'deposit_plus_installments', 'installments')),
  frequency           text not null check (frequency in ('one_time', 'weekly', 'biweekly', 'monthly')),
  effective_from      timestamptz not null,
  superseded_at       timestamptz,
  change_reason_code  text references crm_v2.reason_codes,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  unique (contract_id, version),
  constraint plan_dates          check (superseded_at is null or superseded_at >= effective_from),
  constraint new_version_reason  check (version = 1 or change_reason_code is not null)
);
create unique index one_current_plan_per_contract
  on crm_v2.payment_plans (contract_id) where superseded_at is null;
comment on table crm_v2.payment_plans is
  'Payment schedule versions per contract. Grain: contract x plan version. A restructure supersedes the old version; the new one schedules only the remaining balance.';

create table crm_v2.installments (
  installment_id   bigint generated always as identity primary key,
  payment_plan_id  bigint not null references crm_v2.payment_plans,
  seq              smallint not null check (seq >= 1),
  due_date         date not null,
  amount_due       numeric(12,2) not null check (amount_due > 0),
  is_deposit       boolean not null default false,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  unique (payment_plan_id, seq)
);
create index on crm_v2.installments (due_date);
comment on table crm_v2.installments is
  'Scheduled amounts due. Grain: plan version x installment number. Paid/overdue status is derived in v_installment_status, never stored.';

-- Money movement ledger: every attempt, refund and chargeback is its own row.
create table crm_v2.payments (
  payment_id          bigint generated always as identity primary key,
  contract_id         bigint not null references crm_v2.contracts,
  installment_id      bigint references crm_v2.installments,   -- charges only
  parent_payment_id   bigint references crm_v2.payments,       -- refunds and chargebacks point at the original charge
  txn_type            crm_v2.payment_txn_type not null,
  status              crm_v2.payment_txn_status not null default 'pending',
  amount              numeric(12,2) not null check (amount > 0), -- always positive; sign comes from txn_type
  attempted_at        timestamptz not null,
  resolved_at         timestamptz,                               -- when it succeeded or failed
  processor           text not null default 'stripe',
  processor_txn_id    text unique,
  reason_code         text references crm_v2.reason_codes,       -- failure, refund or chargeback reason
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  constraint resolved_when_final   check ((status = 'pending') = (resolved_at is null)),
  constraint resolved_after_try    check (resolved_at is null or resolved_at >= attempted_at),
  constraint parent_rules          check ((txn_type = 'charge') = (parent_payment_id is null)),
  constraint installment_on_charge check (installment_id is null or txn_type = 'charge'),
  constraint reason_rules          check (
       (txn_type = 'charge' and (status <> 'failed' or reason_code is not null))
    or (txn_type in ('refund', 'chargeback') and reason_code is not null)
    or (txn_type = 'chargeback_reversal'))
);
create index on crm_v2.payments (contract_id, attempted_at);
create index on crm_v2.payments (installment_id) where installment_id is not null;
create index on crm_v2.payments (parent_payment_id) where parent_payment_id is not null;
create index on crm_v2.payments (status, resolved_at);
comment on table crm_v2.payments is
  'Append-mostly money ledger. Grain: one transaction attempt. Only succeeded rows move cash: charge and chargeback_reversal add, refund and chargeback subtract.';

-- =============================================================================
-- 6. AUDIT
-- =============================================================================

create table crm_v2.change_log (
  change_id       bigint generated always as identity primary key,
  table_name      text not null,
  record_id       text not null,
  operation       text not null check (operation in ('INSERT', 'UPDATE', 'DELETE')),
  changed_at      timestamptz not null,
  actor           text not null,           -- set per session: select set_config('crm_v2.actor', 'rep:12', true)
  changed_fields  text[],                  -- UPDATE only
  old_row         jsonb,
  new_row         jsonb
);
create index on crm_v2.change_log (table_name, record_id, changed_at);
create index on crm_v2.change_log (changed_at);
comment on table crm_v2.change_log is
  'Generic append-only audit log. Grain: one row change. Filled by triggers on every operational table.';

-- =============================================================================
-- 7. TRIGGERS
-- =============================================================================

-- 7a. updated_at: set to now() unless the writer set it explicitly
--     (lets a synthetic-data loader backfill realistic historical timestamps).
create function crm_v2.trg_set_updated_at() returns trigger
language plpgsql as $$
begin
  if new.updated_at is not distinct from old.updated_at then
    new.updated_at := now();
  end if;
  return new;
end $$;

-- 7b. Append-only guard for event tables.
create function crm_v2.trg_append_only() returns trigger
language plpgsql as $$
begin
  raise exception '% is append-only: % is not allowed. Insert a correcting row instead.', tg_table_name, tg_op;
end $$;

-- 7c. Reason category check used by several tables.
create function crm_v2.assert_reason(p_code text, p_expected crm_v2.reason_category, p_context text)
returns void language plpgsql as $$
declare v_cat crm_v2.reason_category;
begin
  if p_code is null then return; end if;
  select category into v_cat from crm_v2.reason_codes where reason_code = p_code;
  if v_cat is distinct from p_expected then
    raise exception '%: reason % has category %, expected %', p_context, p_code, v_cat, p_expected;
  end if;
end $$;

create function crm_v2.trg_validate_reasons() returns trigger
language plpgsql as $$
declare v_prev record;
begin
  if tg_table_name = 'appointments' then
    perform crm_v2.assert_reason(new.status_reason_code,
      case new.status when 'no_show' then 'no_show'::crm_v2.reason_category
                      when 'canceled' then 'cancellation'
                      when 'rescheduled' then 'reschedule' end,
      'appointments.status_reason_code');
    if new.rescheduled_from_appointment_id is not null then
      select * into v_prev from crm_v2.appointments where appointment_id = new.rescheduled_from_appointment_id;
      if v_prev.status <> 'rescheduled' or v_prev.opportunity_id <> new.opportunity_id
         or v_prev.appointment_type <> new.appointment_type then
        raise exception 'rescheduled_from must point to a rescheduled appointment of the same opportunity and type';
      end if;
    end if;
  elsif tg_table_name = 'contracts' then
    perform crm_v2.assert_reason(new.discount_reason_code, 'discount', 'contracts.discount_reason_code');
    perform crm_v2.assert_reason(new.status_reason_code, 'contract_cancellation', 'contracts.status_reason_code');
  elsif tg_table_name = 'payment_plans' then
    perform crm_v2.assert_reason(new.change_reason_code, 'plan_change', 'payment_plans.change_reason_code');
  elsif tg_table_name = 'payments' then
    perform crm_v2.assert_reason(new.reason_code,
      case when new.txn_type = 'charge' then 'payment_failure'::crm_v2.reason_category
           when new.txn_type = 'refund' then 'refund'
           else 'chargeback' end,
      'payments.reason_code');
  elsif tg_table_name = 'opportunity_assignments' then
    perform crm_v2.assert_reason(new.reason_code, 'reassignment', 'opportunity_assignments.reason_code');
    if tg_op = 'INSERT' and new.reason_code is null and exists (
         select 1 from crm_v2.opportunity_assignments
         where opportunity_id = new.opportunity_id and role = new.role) then
      raise exception 'a reassignment (not the first % on this opportunity) needs a reassignment reason', new.role;
    end if;
  end if;
  return new;
end $$;

-- 7d. Stage history rules + keeping opportunities.current_stage in sync.
--     Rules enforced:
--       * the first row has from_stage null and to_stage = the opportunity's starting stage
--       * every later row starts from the current stage (no gaps, no forks)
--       * time never goes backwards
--       * moving to lost / disqualified / nurture needs a reason of that category
--       * moving backwards on the happy path, or reopening a closed deal,
--         needs a stage_regression reason
create function crm_v2.trg_stage_history_before() returns trigger
language plpgsql as $$
declare
  v_opp   crm_v2.opportunities%rowtype;
  v_from  crm_v2.pipeline_stages%rowtype;
  v_to    crm_v2.pipeline_stages%rowtype;
begin
  select * into v_opp from crm_v2.opportunities where opportunity_id = new.opportunity_id for update;
  select * into v_to from crm_v2.pipeline_stages where stage_code = new.to_stage;

  if new.from_stage is null then
    if exists (select 1 from crm_v2.opportunity_stage_history where opportunity_id = new.opportunity_id) then
      raise exception 'opportunity % already has history; from_stage is required', new.opportunity_id;
    end if;
    return new;
  end if;

  if new.from_stage <> v_opp.current_stage then
    raise exception 'opportunity % is in stage %, not %', new.opportunity_id, v_opp.current_stage, new.from_stage;
  end if;
  if new.changed_at < v_opp.stage_changed_at then
    raise exception 'stage change at % is earlier than the previous change at %', new.changed_at, v_opp.stage_changed_at;
  end if;

  select * into v_from from crm_v2.pipeline_stages where stage_code = new.from_stage;

  if new.to_stage in ('lost', 'disqualified', 'nurture') then
    if new.reason_code is null then
      raise exception 'moving to % requires a reason_code', new.to_stage;
    end if;
    perform crm_v2.assert_reason(new.reason_code,
      case new.to_stage when 'lost' then 'lost'::crm_v2.reason_category
                        when 'disqualified' then 'disqualification'
                        else 'nurture' end,
      'opportunity_stage_history.reason_code');
  elsif v_from.is_closed or (v_from.is_progression and v_to.is_progression and v_to.stage_order < v_from.stage_order) then
    if new.reason_code is null then
      raise exception 'moving backwards from % to % requires a stage_regression reason', new.from_stage, new.to_stage;
    end if;
    perform crm_v2.assert_reason(new.reason_code, 'stage_regression', 'opportunity_stage_history.reason_code');
  end if;

  -- Sync the current stage here (BEFORE trigger) rather than in an AFTER
  -- trigger, so multi-row inserts see each previous row's effect immediately.
  perform set_config('crm_v2.stage_sync', 'on', true);
  update crm_v2.opportunities
     set current_stage    = new.to_stage,
         stage_changed_at = new.changed_at,
         updated_at       = new.changed_at          -- keeps backfilled audit times realistic
   where opportunity_id = new.opportunity_id;
  perform set_config('crm_v2.stage_sync', 'off', true);
  return new;
end $$;

-- New opportunity: write its first history row automatically.
create function crm_v2.trg_opportunity_after_insert() returns trigger
language plpgsql as $$
begin
  insert into crm_v2.opportunity_stage_history
    (opportunity_id, from_stage, to_stage, changed_at, change_source)
  values (new.opportunity_id, null, new.current_stage, new.created_at, 'automation');
  return null;
end $$;

-- Block direct edits to current_stage: go through opportunity_stage_history.
create function crm_v2.trg_opportunity_guard_stage() returns trigger
language plpgsql as $$
begin
  if (new.current_stage is distinct from old.current_stage
      or new.stage_changed_at is distinct from old.stage_changed_at)
     and coalesce(current_setting('crm_v2.stage_sync', true), 'off') <> 'on' then
    raise exception 'change stages by inserting into crm_v2.opportunity_stage_history, not by updating opportunities';
  end if;
  return new;
end $$;

create function crm_v2.trg_opportunity_before_insert() returns trigger
language plpgsql as $$
begin
  new.stage_changed_at := new.created_at;   -- the clock starts when the lead is created
  return new;
end $$;

-- 7e. Generic audit trigger. TG_ARGV[0] = primary key column name.
create function crm_v2.trg_change_log() returns trigger
language plpgsql as $$
declare
  v_old jsonb;
  v_new jsonb;
  v_fields text[];
begin
  if tg_op in ('UPDATE', 'DELETE') then v_old := to_jsonb(old); end if;
  if tg_op in ('INSERT', 'UPDATE') then v_new := to_jsonb(new); end if;

  if tg_op = 'UPDATE' then
    select array_agg(n.key order by n.key) into v_fields
      from jsonb_each(v_new) n
     where n.value is distinct from v_old -> n.key
       and n.key <> 'updated_at';
    if v_fields is null then return null; end if;   -- nothing meaningful changed
  end if;

  insert into crm_v2.change_log (table_name, record_id, operation, changed_at, actor, changed_fields, old_row, new_row)
  values (
    tg_table_name,
    coalesce(v_new, v_old) ->> tg_argv[0],
    tg_op,
    -- use the row's own business time when present so backfilled history lines up
    case when tg_op = 'DELETE' then now()
         else coalesce((v_new ->> 'updated_at')::timestamptz, (v_new ->> 'created_at')::timestamptz, now()) end,
    coalesce(nullif(current_setting('crm_v2.actor', true), ''), current_user),
    v_fields, v_old, v_new);
  return null;
end $$;

-- 7f. Attach triggers.
do $$
declare
  t record;
begin
  -- updated_at + audit on every mutable table (table name, primary key column)
  for t in select * from (values
      ('pipeline_stages', 'stage_code'), ('reason_codes', 'reason_code'),
      ('marketing_channels', 'channel_code'), ('offers', 'offer_id'),
      ('teams', 'team_id'), ('reps', 'rep_id'),
      ('rep_role_assignments', 'rep_role_assignment_id'), ('contacts', 'contact_id'),
      ('campaigns', 'campaign_id'), ('opportunities', 'opportunity_id'),
      ('opportunity_assignments', 'assignment_id'), ('appointments', 'appointment_id'),
      ('contracts', 'contract_id'), ('payment_plans', 'payment_plan_id'),
      ('installments', 'installment_id'), ('payments', 'payment_id')
    ) as v(tbl, pk)
  loop
    execute format('create trigger set_updated_at before update on crm_v2.%I
                    for each row execute function crm_v2.trg_set_updated_at()', t.tbl);
    execute format('create trigger audit after insert or update or delete on crm_v2.%I
                    for each row execute function crm_v2.trg_change_log(%L)', t.tbl, t.pk);
  end loop;

  -- reason validation
  for t in select unnest(array['appointments', 'contracts', 'payment_plans', 'payments', 'opportunity_assignments']) as tbl
  loop
    execute format('create trigger validate_reasons before insert or update on crm_v2.%I
                    for each row execute function crm_v2.trg_validate_reasons()', t.tbl);
  end loop;

  -- append-only event tables
  for t in select unnest(array['opportunity_stage_history', 'touchpoints', 'outreach_attempts', 'change_log']) as tbl
  loop
    execute format('create trigger append_only before update or delete on crm_v2.%I
                    for each row execute function crm_v2.trg_append_only()', t.tbl);
  end loop;
end $$;

-- ad_spend_daily has a composite key, so its audit record_id is campaign_id only;
-- the full key is inside old_row/new_row.
create trigger set_updated_at before update on crm_v2.ad_spend_daily
  for each row execute function crm_v2.trg_set_updated_at();
create trigger audit after insert or update or delete on crm_v2.ad_spend_daily
  for each row execute function crm_v2.trg_change_log('campaign_id');

create trigger stage_history_before before insert on crm_v2.opportunity_stage_history
  for each row execute function crm_v2.trg_stage_history_before();
create trigger opportunity_before_insert before insert on crm_v2.opportunities
  for each row execute function crm_v2.trg_opportunity_before_insert();
create trigger opportunity_after_insert after insert on crm_v2.opportunities
  for each row execute function crm_v2.trg_opportunity_after_insert();
create trigger opportunity_guard_stage before update on crm_v2.opportunities
  for each row execute function crm_v2.trg_opportunity_guard_stage();

-- =============================================================================
-- 8. SEED ROWS FOR CONFIGURATION TABLES
--    These rows define the model (stages, reasons, channels). They are not
--    synthetic business data. Edit freely; triggers and views read them.
-- =============================================================================

insert into crm_v2.pipeline_stages
  (stage_code, stage_order, display_name, description, entry_criteria, exit_criteria,
   is_progression, is_closed, is_won, owner_role)
values
  ('new_lead', 10, 'New lead', 'Lead captured, nobody has spoken to them yet.',
   'Lead created by a form submit, calendar booking, DM or import.',
   'First two-way conversation, a setter call booked, or disqualified.',
   true, false, false, 'setter'),
  ('contacted', 20, 'Contacted', 'A setter had a two-way conversation with the lead.',
   'First connected outreach attempt (call answered, reply to text or DM).',
   'Setter call booked, or disqualified / nurture.',
   true, false, false, 'setter'),
  ('setter_booked', 30, 'Setter call booked', 'A qualification (triage) call is on the calendar.',
   'A setter_call appointment exists with status scheduled.',
   'Setter call held and lead qualified or disqualified. No-shows and reschedules do not move the stage.',
   true, false, false, 'setter'),
  ('qualified', 40, 'Qualified', 'Setter confirmed budget, need, authority and timing.',
   'Setter call outcome = qualified.',
   'Closer call booked, or nurture / disqualified.',
   true, false, false, 'setter'),
  ('closer_booked', 50, 'Closer call booked', 'A sales call with a closer is on the calendar.',
   'A closer_call appointment exists with status scheduled.',
   'Closer call held. No-shows and reschedules do not move the stage.',
   true, false, false, 'closer'),
  ('closer_held', 60, 'Closer call held', 'The closer ran the sales call and made the offer.',
   'Closer call status = showed.',
   'Won, lost, follow_up or nurture, normally the same day.',
   true, false, false, 'closer'),
  ('follow_up', 70, 'Follow up', 'Offer made, decision pending (partner, money, timing).',
   'Closer call outcome = follow_up.',
   'Won, lost or nurture. Extra closer calls booked here do not move the stage.',
   true, false, false, 'closer'),
  ('won', 80, 'Won', 'Contract signed and first payment (or deposit) succeeded.',
   'Contract row created and first charge succeeded.',
   'Terminal. Reopening requires a stage_regression reason.',
   true, true, true, null),
  ('nurture', 85, 'Nurture', 'Not now. Parked for a later follow-up sequence.',
   'Lead asked to be contacted later. Needs a nurture reason.',
   'Re-engaged (back to contacted or later, needs a stage_regression reason) or lost.',
   false, false, false, 'setter'),
  ('lost', 90, 'Lost', 'Qualified lead decided not to buy.',
   'Explicit no, or follow-up window expired. Needs a lost reason.',
   'Terminal. Reopening requires a stage_regression reason.',
   false, true, false, null),
  ('disqualified', 95, 'Disqualified', 'Lead does not fit the offer.',
   'Fails qualification (budget, ICP, spam, duplicate). Needs a disqualification reason.',
   'Terminal. Reopening requires a stage_regression reason.',
   false, true, false, null);

insert into crm_v2.reason_codes (reason_code, category, label) values
  ('dq_no_budget',          'disqualification', 'Cannot afford the offer'),
  ('dq_not_icp',            'disqualification', 'Not the ideal customer profile'),
  ('dq_no_authority',       'disqualification', 'Not the decision maker'),
  ('dq_spam_or_fake',       'disqualification', 'Spam, fake or test lead'),
  ('dq_duplicate',          'disqualification', 'Duplicate of an existing opportunity'),
  ('dq_unreachable',        'disqualification', 'Never reached after the full outreach sequence'),
  ('lost_price',            'lost',             'Price too high'),
  ('lost_timing',           'lost',             'Bad timing'),
  ('lost_spouse_partner',   'lost',             'Partner or spouse said no'),
  ('lost_competitor',       'lost',             'Chose a competitor'),
  ('lost_no_trust',         'lost',             'Did not trust the offer or results'),
  ('lost_ghosted',          'lost',             'Stopped responding after the offer'),
  ('nurture_later_date',    'nurture',          'Asked to talk again later'),
  ('nurture_saving_money',  'nurture',          'Saving up to buy'),
  ('regr_reengaged',        'stage_regression', 'Lead came back after being parked or lost'),
  ('regr_data_fix',         'stage_regression', 'Stage was set by mistake and corrected'),
  ('regr_requalify',        'stage_regression', 'Needs to be qualified again'),
  ('ns_forgot',             'no_show',          'Forgot about the call'),
  ('ns_conflict',           'no_show',          'Had a conflict and did not tell us'),
  ('ns_tech_issue',         'no_show',          'Could not join (link, audio, device)'),
  ('ns_unknown',            'no_show',          'No reason given'),
  ('cx_not_interested',     'cancellation',     'No longer interested'),
  ('cx_booked_by_mistake',  'cancellation',     'Booked by mistake or duplicate booking'),
  ('cx_rep_unavailable',    'cancellation',     'Rep unavailable, no new slot offered'),
  ('cx_disqualified_prior', 'cancellation',     'Canceled because the lead was disqualified before the call'),
  ('rs_lead_conflict',      'reschedule',       'Lead had a conflict'),
  ('rs_rep_conflict',       'reschedule',       'Rep had a conflict'),
  ('rs_after_no_show',      'reschedule',       'Rebooked right after a no-show'),
  ('ra_round_robin',        'reassignment',     'Round-robin rebalancing'),
  ('ra_rep_left',           'reassignment',     'Rep left or changed role'),
  ('ra_language_fit',       'reassignment',     'Better language or market fit'),
  ('ra_escalation',         'reassignment',     'Escalated to a senior closer'),
  ('disc_pif',              'discount',         'Paid-in-full discount'),
  ('disc_promo',            'discount',         'Limited-time promotion'),
  ('disc_negotiated',       'discount',         'Negotiated by the closer'),
  ('pf_insufficient_funds', 'payment_failure',  'Insufficient funds'),
  ('pf_card_declined',      'payment_failure',  'Card declined'),
  ('pf_card_expired',       'payment_failure',  'Card expired'),
  ('rf_buyers_remorse',     'refund',           'Changed mind inside the guarantee window'),
  ('rf_not_as_expected',    'refund',           'Program not as expected'),
  ('rf_goodwill',           'refund',           'Goodwill or partial refund'),
  ('cb_fraud_claim',        'chargeback',       'Cardholder claimed fraud'),
  ('cb_not_received',       'chargeback',       'Claimed product not received'),
  ('cb_dispute_won',        'chargeback',       'Dispute won, funds returned'),
  ('pc_cash_flow',          'plan_change',      'Customer needs smaller payments'),
  ('pc_pay_off_early',      'plan_change',      'Customer pays the balance early'),
  ('cc_refunded',           'contract_cancellation', 'Canceled with refund'),
  ('cc_payment_default',    'contract_cancellation', 'Stopped paying (default)'),
  ('cc_chargeback',         'contract_cancellation', 'Canceled after chargeback');

insert into crm_v2.marketing_channels (channel_code, display_name, is_paid) values
  ('paid_social',    'Paid social (Meta, TikTok)',  true),
  ('paid_search',    'Paid search (Google)',        true),
  ('paid_video',     'Paid video (YouTube ads)',    true),
  ('organic_social', 'Organic social',              false),
  ('organic_video',  'Organic YouTube',             false),
  ('organic_search', 'Organic search / SEO',        false),
  ('email',          'Email / newsletter',          false),
  ('referral',       'Referral or affiliate',       false),
  ('direct',         'Direct or unknown',           false);

-- =============================================================================
-- 9. ANALYTICS VIEWS
--    Plain views (always fresh). If they get slow on real volumes, turn the
--    heavy ones into materialized views refreshed by pg_cron.
-- =============================================================================

-- 9a. One row per opportunity: funnel milestones, speed to lead, owners, value.
create view crm_v2.v_opportunity_funnel as
with hist as (
  select h.opportunity_id,
         max(s.stage_order) filter (where s.is_progression)          as max_progress_order,
         min(h.changed_at) filter (where h.to_stage = 'qualified')   as qualified_at,
         min(h.changed_at) filter (where h.to_stage = 'won')         as won_at,
         count(*) filter (where h.reason_code like 'regr\_%')        as regressions
    from crm_v2.opportunity_stage_history h
    join crm_v2.pipeline_stages s on s.stage_code = h.to_stage
   group by h.opportunity_id
), outreach as (
  select opportunity_id,
         min(attempted_at) filter (where direction = 'outbound' and rep_id is not null) as first_human_outbound_at,
         min(attempted_at) filter (where connected)                                    as first_connected_at,
         count(*) filter (where direction = 'outbound')                                as outbound_attempts
    from crm_v2.outreach_attempts
   group by opportunity_id
), appts as (
  select opportunity_id,
         min(booked_at)    filter (where appointment_type = 'setter_call')                     as first_setter_booked_at,
         min(actual_start) filter (where appointment_type = 'setter_call')                     as first_setter_held_at,
         min(booked_at)    filter (where appointment_type = 'closer_call')                     as first_closer_booked_at,
         min(actual_start) filter (where appointment_type = 'closer_call')                     as first_closer_held_at,
         count(*)          filter (where appointment_type = 'closer_call' and status = 'showed') as closer_calls_held
    from crm_v2.appointments
   group by opportunity_id
), owners as (
  select opportunity_id,
         max(rep_id) filter (where role = 'setter') as current_setter_rep_id,
         max(rep_id) filter (where role = 'closer') as current_closer_rep_id
    from crm_v2.opportunity_assignments
   where unassigned_at is null
   group by opportunity_id
)
select o.opportunity_id,
       o.contact_id,
       o.offer_id,
       o.created_at,
       crm_v2.biz_month(o.created_at)                                   as created_month,
       o.current_stage,
       s.is_closed,
       s.is_won,
       case when s.is_closed then o.stage_changed_at end               as closed_at,
       ow.current_setter_rep_id,
       ow.current_closer_rep_id,
       x.first_human_outbound_at,
       x.first_connected_at,
       x.outbound_attempts,
       extract(epoch from x.first_human_outbound_at - o.created_at) / 60 as speed_to_lead_minutes,
       extract(epoch from x.first_connected_at - o.created_at) / 60      as minutes_to_first_connect,
       a.first_setter_booked_at,
       a.first_setter_held_at,
       a.first_closer_booked_at,
       a.first_closer_held_at,
       a.closer_calls_held,
       h.qualified_at,
       h.won_at,
       extract(epoch from h.won_at - o.created_at) / 86400               as days_lead_to_won,
       coalesce(h.max_progress_order >= 20, false) as reached_contacted,
       coalesce(h.max_progress_order >= 30, false) as reached_setter_booked,
       coalesce(h.max_progress_order >= 40, false) as reached_qualified,
       coalesce(h.max_progress_order >= 50, false) as reached_closer_booked,
       coalesce(h.max_progress_order >= 60, false) as reached_closer_held,
       coalesce(h.max_progress_order >= 80, false) as reached_won,
       h.regressions,
       k.contract_id,
       k.contracted_value
  from crm_v2.opportunities o
  join crm_v2.pipeline_stages s on s.stage_code = o.current_stage
  left join hist     h  on h.opportunity_id  = o.opportunity_id
  left join outreach x  on x.opportunity_id  = o.opportunity_id
  left join appts    a  on a.opportunity_id  = o.opportunity_id
  left join owners   ow on ow.opportunity_id = o.opportunity_id
  left join crm_v2.contracts k on k.opportunity_id = o.opportunity_id;
comment on view crm_v2.v_opportunity_funnel is
  'Grain: opportunity. Funnel milestones, speed to lead, current owners and contract value. "reached_X" = the deal got to X or further on the happy path.';

-- 9b. Time spent in each stage.
create view crm_v2.v_stage_durations as
select h.stage_change_id,
       h.opportunity_id,
       h.to_stage                                                       as stage_code,
       h.changed_at                                                     as entered_at,
       lead(h.changed_at) over w                                        as exited_at,
       lead(h.to_stage)   over w                                        as next_stage,
       extract(epoch from lead(h.changed_at) over w - h.changed_at) / 3600 as hours_in_stage,
       lead(h.changed_at) over w is null                                as is_current
  from crm_v2.opportunity_stage_history h
window w as (partition by h.opportunity_id order by h.changed_at, h.stage_change_id);
comment on view crm_v2.v_stage_durations is
  'Grain: one stay in one stage. hours_in_stage is null while the deal is still in that stage.';

-- 9c. One row per appointment with the timing metrics already calculated.
create view crm_v2.v_appointment_facts as
with recursive chain as (
  select appointment_id, appointment_id as root_appointment_id, 0 as reschedule_depth
    from crm_v2.appointments
   where rescheduled_from_appointment_id is null
  union all
  select a.appointment_id, c.root_appointment_id, c.reschedule_depth + 1
    from crm_v2.appointments a
    join chain c on a.rescheduled_from_appointment_id = c.appointment_id
)
select a.appointment_id,
       a.opportunity_id,
       a.appointment_type,
       a.host_rep_id,
       a.booked_by_rep_id,
       a.booking_method,
       a.status,
       a.status_reason_code,
       a.outcome,
       a.booked_at,
       a.scheduled_start,
       a.actual_start,
       a.ended_at,
       a.canceled_at,
       a.canceled_by,
       crm_v2.biz_month(a.scheduled_start)                                  as scheduled_month,
       c.root_appointment_id,
       c.reschedule_depth,
       extract(epoch from a.scheduled_start - a.booked_at) / 3600           as booked_in_advance_hours,
       extract(epoch from a.actual_start - a.scheduled_start) / 60          as start_delay_minutes,
       extract(epoch from a.ended_at - a.actual_start) / 60                 as call_duration_minutes,
       extract(epoch from a.scheduled_start - a.canceled_at) / 3600         as canceled_hours_before_start,
       a.status <> 'scheduled'                                              as is_resolved,
       a.status in ('showed', 'no_show')                                    as is_held_eligible,
       a.status = 'showed' and a.actual_start <= a.scheduled_start + interval '5 minutes' as started_on_time
  from crm_v2.appointments a
  join chain c on c.appointment_id = a.appointment_id;
comment on view crm_v2.v_appointment_facts is
  'Grain: appointment. booked_in_advance = scheduled_start - booked_at; start_delay = actual_start - scheduled_start (negative = early). root_appointment_id groups a reschedule chain.';

-- 9d. Show, no-show, cancellation and reschedule rates by month, call type and host.
create view crm_v2.v_appointment_rates_monthly as
select scheduled_month,
       appointment_type,
       host_rep_id,
       count(*)                                            as booked,
       count(*) filter (where is_resolved)                 as resolved,
       count(*) filter (where status = 'showed')           as showed,
       count(*) filter (where status = 'no_show')          as no_shows,
       count(*) filter (where status = 'canceled')         as canceled,
       count(*) filter (where status = 'rescheduled')      as rescheduled,
       round(count(*) filter (where status = 'showed')      ::numeric / nullif(count(*) filter (where is_held_eligible), 0), 4) as show_rate,
       round(count(*) filter (where status = 'no_show')     ::numeric / nullif(count(*) filter (where is_held_eligible), 0), 4) as no_show_rate,
       round(count(*) filter (where status = 'showed')      ::numeric / nullif(count(*) filter (where is_resolved), 0), 4)      as gross_show_rate,
       round(count(*) filter (where status = 'canceled')    ::numeric / nullif(count(*) filter (where is_resolved), 0), 4)      as cancellation_rate,
       round(count(*) filter (where status = 'rescheduled') ::numeric / nullif(count(*) filter (where is_resolved), 0), 4)      as reschedule_rate,
       round(avg(booked_in_advance_hours), 1)                                                        as avg_booked_in_advance_hours,
       round(percentile_cont(0.5) within group (order by booked_in_advance_hours)::numeric, 1)       as median_booked_in_advance_hours,
       round(percentile_cont(0.5) within group (order by start_delay_minutes)::numeric, 1)           as median_start_delay_minutes,
       round(count(*) filter (where started_on_time)::numeric / nullif(count(*) filter (where status = 'showed'), 0), 4) as on_time_start_rate,
       count(*) filter (where outcome = 'won')                                                       as won_on_call,
       round(count(*) filter (where outcome = 'won')::numeric / nullif(count(*) filter (where status = 'showed'), 0), 4) as close_rate_per_held_call
  from crm_v2.v_appointment_facts
 group by scheduled_month, appointment_type, host_rep_id;
comment on view crm_v2.v_appointment_rates_monthly is
  'Grain: month x call type x host rep. Anchored on scheduled_start. Show/no-show use held-eligible calls (showed + no_show); cancel/reschedule use all resolved bookings.';

-- 9e. Attribution: weight of every eligible touch under four models.
--     Eligible = touches by the contact in the 90 days up to and including
--     the moment the opportunity was created.
create view crm_v2.v_attribution_touch_weights as
with eligible as (
  select o.opportunity_id,
         t.touchpoint_id,
         t.touched_at,
         t.channel_code,
         t.campaign_id,
         row_number() over (partition by o.opportunity_id order by t.touched_at, t.touchpoint_id) as touch_position,
         count(*)     over (partition by o.opportunity_id)                                        as touch_count
    from crm_v2.opportunities o
    join crm_v2.touchpoints t
      on t.contact_id = o.contact_id
     and t.touched_at <= o.created_at
     and t.touched_at >  o.created_at - interval '90 days'
)
select e.*,
       case when touch_position = 1 then 1.0 else 0.0 end           as first_touch_weight,
       case when touch_position = touch_count then 1.0 else 0.0 end as last_touch_weight,
       1.0 / touch_count                                            as linear_weight,
       case when touch_count = 1 then 1.0
            when touch_count = 2 then 0.5
            when touch_position in (1, touch_count) then 0.4
            else 0.2 / (touch_count - 2) end                        as position_based_weight
  from eligible e;
comment on view crm_v2.v_attribution_touch_weights is
  'Grain: opportunity x eligible touch. Weights sum to 1 per opportunity for each model. Position-based = 40% first, 40% last, 20% split across the middle.';

-- Same weights in long format (one row per model), easier to aggregate.
create view crm_v2.v_attribution_credits as
select w.opportunity_id,
       w.touchpoint_id,
       w.channel_code,
       w.campaign_id,
       m.model,
       m.weight
  from crm_v2.v_attribution_touch_weights w
 cross join lateral (values
   ('first_touch',    w.first_touch_weight),
   ('last_touch',     w.last_touch_weight),
   ('linear',         w.linear_weight),
   ('position_based', w.position_based_weight)) as m(model, weight)
 where m.weight > 0;
comment on view crm_v2.v_attribution_credits is
  'Grain: opportunity x touch x model. Sum of weight per opportunity and model = 1.';

-- 9f. Installment status (derived, never stored).
create view crm_v2.v_installment_status as
with paid as (
  select installment_id, sum(amount) as amount_paid, max(resolved_at) as last_paid_at
    from crm_v2.payments
   where txn_type = 'charge' and status = 'succeeded' and installment_id is not null
   group by installment_id
)
select i.installment_id,
       pp.contract_id,
       i.payment_plan_id,
       pp.version as plan_version,
       i.seq,
       i.is_deposit,
       i.due_date,
       i.amount_due,
       coalesce(p.amount_paid, 0) as amount_paid,
       p.last_paid_at,
       case when coalesce(p.amount_paid, 0) >= i.amount_due then 'paid'
            when pp.superseded_at is not null              then 'void'
            when i.due_date < current_date                 then 'overdue'
            when coalesce(p.amount_paid, 0) > 0            then 'partially_paid'
            else 'upcoming' end as installment_status,
       case when coalesce(p.amount_paid, 0) < i.amount_due and pp.superseded_at is null and i.due_date < current_date
            then current_date - i.due_date end as days_overdue
  from crm_v2.installments i
  join crm_v2.payment_plans pp on pp.payment_plan_id = i.payment_plan_id
  left join paid p on p.installment_id = i.installment_id;
comment on view crm_v2.v_installment_status is
  'Grain: installment. Status: paid, partially_paid, overdue, upcoming, or void (belongs to a superseded plan and was not paid).';

-- 9g. Contract-level financials: contracted vs collected.
create view crm_v2.v_contract_financials as
with cash as (
  select contract_id,
         coalesce(sum(amount) filter (where txn_type = 'charge'              and status = 'succeeded'), 0) as gross_collected,
         coalesce(sum(amount) filter (where txn_type = 'refund'              and status = 'succeeded'), 0) as refunded,
         coalesce(sum(amount) filter (where txn_type = 'chargeback'          and status = 'succeeded'), 0) as charged_back,
         coalesce(sum(amount) filter (where txn_type = 'chargeback_reversal' and status = 'succeeded'), 0) as chargeback_reversed,
         count(*) filter (where txn_type = 'charge' and status = 'failed')                               as failed_charges,
         min(resolved_at) filter (where txn_type = 'charge' and status = 'succeeded')                    as first_payment_at
    from crm_v2.payments
   group by contract_id
), sched as (
  select pp.contract_id,
         sum(i.amount_due) filter (where pp.superseded_at is null)                                as current_plan_scheduled,
         sum(i.amount_due) filter (where pp.superseded_at is null and i.due_date <= current_date) as current_plan_due_to_date
    from crm_v2.payment_plans pp
    join crm_v2.installments i on i.payment_plan_id = pp.payment_plan_id
   group by pp.contract_id
), paid_on_old_plans as (
  select pp.contract_id, sum(p.amount) as amount
    from crm_v2.payments p
    join crm_v2.installments i   on i.installment_id = p.installment_id
    join crm_v2.payment_plans pp on pp.payment_plan_id = i.payment_plan_id
   where pp.superseded_at is not null and p.txn_type = 'charge' and p.status = 'succeeded'
   group by pp.contract_id
)
select k.contract_id,
       k.opportunity_id,
       o.contact_id,
       k.offer_id,
       k.closer_rep_id,
       k.signed_at,
       crm_v2.biz_month(k.signed_at)                                        as signed_month,
       k.status,
       k.list_price_at_sale,
       k.discount_amount,
       k.contracted_value,
       coalesce(c.gross_collected, 0)                                       as gross_collected,
       coalesce(c.refunded, 0)                                              as refunded,
       coalesce(c.charged_back, 0) - coalesce(c.chargeback_reversed, 0)    as net_chargebacks,
       coalesce(c.gross_collected, 0) - coalesce(c.refunded, 0)
         - coalesce(c.charged_back, 0) + coalesce(c.chargeback_reversed, 0) as net_cash_collected,
       coalesce(op.amount, 0) + coalesce(s.current_plan_due_to_date, 0)     as due_to_date,
       round(coalesce(c.gross_collected, 0)
             / nullif(coalesce(op.amount, 0) + coalesce(s.current_plan_due_to_date, 0), 0), 4) as collection_rate,
       round((coalesce(c.gross_collected, 0) - coalesce(c.refunded, 0)
              - coalesce(c.charged_back, 0) + coalesce(c.chargeback_reversed, 0))
             / k.contracted_value, 4)                                       as cash_to_contract_ratio,
       case when k.status = 'active'
            then greatest(k.contracted_value - coalesce(c.gross_collected, 0), 0) else 0 end as outstanding_balance,
       k.contracted_value - coalesce(op.amount, 0) - coalesce(s.current_plan_scheduled, 0)  as schedule_gap,
       coalesce(c.failed_charges, 0)                                        as failed_charges,
       c.first_payment_at
  from crm_v2.contracts k
  join crm_v2.opportunities o on o.opportunity_id = k.opportunity_id
  left join cash c               on c.contract_id  = k.contract_id
  left join sched s              on s.contract_id  = k.contract_id
  left join paid_on_old_plans op on op.contract_id = k.contract_id;
comment on view crm_v2.v_contract_financials is
  'Grain: contract. net_cash = charges - refunds - chargebacks + reversals. collection_rate = gross collected / amount due to date. schedule_gap should be 0 (plans add up to the contract).';

-- 9h. Customer value (realized LTV inputs).
create view crm_v2.v_customer_value as
select contact_id,
       min(signed_at)                       as first_purchase_at,
       crm_v2.biz_month(min(signed_at))     as cohort_month,
       count(*)                             as contracts,
       sum(contracted_value)                as contracted_total,
       sum(gross_collected)                 as gross_collected,
       sum(refunded)                        as refunded,
       sum(net_cash_collected)              as net_cash_collected,
       count(*) > 1                         as is_repeat_buyer
  from crm_v2.v_contract_financials
 group by contact_id;
comment on view crm_v2.v_customer_value is
  'Grain: customer (contact with at least one contract). Realized LTV = net_cash_collected.';

-- 9i. Channel economics by month and attribution model: spend, leads, customers, CAC, ROAS.
--     Leads are counted in the month the opportunity was created; customers,
--     contracted value and cash in the month the contract was signed (cohort view:
--     cash collected to date from those contracts).
create view crm_v2.v_channel_economics_monthly as
with models as (
  select unnest(array['first_touch', 'last_touch', 'linear', 'position_based']) as model
), spend as (
  select date_trunc('month', s.spend_date)::date as month,   -- spend_date is already a business date
         c.channel_code,
         sum(s.spend_amount) as spend
    from crm_v2.ad_spend_daily s
    join crm_v2.campaigns c on c.campaign_id = s.campaign_id
   group by 1, 2
), leads as (
  select crm_v2.biz_month(o.created_at) as month, ac.channel_code, ac.model,
         sum(ac.weight) as leads
    from crm_v2.v_attribution_credits ac
    join crm_v2.opportunities o on o.opportunity_id = ac.opportunity_id
   group by 1, 2, 3
), customers as (
  select f.signed_month as month, ac.channel_code, ac.model,
         sum(ac.weight)                        as customers,
         sum(ac.weight * f.contracted_value)   as contracted_value,
         sum(ac.weight * f.net_cash_collected) as net_cash_collected
    from crm_v2.v_attribution_credits ac
    join crm_v2.v_contract_financials f on f.opportunity_id = ac.opportunity_id
   group by 1, 2, 3
), keys as (
  select month, channel_code, m.model from spend cross join models m
  union select month, channel_code, model from leads
  union select month, channel_code, model from customers
)
select k.month,
       k.channel_code,
       ch.is_paid,
       k.model,
       coalesce(s.spend, 0)                                   as spend,
       round(coalesce(l.leads, 0), 2)                         as leads,
       round(coalesce(c.customers, 0), 2)                     as customers,
       round(coalesce(c.contracted_value, 0), 2)              as contracted_value,
       round(coalesce(c.net_cash_collected, 0), 2)            as net_cash_collected,
       round(s.spend / nullif(l.leads, 0), 2)                 as cost_per_lead,
       round(s.spend / nullif(c.customers, 0), 2)             as cac,
       round(c.net_cash_collected / nullif(s.spend, 0), 2)    as roas_cash,
       round(c.contracted_value   / nullif(s.spend, 0), 2)    as roas_contracted
  from keys k
  join crm_v2.marketing_channels ch on ch.channel_code = k.channel_code
  left join spend s     on s.month = k.month and s.channel_code = k.channel_code
  left join leads l     on l.month = k.month and l.channel_code = k.channel_code and l.model = k.model
  left join customers c on c.month = k.month and c.channel_code = k.channel_code and c.model = k.model;
comment on view crm_v2.v_channel_economics_monthly is
  'Grain: month x channel x attribution model. CAC = spend / attributed customers. ROAS = attributed revenue / spend (cash and contracted versions).';

-- 9j. Data quality checks: every row is a problem to fix.
create view crm_v2.v_dq_issues as
select 'appointment_not_resolved' as issue, 'appointment' as entity, a.appointment_id as entity_id,
       'still scheduled 24h after its end time' as detail
  from crm_v2.appointments a
 where a.status = 'scheduled' and a.scheduled_end < now() - interval '24 hours'
union all
select 'won_without_contract', 'opportunity', o.opportunity_id, 'stage is won but no contract exists'
  from crm_v2.opportunities o
 where o.current_stage = 'won'
   and not exists (select 1 from crm_v2.contracts k where k.opportunity_id = o.opportunity_id)
union all
select 'active_contract_not_won', 'contract', k.contract_id, 'active contract on an opportunity that is not won'
  from crm_v2.contracts k
  join crm_v2.opportunities o on o.opportunity_id = k.opportunity_id
 where k.status = 'active' and o.current_stage <> 'won'
union all
select 'opportunity_without_touchpoint', 'opportunity', o.opportunity_id, 'no touchpoint in the 90-day attribution window'
  from crm_v2.opportunities o
 where not exists (select 1 from crm_v2.v_attribution_touch_weights w where w.opportunity_id = o.opportunity_id)
union all
select 'host_without_role', 'appointment', a.appointment_id, 'host rep did not hold the matching role on the call date'
  from crm_v2.appointments a
 where not exists (
   select 1 from crm_v2.rep_role_assignments r
    where r.rep_id = a.host_rep_id
      and r.role = case a.appointment_type when 'setter_call' then 'setter'::crm_v2.rep_role else 'closer'::crm_v2.rep_role end
      and crm_v2.biz_date(a.scheduled_start) >= r.valid_from
      and (r.valid_to is null or crm_v2.biz_date(a.scheduled_start) < r.valid_to))
union all
select 'plan_total_mismatch', 'contract', f.contract_id, 'payment plan does not add up to contracted value (gap ' || f.schedule_gap || ')'
  from crm_v2.v_contract_financials f
 where f.schedule_gap <> 0 and f.status = 'active'
union all
select 'open_opportunity_without_setter', 'opportunity', o.opportunity_id, 'open opportunity has no current setter'
  from crm_v2.opportunities o
  join crm_v2.pipeline_stages s on s.stage_code = o.current_stage
 where not s.is_closed
   and not exists (select 1 from crm_v2.opportunity_assignments oa
                    where oa.opportunity_id = o.opportunity_id and oa.role = 'setter' and oa.unassigned_at is null);
comment on view crm_v2.v_dq_issues is
  'Grain: one data quality problem. Should return zero rows on clean data.';

-- =============================================================================
-- 10. ROW LEVEL SECURITY (Supabase)
--     RLS on with no policies = only the service role / postgres can read.
--     crm_v2 is not exposed through the Supabase API unless you add it in
--     Settings > API, so this is a safety net.
-- =============================================================================
do $$
declare t record;
begin
  for t in select tablename from pg_tables where schemaname = 'crm_v2'
  loop
    execute format('alter table crm_v2.%I enable row level security', t.tablename);
  end loop;
  -- views check the caller's permissions instead of the view owner's (Postgres 15+)
  for t in select viewname as tablename from pg_views where schemaname = 'crm_v2'
  loop
    execute format('alter view crm_v2.%I set (security_invoker = on)', t.tablename);
  end loop;
end $$;
