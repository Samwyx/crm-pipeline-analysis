# Decisions log

Business decisions for CRM Analytics v2. Each one is built into the schema, views and tests.

Decisions 1 to 6 (2026-11-29) were made on the first version of the model. On 2026-12-01 the model was rebuilt on HubSpot's layers and the Winning by Design bowtie (decisions 7 to 22). Decisions 1 to 6 still hold; where their text below says "opportunity" or "stage won", read "deal" and "deal status won".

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
| 17 | 2026-12-01 | Enrollments and onboarding | One enrollment per won contract, with a single onboarding call that must happen within 5 days of close |
| 18 | 2026-12-01 | Expansion deal types | `upsell` and `cross_sell`, following the offer ladder, with no time window |
| 19 | 2026-12-01 | Offer catalog | Nomadic Closer offers and prices seeded into `offers` and `offer_fee_rules` |
| 20 | 2026-12-01 | Closer fee (assumption) | 9% of first-year comp when comp is up to $100k; 6% when above $100k and up to $300k |
| 21 | 2026-12-01 | First value | Recruitment: first rep placed. Training: first payment cleared plus community join |
| 22 | 2026-12-01 | Defaults kept | Onboarding success window 30 days (CR7); Ops systems first value = systems live; $497 to $5k is also an upsell (assumptions, to confirm) |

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
- Within 5 days: the original booking must be made after close and scheduled within 5 days of close (trigger). A reschedule may go past day 5, so real life can still be recorded; `v_dq_issues` flags `onboarding_call_late` and `v_bowtie_right_monthly` reports the onboarding SLA rate.

## 18. Upsell and cross-sell per the offer ladder, no time window (2026-12-01)

- `deals.deal_type`: `new_business`, `upsell`, `cross_sell`. Expansion deals point to `parent_contract_id`.
- An expansion deal must be for the same contact, the parent contract must be won, and the move must exist in `offer_ladder` with the same type.
- Ladder: free job post to DIY or DFY (upsell), DIY to DFY (upsell), any recruitment offer to DFY Ops systems (cross-sell), $5k training to $497 program (upsell, Samuel), $497 program to $5k training (upsell, assumption).
- No time window: CR9 and NRR count expansion to date. `v_contract_roots` rolls every expansion up to the original contract so it stays in the right cohort.
- Expansion deals are not attributed to marketing and their commissions are not CAC (they are tracked as expansion cost).

## 19. Nomadic Closer offer catalog (2026-12-01)

| Offer | Line | Fee rules |
|---|---|---|
| Free job post | Recruitment, B2B | $0 per job post |
| DIY recruitment | Recruitment, B2B | $497 per job post |
| DFY recruitment | Recruitment, B2B | $1,000 admin fee at signing; per hire: setter $3,000, CSM $5,000, closer 9% or 6% of first-year comp (decision 20) |
| DFY Ops systems | Operations, B2B | $5,000 per month, recurring. Sold as a cross-sell |
| Sales training | Training, B2C | $5,000 |
| Training program | Training, B2C | $497 |

**In the model.**
- `offers` no longer has a single price. Prices live in `offer_fee_rules` (types `signing_flat`, `per_job_post`, `per_hire_flat`, `per_hire_percent`, `monthly_recurring`).
- Every amount owed is a `contract_fees` row tied to a rule. A trigger checks that the amount matches the price list and the right link exists (job post, placement or billing month). Discounts need a reason.
- Committed revenue (signing value) = fees incurred at signing. Fees after signing (more hires, more job posts, more Ops months) are usage expansion.
- Won still needs the first payment cleared, except when the signing value is $0 (free job post), because there is nothing to pay. The contract still needs its signing fee row.
- New tables `job_posts` and `placements` for recruitment delivery.

## 20. Closer placement fee: assumption to confirm (2026-12-01)

Samuel said: "a closer which we charge 9% capped at $100k or 6% capped at $300k". Our reading: the fee is a percentage of the closer's first-year compensation; 9% when that comp is up to $100k, 6% when it is above $100k and up to $300k. Seeded as two bands with no overlap. A closer above $300k has no fee rule and the fee insert fails. **Flagged to Samuel to confirm.**

## 21. First value (2026-12-01)

- Recruitment offers (free, DIY, DFY): first value = first rep placed (`placements.placed_at`).
- Training offers ($5k and $497): first value is immediate, at first payment cleared plus community join (`enrollments.community_joined_at`), the later of the two.
- Used by lifecycle `active`, time to first value and CR7 (`v_enrollment_health`).

## 22. Defaults and assumptions still open (2026-12-01)

- **CR7 window**: onboarding success = first value within 30 days of close (default from the proposal). It may be too short for recruitment, where the first placement can take longer. `reached_first_value_rate` (no window) is shown next to it.
- **Ops systems first value**: not defined by Samuel. Assumed `enrollments.systems_live_at` (systems handed over and live).
- **$497 to $5k**: counted as an upsell too (Samuel only named $5k to $497).
- **Ops months after the first**: counted as usage expansion in NRR, like extra hires. An MRR-style retention view for Ops could be added later.
