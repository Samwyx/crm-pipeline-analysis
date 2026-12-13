-- Smoke test for crm_v2 (Nomadic Closer). Walks realistic records through
-- every layer of the bowtie and prints the main views. Run on a throwaway
-- database right after loading schema/crm_v2.sql:
--   psql -v ON_ERROR_STOP=1 -f schema/crm_v2.sql -f tests/smoke_test.sql
-- Everything runs inside one transaction that is rolled back at the end.
--
-- Stories:
--   Luis  (B2C)  paid social lead > setter call > closer calls (canceled_by_us,
--                rescheduled, held with follow_up) > 2 follow-ups > $497 program
--                > onboarding call > community join (first value) > upsell to
--                the $5k training on a payment plan (one failed charge)
--   Rita  (B2B)  referred by Pat (a non-client partner, so Pat becomes an
--                evangelist) > skips the setter (referral + intel 4) > DFY
--                recruitment > setter hired ($3k), quits on day 14, replaced
--                free under the 30-day guarantee > closer on plan A (9% of
--                earnings until $100k earned) reaches the cap in November
--                ($9,000 total fee, placement completed) > sales manager hired
--                ($5,000) > onboarding call within 5 days of the win (only DFY
--                recruitment has one)
--                > cross-sell DFY Ops systems ($5k / month)
--   Nina         lost at stage connected ("not interested" on the first reply)
--   Omar         no-show on the setter call, then disqualified
--   Fred  (B2B)  organic search booking + intel 3 skips the setter > free job post ($0, won without payment)
--                > hires a setter through it (no hire fee, no guarantee, no onboarding call)
--   Gina         awaiting decision after the closer call > follow-up on time > lost on price
--   Hugo         open deal, closer call booked for January 2027 (pipeline forecast)
--   Owen  (B2B)  Luis's boss: Luis refers him, his company buys DFY Ops systems.
--                NEW BUSINESS (own lead, different buyer), sourced from Luis's
--                training contract, not a cross-sell
--   Tia   ($497) 90-day program, $97/month starts automatically on day 91, 3 months
--                billed, cancels in November (continuation churn)
--   Paul  ($497) cancels on day 90 (churn at term end, no $97 month)
--   Vera  ($5k)  1-year program, opts in to $97/month after the year (renewal)
--   Walt  ($5k)  1-year program, does not opt in: completed, not churn

\set ON_ERROR_STOP on
set timezone = 'America/New_York';
begin;

-- People and config -------------------------------------------------------
insert into crm_v2.teams (name) values ('Sales team');
insert into crm_v2.reps (full_name, email, hired_at) values
  ('Sofia Setter', 'sofia@example.com', '2025-01-01'),
  ('Carlos Closer', 'carlos@example.com', '2025-01-01'),
  ('Ana Success', 'ana@example.com', '2025-01-01'),
  ('Mia Manager', 'mia@example.com', '2025-01-01');
insert into crm_v2.rep_role_assignments (rep_id, team_id, role, valid_from) values
  (1, 1, 'setter', '2025-01-01'), (2, 1, 'closer', '2025-01-01'),
  (3, 1, 'customer_success', '2025-01-01'), (4, 1, 'manager', '2025-01-01');
insert into crm_v2.campaigns (channel_code, platform, platform_campaign_id, name, utm_campaign, business_line, started_on) values
  ('paid_social', 'meta', 'm1', 'Training Q4', 'trn_q4', 'training', '2026-10-01');
insert into crm_v2.ad_spend_daily (campaign_id, spend_date, spend_amount, impressions, clicks) values
  (1, '2026-10-01', 150, 20000, 300), (1, '2026-10-02', 150, 21000, 310), (1, '2026-11-01', 400, 50000, 700);

insert into crm_v2.contacts (full_name, email, company_name, is_partner, created_at) values
  ('Luis', 'luis@example.com', null, false, '2026-10-01 09:00'),
  ('Pat Partner', 'pat@example.com', 'Pat Media', true, '2026-09-01 09:00'),
  ('Rita', 'rita@example.com', 'Acme', false, '2026-10-10 09:00'),
  ('Nina', 'nina@example.com', null, false, '2026-10-15 10:00'),
  ('Omar', 'omar@example.com', null, false, '2026-10-20 10:00'),
  ('Fred', 'fred@example.com', 'FredCo', false, '2026-11-03 10:00'),
  ('Gina', 'gina@example.com', null, false, '2026-11-05 10:00'),
  ('Hugo', 'hugo@example.com', null, false, '2026-11-28 10:00');

insert into crm_v2.touchpoints (contact_id, touched_at, touch_type, channel_code, campaign_id, referred_by_contact_id, utm_source, utm_campaign) values
  (1, '2026-10-01 09:00', 'ad_click',        'paid_social',      1, null, 'meta', 'trn_q4'),   -- 1
  (1, '2026-10-02 09:50', 'page_view',       'direct',           null, null, null, null),      -- 2
  (1, '2026-10-02 10:00', 'form_submit',     'paid_social',      1, null, 'meta', 'trn_q4'),   -- 3
  (3, '2026-10-10 09:00', 'referral',        'referral',         null, 2, null, null),         -- 4
  (4, '2026-10-15 10:00', 'form_submit',     'paid_social',      1, null, 'meta', 'trn_q4'),   -- 5
  (5, '2026-10-20 10:00', 'form_submit',     'organic_social',   null, null, null, null),      -- 6
  (6, '2026-11-03 10:00', 'calendar_booking','organic_search',   null, null, 'google', null),  -- 7
  (7, '2026-11-05 10:00', 'dm',              'organic_social',   null, null, null, null),      -- 8
  (8, '2026-11-28 10:00', 'form_submit',     'paid_social',      1, null, 'meta', 'trn_q4');   -- 9

-- Leads (MQL is set automatically) -----------------------------------------
insert into crm_v2.leads (contact_id, business_line, source_touchpoint_id, created_at, intel_score, intel_scored_at) values
  (1, 'training',    3, '2026-10-02 10:00', 2, '2026-10-02 10:01'),   -- 1 Luis
  (3, 'recruitment', 4, '2026-10-10 09:00', 4, '2026-10-10 09:02'),   -- 2 Rita
  (4, 'training',    5, '2026-10-15 10:00', 1, '2026-10-15 10:01'),   -- 3 Nina (not MQL)
  (5, 'training',    6, '2026-10-20 10:00', 2, '2026-10-20 10:01'),   -- 4 Omar
  (6, 'recruitment', 7, '2026-11-03 10:00', 3, '2026-11-03 10:01'),   -- 5 Fred
  (7, 'training',    8, '2026-11-05 10:00', 3, '2026-11-05 10:01'),   -- 6 Gina
  (8, 'training',    9, '2026-11-28 10:00', 2, '2026-11-28 10:01');   -- 7 Hugo
insert into crm_v2.owner_assignments (lead_id, rep_id, assigned_at) values
  (1, 1, '2026-10-02 10:00'), (3, 1, '2026-10-15 10:00'), (4, 1, '2026-10-20 10:00'),
  (6, 1, '2026-11-05 10:00'), (7, 1, '2026-11-28 10:00');

-- Luis: setter side
insert into crm_v2.outreach_attempts (lead_id, rep_id, channel, direction, attempted_at, connected) values
  (1, 1, 'phone', 'outbound', '2026-10-02 10:04', false),
  (1, 1, 'sms',   'outbound', '2026-10-02 11:00', true);
insert into crm_v2.lead_history (lead_id, changed_at, from_stage, to_stage, from_status, to_status, changed_by_rep_id) values
  (1, '2026-10-02 10:04', 'new', 'attempting', 'open', 'open', 1),
  (1, '2026-10-02 11:00', 'attempting', 'connected', 'open', 'open', 1);
insert into crm_v2.appointments (appointment_type, lead_id, host_rep_id, booking_method, booked_by_rep_id, booked_at, scheduled_start, scheduled_end,
                                 confirmation_status, confirmation_requested_at, confirmed_at, confirmation_status_at) values
  ('setter_call', 1, 1, 'rep_booked', 1, '2026-10-02 11:05', '2026-10-03 15:00', '2026-10-03 15:45',
   'confirmed', '2026-10-03 09:00', '2026-10-03 09:30', '2026-10-03 09:30');                                   -- appt 1
insert into crm_v2.lead_history (lead_id, changed_at, from_stage, to_stage, from_status, to_status, changed_by_rep_id) values
  (1, '2026-10-02 11:05', 'connected', 'setter_booked', 'open', 'open', 1);
update crm_v2.appointments set status = 'showed', actual_start = '2026-10-03 15:02', ended_at = '2026-10-03 15:40', outcome = 'qualified'
 where appointment_id = 1;
insert into crm_v2.lead_history (lead_id, changed_at, from_stage, to_stage, from_status, to_status, changed_by_rep_id) values
  (1, '2026-10-03 15:40', 'setter_booked', 'setter_held', 'open', 'open', 1),
  (1, '2026-10-03 15:41', 'setter_held', 'setter_held', 'open', 'qualified', 1);

-- Luis: closer side. He buys the $497 program first (deal 1).
insert into crm_v2.deals (contact_id, lead_id, deal_type, offer_id, created_at)
select 1, 1, 'new_business', offer_id, '2026-10-03 15:45' from crm_v2.offers where offer_code = 'trn_training_program_497';   -- deal 1
insert into crm_v2.owner_assignments (deal_id, rep_id, assigned_at) values (1, 2, '2026-10-03 15:45');
insert into crm_v2.appointments (appointment_type, deal_id, host_rep_id, booking_method, booked_by_rep_id, booked_at, scheduled_start, scheduled_end,
                                 confirmation_status, confirmation_requested_at, confirmation_status_at) values
  ('closer_call', 1, 2, 'rep_booked', 1, '2026-10-03 15:45', '2026-10-05 17:00', '2026-10-05 18:00',
   'unconfirmed', '2026-10-05 09:00', '2026-10-05 14:00');                                                     -- appt 2
update crm_v2.appointments set status = 'canceled_by_us', canceled_at = '2026-10-05 14:00', canceled_by = 'system', status_reason_code = 'cbu_not_confirmed'
 where appointment_id = 2;
insert into crm_v2.appointments (appointment_type, deal_id, host_rep_id, booking_method, booked_by_rep_id, booked_at, scheduled_start, scheduled_end) values
  ('closer_call', 1, 2, 'rep_booked', 1, '2026-10-05 14:30', '2026-10-06 17:00', '2026-10-06 18:00');          -- appt 3
update crm_v2.appointments set status = 'rescheduled', canceled_at = '2026-10-06 10:00', canceled_by = 'contact', status_reason_code = 'rs_contact_conflict'
 where appointment_id = 3;
insert into crm_v2.appointments (appointment_type, deal_id, host_rep_id, booking_method, booked_at, scheduled_start, scheduled_end, rescheduled_from_appointment_id,
                                 confirmation_status, confirmation_requested_at, confirmed_at, confirmation_status_at) values
  ('closer_call', 1, 2, 'self_scheduled', '2026-10-06 10:00', '2026-10-07 17:00', '2026-10-07 18:00', 3,
   'confirmed', '2026-10-07 09:00', '2026-10-07 09:10', '2026-10-07 09:10');                                   -- appt 4
update crm_v2.appointments set status = 'showed', actual_start = '2026-10-07 17:03', ended_at = '2026-10-07 18:00', outcome = 'follow_up'
 where appointment_id = 4;
insert into crm_v2.deal_history (deal_id, changed_at, from_stage, to_stage, from_status, to_status, changed_by_rep_id) values
  (1, '2026-10-07 18:00', 'closer_booked', 'closer_held', 'open', 'open', 2);
insert into crm_v2.tasks (task_type, deal_id, owner_rep_id, created_at, due_at, status, completed_at, channel, result) values
  ('follow_up', 1, 2, '2026-10-07 18:05', '2026-10-08 18:00', 'completed', '2026-10-08 12:00', 'phone', 'reached'),
  ('follow_up', 1, 2, '2026-10-08 12:05', '2026-10-09 12:00', 'completed', '2026-10-09 12:45', 'video_call', 'decision_won');
-- contract, signing fee, paid in full, won
insert into crm_v2.contracts (deal_id, offer_id, closer_rep_id, signed_at) select 1, offer_id, 2, '2026-10-09 13:00' from crm_v2.deals where deal_id = 1;   -- contract 1
insert into crm_v2.contract_fees (contract_id, fee_rule_id, incurred_at, list_amount)
select 1, fee_rule_id, '2026-10-09 13:00', 497 from crm_v2.offer_fee_rules where fee_code = 'training_497_fee';
insert into crm_v2.payment_plans (contract_id, version, plan_type, frequency, effective_from) values (1, 1, 'paid_in_full', 'one_time', '2026-10-09 13:00');
insert into crm_v2.installments (payment_plan_id, seq, due_date, amount_due) values (1, 1, '2026-10-09', 497);                          -- installment 1
insert into crm_v2.payments (contract_id, installment_id, txn_type, status, amount, attempted_at, resolved_at, processor_txn_id) values
  (1, 1, 'charge', 'succeeded', 497, '2026-10-09 13:05', '2026-10-09 13:10', 'ch_1');
insert into crm_v2.deal_history (deal_id, changed_at, from_stage, to_stage, from_status, to_status, changed_by_rep_id) values
  (1, '2026-10-09 13:00', 'closer_held', 'contract_signed', 'open', 'open', 2),
  (1, '2026-10-09 13:15', 'contract_signed', 'contract_signed', 'open', 'won', 2);
-- delivery: enrollment 1 was created by the won trigger. Training has no onboarding call (only DFY recruitment does).
update crm_v2.enrollments set community_joined_at = '2026-10-09 20:00' where enrollment_id = 1;

-- Luis upsell: $497 program to the $5k training (the only training upsell), deal 2, on a payment plan
insert into crm_v2.deals (contact_id, deal_type, parent_contract_id, offer_id, created_at)
select 1, 'upsell', 1, offer_id, '2026-11-01 10:00' from crm_v2.offers where offer_code = 'trn_sales_training_5k';
insert into crm_v2.owner_assignments (deal_id, rep_id, assigned_at) values (2, 2, '2026-11-01 10:00');
insert into crm_v2.appointments (appointment_type, deal_id, host_rep_id, booking_method, booked_at, scheduled_start, scheduled_end,
                                 status, actual_start, ended_at, outcome) values
  ('closer_call', 2, 2, 'self_scheduled', '2026-11-01 10:00', '2026-11-02 16:00', '2026-11-02 16:30', 'showed', '2026-11-02 16:00', '2026-11-02 16:25', 'won');   -- appt 6
insert into crm_v2.contracts (deal_id, offer_id, closer_rep_id, signed_at) select 2, offer_id, 2, '2026-11-02 16:30' from crm_v2.deals where deal_id = 2;      -- contract 2
insert into crm_v2.contract_fees (contract_id, fee_rule_id, incurred_at, list_amount)
select 2, fee_rule_id, '2026-11-02 16:30', 5000 from crm_v2.offer_fee_rules where fee_code = 'training_5k_fee';
insert into crm_v2.payment_plans (contract_id, version, plan_type, frequency, effective_from) values (2, 1, 'deposit_plus_installments', 'monthly', '2026-11-02 16:30');
insert into crm_v2.installments (payment_plan_id, seq, due_date, amount_due, is_deposit) values
  (2, 1, '2026-11-02', 1000, true), (2, 2, '2026-12-01', 2000, false), (2, 3, '2027-01-01', 2000, false);   -- installments 2, 3, 4
insert into crm_v2.payments (contract_id, installment_id, txn_type, status, amount, attempted_at, resolved_at, processor_txn_id, reason_code) values
  (2, 2, 'charge', 'succeeded', 1000, '2026-11-02 16:31', '2026-11-02 16:35', 'ch_2', null),
  (2, 3, 'charge', 'failed',    2000, '2026-12-01 09:00', '2026-12-01 09:00', 'ch_3', 'pf_insufficient_funds'),
  (2, 3, 'charge', 'succeeded', 2000, '2026-12-01 15:00', '2026-12-01 15:01', 'ch_4', null);
insert into crm_v2.deal_history (deal_id, changed_at, from_stage, to_stage, from_status, to_status, changed_by_rep_id) values
  (2, '2026-11-02 16:25', 'closer_booked', 'closer_held', 'open', 'open', 2),
  (2, '2026-11-02 16:30', 'closer_held', 'contract_signed', 'open', 'open', 2),
  (2, '2026-11-02 16:40', 'contract_signed', 'contract_signed', 'open', 'won', 2);
update crm_v2.enrollments set community_joined_at = '2026-11-02 17:00' where enrollment_id = 2;

-- Rita: referral from a non-client partner, skips the setter, DFY recruitment
insert into crm_v2.lead_history (lead_id, changed_at, from_stage, to_stage, from_status, to_status) values
  (2, '2026-10-10 09:30', 'new', 'new', 'open', 'qualified');
insert into crm_v2.deals (contact_id, lead_id, deal_type, offer_id, created_at)
select 3, 2, 'new_business', offer_id, '2026-10-10 09:35' from crm_v2.offers where offer_code = 'rec_dfy';                                  -- deal 3
insert into crm_v2.owner_assignments (deal_id, rep_id, assigned_at) values (3, 2, '2026-10-10 09:35');
insert into crm_v2.appointments (appointment_type, deal_id, host_rep_id, booking_method, booked_at, scheduled_start, scheduled_end,
                                 status, actual_start, ended_at, outcome) values
  ('closer_call', 3, 2, 'self_scheduled', '2026-10-10 09:35', '2026-10-11 15:00', '2026-10-11 16:00', 'showed', '2026-10-11 15:00', '2026-10-11 15:55', 'won');
insert into crm_v2.contracts (deal_id, offer_id, closer_rep_id, signed_at) select 3, offer_id, 2, '2026-10-11 16:10' from crm_v2.deals where deal_id = 3;   -- contract 3
insert into crm_v2.contract_fees (contract_id, fee_rule_id, incurred_at, list_amount)
select 3, fee_rule_id, '2026-10-11 16:10', 1000 from crm_v2.offer_fee_rules where fee_code = 'dfy_admin_fee';
insert into crm_v2.payment_plans (contract_id, version, plan_type, frequency, effective_from) values (3, 1, 'paid_in_full', 'one_time', '2026-10-11 16:10');
insert into crm_v2.installments (payment_plan_id, seq, due_date, amount_due) values (3, 1, '2026-10-11', 1000);
insert into crm_v2.payments (contract_id, installment_id, txn_type, status, amount, attempted_at, resolved_at, processor_txn_id) values
  (3, 5, 'charge', 'succeeded', 1000, '2026-10-11 16:12', '2026-10-11 16:15', 'ch_5');
insert into crm_v2.deal_history (deal_id, changed_at, from_stage, to_stage, from_status, to_status, changed_by_rep_id) values
  (3, '2026-10-11 16:00', 'closer_booked', 'closer_held', 'open', 'open', 2),
  (3, '2026-10-11 16:10', 'closer_held', 'contract_signed', 'open', 'open', 2),
  (3, '2026-10-11 16:20', 'contract_signed', 'contract_signed', 'open', 'won', 2);
insert into crm_v2.appointments (appointment_type, enrollment_id, host_rep_id, booking_method, booked_by_rep_id, booked_at, scheduled_start, scheduled_end,
                                 status, actual_start, ended_at, outcome) values
  ('onboarding_call', 3, 3, 'rep_booked', 3, '2026-10-11 17:00', '2026-10-13 15:00', '2026-10-13 15:45', 'showed', '2026-10-13 15:05', '2026-10-13 15:40', 'completed');
insert into crm_v2.job_posts (contract_id, hire_role, title, published_at) values
  (3, 'setter', 'Appointment setter (remote)', '2026-10-12 09:00'),
  (3, 'closer', 'High-ticket closer', '2026-10-20 09:00');
-- Setter placed, quits after 14 days (inside the 30-day guarantee), replaced at no new fee.
insert into crm_v2.placements (contract_id, job_post_id, hire_role, candidate_name, placed_at) values
  (3, 1, 'setter', 'Sam Setter', '2026-10-25 12:00');                                                         -- placement 1
insert into crm_v2.contract_fees (contract_id, fee_rule_id, incurred_at, placement_id, list_amount)
select 3, fee_rule_id, '2026-10-25 12:00', 1, 3000 from crm_v2.offer_fee_rules where fee_code = 'dfy_hire_setter';
update crm_v2.placements set ended_at = '2026-11-08 12:00', end_reason_code = 'pe_quit' where placement_id = 1;
insert into crm_v2.placements (contract_id, job_post_id, hire_role, candidate_name, placed_at, replaces_placement_id) values
  (3, 1, 'setter', 'Sue Setter', '2026-11-15 12:00', 1);                                                      -- placement 2 (replacement, no fee)
-- Closer on plan A (9% of earnings until $100k earned). Reaches the cap within the month.
insert into crm_v2.placements (contract_id, job_post_id, hire_role, candidate_name, fee_rule_id, placed_at)
select 3, 2, 'closer', 'Cleo Closer', fee_rule_id, '2026-11-02 12:00' from crm_v2.offer_fee_rules where fee_code = 'dfy_closer_plan_9pct';   -- placement 3
insert into crm_v2.closer_earnings (placement_id, earned_at, amount, source) values
  (3, '2026-11-15 18:00', 60000, 'customer report'),     -- 9% x 60,000 = 5,400
  (3, '2026-11-29 18:00', 55000, 'customer report');     -- only 40,000 counts: 3,600, cap reached, placement completed
-- Sales manager placed: $5,000 upfront, like a CSM (Samuel, 2026-12-03).
insert into crm_v2.placements (contract_id, hire_role, candidate_name, placed_at) values
  (3, 'sales_manager', 'Max Manager', '2026-11-20 12:00');                                                    -- placement 4
insert into crm_v2.contract_fees (contract_id, fee_rule_id, incurred_at, placement_id, list_amount)
select 3, fee_rule_id, '2026-11-20 12:00', 4, 5000 from crm_v2.offer_fee_rules where fee_code = 'dfy_hire_sales_manager';
insert into crm_v2.payments (contract_id, contract_fee_id, txn_type, status, amount, attempted_at, resolved_at, processor_txn_id)
select 3, f.contract_fee_id, 'charge', 'succeeded', f.list_amount, f.incurred_at + interval '1 day', f.incurred_at + interval '1 day 5 minutes', 'ch_fee_' || f.contract_fee_id
  from crm_v2.contract_fees f where f.contract_id = 3 and f.placement_id is not null;

-- Rita cross-sell: DFY Ops systems, $5k per month (deal 4)
insert into crm_v2.deals (contact_id, deal_type, parent_contract_id, offer_id, created_at)
select 3, 'cross_sell', 3, offer_id, '2026-11-15 10:00' from crm_v2.offers where offer_code = 'ops_dfy_systems';
insert into crm_v2.owner_assignments (deal_id, rep_id, assigned_at) values (4, 2, '2026-11-15 10:00');
insert into crm_v2.appointments (appointment_type, deal_id, host_rep_id, booking_method, booked_at, scheduled_start, scheduled_end,
                                 status, actual_start, ended_at, outcome) values
  ('closer_call', 4, 2, 'self_scheduled', '2026-11-15 10:00', '2026-11-16 14:00', '2026-11-16 15:00', 'showed', '2026-11-16 14:00', '2026-11-16 14:50', 'won');
insert into crm_v2.contracts (deal_id, offer_id, closer_rep_id, signed_at) select 4, offer_id, 2, '2026-11-16 15:00' from crm_v2.deals where deal_id = 4;   -- contract 4
insert into crm_v2.contract_fees (contract_id, fee_rule_id, incurred_at, billing_month, list_amount)
select 4, fee_rule_id, '2026-11-16 15:00', '2026-11-01', 5000 from crm_v2.offer_fee_rules where fee_code = 'ops_monthly_fee';
insert into crm_v2.payment_plans (contract_id, version, plan_type, frequency, effective_from) values (4, 1, 'paid_in_full', 'one_time', '2026-11-16 15:00');
insert into crm_v2.installments (payment_plan_id, seq, due_date, amount_due) values (4, 1, '2026-11-16', 5000);
insert into crm_v2.payments (contract_id, installment_id, txn_type, status, amount, attempted_at, resolved_at, processor_txn_id) values
  (4, 6, 'charge', 'succeeded', 5000, '2026-11-16 15:02', '2026-11-16 15:05', 'ch_8');
insert into crm_v2.deal_history (deal_id, changed_at, from_stage, to_stage, from_status, to_status, changed_by_rep_id) values
  (4, '2026-11-16 14:50', 'closer_booked', 'closer_held', 'open', 'open', 2),
  (4, '2026-11-16 15:00', 'closer_held', 'contract_signed', 'open', 'open', 2),
  (4, '2026-11-16 15:10', 'contract_signed', 'contract_signed', 'open', 'won', 2);
update crm_v2.enrollments set systems_live_at = '2026-11-25 12:00' where enrollment_id = 4;
insert into crm_v2.contract_fees (contract_id, fee_rule_id, incurred_at, billing_month, list_amount)
select 4, fee_rule_id, '2026-11-30 00:00', '2026-12-01', 5000 from crm_v2.offer_fee_rules where fee_code = 'ops_monthly_fee';

-- Nina: lost at "connected" on the first reply (a status, not a stage)
insert into crm_v2.outreach_attempts (lead_id, rep_id, channel, direction, attempted_at, connected) values
  (3, 1, 'sms', 'outbound', '2026-10-15 10:05', true);
insert into crm_v2.lead_history (lead_id, changed_at, from_stage, to_stage, from_status, to_status, changed_by_rep_id, reason_code) values
  (3, '2026-10-15 10:05', 'new', 'attempting', 'open', 'open', 1, null),
  (3, '2026-10-15 10:30', 'attempting', 'connected', 'open', 'open', 1, null),
  (3, '2026-10-15 10:31', 'connected', 'connected', 'open', 'lost', 1, 'lost_not_interested');

-- Omar: no-show on the setter call, then disqualified
insert into crm_v2.outreach_attempts (lead_id, rep_id, channel, direction, attempted_at, connected) values
  (4, 1, 'phone', 'outbound', '2026-10-20 10:10', true);
insert into crm_v2.lead_history (lead_id, changed_at, from_stage, to_stage, from_status, to_status, changed_by_rep_id) values
  (4, '2026-10-20 10:10', 'new', 'connected', 'open', 'open', 1),
  (4, '2026-10-20 10:15', 'connected', 'setter_booked', 'open', 'open', 1);
insert into crm_v2.appointments (appointment_type, lead_id, host_rep_id, booking_method, booked_by_rep_id, booked_at, scheduled_start, scheduled_end,
                                 status, status_reason_code) values
  ('setter_call', 4, 1, 'rep_booked', 1, '2026-10-20 10:15', '2026-10-21 12:00', '2026-10-21 12:30', 'no_show', 'ns_forgot');
insert into crm_v2.lead_history (lead_id, changed_at, from_stage, to_stage, from_status, to_status, changed_by_rep_id, reason_code) values
  (4, '2026-10-22 09:00', 'setter_booked', 'setter_booked', 'open', 'disqualified', 1, 'dq_no_budget');

-- Fred: organic search booking + intel 3 skips the setter; free job post won at $0
insert into crm_v2.lead_history (lead_id, changed_at, from_stage, to_stage, from_status, to_status) values
  (5, '2026-11-03 10:05', 'new', 'new', 'open', 'qualified');
insert into crm_v2.deals (contact_id, lead_id, deal_type, offer_id, created_at)
select 6, 5, 'new_business', offer_id, '2026-11-03 10:05' from crm_v2.offers where offer_code = 'rec_free_job_post';                       -- deal 5
insert into crm_v2.owner_assignments (deal_id, rep_id, assigned_at) values (5, 2, '2026-11-03 10:05');
insert into crm_v2.appointments (appointment_type, deal_id, host_rep_id, booking_method, booked_at, scheduled_start, scheduled_end,
                                 status, actual_start, ended_at, outcome) values
  ('closer_call', 5, 2, 'self_scheduled', '2026-11-03 10:00', '2026-11-04 11:00', '2026-11-04 11:30', 'showed', '2026-11-04 11:00', '2026-11-04 11:30', 'won');
insert into crm_v2.contracts (deal_id, offer_id, closer_rep_id, signed_at) select 5, offer_id, 2, '2026-11-04 12:00' from crm_v2.deals where deal_id = 5;   -- contract 5
insert into crm_v2.job_posts (contract_id, hire_role, title, published_at) values (5, 'setter', 'Setter wanted', '2026-11-04 12:00');
insert into crm_v2.contract_fees (contract_id, fee_rule_id, incurred_at, job_post_id, list_amount)
select 5, fee_rule_id, '2026-11-04 12:00', 3, 0 from crm_v2.offer_fee_rules where fee_code = 'free_job_post_fee';
insert into crm_v2.deal_history (deal_id, changed_at, from_stage, to_stage, from_status, to_status, changed_by_rep_id) values
  (5, '2026-11-04 11:30', 'closer_booked', 'closer_held', 'open', 'open', 2),
  (5, '2026-11-04 12:00', 'closer_held', 'contract_signed', 'open', 'open', 2),
  (5, '2026-11-04 12:05', 'contract_signed', 'contract_signed', 'open', 'won', 2);
-- No onboarding call on the free job post. Fred hires a setter through his post;
-- free posts have no replacement guarantee and no hire fee.
insert into crm_v2.placements (contract_id, job_post_id, hire_role, candidate_name, placed_at) values
  (5, 3, 'setter', 'Fay Setter', '2026-11-20 12:00');                                                          -- placement 5

-- Gina: awaiting decision, follow-up on time, lost on price
insert into crm_v2.outreach_attempts (lead_id, rep_id, channel, direction, attempted_at, connected) values
  (6, 1, 'dm', 'outbound', '2026-11-05 10:03', true);
insert into crm_v2.lead_history (lead_id, changed_at, from_stage, to_stage, from_status, to_status, changed_by_rep_id) values
  (6, '2026-11-05 10:03', 'new', 'connected', 'open', 'open', 1),
  (6, '2026-11-05 10:10', 'connected', 'setter_booked', 'open', 'open', 1);
insert into crm_v2.appointments (appointment_type, lead_id, host_rep_id, booking_method, booked_by_rep_id, booked_at, scheduled_start, scheduled_end,
                                 status, actual_start, ended_at, outcome) values
  ('setter_call', 6, 1, 'rep_booked', 1, '2026-11-05 10:10', '2026-11-06 10:00', '2026-11-06 10:30', 'showed', '2026-11-06 10:00', '2026-11-06 10:25', 'qualified');
insert into crm_v2.lead_history (lead_id, changed_at, from_stage, to_stage, from_status, to_status, changed_by_rep_id) values
  (6, '2026-11-06 10:25', 'setter_booked', 'setter_held', 'open', 'qualified', 1);
insert into crm_v2.deals (contact_id, lead_id, deal_type, offer_id, created_at)
select 7, 6, 'new_business', offer_id, '2026-11-06 10:30' from crm_v2.offers where offer_code = 'trn_sales_training_5k';                   -- deal 6
insert into crm_v2.owner_assignments (deal_id, rep_id, assigned_at) values (6, 2, '2026-11-06 10:30');
insert into crm_v2.appointments (appointment_type, deal_id, host_rep_id, booking_method, booked_by_rep_id, booked_at, scheduled_start, scheduled_end,
                                 status, actual_start, ended_at, outcome) values
  ('closer_call', 6, 2, 'rep_booked', 1, '2026-11-06 10:30', '2026-11-08 17:00', '2026-11-08 18:00', 'showed', '2026-11-08 17:00', '2026-11-08 17:50', 'follow_up');
insert into crm_v2.deal_history (deal_id, changed_at, from_stage, to_stage, from_status, to_status, changed_by_rep_id) values
  (6, '2026-11-08 17:50', 'closer_booked', 'closer_held', 'open', 'open', 2);
insert into crm_v2.tasks (task_type, deal_id, owner_rep_id, created_at, due_at, status, completed_at, channel, result) values
  ('follow_up', 6, 2, '2026-11-08 18:00', '2026-11-09 18:00', 'completed', '2026-11-09 11:00', 'phone', 'reached');
insert into crm_v2.deal_history (deal_id, changed_at, from_stage, to_stage, from_status, to_status, changed_by_rep_id, reason_code) values
  (6, '2026-11-12 12:00', 'closer_held', 'closer_held', 'open', 'lost', 2, 'lost_price');

-- Hugo: open deal, closer call next week
insert into crm_v2.outreach_attempts (lead_id, rep_id, channel, direction, attempted_at, connected) values
  (7, 1, 'phone', 'outbound', '2026-11-28 10:02', true);
insert into crm_v2.lead_history (lead_id, changed_at, from_stage, to_stage, from_status, to_status, changed_by_rep_id) values
  (7, '2026-11-28 10:02', 'new', 'connected', 'open', 'open', 1),
  (7, '2026-11-28 10:05', 'connected', 'setter_booked', 'open', 'open', 1);
insert into crm_v2.appointments (appointment_type, lead_id, host_rep_id, booking_method, booked_by_rep_id, booked_at, scheduled_start, scheduled_end,
                                 status, actual_start, ended_at, outcome) values
  ('setter_call', 7, 1, 'rep_booked', 1, '2026-11-28 10:05', '2026-11-29 10:00', '2026-11-29 10:30', 'showed', '2026-11-29 10:00', '2026-11-29 10:30', 'qualified');
insert into crm_v2.lead_history (lead_id, changed_at, from_stage, to_stage, from_status, to_status, changed_by_rep_id) values
  (7, '2026-11-29 10:30', 'setter_booked', 'setter_held', 'open', 'qualified', 1);
insert into crm_v2.deals (contact_id, lead_id, deal_type, offer_id, created_at)
select 8, 7, 'new_business', offer_id, '2026-11-29 10:35' from crm_v2.offers where offer_code = 'trn_sales_training_5k';                   -- deal 7
insert into crm_v2.owner_assignments (deal_id, rep_id, assigned_at) values (7, 2, '2026-11-29 10:35');
insert into crm_v2.appointments (appointment_type, deal_id, host_rep_id, booking_method, booked_by_rep_id, booked_at, scheduled_start, scheduled_end) values
  ('closer_call', 7, 2, 'rep_booked', 1, '2026-11-29 10:35', '2027-01-05 17:00', '2027-01-05 18:00');

-- Owen: Luis's boss at Bright Sales. Luis (a training student) refers him and his
-- company buys DFY Ops systems. Decision 2026-12-02: that is NEW BUSINESS, with its
-- own lead and a different buyer contact; sourced_from_contract_id keeps the link.
insert into crm_v2.contacts (full_name, email, company_name, is_partner, created_at) values
  ('Owen Owner', 'owen@example.com', 'Bright Sales', false, '2026-11-20 09:00');                       -- contact 9
insert into crm_v2.touchpoints (contact_id, touched_at, touch_type, channel_code, referred_by_contact_id) values
  (9, '2026-11-20 09:00', 'referral', 'referral', 1);                                                        -- touch 10
insert into crm_v2.leads (contact_id, business_line, source_touchpoint_id, created_at, intel_score, intel_scored_at, sourced_from_contract_id) values
  (9, 'operations', 10, '2026-11-20 09:00', 4, '2026-11-20 09:02', 2);                                       -- lead 8
insert into crm_v2.lead_history (lead_id, changed_at, from_stage, to_stage, from_status, to_status) values
  (8, '2026-11-20 09:30', 'new', 'new', 'open', 'qualified');
insert into crm_v2.deals (contact_id, lead_id, deal_type, offer_id, created_at)
select 9, 8, 'new_business', offer_id, '2026-11-20 09:35' from crm_v2.offers where offer_code = 'ops_dfy_systems';                       -- deal 8
insert into crm_v2.owner_assignments (deal_id, rep_id, assigned_at) values (8, 2, '2026-11-20 09:35');
insert into crm_v2.appointments (appointment_type, deal_id, host_rep_id, booking_method, booked_at, scheduled_start, scheduled_end,
                                 status, actual_start, ended_at, outcome) values
  ('closer_call', 8, 2, 'self_scheduled', '2026-11-20 09:35', '2026-11-21 14:00', '2026-11-21 15:00', 'showed', '2026-11-21 14:00', '2026-11-21 14:55', 'won');
insert into crm_v2.contracts (deal_id, offer_id, closer_rep_id, signed_at) select 8, offer_id, 2, '2026-11-21 15:00' from crm_v2.deals where deal_id = 8;   -- contract 6
insert into crm_v2.contract_fees (contract_id, fee_rule_id, incurred_at, billing_month, list_amount)
select 6, fee_rule_id, '2026-11-21 15:00', '2026-11-01', 5000 from crm_v2.offer_fee_rules where fee_code = 'ops_monthly_fee';
insert into crm_v2.payment_plans (contract_id, version, plan_type, frequency, effective_from) values (6, 1, 'paid_in_full', 'one_time', '2026-11-21 15:00');
insert into crm_v2.installments (payment_plan_id, seq, due_date, amount_due)
select payment_plan_id, 1, '2026-11-21', 5000 from crm_v2.payment_plans where contract_id = 6;
insert into crm_v2.payments (contract_id, installment_id, txn_type, status, amount, attempted_at, resolved_at, processor_txn_id)
select 6, i.installment_id, 'charge', 'succeeded', 5000, '2026-11-21 15:02', '2026-11-21 15:05', 'ch_owen'
  from crm_v2.installments i join crm_v2.payment_plans pp using (payment_plan_id) where pp.contract_id = 6;
insert into crm_v2.deal_history (deal_id, changed_at, from_stage, to_stage, from_status, to_status, changed_by_rep_id) values
  (8, '2026-11-21 14:55', 'closer_booked', 'closer_held', 'open', 'open', 2),
  (8, '2026-11-21 15:00', 'closer_held', 'contract_signed', 'open', 'open', 2),
  (8, '2026-11-21 15:10', 'contract_signed', 'contract_signed', 'open', 'won', 2);
update crm_v2.enrollments set systems_live_at = '2026-11-30 12:00' where contract_id = 6;

-- Training term and continuation stories (decision 2026-12-12) --------------
-- Helper for short training wins: organic search booking + intel 3 skips the
-- setter, closer call held and won, paid in full. Returns the contract id.
create function pg_temp.quick_training_win(p_name text, p_offer_code text, p_won_at timestamptz)
returns bigint language plpgsql as $f$
declare
  v_c bigint; v_t bigint; v_l bigint; v_d bigint; v_k bigint; v_pp bigint; v_i bigint; v_amt numeric;
  v_t0 timestamptz := p_won_at - interval '2 days';
begin
  insert into crm_v2.contacts (full_name, email, created_at) values (p_name, lower(p_name) || '@example.com', v_t0) returning contact_id into v_c;
  insert into crm_v2.touchpoints (contact_id, touched_at, touch_type, channel_code, utm_source)
  values (v_c, v_t0, 'calendar_booking', 'organic_search', 'google') returning touchpoint_id into v_t;
  insert into crm_v2.leads (contact_id, business_line, source_touchpoint_id, created_at, intel_score, intel_scored_at)
  values (v_c, 'training', v_t, v_t0, 3, v_t0 + interval '1 minute') returning lead_id into v_l;
  insert into crm_v2.lead_history (lead_id, changed_at, from_stage, to_stage, from_status, to_status)
  values (v_l, v_t0 + interval '5 minutes', 'new', 'new', 'open', 'qualified');
  insert into crm_v2.deals (contact_id, lead_id, deal_type, offer_id, created_at)
  select v_c, v_l, 'new_business', offer_id, v_t0 + interval '5 minutes' from crm_v2.offers where offer_code = p_offer_code
  returning deal_id into v_d;
  insert into crm_v2.owner_assignments (deal_id, rep_id, assigned_at) values (v_d, 2, v_t0 + interval '5 minutes');
  insert into crm_v2.appointments (appointment_type, deal_id, host_rep_id, booking_method, booked_at, scheduled_start, scheduled_end,
                                   status, actual_start, ended_at, outcome)
  values ('closer_call', v_d, 2, 'self_scheduled', v_t0 + interval '5 minutes', p_won_at - interval '1 hour', p_won_at - interval '10 minutes',
          'showed', p_won_at - interval '1 hour', p_won_at - interval '10 minutes', 'won');
  insert into crm_v2.deal_history (deal_id, changed_at, from_stage, to_stage, from_status, to_status, changed_by_rep_id)
  values (v_d, p_won_at - interval '10 minutes', 'closer_booked', 'closer_held', 'open', 'open', 2);
  insert into crm_v2.contracts (deal_id, offer_id, closer_rep_id, signed_at)
  select v_d, offer_id, 2, p_won_at - interval '5 minutes' from crm_v2.deals where deal_id = v_d returning contract_id into v_k;
  insert into crm_v2.contract_fees (contract_id, fee_rule_id, incurred_at, list_amount)
  select v_k, r.fee_rule_id, p_won_at - interval '5 minutes', r.amount
    from crm_v2.offer_fee_rules r join crm_v2.offers o on o.offer_id = r.offer_id
   where o.offer_code = p_offer_code and r.fee_type = 'signing_flat'
  returning list_amount into v_amt;
  insert into crm_v2.payment_plans (contract_id, version, plan_type, frequency, effective_from)
  values (v_k, 1, 'paid_in_full', 'one_time', p_won_at - interval '5 minutes') returning payment_plan_id into v_pp;
  insert into crm_v2.installments (payment_plan_id, seq, due_date, amount_due)
  values (v_pp, 1, (p_won_at at time zone 'America/New_York')::date, v_amt) returning installment_id into v_i;
  insert into crm_v2.payments (contract_id, installment_id, txn_type, status, amount, attempted_at, resolved_at, processor_txn_id)
  values (v_k, v_i, 'charge', 'succeeded', v_amt, p_won_at - interval '4 minutes', p_won_at - interval '3 minutes', 'ch_' || lower(p_name));
  insert into crm_v2.deal_history (deal_id, changed_at, from_stage, to_stage, from_status, to_status, changed_by_rep_id)
  values (v_d, p_won_at - interval '5 minutes', 'closer_held', 'contract_signed', 'open', 'open', 2),
         (v_d, p_won_at, 'contract_signed', 'contract_signed', 'open', 'won', 2);
  update crm_v2.enrollments set community_joined_at = p_won_at + interval '1 hour' where contract_id = v_k;
  return v_k;
end $f$;

-- Bills one $97 continuation month (fee + cleared payment) on a training contract.
create function pg_temp.bill_continuation(p_contract bigint, p_at timestamptz)
returns void language plpgsql as $f$
declare v_f bigint;
begin
  insert into crm_v2.contract_fees (contract_id, fee_rule_id, incurred_at, billing_month, list_amount)
  select p_contract, r.fee_rule_id, p_at, date_trunc('month', p_at at time zone 'America/New_York')::date, 97
    from crm_v2.offer_fee_rules r join crm_v2.contracts k on k.offer_id = r.offer_id
   where k.contract_id = p_contract and r.starts_after_days is not null
  returning contract_fee_id into v_f;
  insert into crm_v2.payments (contract_id, contract_fee_id, txn_type, status, amount, attempted_at, resolved_at, processor_txn_id)
  values (p_contract, v_f, 'charge', 'succeeded', 97, p_at, p_at + interval '1 minute', 'ch_cont_' || v_f);
end $f$;

-- Tia ($497): 90 days from 2026-06-01, continuation starts automatically on day 91
-- (Aug 30, Sep 29, Oct 29), then she cancels in November: continuation churn.
select pg_temp.quick_training_win('Tia', 'trn_training_program_497', '2026-06-01 12:00');
select pg_temp.bill_continuation(k.contract_id, e.program_ends_at + (n || ' days')::interval)
  from crm_v2.contracts k join crm_v2.contacts c on true join crm_v2.deals d on d.deal_id = k.deal_id and d.contact_id = c.contact_id
  join crm_v2.enrollments e on e.contract_id = k.contract_id, unnest(array[0, 30, 60]) n
 where c.full_name = 'Tia' order by n;
update crm_v2.enrollments e set status = 'churned', status_changed_at = '2026-11-20 10:00', status_reason_code = 'ec_canceled_continuation'
  from crm_v2.deals d join crm_v2.contacts c on c.contact_id = d.contact_id join crm_v2.contracts k on k.deal_id = d.deal_id
 where e.contract_id = k.contract_id and c.full_name = 'Tia';
-- Paul ($497): cancels on day 90, before the first $97 month: churn at term end.
select pg_temp.quick_training_win('Paul', 'trn_training_program_497', '2026-07-01 12:00');
update crm_v2.enrollments e set status = 'churned', status_changed_at = e.program_ends_at, status_reason_code = 'ec_canceled_continuation'
  from crm_v2.deals d join crm_v2.contacts c on c.contact_id = d.contact_id join crm_v2.contracts k on k.deal_id = d.deal_id
 where e.contract_id = k.contract_id and c.full_name = 'Paul';
-- Vera ($5k): 1-year program from 2025-11-03, opts in to $97/month (Nov and Dec 2026).
select pg_temp.quick_training_win('Vera', 'trn_sales_training_5k', '2025-11-03 12:00');
select pg_temp.bill_continuation(k.contract_id, e.program_ends_at + (n || ' days')::interval)
  from crm_v2.contracts k join crm_v2.deals d on d.deal_id = k.deal_id join crm_v2.contacts c on c.contact_id = d.contact_id
  join crm_v2.enrollments e on e.contract_id = k.contract_id, unnest(array[0, 30]) n
 where c.full_name = 'Vera' order by n;
-- Walt ($5k): 1-year program from 2025-10-15, does not opt in: completed, NOT churn.
select pg_temp.quick_training_win('Walt', 'trn_sales_training_5k', '2025-10-15 12:00');
update crm_v2.enrollments e set status = 'completed', completed_at = e.program_ends_at
  from crm_v2.deals d join crm_v2.contacts c on c.contact_id = d.contact_id join crm_v2.contracts k on k.deal_id = d.deal_id
 where e.contract_id = k.contract_id and c.full_name = 'Walt';

-- Rep pay -----------------------------------------------------------------
insert into crm_v2.rep_compensation (rep_id, comp_type, amount, period_start, period_end, contract_id, earned_at) values
  (1, 'base_pay',   3000, '2026-10-01', '2026-11-01', null, '2026-10-31'),
  (2, 'base_pay',   4000, '2026-10-01', '2026-11-01', null, '2026-10-31'),
  (3, 'base_pay',   2500, '2026-10-01', '2026-11-01', null, '2026-10-31'),
  (2, 'commission',   50, null, null, 1, '2026-10-09 13:15'),
  (2, 'commission',  100, null, null, 3, '2026-10-11 16:20'),
  (2, 'commission',  500, null, null, 2, '2026-11-02 16:40'),
  (2, 'commission',  250, null, null, 6, '2026-11-21 15:10');

-- Checks ------------------------------------------------------------------
\echo '== lead funnel'
select lead_id, source_channel, is_mql, is_sql, skipped_setter, current_stage, status, stage_at_close, close_reason_code, speed_to_lead_minutes
  from crm_v2.v_lead_funnel order by lead_id;
\echo '== deal funnel'
select deal_id, deal_type, status, is_opportunity, decided_within_24h, entered_awaiting_decision, won_at::date, stage_at_close, close_reason_code
  from crm_v2.v_deal_funnel order by deal_id;
\echo '== contact lifecycle'
select contact_id, lifecycle_stage, is_non_client_evangelist, people_referred,
       mql_at is not null as mql, sql_at is not null as sql, opportunity_at is not null as opp, customer_at is not null as customer, active_at is not null as active
  from crm_v2.v_contact_lifecycle order by contact_id;
\echo '== enrollment health (time to first value)'
select enrollment_id, offer_code, deal_type, has_onboarding, onboarding_within_5d, days_to_onboarding_call, first_value_at, days_to_first_value
  from crm_v2.v_enrollment_health order by enrollment_id;
\echo '== placements (closer cap, accrued fee, guarantee)'
select placement_id, hire_role, candidate_name, closer_plan, earnings_reported, chain_earnings_toward_cap, earnings_left_to_cap, accrued_fee, max_fee, flat_fee,
       completed_at, days_to_complete, ended_at, has_guarantee, guarantee_ends_at, guarantee_active, left_under_guarantee, was_replaced
  from crm_v2.v_placements order by placement_id;
select closer_earning_id, placement_id, earned_at, amount, counted_amount, cumulative_counted, accrued_fee from crm_v2.closer_earnings order by 1;
\echo '== leads sourced from training (new business, not expansion)'
select lead_id, contact_id, business_line, sourced_from_contract_id, sourced_from_training from crm_v2.v_lead_funnel where sourced_from_training;
\echo '== training retention (term end, $97 continuation)'
select enrollment_id, offer_code, continuation_mode, started_at::date, program_ends_at::date, status, active_at_term_end, churned_during_program,
       converted_to_continuation, churned_at_term_end, declined_continuation, continuation_months, continuation_billed, continuation_churned_at::date
  from crm_v2.v_training_retention order by enrollment_id;
select * from crm_v2.v_training_retention_monthly order by offer_code, month;
\echo '== contract financials'
select contract_id, deal_type, signing_value, usage_fees_after_signing, continuation_fees, total_billed, gross_collected, net_cash_collected, due_to_date, collection_rate, outstanding_balance, schedule_gap
  from crm_v2.v_contract_financials order by contract_id;
\echo '== bowtie left'
select * from crm_v2.v_bowtie_left_monthly order by month;
\echo '== bowtie right (CR7 = DFY recruitment only)'
select * from crm_v2.v_bowtie_right_monthly order by cohort_month;
-- Decision 40: Rita's Ops month 2 ($5,000, December) is retained recurring revenue, not expansion.
do $chk$
declare r record;
begin
  select * into r from crm_v2.v_bowtie_right_monthly where cohort_month = '2026-10-01';
  if r.retained_recurring_revenue <> 5000 or r.expansion_revenue <> 27000 or r.retained_base <> 6497 then
    raise exception 'decision 40 check failed: recurring %, expansion %, base %', r.retained_recurring_revenue, r.expansion_revenue, r.retained_base;
  end if;
end $chk$;
\echo '== follow-up effectiveness'
select deal_id, followup_touches, days_to_first_follow_up, first_followup_on_time, is_won from crm_v2.v_followup_deals order by deal_id;
select * from crm_v2.v_followup_effectiveness;
select * from crm_v2.v_followup_by_count order by 1;
\echo '== closed at stage'
select pipeline, record_id, outcome, stage_at_close, close_reason_code, reason_category from crm_v2.v_closed_at_stage order by 1, 2;
\echo '== appointment rates'
select scheduled_month, appointment_type, booked, show_rate, cancellation_rate, canceled_by_us_rate, reschedule_rate, confirmation_rate, show_rate_confirmed
  from crm_v2.v_appointment_rates_monthly order by 1, 2;
\echo '== attribution (Luis, sale scope, position based)'
select lead_id, scope, touchpoint_id, channel_code, weight from crm_v2.v_attribution_credits where lead_id = 1 and model = 'position_based' order by scope, touchpoint_id;
\echo '== sales cost and CAC'
select * from crm_v2.v_sales_cost_monthly order by month;
select month, channel_code, model, media_spend, rep_comp_allocated, leads, customers, cac_media, cac_fully_loaded, roas_cash
  from crm_v2.v_channel_economics_monthly where model = 'last_touch' and (leads > 0 or customers > 0) order by 1, 2;
\echo '== pipeline forecast'
select deal_id, current_stage, expected_signing_value, win_probability, weighted_value from crm_v2.v_pipeline_forecast;
\echo '== data quality issues'
select issue, entity, entity_id, detail from crm_v2.v_dq_issues order by 1, 3;
\echo '== change log rows'
select count(*) as change_log_rows from crm_v2.change_log;

rollback;
