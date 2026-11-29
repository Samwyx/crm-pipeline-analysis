# CRM Analytics v2

v2 rebuilds this project as a full RevOps data model for a high-ticket sales team. Marketing brings in leads, setters qualify them and book calls, closers run the sales calls, and customers pay in full or on a payment plan.

v1 (the files outside this folder) analyzes a public Kaggle CRM dataset. v2 is a new design in its own Postgres schema, `crm_v2`, and does not change v1.

## What it covers

- An 11-stage pipeline with entry and exit rules, plus a timestamped history of every stage change. A deal is won only when the contract is signed and the first payment has cleared
- Setter and closer appointments: show rate, no-show rate, cancellations by the contact vs by us, reschedules, confirmation rate (with a confirmation date on every call), show rate of confirmed vs unconfirmed calls, booked-in-advance time, start delay, speed to lead
- A skip-setter rule: only organic search bookings, LinkedIn inbound and referrals with an intel score of 3 or 4 may go straight to a closer
- Rep roles with start and end dates, and setter and closer ownership history
- Marketing touchpoints with UTM fields, campaigns, daily ad spend, and four attribution models (first touch, last touch, linear, position based), crediting revenue to every touch up to the sale
- Contracts, payment plans, installments and a payments ledger: cash collected vs contracted, collection rate, refunds, chargebacks, ROAS, LTV
- Rep compensation (base pay, commissions, bonuses, clawbacks), so CAC is shown both media only and fully loaded
- A reason code on every important decision, checked by the database
- A generic audit log of every change

## Status

Schema only. The only rows it inserts are configuration (stages, reason codes, channels). Synthetic data comes next.

All six business decisions (what counts as won, cancellations and confirmation, attribution window, fully loaded CAC, skipping the setter, time zone and currency) were made on 2026-11-29 and are recorded in `docs/decisions.md`.

## Folder layout

```
v2/
  README.md                 this file
  schema/crm_v2.sql         full DDL: tables, triggers, configuration rows, analytics views
  docs/data_model.md        methodology, ERD, grain of every table, design tradeoffs, metric catalog
  docs/decisions.md         business decisions and how each one shows up in the model
  tests/smoke_test.sql      walks two leads through the funnel (one skips the setter) and checks every view
  tests/guardrail_tests.sh  40 cases: 37 the database must reject, 3 it must accept
```

## How to run the tests

You need PostgreSQL 15 or newer with the btree_gist extension available (included in standard installs and on Supabase). Use an empty, throwaway database.

```
createdb crm_test
psql -d crm_test -v ON_ERROR_STOP=1 -f schema/crm_v2.sql
psql -d crm_test -f tests/smoke_test.sql
PGDATABASE=crm_test bash tests/guardrail_tests.sh
```

The smoke test runs in a transaction and rolls back, so it leaves no data. The guardrail script drops and recreates `crm_v2` for each case. "Must fail" lines should show an ERROR and "must pass" lines should show OK. Any line with FAIL means a rule is not working.

## Results so far

Loaded on PostgreSQL 17: 22 tables and 13 views created with no errors. The smoke test returned the expected numbers in every view with zero data quality issues, and all 40 guardrail cases behaved as expected.
