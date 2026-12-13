# Decisions log

Business decisions for CRM Analytics v2. Each one is built into the schema, views and tests.

Decisions 1 to 6 (2026-11-29) were made on the first version of the model. On 2026-12-01 the model was rebuilt on HubSpot's layers and the Winning by Design bowtie (decisions 7 to 22). On 2026-12-02 Samuel answered the open assumptions (decisions 23 to 29), on 2026-12-03 he answered the follow-up questions (decisions 30 to 33), and on 2026-12-12 he confirmed the closer plans and gave the training terms (decisions 34 to 38); rows they replace are marked superseded. Decisions 1 to 6 still hold; where their text below says "opportunity" or "stage won", read "deal" and "deal status won".

| # | Date | Topic | Decision |
|---|---|---|---|
| 1 | 2026-11-29 | When a deal is won | Contract signed AND first payment cleared |
| 2 | 2026-11-29 | Cancellations and confirmation | `canceled` = the contact canceled. New status `canceled_by_us` for when we cancel, mainly because the contact did not confirm. Late cancels are not no-shows. Every appointment tracks confirmation with a confirmation date |
| 3 | 2026-11-29 | Attribution window | Revenue: all touches up to the sale. Leads: touches up to lead creation. Direct is not excluded from last touch |
| 4 | 2026-11-29 | CAC | Fully loaded: media spend plus rep pay. Media-only CAC is still shown next to it |
| 5 | 2026-11-29 | Skipping the setter | Only for organic search website bookings, LinkedIn inbound or referrals, with intel score 3 or 4 |
| 6 | 2026-11-29 | Time zone and currency | America/New_York and USD |
| 7 | 2026-12-01 | Layers | Lifecycle (contact), lead (setter side) and deal (closer side) are separate layers. Outcomes are statuses, not stages |
| 8 | 2026-12-01 | Lead outcomes | Lead `lost` and `disqualified` stay separate statuses |
| 9 | 2026-12-01 | Contract signed | `contract_signed` is a deal stage; won is a status on top of it |
| 10 | 2026-12-01 | Follow-ups | Follow-up is an activity in a `tasks` table, not a stage |
| 11 | 2026-12-01 | History | `lead_history` and `deal_history` log every stage and status change |
| 12 | 2026-12-01 | Lifecycle | Bowtie lifecycle: prospect, lead, MQL, SQL, opportunity, customer, onboarding, active, expansion customer, evangelist |
| 13 | 2026-12-01 | Evangelist | Anyone who referred someone, including non-client partners (`touchpoints.referred_by_contact_id`) |
| 14 | 2026-12-01 | MQL and SAL | MQL = hand-raise plus intel score 2 or more, set automatically. SAL is a timestamp only |
| 15 | 2026-12-01 | Opportunity | Starts at the held closer call, unless the call outcome is disqualified or not interested |
| 16 | 2026-12-01 | Awaiting decision | An opportunity with no decision within 24h of the held closer call (unless disqualified or not interested) |
| 17 | 2026-12-01 | Enrollments and onboarding | One enrollment per won contract. Single onboarding call, now DFY recruitment only, within 5 days of the win (see 31) |
| 18 | 2026-12-01 | Expansion deal types | `upsell` and `cross_sell`, following the offer ladder, with no time window. Training ladder corrected by 24 and 29 |
| 19 | 2026-12-01 | Offer catalog | Nomadic Closer offers and prices seeded into `offers` and `offer_fee_rules` |
| 20 | 2026-12-01 | Closer fee (assumption) | SUPERSEDED by 23. Was: 9% or 6% of first-year comp in two comp bands |
| 21 | 2026-12-01 | First value | Recruitment: first rep placed. Training: first payment cleared plus community join |
| 22 | 2026-12-01 | Defaults kept | SUPERSEDED by 24, 25 and 26. Was: CR7 window 30 days; Ops first value = systems live; both training directions are upsells |
| 23 | 2026-12-02 | Closer fee | Two plans: 9% of the closer's earnings until $100k earned, or 3% until $300k earned (confirmed again by 34). Fee accrues as the closer earns; placement completed when the cap is reached |
| 24 | 2026-12-02 | Training upsell direction | Only $497 program to $5k training is an upsell. $5k to $497 is not |
| 25 | 2026-12-02 | Ops first value | The day the systems go live (`systems_live_at`). Confirmed |
| 26 | 2026-12-02 | Onboarding success (CR7) | SUPERSEDED by 31. Was: onboarding call within 5 days after the first payment, for every offer |
| 27 | 2026-12-02 | Replacement guarantee | Setters, sales managers and CSMs: 30 days. Closers: until the closer reaches the earnings cap. Scope narrowed to DFY only by 32 |
| 28 | 2026-12-02 | Sales manager hire | New hire type `sales_manager`. Fee part SUPERSEDED by 33 (was: NULL amount, `price_pending`) |
| 29 | 2026-12-02 | Training student's company buys | A training student's company buying recruitment (free, DIY or DFY) or Ops systems is NEW BUSINESS, not expansion. The buyer can be a different contact |
| 30 | 2026-12-03 | Replacement closer | Confirmed: a replacement closer continues the same plan and cap |
| 31 | 2026-12-03 | Onboarding | Only DFY recruitment has an onboarding call. It must happen within 5 days of the win (won timestamp). CR7 = DFY recruitment only |
| 32 | 2026-12-03 | Guarantee scope | The replacement guarantee is for DFY placements only. Free and DIY have none |
| 33 | 2026-12-03 | Sales manager fee | $5,000 upfront per sales manager hired, like a CSM |
| 34 | 2026-12-12 | Closer plans confirmed | 3% capped at $300k earned, plus 9% capped at $100k earned. No 6% anywhere in the model |
| 35 | 2026-12-12 | $497 program term | 90-day program. From day 91 the customer keeps paying $97/month, automatically unless canceled (confirmed 2026-12-12, decision 39). Canceling at that point = churn |
| 36 | 2026-12-12 | $5k program term | 1-year program. After the year the customer may continue at $97/month if they want (opt-in). Not opting in = completed, measured as a renewal rate, not churn |
| 37 | 2026-12-12 | $97 months | Recurring kept revenue, not expansion. GRR and NRR part settled by decision 40 |
| 38 | 2026-12-12 | Ops months | Superseded by decision 40 |
| 39 | 2026-12-12 | $497 continuation default | Confirmed: the $97/month starts automatically on day 91 unless the customer cancels |
| 40 | 2026-12-12 | Retained recurring revenue | $97 continuation months and Ops months 2+ are retained recurring revenue: in the GRR and NRR base as kept revenue, never expansion |
| 41 | 2026-12-12 | Dummy data | Everything in the repo and the database is dummy data: fake people, fake companies, example.com emails |

## 1. Won = contract signed and first payment cleared

**Decision.** An opportunity can only move to `won` once there is a signed contract and a succeeded charge, both at or before the moment of the change.

**Why.** A signature without money is a promise, not revenue. Counting only paid deals keeps close rates and revenue honest.

**In the model.**
- The stage history trigger blocks the move to `won` otherwise.
- `won_at` (first transition to won) is the official "sale" moment. It is used for monthly new customers, sales cycle length, and the end of the revenue attribution window.
- `v_dq_issues` flags `paid_contract_not_won`: a contract with a cleared payment whose deal was never moved to won.

## 2. Cancellations, no-shows and confirmation

**Decision.**
- `canceled` always means the contact canceled.
- `canceled_by_us` is a separate status for when we cancel, mainly because the contact did not confirm.
- A late cancellation is still a cancellation. It is never a no-show.
- Every appointment has a confirmation status and a confirmation date.

**In the model.**
- `appointments.status` now has 6 values: scheduled, showed, no_show, canceled, canceled_by_us, rescheduled.
- `canceled_by` must be `contact` for canceled, and `rep` or `system` for canceled_by_us.
- New columns:
  - `confirmation_status`: pending, confirmed, unconfirmed or declined.
  - `confirmation_requested_at`: when we asked.
  - `confirmed_at`: the confirmation date. Required when status is confirmed, empty otherwise.
  - `confirmation_status_at`: when the status stopped being pending.
- New reason category `canceled_by_us`, with these codes:
  - `cbu_not_confirmed`: only accepted when confirmation is really `unconfirmed`.
  - `cbu_disqualified_before_call` and `cbu_duplicate_booking`: for the rare other cases.
- Contact cancellation reasons were reworded to always describe the contact.
- New rates in `v_appointment_rates_monthly`:
  - cancellation rate (by contact)
  - canceled-by-us rate
  - confirmation rate
  - show rate for confirmed calls
  - show rate for unconfirmed calls

## 3. Attribution window

**Decision.** Credit revenue to all touches up to the sale. Direct visits stay in last touch.

**Judgment call for deals that are not won.** Lost, disqualified and open deals have no revenue, so they are attributed with touches up to lead creation, and only for lead counts and cost per lead.

**In the model.** `v_attribution_touch_weights` now has a `scope` column:
- `lead`: every opportunity, touches up to lead creation.
- `sale`: won opportunities, all touches up to `won_at`.

There is no time limit on how far back a touch can be. For repeat buyers, touches that belong to the previous cycle are not counted again. The old 90-day window is gone.

## 4. Fully loaded CAC

**Decision.** Rep pay counts in CAC.

**In the model.**
- New table `rep_compensation`, with four kinds of pay:
  - `base_pay`, for a period
  - `commission`, tied to a contract and optionally to the payment that triggered it
  - `bonus`
  - `clawback`, which needs a reason
- Every pay item has `earned_at` and `paid_at`.
- New views:
  - `v_rep_comp_monthly`: base pay prorated by days, clawbacks negative.
  - `v_sales_cost_monthly`: blended CAC, media only and fully loaded.
- `v_channel_economics_monthly` now shows `cac_media` and `cac_fully_loaded`.

How rep pay is split across channels:
- Pay tied to a contract follows that contract's sale attribution weights.
- Base pay and team bonuses follow each channel's share of attributed leads that month.

## 5. Skipping the setter

**Decision.** A lead may go straight to a closer only when both conditions hold:
- **Source:** a website booking from organic search, OR LinkedIn inbound, OR a referral.
- **Intel score:** 3 or 4. The score runs from 1 to 4, and 4 is the best.

**In the model.**
- `opportunities` gets `source_touchpoint_id` (the touch that created the lead), plus `intel_score`, `intel_scored_at` and `intel_scored_by_rep_id`.
- New channel `linkedin_inbound`.
- Function `crm_v2.can_skip_setter(opportunity, time)` checks both conditions. The score must have been set at or before the skip.
- The stage history trigger blocks reaching closer_booked or later without passing through qualified unless the function allows it.
- `v_dq_issues` flags `closer_call_without_qualification`, which catches bookings made before the stage was updated.
- `v_opportunity_funnel.skipped_setter` marks skipped deals.

## 6. Time zone and currency

**Decision.** Business days and months use America/New_York. All money is in USD.

**In the model.** No change. `crm_v2.biz_date()` and `crm_v2.biz_month()` hold the time zone in one place.

## 7. Three layers: lifecycle, lead, deal (2026-12-01)

**Decision.** Follow HubSpot's split between lifecycle stage (contact), lead (setter work) and deal (closer work). Lost, disqualified, nurture and follow-up are not pipeline stages because they can happen at any point.

**In the model.**
- `opportunities` and `opportunity_stage_history` were replaced by `leads` + `lead_history` and `deals` + `deal_history`.
- Lead stages: new, attempting, connected, setter_booked, setter_held. Lead statuses: open, qualified, lost, disqualified, nurture.
- Deal stages: closer_booked, closer_held, contract_signed. Deal statuses: open, won, lost.
- Stages only move forward. Going back, or reopening a closed record, needs a `stage_regression` reason.
- "Lost at which stage" is still answered: the stage at the moment of closing is kept in the history row (`v_closed_at_stage`).
- Lifecycle is never typed. `v_contact_lifecycle` derives it from the other tables.

## 8. Lead lost and disqualified stay separate (2026-12-01)

Lost means a fit contact said no or went silent (`lost_*` reasons, including `lost_not_interested` for a "no" on the first reply). Disqualified means not a fit (`dq_*` reasons). Mixing them would hide whether the problem is targeting or selling.

## 9. contract_signed is a deal stage (2026-12-01)

The signature is a real step with its own time, so it is a stage. Won is the status that follows once the first payment clears (decision 1). The trigger only allows `won` from `contract_signed`.

## 10. Follow-up is an activity (2026-12-01)

New table `tasks` (`follow_up`, `rebook`, `confirmation`, `onboarding`, `check_in`) on a lead or a deal, with `due_at`, `completed_at` and `status`. On time = completed at or before `due_at`. Follow-up closer calls are normal `appointments` rows.

## 11. lead_history and deal_history (2026-12-01)

Append-only. Each row can change the stage, the status, or both. A trigger checks the move and then updates `current_stage`, `status` and `last_changed_at` on the parent row. Direct updates of those columns are blocked.

## 12. Bowtie lifecycle (2026-12-01)

| Stage | Entry (first time) | Source |
|---|---|---|
| prospect | contact created | `contacts.created_at` |
| lead | first lead created | `leads.created_at` |
| mql | MQL rule met (decision 14) | `leads.mql_at` |
| sql | lead qualified | `lead_history` to_status = qualified |
| opportunity | held closer call, outcome not DQ / not interested (decision 15) | `appointments` |
| customer / onboarding | first deal won | `deal_history` to_status = won (the enrollment starts) |
| active | first value reached (decision 21) | `v_enrollment_health.first_value_at` |
| expansion_customer | first upsell or cross-sell won | `deal_history` + `deals.deal_type` |
| evangelist | referred someone (decision 13) | `touchpoints.referred_by_contact_id` |

## 13. Evangelist includes non-client partners (2026-12-01)

A referral touch must name the referrer (`referred_by_contact_id`, required when `touch_type = referral`). Any contact who referred someone is an evangelist, even if they never bought. `contacts.is_partner` marks partners, and `v_contact_lifecycle.is_non_client_evangelist` flags them.

## 14. MQL automatic, SAL as a timestamp (2026-12-01)

- MQL = the lead's source touch is a hand-raise (`form_submit`, `application`, `calendar_booking`, `dm`, `referral`) AND `intel_score >= 2`.
- A trigger sets `leads.mql_at` (the later of lead creation and scoring time). It cannot be typed, and once set it stays.
- Intel score is filled by the enrichment automation (no rep column any more).
- SAL is `leads.sales_accepted_at` = first outbound attempt by a human setter, set by a trigger on `outreach_attempts`. It feeds speed to lead and the SAL SLA rates (within 5 minutes, within 1 hour, acceptance rate).

## 15. Opportunity starts at the held closer call (2026-12-01)

Lifecycle `opportunity` and `v_deal_funnel.is_opportunity` start at the first closer call with status `showed`, unless its outcome is `disqualified` or `not_interested`. Closer call outcomes are now: won, follow_up, not_interested, disqualified, nurture.

## 16. Awaiting decision within 24h (2026-12-01)

`v_deal_funnel.entered_awaiting_decision` = opportunity AND no won/lost decision within 24 hours of the end of the first held closer call. Those deals are the follow-up cohort (`v_followup_deals`). `is_awaiting_decision_now` flags open ones, and `v_dq_issues` flags any without a follow-up task.

## 17. Enrollments and the onboarding call (2026-12-01)

- Winning a deal creates its `enrollments` row automatically (`started_at` = won time).
- New appointment type `onboarding_call`, attached to the enrollment.
- Single call: only one original onboarding booking per enrollment (unique index). Reschedules chain from it.
- Within 5 days: the original booking must be made after the win and scheduled within 5 days of the win (trigger; changed on 2026-12-02 and again on 2026-12-03, see 31). Only DFY recruitment has an onboarding call. A reschedule may go past day 5, so real life can still be recorded; `v_dq_issues` flags `onboarding_call_late` and `v_bowtie_right_monthly` reports it as CR7 (decision 26).

## 18. Upsell and cross-sell per the offer ladder, no time window (2026-12-01)

- `deals.deal_type`: `new_business`, `upsell`, `cross_sell`. Expansion deals point to `parent_contract_id`.
- An expansion deal must be for the same contact, the parent contract must be won, and the move must exist in `offer_ladder` with the same type.
- Ladder: free job post to DIY or DFY (upsell), DIY to DFY (upsell), any recruitment offer to DFY Ops systems (cross-sell), $497 program to $5k training (upsell). Corrected on 2026-12-02: $5k to $497 is no longer an upsell (see 24), and nothing leads out of training (see 29).
- No time window: CR9 and NRR count expansion to date. `v_contract_roots` rolls every expansion up to the original contract so it stays in the right cohort.
- Expansion deals are not attributed to marketing and their commissions are not CAC (they are tracked as expansion cost).

## 19. Nomadic Closer offer catalog (2026-12-01)

| Offer | Line | Fee rules |
|---|---|---|
| Free job post | Recruitment, B2B | $0 per job post |
| DIY recruitment | Recruitment, B2B | $497 per job post |
| DFY recruitment | Recruitment, B2B | $1,000 admin fee at signing; per hire: setter $3,000, CSM $5,000, sales manager (price not set yet), closer plan of 9% of earnings until $100k earned or 3% until $300k earned (decision 23) |
| DFY Ops systems | Operations, B2B | $5,000 per month, recurring. Cross-sell after recruitment; new business otherwise (decision 29) |
| Sales training | Training, B2C | $5,000 |
| Training program | Training, B2C | $497 |

**In the model.**
- `offers` no longer has a single price. Prices live in `offer_fee_rules` (types `signing_flat`, `per_job_post`, `per_hire_flat`, `per_hire_percent`, `monthly_recurring`).
- Every amount owed is a `contract_fees` row tied to a rule. A trigger checks that the amount matches the price list and the right link exists (job post, placement or billing month). Discounts need a reason.
- Committed revenue (signing value) = fees incurred at signing. Fees after signing (more hires, more job posts) are usage expansion. Monthly fees after signing (Ops months 2+, $97 continuation) are retained recurring revenue (decision 40).
- Won still needs the first payment cleared, except when the signing value is $0 (free job post), because there is nothing to pay. The contract still needs its signing fee row.
- New tables `job_posts` and `placements` for recruitment delivery.

## 20. Closer placement fee: assumption (2026-12-01), SUPERSEDED by 23

Samuel said: "a closer which we charge 9% capped at $100k or 6% capped at $300k". Our reading: the fee is a percentage of the closer's first-year compensation; 9% when that comp is up to $100k, 6% when it is above $100k and up to $300k. Seeded as two bands with no overlap. A closer above $300k had no fee rule and the fee insert failed. **Corrected on 2026-12-02 (decision 23): the fee is on earnings as they accrue, not on first-year comp, the second plan is 3% (not 6%), and the "no rule above $300k" assumption is removed.**

## 21. First value (2026-12-01)

- Recruitment offers (free, DIY, DFY): first value = first rep placed (`placements.placed_at`).
- Training offers ($5k and $497): first value is immediate, at first payment cleared plus community join (`enrollments.community_joined_at`), the later of the two.
- Used by lifecycle `active` and time to first value (`v_enrollment_health`). CR7 now uses the onboarding call (decision 26).

## 22. Defaults and assumptions (2026-12-01), mostly SUPERSEDED on 2026-12-02

- **CR7 window** (superseded by 26): onboarding success = first value within 30 days of close (default from the proposal). It may be too short for recruitment, where the first placement can take longer. `reached_first_value_rate` (no window) is shown next to it.
- **Ops systems first value** (confirmed by 25): not defined by Samuel at the time. Assumed `enrollments.systems_live_at` (systems handed over and live).
- **$497 to $5k** (corrected by 24): counted as an upsell too. Samuel then said only $497 to $5k is an upsell; $5k to $497 was wrong.
- **Ops months after the first** (superseded by decision 40): counted as usage expansion in NRR, like extra hires. An MRR-style retention view for Ops could be added later.

## 23. Closer fee: two plans on accrued earnings (2026-12-02)

Samuel corrected decision 20: "9% capped at $100k" and "3% capped at $300k" (not 6%). The fee is a percentage of the placed closer's earnings as they accrue, not of first-year comp. A closer can reach the cap within a month. The placement is completed once the closer's earnings reach the cap.

**In the model.**
- Fee rules `dfy_closer_plan_9pct` (rate 0.09, `earnings_cap` 100,000) and `dfy_closer_plan_3pct` (rate 0.03, `earnings_cap` 300,000). Both fees top out at $9,000. The old comp band columns are gone and there is no "comp" wording left.
- `placements.fee_rule_id` stores the plan chosen for a closer (required for closers on DFY).
- New append-only table `closer_earnings`: one row per earnings report (amount, `earned_at`). A trigger sets `counted_amount` (the part under the cap), `cumulative_counted` and `accrued_fee` = rate x counted earnings (difference of rounded totals, so the fee rows add up exactly to rate x cap). Earnings after the cap are refused.
- Each earnings row creates its own `contract_fees` row automatically (linked by `closer_earning_id`). Closer fees cannot be typed by hand.
- `placements.completed_at` is set by the trigger when cumulative earnings reach the cap. It cannot be typed.
- `v_placements` shows earnings toward the cap, the fee accrued, the max fee, completion and days to complete.
- If a closer is replaced under the guarantee, the replacement continues the same plan and cap (earnings of the chain are added up), so the customer never pays more than rate x cap per closer seat. Confirmed by Samuel on 2026-12-03 (decision 30).

## 24. Training upsell direction (2026-12-02)

Only $497 program to $5k training is an upsell. $5k to $497 is not, so that ladder row was removed. A $497 purchase after the $5k training is new business (it needs its own qualified lead).

## 25. Ops systems first value (2026-12-02)

Confirmed: first value for DFY Ops systems is the day the systems go live (`enrollments.systems_live_at`).

## 26. Onboarding success (CR7) within 5 days of the first payment (2026-12-02), SUPERSEDED by 31

- The onboarding call must happen within the first 5 days after the $1,000 admin fee is paid. This replaces the 30-day first value window.
- `crm_v2.onboarding_anchor()` = first succeeded charge on the contract (the admin fee for DFY). For $0 offers (free job post) it falls back to close time.
- The booking trigger checks the original onboarding booking against this anchor. `v_enrollment_health.onboarding_within_5d` and `days_to_onboarding_call` are measured from it, `v_bowtie_right_monthly.cr7_onboarding_success` = onboarding calls held within 5 days / customers, and `v_dq_issues.onboarding_call_late` uses it too.
- `first_value_within_30d` and `activated_within_30d` were removed. `reached_first_value_rate` and median days to first value stay as delivery metrics.
- Assumption to confirm (answered by 31): the same anchor (first cleared payment) is used for every offer, not only DFY. Samuel: the window starts at the win, and only DFY recruitment has onboarding. `onboarding_anchor()` was removed.

## 27. Replacement guarantee (2026-12-02)

- Setters, sales managers and CSMs: 30-day replacement guarantee from `placed_at`.
- Closers: guarantee until the closer reaches the plan cap. After the cap (`completed_at` set), no replacement.
- `placements` gets `ended_at` and `end_reason_code` (new reason category `placement_end`: `pe_quit`, `pe_let_go`, `pe_no_start`) and `replaces_placement_id` (one replacement per placement). A trigger checks the guarantee: same contract and role, the replaced rep left first, non-closers left within 30 days of placement, closers had not reached the cap.
- A replacement is not charged a new hire fee (the fee trigger refuses it). `v_placements` shows `guarantee_ends_at`, `guarantee_active`, `left_under_guarantee` and `was_replaced`; `v_dq_issues.replacement_owed` flags reps that left under guarantee without a replacement.
- Assumption to confirm (answered by 32): the guarantee rules apply to placements on any recruitment offer. Samuel: DFY only.

## 28. Sales manager hire type (2026-12-02), fee SUPERSEDED by 33

`hire_role` now includes `sales_manager`. Its fee is unknown, so rule `dfy_hire_sales_manager` is seeded with amount NULL and `price_pending = true`. No fee can be charged against it (the trigger refuses it), and `v_dq_issues.hire_fee_price_pending` flags each sales manager placement until the price is set. Nothing was invented. Samuel set the price on 2026-12-03 (decision 33).

## 29. A training student's company buying is new business (2026-12-02)

Samuel: if a training (B2C) student's company buys recruitment (free, DIY or DFY) or DFY Ops systems, it is NEW BUSINESS, not a cross-sell. The buyer is often not the student but the owner or a manager.

**In the model.**
- The offer ladder has no path out of training. On top of that, the deal trigger refuses any upsell or cross-sell from a training contract to a recruitment or Ops offer, with a message that says to create a new lead.
- The company buyer is their own contact with their own lead and `new_business` deal (the deal contact must match the lead contact, so the buyer can be different from the student).
- New column `leads.sourced_from_contract_id` links that lead to the student's training contract. It must point to a training contract signed before the lead, and the lead must be for recruitment or operations. `v_lead_funnel.sourced_from_training` reports these leads; they count as new customers in CAC and new business in the bowtie, not as expansion.
- If the student referred the buyer, a `referral` touch from the student also makes the student an evangelist (decision 13).

## 30. Replacement closer keeps the plan and cap (2026-12-03)

Samuel confirmed the assumption in decision 23: a replacement closer continues the same plan and the same cap. No model change; the rule was already built (the replacement inherits `fee_rule_id`, and earnings of the whole replacement chain count toward one cap).

## 31. Onboarding: DFY recruitment only, within 5 days of the win (2026-12-03)

Samuel: the 5-day window starts when the deal is won, and only DFY recruitment has onboarding. Free job post, DIY, both trainings and DFY Ops systems have no onboarding call.

**In the model.**
- New flag `offers.has_onboarding`, true only for `rec_dfy`.
- The appointment trigger refuses any `onboarding_call` for an enrollment whose offer has no onboarding. The original booking must be made after the win and scheduled within 5 days of `enrollments.started_at` (the won timestamp). Reschedules may still pass day 5.
- `crm_v2.onboarding_anchor()` was removed.
- `v_enrollment_health`: new column `has_onboarding`; `onboarding_within_5d` is NULL for offers without onboarding; `days_to_onboarding_call` is counted from the win.
- `v_bowtie_right_monthly`: new column `dfy_recruitment_customers`; `cr7_onboarding_success` = DFY recruitment customers with the call held within 5 days of the win / DFY recruitment customers (NULL in a month with none).
- `v_dq_issues.onboarding_call_late` only checks DFY recruitment enrollments.

## 32. Replacement guarantee: DFY only (2026-12-03)

Samuel: the replacement guarantee is only for DFY. Free job post and DIY placements have no guarantee.

**In the model.**
- New flag `offers.has_replacement_guarantee`, true only for `rec_dfy`.
- The placement trigger refuses a replacement (`replaces_placement_id`) on an offer without the guarantee.
- `v_placements`: new column `has_guarantee`; for free and DIY placements `guarantee_ends_at` is NULL and `guarantee_active` and `left_under_guarantee` are false. `guarantee_active` is also false once the rep has left.
- `v_dq_issues.replacement_owed` therefore only flags DFY placements (it reads `left_under_guarantee`).

## 33. Sales manager fee: $5,000 (2026-12-03)

Samuel: the sales manager hire fee is $5,000 upfront, like a CSM. Rule `dfy_hire_sales_manager` now has amount 5,000 and `price_pending = false`. The `price_pending` column and the `hire_fee_price_pending` check stay in the model for any future fee that is agreed before its price is known; no rule uses them today.

## 34. Closer plans confirmed (2026-12-12)

Samuel confirmed: 3% capped at $300k (plus 9% capped at $100k), both on the placed closer's earnings as they accrue (decision 23). Checked: the seeds (`dfy_closer_plan_9pct` rate 0.09 cap 100,000 and `dfy_closer_plan_3pct` rate 0.03 cap 300,000), the docs and the tests all say 3%. The only "6%" left is the historical quote in decision 20, which is marked superseded. A guardrail test now checks the two seeded plans.

## 35. $497 program: 90 days, then $97/month automatically (2026-12-12)

Samuel: the $497 training is a 90-day program; after day 90 the customer keeps paying $97 per month.

**Confirmed (decision 39):** the $97/month starts automatically on day 91 unless the customer cancels. Canceling at that point counts as churn.

**In the model.**
- `offers.program_days` = 90 and `offers.continuation_mode` = `automatic` for the $497 offer.
- `enrollments.program_ends_at` = won time + program days, set by a trigger and fixed.
- New fee rule `training_497_continuation`: `monthly_recurring`, $97, `starts_after_days` = 90. The fee trigger refuses a continuation month before the term ends or after the enrollment churned or completed.
- Canceling is recorded as enrollment status `churned` with the new reason `ec_canceled_continuation`. Canceling with no $97 month billed = churn at term end; canceling after one or more $97 months = continuation churn.
- `v_dq_issues.continuation_not_billed` flags an active $497 enrollment past day 90 with no $97 month billed for last month.

## 36. $5k program: 1 year, then an optional $97/month (2026-12-12)

Samuel: the $5k training is a 1-year program. After the year, customers can continue at $97/month if they want. This replaces the short-lived "unknown after the year" open point from earlier the same day.

**In the model.**
- `offers.program_days` = 365 and `offers.continuation_mode` = `opt_in` for the $5k offer.
- New fee rule `training_5k_continuation`: `monthly_recurring`, $97, `starts_after_days` = 365, same checks as the $497 one.
- A customer who does not opt in is marked `completed` at the end of the term. That is not churn: `v_training_retention.declined_continuation` is true and `churned_at_term_end` stays false. The $5k is measured with a continuation (renewal) rate = converted / active at term end.
- `v_dq_issues.program_term_open` flags a $5k enrollment more than 30 days past its term with no $97 month and not marked completed.

## 37. $97 months are recurring kept revenue, not expansion (2026-12-12)

- `offer_fee_rules.starts_after_days` marks continuation fees. They are not due at signing (`offer_signing_price` ignores them) and they are not usage expansion.
- `v_contract_financials`: new column `continuation_fees`; `usage_fees_after_signing` no longer includes them; total billed, due to date, collection rate, outstanding balance and written off include them.
- `v_customer_value` has a `continuation_fees` column; `v_bowtie_right_monthly` has `continuation_revenue`. Continuation is not in CR9 expansion or in NRR.
- New views: `v_training_retention` (training enrollment: term end, active at term end, converted to continuation, churned during the program, churned at term end, declined continuation, continuation months and continuation churn) and `v_training_retention_monthly` (month x training offer: term-end cohort with continuation rate and $497 term-end churn rate; continuation book with customers at the start of the month, billed, continuation churn rate and continuation MRR).
- Settled by decision 40: kept continuation revenue is part of the GRR and NRR base.

## 38. Ops months unchanged (2026-12-12)

**Superseded by decision 40.** Until then, Ops months after signing were counted as usage expansion (CR9 and NRR).

## 39. $497 continuation is automatic by default (2026-12-12)

Samuel confirmed the assumption in decision 35: the $97/month starts automatically on day 91 unless the customer cancels. No model change; `continuation_mode` stays `automatic` for the $497 offer.

## 40. $97 months and Ops months 2+ are retained recurring revenue (2026-12-12)

Samuel: the $97 continuation months and the DFY Ops months after the first are retained recurring revenue. They count in GRR and NRR as kept revenue, not as expansion. Supersedes decision 38 and settles the open point of decision 37.

**In the model.**
- `v_contract_financials`: `usage_fees_after_signing` = later hires and job posts only. New column `recurring_fees_after_signing` = monthly fees after signing (Ops months 2+ and $97 months). `continuation_fees` stays as the training part of it.
- `v_customer_value`: new column `recurring_fees`.
- `v_bowtie_right_monthly`: retained base = committed revenue + retained recurring revenue (on the original contract and on its expansion contracts). New columns `retained_recurring_revenue` and `retained_base`.
  - GRR (CR8) = (retained base - original contract losses) / retained base
  - CR9 expansion = (hire and job post fees after signing + upsell and cross-sell contracts at signing, net of their losses) / (started revenue + retained recurring revenue)
  - NRR = (retained base - original losses + net expansion) / retained base
- An Ops cross-sell still counts as expansion for its first month (the signing value of the new contract). Its months 2+ are retained recurring revenue.

## 41. Dummy data everywhere (2026-12-12)

Rule from Samuel: everything in the repo and in the database is dummy data. Fake people, fake companies, example.com emails, no real customers, reps or names. The tests and the generator (`data/generate.py`) follow it. The generated data is loaded into the Supabase project crm-analytics-v2, schema `crm_v2`.

