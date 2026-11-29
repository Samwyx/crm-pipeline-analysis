# CRM v2 Data Model: Setter to Closer Funnel

Schema file: [`../schema/crm_v2.sql`](../schema/crm_v2.sql) (Postgres 15+, Supabase compatible, schema `crm_v2`).

Status: schema only. No business data yet. The only rows inserted are configuration (stages, reason codes, channels). Business decisions are recorded in [`decisions.md`](decisions.md).

## 1. What this models

A high-ticket sales team that sells a program through calls:

1. **Marketing** brings people in through paid ads, organic content, email and referrals. Every interaction is a **touchpoint**.
2. A person fills a form or books on a calendar. That creates a **contact** and an **opportunity** (one sales cycle).
3. A **setter** reaches out fast (speed to lead), has a conversation, and books a **setter call** (qualification).
4. If qualified, the setter books a **closer call**. The closer runs the sales call and makes the offer. Strong inbound leads (organic search website bookings, LinkedIn inbound, referrals with an intel score of 3 or 4) may skip the setter and book a closer directly.
5. Before every call the contact is asked to **confirm**. If they never confirm, we may cancel the call ourselves.
6. The contact signs a **contract** with a **payment plan** (paid in full, or deposit plus installments). The deal counts as **won** only once the first payment has cleared.
7. **Payments** come in, fail, get retried, refunded or charged back. **Reps are paid** base pay plus commissions, so customer acquisition cost includes people, not just ads.

Every stage change, booking outcome and money decision has a timestamp and, where a human made a choice, a **reason code**.

## 2. Methodology (the rules the model follows)

| Principle | What it means here | Why |
|---|---|---|
| Separate state from events | `opportunities.current_stage` is "where is it now". `opportunity_stage_history` is "how did it get here". | Dashboards need the current state fast; funnel and velocity analysis need the full path. |
| History is append-only | Stage history, touchpoints, outreach attempts and the change log reject UPDATE and DELETE. Mistakes are fixed by inserting a correcting row. | You can always reproduce what a report said last month. |
| One source of truth per fact | The current stage can only change by inserting a history row; a trigger copies it to the opportunity. Direct edits are blocked. | The copy can never drift from the history. |
| Derive, do not store, anything computable | Installment status (paid, overdue), show rate, cash collected, attribution weights are views, not columns. | Stored totals go stale; views are always right. |
| Freeze what was true at the time | `contracts.list_price_at_sale` and `closer_rep_id` are copied at signing. Rep roles are effective dated. | Price changes and promotions must not rewrite old revenue or old commissions. |
| Every decision has a reason | Lost, disqualified, nurture, going backwards, no-show, cancel, reschedule, reassignment, discount, failed payment, refund, chargeback, plan change, contract cancellation. A trigger checks the reason's category matches the decision. | "Why do we lose deals" is the most valuable question in sales. Free text cannot be grouped; codes can. |
| Stages describe the deal, appointments describe calls | A no-show or reschedule does not change the stage. A second closer call during follow up does not change the stage. | Keeps the funnel clean and makes call metrics their own thing. |
| Won means money arrived | A deal can only move to won after a signed contract AND a succeeded first charge. | Signed-but-never-paid deals are the classic way high-ticket teams overstate revenue. |
| Attribution follows the decision | Revenue is credited to every touch up to the sale; lead counts to touches up to lead creation. | Content watched between the setter call and the closer call often tips the decision; it deserves credit for revenue, not for creating the lead. |
| CAC includes people | Rep pay is allocated to channels next to media spend. | In a call-based funnel, setters and closers often cost more than ads. Media-only CAC makes organic look free. |
| Business time zone in one place | `crm_v2.biz_date()` and `crm_v2.biz_month()` bucket timestamps (America/New_York by default). | A call at 9 pm New York time on the 31st belongs to that month, not the next one in UTC. |

## 3. Entities

### Reference (configuration)
| Table | Grain | Purpose |
|---|---|---|
| `pipeline_stages` | stage | Stage order, entry and exit criteria, `is_progression`, `is_closed`, `is_won`, owner role. |
| `reason_codes` | reason | Controlled list of reasons, each in one category. |
| `marketing_channels` | channel | Channel list with `is_paid`. Includes `organic_search`, `linkedin_inbound` and `referral`, which drive the skip-setter rule. |
| `offers` | offer | What is sold, current list price. |

### People
| Table | Grain | Purpose |
|---|---|---|
| `teams` | team | Sales teams. |
| `reps` | person | Every sales employee. |
| `rep_role_assignments` | rep x role x period | Setter, closer or manager, on which team, from when to when. An exclusion constraint blocks overlapping periods for the same role. |
| `contacts` | person | Leads and customers. Minimal personal data. |

### Marketing
| Table | Grain | Purpose |
|---|---|---|
| `campaigns` | campaign | Paid or organic campaign, linked to a channel and to its `utm_campaign`. |
| `ad_spend_daily` | campaign x day | Spend, impressions, clicks. Denominator for CAC and ROAS. |
| `touchpoints` | one interaction | Every marketing touch with channel, campaign and all UTM fields. The lead-creating action (form or booking) is itself a touchpoint, so every opportunity has at least one. |

### Sales process
| Table | Grain | Purpose |
|---|---|---|
| `opportunities` | sales cycle | One attempt to sell to one contact. `created_at` starts the speed-to-lead clock. `source_touchpoint_id` is the touch that created the lead. `intel_score` (1 to 4) with `intel_scored_at` and `intel_scored_by_rep_id`. |
| `opportunity_assignments` | opportunity x role x ownership period | Who is the setter and closer, and every reassignment with a reason. |
| `opportunity_stage_history` | one transition | from_stage, to_stage, changed_at, changed_by, source, reason. |
| `outreach_attempts` | one attempt | Calls, texts, DMs, emails by setters. Feeds speed to lead. |
| `appointments` | one booking | Setter and closer calls with booked, scheduled, actual and canceled timestamps, status (scheduled, showed, no_show, canceled, canceled_by_us, rescheduled), reason, outcome, reschedule link, and confirmation (status, `confirmation_requested_at`, `confirmed_at`, `confirmation_status_at`). |

### Money
| Table | Grain | Purpose |
|---|---|---|
| `contracts` | won opportunity | Price at sale, discount with reason, contracted value (generated column), status with reason. |
| `payment_plans` | contract x version | How it will be paid. Restructuring creates version 2 with a plan_change reason. |
| `installments` | plan version x number | What is due and when. |
| `payments` | one transaction | Charges (including failed attempts), refunds, chargebacks and reversals. Amounts are always positive; the type gives the sign. |
| `rep_compensation` | one pay item | Base pay for a period, commissions and clawbacks tied to a contract (optionally to the payment that triggered them), and bonuses. Each with `earned_at` and `paid_at`. Feeds fully loaded CAC. |

### Audit
| Table | Grain | Purpose |
|---|---|---|
| `change_log` | one row change | Generic before/after JSON of every insert, update and delete on operational tables, with changed fields and actor. |

## 4. ERD

```mermaid
erDiagram
    MARKETING_CHANNELS ||--o{ CAMPAIGNS : groups
    MARKETING_CHANNELS ||--o{ TOUCHPOINTS : classifies
    CAMPAIGNS ||--o{ AD_SPEND_DAILY : spends
    CAMPAIGNS |o--o{ TOUCHPOINTS : drives
    CONTACTS ||--o{ TOUCHPOINTS : has
    CONTACTS ||--o{ OPPORTUNITIES : has
    OFFERS |o--o{ OPPORTUNITIES : pitched
    PIPELINE_STAGES ||--o{ OPPORTUNITIES : current_stage
    PIPELINE_STAGES ||--o{ OPPORTUNITY_STAGE_HISTORY : to_stage
    OPPORTUNITIES ||--o{ OPPORTUNITY_STAGE_HISTORY : moves
    OPPORTUNITIES ||--o{ OPPORTUNITY_ASSIGNMENTS : owned_by
    OPPORTUNITIES ||--o{ OUTREACH_ATTEMPTS : worked_by
    OPPORTUNITIES ||--o{ APPOINTMENTS : books
    APPOINTMENTS |o--o| APPOINTMENTS : rescheduled_from
    OPPORTUNITIES ||--o| CONTRACTS : becomes
    OFFERS ||--o{ CONTRACTS : sold
    CONTRACTS ||--|{ PAYMENT_PLANS : versions
    PAYMENT_PLANS ||--|{ INSTALLMENTS : schedules
    CONTRACTS ||--o{ PAYMENTS : receives
    INSTALLMENTS |o--o{ PAYMENTS : pays
    PAYMENTS |o--o{ PAYMENTS : refunds_or_disputes
    TEAMS ||--o{ REP_ROLE_ASSIGNMENTS : staffs
    REPS ||--o{ REP_ROLE_ASSIGNMENTS : holds
    REPS ||--o{ OPPORTUNITY_ASSIGNMENTS : assigned
    REPS ||--o{ APPOINTMENTS : hosts
    REPS ||--o{ CONTRACTS : closes
    REPS ||--o{ REP_COMPENSATION : earns
    CONTRACTS |o--o{ REP_COMPENSATION : commissions
    PAYMENTS |o--o{ REP_COMPENSATION : triggers
    TOUCHPOINTS |o--o{ OPPORTUNITIES : source_touch
    REASON_CODES |o--o{ OPPORTUNITY_STAGE_HISTORY : explains
    REASON_CODES |o--o{ APPOINTMENTS : explains
    REASON_CODES |o--o{ CONTRACTS : explains
    REASON_CODES |o--o{ PAYMENTS : explains
    REASON_CODES |o--o{ PAYMENT_PLANS : explains
    REASON_CODES |o--o{ OPPORTUNITY_ASSIGNMENTS : explains
    REASON_CODES |o--o{ REP_COMPENSATION : explains

    OPPORTUNITIES {
        bigint opportunity_id PK
        bigint contact_id FK
        bigint offer_id FK
        timestamptz created_at
        bigint source_touchpoint_id FK
        smallint intel_score
        timestamptz intel_scored_at
        text current_stage FK
        timestamptz stage_changed_at
    }
    OPPORTUNITY_STAGE_HISTORY {
        bigint stage_change_id PK
        bigint opportunity_id FK
        text from_stage FK
        text to_stage FK
        timestamptz changed_at
        bigint changed_by_rep_id FK
        text reason_code FK
    }
    APPOINTMENTS {
        bigint appointment_id PK
        bigint opportunity_id FK
        enum appointment_type
        bigint host_rep_id FK
        bigint booked_by_rep_id FK
        timestamptz booked_at
        timestamptz scheduled_start
        timestamptz actual_start
        timestamptz ended_at
        enum status
        timestamptz canceled_at
        text canceled_by
        text status_reason_code FK
        enum confirmation_status
        timestamptz confirmation_requested_at
        timestamptz confirmed_at
        bigint rescheduled_from_appointment_id FK
    }
    TOUCHPOINTS {
        bigint touchpoint_id PK
        bigint contact_id FK
        timestamptz touched_at
        text channel_code FK
        bigint campaign_id FK
        text utm_source
        text utm_campaign
        text utm_content
    }
    CONTRACTS {
        bigint contract_id PK
        bigint opportunity_id FK
        numeric list_price_at_sale
        numeric discount_amount
        numeric contracted_value
        enum status
    }
    PAYMENTS {
        bigint payment_id PK
        bigint contract_id FK
        bigint installment_id FK
        bigint parent_payment_id FK
        enum txn_type
        enum status
        numeric amount
        timestamptz resolved_at
    }
    REP_COMPENSATION {
        bigint comp_id PK
        bigint rep_id FK
        enum comp_type
        numeric amount
        date period_start
        date period_end
        bigint contract_id FK
        bigint payment_id FK
        timestamptz earned_at
        timestamptz paid_at
    }
```

`change_log` has no foreign keys on purpose: it stores the table name and the record id as text so it can log any table, including deleted rows.

## 5. Pipeline stages

| Order | Stage | Closed | Won | Progression | Entered when |
|---|---|---|---|---|---|
| 10 | new_lead | no | no | yes | Lead created |
| 20 | contacted | no | no | yes | First two-way conversation |
| 30 | setter_booked | no | no | yes | Setter call booked |
| 40 | qualified | no | no | yes | Setter call outcome = qualified |
| 50 | closer_booked | no | no | yes | Closer call booked |
| 60 | closer_held | no | no | yes | Closer call held |
| 70 | follow_up | no | no | yes | Offer made, decision pending |
| 80 | won | yes | yes | yes | Contract signed AND first payment cleared (enforced) |
| 85 | nurture | no | no | no | Parked for later (reason required) |
| 90 | lost | yes | no | no | Said no (reason required) |
| 95 | disqualified | yes | no | no | Does not fit (reason required) |

Rules enforced by trigger on `opportunity_stage_history`:
- Each new row must start from the current stage, and time cannot go backwards.
- Moving to lost, disqualified or nurture needs a reason of that category.
- Moving backwards on the happy path, or out of a closed stage, needs a `stage_regression` reason.
- Moving to won requires a contract signed at or before the change and a succeeded charge resolved at or before the change. `won_at` is therefore "the moment money arrived", not the signature.
- **Skip-setter rule.** Reaching closer_booked or any later progression stage without ever passing through qualified is only allowed when `crm_v2.can_skip_setter()` is true at that moment:
  - the lead's source touch is a website calendar booking from organic search, OR a LinkedIn inbound touch, OR a referral, AND
  - the opportunity has an intel score of 3 or 4, scored at or before the move.
  The trigger blocks the stage change otherwise, and `v_dq_issues` flags closer calls booked before qualification for leads that were not eligible (bookings can happen before the stage is updated).
- Other skips are fine (a lead that self-books goes new_lead to setter_booked). "Reached stage X" means the deal got to X or any later progression stage; `skipped_setter` in `v_opportunity_funnel` marks the skips, so setter metrics can exclude them.

## 6. Design decisions and tradeoffs

1. **Opportunity, not lead table.** A lead is just an opportunity in `new_lead`. A separate leads table would duplicate the contact and the timestamps. Tradeoff: someone who never becomes a lead (only ad clicks) exists only as a contact with touchpoints.
2. **`current_stage` is a controlled copy.** It technically breaks "store each fact once", but it is written only by the history trigger. Without it, every "open pipeline" query needs a window function over history.
3. **Reschedule = close the old row and create a new one.** The old row keeps status `rescheduled`; the new row points back through `rescheduled_from_appointment_id`. This keeps the original booked time, so booked-in-advance and "how often do slots move" stay measurable. `v_appointment_facts.root_appointment_id` groups the chain.
4. **Payments is a ledger, not a balance.** Every attempt is a row, including failures. Balances are sums. Refunds and chargebacks point to the original charge.
5. **Plan versions instead of editing installments.** A restructure supersedes the plan and the new version schedules only the remaining balance. Old installments become `void` (if unpaid) in the view. History stays intact.
6. **Generic audit log plus specific history tables.** The audit log answers "who changed what and when" for any table. Analytics never query JSON though; anything analyzed often (stages, owners, plans, payments) has its own typed table.
7. **Enums for small fixed sets, lookup tables for business lists.** Appointment status will never change; reason codes and stages will, so they are rows you can add without a migration.
8. **Reason category checks live in triggers.** A plain foreign key cannot say "this must be a no_show reason". The trigger gives a clear error message instead of bad data.
9. **No stage transition matrix.** A table of every allowed from/to pair would be stricter but heavy to maintain. The trigger rules above catch the mistakes that matter.
10. **Views, not materialized views.** Fine at portfolio volumes. Switch the heavy ones to materialized views with a pg_cron refresh if needed.
11. **RLS is on with no policies,** and views use `security_invoker`. Only the postgres or service role can read. Safe by default on Supabase.
12. **Backfill friendly.** `updated_at` is only auto-set if the writer did not set it, and the audit log uses the row's own timestamp. That lets the synthetic data generator write realistic history.
13. **Two cancel statuses instead of a "who canceled" filter.** `canceled` always means the contact canceled; `canceled_by_us` means we did, mainly because the contact did not confirm. Separate statuses make the two rates impossible to mix up. Late cancellations stay cancellations, never no-shows. The reason `cbu_not_confirmed` is only accepted when the confirmation status really is `unconfirmed`. Two other `canceled_by_us` reasons exist for rare cases (lead disqualified before the call, duplicate booking).
14. **Confirmation lives on the appointment, not in a separate table.** One request, one answer per booking is enough for confirmation rate and show rate by confirmation. Multiple reminders could get their own table later if needed.
15. **Lead source is an explicit pointer.** `source_touchpoint_id` names the touch that created the lead instead of guessing it from timestamps, because the skip-setter rule depends on it.
16. **Intel score lives on the opportunity** (not the contact), because the same person can be a weak lead this year and a strong one next year. Score changes are kept in `change_log`.
17. **Rep pay allocation to channels** (for fully loaded channel CAC):
    - pay tied to a contract (commissions, clawbacks, contract bonuses) goes to channels by that contract's sale-scope attribution weights, in the month it was earned;
    - pay not tied to a contract (base pay, team bonuses) is shared by each channel's share of attributed leads that month, because setter and closer time follows lead volume;
    - base pay covering several months is prorated by days. Managers' pay counts too.
    Allocated pay always adds up to total pay for every model (checked in the smoke test). `v_sales_cost_monthly` gives the simple blended version with no allocation at all.

## 7. Analytics views

| View | Grain | Answers |
|---|---|---|
| `v_opportunity_funnel` | opportunity | Milestones, speed to lead, lead source, intel score, owners, reached flags, `skipped_setter`, days to win, contract value |
| `v_stage_durations` | stay in a stage | Time spent in each stage, where deals get stuck |
| `v_appointment_facts` | appointment | Booked in advance, confirmation timing, start delay, duration, cancel lead time, reschedule chain |
| `v_appointment_rates_monthly` | month x call type x host | Show, no-show, cancellation (by contact), canceled-by-us, reschedule, confirmation, show rate confirmed vs unconfirmed, on-time and close rates |
| `v_attribution_touch_weights` | opportunity x scope x touch | Weights under first touch, last touch, linear, position based, for the lead and sale scopes |
| `v_attribution_credits` | opportunity x scope x touch x model | Same weights in long format for easy grouping |
| `v_installment_status` | installment | Paid, partially paid, overdue, upcoming, void |
| `v_contract_financials` | contract | Gross and net cash, refunds, chargebacks, due to date, collection rate, outstanding |
| `v_customer_value` | customer | Realized LTV inputs, repeat buyers, cohort month |
| `v_rep_comp_monthly` | pay item x month | Rep pay per month (base prorated, clawbacks negative) |
| `v_sales_cost_monthly` | month | Media spend, rep pay by type, new customers, blended CAC media-only and fully loaded |
| `v_channel_economics_monthly` | month x channel x model | Media spend, allocated rep pay, leads, customers, cost per lead, CAC media-only and fully loaded, ROAS |
| `v_dq_issues` | one problem | Data quality checks that should return zero rows |

## 8. Metric catalog

All rates are calculated on the business month of the anchor timestamp. "Resolved" means the appointment is no longer `scheduled`.

### Speed and timing
| Metric | Formula | Numerator / Denominator | Source |
|---|---|---|---|
| Speed to lead | first human outbound attempt - opportunity created_at | Report median, not mean (a few overnight leads skew the mean) | `v_opportunity_funnel.speed_to_lead_minutes` |
| Time to first connect | first connected attempt - created_at | Median | `v_opportunity_funnel` |
| Booked in advance | scheduled_start - booked_at | Median hours, all bookings | `v_appointment_facts` |
| Start delay (lateness) | actual_start - scheduled_start | Median minutes, showed calls only. Negative = early | `v_appointment_facts` |
| On-time start rate | showed calls starting within 5 min / showed calls | | `v_appointment_rates_monthly` |
| Cancel lead time | scheduled_start - canceled_at | Hours, canceled, canceled_by_us and rescheduled only | `v_appointment_facts` |
| Time in stage | next changed_at - this changed_at | Median hours per stage | `v_stage_durations` |
| Sales cycle | won_at - created_at | Days, won deals only | `v_opportunity_funnel.days_lead_to_won` |

### Appointments (anchored on scheduled_start)
| Metric | Numerator | Denominator | Note |
|---|---|---|---|
| Show rate | showed | showed + no_show | Of calls that were supposed to happen, how many did |
| No-show rate | no_show | showed + no_show | Equals 1 - show rate. A late cancellation is a cancellation, never a no-show |
| Gross show rate | showed | all resolved bookings | Stricter: every kind of cancel and reschedule counts against you |
| Cancellation rate (by contact) | canceled | all resolved bookings | `canceled` always means the contact canceled |
| Canceled-by-us rate | canceled_by_us | all resolved bookings | Mostly calls dropped because the contact never confirmed |
| Reschedule rate | rescheduled | all resolved bookings | |
| Confirmation rate | confirmed | resolved bookings where a confirmation request was sent | |
| Show rate, confirmed | showed and confirmed | held-eligible (showed + no_show) and confirmed | |
| Show rate, unconfirmed | showed and not confirmed | held-eligible and not confirmed | The gap between these two shows how much confirmation predicts attendance |
| Hours to confirm | confirmed_at - confirmation_requested_at | Median | `v_appointment_facts` |
| Eventual show rate | reschedule chains with any showed row | chains (distinct root_appointment_id) | Did the contact eventually attend, even after moving the call |
| Close rate per held call | closer calls with outcome won | closer calls showed | Per call |

### Funnel (anchored on opportunity created_at, cohort style)
| Metric | Numerator | Denominator |
|---|---|---|
| Contact rate | reached_contacted | all opportunities |
| Booking rate | reached_setter_booked | all opportunities |
| Qualification rate | reached_qualified and not skipped_setter | reached_setter_booked with a held setter call |
| Setter skip rate | skipped_setter | reached_closer_booked |
| Closer booking rate | reached_closer_booked | reached_qualified |
| Opportunity close rate | reached_won (contract signed and first payment cleared) | reached_closer_held |
| Lead to customer rate | reached_won | all opportunities |
| Lost / DQ mix | count by reason_code | all lost or disqualified transitions |

### Money
| Metric | Formula | Source |
|---|---|---|
| Contracted value | list_price_at_sale - discount_amount | `contracts` |
| Discount rate | sum(discount_amount) / sum(list_price_at_sale) | `contracts` |
| Gross cash collected | sum of succeeded charges | `v_contract_financials` |
| Net cash collected | charges - refunds - chargebacks + reversals | `v_contract_financials` |
| Collection rate | gross collected / amount due to date | `v_contract_financials` (due to date = paid on old plan versions + current plan installments due by today) |
| Cash to contract ratio | net cash / contracted value | `v_contract_financials` |
| Refund rate (amount) | sum refunded / gross collected | `v_contract_financials` |
| Refund rate (count) | contracts with any refund / contracts | `v_contract_financials` |
| Chargeback rate | contracts with a net chargeback / contracts | `v_contract_financials` |
| Payment failure rate | failed charges / all charge attempts | `payments` |
| Overdue amount | amount_due - amount_paid where status overdue | `v_installment_status` |

### Marketing and unit economics
| Metric | Formula | Source |
|---|---|---|
| Cost per lead | media spend / attributed leads (lead scope) | `v_channel_economics_monthly` |
| CAC, media only (per channel) | channel media spend / attributed new customers (sale scope) | `v_channel_economics_monthly.cac_media` |
| CAC, fully loaded (per channel) | (channel media spend + allocated rep pay) / attributed new customers | `v_channel_economics_monthly.cac_fully_loaded` |
| Blended CAC, media only | all media spend / all new customers in the month | `v_sales_cost_monthly` |
| Blended CAC, fully loaded | (all media spend + all rep pay) / all new customers in the month | `v_sales_cost_monthly` |
| ROAS (cash) | attributed net cash collected / media spend | `v_channel_economics_monthly` |
| ROAS (contracted) | attributed contracted value / media spend | `v_channel_economics_monthly` |
| Realized LTV | average net cash collected per customer | `v_customer_value` |
| LTV to CAC | realized LTV / blended fully loaded CAC | combine the two views |

New customers count in the month the deal was won (first payment cleared). Rep pay counts in the month earned (base pay prorated by days).

### Attribution models

Two scopes, so each question uses the right touches:

| Scope | Which opportunities | Eligible touches | Used for |
|---|---|---|---|
| lead | all | every touch by the contact up to and including lead creation | lead counts, cost per lead, sharing base pay across channels |
| sale | won only | every touch by the contact up to the won moment (contract signed and first payment cleared) | customers, revenue, CAC, ROAS, sharing commissions across channels |

Lost, disqualified and open deals have no revenue, so they only appear in the lead scope. For a repeat buyer, touches before the previous opportunity was created belong to that earlier cycle and are not counted again. There is no time limit on how far back a touch can be. Direct visits count in every model, including last touch.

| Model | Weight for a touch at position p of n |
|---|---|
| First touch | 1 if p = 1, else 0 |
| Last touch | 1 if p = n, else 0 (direct included) |
| Linear | 1 / n |
| Position based (U-shaped) | n = 1: 1. n = 2: 0.5 each. n >= 3: 0.4 first, 0.4 last, 0.2 / (n - 2) for each middle touch |

Weights add up to 1 per opportunity, scope and model, so credited leads, customers and revenue always add up to the real totals. Comparing models side by side is the point: paid ads usually win last touch at lead creation, while content and organic often win first touch and pick up credit in the sale scope.

## 9. Data to synthesize later (keep it small)

Twelve months is enough to show seasonality and cohorts. Targets:

| Table | Rows | Notes |
|---|---|---|
| teams | 2 | |
| reps | 11 | 5 setters, 4 closers, 2 managers. One setter promoted to closer mid-year to exercise effective dating |
| offers | 2 | For example a $6,000 core program and a $12,000 premium tier |
| campaigns | ~12 | Across paid social, paid search, paid video, plus organic and email placeholders |
| ad_spend_daily | ~1,500 | Only for paid campaigns, only on active days |
| contacts | ~2,000 | |
| opportunities | ~2,100 | About 5% repeat cycles. Every one with a source touch; intel scores spread across 1 to 4 |
| touchpoints | ~6,000 | About 3 per contact, between 1 and 8 |
| outreach_attempts | ~8,000 | |
| opportunity_stage_history | ~9,000 | Generated by walking each opportunity through the stages |
| opportunity_assignments | ~2,600 | Includes some reassignments |
| appointments | ~1,800 | About 1,100 setter calls and 700 closer calls, including reschedules |
| contracts | ~180 | |
| payment_plans | ~190 | A few restructures |
| installments | ~700 | |
| payments | ~900 | Including failures, retries, a few refunds and 2 or 3 chargebacks |
| rep_compensation | ~350 | Monthly base pay for 11 reps (~130 rows), one commission per collected payment (~200), a few bonuses and clawbacks |

Realistic target rates for the generator (so dashboards look believable): setter show rate 60 to 70%, closer show rate 70 to 80%, confirmation rate 65 to 80%, show rate confirmed around 85% vs unconfirmed around 45%, cancellation by contact 6 to 10%, canceled by us 3 to 6%, reschedule 10 to 15%, setter skips 5 to 10% of closer bookings (eligible leads only), close rate per held closer call 25 to 35%, refund rate under 8%, rep pay roughly 1 to 2 times media spend, median speed to lead under 15 minutes in business hours.

`change_log` fills itself through triggers. Load order follows the section numbers in the SQL file.

## 10. How it was validated

The DDL was loaded into a throwaway local PostgreSQL 17 on the build machine (not Supabase): 22 tables and 13 views, no errors.

`tests/smoke_test.sql` runs inside a rolled-back transaction and pushes two leads through the funnel:
- Lead 1 (paid social): confirmed setter call, a closer call canceled by us for no confirmation, a closer call rescheduled by the contact, the rebooked call held while unconfirmed, discounted contract, deposit plan, first payment before the won transition, a failed and a retried installment, a refund, commission and a clawback.
- Lead 2 (referral, intel score 4): skips the setter, goes straight to a closer, pays in full, wins.

Every view returned the expected numbers, `v_dq_issues` returned zero rows, and allocated rep pay matched total rep pay for all four attribution models.

`tests/guardrail_tests.sh` has 40 cases: 37 that must be rejected (including won without a cleared payment, every skip-setter violation, wrong cancel status or reason, confirmation without a date, commission without a contract, clawback without a reason) and 3 that must be accepted (won after payment, an eligible skip, a valid canceled-by-us). All 40 behaved as expected.
