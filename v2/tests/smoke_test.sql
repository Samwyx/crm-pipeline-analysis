-- Smoke test: walks two leads through the funnel and prints every view.
--   Lead 1: paid social, normal setter -> closer path, confirmations, a
--           canceled_by_us call, a rescheduled call, discount, deposit plan,
--           failed + retried payment, refund, commission and clawback.
--   Lead 2: referral with intel score 4, skips the setter (allowed), wins.
-- Runs inside a transaction and rolls back, so it leaves no data behind.
-- Run after loading schema/crm_v2.sql into an empty database.
\set ON_ERROR_STOP 1
begin;
insert into crm_v2.teams(name) values ('Team A');
insert into crm_v2.reps(full_name,email,hired_at) values ('Sally Setter','s@x.com','2026-01-01'),('Carl Closer','c@x.com','2026-01-01');
insert into crm_v2.rep_role_assignments(rep_id,team_id,role,valid_from) values (1,1,'setter','2026-01-01'),(2,1,'closer','2026-01-01');
insert into crm_v2.offers(offer_code,name,list_price,program_weeks) values ('mentorship','Mentorship',6000,12);
insert into crm_v2.campaigns(channel_code,platform,platform_campaign_id,name,utm_campaign,started_on) values ('paid_social','meta','123','VSL test','vsl_test','2026-09-01');
insert into crm_v2.ad_spend_daily(campaign_id,spend_date,spend_amount) values (1,'2026-10-01',500),(1,'2026-10-02',700);

-- ---------- Lead 1: normal path ----------
insert into crm_v2.contacts(full_name,email,created_at) values ('Lead One','l1@x.com','2026-09-20 10:00-04');
insert into crm_v2.touchpoints(contact_id,touched_at,touch_type,channel_code,campaign_id) values
 (1,'2026-09-20 10:00-04','content_view','organic_video',null),
 (1,'2026-09-25 10:00-04','ad_click','paid_social',1),
 (1,'2026-10-01 09:00-04','email_click','email',null),
 (1,'2026-10-01 10:00-04','form_submit','paid_social',1),   -- lead-creating touch
 (1,'2026-10-04 20:00-04','page_view','direct',null);       -- after lead creation, before sale: only in sale scope
insert into crm_v2.opportunities(contact_id,offer_id,created_at,source_touchpoint_id,intel_score,intel_scored_at)
 values (1,1,'2026-10-01 10:00-04',4,2,'2026-10-01 10:05-04');
insert into crm_v2.opportunity_assignments(opportunity_id,role,rep_id,assigned_at) values (1,'setter',1,'2026-10-01 10:00-04');
insert into crm_v2.outreach_attempts(opportunity_id,rep_id,channel,direction,attempted_at,connected) values (1,1,'phone','outbound','2026-10-01 10:04-04',true);
insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at,changed_by_rep_id) values
 (1,'new_lead','contacted','2026-10-01 10:04-04',1),(1,'contacted','setter_booked','2026-10-01 10:10-04',1);
-- setter call: confirmed, showed
insert into crm_v2.appointments(opportunity_id,appointment_type,host_rep_id,booking_method,booked_by_rep_id,booked_at,scheduled_start,scheduled_end,
   status,actual_start,ended_at,outcome,confirmation_status,confirmation_requested_at,confirmed_at,confirmation_status_at)
 values (1,'setter_call',1,'rep_booked',1,'2026-10-01 10:10-04','2026-10-02 10:00-04','2026-10-02 10:30-04',
   'showed','2026-10-02 10:02-04','2026-10-02 10:25-04','qualified','confirmed','2026-10-01 18:00-04','2026-10-01 18:30-04','2026-10-01 18:30-04');
insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at,change_source) values
 (1,'setter_booked','qualified','2026-10-02 10:25-04','appointment_outcome'),(1,'qualified','closer_booked','2026-10-02 10:30-04','manual');
insert into crm_v2.opportunity_assignments(opportunity_id,role,rep_id,assigned_at) values (1,'closer',2,'2026-10-02 10:30-04');
-- closer call 1: no confirmation, we canceled it
insert into crm_v2.appointments(opportunity_id,appointment_type,host_rep_id,booking_method,booked_by_rep_id,booked_at,scheduled_start,scheduled_end,
   status,canceled_at,canceled_by,status_reason_code,confirmation_status,confirmation_requested_at,confirmation_status_at)
 values (1,'closer_call',2,'rep_booked',1,'2026-10-02 10:30-04','2026-10-03 15:00-04','2026-10-03 16:00-04',
   'canceled_by_us','2026-10-03 12:00-04','system','cbu_not_confirmed','unconfirmed','2026-10-02 18:00-04','2026-10-03 12:00-04');
-- closer call 2: contact rescheduled it
insert into crm_v2.appointments(opportunity_id,appointment_type,host_rep_id,booking_method,booked_by_rep_id,booked_at,scheduled_start,scheduled_end,
   status,canceled_at,canceled_by,status_reason_code,confirmation_status,confirmation_requested_at,confirmed_at,confirmation_status_at)
 values (1,'closer_call',2,'rep_booked',1,'2026-10-03 12:30-04','2026-10-04 15:00-04','2026-10-04 16:00-04',
   'rescheduled','2026-10-04 09:00-04','contact','rs_contact_conflict','confirmed','2026-10-03 18:00-04','2026-10-03 19:00-04','2026-10-03 19:00-04');
-- closer call 3: the rebooked slot, unconfirmed but showed, won on the call
insert into crm_v2.appointments(opportunity_id,appointment_type,host_rep_id,booking_method,booked_at,scheduled_start,scheduled_end,
   status,actual_start,ended_at,outcome,rescheduled_from_appointment_id,confirmation_status,confirmation_requested_at,confirmation_status_at)
 values (1,'closer_call',2,'self_scheduled','2026-10-04 09:00-04','2026-10-05 15:00-04','2026-10-05 16:00-04',
   'showed','2026-10-05 15:07-04','2026-10-05 16:05-04','won',3,'unconfirmed','2026-10-04 18:00-04','2026-10-05 12:00-04');
insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values (1,'closer_booked','closer_held','2026-10-05 16:05-04');
-- contract and first payment BEFORE the won transition (decision 1)
insert into crm_v2.contracts(opportunity_id,offer_id,closer_rep_id,signed_at,list_price_at_sale,discount_amount,discount_reason_code) values (1,1,2,'2026-10-05 16:15-04',6000,500,'disc_pif');
insert into crm_v2.payment_plans(contract_id,version,plan_type,frequency,effective_from) values (1,1,'deposit_plus_installments','monthly','2026-10-05 16:15-04');
insert into crm_v2.installments(payment_plan_id,seq,due_date,amount_due,is_deposit) values (1,1,'2026-10-05',1500,true),(1,2,'2026-11-05',2000,false),(1,3,'2026-12-05',2000,false);
insert into crm_v2.payments(contract_id,installment_id,txn_type,status,amount,attempted_at,resolved_at,processor_txn_id) values (1,1,'charge','succeeded',1500,'2026-10-05 16:18-04','2026-10-05 16:18-04','ch_1');
insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at,change_source) values (1,'closer_held','won','2026-10-05 16:20-04','payment');
insert into crm_v2.payments(contract_id,installment_id,txn_type,status,amount,attempted_at,resolved_at,reason_code,processor_txn_id) values (1,2,'charge','failed',2000,'2026-11-05 09:00-04','2026-11-05 09:00-04','pf_insufficient_funds','ch_2');
insert into crm_v2.payments(contract_id,installment_id,txn_type,status,amount,attempted_at,resolved_at,processor_txn_id) values (1,2,'charge','succeeded',2000,'2026-11-08 09:00-04','2026-11-08 09:00-04','ch_3');
insert into crm_v2.payments(contract_id,parent_payment_id,txn_type,status,amount,attempted_at,resolved_at,reason_code,processor_txn_id) values (1,3,'refund','succeeded',200,'2026-11-10 09:00-04','2026-11-10 09:00-04','rf_goodwill','re_1');

-- ---------- Lead 2: referral, intel 4, skips the setter ----------
insert into crm_v2.contacts(full_name,email,created_at) values ('Lead Two','l2@x.com','2026-10-10 09:00-04');
insert into crm_v2.touchpoints(contact_id,touched_at,touch_type,channel_code) values (2,'2026-10-10 09:00-04','referral','referral');
insert into crm_v2.opportunities(contact_id,offer_id,created_at,source_touchpoint_id,intel_score,intel_scored_at)
 values (2,1,'2026-10-10 09:00-04',6,4,'2026-10-10 09:10-04');
insert into crm_v2.opportunity_assignments(opportunity_id,role,rep_id,assigned_at) values (2,'closer',2,'2026-10-10 09:15-04');
insert into crm_v2.appointments(opportunity_id,appointment_type,host_rep_id,booking_method,booked_at,scheduled_start,scheduled_end,
   status,actual_start,ended_at,outcome,confirmation_status,confirmation_requested_at,confirmed_at,confirmation_status_at)
 values (2,'closer_call',2,'self_scheduled','2026-10-10 09:20-04','2026-10-12 11:00-04','2026-10-12 12:00-04',
   'showed','2026-10-12 11:00-04','2026-10-12 11:50-04','won','confirmed','2026-10-11 09:00-04','2026-10-11 10:00-04','2026-10-11 10:00-04');
insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values
 (2,'new_lead','closer_booked','2026-10-10 09:20-04'),(2,'closer_booked','closer_held','2026-10-12 11:50-04');
insert into crm_v2.contracts(opportunity_id,offer_id,closer_rep_id,signed_at,list_price_at_sale) values (2,1,2,'2026-10-12 12:00-04',6000);
insert into crm_v2.payment_plans(contract_id,version,plan_type,frequency,effective_from) values (2,1,'paid_in_full','one_time','2026-10-12 12:00-04');
insert into crm_v2.installments(payment_plan_id,seq,due_date,amount_due) values (2,1,'2026-10-12',6000);
insert into crm_v2.payments(contract_id,installment_id,txn_type,status,amount,attempted_at,resolved_at,processor_txn_id) values (2,4,'charge','succeeded',6000,'2026-10-12 12:05-04','2026-10-12 12:05-04','ch_4');
insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at,change_source) values (2,'closer_held','won','2026-10-12 12:10-04','payment');

-- ---------- Rep pay ----------
insert into crm_v2.rep_compensation(rep_id,comp_type,amount,period_start,period_end,earned_at) values
 (1,'base_pay',3000,'2026-10-01','2026-11-01','2026-10-31 17:00-04'),
 (2,'base_pay',4000,'2026-10-01','2026-11-01','2026-10-31 17:00-04');
insert into crm_v2.rep_compensation(rep_id,comp_type,amount,contract_id,payment_id,earned_at) values
 (2,'commission',150,1,1,'2026-10-05 16:18-04'),
 (2,'commission',600,2,5,'2026-10-12 12:05-04');
insert into crm_v2.rep_compensation(rep_id,comp_type,amount,contract_id,earned_at,reason_code) values
 (2,'clawback',20,1,'2026-11-10 09:00-04','cl_refund');

\echo == funnel
select opportunity_id,current_stage,source_channel,intel_score,speed_to_lead_minutes,reached_qualified,reached_won,skipped_setter,round(days_lead_to_won,2) days_to_won,contracted_value from crm_v2.v_opportunity_funnel order by 1;
\echo == appointment facts
select appointment_id,status,confirmation_status,root_appointment_id,reschedule_depth,round(booked_in_advance_hours,1) adv_h,round(confirmed_hours_before_start,1) conf_h,start_delay_minutes from crm_v2.v_appointment_facts order by 1;
\echo == appointment rates
select appointment_type,booked,showed,canceled_by_contact,canceled_by_us,rescheduled,show_rate,cancellation_rate,canceled_by_us_rate,reschedule_rate,confirmation_rate,show_rate_confirmed,show_rate_unconfirmed,close_rate_per_held_call from crm_v2.v_appointment_rates_monthly order by 1;
\echo == attribution weights (opportunity 1: lead scope 4 touches, sale scope 5 touches incl. direct)
select opportunity_id,scope,touchpoint_id,channel_code,first_touch_weight ft,last_touch_weight lt,round(linear_weight,3) lin,round(position_based_weight,3) pb from crm_v2.v_attribution_touch_weights order by 1,2,touch_position;
\echo == contract financials
select contract_id,contracted_value,gross_collected,refunded,net_cash_collected,due_to_date,collection_rate,cash_to_contract_ratio,outstanding_balance,schedule_gap,failed_charges from crm_v2.v_contract_financials order by 1;
select installment_id,installment_status,amount_paid,days_overdue from crm_v2.v_installment_status order by 1;
\echo == rep pay by month
select month,rep_id,comp_type,contract_id,amount from crm_v2.v_rep_comp_monthly order by 1,2,3;
\echo == sales cost and blended CAC
select * from crm_v2.v_sales_cost_monthly order by 1;
\echo == channel economics (position based)
select month,channel_code,media_spend,rep_comp_allocated,fully_loaded_cost,leads,customers,cac_media,cac_fully_loaded,roas_cash from crm_v2.v_channel_economics_monthly where model='position_based' order by 1,2;
\echo == check: allocated rep pay per month and model equals total rep pay (expect 7750.00 in Oct, -20.00 in Nov for every model)
select month, model, sum(rep_comp_allocated) from crm_v2.v_channel_economics_monthly group by 1,2 order by 1,2;
\echo == customer value / data quality (expect 0 rows) / stage durations / audit
select * from crm_v2.v_customer_value order by 1;
select * from crm_v2.v_dq_issues;
select opportunity_id,stage_code,round(hours_in_stage,2) hours,is_current from crm_v2.v_stage_durations order by 1,entered_at;
select table_name,operation,count(*) from crm_v2.change_log group by 1,2 order by 1,2;
rollback;
