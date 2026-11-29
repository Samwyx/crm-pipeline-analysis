# Decisions log

Business decisions for CRM Analytics v2. Each one replaces an earlier open question and is built into the schema, views and tests.

| # | Date | Topic | Decision |
|---|---|---|---|
| 1 | 2026-11-29 | When a deal is won | Contract signed AND first payment cleared |
| 2 | 2026-11-29 | Cancellations and confirmation | `canceled` = the contact canceled. New status `canceled_by_us` for when we cancel, mainly because the contact did not confirm. Late cancels are not no-shows. Every appointment tracks confirmation with a confirmation date |
| 3 | 2026-11-29 | Attribution window | Revenue: all touches up to the sale. Leads: touches up to lead creation. Direct is not excluded from last touch |
| 4 | 2026-11-29 | CAC | Fully loaded: media spend plus rep pay. Media-only CAC is still shown next to it |
| 5 | 2026-11-29 | Skipping the setter | Only for organic search website bookings, LinkedIn inbound or referrals, with intel score 3 or 4 |
| 6 | 2026-11-29 | Time zone and currency | America/New_York and USD |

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
