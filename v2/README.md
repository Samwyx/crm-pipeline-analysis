# CRM Analytics v2

v2 rebuilds the CRM data model for **Nomadic Closer** (recruitment for B2B sales teams, plus B2C sales training). It follows HubSpot's layers (lifecycle, lead, deal) and the Winning by Design **bowtie**, so the funnel keeps going after the sale: onboarding, first value, retention and expansion.

The model covers:
- the full bowtie lifecycle per contact: prospect, lead, MQL, SQL, opportunity, customer, onboarding, active, expansion customer, evangelist
- a setter-side lead pipeline and a closer-side deal pipeline, with stages that only move forward and outcomes (lost, disqualified, nurture, won) as statuses with reasons
- setter, closer and onboarding calls: show, no-show, cancellation, canceled-by-us, confirmation and reschedule rates, booked-in-advance time, start delay, speed to lead
- follow-ups as tasks, and follow-up effectiveness for deals awaiting a decision
- the Nomadic Closer offer catalog and price list (job posts, admin fee, per-hire fees, closer % plans on accrued earnings up to a cap, monthly Ops systems, training programs with a 90-day or 1-year term and a $97/month continuation), upsells and cross-sells on an offer ladder
- contracts, fees, payment plans, payments, refunds and chargebacks; enrollments, job posts, placements (with the DFY replacement guarantee), the DFY onboarding call and closer earnings for delivery
- training retention (term end, continuation rate, continuation churn), multi-touch attribution (first, last, linear, position based), CAC media only and fully loaded, ROAS, LTV, GRR and NRR
- a timestamp and a reason on every important change, plus a full audit log

**Status: schema plus dummy data.** v2 lives in the Supabase project **crm-analytics-v2**, schema `crm_v2`, loaded with the dummy data described below (no credentials are kept in this repo). Business decisions are in `docs/decisions.md`.

**Everything is dummy data.** All people, companies and campaigns are invented and every email is `@example.com`. No real customers, reps or names appear in the repo or in the database.

## Folder layout

```
v2/
  README.md                  this file
  schema/crm_v2.sql          the whole model: enums, 32 tables, triggers, seed config, 27 views, RLS
  docs/data_model.md         layers, lifecycle, entities, ERD, rules, views and metric catalog
  docs/decisions.md          every business decision with its date
  tests/smoke_test.sql       12 customer stories through every layer, prints the main views
  tests/guardrail_tests.sh   103 cases that must fail or must pass
  data/generate.py           seeded dummy data generator (writes data/seed_data.sql)
  data/validate.sql          row counts, data quality and headline metrics after a load
  data/requirements.txt      none: standard library only
```

`data/seed_data.sql` (about 6 MB) is not committed: run the generator to rebuild it. The same seed always gives the same file.

## Dummy data

`data/generate.py` builds about 17 months of history (July 2025 to the as-of date, 2026-12-12 12:00 America/New_York) for about 1,700 contacts. It writes SQL that inserts through the schema, so every trigger and guardrail checks every row.

What it covers:
- channel mix with daily ad spend on paid social, search and video campaigns; organic, LinkedIn, email, referral and direct leads
- setter and closer teams (a setter promoted to closer, reps who leave), customer success and a manager, with monthly base pay, commissions and clawbacks
- speed to lead, outreach attempts, setter and closer calls with shows, no-shows, cancellations, canceled-by-us, confirmations and reschedules, rebook and follow-up tasks
- lost, disqualified and nurture outcomes with reasons, and the skip-setter rule
- offer mix: free job post, DIY, DFY (setter, CSM, sales manager and closer hires on both % plans, the 30-day replacement guarantee, the onboarding call), DFY Ops months, the $497 and $5k programs with the $97 continuation (automatic and opt-in)
- upsells and cross-sells on the offer ladder, and new business from training students' companies
- payment plans, failed charges and retries, refunds, chargebacks and defaults
- referral partners and customer referrals (evangelists), multi-touch attribution
- work after the as-of date stays open: future calls, open follow-ups, unpaid future installments

```bash
python3 data/generate.py                      # writes data/seed_data.sql (seed 20261212)
createdb crm_dummy
psql -d crm_dummy -v ON_ERROR_STOP=1 -f schema/crm_v2.sql -f data/seed_data.sql
psql -d crm_dummy -f data/validate.sql        # v_dq_issues should be empty
```

The load refuses to run if `crm_v2` already has data. Data quality checks compare against the current time, so open items (calls, follow-ups, continuation months) start to show in `v_dq_issues` as days pass after the as-of date. Regenerate with a later as-of date to refresh it.

## How to run the tests

You need a throwaway local Postgres 15 or newer (validated on 17). Never run these against the Supabase project (the guardrail script drops and recreates the schema).

```bash
createdb crm_test
psql -d crm_test -v ON_ERROR_STOP=1 -f schema/crm_v2.sql -f tests/smoke_test.sql
PGDATABASE=crm_test bash tests/guardrail_tests.sh
```

- The smoke test runs in one transaction and rolls back. `v_dq_issues` should print 0 rows.
- The guardrail script drops and recreates `crm_v2` for each case. Every "must fail" line should show an `ERROR` and every "must pass" line should show `OK`. Any line with `FAIL` means a rule is broken.
- Last run (2026-12-12, Postgres 17): schema loads cleanly, smoke test passes with 0 data quality issues (including the decision 40 retained revenue check), guardrails 76 of 76 must-fail cases fail as expected and 27 of 27 must-pass cases pass.
- Some checks compare against the current date (for example open calls and continuation months due), so the smoke test is dated for runs in December 2026; after that a few `v_dq_issues` rows can appear just because time passed.
