# CRM v2 Data Model: Nomadic Closer Bowtie

Schema: `crm_v2` (Postgres 17 / Supabase conventions). File: `schema/crm_v2.sql`. Schema only, no business data yet.

Business case: **Nomadic Closer**. Two sides of the business:
- **Recruitment (B2B)**: companies hire setters, closers, CSMs and sales managers through a free job post, DIY job posts or a done-for-you (DFY) service, plus DFY Ops systems as a monthly cross-sell.
- **Sales training (B2C)**: a $5k training and a $497 training program.

Every sale goes through a setter to closer funnel (setters qualify, closers sell). Decisions behind the model are in `docs/decisions.md`.

## 1. Methodology

| Source | What we took |
|---|---|
| HubSpot | Separate layers: lifecycle stage on the contact, a Lead object for setter work, a Deal object for closer work. Pipeline stages describe progress; outcomes (lost, disqualified) are recorded with a reason. |
| Winning by Design bowtie | The funnel does not stop at the sale. Left side: prospect to customer. Right side: onboarding, first value (impact), retention and expansion. Every step is measured with volume (VM), conversion rate (CR) and time (dt). |
| SiriusDecisions / Forrester waterfall | MQL as the marketing to sales handoff. SAL kept as a timestamp only (speed to lead SLA), not a stage. |

Design rules:
1. **Stages only move forward.** Lost, disqualified, nurture and won are statuses, so they can happen at any stage. The stage at the moment of closing is kept, so "lost at stage X" still works.
2. **Every change is logged.** `lead_history` and `deal_history` for stage and status, `owner_assignments` for owners, `payment_plans` versions, a `payments` ledger, plus a generic `change_log` audit of every table.
3. **Every decision has a reason** from `reason_codes`, and triggers check the reason category fits the decision.
4. **Derived, not stored.** Lifecycle stage, first value, awaiting decision, installment status and all rates are computed in views.
5. **Normalized (3NF) tables, a small set of views on top.** Rules live in the database (checks and triggers), so bad data cannot get in.

## 2. Layer model

| Layer | Grain | Stages (forward only) | Statuses / outcomes | Owner | Where |
|---|---|---|---|---|---|
| Lifecycle | contact | prospect > lead > mql > sql > opportunity > customer (onboarding) > active > expansion_customer, plus evangelist | | marketing, sales, delivery | derived in `v_contact_lifecycle` |
| Lead | sales cycle of a contact | new > attempting > connected > setter_booked > setter_held | open, qualified, lost, disqualified, nurture | setter | `leads`, `lead_history` |
| Deal | one offer pitched | closer_booked > closer_held > contract_signed | open, won, lost | closer | `deals`, `deal_history` |
| Delivery | won contract | | active, paused, completed, churned | customer success | `enrollments`, `job_posts`, `placements` |
| Activities | one action | | | everyone | `outreach_attempts`, `appointments`, `tasks` |
| Money | contract, fee, payment | | | finance | `contracts`, `contract_fees`, `payment_plans`, `installments`, `payments`, `rep_compensation` |

### Lifecycle stages (bowtie)

| # | Stage | Bowtie side | Entry criteria (first time) | Set by |
|---|---|---|---|---|
| 1 | prospect | left | Contact exists (we know who they are) | `contacts.created_at` |
| 2 | lead | left | First lead created (a hand-raise or other source touch) | `leads.created_at` |
| 3 | mql | left | Source touch is a hand-raise AND intel score 2 or more | `leads.mql_at` (trigger) |
| 4 | sql | left | Lead qualified (held setter call, or the skip-setter rule) | `lead_history` to_status = qualified |
| 5 | opportunity | left | Held closer call, outcome not disqualified / not_interested | `appointments` (closer_call, showed) |
| 6 | customer = onboarding | knot | First deal won (contract signed + first payment cleared) | `deal_history` to_status = won, creates the enrollment |
| 7 | active | right | First value reached (see section 5) | `v_enrollment_health.first_value_at` |
| 8 | expansion_customer | right | First upsell or cross-sell won | `deal_history` + `deals.deal_type` |
| 9 | evangelist | right | Referred someone (customer or non-client partner) | `touchpoints.referred_by_contact_id` |

`lifecycle_stage` = the highest stage reached. Evangelist sits on top, so a partner who never bought is still an evangelist. Lifecycle never goes back: a lost deal does not undo "opportunity".

## 3. Entities (32 tables)

### Reference (configuration)
| Table | Grain | Purpose |
|---|---|---|
| `pipeline_stages` | stage | The 5 lead stages and 3 deal stages: pipeline, order, entry criteria, owner role, default win probability (deal stages). |
| `reason_codes` | reason | Controlled list of reasons, each in one of 18 categories. |
| `marketing_channels` | channel | Channel list with `is_paid`. |
| `offers` | offer | The 6 Nomadic Closer offers: business line, B2B or B2C, first value rule, `has_onboarding` and `has_replacement_guarantee` (both true only for DFY recruitment), `program_days` and `continuation_mode` (training: $497 = 90 days, automatic $97/month after; $5k = 365 days, opt-in $97/month after). |
| `offer_fee_rules` | fee an offer can charge | The price list: signing fee, per job post, per hire (flat, or a closer plan: % of the closer's earnings until an earnings cap), monthly. `price_pending` marks a fee not priced yet (none today). `starts_after_days` marks a continuation fee (training $97/month after the program term). |
| `offer_ladder` | from offer x to offer | Allowed upsell and cross-sell paths. Training has one ($497 to $5k); nothing leads out of training. |

### People
| Table | Grain | Purpose |
|---|---|---|
| `teams` | team | Teams. |
| `reps` | person | Every employee. |
| `rep_role_assignments` | rep x role x period | Setter, closer, customer_success or manager, effective-dated with no overlaps. |
| `contacts` | person | Buyers, B2B decision makers (`company_name`) and partners (`is_partner`). |

### Marketing
| Table | Grain | Purpose |
|---|---|---|
| `campaigns` | campaign | Paid or organic campaign with its `utm_campaign` and business line. |
| `ad_spend_daily` | campaign x day | Spend, impressions, clicks. |
| `touchpoints` | one interaction | Every touch with UTMs. Hand-raise types create leads. Referral touches name the referrer. |

### Lead and deal layers
| Table | Grain | Purpose |
|---|---|---|
| `leads` | contact x sales cycle | Setter-side record: source touch, intel score, `mql_at` (automatic), `sales_accepted_at` (SAL), current stage and status. `sourced_from_contract_id`: a training student's company coming in as new business. |
| `lead_history` | one change | Append-only stage and status changes with reason. |
| `deals` | offer pitched | Closer-side record: `deal_type` (new_business, upsell, cross_sell), lead or parent contract, offer, current stage and status. |
| `deal_history` | one change | Append-only stage and status changes with reason. |
| `owner_assignments` | owner period | Setter of a lead or closer of a deal, with reassignment reasons. |

### Activities
| Table | Grain | Purpose |
|---|---|---|
| `outreach_attempts` | one attempt | Calls, texts, DMs, emails. Speed to lead and SAL. |
| `appointments` | one booking | Setter calls (lead), closer calls (deal), onboarding calls (enrollment). Status, confirmation, outcome, reschedule chain. |
| `tasks` | one task | Follow-ups and other to-dos with due and completion times. |

### Money
| Table | Grain | Purpose |
|---|---|---|
| `contracts` | deal | Signed agreement: offer, closer credit, signed_at, status. |
| `contract_fees` | one fee | Everything the customer owes, priced by a fee rule (signing fee, job post, hire, billing month), with discount and reason. |
| `payment_plans` | contract x version | How the signing value is paid. Restructures create a new version. |
| `installments` | plan x number | Scheduled amounts. |
| `payments` | one transaction | Charges, refunds, chargebacks, reversals. Charges point to an installment or a later fee. |
| `rep_compensation` | pay item | Base pay, commissions, bonuses, clawbacks. |

### Delivery
| Table | Grain | Purpose |
|---|---|---|
| `enrollments` | won contract | Created automatically on won. Community join (training), systems live (Ops), `program_ends_at` (training term end, set automatically), status with reasons. |
| `job_posts` | job post | Recruitment posts (free and DIY are charged per post). |
| `placements` | placed rep | Hires for a recruitment customer (setter, closer, CSM, sales manager). Closers carry their fee plan; `completed_at` is set when earnings reach the cap. `ended_at`, end reason and `replaces_placement_id` for the replacement guarantee. First value for recruitment. |
| `closer_earnings` | earnings report | Append-only earnings of a placed closer. A trigger counts them toward the plan cap, accrues the fee and creates the fee row. |

### Audit
| Table | Grain | Purpose |
|---|---|---|
| `change_log` | row change | Generic before/after JSON of every insert, update and delete. |

## 4. ERD

```mermaid
erDiagram
  contacts ||--o{ touchpoints : "touches"
  contacts ||--o{ touchpoints : "referred (evangelist)"
  campaigns ||--o{ touchpoints : ""
  campaigns ||--o{ ad_spend_daily : ""
  marketing_channels ||--o{ campaigns : ""
  contacts ||--o{ leads : "sales cycles"
  touchpoints ||--o{ leads : "source touch"
  leads ||--o{ lead_history : ""
  leads ||--o{ outreach_attempts : ""
  leads ||--o{ appointments : "setter calls"
  leads |o--o| deals : "new_business"
  contracts ||--o{ deals : "parent of upsell / cross_sell"
  offers ||--o{ deals : ""
  deals ||--o{ deal_history : ""
  deals ||--o{ appointments : "closer calls"
  leads ||--o{ tasks : ""
  deals ||--o{ tasks : "follow-ups"
  leads ||--o{ owner_assignments : "setter"
  deals ||--o{ owner_assignments : "closer"
  deals ||--o| contracts : ""
  offers ||--o{ offer_fee_rules : "price list"
  offers ||--o{ offer_ladder : "from / to"
  contracts ||--o{ contract_fees : ""
  offer_fee_rules ||--o{ contract_fees : ""
  contracts ||--o{ payment_plans : ""
  payment_plans ||--o{ installments : ""
  contracts ||--o{ payments : ""
  installments ||--o{ payments : ""
  contract_fees ||--o{ payments : ""
  contracts ||--|| enrollments : "on won"
  enrollments ||--o{ appointments : "onboarding call"
  contracts ||--o{ job_posts : ""
  contracts ||--o{ placements : ""
  job_posts ||--o{ placements : ""
  placements ||--o| contract_fees : "hire fee"
  placements ||--o{ closer_earnings : ""
  closer_earnings ||--|| contract_fees : "accrued closer fee"
  placements ||--o| placements : "replaced by"
  contracts ||--o{ leads : "sourced from training"
  job_posts ||--o| contract_fees : "post fee"
  reps ||--o{ rep_role_assignments : ""
  teams ||--o{ rep_role_assignments : ""
  reps ||--o{ rep_compensation : ""
  contracts ||--o{ rep_compensation : "commissions"
```

## 5. Rules enforced in the database

### Lead pipeline (`lead_history` trigger)
| Stage | Entry criteria |
|---|---|
| new | Lead created (automatic first history row) |
| attempting | First outreach attempt |
| connected | First two-way conversation |
| setter_booked | Setter call on the calendar |
| setter_held | A held setter call exists (enforced) |

- Each row must start from the current stage and status, and time cannot go backwards.
- Stage going backwards: `stage_regression` reason. Closed leads cannot change stage.
- `qualified`: needs stage `setter_held`, OR the skip-setter rule (organic search website booking, LinkedIn inbound or referral, AND intel score 3 or 4 by that time).
- `lost`, `disqualified`, `nurture`: need a reason of that category. `qualified`, `lost` and `disqualified` are closed; only a reopen (to `open`, `stage_regression` reason) can follow.
- `mql_at`: set by trigger (hand-raise + intel score 2 or more), cannot be typed, never cleared.
- `sales_accepted_at`: set by trigger from the first human outbound attempt.

### Deal pipeline (`deals` and `deal_history` triggers)
| Stage | Entry criteria | Default win probability |
|---|---|---|
| closer_booked | Deal created (starting stage) | 0.20 |
| closer_held | A held closer call exists (enforced) | 0.40 |
| contract_signed | Contract signed at or before the change (enforced) | 0.90 |

- New business deals need a qualified lead of the same contact.
- Upsell and cross-sell deals need a won parent contract of the same contact, and the move must be on `offer_ladder` with the same type.
- `won`: only from `contract_signed`, with signing fees recorded, and a cleared charge at or before the change (not needed when the signing value is $0, the free job post). Winning creates the enrollment.
- `lost`: needs a `lost` or `disqualification` reason. Reopen needs `stage_regression`.

### Offers and fees
- A fee must use a rule of the contract's offer, and its `list_amount` must equal the price list (discount only with a `discount` reason).
- Signing fees: once per contract, at `signed_at`. Job post fees: at the post's `published_at`. Flat hire fees: at the placement's `placed_at`, for the right role, once per placement, never for a guarantee replacement, and never while the rule is `price_pending`. Closer fees: only created by `closer_earnings` (rate x earnings counted under the cap, at `earned_at`). Monthly fees need a `billing_month`.
- Job posts and placements only on recruitment contracts. Closers on DFY need a plan (9% until $100k earned or 3% until $300k earned). Earnings after the cap are refused; `completed_at` is set automatically.
- Replacement guarantee (DFY recruitment only; free and DIY placements cannot be replaced): setters, CSMs and sales managers within 30 days of placement; closers until the cap is reached. The replacement keeps the role, contract and closer plan (the cap is shared along the chain).

### Activities and delivery
- Appointments belong to exactly one parent: setter call to a lead, closer call to a deal, onboarding call to an enrollment. Outcomes are checked per call type.
- All first-round appointment rules stay: cancel fields, `canceled` = contact, `canceled_by_us` = rep or system, reasons for missed calls, confirmation status and dates, `cbu_not_confirmed` only when unconfirmed, reschedule chains.
- Onboarding: DFY recruitment only (`offers.has_onboarding`); onboarding calls on any other offer are refused. One original booking per enrollment, booked after the win and scheduled within 5 days of the win. Reschedules may pass day 5 (flagged in `v_dq_issues`).
- Tasks belong to a lead or a deal; completion fields must match the status.
- Enrollment pause and churn need reasons of category `enrollment_pause` / `enrollment_churn`.

## 6. Analytics views (27)

| View | Grain | Answers |
|---|---|---|
| `v_appointment_facts` | appointment | Booked in advance, start delay, confirmation timing, reschedule chain |
| `v_appointment_rates_monthly` | month x call type x host | Show, no-show, cancellation, canceled-by-us, reschedule, confirmation rates |
| `v_lead_funnel` | lead | Stages reached, MQL, SQL, skipped setter, sourced from training, stage and reason at close, speed to lead |
| `v_deal_funnel` | deal | Opportunity, decided within 24h, awaiting decision, won/lost time, stage and reason at close |
| `v_closed_at_stage` | closed lead or lost deal | Lost or disqualified at which stage, and why |
| `v_stage_durations` | record x stage visit | Time in stage (velocity) for both pipelines |
| `v_installment_status` | installment | Paid, partially paid, overdue, upcoming, void |
| `v_contract_financials` | contract | Signing value, usage fees, continuation fees (training $97/month, kept revenue), collected, net cash, collection rate, refunds, written off, schedule gap |
| `v_contract_roots` | contract | Which original contract an upsell or cross-sell grew from |
| `v_enrollment_health` | enrollment | DFY recruitment onboarding call within 5 days of the win (NULL for other offers), first value, time to first value, churn before value |
| `v_contact_lifecycle` | contact | Bowtie lifecycle timestamps and current stage, non-client evangelists |
| `v_customer_value` | customer | Realized LTV and expansion |
| `v_bowtie_left_monthly` | month | VM1 to VM7, CR1 to CR6, SAL rates, dt1 to dt5 |
| `v_bowtie_right_monthly` | win cohort month | CR7 (DFY recruitment only: onboarding within 5 days of the win), CR8 (GRR), CR9, NRR, VM8 to VM10, dt7, dt9 |
| `v_followup_deals` | awaiting-decision deal | Follow-up touches, timing, on time or late |
| `v_followup_effectiveness` | one row | Recovery rate, win rate with vs without follow-up, follow-ups to win, on-time rates |
| `v_followup_by_count` | number of follow-ups | Win rate by follow-up count |
| `v_attribution_touch_weights` | lead x scope x touch | First, last, linear and position-based weights |
| `v_attribution_credits` | lead x scope x touch x model | Same in long format |
| `v_rep_comp_monthly` | pay item x month | Rep pay by month with cost bucket (acquisition, expansion, delivery) |
| `v_sales_cost_monthly` | month | Media + acquisition rep pay, new customers, blended CAC |
| `v_channel_economics_monthly` | month x channel x model | Cost per lead, CAC media and fully loaded, ROAS |
| `v_pipeline_forecast` | open deal | Weighted pipeline with learned stage probabilities |
| `v_placements` | placement | Closer earnings toward the cap, accrued fee, max fee, completion, guarantee (DFY only) end and status, replacements |
| `v_training_retention` | training enrollment | Term end, active at term end, converted to the $97 continuation, churned at term end ($497), declined ($5k, not churn), continuation months and churn |
| `v_training_retention_monthly` | month x training offer | Term-end cohort (continuation rate, $497 term-end churn rate) and continuation book (continuing at start, continuation churn rate, continuation MRR) |
| `v_dq_issues` | problem | 21 data quality checks (incl. `replacement_owed`, `continuation_not_billed`, `program_term_open`); should be empty |

## 7. Metric catalog

All monthly buckets use `biz_month()` (America/New_York). Medians, not means, for times.

### Bowtie: volume (VM)
| Metric | Definition | View |
|---|---|---|
| VM0 Reach | Impressions and clicks | `ad_spend_daily` |
| VM1 Prospects | Contacts created in the month | `v_bowtie_left_monthly` |
| VM2 Leads | Leads created in the month | `v_bowtie_left_monthly` |
| VM3 MQLs | Leads of the month that met the MQL rule | `v_bowtie_left_monthly` |
| VM4 SQLs | Leads of the month that were qualified | `v_bowtie_left_monthly` |
| VM5 Opportunities | Leads of the month whose deal had a held closer call (not DQ / not interested) | `v_bowtie_left_monthly` |
| VM6 Wins | New business deals won (left: by lead month; right: by win month) | both bowtie views |
| VM7 Committed revenue | Signing value of the wins | both bowtie views |
| VM8 Started revenue | Committed revenue minus customers who churned before first value | `v_bowtie_right_monthly` |
| VM9 Net cash collected | Net cash from the cohort's original and expansion contracts | `v_bowtie_right_monthly` |
| VM10 LTV | VM9 / customers | `v_bowtie_right_monthly`, `v_customer_value` |

### Bowtie: conversion (CR)
| Metric | Formula |
|---|---|
| CR1 Prospect to lead | contacts created in the month who became a lead / contacts created in the month |
| CR2 Lead to MQL | MQLs / leads (lead cohort) |
| CR3 MQL to SQL | SQLs / MQLs |
| CR4 SQL to opportunity | opportunities / SQLs |
| CR5 Win rate | wins / opportunities |
| CR6 Commit | committed revenue / wins (average signing value) |
| CR7 Onboarding success | DFY recruitment customers whose onboarding call was held within 5 days of the win / DFY recruitment customers (win cohort). Other offers have no onboarding |
| Retained base | committed revenue + retained recurring revenue (Ops months 2+ and $97 continuation months, original and expansion contracts) |
| CR8 Gross revenue retention | (retained base - refunds - net chargebacks - written-off defaults on the original contract) / retained base |
| CR9 Expansion | (hire and job post fees after signing + won upsell and cross-sell value at signing, net of their losses) / (started revenue + retained recurring revenue) |
| NRR | (retained base - original losses + net expansion) / retained base. No time window |
| SAL acceptance and SLA | MQLs worked by a human / MQLs; worked within 5 minutes; within 1 hour |

### Bowtie: time (dt, medians)
| Metric | Formula |
|---|---|
| dt1 | first lead created - contact created |
| dt2 | mql_at - lead created |
| dt2b Speed to lead | sales_accepted_at (first human outbound) - lead created, in minutes |
| dt3 | qualified at - mql_at |
| dt4 | opportunity (held closer call) - qualified at |
| dt5 Sales cycle | won at - opportunity |
| dt6 Onboarding call | onboarding call held - won at, DFY recruitment only (`days_to_onboarding_call`) |
| dt7 Time to first value | first_value_at - won at |
| dt9 Time to expansion | first expansion won - original won at |

### First value (time to first value)
| Offer | First value |
|---|---|
| Free job post, DIY, DFY recruitment | First rep placed (`placements.placed_at`) |
| $5k training, $497 program | First payment cleared and community joined, the later of the two |
| DFY Ops systems | Systems live (`enrollments.systems_live_at`), confirmed 2026-12-02 |

### Appointments (anchored on scheduled_start)
| Metric | Numerator | Denominator |
|---|---|---|
| Show rate | showed | showed + no_show |
| No-show rate | no_show | showed + no_show (late cancels are cancels, never no-shows) |
| Gross show rate | showed | all resolved bookings |
| Cancellation rate (by contact) | canceled | all resolved bookings |
| Canceled-by-us rate | canceled_by_us | all resolved bookings |
| Reschedule rate | rescheduled | all resolved bookings |
| Confirmation rate | confirmed | resolved bookings with a confirmation request |
| Show rate confirmed / unconfirmed | showed | held-eligible calls that were / were not confirmed |
| Booked in advance | scheduled_start - booked_at | median hours |
| Start delay | actual_start - scheduled_start | median minutes, showed calls |
| Close rate per held call | closer calls with outcome won | closer calls showed |

### Follow-up effectiveness (`v_followup_*`)
Eligible deals = opportunities with no decision within 24h of the first held closer call. Follow-up touches = completed follow-up tasks + extra held closer calls, before the decision.

| Metric | Formula |
|---|---|
| Recovery rate | eligible deals won / eligible deals decided |
| Win rate with vs without follow-up | won / decided, split by had_follow_up |
| Follow-ups to win | average and median touches on won eligible deals |
| On-time completion rate | follow-up tasks completed by due_at / (completed + overdue open) |
| Win rate, first follow-up on time vs late | won / decided, split by the first follow-up's timing |
| Days to first follow-up | first follow-up - end of the first held closer call (median) |
| Win rate by follow-up count | `v_followup_by_count` |

Caveat: this is correlation. Reps follow up more on deals that already look likely to close. To prove an effect, test cadences (for example alternate 24h vs 72h first follow-up by week).

### Money
| Metric | Formula |
|---|---|
| Signing value (committed) | fees incurred at signing, after discounts |
| Usage fees | fees incurred after signing for hires and extra job posts; usage expansion |
| Retained recurring revenue | monthly fees after signing: Ops months 2+ and training $97/month (decision 40); in the GRR and NRR base, not expansion |
| Continuation fees | training $97/month after the program term; the training part of retained recurring revenue |
| Net cash collected | charges - refunds - chargebacks + reversals |
| Collection rate | gross collected / due to date (installments due + fees incurred) |
| Refund rate | refunded / gross collected |
| Discount rate | signing discount / signing list value |
| Written off | unpaid balance of defaulted contracts |

### Marketing and unit economics
| Metric | Formula | View |
|---|---|---|
| Cost per lead | media spend / attributed leads (lead scope) | `v_channel_economics_monthly` |
| CAC media only | media spend / attributed new customers (sale scope) | `v_channel_economics_monthly`, `v_sales_cost_monthly` |
| CAC fully loaded | (media spend + acquisition rep pay) / new customers | same |
| ROAS | attributed net cash (or committed) / media spend | `v_channel_economics_monthly` |
| LTV to CAC | VM10 / fully loaded CAC | combine views |

Rep pay buckets: commissions on new business contracts and base pay of setters, closers and managers are **acquisition** (in CAC). Commissions on upsell and cross-sell contracts are **expansion**. Base pay of customer success only reps is **delivery**. Contract-tied pay follows the contract's sale-scope attribution; other acquisition pay is shared by each channel's share of attributed leads that month.

### Attribution
| Scope | Records | Eligible touches | Used for |
|---|---|---|---|
| lead | every lead | after the contact's previous lead, up to lead creation | leads, cost per lead |
| sale | won new business deals | after the previous lead, up to won_at | customers, revenue, CAC, ROAS |

Models: first touch, last touch, linear, position based (40% first, 40% last, 20% spread over the middle). Direct visits are kept. Expansion deals are not attributed to marketing.

### Training retention (`v_training_retention_monthly`)
| Metric | Formula |
|---|---|
| Continuation rate (term-end cohort) | converted to $97/month / active at term end. For the $5k this is the renewal rate |
| $497 term-end churn rate | canceled at day 90 with no $97 month / active at term end |
| $5k declined continuation | completed the year without opting in (not churn) |
| Continuation churn rate | continuation customers who churned in the month / continuation customers billed the month before |
| Continuation MRR | $97 fees billed for the month |

## 8. Data to synthesize later (keep it small)

- 6 to 8 reps (3 setters, 2 closers, 1 customer success, 1 manager), one promotion from setter to closer.
- 6 months, about 400 leads across channels and both business lines, with realistic intel scores (about 70% MQL).
- Outreach attempts, setter and closer calls with the first-round mix of confirmations, cancels, reschedules and no-shows.
- About 30% of opportunities awaiting decision, with follow-up tasks (some late) and follow-up calls.
- Training wins on plans with some failed charges, refunds and one chargeback; recruitment wins with job posts and placements (closers on both plans, some reaching the cap within a month, a few guarantee replacements); a few Ops cross-sells with monthly fees and one cancellation.
- A handful of upsells ($497 to $5k), training students whose company later buys recruitment or Ops as new business, $497 students on the $97 continuation (some canceling at day 90, some later), $5k students who opt in or complete, referral partners who never buy, and one churned enrollment.

## 9. How it was validated

Local PostgreSQL 17, throwaway database:
1. `schema/crm_v2.sql` loads with `ON_ERROR_STOP` (32 tables, 27 views, 18 enums).
2. `tests/smoke_test.sql` runs 12 stories through every layer (see the file header) and prints every main view. `v_dq_issues` returns 0 rows.
3. `tests/guardrail_tests.sh` runs 103 cases: 76 must fail (each fails with the expected rule) and 27 must pass (all pass).
