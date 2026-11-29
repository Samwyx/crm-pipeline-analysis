# CRM Analytics v2

v2 rebuilds this project as a full RevOps data model for a high-ticket sales team. Marketing brings in leads, setters qualify them and book calls, closers run the sales calls, and customers pay in full or on a payment plan.

v1 (the files outside this folder) analyzes a public Kaggle CRM dataset. v2 is a new design in its own Postgres schema, `crm_v2`, and does not change v1.

## What it covers

- An 11-stage pipeline with entry and exit rules, plus a timestamped history of every stage change
- Setter and closer appointments: show rate, no-show rate, cancellation and reschedule rates, booked-in-advance time, start delay, speed to lead
- Rep roles with start and end dates, and setter and closer ownership history
- Marketing touchpoints with UTM fields, campaigns, daily ad spend, and four attribution models (first touch, last touch, linear, position based)
- Contracts, payment plans, installments and a payments ledger: cash collected vs contracted, collection rate, refunds, chargebacks, CAC, ROAS, LTV
- A reason code on every important decision, checked by the database
- A generic audit log of every change

## Status

Schema only. The only rows it inserts are configuration (stages, reason codes, channels). Synthetic data comes next.

Some business choices are still open (see `docs/open_questions.md`). Each one already has a sensible default in the schema, so nothing is blocked.

## Folder layout

```
v2/
  README.md                 this file
  schema/crm_v2.sql         full DDL: tables, triggers, configuration rows, analytics views
  docs/data_model.md        methodology, ERD, grain of every table, design tradeoffs, metric catalog
  docs/open_questions.md    business decisions to confirm
  tests/smoke_test.sql      walks one lead through the whole funnel and checks every view
  tests/guardrail_tests.sh  16 cases that should each be rejected by the database
```

## How to run the tests

You need PostgreSQL 15 or newer with the btree_gist extension available (included in standard installs and on Supabase). Use an empty, throwaway database.

```
createdb crm_test
psql -d crm_test -v ON_ERROR_STOP=1 -f schema/crm_v2.sql
psql -d crm_test -f tests/smoke_test.sql
PGDATABASE=crm_test bash tests/guardrail_tests.sh
```

The smoke test runs in a transaction and rolls back, so it leaves no data. The guardrail script drops and recreates `crm_v2` for each case, and every line should show an ERROR. A line that says "NO ERROR" means a rule is not being enforced.

## Results so far

Loaded on PostgreSQL 17: 21 tables and 11 views created with no errors. The smoke test returned the expected numbers in every view, and all 16 guardrail cases were rejected.
