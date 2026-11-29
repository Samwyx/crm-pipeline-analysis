-- Smoke test: walks one lead through the full funnel and prints every view.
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
insert into crm_v2.contacts(full_name,email,created_at) values ('Lead One','l1@x.com','2026-10-01 10:00-04');
insert into crm_v2.touchpoints(contact_id,touched_at,touch_type,channel_code,campaign_id) values
 (1,'2026-09-20 10:00-04','content_view','organic_video',null),
 (1,'2026-09-25 10:00-04','ad_click','paid_social',1),
 (1,'2026-10-01 09:00-04','email_click','email',null),
 (1,'2026-10-01 10:00-04','form_submit','paid_social',1);
insert into crm_v2.opportunities(contact_id,offer_id,created_at) values (1,1,'2026-10-01 10:00-04');
insert into crm_v2.opportunity_assignments(opportunity_id,role,rep_id,assigned_at) values (1,'setter',1,'2026-10-01 10:00-04');
insert into crm_v2.outreach_attempts(opportunity_id,rep_id,channel,direction,attempted_at,connected) values (1,1,'phone','outbound','2026-10-01 10:04-04',true);
insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at,changed_by_rep_id) values
 (1,'new_lead','contacted','2026-10-01 10:04-04',1),(1,'contacted','setter_booked','2026-10-01 10:10-04',1);
insert into crm_v2.appointments(opportunity_id,appointment_type,host_rep_id,booking_method,booked_by_rep_id,booked_at,scheduled_start,scheduled_end,status,actual_start,ended_at,outcome)
 values (1,'setter_call',1,'rep_booked',1,'2026-10-01 10:10-04','2026-10-02 10:00-04','2026-10-02 10:30-04','showed','2026-10-02 10:02-04','2026-10-02 10:25-04','qualified');
insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at,change_source) values
 (1,'setter_booked','qualified','2026-10-02 10:25-04','appointment_outcome'),(1,'qualified','closer_booked','2026-10-02 10:30-04','manual');
insert into crm_v2.opportunity_assignments(opportunity_id,role,rep_id,assigned_at) values (1,'closer',2,'2026-10-02 10:30-04');
insert into crm_v2.appointments(opportunity_id,appointment_type,host_rep_id,booking_method,booked_by_rep_id,booked_at,scheduled_start,scheduled_end,status,canceled_at,canceled_by,status_reason_code)
 values (1,'closer_call',2,'rep_booked',1,'2026-10-02 10:30-04','2026-10-04 15:00-04','2026-10-04 16:00-04','rescheduled','2026-10-03 12:00-04','lead','rs_lead_conflict');
insert into crm_v2.appointments(opportunity_id,appointment_type,host_rep_id,booking_method,booked_at,scheduled_start,scheduled_end,status,actual_start,ended_at,outcome,rescheduled_from_appointment_id)
 values (1,'closer_call',2,'self_scheduled','2026-10-03 12:00-04','2026-10-05 15:00-04','2026-10-05 16:00-04','showed','2026-10-05 15:07-04','2026-10-05 16:05-04','won',2);
insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values
 (1,'closer_booked','closer_held','2026-10-05 16:05-04'),(1,'closer_held','won','2026-10-05 16:20-04');
insert into crm_v2.contracts(opportunity_id,offer_id,closer_rep_id,signed_at,list_price_at_sale,discount_amount,discount_reason_code) values (1,1,2,'2026-10-05 16:20-04',6000,500,'disc_pif');
insert into crm_v2.payment_plans(contract_id,version,plan_type,frequency,effective_from) values (1,1,'deposit_plus_installments','monthly','2026-10-05 16:20-04');
insert into crm_v2.installments(payment_plan_id,seq,due_date,amount_due,is_deposit) values (1,1,'2026-10-05',1500,true),(1,2,'2026-11-05',2000,false),(1,3,'2026-12-05',2000,false);
insert into crm_v2.payments(contract_id,installment_id,txn_type,status,amount,attempted_at,resolved_at,processor_txn_id) values (1,1,'charge','succeeded',1500,'2026-10-05 16:21-04','2026-10-05 16:21-04','ch_1');
insert into crm_v2.payments(contract_id,installment_id,txn_type,status,amount,attempted_at,resolved_at,reason_code,processor_txn_id) values (1,2,'charge','failed',2000,'2026-11-05 09:00-04','2026-11-05 09:00-04','pf_insufficient_funds','ch_2');
insert into crm_v2.payments(contract_id,installment_id,txn_type,status,amount,attempted_at,resolved_at,processor_txn_id) values (1,2,'charge','succeeded',2000,'2026-11-08 09:00-04','2026-11-08 09:00-04','ch_3');
insert into crm_v2.payments(contract_id,parent_payment_id,txn_type,status,amount,attempted_at,resolved_at,reason_code,processor_txn_id) values (1,3,'refund','succeeded',200,'2026-11-10 09:00-04','2026-11-10 09:00-04','rf_goodwill','re_1');

\echo == funnel
select opportunity_id,current_stage,speed_to_lead_minutes,reached_closer_held,reached_won,days_lead_to_won,contracted_value from crm_v2.v_opportunity_funnel;
\echo == appt facts
select appointment_id,status,root_appointment_id,reschedule_depth,booked_in_advance_hours,start_delay_minutes,started_on_time from crm_v2.v_appointment_facts;
\echo == rates
select scheduled_month,appointment_type,booked,showed,show_rate,reschedule_rate,close_rate_per_held_call from crm_v2.v_appointment_rates_monthly;
\echo == attribution
select touchpoint_id,channel_code,first_touch_weight,last_touch_weight,round(linear_weight,3) lin,round(position_based_weight,3) pb from crm_v2.v_attribution_touch_weights;
\echo == financials
select contracted_value,gross_collected,refunded,net_cash_collected,due_to_date,collection_rate,cash_to_contract_ratio,outstanding_balance,schedule_gap,failed_charges from crm_v2.v_contract_financials;
select installment_id,installment_status,amount_paid,days_overdue from crm_v2.v_installment_status;
\echo == channel econ
select * from crm_v2.v_channel_economics_monthly where model='position_based' order by month,channel_code;
\echo == ltv / dq / durations / audit
select * from crm_v2.v_customer_value;
select * from crm_v2.v_dq_issues;
select stage_code,hours_in_stage,is_current from crm_v2.v_stage_durations;
select table_name,operation,count(*) from crm_v2.change_log group by 1,2 order by 1,2;
select current_stage, stage_changed_at, updated_at from crm_v2.opportunities;
rollback;
