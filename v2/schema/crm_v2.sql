-- =============================================================================
-- crm_v2.sql
-- CRM v2 for Nomadic Closer: a bowtie (Winning by Design) revenue model with a
-- HubSpot style layered funnel and a setter -> closer sales process.
--
-- Layers (see docs/data_model.md):
--   Lifecycle  contact level, derived in v_contact_lifecycle, forward only:
--              prospect > lead > mql > sql > opportunity > customer >
--              onboarding > active > expansion_customer, plus evangelist
--   Lead       setter side, stored on leads + lead_history
--              stages: new > attempting > connected > setter_booked > setter_held
--              status: open, qualified, lost, disqualified, nurture
--   Deal       closer side, stored on deals + deal_history
--              stages: closer_booked > closer_held > contract_signed
--              status: open, won, lost
--   Delivery   enrollments (one per won contract), job_posts, placements,
--              closer_earnings (closer fee accrues until the plan cap)
--   Activities outreach_attempts, appointments, tasks (follow-ups)
--   Money      offers, offer_fee_rules, offer_ladder, contracts, contract_fees,
--              payment_plans, installments, payments, rep_compensation
--
-- What this file contains (in load order):
--   0. Setup: schema, extension, enums, helper functions
--   1. Reference tables (stages, reason codes, channels, offers, fee rules, ladder)
--   2. People (teams, reps, role assignments, contacts)
--   3. Marketing (campaigns, daily ad spend, touchpoints)
--   4. Lead layer (leads, lead_history, owner_assignments)
--   5. Deal layer (deals, deal_history)
--   6. Activities (outreach_attempts, appointments, tasks)
--   7. Money (contracts, contract_fees, payment_plans, installments, payments, rep_compensation)
--   8. Delivery (enrollments, job_posts, placements, closer_earnings)
--   9. Audit (generic append-only change log)
--  10. Functions and triggers
--  11. Seed rows for configuration tables (stages, reasons, channels, the
--      Nomadic Closer offer catalog). No synthetic business data.
--  12. Analytics views
--  13. Row level security (Supabase)
--
-- Conventions
--   * Every timestamp is timestamptz (stored in UTC). Days and months are
--     bucketed in America/New_York through biz_date() and biz_month().
--   * Money is numeric(12,2) in USD.
--   * Surrogate keys are bigint identity columns. Lookup tables use readable
--     text codes as keys (for example reason_code = 'ns_forgot').
--   * Mutable tables have created_at and updated_at. Event tables are
--     append-only.
--   * Stages and statuses of leads and deals only change by inserting a row
--     into lead_history or deal_history. A trigger validates the move and
--     syncs the current values on the parent row.
--   * crm_v2.change_log is a generic before/after audit log of every insert,
--     update and delete on operational tables.
--
-- Safe to run on an empty database. v2 lives in its own schema, crm_v2.
-- =============================================================================

create schema if not exists crm_v2;
create schema if not exists extensions;          -- already exists on Supabase
create extension if not exists btree_gist with schema extensions;  -- for no-overlap rules

comment on schema crm_v2 is
  'CRM v2 for Nomadic Closer: bowtie lifecycle, lead and deal layers, appointments, follow-up tasks, attribution, offers and fee rules, payments, delivery and full change history.';

-- =============================================================================
-- 0. ENUMS AND HELPERS
--    Small, stable value sets are enums. Values that change often are lookup
--    tables instead (stages, reason codes, channels, offers).
-- =============================================================================
create type crm_v2.rep_role            as enum ('setter', 'closer', 'customer_success', 'manager');
create type crm_v2.lead_status         as enum ('open', 'qualified', 'lost', 'disqualified', 'nurture');
create type crm_v2.deal_status         as enum ('open', 'won', 'lost');
create type crm_v2.deal_type           as enum ('new_business', 'upsell', 'cross_sell');
create type crm_v2.appointment_type    as enum ('setter_call', 'closer_call', 'onboarding_call');
create type crm_v2.appointment_status  as enum ('scheduled', 'showed', 'no_show', 'canceled', 'canceled_by_us', 'rescheduled');
create type crm_v2.confirmation_status as enum ('pending', 'confirmed', 'unconfirmed', 'declined');
create type crm_v2.task_type           as enum ('follow_up', 'rebook', 'confirmation', 'onboarding', 'check_in');
create type crm_v2.task_status         as enum ('open', 'completed', 'canceled');
create type crm_v2.comp_type           as enum ('base_pay', 'commission', 'bonus', 'clawback');
create type crm_v2.business_line       as enum ('recruitment', 'operations', 'training');
create type crm_v2.fee_type            as enum ('signing_flat', 'per_job_post', 'per_hire_flat', 'per_hire_percent', 'monthly_recurring');
create type crm_v2.hire_role           as enum ('setter', 'closer', 'csm', 'sales_manager');
create type crm_v2.enrollment_status   as enum ('active', 'paused', 'completed', 'churned');
create type crm_v2.reason_category     as enum (
  'disqualification',      -- the lead or deal does not fit (budget, ICP, spam...)
  'lost',                  -- the contact said no or went silent (not interested)
  'nurture',               -- not now, follow up later
  'stage_regression',      -- a stage moved backwards or a closed record was reopened
  'no_show',
  'cancellation',          -- the contact canceled
  'canceled_by_us',        -- we canceled (mainly: contact did not confirm)
  'reschedule',
  'reassignment',          -- owner changed on a lead or deal
  'discount',
  'payment_failure',
  'refund',
  'chargeback',
  'plan_change',           -- payment plan restructured
  'contract_cancellation', -- signed contract canceled or defaulted
  'clawback',              -- commission taken back from a rep
  'enrollment_pause',
  'enrollment_churn',      -- customer left the program or service
  'placement_end'          -- a placed rep left the customer (may trigger a replacement)
);
create type crm_v2.payment_txn_type    as enum ('charge', 'refund', 'chargeback', 'chargeback_reversal');
create type crm_v2.payment_txn_status  as enum ('pending', 'succeeded', 'failed');
create type crm_v2.contract_status     as enum ('active', 'paid_off', 'canceled', 'defaulted');

-- Business time zone used to bucket timestamps into days and months.
-- One place to change it (America/New_York, see docs/decisions.md).
create function crm_v2.biz_date(ts timestamptz) returns date
language sql immutable parallel safe
as $$ select (ts at time zone 'America/New_York')::date $$;

create function crm_v2.biz_month(ts timestamptz) returns date
language sql immutable parallel safe
as $$ select date_trunc('month', ts at time zone 'America/New_York')::date $$;

comment on function crm_v2.biz_month(timestamptz) is
  'First day of the business month (America/New_York) for a timestamp. All monthly views use it.';

-- Hours between two timestamps, as numeric (null safe). Used by many views.
create function crm_v2.hours_between(a timestamptz, b timestamptz) returns numeric
language sql immutable parallel safe
as $$ select round((extract(epoch from b - a) / 3600)::numeric, 2) $$;

create function crm_v2.days_between(a timestamptz, b timestamptz) returns numeric
language sql immutable parallel safe
as $$ select round((extract(epoch from b - a) / 86400)::numeric, 2) $$;

-- =============================================================================
-- 1. REFERENCE TABLES
-- =============================================================================

-- Stage definitions for the two pipelines. Statuses (open, won, lost...) are
-- NOT stages: they live on leads.status and deals.status.
create table crm_v2.pipeline_stages (
  stage_code           text primary key,
  pipeline             text not null check (pipeline in ('lead', 'deal')),
  stage_order          smallint not null,
  display_name         text not null,
  description          text not null,
  entry_criteria       text not null,
  owner_role           crm_v2.rep_role not null,   -- who is accountable while a record sits here
  default_probability  numeric(4,3) check (default_probability between 0 and 1),  -- deal pipeline only, used until history exists
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now(),
  unique (pipeline, stage_order),
  constraint probability_only_on_deals check (pipeline = 'deal' or default_probability is null)
);
comment on table crm_v2.pipeline_stages is
  'One row per stage of the lead pipeline (setter side) or the deal pipeline (closer side). Grain: stage. Stages only move forward; outcomes are statuses, not stages.';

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

-- What we sell. Prices live in offer_fee_rules because most offers are not a
-- single price (admin fee plus per-hire fees, per job post, monthly...).
create table crm_v2.offers (
  offer_id          bigint generated always as identity primary key,
  offer_code        text not null unique,
  name              text not null,
  business_line     crm_v2.business_line not null,
  customer_type     text not null check (customer_type in ('b2b', 'b2c')),
  first_value_rule  text not null check (first_value_rule in ('first_placement', 'systems_live', 'payment_and_community')),
  -- Decision 2026-12-03: only DFY recruitment has an onboarding call and a
  -- replacement guarantee.
  has_onboarding             boolean not null default false,
  has_replacement_guarantee  boolean not null default false,
  -- Decision 2026-12-12: training programs have a fixed term, then an optional
  -- or automatic $97/month continuation.
  program_days      integer check (program_days > 0),          -- term length; null = no fixed term
  continuation_mode text check (continuation_mode in ('automatic', 'opt_in')),
  description       text,
  is_active         boolean not null default true,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  constraint continuation_needs_term check (continuation_mode is null or program_days is not null)
);
comment on table crm_v2.offers is
  'Products and services sold. Grain: offer. first_value_rule says what counts as the first real result (time to first value). has_onboarding: the offer has an onboarding call within 5 days of the win (CR7). has_replacement_guarantee: placements can be replaced under guarantee. Both are true only for DFY recruitment. program_days = program term (training: $497 = 90 days, $5k = 365 days). continuation_mode = what happens after the term: automatic ($497: $97/month starts on day 91 unless canceled; canceling = churn) or opt_in ($5k: $97/month only if the customer wants; not opting in = completed, not churn).';

-- Pricing: one row per fee an offer can charge.
create table crm_v2.offer_fee_rules (
  fee_rule_id     bigint generated always as identity primary key,
  offer_id        bigint not null references crm_v2.offers,
  fee_code        text not null unique,
  fee_type        crm_v2.fee_type not null,
  hire_role       crm_v2.hire_role,          -- per-hire fees only
  amount          numeric(12,2),             -- flat fees (0 allowed: free job post)
  percent_rate    numeric(6,4),              -- per_hire_percent only, 0.09 = 9% of the placed closer's earnings
  earnings_cap    numeric(12,2),             -- per_hire_percent only: the fee accrues until the closer's cumulative earnings reach this cap
  price_pending   boolean not null default false,  -- true = the fee exists but its price is not known yet (amount stays null)
  starts_after_days integer,                     -- continuation fees: monthly fee that starts only after this many days from the win (the program term)
  description     text not null,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  constraint fee_shape check (
       (fee_type in ('signing_flat', 'per_job_post', 'monthly_recurring')
          and amount >= 0 and not price_pending and hire_role is null and percent_rate is null and earnings_cap is null)
    or (fee_type = 'per_hire_flat'
          and hire_role is not null and percent_rate is null and earnings_cap is null
          and ((amount >= 0 and not price_pending) or (amount is null and price_pending)))
    or (fee_type = 'per_hire_percent'
          and amount is null and not price_pending and hire_role = 'closer'
          and percent_rate > 0 and percent_rate < 1 and earnings_cap > 0)),
  constraint continuation_is_monthly check (starts_after_days is null or (fee_type = 'monthly_recurring' and starts_after_days > 0))
);
create index on crm_v2.offer_fee_rules (offer_id, fee_type);
comment on table crm_v2.offer_fee_rules is
  'Price list. Grain: one fee an offer can charge. signing_flat = charged once at signing; per_job_post = each job post; per_hire_flat = each placement; per_hire_percent = a closer plan: percent_rate of the closer''s earnings as they accrue, until cumulative earnings reach earnings_cap; monthly_recurring = each billing month; with starts_after_days it is a continuation fee (training $97/month after the program term), counted as recurring kept revenue, not expansion. price_pending = price not decided yet (no fee can be charged).';

-- The offer ladder: which purchase after which counts as upsell or cross-sell.
create table crm_v2.offer_ladder (
  from_offer_id    bigint not null references crm_v2.offers,
  to_offer_id      bigint not null references crm_v2.offers,
  expansion_type   crm_v2.deal_type not null check (expansion_type in ('upsell', 'cross_sell')),
  note             text,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  primary key (from_offer_id, to_offer_id),
  constraint ladder_moves check (from_offer_id <> to_offer_id)
);
comment on table crm_v2.offer_ladder is
  'Allowed expansion paths. Grain: from offer x to offer. An upsell or cross-sell deal must follow a row here, starting from an offer the customer already bought. No time window. Training has one upsell ($497 to $5k). There is no path out of training: a student''s company buying recruitment or Ops is new business (decision 2026-12-02).';

-- =============================================================================
-- 2. PEOPLE
-- =============================================================================

create table crm_v2.teams (
  team_id     bigint generated always as identity primary key,
  name        text not null unique,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
comment on table crm_v2.teams is 'Sales and delivery teams. Grain: team. The manager is whoever holds the manager role on the team.';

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
comment on table crm_v2.reps is 'Every internal employee (setters, closers, customer success, managers). Grain: person. Roles live in rep_role_assignments.';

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
  constraint no_overlapping_role exclude using gist (
    rep_id with =, role with =, daterange(valid_from, valid_to, '[)') with &&)
);
create index on crm_v2.rep_role_assignments (team_id, role);
comment on table crm_v2.rep_role_assignments is
  'Which role a rep holds on which team, and when. Grain: rep x role x period. valid_to is exclusive.';

-- People: buyers, B2B decision makers and referral partners. Minimal PII.
create table crm_v2.contacts (
  contact_id    bigint generated always as identity primary key,
  full_name     text not null,
  email         text not null unique,
  phone         text,
  company_name  text,                                -- B2B recruitment buyers
  country_code  char(2),
  timezone      text,                                -- IANA name
  is_partner    boolean not null default false,      -- referral partner who may never buy (can still be an evangelist)
  created_at    timestamptz not null default now(),  -- first time we ever saw this person (prospect entry)
  updated_at    timestamptz not null default now()
);
comment on table crm_v2.contacts is
  'A person. Grain: person. One contact can have several leads (sales cycles) and several deals over time. Lifecycle stage is derived in v_contact_lifecycle, never stored.';

-- =============================================================================
-- 3. MARKETING
-- =============================================================================

create table crm_v2.campaigns (
  campaign_id            bigint generated always as identity primary key,
  channel_code           text not null references crm_v2.marketing_channels,
  platform               text not null,          -- meta, google, youtube, linkedin, newsletter...
  platform_campaign_id   text,
  name                   text not null,
  utm_campaign           text unique,
  business_line          crm_v2.business_line,   -- which side of the business the campaign sells (null = both)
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
  spend_date    date not null,                 -- business date (America/New_York)
  spend_amount  numeric(12,2) not null check (spend_amount >= 0),
  impressions   integer check (impressions >= 0),
  clicks        integer check (clicks >= 0),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  primary key (campaign_id, spend_date)
);
comment on table crm_v2.ad_spend_daily is
  'Spend per campaign per day. Grain: campaign x day. VM0 (reach) and the CAC and ROAS denominators.';

create table crm_v2.touchpoints (
  touchpoint_id           bigint generated always as identity primary key,
  contact_id              bigint not null references crm_v2.contacts,
  touched_at              timestamptz not null,
  touch_type              text not null check (touch_type in
                            ('ad_click', 'page_view', 'content_view', 'newsletter_signup', 'webinar',
                             'email_click', 'form_submit', 'application', 'calendar_booking', 'dm', 'referral')),
  channel_code            text not null references crm_v2.marketing_channels,
  campaign_id             bigint references crm_v2.campaigns,
  referred_by_contact_id  bigint references crm_v2.contacts,   -- who referred them (customer or non-client partner)
  utm_source              text,
  utm_medium              text,
  utm_campaign            text,
  utm_content             text,
  utm_term                text,
  landing_page_url        text,
  referrer_url            text,
  created_at              timestamptz not null default now(),
  constraint referral_has_referrer check ((touch_type = 'referral') = (referred_by_contact_id is not null)),
  constraint no_self_referral     check (referred_by_contact_id is distinct from contact_id)
);
create index on crm_v2.touchpoints (contact_id, touched_at);
create index on crm_v2.touchpoints (campaign_id);
create index on crm_v2.touchpoints (referred_by_contact_id) where referred_by_contact_id is not null;
comment on table crm_v2.touchpoints is
  'Append-only marketing touches. Grain: one interaction by one contact. Hand-raise touches (form_submit, application, calendar_booking, dm, referral) create leads. A referral touch names the referrer, which makes the referrer an evangelist.';
comment on column crm_v2.touchpoints.touch_type is
  'Hand-raise types (count toward MQL): form_submit, application, calendar_booking, dm, referral. Everything else is passive engagement.';

-- =============================================================================
-- 4. LEAD LAYER (setter side)
-- =============================================================================

-- One sales cycle for one contact. A contact who comes back later gets a new lead.
create table crm_v2.leads (
  lead_id               bigint generated always as identity primary key,
  contact_id            bigint not null references crm_v2.contacts,
  business_line         crm_v2.business_line not null,         -- what they raised their hand for
  source_touchpoint_id  bigint not null references crm_v2.touchpoints,  -- the touch that created the lead
  created_at            timestamptz not null,                  -- lifecycle: lead entry
  -- Intel score: 1 to 4 (4 = best fit), set automatically by the enrichment
  -- automation right after the lead is created.
  intel_score           smallint check (intel_score between 1 and 4),
  intel_scored_at       timestamptz,
  -- MQL: hand-raise source touch AND intel_score >= 2. Set automatically by trigger.
  mql_at                timestamptz,
  -- SAL is a timestamp only (no stage): when a setter first worked the lead.
  sales_accepted_at     timestamptz,
  -- Current position. Only changed through lead_history.
  current_stage         text not null default 'new' references crm_v2.pipeline_stages,
  status                crm_v2.lead_status not null default 'open',
  last_changed_at       timestamptz,                           -- time of the latest lead_history row
  nurture_until         date,                                  -- when to re-engage a nurture lead
  -- Set when a training student's company comes in for recruitment or Ops
  -- (decision 2026-12-02). That purchase is NEW BUSINESS, not a cross-sell, and
  -- the buyer (owner or manager) is often a different contact from the student.
  -- Points to the student's training contract, for "sourced from training" reporting.
  sourced_from_contract_id bigint,
  created_row_at        timestamptz not null default now(),
  updated_at            timestamptz not null default now(),
  constraint intel_pair       check ((intel_score is null) = (intel_scored_at is null)),
  constraint intel_after_lead check (intel_scored_at is null or intel_scored_at >= created_at),
  constraint sal_after_lead   check (sales_accepted_at is null or sales_accepted_at >= created_at),
  constraint nurture_date     check (nurture_until is null or status = 'nurture')
);
create index on crm_v2.leads (contact_id, created_at);
create index on crm_v2.leads (status, current_stage);
create index on crm_v2.leads (created_at);
comment on table crm_v2.leads is
  'Setter-side record, one per sales cycle. Grain: contact x cycle. HubSpot equivalent: the Lead object. current_stage and status are synced from lead_history; mql_at is set by trigger.';
comment on column crm_v2.leads.mql_at is
  'Marketing qualified: the source touch is a hand-raise AND intel_score >= 2. Set automatically (greatest of lead creation and scoring time). Never typed by hand.';
comment on column crm_v2.leads.sales_accepted_at is
  'SAL as a timestamp only: the first outbound attempt by a human setter. Used for the speed-to-lead SLA, not a lifecycle stage.';

-- Append-only log of every stage or status change of a lead.
create table crm_v2.lead_history (
  lead_history_id    bigint generated always as identity primary key,
  lead_id            bigint not null references crm_v2.leads,
  changed_at         timestamptz not null,
  from_stage         text references crm_v2.pipeline_stages,
  to_stage           text not null references crm_v2.pipeline_stages,
  from_status        crm_v2.lead_status,
  to_status          crm_v2.lead_status not null,
  changed_by_rep_id  bigint references crm_v2.reps,      -- null = automation
  reason_code        text references crm_v2.reason_codes,
  note               text,
  created_at         timestamptz not null default now(),
  constraint first_row_shape check ((from_stage is null) = (from_status is null))
);
create index on crm_v2.lead_history (lead_id, changed_at);
create index on crm_v2.lead_history (to_status, changed_at);
comment on table crm_v2.lead_history is
  'Append-only. Grain: one change of stage and/or status on a lead. The first row (new, open) is written automatically when the lead is created.';

-- Who owns a lead (setter) or deal (closer), with history.
create table crm_v2.owner_assignments (
  assignment_id   bigint generated always as identity primary key,
  lead_id         bigint references crm_v2.leads,
  deal_id         bigint,                                -- FK added after deals exists
  rep_id          bigint not null references crm_v2.reps,
  assigned_at     timestamptz not null,
  unassigned_at   timestamptz,
  reason_code     text references crm_v2.reason_codes,  -- required when replacing a previous owner
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  constraint one_target     check ((lead_id is null) <> (deal_id is null)),
  constraint assign_dates   check (unassigned_at is null or unassigned_at >= assigned_at)
);
create unique index one_open_lead_owner on crm_v2.owner_assignments (lead_id) where lead_id is not null and unassigned_at is null;
create unique index one_open_deal_owner on crm_v2.owner_assignments (deal_id) where deal_id is not null and unassigned_at is null;
create index on crm_v2.owner_assignments (rep_id, assigned_at);
comment on table crm_v2.owner_assignments is
  'Owner history. Grain: one owner period of a lead (setter) or a deal (closer). One open owner per record.';

-- =============================================================================
-- 5. DEAL LAYER (closer side)
-- =============================================================================

create table crm_v2.deals (
  deal_id              bigint generated always as identity primary key,
  contact_id           bigint not null references crm_v2.contacts,
  lead_id              bigint unique references crm_v2.leads,      -- new_business: the qualified lead it came from
  deal_type            crm_v2.deal_type not null default 'new_business',
  parent_contract_id   bigint,                                     -- upsell / cross_sell: the contract being expanded (FK below)
  offer_id             bigint not null references crm_v2.offers,   -- what is being pitched
  created_at           timestamptz not null,
  current_stage        text not null default 'closer_booked' references crm_v2.pipeline_stages,
  status               crm_v2.deal_status not null default 'open',
  last_changed_at      timestamptz,
  created_row_at       timestamptz not null default now(),
  updated_at           timestamptz not null default now(),
  constraint type_links check (
       (deal_type = 'new_business' and lead_id is not null and parent_contract_id is null)
    or (deal_type in ('upsell', 'cross_sell') and parent_contract_id is not null))
);
create index on crm_v2.deals (contact_id, created_at);
create index on crm_v2.deals (status, current_stage);
create index on crm_v2.deals (parent_contract_id) where parent_contract_id is not null;
comment on table crm_v2.deals is
  'Closer-side record. Grain: one sales opportunity for one offer. new_business deals come from a qualified lead; upsell and cross_sell deals expand an existing contract along offer_ladder.';

alter table crm_v2.owner_assignments
  add constraint owner_assignments_deal_fk foreign key (deal_id) references crm_v2.deals;

create table crm_v2.deal_history (
  deal_history_id    bigint generated always as identity primary key,
  deal_id            bigint not null references crm_v2.deals,
  changed_at         timestamptz not null,
  from_stage         text references crm_v2.pipeline_stages,
  to_stage           text not null references crm_v2.pipeline_stages,
  from_status        crm_v2.deal_status,
  to_status          crm_v2.deal_status not null,
  changed_by_rep_id  bigint references crm_v2.reps,
  reason_code        text references crm_v2.reason_codes,
  note               text,
  created_at         timestamptz not null default now(),
  constraint first_row_shape check ((from_stage is null) = (from_status is null))
);
create index on crm_v2.deal_history (deal_id, changed_at);
create index on crm_v2.deal_history (to_status, changed_at);
comment on table crm_v2.deal_history is
  'Append-only. Grain: one change of stage and/or status on a deal. won_at = changed_at of the row with to_status = won.';

-- =============================================================================
-- 6. ACTIVITIES
-- =============================================================================

create table crm_v2.outreach_attempts (
  attempt_id        bigint generated always as identity primary key,
  lead_id           bigint not null references crm_v2.leads,
  rep_id            bigint references crm_v2.reps,           -- null for automated sequences
  channel           text not null check (channel in ('phone', 'sms', 'whatsapp', 'email', 'dm')),
  direction         text not null check (direction in ('outbound', 'inbound')),
  attempted_at      timestamptz not null,
  connected         boolean not null,                         -- two-way conversation happened
  duration_seconds  integer check (duration_seconds >= 0),
  created_at        timestamptz not null default now()
);
create index on crm_v2.outreach_attempts (lead_id, attempted_at);
create index on crm_v2.outreach_attempts (rep_id, attempted_at);
comment on table crm_v2.outreach_attempts is
  'Append-only setter contact attempts. Grain: one attempt. Feeds speed to lead, SAL (first human outbound) and attempts to connect.';

-- Setter calls (lead), closer calls (deal) and the onboarding call (enrollment).
create table crm_v2.appointments (
  appointment_id                   bigint generated always as identity primary key,
  appointment_type                 crm_v2.appointment_type not null,
  lead_id                          bigint references crm_v2.leads,
  deal_id                          bigint references crm_v2.deals,
  enrollment_id                    bigint,                                    -- FK added after enrollments exists
  host_rep_id                      bigint not null references crm_v2.reps,
  booking_method                   text not null check (booking_method in ('self_scheduled', 'rep_booked')),
  booked_by_rep_id                 bigint references crm_v2.reps,
  booked_at                        timestamptz not null,
  scheduled_start                  timestamptz not null,
  scheduled_end                    timestamptz not null,
  status                           crm_v2.appointment_status not null default 'scheduled',
  actual_start                     timestamptz,
  ended_at                         timestamptz,
  canceled_at                      timestamptz,
  canceled_by                      text check (canceled_by in ('contact', 'rep', 'system')),
  status_reason_code               text references crm_v2.reason_codes,
  confirmation_status              crm_v2.confirmation_status not null default 'pending',
  confirmation_requested_at        timestamptz,
  confirmed_at                     timestamptz,
  confirmation_status_at           timestamptz,
  outcome                          text,
  rescheduled_from_appointment_id  bigint unique references crm_v2.appointments,
  created_at                       timestamptz not null default now(),
  updated_at                       timestamptz not null default now(),
  constraint one_parent check (
       (appointment_type = 'setter_call'     and lead_id is not null and deal_id is null and enrollment_id is null)
    or (appointment_type = 'closer_call'     and deal_id is not null and lead_id is null and enrollment_id is null)
    or (appointment_type = 'onboarding_call' and enrollment_id is not null and lead_id is null and deal_id is null)),
  constraint outcome_by_type check (
       outcome is null
    or (appointment_type = 'setter_call' and outcome in ('qualified', 'disqualified', 'not_interested', 'nurture', 'follow_up'))
    or (appointment_type = 'closer_call' and outcome in ('won', 'follow_up', 'not_interested', 'disqualified', 'nurture'))
    or (appointment_type = 'onboarding_call' and outcome in ('completed', 'incomplete'))),
  constraint slot_order          check (scheduled_end > scheduled_start),
  constraint booked_before_slot  check (booked_at <= scheduled_start),
  constraint rep_booked_has_rep  check (booking_method = 'self_scheduled' or booked_by_rep_id is not null),
  constraint showed_has_start    check ((status = 'showed') = (actual_start is not null)),
  constraint outcome_only_if_showed check (outcome is null or status = 'showed'),
  constraint end_after_start     check (ended_at is null or (actual_start is not null and ended_at >= actual_start)),
  constraint cancel_fields       check ((status in ('canceled', 'canceled_by_us', 'rescheduled')) = (canceled_at is not null and canceled_by is not null)),
  constraint canceled_means_contact check (status <> 'canceled' or canceled_by = 'contact'),
  constraint canceled_by_us_means_us check (status <> 'canceled_by_us' or canceled_by in ('rep', 'system')),
  constraint cancel_after_booking check (canceled_at is null or canceled_at >= booked_at),
  constraint reason_when_missed  check (status not in ('no_show', 'canceled', 'canceled_by_us', 'rescheduled') or status_reason_code is not null),
  constraint confirmed_has_date  check ((confirmation_status = 'confirmed') = (confirmed_at is not null)),
  constraint confirmation_resolved_time check ((confirmation_status = 'pending') = (confirmation_status_at is null)),
  constraint unconfirmed_was_asked check (confirmation_status not in ('unconfirmed', 'declined') or confirmation_requested_at is not null),
  constraint confirmation_order  check (
        (confirmation_requested_at is null or confirmation_requested_at >= booked_at)
    and (confirmed_at is null or (confirmed_at >= booked_at and confirmed_at <= scheduled_end)))
);
create index on crm_v2.appointments (lead_id, scheduled_start) where lead_id is not null;
create index on crm_v2.appointments (deal_id, scheduled_start) where deal_id is not null;
create index on crm_v2.appointments (host_rep_id, scheduled_start);
create index on crm_v2.appointments (booked_by_rep_id) where booked_by_rep_id is not null;
create index on crm_v2.appointments (status, scheduled_start);
create index on crm_v2.appointments (confirmation_status, scheduled_start);
-- "a single onboarding call": one original booking per enrollment (reschedules chain from it)
create unique index one_onboarding_booking on crm_v2.appointments (enrollment_id)
  where appointment_type = 'onboarding_call' and rescheduled_from_appointment_id is null;
comment on table crm_v2.appointments is
  'One booked call slot. Grain: booking. setter_call belongs to a lead, closer_call to a deal, onboarding_call to an enrollment. A reschedule closes the old row (status rescheduled) and creates a new row pointing back via rescheduled_from_appointment_id.';
comment on column crm_v2.appointments.status is
  'scheduled = not happened yet; showed = call held; no_show = contact did not attend and did not cancel (late cancels are cancels, not no-shows); canceled = the contact canceled; canceled_by_us = we canceled, mainly because the contact did not confirm; rescheduled = slot moved to a new row.';
comment on column crm_v2.appointments.outcome is
  'Result of a held call. Closer call: won, follow_up (awaiting decision), not_interested, disqualified, nurture. A held closer call that is not disqualified or not_interested makes the contact an opportunity (lifecycle).';

-- Follow-ups and other to-dos. Follow-up is an activity, not a stage.
create table crm_v2.tasks (
  task_id            bigint generated always as identity primary key,
  task_type          crm_v2.task_type not null,
  lead_id            bigint references crm_v2.leads,
  deal_id            bigint references crm_v2.deals,
  owner_rep_id       bigint not null references crm_v2.reps,
  created_at         timestamptz not null,
  due_at             timestamptz not null,
  status             crm_v2.task_status not null default 'open',
  completed_at       timestamptz,
  canceled_at        timestamptz,
  channel            text check (channel in ('phone', 'sms', 'whatsapp', 'email', 'dm', 'video_call')),
  result             text check (result in ('reached', 'no_answer', 'decision_won', 'decision_lost', 'rescheduled_decision', 'booked_call')),
  note               text,
  created_row_at     timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  constraint one_target      check ((lead_id is null) <> (deal_id is null)),
  constraint due_after_create check (due_at >= created_at),
  constraint completion_fields check (
       (status = 'open'      and completed_at is null and canceled_at is null)
    or (status = 'completed' and completed_at is not null and completed_at >= created_at and canceled_at is null)
    or (status = 'canceled'  and canceled_at is not null and completed_at is null)),
  constraint result_when_done check (result is null or status = 'completed')
);
create index on crm_v2.tasks (deal_id, due_at) where deal_id is not null;
create index on crm_v2.tasks (lead_id, due_at) where lead_id is not null;
create index on crm_v2.tasks (owner_rep_id, status, due_at);
comment on table crm_v2.tasks is
  'Follow-ups and to-dos on a lead or a deal. Grain: one task. On time = completed_at <= due_at. Feeds follow-up effectiveness.';

-- =============================================================================
-- 7. MONEY
-- =============================================================================

-- A signed agreement for one deal. Prices are not here: every amount owed is a
-- contract_fees row priced from offer_fee_rules.
create table crm_v2.contracts (
  contract_id            bigint generated always as identity primary key,
  deal_id                bigint not null unique references crm_v2.deals,
  offer_id               bigint not null references crm_v2.offers,
  closer_rep_id          bigint not null references crm_v2.reps,   -- frozen credit for the sale
  signed_at              timestamptz not null,
  status                 crm_v2.contract_status not null default 'active',
  status_changed_at      timestamptz,
  status_reason_code     text references crm_v2.reason_codes,
  created_at             timestamptz not null default now(),
  updated_at             timestamptz not null default now(),
  constraint ended_needs_reason check (status not in ('canceled', 'defaulted')
                                       or (status_changed_at is not null and status_reason_code is not null))
);
create index on crm_v2.contracts (signed_at);
create index on crm_v2.contracts (offer_id);
comment on table crm_v2.contracts is
  'The agreement signed on a deal. Grain: deal. Signing value = sum of contract_fees incurred at or before signed_at.';

alter table crm_v2.deals
  add constraint deals_parent_contract_fk foreign key (parent_contract_id) references crm_v2.contracts;
alter table crm_v2.leads
  add constraint leads_sourced_from_contract_fk foreign key (sourced_from_contract_id) references crm_v2.contracts;

-- Everything a customer owes, priced by a fee rule.
create table crm_v2.contract_fees (
  contract_fee_id       bigint generated always as identity primary key,
  contract_id           bigint not null references crm_v2.contracts,
  fee_rule_id           bigint not null references crm_v2.offer_fee_rules,
  incurred_at           timestamptz not null,       -- when the fee became owed
  job_post_id           bigint unique,              -- per_job_post fees (FK below)
  placement_id          bigint,                     -- per_hire fees (FK below)
  closer_earning_id     bigint unique,              -- per_hire_percent fees: the earnings report that accrued it (FK below)
  billing_month         date,                       -- monthly_recurring fees: first day of the billed month
  list_amount           numeric(12,2) not null check (list_amount >= 0),   -- checked against the fee rule
  discount_amount       numeric(12,2) not null default 0 check (discount_amount >= 0),
  discount_reason_code  text references crm_v2.reason_codes,
  amount                numeric(12,2) generated always as (list_amount - discount_amount) stored,
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now(),
  constraint discount_le_list      check (discount_amount <= list_amount),
  constraint discount_needs_reason check (discount_amount = 0 or discount_reason_code is not null),
  constraint billing_month_is_first check (billing_month is null or extract(day from billing_month) = 1),
  unique (contract_id, billing_month)
);
create index on crm_v2.contract_fees (contract_id, incurred_at);
-- a flat hire fee is charged once per placement; closer % fees accrue once per earnings report
create unique index one_flat_fee_per_placement on crm_v2.contract_fees (placement_id)
  where placement_id is not null and closer_earning_id is null;
comment on table crm_v2.contract_fees is
  'What the customer owes. Grain: one fee (signing fee, job post, hire, or billing month). Fees incurred at signing = committed revenue. Later hires and job posts = usage expansion. Later monthly fees (Ops months 2+, training $97 continuation) = retained recurring revenue, not expansion (decision 2026-12-12).';

-- How the signing value is paid. Restructuring creates a new version.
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
  'Payment schedule versions for the signing value of a contract. Grain: contract x version. Fees incurred after signing are paid directly against the fee (payments.contract_fee_id).';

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
  'Scheduled amounts due. Grain: plan version x installment number. Paid/overdue status is derived in v_installment_status.';

-- Money movement ledger.
create table crm_v2.payments (
  payment_id          bigint generated always as identity primary key,
  contract_id         bigint not null references crm_v2.contracts,
  installment_id      bigint references crm_v2.installments,     -- charge for the signing value
  contract_fee_id     bigint references crm_v2.contract_fees,    -- charge for a later fee (hire, job post, month)
  parent_payment_id   bigint references crm_v2.payments,         -- refunds and chargebacks point at the charge
  txn_type            crm_v2.payment_txn_type not null,
  status              crm_v2.payment_txn_status not null default 'pending',
  amount              numeric(12,2) not null check (amount > 0),
  attempted_at        timestamptz not null,
  resolved_at         timestamptz,
  processor           text not null default 'stripe',
  processor_txn_id    text unique,
  reason_code         text references crm_v2.reason_codes,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  constraint resolved_when_final   check ((status = 'pending') = (resolved_at is null)),
  constraint resolved_after_try    check (resolved_at is null or resolved_at >= attempted_at),
  constraint parent_rules          check ((txn_type = 'charge') = (parent_payment_id is null)),
  constraint target_on_charge      check ((installment_id is null and contract_fee_id is null) or txn_type = 'charge'),
  constraint one_target            check (installment_id is null or contract_fee_id is null),
  constraint reason_rules          check (
       (txn_type = 'charge' and (status <> 'failed' or reason_code is not null))
    or (txn_type in ('refund', 'chargeback') and reason_code is not null)
    or (txn_type = 'chargeback_reversal'))
);
create index on crm_v2.payments (contract_id, attempted_at);
create index on crm_v2.payments (installment_id) where installment_id is not null;
create index on crm_v2.payments (contract_fee_id) where contract_fee_id is not null;
create index on crm_v2.payments (parent_payment_id) where parent_payment_id is not null;
create index on crm_v2.payments (status, resolved_at);
comment on table crm_v2.payments is
  'Money ledger. Grain: one transaction attempt. Only succeeded rows move cash: charge and chargeback_reversal add, refund and chargeback subtract.';

create table crm_v2.rep_compensation (
  comp_id        bigint generated always as identity primary key,
  rep_id         bigint not null references crm_v2.reps,
  comp_type      crm_v2.comp_type not null,
  amount         numeric(12,2) not null check (amount > 0),   -- always positive; clawback subtracts
  period_start   date,
  period_end     date,                                 -- exclusive
  contract_id    bigint references crm_v2.contracts,
  payment_id     bigint references crm_v2.payments,
  earned_at      timestamptz not null,
  paid_at        timestamptz,
  reason_code    text references crm_v2.reason_codes,
  note           text,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  constraint comp_period_order    check (period_end is null or (period_start is not null and period_end > period_start)),
  constraint base_pay_has_period  check (comp_type <> 'base_pay' or (period_start is not null and period_end is not null and contract_id is null)),
  constraint commission_has_sale  check (comp_type not in ('commission', 'clawback') or contract_id is not null),
  constraint payment_only_on_commission check (payment_id is null or comp_type in ('commission', 'clawback')),
  constraint clawback_has_reason  check (comp_type <> 'clawback' or reason_code is not null),
  constraint paid_after_earned    check (paid_at is null or paid_at >= earned_at)
);
create index on crm_v2.rep_compensation (rep_id, earned_at);
create index on crm_v2.rep_compensation (contract_id) where contract_id is not null;
comment on table crm_v2.rep_compensation is
  'Pay earned by reps. Grain: one pay item (base pay period, commission, bonus or clawback). Feeds fully loaded CAC.';

-- =============================================================================
-- 8. DELIVERY (right side of the bowtie)
-- =============================================================================

-- One per won contract. Created automatically when the deal is won.
create table crm_v2.enrollments (
  enrollment_id          bigint generated always as identity primary key,
  contract_id            bigint not null unique references crm_v2.contracts,
  contact_id             bigint not null references crm_v2.contacts,
  offer_id               bigint not null references crm_v2.offers,
  started_at             timestamptz not null,       -- = won_at (lifecycle: customer and onboarding entry)
  program_ends_at        timestamptz,                -- training: started_at + offers.program_days (set by trigger, fixed)
  community_joined_at    timestamptz,                -- training offers: joined the community (first value with first payment)
  systems_live_at        timestamptz,                -- Ops systems: the day the systems go live (first value)
  status                 crm_v2.enrollment_status not null default 'active',
  status_changed_at      timestamptz,
  status_reason_code     text references crm_v2.reason_codes,
  completed_at           timestamptz,
  created_at             timestamptz not null default now(),
  updated_at             timestamptz not null default now(),
  constraint community_after_start check (community_joined_at is null or community_joined_at >= started_at - interval '1 day'),
  constraint status_fields check (
       (status = 'active')
    or (status = 'completed' and completed_at is not null)
    or (status in ('paused', 'churned') and status_changed_at is not null and status_reason_code is not null))
);
create index on crm_v2.enrollments (contact_id);
create index on crm_v2.enrollments (status);
comment on table crm_v2.enrollments is
  'Delivery record for a won contract. Grain: contract. First value: recruitment = first placement; training = first cleared payment plus community join; Ops systems = systems live. Onboarding call: DFY recruitment only, held within 5 days of the win (started_at = won timestamp). program_ends_at = end of the training term; continuation months are contract_fees of the continuation rule.';

alter table crm_v2.appointments
  add constraint appointments_enrollment_fk foreign key (enrollment_id) references crm_v2.enrollments;
create index on crm_v2.appointments (enrollment_id) where enrollment_id is not null;

-- Job posts published for a recruitment customer.
create table crm_v2.job_posts (
  job_post_id    bigint generated always as identity primary key,
  contract_id    bigint not null references crm_v2.contracts,
  hire_role      crm_v2.hire_role not null,
  title          text not null,
  published_at   timestamptz not null,
  closed_at      timestamptz,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  constraint post_dates check (closed_at is null or closed_at >= published_at)
);
create index on crm_v2.job_posts (contract_id, published_at);
comment on table crm_v2.job_posts is
  'Recruitment job posts. Grain: one post. Free and DIY offers charge per post (free = $0); DFY posts are covered by the per-hire fees.';

-- A rep (setter, closer, CSM or sales manager) placed with a recruitment customer.
create table crm_v2.placements (
  placement_id            bigint generated always as identity primary key,
  contract_id             bigint not null references crm_v2.contracts,
  job_post_id             bigint references crm_v2.job_posts,
  hire_role               crm_v2.hire_role not null,
  candidate_name          text not null,
  fee_rule_id             bigint references crm_v2.offer_fee_rules,   -- closers on DFY: the % plan chosen (9% to $100k or 3% to $300k)
  placed_at               timestamptz not null,                       -- first value for recruitment offers
  replaces_placement_id   bigint unique references crm_v2.placements, -- set when this hire replaces one under guarantee
  root_placement_id       bigint not null,                            -- first placement of the replacement chain (set by trigger)
  completed_at            timestamptz,                                -- closers: when cumulative earnings reached the plan cap (set by trigger)
  ended_at                timestamptz,                                -- the placed rep left the customer
  end_reason_code         text references crm_v2.reason_codes,
  created_at              timestamptz not null default now(),
  updated_at              timestamptz not null default now(),
  constraint completed_only_closers check (completed_at is null or hire_role = 'closer'),
  constraint completed_after_placed check (completed_at is null or completed_at >= placed_at),
  constraint ended_has_reason       check ((ended_at is null) = (end_reason_code is null)),
  constraint ended_after_placed     check (ended_at is null or ended_at >= placed_at),
  constraint plan_only_closers      check (fee_rule_id is null or hire_role = 'closer')
);
create index on crm_v2.placements (contract_id, placed_at);
create index on crm_v2.placements (root_placement_id);
comment on table crm_v2.placements is
  'Hires made for a recruitment customer. Grain: one placed rep. First placement = time to first value. Replacement guarantee (DFY recruitment only; free and DIY have none): setters, CSMs and sales managers 30 days from placed_at; closers until the placement is completed (earnings reached the cap). A replacement points to the placement it replaces and pays no new hire fee.';

-- Closer earnings, reported as they accrue. Each report accrues the % fee
-- until cumulative earnings (across the replacement chain) reach the plan cap.
create table crm_v2.closer_earnings (
  closer_earning_id     bigint generated always as identity primary key,
  placement_id          bigint not null references crm_v2.placements,
  earned_at             timestamptz not null,             -- when the closer earned it (commission paid date)
  amount                numeric(12,2) not null check (amount > 0),
  counted_amount        numeric(12,2) not null default 0, -- part of amount that counts toward the cap (set by trigger)
  cumulative_counted    numeric(12,2) not null default 0, -- counted earnings of the chain after this row (set by trigger)
  accrued_fee           numeric(12,2) not null default 0, -- fee accrued by this row (set by trigger)
  source                text,                             -- how we learned it (customer report, payroll export...)
  created_at            timestamptz not null default now()
);
create index on crm_v2.closer_earnings (placement_id, earned_at);
comment on table crm_v2.closer_earnings is
  'Append-only. Grain: one earnings report for a placed closer. The trigger computes the part counted toward the cap, the fee accrued (a contract_fees row is created automatically) and completes the placement when the cap is reached.';

alter table crm_v2.contract_fees
  add constraint contract_fees_job_post_fk  foreign key (job_post_id)  references crm_v2.job_posts,
  add constraint contract_fees_placement_fk foreign key (placement_id) references crm_v2.placements,
  add constraint contract_fees_earning_fk   foreign key (closer_earning_id) references crm_v2.closer_earnings;

-- =============================================================================
-- 9. AUDIT
-- =============================================================================

create table crm_v2.change_log (
  change_id       bigint generated always as identity primary key,
  table_name      text not null,
  record_id       text not null,
  operation       text not null check (operation in ('INSERT', 'UPDATE', 'DELETE')),
  changed_at      timestamptz not null,
  actor           text not null,           -- set per session: select set_config('crm_v2.actor', 'rep:12', true)
  changed_fields  text[],
  old_row         jsonb,
  new_row         jsonb
);
create index on crm_v2.change_log (table_name, record_id, changed_at);
create index on crm_v2.change_log (changed_at);
comment on table crm_v2.change_log is
  'Generic append-only audit log. Grain: one row change. Filled by triggers on every operational table.';

-- =============================================================================
-- 10. FUNCTIONS AND TRIGGERS
-- =============================================================================

-- 10a. updated_at: set to now() unless the writer set it explicitly
--      (lets a synthetic-data loader backfill realistic historical timestamps).
create function crm_v2.trg_set_updated_at() returns trigger
language plpgsql as $$
begin
  if new.updated_at is not distinct from old.updated_at then
    new.updated_at := now();
  end if;
  return new;
end $$;

-- 10b. Append-only guard for event tables.
create function crm_v2.trg_append_only() returns trigger
language plpgsql as $$
begin
  raise exception '% is append-only: % is not allowed. Insert a correcting row instead.', tg_table_name, tg_op;
end $$;

-- 10c. Reason category checks.
create function crm_v2.assert_reason(p_code text, p_expected crm_v2.reason_category[], p_context text)
returns void language plpgsql as $$
declare v_cat crm_v2.reason_category;
begin
  if p_code is null then return; end if;
  select category into v_cat from crm_v2.reason_codes where reason_code = p_code;
  if v_cat is null or not (v_cat = any (p_expected)) then
    raise exception '%: reason % has category %, expected one of %', p_context, p_code, v_cat, p_expected;
  end if;
end $$;

create function crm_v2.require_reason(p_code text, p_expected crm_v2.reason_category[], p_context text)
returns void language plpgsql as $$
begin
  if p_code is null then
    raise exception '%: a reason of category % is required', p_context, p_expected;
  end if;
  perform crm_v2.assert_reason(p_code, p_expected, p_context);
end $$;

-- 10d. Business rules as functions (used by triggers, views and DQ checks).

-- Hand-raise touch types (count toward MQL).
create function crm_v2.is_hand_raise(p_touch_type text) returns boolean
language sql immutable as $$
  select p_touch_type in ('form_submit', 'application', 'calendar_booking', 'dm', 'referral')
$$;

-- Skip-setter rule (decision 5): eligible source AND intel score 3 or 4 by time p_at.
create function crm_v2.can_skip_setter(p_lead_id bigint, p_at timestamptz)
returns boolean language sql stable as $$
  select exists (
    select 1
      from crm_v2.leads l
      join crm_v2.touchpoints t on t.touchpoint_id = l.source_touchpoint_id
     where l.lead_id = p_lead_id
       and l.intel_score in (3, 4)
       and l.intel_scored_at <= p_at
       and (   (t.channel_code = 'organic_search' and t.touch_type = 'calendar_booking')
            or t.channel_code in ('linkedin_inbound', 'referral')))
$$;
comment on function crm_v2.can_skip_setter(bigint, timestamptz) is
  'True if the lead may be qualified without a held setter call at time p_at: source is an organic search website booking, LinkedIn inbound or a referral, AND intel score is 3 or 4.';

-- Signing value of a contract: fees incurred at or before signing.
create function crm_v2.contract_signing_value(p_contract_id bigint)
returns numeric language sql stable as $$
  select coalesce(sum(f.amount), 0)
    from crm_v2.contract_fees f
    join crm_v2.contracts k on k.contract_id = f.contract_id
   where f.contract_id = p_contract_id and f.incurred_at <= k.signed_at
$$;

-- List price of what is due at signing for an offer (used to value open deals).
create function crm_v2.offer_signing_price(p_offer_id bigint)
returns numeric language sql stable as $$
  select coalesce(sum(amount), 0)
    from crm_v2.offer_fee_rules
   where offer_id = p_offer_id and fee_type in ('signing_flat', 'per_job_post', 'monthly_recurring')
     and starts_after_days is null   -- continuation fees are not due at signing
$$;

-- 10e. LEADS
-- MQL is computed, never typed: hand-raise source touch AND intel_score >= 2.
-- Once set it stays (lifecycle is forward only).
create function crm_v2.trg_leads_before() returns trigger
language plpgsql as $$
declare
  v_touch crm_v2.touchpoints%rowtype;
begin
  select * into v_touch from crm_v2.touchpoints where touchpoint_id = new.source_touchpoint_id;
  if v_touch.contact_id <> new.contact_id or v_touch.touched_at > new.created_at then
    raise exception 'leads.source_touchpoint_id must be a touch by the same contact at or before the lead was created';
  end if;

  if tg_op = 'INSERT' then
    if new.current_stage <> 'new' or new.status <> 'open' then
      raise exception 'a lead starts in stage new with status open';
    end if;
    new.last_changed_at := new.created_at;
  else
    if new.sourced_from_contract_id is distinct from old.sourced_from_contract_id then
      raise exception 'leads.sourced_from_contract_id is fixed after creation';
    end if;
    if (new.current_stage, new.status, new.last_changed_at) is distinct from (old.current_stage, old.status, old.last_changed_at)
       and coalesce(current_setting('crm_v2.history_sync', true), 'off') <> 'on' then
      raise exception 'change lead stage or status by inserting into crm_v2.lead_history, not by updating leads';
    end if;
  end if;

  if tg_op = 'INSERT' and new.sourced_from_contract_id is not null then
    if new.business_line = 'training' then
      raise exception 'sourced_from_contract_id is for company leads (recruitment or operations), not training leads';
    end if;
    if not exists (select 1 from crm_v2.contracts k
                     join crm_v2.offers o on o.offer_id = k.offer_id
                    where k.contract_id = new.sourced_from_contract_id
                      and o.business_line = 'training' and k.signed_at <= new.created_at) then
      raise exception 'sourced_from_contract_id must be a training contract signed before the lead was created';
    end if;
  end if;

  if tg_op = 'UPDATE' and old.mql_at is not null then
    new.mql_at := old.mql_at;
  elsif crm_v2.is_hand_raise(v_touch.touch_type) and new.intel_score >= 2 then
    new.mql_at := greatest(new.created_at, new.intel_scored_at);
  else
    new.mql_at := null;
  end if;
  return new;
end $$;

create function crm_v2.trg_leads_after_insert() returns trigger
language plpgsql as $$
begin
  insert into crm_v2.lead_history (lead_id, changed_at, from_stage, to_stage, from_status, to_status)
  values (new.lead_id, new.created_at, null, 'new', null, 'open');
  return null;
end $$;

-- lead_history rules:
--   * first row: (null, null) -> (new, open), written by the leads insert trigger
--   * every later row starts from the current stage and status, and time never goes backwards
--   * stages only move forward; moving back needs a stage_regression reason
--   * stage changes only while the lead is open (or in the same row that reopens it)
--   * reaching setter_held needs a held setter call
--   * qualified needs stage setter_held, OR the skip-setter rule
--   * lost / disqualified / nurture need a reason of that category
--   * qualified, lost and disqualified are closed: only a reopen (to open, with a
--     stage_regression reason) can follow; nurture can go to any status
create function crm_v2.trg_lead_history_before() returns trigger
language plpgsql as $$
declare
  v_lead  crm_v2.leads%rowtype;
  v_from  crm_v2.pipeline_stages%rowtype;
  v_to    crm_v2.pipeline_stages%rowtype;
begin
  select * into v_lead from crm_v2.leads where lead_id = new.lead_id for update;
  select * into v_to from crm_v2.pipeline_stages where stage_code = new.to_stage;
  if v_to.pipeline <> 'lead' then
    raise exception 'stage % is not a lead stage', new.to_stage;
  end if;

  if new.from_stage is null then
    if exists (select 1 from crm_v2.lead_history where lead_id = new.lead_id) then
      raise exception 'lead % already has history; from_stage and from_status are required', new.lead_id;
    end if;
    return new;
  end if;

  if new.from_stage <> v_lead.current_stage or new.from_status <> v_lead.status then
    raise exception 'lead % is in (%, %), not (%, %)', new.lead_id, v_lead.current_stage, v_lead.status, new.from_stage, new.from_status;
  end if;
  if new.changed_at < v_lead.last_changed_at then
    raise exception 'lead_history.changed_at (%) is before the previous change (%)', new.changed_at, v_lead.last_changed_at;
  end if;
  if new.to_stage = new.from_stage and new.to_status = new.from_status then
    raise exception 'lead_history row changes nothing';
  end if;

  -- status rules
  if new.to_status <> new.from_status then
    if new.from_status in ('qualified', 'lost', 'disqualified') and new.to_status <> 'open' then
      raise exception 'lead % is closed (%); reopen it first', new.lead_id, new.from_status;
    end if;
    case new.to_status
      when 'lost'         then perform crm_v2.require_reason(new.reason_code, '{lost}', 'lead lost');
      when 'disqualified' then perform crm_v2.require_reason(new.reason_code, '{disqualification}', 'lead disqualified');
      when 'nurture'      then perform crm_v2.require_reason(new.reason_code, '{nurture}', 'lead nurture');
      when 'open'         then perform crm_v2.require_reason(new.reason_code, '{stage_regression}', 'lead reopened');
      when 'qualified'    then
        if new.to_stage <> 'setter_held' and not crm_v2.can_skip_setter(new.lead_id, new.changed_at) then
          raise exception 'lead % cannot be qualified without a held setter call (skip-setter rule not met)', new.lead_id;
        end if;
        perform crm_v2.assert_reason(new.reason_code, '{}', 'lead qualified (no reason expected)');
    end case;
  end if;

  -- stage rules
  if new.to_stage <> new.from_stage then
    if new.from_status <> 'open' and new.to_status <> 'open' then
      raise exception 'lead % is not open; its stage cannot change', new.lead_id;
    end if;
    select * into v_from from crm_v2.pipeline_stages where stage_code = new.from_stage;
    if v_to.stage_order < v_from.stage_order and new.to_status = new.from_status then
      perform crm_v2.require_reason(new.reason_code, '{stage_regression}', 'lead stage moved backwards');
    end if;
    if new.to_stage = 'setter_held' and not exists (
         select 1 from crm_v2.appointments
          where lead_id = new.lead_id and appointment_type = 'setter_call'
            and status = 'showed' and actual_start <= new.changed_at) then
      raise exception 'lead % has no held setter call at %', new.lead_id, new.changed_at;
    end if;
  end if;

  perform set_config('crm_v2.history_sync', 'on', true);
  update crm_v2.leads
     set current_stage = new.to_stage, status = new.to_status, last_changed_at = new.changed_at,
         nurture_until = case when new.to_status = 'nurture' then nurture_until end
   where lead_id = new.lead_id;
  perform set_config('crm_v2.history_sync', 'off', true);
  return new;
end $$;

-- SAL timestamp: first outbound attempt by a human setter.
create function crm_v2.trg_outreach_after_insert() returns trigger
language plpgsql as $$
begin
  if new.rep_id is not null and new.direction = 'outbound' then
    update crm_v2.leads
       set sales_accepted_at = new.attempted_at
     where lead_id = new.lead_id
       and (sales_accepted_at is null or sales_accepted_at > new.attempted_at);
  end if;
  return null;
end $$;

-- 10f. DEALS
create function crm_v2.trg_deals_before() returns trigger
language plpgsql as $$
declare
  v_lead      crm_v2.leads%rowtype;
  v_parent    record;
  v_qualified timestamptz;
begin
  if tg_op = 'UPDATE' then
    if (new.current_stage, new.status, new.last_changed_at) is distinct from (old.current_stage, old.status, old.last_changed_at)
       and coalesce(current_setting('crm_v2.history_sync', true), 'off') <> 'on' then
      raise exception 'change deal stage or status by inserting into crm_v2.deal_history, not by updating deals';
    end if;
    if (new.deal_type, new.lead_id, new.parent_contract_id, new.contact_id) is distinct from
       (old.deal_type, old.lead_id, old.parent_contract_id, old.contact_id) then
      raise exception 'deal type, lead, parent contract and contact are fixed after creation';
    end if;
    return new;
  end if;

  if new.current_stage <> 'closer_booked' or new.status <> 'open' then
    raise exception 'a deal starts in stage closer_booked with status open';
  end if;
  new.last_changed_at := new.created_at;

  if new.deal_type = 'new_business' then
    select * into v_lead from crm_v2.leads where lead_id = new.lead_id;
    select min(changed_at) into v_qualified from crm_v2.lead_history
     where lead_id = new.lead_id and to_status = 'qualified';
    if v_lead.status <> 'qualified' or v_qualified > new.created_at then
      raise exception 'a new_business deal needs a qualified lead (lead % is %)', new.lead_id, v_lead.status;
    end if;
    if v_lead.contact_id <> new.contact_id then
      raise exception 'deal contact must match the lead contact';
    end if;
  else
    select k.signed_at, k.offer_id, d.contact_id, d.status as parent_deal_status into v_parent
      from crm_v2.contracts k join crm_v2.deals d on d.deal_id = k.deal_id
     where k.contract_id = new.parent_contract_id;
    if v_parent.contact_id <> new.contact_id then
      raise exception 'an expansion deal must belong to the same contact as its parent contract';
    end if;
    -- Decision 2026-12-02: a training student's company buying recruitment or
    -- Ops is new business (new lead, often a different buyer), never expansion.
    if (select business_line from crm_v2.offers where offer_id = v_parent.offer_id) = 'training'
       and (select business_line from crm_v2.offers where offer_id = new.offer_id) <> 'training' then
      raise exception 'a training customer''s company buying recruitment or Ops is new business: create a lead (sourced_from_contract_id = %) and a new_business deal', new.parent_contract_id;
    end if;
    if v_parent.parent_deal_status <> 'won' or v_parent.signed_at > new.created_at then
      raise exception 'an expansion deal needs a won parent contract signed before the deal is created';
    end if;
    if not exists (select 1 from crm_v2.offer_ladder
                    where from_offer_id = v_parent.offer_id and to_offer_id = new.offer_id
                      and expansion_type = new.deal_type) then
      raise exception 'offer % after offer % is not a % on the offer ladder', new.offer_id, v_parent.offer_id, new.deal_type;
    end if;
    if new.lead_id is not null then
      select * into v_lead from crm_v2.leads where lead_id = new.lead_id;
      if v_lead.contact_id <> new.contact_id then
        raise exception 'deal contact must match the lead contact';
      end if;
    end if;
  end if;
  return new;
end $$;

create function crm_v2.trg_deals_after_insert() returns trigger
language plpgsql as $$
begin
  insert into crm_v2.deal_history (deal_id, changed_at, from_stage, to_stage, from_status, to_status)
  values (new.deal_id, new.created_at, null, 'closer_booked', null, 'open');
  return null;
end $$;

-- deal_history rules:
--   * same shape rules as lead_history (current state, time order, forward only)
--   * closer_held needs a held closer call; contract_signed needs a signed contract
--   * won (decision 1) needs stage contract_signed, signing fees recorded, and a
--     succeeded charge at or before the change (no charge needed when the
--     signing value is $0, for example the free job post)
--   * lost needs a lost or disqualification reason; reopen needs stage_regression
--   * winning creates the enrollment (right side of the bowtie)
create function crm_v2.trg_deal_history_before() returns trigger
language plpgsql as $$
declare
  v_deal      crm_v2.deals%rowtype;
  v_from      crm_v2.pipeline_stages%rowtype;
  v_to        crm_v2.pipeline_stages%rowtype;
  v_contract  crm_v2.contracts%rowtype;
begin
  select * into v_deal from crm_v2.deals where deal_id = new.deal_id for update;
  select * into v_to from crm_v2.pipeline_stages where stage_code = new.to_stage;
  if v_to.pipeline <> 'deal' then
    raise exception 'stage % is not a deal stage', new.to_stage;
  end if;

  if new.from_stage is null then
    if exists (select 1 from crm_v2.deal_history where deal_id = new.deal_id) then
      raise exception 'deal % already has history; from_stage and from_status are required', new.deal_id;
    end if;
    return new;
  end if;

  if new.from_stage <> v_deal.current_stage or new.from_status <> v_deal.status then
    raise exception 'deal % is in (%, %), not (%, %)', new.deal_id, v_deal.current_stage, v_deal.status, new.from_stage, new.from_status;
  end if;
  if new.changed_at < v_deal.last_changed_at then
    raise exception 'deal_history.changed_at (%) is before the previous change (%)', new.changed_at, v_deal.last_changed_at;
  end if;
  if new.to_stage = new.from_stage and new.to_status = new.from_status then
    raise exception 'deal_history row changes nothing';
  end if;

  select * into v_contract from crm_v2.contracts where deal_id = new.deal_id;

  if new.to_status <> new.from_status then
    if new.from_status <> 'open' and new.to_status <> 'open' then
      raise exception 'deal % is closed (%); reopen it first', new.deal_id, new.from_status;
    end if;
    case new.to_status
      when 'lost' then perform crm_v2.require_reason(new.reason_code, '{lost,disqualification}', 'deal lost');
      when 'open' then perform crm_v2.require_reason(new.reason_code, '{stage_regression}', 'deal reopened');
      when 'won'  then
        if new.to_stage <> 'contract_signed' then
          raise exception 'deal % can only be won from stage contract_signed', new.deal_id;
        end if;
        if v_contract.contract_id is null or v_contract.signed_at > new.changed_at then
          raise exception 'deal % cannot be won: no contract signed at or before %', new.deal_id, new.changed_at;
        end if;
        if not exists (select 1 from crm_v2.contract_fees f
                        where f.contract_id = v_contract.contract_id and f.incurred_at <= v_contract.signed_at) then
          raise exception 'deal % cannot be won: the contract has no signing fees recorded', new.deal_id;
        end if;
        if crm_v2.contract_signing_value(v_contract.contract_id) > 0 and not exists (
             select 1 from crm_v2.payments p
              where p.contract_id = v_contract.contract_id and p.txn_type = 'charge'
                and p.status = 'succeeded' and p.resolved_at <= new.changed_at) then
          raise exception 'deal % cannot be won: no cleared first payment at or before %', new.deal_id, new.changed_at;
        end if;
        perform crm_v2.assert_reason(new.reason_code, '{}', 'deal won (no reason expected)');
    end case;
  end if;

  if new.to_stage <> new.from_stage then
    if new.from_status <> 'open' and new.to_status <> 'open' then
      raise exception 'deal % is not open; its stage cannot change', new.deal_id;
    end if;
    select * into v_from from crm_v2.pipeline_stages where stage_code = new.from_stage;
    if v_to.stage_order < v_from.stage_order and new.to_status = new.from_status then
      perform crm_v2.require_reason(new.reason_code, '{stage_regression}', 'deal stage moved backwards');
    end if;
    if new.to_stage = 'closer_held' and not exists (
         select 1 from crm_v2.appointments
          where deal_id = new.deal_id and appointment_type = 'closer_call'
            and status = 'showed' and actual_start <= new.changed_at) then
      raise exception 'deal % has no held closer call at %', new.deal_id, new.changed_at;
    end if;
    if new.to_stage = 'contract_signed' and (v_contract.contract_id is null or v_contract.signed_at > new.changed_at) then
      raise exception 'deal % has no contract signed at or before %', new.deal_id, new.changed_at;
    end if;
  end if;

  perform set_config('crm_v2.history_sync', 'on', true);
  update crm_v2.deals
     set current_stage = new.to_stage, status = new.to_status, last_changed_at = new.changed_at
   where deal_id = new.deal_id;
  perform set_config('crm_v2.history_sync', 'off', true);

  if new.to_status = 'won' and not exists (select 1 from crm_v2.enrollments where contract_id = v_contract.contract_id) then
    insert into crm_v2.enrollments (contract_id, contact_id, offer_id, started_at)
    values (v_contract.contract_id, v_deal.contact_id, v_contract.offer_id, new.changed_at);
  end if;
  return new;
end $$;

-- 10g. Contracts, fees, delivery.
create function crm_v2.trg_contracts_before() returns trigger
language plpgsql as $$
declare v_deal crm_v2.deals%rowtype;
begin
  select * into v_deal from crm_v2.deals where deal_id = new.deal_id;
  if new.offer_id <> v_deal.offer_id then
    raise exception 'contract offer (%) must match the deal offer (%)', new.offer_id, v_deal.offer_id;
  end if;
  if new.signed_at < v_deal.created_at then
    raise exception 'contract signed before the deal existed';
  end if;
  perform crm_v2.assert_reason(new.status_reason_code, '{contract_cancellation}', 'contracts.status_reason_code');
  return new;
end $$;

-- Every fee must follow its offer's fee rule (decision: Nomadic Closer price list).
create function crm_v2.trg_contract_fees_before() returns trigger
language plpgsql as $$
declare
  v_k     crm_v2.contracts%rowtype;
  v_r     crm_v2.offer_fee_rules%rowtype;
  v_jp    crm_v2.job_posts%rowtype;
  v_p     crm_v2.placements%rowtype;
  v_e     crm_v2.closer_earnings%rowtype;
  v_en    crm_v2.enrollments%rowtype;
  v_list  numeric(12,2);
begin
  select * into v_k from crm_v2.contracts where contract_id = new.contract_id;
  select * into v_r from crm_v2.offer_fee_rules where fee_rule_id = new.fee_rule_id;
  if v_r.offer_id <> v_k.offer_id then
    raise exception 'fee rule % belongs to another offer than contract %', v_r.fee_code, new.contract_id;
  end if;
  perform crm_v2.assert_reason(new.discount_reason_code, '{discount}', 'contract_fees.discount_reason_code');

  if (v_r.fee_type = 'per_job_post') <> (new.job_post_id is not null)
     or (v_r.fee_type in ('per_hire_flat', 'per_hire_percent')) <> (new.placement_id is not null)
     or (v_r.fee_type = 'per_hire_percent') <> (new.closer_earning_id is not null)
     or (v_r.fee_type = 'monthly_recurring') <> (new.billing_month is not null) then
    raise exception 'fee % (%) has the wrong links: job posts need job_post_id, hires need placement_id, closer %% fees need closer_earning_id, monthly fees need billing_month', v_r.fee_code, v_r.fee_type;
  end if;
  if v_r.price_pending then
    raise exception 'fee % has no price yet (price_pending); it cannot be charged', v_r.fee_code;
  end if;

  case v_r.fee_type
    when 'signing_flat' then
      if new.incurred_at <> v_k.signed_at then
        raise exception 'signing fee % must be incurred at signed_at', v_r.fee_code;
      end if;
      if exists (select 1 from crm_v2.contract_fees where contract_id = new.contract_id and fee_rule_id = new.fee_rule_id
                   and contract_fee_id is distinct from new.contract_fee_id) then
        raise exception 'signing fee % already charged on contract %', v_r.fee_code, new.contract_id;
      end if;
      v_list := v_r.amount;
    when 'per_job_post' then
      select * into v_jp from crm_v2.job_posts where job_post_id = new.job_post_id;
      if v_jp.contract_id <> new.contract_id or new.incurred_at <> v_jp.published_at then
        raise exception 'job post fee must use a job post of the same contract, incurred when it is published';
      end if;
      v_list := v_r.amount;
    when 'per_hire_flat' then
      select * into v_p from crm_v2.placements where placement_id = new.placement_id;
      if v_p.contract_id <> new.contract_id or new.incurred_at <> v_p.placed_at or v_p.hire_role <> v_r.hire_role then
        raise exception 'hire fee % must use a % placement of the same contract, incurred when placed', v_r.fee_code, v_r.hire_role;
      end if;
      if v_p.replaces_placement_id is not null then
        raise exception 'placement % is a guarantee replacement; it is not charged again', v_p.placement_id;
      end if;
      v_list := v_r.amount;
    when 'per_hire_percent' then
      select * into v_p from crm_v2.placements where placement_id = new.placement_id;
      select * into v_e from crm_v2.closer_earnings where closer_earning_id = new.closer_earning_id;
      if v_p.contract_id <> new.contract_id or v_e.placement_id <> new.placement_id
         or v_p.fee_rule_id <> new.fee_rule_id or new.incurred_at <> v_e.earned_at then
        raise exception 'closer fee % must follow an earnings report of the same placement and plan, incurred when earned', v_r.fee_code;
      end if;
      v_list := v_e.accrued_fee;
    when 'monthly_recurring' then
      if new.incurred_at < v_k.signed_at then
        raise exception 'monthly fee before signing';
      end if;
      if v_r.starts_after_days is not null then
        -- Continuation fee (decision 2026-12-12): only after the program term,
        -- and only while the enrollment is still going.
        select * into v_en from crm_v2.enrollments where contract_id = new.contract_id;
        if v_en.enrollment_id is null then
          raise exception 'continuation fee % needs a won contract (enrollment)', v_r.fee_code;
        end if;
        if new.incurred_at < v_en.started_at + make_interval(days => v_r.starts_after_days)
           or new.billing_month < date_trunc('month', (v_en.started_at + make_interval(days => v_r.starts_after_days)) at time zone 'America/New_York')::date then
          raise exception 'continuation fee % starts only after the % day program (from %)', v_r.fee_code, v_r.starts_after_days,
            v_en.started_at + make_interval(days => v_r.starts_after_days);
        end if;
        if (v_en.status = 'churned' and v_en.status_changed_at <= new.incurred_at)
           or (v_en.status = 'completed' and v_en.completed_at <= new.incurred_at) then
          raise exception 'continuation fee % after the enrollment ended (%)', v_r.fee_code, v_en.status;
        end if;
      end if;
      v_list := v_r.amount;
  end case;

  if new.list_amount <> v_list then
    raise exception 'fee % list_amount % does not match the price list (%); use discount_amount with a reason instead', v_r.fee_code, new.list_amount, v_list;
  end if;
  return new;
end $$;

-- Placement rules: closer plan, replacement guarantee, end reasons, completion.
--   Guarantee (decisions 2026-12-02 and 2026-12-03, DFY recruitment only): setters, CSMs and sales managers 30 days
--   from placed_at; closers until the placement is completed (cap reached).
create function crm_v2.check_placement(p_new crm_v2.placements, p_old crm_v2.placements, p_op text)
returns void language plpgsql as $$
declare
  v_offer   bigint;
  v_has_pct boolean;
  v_prev    crm_v2.placements%rowtype;
  v_rule    crm_v2.offer_fee_rules%rowtype;
begin
  select offer_id into v_offer from crm_v2.contracts where contract_id = p_new.contract_id;
  v_has_pct := exists (select 1 from crm_v2.offer_fee_rules where offer_id = v_offer and fee_type = 'per_hire_percent');

  perform crm_v2.assert_reason(p_new.end_reason_code, '{placement_end}', 'placements.end_reason_code');

  if p_op = 'UPDATE' then
    if p_new.completed_at is distinct from p_old.completed_at
       and coalesce(current_setting('crm_v2.history_sync', true), 'off') <> 'on' then
      raise exception 'placements.completed_at is set by closer_earnings, not by hand';
    end if;
    if (p_new.root_placement_id, p_new.replaces_placement_id, p_new.fee_rule_id, p_new.hire_role)
       is distinct from (p_old.root_placement_id, p_old.replaces_placement_id, p_old.fee_rule_id, p_old.hire_role) then
      raise exception 'role, plan and replacement links of a placement are fixed';
    end if;
    return;
  end if;

  if p_new.completed_at is not null then
    raise exception 'placements.completed_at is set by closer_earnings, not by hand';
  end if;

  if p_new.replaces_placement_id is not null then
    if not (select has_replacement_guarantee from crm_v2.offers where offer_id = v_offer) then
      raise exception 'no replacement guarantee on this offer (only DFY recruitment has one)';
    end if;
    select * into v_prev from crm_v2.placements where placement_id = p_new.replaces_placement_id;
    if v_prev.contract_id <> p_new.contract_id or v_prev.hire_role <> p_new.hire_role then
      raise exception 'a replacement must be for the same contract and role';
    end if;
    if v_prev.ended_at is null or p_new.placed_at < v_prev.ended_at then
      raise exception 'a replacement needs the replaced rep to have left first';
    end if;
    if v_prev.hire_role = 'closer' and v_prev.completed_at is not null then
      raise exception 'closer placement % already reached its cap; no replacement guarantee', v_prev.placement_id;
    end if;
    if v_prev.hire_role <> 'closer' and v_prev.ended_at > v_prev.placed_at + interval '30 days' then
      raise exception 'the 30-day replacement guarantee of placement % had expired when the rep left', v_prev.placement_id;
    end if;
    if p_new.fee_rule_id is not null and p_new.fee_rule_id is distinct from v_prev.fee_rule_id then
      raise exception 'a replacement closer keeps the plan of the placement it replaces';
    end if;
  elsif p_new.hire_role = 'closer' and v_has_pct then
    select * into v_rule from crm_v2.offer_fee_rules where fee_rule_id = p_new.fee_rule_id;
    if v_rule.fee_rule_id is null or v_rule.offer_id <> v_offer or v_rule.fee_type <> 'per_hire_percent' then
      raise exception 'a closer placed on this offer needs a %% plan (fee_rule_id of a per_hire_percent rule of the offer)';
    end if;
  elsif p_new.fee_rule_id is not null then
    raise exception 'fee_rule_id is only for closers on offers with %% plans';
  end if;
end $$;

-- Closer earnings: count toward the cap of the replacement chain, accrue the fee.
create function crm_v2.trg_closer_earnings_before() returns trigger
language plpgsql as $$
declare
  v_p     crm_v2.placements%rowtype;
  v_r     crm_v2.offer_fee_rules%rowtype;
  v_prev  numeric(12,2);
  v_last  timestamptz;
begin
  select * into v_p from crm_v2.placements where placement_id = new.placement_id for update;
  select * into v_r from crm_v2.offer_fee_rules where fee_rule_id = v_p.fee_rule_id;
  if v_p.hire_role <> 'closer' or v_r.fee_rule_id is null then
    raise exception 'earnings are only tracked for closers placed on a %% plan';
  end if;
  if new.earned_at < v_p.placed_at or (v_p.ended_at is not null and new.earned_at > v_p.ended_at) then
    raise exception 'earnings must fall between placed_at and ended_at of placement %', v_p.placement_id;
  end if;
  select coalesce(sum(e.counted_amount), 0), max(e.earned_at) into v_prev, v_last
    from crm_v2.closer_earnings e
    join crm_v2.placements p on p.placement_id = e.placement_id
   where p.root_placement_id = v_p.root_placement_id;
  if v_prev >= v_r.earnings_cap then
    raise exception 'placement % already reached its cap of %', v_p.placement_id, v_r.earnings_cap;
  end if;
  if new.earned_at < v_last then
    raise exception 'earnings must be reported in time order';
  end if;
  new.counted_amount     := least(new.amount, v_r.earnings_cap - v_prev);
  new.cumulative_counted := v_prev + new.counted_amount;
  -- difference of rounded totals, so the fees add up exactly to rate x cap
  new.accrued_fee        := round(new.cumulative_counted * v_r.percent_rate, 2) - round(v_prev * v_r.percent_rate, 2);
  return new;
end $$;

create function crm_v2.trg_closer_earnings_after() returns trigger
language plpgsql as $$
declare
  v_p  crm_v2.placements%rowtype;
  v_r  crm_v2.offer_fee_rules%rowtype;
begin
  select * into v_p from crm_v2.placements where placement_id = new.placement_id;
  select * into v_r from crm_v2.offer_fee_rules where fee_rule_id = v_p.fee_rule_id;
  insert into crm_v2.contract_fees (contract_id, fee_rule_id, incurred_at, placement_id, closer_earning_id, list_amount)
  values (v_p.contract_id, v_p.fee_rule_id, new.earned_at, v_p.placement_id, new.closer_earning_id, new.accrued_fee);
  if new.cumulative_counted >= v_r.earnings_cap then
    perform set_config('crm_v2.history_sync', 'on', true);
    update crm_v2.placements set completed_at = new.earned_at where placement_id = v_p.placement_id;
    perform set_config('crm_v2.history_sync', 'off', true);
  end if;
  return null;
end $$;

create function crm_v2.trg_delivery_before() returns trigger
language plpgsql as $$
declare v_line crm_v2.business_line;
begin
  select o.business_line into v_line
    from crm_v2.contracts k join crm_v2.offers o on o.offer_id = k.offer_id
   where k.contract_id = new.contract_id;
  if v_line <> 'recruitment' or v_line is null then
    raise exception '% only exist for recruitment contracts', tg_table_name;
  end if;
  if tg_table_name = 'placements' then
    if new.job_post_id is not null and not exists (
         select 1 from crm_v2.job_posts where job_post_id = new.job_post_id
            and contract_id = new.contract_id and hire_role = new.hire_role and published_at <= new.placed_at) then
      raise exception 'placement job post must be an earlier post of the same contract and role';
    end if;
    perform crm_v2.check_placement(new, old, tg_op);
    if tg_op = 'INSERT' then
      new.root_placement_id := coalesce(
        (select root_placement_id from crm_v2.placements where placement_id = new.replaces_placement_id),
        new.placement_id);
      if new.replaces_placement_id is not null and new.fee_rule_id is null then
        new.fee_rule_id := (select fee_rule_id from crm_v2.placements where placement_id = new.replaces_placement_id);
      end if;
    end if;
  end if;
  return new;
end $$;

create function crm_v2.trg_enrollments_before() returns trigger
language plpgsql as $$
declare
  v_days integer;
begin
  -- Program term end (decision 2026-12-12): set from the offer, never typed.
  select program_days into v_days from crm_v2.offers where offer_id = new.offer_id;
  if tg_op = 'INSERT' then
    new.program_ends_at := new.started_at + make_interval(days => v_days);
  elsif new.program_ends_at is distinct from old.program_ends_at or new.started_at is distinct from old.started_at then
    raise exception 'enrollments.started_at and program_ends_at are fixed (program_ends_at = started_at + offer program_days)';
  end if;
  perform crm_v2.assert_reason(new.status_reason_code,
    case new.status when 'paused' then '{enrollment_pause}'::crm_v2.reason_category[]
                    else '{enrollment_churn}' end,
    'enrollments.status_reason_code');
  return new;
end $$;

-- 10h. Reason and link validation for activities and money tables.
create function crm_v2.trg_validate_reasons() returns trigger
language plpgsql as $$
declare
  v_prev  record;
begin
  if tg_table_name = 'appointments' then
    perform crm_v2.assert_reason(new.status_reason_code,
      case new.status when 'no_show' then '{no_show}'::crm_v2.reason_category[]
                      when 'canceled' then '{cancellation}'
                      when 'canceled_by_us' then '{canceled_by_us}'
                      when 'rescheduled' then '{reschedule}'
                      else '{}' end,
      'appointments.status_reason_code');
    if new.status_reason_code = 'cbu_not_confirmed' and new.confirmation_status <> 'unconfirmed' then
      raise exception 'canceled_by_us with reason cbu_not_confirmed requires confirmation_status = unconfirmed (it is %)', new.confirmation_status;
    end if;
    if new.rescheduled_from_appointment_id is not null then
      select * into v_prev from crm_v2.appointments where appointment_id = new.rescheduled_from_appointment_id;
      if v_prev.status <> 'rescheduled' or v_prev.appointment_type <> new.appointment_type
         or (v_prev.lead_id, v_prev.deal_id, v_prev.enrollment_id) is distinct from (new.lead_id, new.deal_id, new.enrollment_id) then
        raise exception 'rescheduled_from must point to a rescheduled appointment of the same record and type';
      end if;
    end if;
    -- Onboarding (decision 2026-12-03): only offers with has_onboarding (DFY
    -- recruitment). The first booking must be made after the win and scheduled
    -- within 5 days of the won timestamp (enrollments.started_at).
    if tg_op = 'INSERT' and new.appointment_type = 'onboarding_call' then
      select e.started_at, o.has_onboarding, o.offer_code into v_prev
        from crm_v2.enrollments e join crm_v2.offers o on o.offer_id = e.offer_id
       where e.enrollment_id = new.enrollment_id;
      if not v_prev.has_onboarding then
        raise exception 'offer % has no onboarding call (only DFY recruitment does)', v_prev.offer_code;
      end if;
      if new.rescheduled_from_appointment_id is null
         and (new.booked_at < v_prev.started_at or new.scheduled_start > v_prev.started_at + interval '5 days') then
        raise exception 'the onboarding call must be booked after the win and scheduled within 5 days of it (won %, scheduled %)', v_prev.started_at, new.scheduled_start;
      end if;
    end if;
  elsif tg_table_name = 'payment_plans' then
    perform crm_v2.assert_reason(new.change_reason_code, '{plan_change}', 'payment_plans.change_reason_code');
  elsif tg_table_name = 'payments' then
    perform crm_v2.assert_reason(new.reason_code,
      case when new.txn_type = 'charge' then '{payment_failure}'::crm_v2.reason_category[]
           when new.txn_type = 'refund' then '{refund}'
           else '{chargeback}' end,
      'payments.reason_code');
    if new.installment_id is not null and not exists (
         select 1 from crm_v2.installments i join crm_v2.payment_plans pp on pp.payment_plan_id = i.payment_plan_id
          where i.installment_id = new.installment_id and pp.contract_id = new.contract_id) then
      raise exception 'payment installment belongs to another contract';
    end if;
    if new.contract_fee_id is not null and not exists (
         select 1 from crm_v2.contract_fees where contract_fee_id = new.contract_fee_id and contract_id = new.contract_id) then
      raise exception 'payment fee belongs to another contract';
    end if;
    if new.parent_payment_id is not null and not exists (
         select 1 from crm_v2.payments where payment_id = new.parent_payment_id and contract_id = new.contract_id and txn_type = 'charge') then
      raise exception 'refunds and chargebacks must point at a charge of the same contract';
    end if;
  elsif tg_table_name = 'owner_assignments' then
    perform crm_v2.assert_reason(new.reason_code, '{reassignment}', 'owner_assignments.reason_code');
    if tg_op = 'INSERT' and new.reason_code is null and exists (
         select 1 from crm_v2.owner_assignments
          where lead_id is not distinct from new.lead_id and deal_id is not distinct from new.deal_id) then
      raise exception 'a reassignment (not the first owner) needs a reassignment reason';
    end if;
  elsif tg_table_name = 'rep_compensation' then
    perform crm_v2.assert_reason(new.reason_code, '{clawback}', 'rep_compensation.reason_code');
    if new.payment_id is not null and not exists (
         select 1 from crm_v2.payments where payment_id = new.payment_id and contract_id = new.contract_id) then
      raise exception 'rep_compensation.payment_id must belong to the same contract';
    end if;
  end if;
  return new;
end $$;

-- 10i. Generic audit trigger. TG_ARGV[0] = primary key column name.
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
    if v_fields is null then return null; end if;
  end if;

  insert into crm_v2.change_log (table_name, record_id, operation, changed_at, actor, changed_fields, old_row, new_row)
  values (
    tg_table_name,
    coalesce(v_new, v_old) ->> tg_argv[0],
    tg_op,
    case when tg_op = 'DELETE' then now()
         else coalesce((v_new ->> 'updated_at')::timestamptz, (v_new ->> 'created_at')::timestamptz, now()) end,
    coalesce(nullif(current_setting('crm_v2.actor', true), ''), current_user),
    v_fields, v_old, v_new);
  return null;
end $$;

-- 10j. Attach triggers.
do $$
declare
  t record;
begin
  -- updated_at + audit on every mutable table (table name, primary key column)
  for t in select * from (values
      ('pipeline_stages', 'stage_code'), ('reason_codes', 'reason_code'),
      ('marketing_channels', 'channel_code'), ('offers', 'offer_id'),
      ('offer_fee_rules', 'fee_rule_id'), ('offer_ladder', 'to_offer_id'),
      ('teams', 'team_id'), ('reps', 'rep_id'),
      ('rep_role_assignments', 'rep_role_assignment_id'), ('contacts', 'contact_id'),
      ('campaigns', 'campaign_id'), ('leads', 'lead_id'), ('deals', 'deal_id'),
      ('owner_assignments', 'assignment_id'), ('appointments', 'appointment_id'),
      ('tasks', 'task_id'), ('contracts', 'contract_id'), ('contract_fees', 'contract_fee_id'),
      ('payment_plans', 'payment_plan_id'), ('installments', 'installment_id'),
      ('payments', 'payment_id'), ('rep_compensation', 'comp_id'),
      ('enrollments', 'enrollment_id'), ('job_posts', 'job_post_id'), ('placements', 'placement_id')
    ) as v(tbl, pk)
  loop
    execute format('create trigger set_updated_at before update on crm_v2.%I
                    for each row execute function crm_v2.trg_set_updated_at()', t.tbl);
    execute format('create trigger audit after insert or update or delete on crm_v2.%I
                    for each row execute function crm_v2.trg_change_log(%L)', t.tbl, t.pk);
  end loop;

  for t in select unnest(array['appointments', 'payment_plans', 'payments', 'owner_assignments', 'rep_compensation']) as tbl
  loop
    execute format('create trigger validate_reasons before insert or update on crm_v2.%I
                    for each row execute function crm_v2.trg_validate_reasons()', t.tbl);
  end loop;

  for t in select unnest(array['lead_history', 'deal_history', 'touchpoints', 'outreach_attempts', 'closer_earnings', 'change_log']) as tbl
  loop
    execute format('create trigger append_only before update or delete on crm_v2.%I
                    for each row execute function crm_v2.trg_append_only()', t.tbl);
  end loop;
end $$;

create trigger set_updated_at before update on crm_v2.ad_spend_daily
  for each row execute function crm_v2.trg_set_updated_at();
create trigger audit after insert or update or delete on crm_v2.ad_spend_daily
  for each row execute function crm_v2.trg_change_log('campaign_id');

create trigger leads_before before insert or update on crm_v2.leads
  for each row execute function crm_v2.trg_leads_before();
create trigger leads_after_insert after insert on crm_v2.leads
  for each row execute function crm_v2.trg_leads_after_insert();
create trigger lead_history_before before insert on crm_v2.lead_history
  for each row execute function crm_v2.trg_lead_history_before();
create trigger outreach_after_insert after insert on crm_v2.outreach_attempts
  for each row execute function crm_v2.trg_outreach_after_insert();
create trigger deals_before before insert or update on crm_v2.deals
  for each row execute function crm_v2.trg_deals_before();
create trigger deals_after_insert after insert on crm_v2.deals
  for each row execute function crm_v2.trg_deals_after_insert();
create trigger deal_history_before before insert on crm_v2.deal_history
  for each row execute function crm_v2.trg_deal_history_before();
create trigger contracts_before before insert or update on crm_v2.contracts
  for each row execute function crm_v2.trg_contracts_before();
create trigger contract_fees_before before insert or update on crm_v2.contract_fees
  for each row execute function crm_v2.trg_contract_fees_before();
create trigger job_posts_before before insert or update on crm_v2.job_posts
  for each row execute function crm_v2.trg_delivery_before();
create trigger placements_before before insert or update on crm_v2.placements
  for each row execute function crm_v2.trg_delivery_before();
create trigger enrollments_before before insert or update on crm_v2.enrollments
  for each row execute function crm_v2.trg_enrollments_before();
create trigger closer_earnings_before before insert on crm_v2.closer_earnings
  for each row execute function crm_v2.trg_closer_earnings_before();
create trigger closer_earnings_after after insert on crm_v2.closer_earnings
  for each row execute function crm_v2.trg_closer_earnings_after();

-- =============================================================================
-- 11. SEED ROWS FOR CONFIGURATION TABLES
--     These rows define the model (stages, reasons, channels, offers). They are
--     not synthetic business data. Edit freely; triggers and views read them.
-- =============================================================================

insert into crm_v2.pipeline_stages
  (stage_code, pipeline, stage_order, display_name, description, entry_criteria, owner_role, default_probability)
values
  ('new',           'lead', 10, 'New',           'Lead captured, nobody has worked it yet.',
   'Lead created from a hand-raise or other source touch (automatic first history row).', 'setter', null),
  ('attempting',    'lead', 20, 'Attempting',    'A setter is trying to reach the lead.',
   'First outreach attempt logged.', 'setter', null),
  ('connected',     'lead', 30, 'Connected',     'A two-way conversation happened.',
   'First connected outreach attempt (call answered, reply to text or DM).', 'setter', null),
  ('setter_booked', 'lead', 40, 'Setter call booked', 'A qualification (triage) call is on the calendar.',
   'A setter_call appointment exists. No-shows and reschedules do not move the stage.', 'setter', null),
  ('setter_held',   'lead', 50, 'Setter call held', 'The setter ran the qualification call.',
   'A setter_call with status showed (enforced). Then the lead status becomes qualified, lost, disqualified or nurture.', 'setter', null),
  ('closer_booked', 'deal', 10, 'Closer call booked', 'A sales call with a closer is on the calendar.',
   'Deal created from a qualified lead (or as an upsell / cross-sell of an existing contract). Starting stage.', 'closer', 0.200),
  ('closer_held',   'deal', 20, 'Closer call held', 'The closer ran the sales call and made the offer.',
   'A closer_call with status showed (enforced). If the outcome is not disqualified or not_interested the contact becomes an opportunity, and a decision is expected within 24h.', 'closer', 0.400),
  ('contract_signed', 'deal', 30, 'Contract signed', 'The customer signed. Won once the first payment clears.',
   'A contract signed at or before the change (enforced). Won = this stage plus first payment cleared (status won).', 'closer', 0.900);

insert into crm_v2.reason_codes (reason_code, category, label) values
  ('dq_no_budget',          'disqualification', 'Cannot afford the offer'),
  ('dq_not_icp',            'disqualification', 'Not the ideal customer profile'),
  ('dq_no_authority',       'disqualification', 'Not the decision maker'),
  ('dq_spam_or_fake',       'disqualification', 'Spam, fake or test lead'),
  ('dq_duplicate',          'disqualification', 'Duplicate of an existing lead'),
  ('dq_unreachable',        'disqualification', 'Never reached after the full outreach sequence'),
  ('lost_not_interested',   'lost',             'Not interested (for example the first reply was a no)'),
  ('lost_price',            'lost',             'Price too high'),
  ('lost_timing',           'lost',             'Bad timing'),
  ('lost_spouse_partner',   'lost',             'Partner or spouse said no'),
  ('lost_competitor',       'lost',             'Chose a competitor'),
  ('lost_no_trust',         'lost',             'Did not trust the offer or results'),
  ('lost_ghosted',          'lost',             'Stopped responding'),
  ('nurture_later_date',    'nurture',          'Asked to talk again later'),
  ('nurture_saving_money',  'nurture',          'Saving up to buy'),
  ('regr_reengaged',        'stage_regression', 'Came back after being parked or closed'),
  ('regr_data_fix',         'stage_regression', 'Stage or status was set by mistake and corrected'),
  ('regr_requalify',        'stage_regression', 'Needs to be qualified again'),
  ('ns_forgot',             'no_show',          'Forgot about the call'),
  ('ns_conflict',           'no_show',          'Had a conflict and did not tell us'),
  ('ns_tech_issue',         'no_show',          'Could not join (link, audio, device)'),
  ('ns_unknown',            'no_show',          'No reason given'),
  ('cx_not_interested',     'cancellation',     'Contact no longer interested'),
  ('cx_booked_by_mistake',  'cancellation',     'Contact booked by mistake or twice'),
  ('cx_conflict_no_rebook', 'cancellation',     'Contact had a conflict and did not rebook'),
  ('cx_bought_elsewhere',   'cancellation',     'Contact chose another solution before the call'),
  ('cx_no_reason',          'cancellation',     'Contact canceled without a reason'),
  ('cbu_not_confirmed',     'canceled_by_us',   'Contact did not confirm by the deadline'),
  ('cbu_disqualified_before_call', 'canceled_by_us', 'We disqualified the lead before the call'),
  ('cbu_duplicate_booking', 'canceled_by_us',   'Duplicate booking removed by us'),
  ('rs_contact_conflict',   'reschedule',       'Contact had a conflict'),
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
  ('rf_not_as_expected',    'refund',           'Program or service not as expected'),
  ('rf_goodwill',           'refund',           'Goodwill or partial refund'),
  ('rf_placement_failed',   'refund',           'Placed rep left during the guarantee period'),
  ('cb_fraud_claim',        'chargeback',       'Cardholder claimed fraud'),
  ('cb_not_received',       'chargeback',       'Claimed product not received'),
  ('cb_dispute_won',        'chargeback',       'Dispute won, funds returned'),
  ('pc_cash_flow',          'plan_change',      'Customer needs smaller payments'),
  ('pc_pay_off_early',      'plan_change',      'Customer pays the balance early'),
  ('cc_refunded',           'contract_cancellation', 'Canceled with refund'),
  ('cc_payment_default',    'contract_cancellation', 'Stopped paying (default)'),
  ('cc_chargeback',         'contract_cancellation', 'Canceled after chargeback'),
  ('cc_service_canceled',   'contract_cancellation', 'Customer canceled a recurring service'),
  ('cl_refund',             'clawback',         'Commission clawed back after a refund'),
  ('cl_chargeback',         'clawback',         'Commission clawed back after a chargeback'),
  ('cl_default',            'clawback',         'Commission clawed back after a payment default'),
  ('ep_personal',           'enrollment_pause', 'Personal reasons'),
  ('ep_hiring_freeze',      'enrollment_pause', 'Customer paused hiring'),
  ('ec_no_results',         'enrollment_churn', 'Did not see results'),
  ('ec_no_longer_needed',   'enrollment_churn', 'No longer needs the service'),
  ('ec_refunded',           'enrollment_churn', 'Left with a refund'),
  ('ec_payment_default',    'enrollment_churn', 'Stopped paying'),
  ('ec_canceled_continuation', 'enrollment_churn', 'Canceled the $97/month continuation'),
  ('pe_quit',               'placement_end',    'Placed rep quit'),
  ('pe_let_go',             'placement_end',    'Customer let the placed rep go'),
  ('pe_no_start',           'placement_end',    'Placed rep never started');

insert into crm_v2.marketing_channels (channel_code, display_name, is_paid) values
  ('paid_social',      'Paid social (Meta, TikTok)',  true),
  ('paid_search',      'Paid search (Google)',        true),
  ('paid_video',       'Paid video (YouTube ads)',    true),
  ('organic_social',   'Organic social',              false),
  ('organic_video',    'Organic YouTube',             false),
  ('organic_search',   'Organic search / SEO',        false),
  ('linkedin_inbound', 'LinkedIn inbound (organic)',  false),
  ('email',            'Email / newsletter',          false),
  ('referral',         'Referral or partner',         false),
  ('direct',           'Direct or unknown',           false);

-- Nomadic Closer offer catalog (decision 2026-12-01).
insert into crm_v2.offers (offer_code, name, business_line, customer_type, first_value_rule, has_onboarding, has_replacement_guarantee, program_days, continuation_mode, description) values
  ('rec_free_job_post', 'Free job post',            'recruitment', 'b2b', 'first_placement', false, false, null, null,
   'Recruitment, free tier: the company posts a job at no cost. No onboarding call, no replacement guarantee.'),
  ('rec_diy',           'DIY recruitment',          'recruitment', 'b2b', 'first_placement', false, false, null, null,
   'Recruitment, do it yourself: $497 per job post. No onboarding call, no replacement guarantee.'),
  ('rec_dfy',           'DFY recruitment',          'recruitment', 'b2b', 'first_placement', true,  true, null, null,
   'Recruitment, done for you: $1,000 admin fee to open the account, then a fee per hire (setter $3k, CSM $5k, sales manager $5k; closers: 9% of earnings up to $100k earned, or 3% up to $300k earned). Onboarding call within 5 days of the win; replacement guarantee.'),
  ('ops_dfy_systems',   'DFY Ops systems',          'operations',  'b2b', 'systems_live', false, false, null, null,
   'Done-for-you sales operations systems, $5,000 per month, recurring. Cross-sell after recruitment, new business otherwise. No onboarding call.'),
  ('trn_sales_training_5k', 'Sales training ($5k)', 'training',    'b2c', 'payment_and_community', false, false, 365, 'opt_in',
   'Sales coaching and training program, $5,000, 1-year program. After the year the customer may continue at $97/month if they want (opt-in). No onboarding call.'),
  ('trn_training_program_497', 'Training program ($497)', 'training', 'b2c', 'payment_and_community', false, false, 90, 'automatic',
   'Entry training program, $497, 90-day program. From day 91 the customer keeps paying $97/month unless they cancel (canceling = churn). No onboarding call.');
-- offer_id follows the order above: 1 free job post, 2 DIY, 3 DFY, 4 Ops systems, 5 training 5k, 6 training 497.

insert into crm_v2.offer_fee_rules (offer_id, fee_code, fee_type, hire_role, amount, percent_rate, earnings_cap, price_pending, starts_after_days, description)
select o.offer_id, v.fee_code, v.fee_type::crm_v2.fee_type, v.hire_role::crm_v2.hire_role, v.amount, v.percent_rate, v.earnings_cap, v.price_pending, v.starts_after_days, v.description
  from (values
    (1, 'rec_free_job_post',        'free_job_post_fee',     'per_job_post',      null,            0.00, null,       null,  false, null, 'Free job post: $0 per post.'),
    (2, 'rec_diy',                  'diy_job_post_fee',      'per_job_post',      null,          497.00, null,       null,  false, null, 'DIY: $497 per job post.'),
    (3, 'rec_dfy',                  'dfy_admin_fee',         'signing_flat',      null,         1000.00, null,       null,  false, null, 'DFY: $1,000 admin fee to open the account.'),
    (4, 'rec_dfy',                  'dfy_hire_setter',       'per_hire_flat',     'setter',     3000.00, null,       null,  false, null, 'DFY: $3,000 upfront per setter hired. 30-day replacement guarantee.'),
    (5, 'rec_dfy',                  'dfy_hire_csm',          'per_hire_flat',     'csm',        5000.00, null,       null,  false, null, 'DFY: $5,000 upfront per CSM hired. 30-day replacement guarantee.'),
    (6, 'rec_dfy',                  'dfy_closer_plan_9pct',  'per_hire_percent',  'closer',        null, 0.0900, 100000.00, false, null, 'DFY closer plan A: 9% of the placed closer''s earnings as they accrue, until the closer has earned $100,000. Replacement guarantee until the cap is reached.'),
    (7, 'rec_dfy',                  'dfy_closer_plan_3pct',  'per_hire_percent',  'closer',        null, 0.0300, 300000.00, false, null, 'DFY closer plan B: 3% of the placed closer''s earnings as they accrue, until the closer has earned $300,000. Replacement guarantee until the cap is reached.'),
    (8, 'ops_dfy_systems',          'ops_monthly_fee',       'monthly_recurring', null,         5000.00, null,       null,  false, null, 'DFY Ops systems: $5,000 per month.'),
    (9, 'trn_sales_training_5k',    'training_5k_fee',       'signing_flat',      null,         5000.00, null,       null,  false, null, 'Sales training: $5,000 (payment plans allowed).'),
    (10, 'trn_training_program_497', 'training_497_fee',     'signing_flat',      null,          497.00, null,       null,  false, null, 'Training program: $497.'),
    (11, 'rec_dfy',                 'dfy_hire_sales_manager','per_hire_flat',     'sales_manager', 5000.00, null,     null,  false, null, 'DFY: $5,000 upfront per sales manager hired (Samuel, 2026-12-03). 30-day replacement guarantee.'),
    (12, 'trn_training_program_497', 'training_497_continuation', 'monthly_recurring', null, 97.00, null, null, false, 90,  '$497 program continuation: $97 per month from day 91, automatic unless canceled (canceling = churn). Recurring kept revenue, not expansion.'),
    (13, 'trn_sales_training_5k',  'training_5k_continuation',  'monthly_recurring', null, 97.00, null, null, false, 365, '$5k program continuation: $97 per month after the 1-year program, only if the customer opts in. Recurring kept revenue, not expansion.')
  ) as v(seq, offer_code, fee_code, fee_type, hire_role, amount, percent_rate, earnings_cap, price_pending, starts_after_days, description)
  join crm_v2.offers o on o.offer_code = v.offer_code
 order by v.seq;   -- keeps fee_rule_id in this order (1 to 13)

-- Offer ladder (decisions 2026-12-01 and 2026-12-02): upsell and cross-sell paths, no time window.
-- Anything not listed is new business, for example $5k training to $497, or a
-- training (B2C) customer whose company later buys DFY Ops systems.
insert into crm_v2.offer_ladder (from_offer_id, to_offer_id, expansion_type, note)
select f.offer_id, t.offer_id, v.expansion_type::crm_v2.deal_type, v.note
  from (values
    ('rec_free_job_post',     'rec_diy',                  'upsell',     'Free post to paid DIY posts'),
    ('rec_free_job_post',     'rec_dfy',                  'upsell',     'Free post to done-for-you recruitment'),
    ('rec_diy',               'rec_dfy',                  'upsell',     'DIY to done-for-you recruitment'),
    ('rec_free_job_post',     'ops_dfy_systems',          'cross_sell', 'Recruitment customer adds Ops systems'),
    ('rec_diy',               'ops_dfy_systems',          'cross_sell', 'Recruitment customer adds Ops systems'),
    ('rec_dfy',               'ops_dfy_systems',          'cross_sell', 'Recruitment customer adds Ops systems'),
    ('trn_training_program_497', 'trn_sales_training_5k', 'upsell',     'The only training upsell: $497 program to $5k training (Samuel, 2026-12-02)')
  ) as v(from_code, to_code, expansion_type, note)
  join crm_v2.offers f on f.offer_code = v.from_code
  join crm_v2.offers t on t.offer_code = v.to_code;

-- =============================================================================
-- 12. ANALYTICS VIEWS
--     Plain views (always fresh). If they get slow on real volumes, turn the
--     heavy ones into materialized views refreshed by pg_cron.
--     Order: activity facts > lead and deal funnels > delivery > lifecycle >
--     money > bowtie > follow-up > attribution and CAC > forecast > data quality.
-- =============================================================================

-- 12a. Appointment facts (all three call types).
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
       a.appointment_type,
       a.lead_id,
       a.deal_id,
       a.enrollment_id,
       a.host_rep_id,
       a.booked_by_rep_id,
       a.booking_method,
       a.status,
       a.status_reason_code,
       a.outcome,
       a.confirmation_status,
       a.booked_at,
       a.confirmation_requested_at,
       a.confirmed_at,
       a.scheduled_start,
       a.actual_start,
       a.ended_at,
       a.canceled_at,
       a.canceled_by,
       crm_v2.biz_month(a.scheduled_start)                                  as scheduled_month,
       c.root_appointment_id,
       c.reschedule_depth,
       crm_v2.hours_between(a.booked_at, a.scheduled_start)                 as booked_in_advance_hours,
       crm_v2.hours_between(a.confirmation_requested_at, a.confirmed_at)    as hours_to_confirm,
       crm_v2.hours_between(a.confirmed_at, a.scheduled_start)              as confirmed_hours_before_start,
       round((extract(epoch from a.actual_start - a.scheduled_start) / 60)::numeric, 1) as start_delay_minutes,
       round((extract(epoch from a.ended_at - a.actual_start) / 60)::numeric, 1)        as call_duration_minutes,
       crm_v2.hours_between(a.canceled_at, a.scheduled_start)               as canceled_hours_before_start,
       a.status <> 'scheduled'                                              as is_resolved,
       a.status in ('showed', 'no_show')                                    as is_held_eligible,
       a.confirmation_status = 'confirmed'                                  as is_confirmed,
       a.status = 'showed' and a.actual_start <= a.scheduled_start + interval '5 minutes' as started_on_time
  from crm_v2.appointments a
  join chain c on c.appointment_id = a.appointment_id;
comment on view crm_v2.v_appointment_facts is
  'Grain: appointment. booked_in_advance = scheduled_start - booked_at; start_delay = actual_start - scheduled_start (negative = early). root_appointment_id groups a reschedule chain.';

-- 12b. Appointment rates by month, call type and host.
create view crm_v2.v_appointment_rates_monthly as
select scheduled_month,
       appointment_type,
       host_rep_id,
       count(*)                                                  as booked,
       count(*) filter (where is_resolved)                       as resolved,
       count(*) filter (where status = 'showed')                 as showed,
       count(*) filter (where status = 'no_show')                as no_shows,
       count(*) filter (where status = 'canceled')               as canceled_by_contact,
       count(*) filter (where status = 'canceled_by_us')         as canceled_by_us,
       count(*) filter (where status = 'rescheduled')            as rescheduled,
       count(*) filter (where confirmation_requested_at is not null and is_resolved) as confirmation_requested,
       count(*) filter (where is_confirmed and is_resolved)      as confirmed,
       round(count(*) filter (where status = 'showed')         ::numeric / nullif(count(*) filter (where is_held_eligible), 0), 4) as show_rate,
       round(count(*) filter (where status = 'no_show')        ::numeric / nullif(count(*) filter (where is_held_eligible), 0), 4) as no_show_rate,
       round(count(*) filter (where status = 'showed')         ::numeric / nullif(count(*) filter (where is_resolved), 0), 4)      as gross_show_rate,
       round(count(*) filter (where status = 'canceled')       ::numeric / nullif(count(*) filter (where is_resolved), 0), 4)      as cancellation_rate,
       round(count(*) filter (where status = 'canceled_by_us') ::numeric / nullif(count(*) filter (where is_resolved), 0), 4)      as canceled_by_us_rate,
       round(count(*) filter (where status = 'rescheduled')    ::numeric / nullif(count(*) filter (where is_resolved), 0), 4)      as reschedule_rate,
       round(count(*) filter (where is_confirmed and is_resolved)::numeric
             / nullif(count(*) filter (where confirmation_requested_at is not null and is_resolved), 0), 4)                     as confirmation_rate,
       round(count(*) filter (where status = 'showed' and is_confirmed)::numeric
             / nullif(count(*) filter (where is_held_eligible and is_confirmed), 0), 4)                                         as show_rate_confirmed,
       round(count(*) filter (where status = 'showed' and not is_confirmed)::numeric
             / nullif(count(*) filter (where is_held_eligible and not is_confirmed), 0), 4)                                     as show_rate_unconfirmed,
       round(avg(booked_in_advance_hours), 1)                                                        as avg_booked_in_advance_hours,
       round(percentile_cont(0.5) within group (order by booked_in_advance_hours)::numeric, 1)       as median_booked_in_advance_hours,
       round(percentile_cont(0.5) within group (order by start_delay_minutes)::numeric, 1)           as median_start_delay_minutes,
       round(count(*) filter (where started_on_time)::numeric / nullif(count(*) filter (where status = 'showed'), 0), 4) as on_time_start_rate,
       count(*) filter (where outcome = 'won')                                                       as won_on_call,
       round(count(*) filter (where outcome = 'won')::numeric / nullif(count(*) filter (where status = 'showed'), 0), 4) as close_rate_per_held_call
  from crm_v2.v_appointment_facts
 group by scheduled_month, appointment_type, host_rep_id;
comment on view crm_v2.v_appointment_rates_monthly is
  'Grain: month x call type x host rep. Anchored on scheduled_start. Show / no-show use held-eligible calls (showed + no_show). Cancellation (by contact), canceled-by-us and reschedule rates use all resolved bookings. Confirmation rate uses resolved bookings where a confirmation was requested.';

-- 12c. Lead funnel (setter side). Grain: lead.
create view crm_v2.v_lead_funnel as
with reached as (
  select h.lead_id,
         max(s.stage_order)                                              as max_stage_order,
         min(h.changed_at) filter (where h.to_stage = 'setter_booked')   as setter_booked_at,
         min(h.changed_at) filter (where h.to_stage = 'setter_held')     as setter_held_at,
         min(h.changed_at) filter (where h.to_status = 'qualified')      as qualified_at
    from crm_v2.lead_history h
    join crm_v2.pipeline_stages s on s.stage_code = h.to_stage
   group by h.lead_id
), close_row as (
  select distinct on (h.lead_id) h.lead_id, h.changed_at as closed_at, h.to_stage as stage_at_close, h.reason_code as close_reason_code
    from crm_v2.lead_history h
    join crm_v2.leads l on l.lead_id = h.lead_id
   where h.to_status = l.status and l.status <> 'open'
   order by h.lead_id, h.changed_at desc, h.lead_history_id desc
), attempts as (
  select lead_id,
         count(*)                                                       as attempts,
         min(attempted_at)                                              as first_attempt_at,
         min(attempted_at) filter (where connected)                     as first_connected_at
    from crm_v2.outreach_attempts
   group by lead_id
)
select l.lead_id,
       l.contact_id,
       l.business_line,
       l.created_at,
       crm_v2.biz_month(l.created_at)                                    as created_month,
       l.sourced_from_contract_id,
       l.sourced_from_contract_id is not null                            as sourced_from_training,
       t.channel_code                                                    as source_channel,
       t.touch_type                                                      as source_touch_type,
       t.campaign_id                                                     as source_campaign_id,
       crm_v2.is_hand_raise(t.touch_type)                                as is_hand_raise,
       l.intel_score,
       l.mql_at,
       l.mql_at is not null                                              as is_mql,
       l.sales_accepted_at,
       l.current_stage,
       l.status,
       r.max_stage_order >= 20                                           as reached_attempting,
       r.max_stage_order >= 30                                           as reached_connected,
       r.max_stage_order >= 40                                           as reached_setter_booked,
       r.max_stage_order >= 50                                           as reached_setter_held,
       r.setter_booked_at,
       r.setter_held_at,
       r.qualified_at,
       r.qualified_at is not null                                        as is_sql,
       r.qualified_at is not null and r.setter_held_at is null           as skipped_setter,
       c.closed_at,
       c.stage_at_close,
       c.close_reason_code,
       a.attempts,
       a.first_attempt_at,
       a.first_connected_at,
       round((extract(epoch from l.sales_accepted_at - l.created_at) / 60)::numeric, 1) as speed_to_lead_minutes,
       round((extract(epoch from a.first_attempt_at - l.created_at) / 60)::numeric, 1)  as minutes_to_first_attempt,
       d.deal_id
  from crm_v2.leads l
  join crm_v2.touchpoints t on t.touchpoint_id = l.source_touchpoint_id
  left join reached r   on r.lead_id = l.lead_id
  left join close_row c on c.lead_id = l.lead_id
  left join attempts a  on a.lead_id = l.lead_id
  left join crm_v2.deals d on d.lead_id = l.lead_id;
comment on view crm_v2.v_lead_funnel is
  'Grain: lead. Stage reached flags (forward-only stages), MQL, SQL (qualified), skipped setter, stage and reason at close, speed to lead (SAL timestamp - created_at, first human outbound attempt).';

-- 12d. Deal funnel (closer side). Grain: deal.
--   Opportunity: the first held closer call whose outcome is not disqualified
--   or not_interested (decision 2026-12-01).
--   Awaiting decision: an opportunity with no won/lost decision within 24h of
--   the end of the first held closer call.
create view crm_v2.v_deal_funnel as
with h as (
  select deal_id,
         min(changed_at) filter (where to_stage = 'closer_held')      as closer_held_at,
         min(changed_at) filter (where to_stage = 'contract_signed')  as contract_signed_at,
         min(changed_at) filter (where to_status = 'won')             as won_at,
         max(changed_at) filter (where to_status = 'lost')            as lost_at
    from crm_v2.deal_history
   group by deal_id
), first_call as (
  select distinct on (deal_id) deal_id, appointment_id as first_held_call_id, actual_start as first_held_call_at,
         coalesce(ended_at, actual_start) as first_held_call_ended_at, outcome as first_held_outcome, host_rep_id as first_call_closer_id
    from crm_v2.appointments
   where appointment_type = 'closer_call' and status = 'showed'
   order by deal_id, actual_start, appointment_id
), opp as (
  select deal_id, min(actual_start) as opportunity_at
    from crm_v2.appointments
   where appointment_type = 'closer_call' and status = 'showed'
     and coalesce(outcome, '') not in ('disqualified', 'not_interested')
   group by deal_id
), close_row as (
  select distinct on (dh.deal_id) dh.deal_id, dh.to_stage as stage_at_close, dh.reason_code as close_reason_code
    from crm_v2.deal_history dh
    join crm_v2.deals d on d.deal_id = dh.deal_id
   where dh.to_status = d.status and d.status <> 'open'
   order by dh.deal_id, dh.changed_at desc, dh.deal_history_id desc
)
select d.deal_id,
       d.contact_id,
       d.lead_id,
       d.deal_type,
       d.parent_contract_id,
       d.offer_id,
       o.business_line,
       d.created_at,
       crm_v2.biz_month(d.created_at)                                   as created_month,
       d.current_stage,
       d.status,
       f.first_held_call_id,
       f.first_held_call_at,
       f.first_held_call_ended_at,
       f.first_held_outcome,
       f.first_call_closer_id,
       h.closer_held_at,
       h.contract_signed_at,
       op.opportunity_at,
       op.opportunity_at is not null                                    as is_opportunity,
       h.won_at,
       crm_v2.biz_month(h.won_at)                                       as won_month,
       case when d.status = 'lost' then h.lost_at end                   as lost_at,
       c.stage_at_close,
       c.close_reason_code,
       rc.category                                                      as close_reason_category,
       -- decided on the call (or within 24h of it)
       coalesce(h.won_at, case when d.status = 'lost' then h.lost_at end)
         <= f.first_held_call_ended_at + interval '24 hours'            as decided_within_24h,
       op.opportunity_at is not null
         and not coalesce(coalesce(h.won_at, case when d.status = 'lost' then h.lost_at end)
                          <= f.first_held_call_ended_at + interval '24 hours', false)
         and (d.status <> 'open' or now() > f.first_held_call_ended_at + interval '24 hours')
                                                                        as entered_awaiting_decision,
       d.status = 'open' and op.opportunity_at is not null
         and now() > f.first_held_call_ended_at + interval '24 hours'   as is_awaiting_decision_now,
       crm_v2.days_between(op.opportunity_at, h.won_at)                 as days_opportunity_to_won,
       crm_v2.days_between(d.created_at, f.first_held_call_at)          as days_booked_to_held
  from crm_v2.deals d
  join crm_v2.offers o on o.offer_id = d.offer_id
  left join h            on h.deal_id = d.deal_id
  left join first_call f on f.deal_id = d.deal_id
  left join opp op       on op.deal_id = d.deal_id
  left join close_row c  on c.deal_id = d.deal_id
  left join crm_v2.reason_codes rc on rc.reason_code = c.close_reason_code;
comment on view crm_v2.v_deal_funnel is
  'Grain: deal. is_opportunity = held closer call not disqualified or not_interested. entered_awaiting_decision = opportunity not decided within 24h of the first held closer call (follow-up eligible). Stage and reason at close for lost deals.';

-- 12e. Where records close, and why (lead and deal pipelines together).
create view crm_v2.v_closed_at_stage as
select 'lead'::text as pipeline, lead_id as record_id, created_month, business_line,
       status::text as outcome, stage_at_close, close_reason_code, rc.category::text as reason_category,
       closed_at, crm_v2.biz_month(closed_at) as closed_month
  from crm_v2.v_lead_funnel lf
  left join crm_v2.reason_codes rc on rc.reason_code = lf.close_reason_code
 where status in ('lost', 'disqualified', 'nurture')
union all
select 'deal', deal_id, created_month, business_line,
       status::text, stage_at_close, close_reason_code, close_reason_category::text,
       lost_at, crm_v2.biz_month(lost_at)
  from crm_v2.v_deal_funnel
 where status = 'lost';
comment on view crm_v2.v_closed_at_stage is
  'Grain: closed lead (lost, disqualified, nurture) or lost deal. Answers "lost at which stage, and why". Lost can happen at any stage because it is a status, not a stage.';

-- 12f. Time spent in each stage (both pipelines).
create view crm_v2.v_stage_durations as
with moves as (
  select 'lead'::text as pipeline, lead_id as record_id, to_stage as stage, changed_at
    from crm_v2.lead_history where from_stage is null or to_stage <> from_stage
  union all
  select 'deal', deal_id, to_stage, changed_at
    from crm_v2.deal_history where from_stage is null or to_stage <> from_stage
)
select pipeline, record_id, stage,
       changed_at                                                        as entered_at,
       lead(changed_at) over w                                           as exited_at,
       crm_v2.hours_between(changed_at, lead(changed_at) over w)         as hours_in_stage
  from moves
window w as (partition by pipeline, record_id order by changed_at);
comment on view crm_v2.v_stage_durations is
  'Grain: pipeline x record x stage visit. exited_at is null while the record still sits in the stage (or closed there). Velocity = median hours_in_stage.';

-- 12g. Installment status (derived, never stored).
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
  'Grain: installment. Status: paid, partially_paid, overdue, upcoming, or void (superseded plan, not paid).';

-- 12h. Contract financials: committed (signing) vs usage fees vs collected.
create view crm_v2.v_contract_financials as
with fees as (
  select f.contract_id,
         coalesce(sum(f.list_amount)     filter (where f.incurred_at <= k.signed_at), 0) as signing_list_value,
         coalesce(sum(f.discount_amount) filter (where f.incurred_at <= k.signed_at), 0) as signing_discount,
         coalesce(sum(f.amount)          filter (where f.incurred_at <= k.signed_at), 0) as signing_value,
         coalesce(sum(f.amount)          filter (where f.incurred_at >  k.signed_at and f.incurred_at <= now()
                                                   and r.fee_type <> 'monthly_recurring'), 0) as usage_fees,
         coalesce(sum(f.amount)          filter (where f.incurred_at >  k.signed_at and f.incurred_at <= now()
                                                   and r.fee_type = 'monthly_recurring'), 0) as recurring_fees,
         coalesce(sum(f.amount)          filter (where f.incurred_at >  k.signed_at and f.incurred_at <= now()
                                                   and r.starts_after_days is not null), 0) as continuation_fees,
         count(*)                         filter (where f.incurred_at <= k.signed_at)    as signing_fee_rows
    from crm_v2.contract_fees f
    join crm_v2.contracts k on k.contract_id = f.contract_id
    join crm_v2.offer_fee_rules r on r.fee_rule_id = f.fee_rule_id
   group by f.contract_id
), cash as (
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
       k.deal_id,
       d.contact_id,
       d.deal_type,
       d.parent_contract_id,
       k.offer_id,
       o.business_line,
       k.closer_rep_id,
       k.signed_at,
       crm_v2.biz_month(k.signed_at)                                         as signed_month,
       k.status,
       d.status = 'won'                                                      as is_won,
       coalesce(fe.signing_list_value, 0)                                    as signing_list_value,
       coalesce(fe.signing_discount, 0)                                      as signing_discount,
       coalesce(fe.signing_value, 0)                                         as signing_value,
       coalesce(fe.usage_fees, 0)                                            as usage_fees_after_signing,
       coalesce(fe.recurring_fees, 0)                                        as recurring_fees_after_signing,
       coalesce(fe.continuation_fees, 0)                                     as continuation_fees,
       coalesce(fe.signing_value, 0) + coalesce(fe.usage_fees, 0) + coalesce(fe.recurring_fees, 0) as total_billed,
       coalesce(fe.signing_fee_rows, 0)                                      as signing_fee_rows,
       coalesce(c.gross_collected, 0)                                        as gross_collected,
       coalesce(c.refunded, 0)                                               as refunded,
       coalesce(c.charged_back, 0)                                           as charged_back,
       coalesce(c.chargeback_reversed, 0)                                    as chargeback_reversed,
       coalesce(c.gross_collected, 0) - coalesce(c.refunded, 0)
         - coalesce(c.charged_back, 0) + coalesce(c.chargeback_reversed, 0)  as net_cash_collected,
       coalesce(c.failed_charges, 0)                                         as failed_charges,
       c.first_payment_at,
       coalesce(op.amount, 0) + coalesce(s.current_plan_due_to_date, 0)
         + coalesce(fe.usage_fees, 0) + coalesce(fe.recurring_fees, 0)   as due_to_date,
       round(coalesce(c.gross_collected, 0)
             / nullif(coalesce(op.amount, 0) + coalesce(s.current_plan_due_to_date, 0) + coalesce(fe.usage_fees, 0) + coalesce(fe.recurring_fees, 0), 0), 4) as collection_rate,
       round(coalesce(c.refunded, 0) / nullif(c.gross_collected, 0), 4)      as refund_rate,
       case when k.status = 'active'
            then greatest(coalesce(fe.signing_value, 0) + coalesce(fe.usage_fees, 0) + coalesce(fe.recurring_fees, 0) - coalesce(c.gross_collected, 0), 0)
            else 0 end                                                       as outstanding_balance,
       case when k.status = 'defaulted'
            then greatest(coalesce(fe.signing_value, 0) + coalesce(fe.usage_fees, 0) + coalesce(fe.recurring_fees, 0) - coalesce(c.gross_collected, 0), 0)
            else 0 end                                                       as written_off,
       coalesce(fe.signing_value, 0) - coalesce(op.amount, 0) - coalesce(s.current_plan_scheduled, 0) as schedule_gap
  from crm_v2.contracts k
  join crm_v2.deals d  on d.deal_id = k.deal_id
  join crm_v2.offers o on o.offer_id = k.offer_id
  left join fees fe             on fe.contract_id = k.contract_id
  left join cash c              on c.contract_id  = k.contract_id
  left join sched s             on s.contract_id  = k.contract_id
  left join paid_on_old_plans op on op.contract_id = k.contract_id;
comment on view crm_v2.v_contract_financials is
  'Grain: contract. signing_value = committed revenue (fees incurred at signing, after discounts). usage_fees_after_signing = later hires and job posts (usage expansion). recurring_fees_after_signing = monthly fees after signing: Ops months 2+ and the training $97/month continuation (retained recurring revenue, not expansion; decision 2026-12-12). continuation_fees = the training part of it. net_cash = charges - refunds - chargebacks + reversals. schedule_gap should be 0 (the payment plan covers the signing value).';

-- 12i. Contract family tree: every contract mapped to the new_business contract it grew from.
create view crm_v2.v_contract_roots as
with recursive tree as (
  select k.contract_id, k.contract_id as root_contract_id, 0 as depth
    from crm_v2.contracts k
    join crm_v2.deals d on d.deal_id = k.deal_id
   where d.deal_type = 'new_business'
  union all
  select k.contract_id, t.root_contract_id, t.depth + 1
    from crm_v2.contracts k
    join crm_v2.deals d on d.deal_id = k.deal_id
    join tree t on t.contract_id = d.parent_contract_id
)
select contract_id, root_contract_id, depth, depth > 0 as is_expansion from tree;
comment on view crm_v2.v_contract_roots is
  'Grain: contract. root_contract_id = the original new_business contract. Upsells and cross-sells of upsells all roll up to the same root, so NRR stays on the original cohort.';

-- 12j. Delivery health and time to first value. Grain: enrollment (won contract).
--   First value (decision 2026-12-01):
--     recruitment offers (free, DIY, DFY): first placement placed_at
--     training offers: first cleared payment AND community join (the later of the two)
--     Ops systems: systems_live_at, the day the systems go live (confirmed 2026-12-02)
--   Onboarding (decision 2026-12-03): only DFY recruitment has an onboarding
--   call. It must happen within 5 days of the win (won timestamp). That is CR7.
create view crm_v2.v_enrollment_health as
with pay as (
  select contract_id, min(resolved_at) as first_payment_at
    from crm_v2.payments where txn_type = 'charge' and status = 'succeeded'
   group by contract_id
), plc as (
  select contract_id, min(placed_at) as first_placement_at, count(*) as placements
    from crm_v2.placements group by contract_id
), onb as (
  select enrollment_id,
         min(booked_at) filter (where rescheduled_from_appointment_id is null) as onboarding_booked_at,
         min(actual_start) filter (where status = 'showed')                   as onboarding_held_at,
         count(*) filter (where status = 'no_show')                           as onboarding_no_shows
    from crm_v2.appointments where appointment_type = 'onboarding_call'
   group by enrollment_id
), fv as (
  select e.enrollment_id,
         case o.first_value_rule
           when 'first_placement' then plc.first_placement_at
           when 'systems_live'    then e.systems_live_at
           when 'payment_and_community' then
             case when e.community_joined_at is not null and pay.first_payment_at is not null
                  then greatest(pay.first_payment_at, e.community_joined_at) end
         end as first_value_at
    from crm_v2.enrollments e
    join crm_v2.offers o on o.offer_id = e.offer_id
    left join pay on pay.contract_id = e.contract_id
    left join plc on plc.contract_id = e.contract_id
)
select e.enrollment_id,
       e.contract_id,
       e.contact_id,
       e.offer_id,
       o.offer_code,
       o.business_line,
       o.first_value_rule,
       o.has_onboarding,
       d.deal_type,
       r.root_contract_id,
       e.started_at                                                        as won_at,
       crm_v2.biz_month(e.started_at)                                      as won_month,
       e.status,
       e.status_changed_at,
       e.status_reason_code,
       e.completed_at,
       onb.onboarding_booked_at,
       onb.onboarding_held_at,
       coalesce(onb.onboarding_no_shows, 0)                                as onboarding_no_shows,
       case when o.has_onboarding
            then coalesce(onb.onboarding_held_at <= e.started_at + interval '5 days', false) end as onboarding_within_5d,
       crm_v2.days_between(e.started_at, onb.onboarding_held_at)           as days_to_onboarding_call,
       pay.first_payment_at,
       e.community_joined_at,
       plc.first_placement_at,
       coalesce(plc.placements, 0)                                         as placements,
       fv.first_value_at,
       crm_v2.days_between(e.started_at, fv.first_value_at)                as days_to_first_value,
       e.status = 'churned' and (fv.first_value_at is null or fv.first_value_at > e.status_changed_at)
                                                                           as churned_before_first_value
  from crm_v2.enrollments e
  join crm_v2.offers o    on o.offer_id = e.offer_id
  join crm_v2.contracts k on k.contract_id = e.contract_id
  join crm_v2.deals d     on d.deal_id = k.deal_id
  left join crm_v2.v_contract_roots r on r.contract_id = e.contract_id
  left join fv  on fv.enrollment_id = e.enrollment_id
  left join pay on pay.contract_id = e.contract_id
  left join plc on plc.contract_id = e.contract_id
  left join onb on onb.enrollment_id = e.enrollment_id;
comment on view crm_v2.v_enrollment_health is
  'Grain: enrollment. Onboarding success for DFY recruitment only (call held within 5 days of the win; NULL for offers without onboarding), time to first value by offer rule, churn before first value.';

-- 12j1. Training retention (decision 2026-12-12). Grain: training enrollment.
--   $497: 90-day program, $97/month continuation starts automatically on day 91;
--         canceling at that point = churn at term end.
--   $5k : 1-year program, $97/month continuation only if the customer opts in;
--         not opting in = completed (counted in the renewal rate, not churn).
create view crm_v2.v_training_retention as
with cont as (
  select f.contract_id,
         count(*)              as continuation_months,
         min(f.billing_month)  as first_continuation_month,
         max(f.billing_month)  as last_continuation_month,
         sum(f.amount)         as continuation_billed
    from crm_v2.contract_fees f
    join crm_v2.offer_fee_rules r on r.fee_rule_id = f.fee_rule_id
   where r.starts_after_days is not null
   group by f.contract_id
), base as (
  select e.enrollment_id, e.contract_id, e.contact_id, o.offer_code, o.program_days, o.continuation_mode,
         e.started_at, e.program_ends_at, e.status, e.status_changed_at, e.status_reason_code, e.completed_at,
         case when e.status = 'churned' then e.status_changed_at end           as churned_at,
         coalesce(c.continuation_months, 0)                                    as continuation_months,
         c.first_continuation_month, c.last_continuation_month,
         coalesce(c.continuation_billed, 0)                                    as continuation_billed
    from crm_v2.enrollments e
    join crm_v2.offers o on o.offer_id = e.offer_id
    left join cont c on c.contract_id = e.contract_id
   where o.business_line = 'training'
)
select b.*,
       crm_v2.biz_month(b.program_ends_at)                                   as term_end_month,
       now() >= b.program_ends_at                                            as term_ended,
       case when now() >= b.program_ends_at
            then coalesce(b.churned_at >= b.program_ends_at, true)
                 and coalesce(b.completed_at >= b.program_ends_at, true) end as active_at_term_end,
       coalesce(b.churned_at < b.program_ends_at, false)                     as churned_during_program,
       b.continuation_months > 0                                             as converted_to_continuation,
       coalesce(b.continuation_mode = 'automatic' and b.continuation_months = 0
                and b.churned_at >= b.program_ends_at, false)                as churned_at_term_end,
       coalesce(b.continuation_mode = 'opt_in' and b.continuation_months = 0
                and b.status = 'completed' and b.completed_at >= b.program_ends_at, false) as declined_continuation,
       case when b.continuation_months > 0 and b.status = 'churned' then b.churned_at end as continuation_churned_at,
       case when b.continuation_months > 0 and b.status = 'completed' then b.completed_at end as continuation_ended_at
  from base b;
comment on view crm_v2.v_training_retention is
  'Grain: training enrollment. Term end (program_ends_at), active at term end (NULL until the term ends), converted to the $97/month continuation, churned at term end ($497 automatic continuation canceled), declined continuation ($5k opt-in not taken: completed, not churn), continuation months billed and continuation churn.';

-- 12j1b. Training retention by month and offer.
--   Term-end cohort (month of program_ends_at): conversion rate = converted / active at term end.
--     $497: term_end_churn_rate = churned at term end / active at term end.
--     $5k : renewal rate = converted / active at term end; decliners completed the program.
--   Continuation book (month of billing): continuing at start = billed in the previous month,
--     continuation churn rate = continuation customers who churned in the month / continuing at start.
create view crm_v2.v_training_retention_monthly as
with months as (
  select term_end_month as month, offer_code from crm_v2.v_training_retention where term_ended
  union
  select crm_v2.biz_month(continuation_churned_at), offer_code from crm_v2.v_training_retention where continuation_churned_at is not null
  union
  select f.billing_month, o.offer_code
    from crm_v2.contract_fees f
    join crm_v2.offer_fee_rules r on r.fee_rule_id = f.fee_rule_id
    join crm_v2.offers o on o.offer_id = r.offer_id
   where r.starts_after_days is not null and f.incurred_at <= now()
), billed as (
  select f.billing_month as month, o.offer_code, f.contract_id, f.amount
    from crm_v2.contract_fees f
    join crm_v2.offer_fee_rules r on r.fee_rule_id = f.fee_rule_id
    join crm_v2.offers o on o.offer_id = r.offer_id
   where r.starts_after_days is not null and f.incurred_at <= now()
)
select m.month,
       m.offer_code,
       (select count(*) from crm_v2.v_training_retention t
         where t.offer_code = m.offer_code and t.term_ended and t.term_end_month = m.month)                         as terms_ended,
       (select count(*) from crm_v2.v_training_retention t
         where t.offer_code = m.offer_code and t.term_ended and t.term_end_month = m.month and t.active_at_term_end) as active_at_term_end,
       (select count(*) from crm_v2.v_training_retention t
         where t.offer_code = m.offer_code and t.term_ended and t.term_end_month = m.month and t.converted_to_continuation) as converted,
       (select count(*) from crm_v2.v_training_retention t
         where t.offer_code = m.offer_code and t.term_ended and t.term_end_month = m.month and t.churned_at_term_end) as churned_at_term_end,
       (select count(*) from crm_v2.v_training_retention t
         where t.offer_code = m.offer_code and t.term_ended and t.term_end_month = m.month and t.declined_continuation) as declined_continuation,
       round((select count(*) filter (where t.converted_to_continuation)::numeric
                     / nullif(count(*) filter (where t.active_at_term_end), 0)
                from crm_v2.v_training_retention t
               where t.offer_code = m.offer_code and t.term_ended and t.term_end_month = m.month), 4)            as continuation_rate,
       round((select count(*) filter (where t.churned_at_term_end)::numeric
                     / nullif(count(*) filter (where t.active_at_term_end), 0)
                from crm_v2.v_training_retention t
               where t.offer_code = m.offer_code and t.term_ended and t.term_end_month = m.month
                 and t.continuation_mode = 'automatic'), 4)                                                    as term_end_churn_rate,
       (select count(distinct b.contract_id) from billed b
         where b.offer_code = m.offer_code and b.month = (m.month - interval '1 month')::date)                     as continuing_at_start,
       (select count(distinct b.contract_id) from billed b
         where b.offer_code = m.offer_code and b.month = m.month)                                                  as continuing_billed,
       (select count(*) from crm_v2.v_training_retention t
         where t.offer_code = m.offer_code and crm_v2.biz_month(t.continuation_churned_at) = m.month)              as continuation_churned,
       round((select count(*) from crm_v2.v_training_retention t
               where t.offer_code = m.offer_code and crm_v2.biz_month(t.continuation_churned_at) = m.month)::numeric
             / nullif((select count(distinct b.contract_id) from billed b
                        where b.offer_code = m.offer_code and b.month = (m.month - interval '1 month')::date), 0), 4) as continuation_churn_rate,
       coalesce((select sum(b.amount) from billed b where b.offer_code = m.offer_code and b.month = m.month), 0)   as continuation_mrr
  from months m;
comment on view crm_v2.v_training_retention_monthly is
  'Grain: month x training offer. Term-end cohort: terms ended, active at term end, converted to the $97/month continuation, churned at term end ($497), declined ($5k, not churn), continuation_rate (renewal rate for the $5k). Continuation book: continuing at start, billed, continuation churn and churn rate, continuation MRR (recurring kept revenue, not expansion).';

-- 12j2. Placements: closer earnings toward the cap, accrued fee, completion and guarantee.
create view crm_v2.v_placements as
with chain as (
  select p.root_placement_id,
         sum(e.counted_amount)  as chain_counted_earnings,
         sum(e.accrued_fee)     as chain_accrued_fee
    from crm_v2.closer_earnings e
    join crm_v2.placements p on p.placement_id = e.placement_id
   group by p.root_placement_id
), own as (
  select placement_id, sum(amount) as earnings_reported, sum(accrued_fee) as accrued_fee, max(earned_at) as last_earned_at
    from crm_v2.closer_earnings group by placement_id
), flat as (
  select placement_id, sum(amount) as flat_fee
    from crm_v2.contract_fees where closer_earning_id is null and placement_id is not null
   group by placement_id
)
select p.placement_id,
       p.contract_id,
       p.hire_role,
       p.candidate_name,
       p.placed_at,
       p.replaces_placement_id,
       p.root_placement_id,
       r.fee_code                                                          as closer_plan,
       r.percent_rate,
       r.earnings_cap,
       coalesce(o.earnings_reported, 0)                                    as earnings_reported,
       coalesce(c.chain_counted_earnings, 0)                               as chain_earnings_toward_cap,
       r.earnings_cap - coalesce(c.chain_counted_earnings, 0)              as earnings_left_to_cap,
       coalesce(o.accrued_fee, 0)                                          as accrued_fee,
       coalesce(c.chain_accrued_fee, 0)                                    as chain_accrued_fee,
       round(r.percent_rate * r.earnings_cap, 2)                           as max_fee,
       coalesce(f.flat_fee, 0)                                             as flat_fee,
       p.completed_at,
       crm_v2.days_between(p.placed_at, p.completed_at)                    as days_to_complete,
       p.ended_at,
       p.end_reason_code,
       ofr.has_replacement_guarantee                                       as has_guarantee,
       case when not ofr.has_replacement_guarantee then null
            when p.hire_role = 'closer' then p.completed_at
            else p.placed_at + interval '30 days' end                      as guarantee_ends_at,
       ofr.has_replacement_guarantee
         and case when p.hire_role = 'closer' then p.completed_at is null and p.ended_at is null
                  else p.ended_at is null and now() <= p.placed_at + interval '30 days' end as guarantee_active,
       ofr.has_replacement_guarantee and p.ended_at is not null
         and case when p.hire_role = 'closer' then p.completed_at is null
                  else p.ended_at <= p.placed_at + interval '30 days' end  as left_under_guarantee,
       exists (select 1 from crm_v2.placements x where x.replaces_placement_id = p.placement_id) as was_replaced,
       rf.price_pending                                                    as role_fee_price_pending
  from crm_v2.placements p
  join crm_v2.contracts k on k.contract_id = p.contract_id
  join crm_v2.offers ofr  on ofr.offer_id = k.offer_id
  left join crm_v2.offer_fee_rules r on r.fee_rule_id = p.fee_rule_id
  left join chain c on c.root_placement_id = p.root_placement_id
  left join own o   on o.placement_id = p.placement_id
  left join flat f  on f.placement_id = p.placement_id
  left join crm_v2.offer_fee_rules rf
         on rf.offer_id = k.offer_id and rf.fee_type = 'per_hire_flat' and rf.hire_role = p.hire_role;
comment on view crm_v2.v_placements is
  'Grain: placement. Closers: earnings toward the plan cap (shared across a replacement chain), fee accrued so far, completion when the cap is reached, max fee = rate x cap. Guarantee (DFY recruitment only, decision 2026-12-03): 30 days for setters, CSMs and sales managers; until completion for closers. Free and DIY placements have no guarantee (has_guarantee false, guarantee columns NULL or false).';

-- 12k. Bowtie lifecycle per contact (derived, forward only).
create view crm_v2.v_contact_lifecycle as
with l as (
  select contact_id, min(created_at) as lead_at, min(mql_at) as mql_at
    from crm_v2.leads group by contact_id
), s as (
  select l.contact_id, min(h.changed_at) as sql_at
    from crm_v2.lead_history h join crm_v2.leads l on l.lead_id = h.lead_id
   where h.to_status = 'qualified' group by l.contact_id
), op as (
  select contact_id, min(opportunity_at) as opportunity_at
    from crm_v2.v_deal_funnel group by contact_id
), w as (
  select d.contact_id,
         min(h.changed_at)                                                 as customer_at,
         min(h.changed_at) filter (where d.deal_type <> 'new_business')    as expansion_at
    from crm_v2.deal_history h join crm_v2.deals d on d.deal_id = h.deal_id
   where h.to_status = 'won' group by d.contact_id
), act as (
  select contact_id, min(first_value_at) as active_at,
         bool_or(status in ('active', 'paused')) as has_live_enrollment
    from crm_v2.v_enrollment_health group by contact_id
), ev as (
  select referred_by_contact_id as contact_id, min(touched_at) as evangelist_at, count(distinct contact_id) as people_referred
    from crm_v2.touchpoints where referred_by_contact_id is not null
   group by referred_by_contact_id
), stamped as (
  select c.contact_id, c.is_partner,
         c.created_at as prospect_at, l.lead_at, l.mql_at, s.sql_at, op.opportunity_at,
         w.customer_at, w.customer_at as onboarding_at, act.active_at, w.expansion_at,
         ev.evangelist_at, coalesce(ev.people_referred, 0) as people_referred, act.has_live_enrollment
    from crm_v2.contacts c
    left join l   on l.contact_id   = c.contact_id
    left join s   on s.contact_id   = c.contact_id
    left join op  on op.contact_id  = c.contact_id
    left join w   on w.contact_id   = c.contact_id
    left join act on act.contact_id = c.contact_id
    left join ev  on ev.contact_id  = c.contact_id
)
select st.*,
       case when evangelist_at   is not null then 'evangelist'
            when expansion_at    is not null then 'expansion_customer'
            when active_at       is not null then 'active'
            when customer_at     is not null then 'onboarding'
            when opportunity_at  is not null then 'opportunity'
            when sql_at          is not null then 'sql'
            when mql_at          is not null then 'mql'
            when lead_at         is not null then 'lead'
            else 'prospect' end                                            as lifecycle_stage,
       evangelist_at is not null and customer_at is null                   as is_non_client_evangelist
  from stamped st;
comment on view crm_v2.v_contact_lifecycle is
  'Grain: contact. Bowtie lifecycle: prospect > lead > mql > sql > opportunity > customer (= onboarding entry) > active (first value) > expansion_customer, plus evangelist (anyone who referred someone, client or not). Each *_at is the first time the contact reached that stage.';

-- 12l. Customer value (realized LTV). Grain: contact with at least one won contract.
create view crm_v2.v_customer_value as
select f.contact_id,
       min(f.signed_at)                                                 as first_signed_at,
       count(*)                                                         as won_contracts,
       count(*) filter (where f.deal_type <> 'new_business')            as expansion_contracts,
       sum(f.signing_value)                                             as committed_revenue,
       sum(f.usage_fees_after_signing)                                  as usage_fees,
       sum(f.recurring_fees_after_signing)                              as recurring_fees,
       sum(f.continuation_fees)                                         as continuation_fees,
       sum(f.total_billed)                                              as total_billed,
       sum(f.net_cash_collected)                                        as net_cash_ltv,
       sum(f.refunded + f.charged_back - f.chargeback_reversed)         as refunds_and_chargebacks
  from crm_v2.v_contract_financials f
 where f.is_won
 group by f.contact_id;
comment on view crm_v2.v_customer_value is
  'Grain: customer (contact). Realized LTV = net cash collected across all won contracts, including expansion and usage fees.';

-- 12m. Bowtie left side by month (VM1 to VM7, CR1 to CR6, time deltas).
--   CR1 uses the contact cohort created in the month (prospect to lead).
--   CR2 to CR6 use the lead cohort created in the month; each later step is
--   counted for those same leads whenever it happens (cohort view).
create view crm_v2.v_bowtie_left_monthly as
with prospects as (
  select crm_v2.biz_month(c.created_at) as month,
         count(*)                                             as prospects,
         count(lc.lead_at)                                    as prospects_to_lead,
         percentile_cont(0.5) within group (order by crm_v2.days_between(c.created_at, lc.lead_at)) as median_days_prospect_to_lead
    from crm_v2.contacts c
    join crm_v2.v_contact_lifecycle lc on lc.contact_id = c.contact_id
   group by 1
), cohort as (
  select lf.created_month as month,
         count(*)                                                     as leads,
         count(*) filter (where lf.is_mql)                            as mqls,
         count(*) filter (where lf.is_mql and lf.sales_accepted_at is not null) as mqls_worked,
         count(*) filter (where lf.is_mql and lf.sales_accepted_at <= lf.mql_at + interval '5 minutes') as mqls_worked_5min,
         count(*) filter (where lf.is_mql and lf.sales_accepted_at <= lf.mql_at + interval '1 hour')    as mqls_worked_1h,
         count(*) filter (where lf.is_sql)                            as sqls,
         count(*) filter (where df.is_opportunity)                    as opportunities,
         count(*) filter (where df.status = 'won')                    as wins,
         coalesce(sum(cf.signing_value) filter (where df.status = 'won'), 0) as committed_revenue,
         percentile_cont(0.5) within group (order by crm_v2.days_between(lf.created_at, lf.mql_at))         as median_days_lead_to_mql,
         percentile_cont(0.5) within group (order by lf.speed_to_lead_minutes)                               as median_speed_to_lead_minutes,
         percentile_cont(0.5) within group (order by crm_v2.days_between(lf.mql_at, lf.qualified_at))       as median_days_mql_to_sql,
         percentile_cont(0.5) within group (order by crm_v2.days_between(lf.qualified_at, df.opportunity_at)) as median_days_sql_to_opportunity,
         percentile_cont(0.5) within group (order by df.days_opportunity_to_won)                             as median_days_opportunity_to_won
    from crm_v2.v_lead_funnel lf
    left join crm_v2.v_deal_funnel df        on df.lead_id = lf.lead_id
    left join crm_v2.v_contract_financials cf on cf.deal_id = df.deal_id
   group by lf.created_month
), months as (
  select month from prospects union select month from cohort
)
select m.month,
       coalesce(p.prospects, 0)                                       as vm1_prospects,
       coalesce(c.leads, 0)                                           as vm2_leads,
       coalesce(c.mqls, 0)                                            as vm3_mqls,
       coalesce(c.sqls, 0)                                            as vm4_sqls,
       coalesce(c.opportunities, 0)                                   as vm5_opportunities,
       coalesce(c.wins, 0)                                            as vm6_wins,
       coalesce(c.committed_revenue, 0)                               as vm7_committed_revenue,
       round(p.prospects_to_lead::numeric / nullif(p.prospects, 0), 4) as cr1_prospect_to_lead,
       round(c.mqls::numeric          / nullif(c.leads, 0), 4)         as cr2_lead_to_mql,
       round(c.sqls::numeric          / nullif(c.mqls, 0), 4)          as cr3_mql_to_sql,
       round(c.opportunities::numeric / nullif(c.sqls, 0), 4)          as cr4_sql_to_opportunity,
       round(c.wins::numeric          / nullif(c.opportunities, 0), 4) as cr5_win_rate,
       round(c.committed_revenue      / nullif(c.wins, 0), 2)          as cr6_avg_committed_per_win,
       round(c.mqls_worked::numeric      / nullif(c.mqls, 0), 4)       as sal_acceptance_rate,
       round(c.mqls_worked_5min::numeric / nullif(c.mqls, 0), 4)       as sal_within_5min_rate,
       round(c.mqls_worked_1h::numeric   / nullif(c.mqls, 0), 4)       as sal_within_1h_rate,
       round(p.median_days_prospect_to_lead::numeric, 2)               as dt1_median_days_prospect_to_lead,
       round(c.median_days_lead_to_mql::numeric, 2)                    as dt2_median_days_lead_to_mql,
       round(c.median_speed_to_lead_minutes::numeric, 1)               as dt2b_median_speed_to_lead_minutes,
       round(c.median_days_mql_to_sql::numeric, 2)                     as dt3_median_days_mql_to_sql,
       round(c.median_days_sql_to_opportunity::numeric, 2)             as dt4_median_days_sql_to_opportunity,
       round(c.median_days_opportunity_to_won::numeric, 2)             as dt5_median_days_opportunity_to_won
  from months m
  left join prospects p on p.month = m.month
  left join cohort c    on c.month = m.month;
comment on view crm_v2.v_bowtie_left_monthly is
  'Grain: month. Left side of the bowtie. VM = volume, CR = conversion (output / input), dt = median time between steps. CR1 on the contact cohort of the month; CR2 to CR6 on the lead cohort of the month (later steps counted whenever they happen).';

-- 12n. Bowtie right side by win cohort (new_business wins in the month).
--   CR7 onboarding success = DFY recruitment wins with the onboarding call held
--       within 5 days of the win / DFY recruitment wins (decision 2026-12-03)
--   Retained base (decision 2026-12-12) = committed revenue + retained recurring revenue
--       (Ops months 2+ and training $97/month continuation, on the original and expansion contracts)
--   CR8 GRR  = (retained base - refunds - net chargebacks - written-off defaults on the original contract) / retained base
--   CR9 expansion = (hire and job post usage fees + won upsell and cross-sell contracts at signing, net of their losses)
--       / (started revenue + retained recurring revenue)
--   NRR = (retained base - original losses + net expansion) / retained base
--   No time window on expansion (decision 2026-12-01): cumulative to date.
create view crm_v2.v_bowtie_right_monthly as
with root as (
  select eh.contract_id, eh.won_month, eh.won_at, eh.has_onboarding, eh.onboarding_within_5d, eh.first_value_at,
         eh.days_to_first_value, eh.churned_before_first_value, f.signing_value,
         f.refunded + f.charged_back - f.chargeback_reversed + f.written_off as root_losses,
         f.usage_fees_after_signing as root_usage, f.recurring_fees_after_signing as root_recurring,
         f.continuation_fees as root_continuation, f.net_cash_collected as root_cash
    from crm_v2.v_enrollment_health eh
    join crm_v2.v_contract_financials f on f.contract_id = eh.contract_id
   where eh.deal_type = 'new_business'
), exp as (
  select r.root_contract_id,
         sum(f.signing_value + f.usage_fees_after_signing
             - (f.refunded + f.charged_back - f.chargeback_reversed + f.written_off)) as expansion_net,   -- months 2+ are retained, not expansion
         sum(f.net_cash_collected)                                                     as expansion_cash,
         sum(f.recurring_fees_after_signing)                                           as expansion_recurring,
         sum(f.continuation_fees)                                                      as expansion_continuation,
         min(eh.won_at)                                                                as first_expansion_won_at
    from crm_v2.v_contract_roots r
    join crm_v2.v_contract_financials f on f.contract_id = r.contract_id
    join crm_v2.v_enrollment_health eh  on eh.contract_id = r.contract_id
   where r.is_expansion
   group by r.root_contract_id
)
select root.won_month                                                         as cohort_month,
       count(*)                                                               as vm6_customers,
       sum(root.signing_value)                                                as vm7_committed_revenue,
       count(*) filter (where root.has_onboarding)                            as dfy_recruitment_customers,
       count(*) filter (where root.onboarding_within_5d)                      as onboarding_calls_within_5d,
       round(count(*) filter (where root.onboarding_within_5d)::numeric
             / nullif(count(*) filter (where root.has_onboarding), 0), 4)     as cr7_onboarding_success,
       round(count(*) filter (where root.first_value_at is not null)::numeric / count(*), 4) as reached_first_value_rate,
       round((percentile_cont(0.5) within group (order by root.days_to_first_value))::numeric, 2) as dt7_median_days_to_first_value,
       sum(root.signing_value) - coalesce(sum(root.signing_value) filter (where root.churned_before_first_value), 0) as vm8_started_revenue,
       sum(root.root_recurring) + coalesce(sum(e.expansion_recurring), 0)     as retained_recurring_revenue,
       sum(root.signing_value) + sum(root.root_recurring) + coalesce(sum(e.expansion_recurring), 0) as retained_base,
       sum(root.root_losses)                                                  as original_contract_losses,
       round(greatest(sum(root.signing_value) + sum(root.root_recurring) + coalesce(sum(e.expansion_recurring), 0) - sum(root.root_losses), 0)
             / nullif(sum(root.signing_value) + sum(root.root_recurring) + coalesce(sum(e.expansion_recurring), 0), 0), 4) as cr8_grr,
       sum(root.root_usage) + coalesce(sum(e.expansion_net), 0)               as expansion_revenue,
       count(*) filter (where e.root_contract_id is not null or root.root_usage > 0) as customers_expanded,
       round((sum(root.root_usage) + coalesce(sum(e.expansion_net), 0))
             / nullif(sum(root.signing_value) - coalesce(sum(root.signing_value) filter (where root.churned_before_first_value), 0)
                      + sum(root.root_recurring) + coalesce(sum(e.expansion_recurring), 0), 0), 4) as cr9_expansion,
       round((sum(root.signing_value) + sum(root.root_recurring) + coalesce(sum(e.expansion_recurring), 0)
              - sum(root.root_losses) + sum(root.root_usage) + coalesce(sum(e.expansion_net), 0))
             / nullif(sum(root.signing_value) + sum(root.root_recurring) + coalesce(sum(e.expansion_recurring), 0), 0), 4) as nrr,
       sum(root.root_continuation) + coalesce(sum(e.expansion_continuation), 0) as continuation_revenue,
       sum(root.root_cash) + coalesce(sum(e.expansion_cash), 0)               as vm9_net_cash_collected,
       round((sum(root.root_cash) + coalesce(sum(e.expansion_cash), 0)) / count(*), 2) as vm10_ltv_per_customer,
       round((percentile_cont(0.5) within group (order by crm_v2.days_between(root.won_at, e.first_expansion_won_at)))::numeric, 2) as dt9_median_days_to_expansion
  from root
  left join exp e on e.root_contract_id = root.contract_id
 group by root.won_month;
comment on view crm_v2.v_bowtie_right_monthly is
  'Grain: win cohort month (new_business). Right side of the bowtie: CR7 onboarding success (DFY recruitment only: onboarding call within 5 days of the win / DFY recruitment customers; NULL in months with none), first value and time to first value, CR8 GRR, CR9 expansion, NRR, net cash and LTV. Expansion has no time window and includes usage fees (extra hires, job posts) plus upsell and cross-sell contracts at signing. Ops months 2+ and the training $97/month continuation are retained recurring revenue (decision 2026-12-12): part of the retained base in GRR and NRR, never expansion.';

-- 12o. Follow-up effectiveness, deal grain.
--   Eligible = deals that entered "awaiting decision" (opportunity not decided
--   within 24h of the first held closer call). Deals closed on the call never
--   need a follow-up, so including them would make follow-ups look bad.
--   Follow-up touches = completed follow_up tasks + extra held closer calls,
--   after the first held call and before the decision.
create view crm_v2.v_followup_deals as
with base as (
  select deal_id, contact_id, offer_id, deal_type, status, first_held_call_at, first_held_call_ended_at,
         first_call_closer_id, won_at, lost_at, coalesce(won_at, lost_at) as decided_at
    from crm_v2.v_deal_funnel
   where entered_awaiting_decision
), fu as (
  select t.deal_id, t.task_id, t.created_at, t.due_at, t.status, t.completed_at,
         t.status = 'completed' and t.completed_at <= t.due_at as on_time
    from crm_v2.tasks t
    join base b on b.deal_id = t.deal_id
   where t.task_type = 'follow_up'
     and t.created_at >= b.first_held_call_at
     and (t.completed_at is null or t.completed_at <= coalesce(b.decided_at, 'infinity'))
), fu_agg as (
  select deal_id,
         count(*) filter (where status = 'completed')                     as followups_completed,
         count(*) filter (where on_time)                                  as followups_on_time,
         count(*) filter (where status = 'completed' and not on_time)     as followups_late,
         count(*) filter (where status = 'open' and due_at < now())       as followups_overdue_open,
         min(completed_at)                                                as first_followup_task_at
    from fu group by deal_id
), first_fu as (
  select distinct on (deal_id) deal_id, on_time as first_followup_on_time
    from fu where status = 'completed'
   order by deal_id, completed_at, task_id
), calls as (
  select a.deal_id, count(*) as followup_calls_held, min(a.actual_start) as first_followup_call_at
    from crm_v2.appointments a
    join base b on b.deal_id = a.deal_id
   where a.appointment_type = 'closer_call' and a.status = 'showed'
     and a.actual_start > b.first_held_call_at
     and a.actual_start <= coalesce(b.decided_at, 'infinity')
   group by a.deal_id
)
select b.*,
       coalesce(fa.followups_completed, 0)                                  as followups_completed,
       coalesce(fa.followups_on_time, 0)                                    as followups_on_time,
       coalesce(fa.followups_late, 0)                                       as followups_late,
       coalesce(fa.followups_overdue_open, 0)                               as followups_overdue_open,
       coalesce(c.followup_calls_held, 0)                                   as followup_calls_held,
       coalesce(fa.followups_completed, 0) + coalesce(c.followup_calls_held, 0) as followup_touches,
       coalesce(fa.followups_completed, 0) + coalesce(c.followup_calls_held, 0) > 0 as had_follow_up,
       least(fa.first_followup_task_at, c.first_followup_call_at)           as first_follow_up_at,
       crm_v2.days_between(b.first_held_call_ended_at, least(fa.first_followup_task_at, c.first_followup_call_at)) as days_to_first_follow_up,
       ff.first_followup_on_time,
       b.status <> 'open'                                                   as is_decided,
       b.status = 'won'                                                     as is_won
  from base b
  left join fu_agg fa  on fa.deal_id = b.deal_id
  left join first_fu ff on ff.deal_id = b.deal_id
  left join calls c    on c.deal_id = b.deal_id;
comment on view crm_v2.v_followup_deals is
  'Grain: deal that entered awaiting decision. Follow-up touches, timing and on-time completion before the decision.';

-- 12p. Follow-up effectiveness summary (one row). Correlation, not causation:
--   reps follow up more on deals that already look likely to close.
create view crm_v2.v_followup_effectiveness as
select count(*)                                                                    as eligible_deals,
       count(*) filter (where is_decided)                                          as decided_deals,
       count(*) filter (where is_won)                                              as won_deals,
       round(count(*) filter (where is_won)::numeric / nullif(count(*) filter (where is_decided), 0), 4) as recovery_rate,
       round(count(*) filter (where is_won and had_follow_up)::numeric
             / nullif(count(*) filter (where is_decided and had_follow_up), 0), 4)     as win_rate_with_follow_up,
       round(count(*) filter (where is_won and not had_follow_up)::numeric
             / nullif(count(*) filter (where is_decided and not had_follow_up), 0), 4) as win_rate_without_follow_up,
       round(avg(followup_touches) filter (where is_won), 2)                       as avg_follow_ups_to_win,
       percentile_cont(0.5) within group (order by followup_touches) filter (where is_won) as median_follow_ups_to_win,
       round(sum(followups_on_time)::numeric
             / nullif(sum(followups_completed) + sum(followups_overdue_open), 0), 4)  as on_time_completion_rate,
       round(count(*) filter (where is_won and first_followup_on_time)::numeric
             / nullif(count(*) filter (where is_decided and first_followup_on_time), 0), 4)     as win_rate_first_follow_up_on_time,
       round(count(*) filter (where is_won and not first_followup_on_time)::numeric
             / nullif(count(*) filter (where is_decided and not first_followup_on_time), 0), 4) as win_rate_first_follow_up_late,
       round((percentile_cont(0.5) within group (order by days_to_first_follow_up))::numeric, 2) as median_days_call_to_first_follow_up
  from crm_v2.v_followup_deals;
comment on view crm_v2.v_followup_effectiveness is
  'One row. Recovery rate = won / decided among awaiting-decision deals. Win rate with vs without follow-up, follow-ups to win, on-time completion, win rate when the first follow-up was on time vs late, days from call to first follow-up. Correlation only, not proof that follow-ups cause wins.';

create view crm_v2.v_followup_by_count as
select case when followup_touches >= 4 then '4+' else followup_touches::text end as follow_up_touches,
       count(*)                                                                    as eligible_deals,
       count(*) filter (where is_decided)                                          as decided_deals,
       count(*) filter (where is_won)                                              as won_deals,
       round(count(*) filter (where is_won)::numeric / nullif(count(*) filter (where is_decided), 0), 4) as win_rate
  from crm_v2.v_followup_deals
 group by 1;
comment on view crm_v2.v_followup_by_count is
  'Grain: number of follow-up touches (0, 1, 2, 3, 4+). Win rate curve: where do extra follow-ups stop paying off?';

-- 12q. Attribution weights, two scopes (decision 3).
--   scope 'lead' : every lead; touches after the previous lead of the same
--                  contact, up to and including lead creation.
--   scope 'sale' : won new_business deals; ALL touches after the previous lead,
--                  up to the won moment. Used for customers, revenue, CAC, ROAS.
--   Expansion deals are not attributed to marketing (they come from delivery).
--   Direct visits are kept in every model, including last touch.
create view crm_v2.v_attribution_touch_weights as
with lw as (
  select l.lead_id, l.contact_id, l.created_at,
         lag(l.created_at) over (partition by l.contact_id order by l.created_at, l.lead_id) as prev_created_at,
         df.deal_id, df.won_at
    from crm_v2.leads l
    left join crm_v2.v_deal_funnel df on df.lead_id = l.lead_id and df.deal_type = 'new_business' and df.status = 'won'
), windows as (
  select lead_id, null::bigint as deal_id, contact_id, prev_created_at, 'lead'::text as scope, created_at as cutoff from lw
  union all
  select lead_id, deal_id, contact_id, prev_created_at, 'sale', won_at from lw where won_at is not null
), eligible as (
  select w.lead_id, w.deal_id, w.scope,
         t.touchpoint_id, t.touched_at, t.channel_code, t.campaign_id,
         row_number() over (partition by w.lead_id, w.scope order by t.touched_at, t.touchpoint_id) as touch_position,
         count(*)     over (partition by w.lead_id, w.scope)                                        as touch_count
    from windows w
    join crm_v2.touchpoints t
      on t.contact_id = w.contact_id
     and t.touched_at <= w.cutoff
     and (w.prev_created_at is null or t.touched_at > w.prev_created_at)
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
  'Grain: lead x scope x eligible touch. Weights sum to 1 per lead, scope and model. Position based = 40% first, 40% last, 20% spread over the middle.';

create view crm_v2.v_attribution_credits as
select w.lead_id, w.deal_id, w.scope, w.touchpoint_id, w.channel_code, w.campaign_id, m.model, m.weight
  from crm_v2.v_attribution_touch_weights w
 cross join lateral (values
   ('first_touch',    w.first_touch_weight),
   ('last_touch',     w.last_touch_weight),
   ('linear',         w.linear_weight),
   ('position_based', w.position_based_weight)) as m(model, weight)
 where m.weight > 0;
comment on view crm_v2.v_attribution_credits is
  'Grain: lead x scope x touch x model. Sum of weight per lead, scope and model = 1.';

-- 12r. Rep pay by month, with a cost bucket.
--   acquisition: pay tied to a new_business contract, or pay not tied to a contract
--                for a rep who held a setter, closer or manager role that month
--   expansion:   pay tied to an upsell or cross-sell contract
--   delivery:    pay not tied to a contract for customer success only reps
--   Only acquisition pay goes into fully loaded CAC.
create view crm_v2.v_rep_comp_monthly as
with items as (
  select crm_v2.biz_month(c.earned_at) as month, c.comp_id, c.rep_id, c.comp_type, c.contract_id,
         case when c.comp_type = 'clawback' then -c.amount else c.amount end as amount
    from crm_v2.rep_compensation c
   where c.comp_type <> 'base_pay'
  union all
  select m.month::date, c.comp_id, c.rep_id, c.comp_type, null::bigint,
         round(c.amount
               * (least(c.period_end, (m.month + interval '1 month')::date) - greatest(c.period_start, m.month::date))
               / (c.period_end - c.period_start), 2)
    from crm_v2.rep_compensation c
   cross join lateral generate_series(date_trunc('month', c.period_start), (c.period_end - 1)::timestamp, interval '1 month') as m(month)
   where c.comp_type = 'base_pay'
)
select i.*,
       case when d.deal_type = 'new_business' then 'acquisition'
            when d.deal_type is not null      then 'expansion'
            when exists (select 1 from crm_v2.rep_role_assignments ra
                          where ra.rep_id = i.rep_id and ra.role in ('setter', 'closer', 'manager')
                            and ra.valid_from < (i.month + interval '1 month')::date
                            and (ra.valid_to is null or ra.valid_to > i.month)) then 'acquisition'
            else 'delivery' end as cost_bucket
  from items i
  left join crm_v2.contracts k on k.contract_id = i.contract_id
  left join crm_v2.deals d     on d.deal_id = k.deal_id;
comment on view crm_v2.v_rep_comp_monthly is
  'Grain: pay item x month. Base pay prorated by days across months; other pay counts in the month earned; clawbacks negative. cost_bucket decides what goes into CAC.';

-- 12s. Blended sales cost and CAC per month (no attribution needed).
create view crm_v2.v_sales_cost_monthly as
with months as (
  select date_trunc('month', spend_date)::date as month from crm_v2.ad_spend_daily
  union select month from crm_v2.v_rep_comp_monthly
  union select won_month from crm_v2.v_deal_funnel where won_month is not null
), media as (
  select date_trunc('month', spend_date)::date as month, sum(spend_amount) as media_spend
    from crm_v2.ad_spend_daily group by 1
), comp as (
  select month,
         sum(amount) filter (where cost_bucket = 'acquisition')  as acquisition_comp,
         sum(amount) filter (where cost_bucket = 'expansion')    as expansion_comp,
         sum(amount) filter (where cost_bucket = 'delivery')     as delivery_comp
    from crm_v2.v_rep_comp_monthly group by month
), won as (
  select won_month as month, count(*) as new_customers
    from crm_v2.v_deal_funnel where deal_type = 'new_business' and status = 'won' group by 1
)
select m.month,
       coalesce(md.media_spend, 0)                                  as media_spend,
       coalesce(c.acquisition_comp, 0)                              as acquisition_rep_comp,
       coalesce(c.expansion_comp, 0)                                as expansion_rep_comp,
       coalesce(c.delivery_comp, 0)                                 as delivery_rep_comp,
       coalesce(md.media_spend, 0) + coalesce(c.acquisition_comp, 0) as fully_loaded_acquisition_cost,
       coalesce(w.new_customers, 0)                                 as new_customers,
       round(coalesce(md.media_spend, 0) / nullif(w.new_customers, 0), 2) as blended_cac_media,
       round((coalesce(md.media_spend, 0) + coalesce(c.acquisition_comp, 0)) / nullif(w.new_customers, 0), 2) as blended_cac_fully_loaded
  from months m
  left join media md on md.month = m.month
  left join comp c   on c.month = m.month
  left join won w    on w.month = m.month;
comment on view crm_v2.v_sales_cost_monthly is
  'Grain: month. Media spend plus acquisition rep pay = fully loaded acquisition cost. New customers = new_business deals won in the month. Blended CAC media only and fully loaded.';

-- 12t. Channel economics by month and attribution model.
--   Leads: lead scope, month the lead was created.
--   Customers and revenue: sale scope, month won (cash to date from those contracts).
--   Acquisition rep pay: pay tied to a contract follows that contract's sale-scope
--   weights; pay not tied to a contract is shared by each channel's share of
--   attributed leads that month.
create view crm_v2.v_channel_economics_monthly as
with models as (
  select unnest(array['first_touch', 'last_touch', 'linear', 'position_based']) as model
), spend as (
  select date_trunc('month', s.spend_date)::date as month, c.channel_code, sum(s.spend_amount) as spend
    from crm_v2.ad_spend_daily s
    join crm_v2.campaigns c on c.campaign_id = s.campaign_id
   group by 1, 2
), leads as (
  select crm_v2.biz_month(l.created_at) as month, ac.channel_code, ac.model, sum(ac.weight) as leads
    from crm_v2.v_attribution_credits ac
    join crm_v2.leads l on l.lead_id = ac.lead_id
   where ac.scope = 'lead'
   group by 1, 2, 3
), lead_share as (
  select month, channel_code, model, leads / sum(leads) over (partition by month, model) as share
    from leads
), customers as (
  select f_month.won_month as month, ac.channel_code, ac.model,
         sum(ac.weight)                         as customers,
         sum(ac.weight * f.signing_value)       as committed_revenue,
         sum(ac.weight * f.net_cash_collected)  as net_cash_collected
    from crm_v2.v_attribution_credits ac
    join crm_v2.v_deal_funnel f_month       on f_month.deal_id = ac.deal_id
    join crm_v2.v_contract_financials f     on f.deal_id = ac.deal_id
   where ac.scope = 'sale'
   group by 1, 2, 3
), comp_contract as (
  select rc.month, ac.channel_code, ac.model, sum(rc.amount * ac.weight) as comp
    from crm_v2.v_rep_comp_monthly rc
    join crm_v2.contracts k              on k.contract_id = rc.contract_id
    join crm_v2.v_attribution_credits ac on ac.deal_id = k.deal_id and ac.scope = 'sale'
   where rc.cost_bucket = 'acquisition' and rc.contract_id is not null
   group by 1, 2, 3
), comp_pool as (
  select rc.month, ls.channel_code, ls.model, sum(rc.amount * ls.share) as comp
    from crm_v2.v_rep_comp_monthly rc
    join lead_share ls on ls.month = rc.month
   where rc.cost_bucket = 'acquisition' and rc.contract_id is null
   group by 1, 2, 3
), keys as (
  select month, channel_code, m.model from spend cross join models m
  union select month, channel_code, model from leads
  union select month, channel_code, model from customers
  union select month, channel_code, model from comp_contract
  union select month, channel_code, model from comp_pool
)
select k.month,
       k.channel_code,
       ch.is_paid,
       k.model,
       coalesce(s.spend, 0)                                                     as media_spend,
       round(coalesce(cc.comp, 0) + coalesce(cp.comp, 0), 2)                    as rep_comp_allocated,
       round(coalesce(s.spend, 0) + coalesce(cc.comp, 0) + coalesce(cp.comp, 0), 2) as fully_loaded_cost,
       round(coalesce(l.leads, 0), 2)                                           as leads,
       round(coalesce(c.customers, 0), 2)                                       as customers,
       round(coalesce(c.committed_revenue, 0), 2)                               as committed_revenue,
       round(coalesce(c.net_cash_collected, 0), 2)                              as net_cash_collected,
       round(s.spend / nullif(l.leads, 0), 2)                                   as cost_per_lead,
       round(s.spend / nullif(c.customers, 0), 2)                               as cac_media,
       round((coalesce(s.spend, 0) + coalesce(cc.comp, 0) + coalesce(cp.comp, 0))
             / nullif(c.customers, 0), 2)                                       as cac_fully_loaded,
       round(c.net_cash_collected / nullif(s.spend, 0), 2)                      as roas_cash,
       round(c.committed_revenue  / nullif(s.spend, 0), 2)                      as roas_committed
  from keys k
  join crm_v2.marketing_channels ch on ch.channel_code = k.channel_code
  left join spend s          on s.month  = k.month and s.channel_code  = k.channel_code
  left join leads l          on l.month  = k.month and l.channel_code  = k.channel_code and l.model  = k.model
  left join customers c      on c.month  = k.month and c.channel_code  = k.channel_code and c.model  = k.model
  left join comp_contract cc on cc.month = k.month and cc.channel_code = k.channel_code and cc.model = k.model
  left join comp_pool cp     on cp.month = k.month and cp.channel_code = k.channel_code and cp.model = k.model;
comment on view crm_v2.v_channel_economics_monthly is
  'Grain: month x channel x attribution model. cac_media = media spend / attributed customers; cac_fully_loaded = (media + allocated acquisition rep pay) / attributed customers. ROAS = attributed revenue / media spend.';

-- 12u. Pipeline forecast for open deals.
--   Probability per stage = won / decided among deals that reached the stage,
--   once at least 20 deals have been decided; otherwise the seeded default.
create view crm_v2.v_pipeline_forecast as
with reached as (
  select distinct h.deal_id, h.to_stage as stage
    from crm_v2.deal_history h
), learned as (
  select r.stage,
         count(*) filter (where d.status <> 'open') as decided,
         count(*) filter (where d.status = 'won')   as won
    from reached r join crm_v2.deals d on d.deal_id = r.deal_id
   group by r.stage
)
select d.deal_id,
       d.contact_id,
       d.deal_type,
       d.offer_id,
       d.current_stage,
       d.last_changed_at                                                  as stage_entered_at,
       crm_v2.days_between(d.last_changed_at, now())                      as days_in_stage,
       df.is_awaiting_decision_now,
       crm_v2.offer_signing_price(d.offer_id)                             as expected_signing_value,
       case when l.decided >= 20 then round(l.won::numeric / l.decided, 3)
            else s.default_probability end                                as win_probability,
       l.decided >= 20                                                    as probability_is_learned,
       round(crm_v2.offer_signing_price(d.offer_id)
             * case when l.decided >= 20 then l.won::numeric / l.decided else s.default_probability end, 2) as weighted_value
  from crm_v2.deals d
  join crm_v2.pipeline_stages s  on s.stage_code = d.current_stage
  join crm_v2.v_deal_funnel df   on df.deal_id = d.deal_id
  left join learned l            on l.stage = d.current_stage
 where d.status = 'open';
comment on view crm_v2.v_pipeline_forecast is
  'Grain: open deal. Weighted pipeline = list signing price x stage win probability (learned from history once 20 deals at that stage are decided). Usage fees (hires, extra months) are not forecast here.';

-- 12v. Data quality checks: every row is a problem to fix.
create view crm_v2.v_dq_issues as
select 'appointment_not_resolved' as issue, 'appointment' as entity, a.appointment_id as entity_id,
       'still scheduled 24h after its end time' as detail
  from crm_v2.appointments a
 where a.status = 'scheduled' and a.scheduled_end < now() - interval '24 hours'
union all
select 'confirmation_not_resolved', 'appointment', a.appointment_id,
       'confirmation was requested but is still pending after the call slot'
  from crm_v2.appointments a
 where a.confirmation_status = 'pending' and a.confirmation_requested_at is not null and a.status <> 'scheduled'
union all
select 'host_without_role', 'appointment', a.appointment_id,
       'host rep did not hold the ' || case a.appointment_type when 'setter_call' then 'setter' when 'closer_call' then 'closer' else 'customer_success' end || ' role on the call date'
  from crm_v2.appointments a
 where not exists (
   select 1 from crm_v2.rep_role_assignments ra
    where ra.rep_id = a.host_rep_id
      and ra.role = case a.appointment_type when 'setter_call' then 'setter'::crm_v2.rep_role
                                             when 'closer_call' then 'closer'
                                             else 'customer_success' end
      and crm_v2.biz_date(a.scheduled_start) >= ra.valid_from
      and (ra.valid_to is null or crm_v2.biz_date(a.scheduled_start) < ra.valid_to))
union all
select 'lead_not_worked', 'lead', l.lead_id, 'open lead with no outreach attempt 24h after creation'
  from crm_v2.leads l
 where l.status = 'open' and l.created_at < now() - interval '24 hours'
   and not exists (select 1 from crm_v2.outreach_attempts o where o.lead_id = l.lead_id)
union all
select 'lead_without_setter', 'lead', l.lead_id, 'open lead with no setter owner and not eligible to skip the setter'
  from crm_v2.leads l
 where l.status = 'open'
   and not exists (select 1 from crm_v2.owner_assignments oa where oa.lead_id = l.lead_id and oa.unassigned_at is null)
   and not crm_v2.can_skip_setter(l.lead_id, now())
union all
select 'lead_not_scored', 'lead', l.lead_id, 'lead has no intel score 1 hour after creation, so MQL cannot be set'
  from crm_v2.leads l
 where l.intel_score is null and l.created_at < now() - interval '1 hour'
union all
select 'deal_without_closer', 'deal', d.deal_id, 'open deal with no closer owner'
  from crm_v2.deals d
 where d.status = 'open'
   and not exists (select 1 from crm_v2.owner_assignments oa where oa.deal_id = d.deal_id and oa.unassigned_at is null)
union all
select 'awaiting_decision_without_follow_up', 'deal', f.deal_id, 'deal awaiting a decision with no follow-up task'
  from crm_v2.v_deal_funnel f
 where f.is_awaiting_decision_now
   and not exists (select 1 from crm_v2.tasks t where t.deal_id = f.deal_id and t.task_type = 'follow_up' and t.status <> 'canceled')
union all
select 'follow_up_overdue', 'task', t.task_id, 'open task past its due time'
  from crm_v2.tasks t
 where t.status = 'open' and t.due_at < now()
union all
select 'contract_without_signing_fee', 'contract', k.contract_id, 'contract has no fee incurred at signing'
  from crm_v2.v_contract_financials k
 where k.signing_fee_rows = 0
union all
select 'paid_contract_not_won', 'contract', k.contract_id, 'signed and paid 24h ago but the deal is not won'
  from crm_v2.v_contract_financials k
 where not k.is_won and k.first_payment_at < now() - interval '24 hours'
union all
select 'plan_total_mismatch', 'contract', k.contract_id, 'payment plan does not cover the signing value (gap ' || k.schedule_gap || ')'
  from crm_v2.v_contract_financials k
 where k.status = 'active' and k.signing_value > 0 and k.schedule_gap <> 0
union all
select 'onboarding_call_late', 'enrollment', e.enrollment_id, 'DFY recruitment onboarding call not held within 5 days of the win'
  from crm_v2.v_enrollment_health e
 where e.has_onboarding and not e.onboarding_within_5d and e.won_at < now() - interval '5 days'
union all
select 'community_not_joined', 'enrollment', e.enrollment_id, 'training customer has not joined the community 7 days after close'
  from crm_v2.v_enrollment_health e
 where e.business_line = 'training' and e.community_joined_at is null and e.won_at < now() - interval '7 days'
union all
select 'placement_without_fee', 'placement', p.placement_id, 'placement with a priced flat hire fee has no fee row'
  from crm_v2.placements p
  join crm_v2.contracts k on k.contract_id = p.contract_id
 where p.replaces_placement_id is null
   and exists (select 1 from crm_v2.offer_fee_rules r where r.offer_id = k.offer_id and r.fee_type = 'per_hire_flat'
                  and r.hire_role = p.hire_role and not r.price_pending)
   and not exists (select 1 from crm_v2.contract_fees f where f.placement_id = p.placement_id)
union all
select 'hire_fee_price_pending', 'placement', p.placement_id, 'placed a ' || p.hire_role || ' but the price of that hire is not set yet'
  from crm_v2.placements p
  join crm_v2.contracts k on k.contract_id = p.contract_id
 where p.replaces_placement_id is null
   and exists (select 1 from crm_v2.offer_fee_rules r where r.offer_id = k.offer_id and r.fee_type = 'per_hire_flat'
                  and r.hire_role = p.hire_role and r.price_pending)
union all
select 'continuation_not_billed', 'enrollment', t.enrollment_id, 'active $497 enrollment past day 90 with no $97 continuation billed for last month'
  from crm_v2.v_training_retention t
 where t.continuation_mode = 'automatic' and t.status = 'active'
   and t.program_ends_at < now() - interval '7 days'
   and coalesce(t.last_continuation_month, '1900-01-01') < (crm_v2.biz_month(now()) - interval '1 month')::date
union all
select 'program_term_open', 'enrollment', t.enrollment_id, '$5k program ended over 30 days ago: no continuation and not marked completed'
  from crm_v2.v_training_retention t
 where t.continuation_mode = 'opt_in' and t.status = 'active' and t.continuation_months = 0
   and t.program_ends_at < now() - interval '30 days'
union all
select 'replacement_owed', 'placement', v.placement_id, 'rep left under the replacement guarantee and has no replacement yet'
  from crm_v2.v_placements v
 where v.left_under_guarantee and not v.was_replaced
union all
select 'job_post_without_fee', 'job_post', j.job_post_id, 'job post on an offer with per-post fees has no fee row'
  from crm_v2.job_posts j
  join crm_v2.contracts k on k.contract_id = j.contract_id
 where exists (select 1 from crm_v2.offer_fee_rules r where r.offer_id = k.offer_id and r.fee_type = 'per_job_post')
   and not exists (select 1 from crm_v2.contract_fees f where f.job_post_id = j.job_post_id)
union all
select 'rep_pay_not_allocated', 'month', extract(year from m.month)::bigint * 100 + extract(month from m.month)::bigint,
       'acquisition rep pay not tied to a contract in a month with no attributed leads, so channel CAC misses it'
  from (select distinct month from crm_v2.v_rep_comp_monthly where contract_id is null and cost_bucket = 'acquisition') m
 where not exists (select 1 from crm_v2.leads l where crm_v2.biz_month(l.created_at) = m.month);
comment on view crm_v2.v_dq_issues is
  'Grain: one data quality problem. Should return zero rows on clean, up-to-date data.';

-- =============================================================================
-- 13. ROW LEVEL SECURITY (Supabase)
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
