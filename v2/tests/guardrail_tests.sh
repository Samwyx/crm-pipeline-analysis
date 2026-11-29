#!/usr/bin/env bash
# Guardrail tests: each case should print an ERROR. "NO ERROR" means a rule failed.
# WARNING: drops and recreates the crm_v2 schema for every case. Use a throwaway database only.
# Connection comes from the standard PG* variables, e.g. PGHOST=localhost PGUSER=postgres PGDATABASE=crm_test
SCHEMA_FILE="$(cd "$(dirname "$0")/.." && pwd)/schema/crm_v2.sql"
P="psql -q -X"
setup="begin;
insert into crm_v2.teams(name) values ('T');
insert into crm_v2.reps(full_name,email,hired_at) values ('S','s@x','2026-01-01'),('C','c@x','2026-01-01');
insert into crm_v2.rep_role_assignments(rep_id,team_id,role,valid_from) values (1,1,'setter','2026-01-01');
insert into crm_v2.offers(offer_code,name,list_price) values ('o','O',5000);
insert into crm_v2.contacts(full_name,email) values ('L','l@x');
insert into crm_v2.opportunities(contact_id,created_at) values (1,'2026-10-01');
insert into crm_v2.opportunity_assignments(opportunity_id,role,rep_id,assigned_at) values (1,'setter',1,'2026-10-01');
insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values (1,'new_lead','contacted','2026-10-02'),(1,'contacted','setter_booked','2026-10-02 01:00');"
t(){ $P -c "drop schema crm_v2 cascade" >/dev/null 2>&1; $P -f "$SCHEMA_FILE" >/dev/null 2>&1; out=$($P -c "$setup $2; rollback;" 2>&1 | grep -E 'ERROR' | head -1); echo "[$1] ${out:-NO ERROR (unexpected)}"; }
t "lost without reason" "insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values (1,'setter_booked','lost','2026-10-03')"
t "lost with wrong category" "insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at,reason_code) values (1,'setter_booked','lost','2026-10-03','ns_forgot')"
t "regression without reason" "insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values (1,'setter_booked','contacted','2026-10-03')"
t "wrong from_stage" "insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values (1,'contacted','qualified','2026-10-03')"
t "time goes backwards" "insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values (1,'setter_booked','qualified','2026-09-03')"
t "direct stage update" "update crm_v2.opportunities set current_stage='won'"
t "edit history" "update crm_v2.opportunity_stage_history set note='x'"
t "no_show without reason" "insert into crm_v2.appointments(opportunity_id,appointment_type,host_rep_id,booking_method,booked_at,scheduled_start,scheduled_end,status) values (1,'setter_call',1,'self_scheduled','2026-10-02','2026-10-03','2026-10-03 00:30','no_show')"
t "no_show with cancel reason" "insert into crm_v2.appointments(opportunity_id,appointment_type,host_rep_id,booking_method,booked_at,scheduled_start,scheduled_end,status,status_reason_code) values (1,'setter_call',1,'self_scheduled','2026-10-02','2026-10-03','2026-10-03 00:30','no_show','cx_not_interested')"
t "showed without actual_start" "insert into crm_v2.appointments(opportunity_id,appointment_type,host_rep_id,booking_method,booked_at,scheduled_start,scheduled_end,status) values (1,'setter_call',1,'self_scheduled','2026-10-02','2026-10-03','2026-10-03 00:30','showed')"
t "booked after slot" "insert into crm_v2.appointments(opportunity_id,appointment_type,host_rep_id,booking_method,booked_at,scheduled_start,scheduled_end) values (1,'setter_call',1,'self_scheduled','2026-10-04','2026-10-03','2026-10-03 00:30')"
t "reassign without reason" "insert into crm_v2.opportunity_assignments(opportunity_id,role,rep_id,assigned_at) values (1,'setter',2,'2026-10-03')"
t "overlapping role" "insert into crm_v2.rep_role_assignments(rep_id,team_id,role,valid_from) values (1,1,'setter','2026-06-01')"
t "discount without reason" "insert into crm_v2.contracts(opportunity_id,offer_id,closer_rep_id,signed_at,list_price_at_sale,discount_amount) values (1,1,2,'2026-10-05',5000,100)"
t "refund without parent" "insert into crm_v2.contracts(opportunity_id,offer_id,closer_rep_id,signed_at,list_price_at_sale) values (1,1,2,'2026-10-05',5000); insert into crm_v2.payments(contract_id,txn_type,status,amount,attempted_at,resolved_at,reason_code) values (1,'refund','succeeded',10,'2026-10-06','2026-10-06','rf_goodwill')"
t "plan v2 without reason" "insert into crm_v2.contracts(opportunity_id,offer_id,closer_rep_id,signed_at,list_price_at_sale) values (1,1,2,'2026-10-05',5000); insert into crm_v2.payment_plans(contract_id,version,plan_type,frequency,effective_from) values (1,2,'installments','monthly','2026-10-05')"
