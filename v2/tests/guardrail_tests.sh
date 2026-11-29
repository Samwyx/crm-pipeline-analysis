#!/usr/bin/env bash
# Guardrail tests: each "must fail" case should print an ERROR, each "must pass"
# case should print OK. Any line marked FAIL means a rule is not working.
# WARNING: drops and recreates the crm_v2 schema for every case. Use a throwaway database only.
# Connection comes from the standard PG* variables, e.g. PGHOST=localhost PGUSER=postgres PGDATABASE=crm_test
SCHEMA_FILE="$(cd "$(dirname "$0")/.." && pwd)/schema/crm_v2.sql"
P="psql -q -X"

# Shared setup: 2 reps, a paid-social lead (opportunity 1) sitting in setter_booked,
# and a referral lead (contact 2) with no opportunity yet.
setup="begin;
insert into crm_v2.teams(name) values ('T');
insert into crm_v2.reps(full_name,email,hired_at) values ('S','s@x','2026-01-01'),('C','c@x','2026-01-01');
insert into crm_v2.rep_role_assignments(rep_id,team_id,role,valid_from) values (1,1,'setter','2026-01-01');
insert into crm_v2.offers(offer_code,name,list_price) values ('o','O',5000);
insert into crm_v2.contacts(full_name,email) values ('L','l@x'),('R','r@x');
insert into crm_v2.touchpoints(contact_id,touched_at,touch_type,channel_code) values
  (1,'2026-10-01','form_submit','paid_social'),(2,'2026-10-01','referral','referral');
insert into crm_v2.opportunities(contact_id,created_at,source_touchpoint_id,intel_score,intel_scored_at) values (1,'2026-10-01',1,4,'2026-10-01');
insert into crm_v2.opportunity_assignments(opportunity_id,role,rep_id,assigned_at) values (1,'setter',1,'2026-10-01');
insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values (1,'new_lead','contacted','2026-10-02'),(1,'contacted','setter_booked','2026-10-02 01:00');"
to_held="insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values
  (1,'setter_booked','qualified','2026-10-03'),(1,'qualified','closer_booked','2026-10-03 01:00'),(1,'closer_booked','closer_held','2026-10-05');
insert into crm_v2.contracts(opportunity_id,offer_id,closer_rep_id,signed_at,list_price_at_sale) values (1,1,2,'2026-10-05 01:00',5000);"
appt="insert into crm_v2.appointments(opportunity_id,appointment_type,host_rep_id,booking_method,booked_at,scheduled_start,scheduled_end"

fresh(){ $P -c "drop schema if exists crm_v2 cascade" >/dev/null 2>&1; $P -f "$SCHEMA_FILE" >/dev/null 2>&1; }
t(){ fresh; out=$($P -c "$setup $2; rollback;" 2>&1 | grep -E 'ERROR' | head -1); if [ -n "$out" ]; then echo "[must fail: $1] $out"; else echo "[must fail: $1] FAIL: NO ERROR"; fi; }
t_ok(){ fresh; out=$($P -c "$setup $2; rollback;" 2>&1 | grep -E 'ERROR' | head -1); if [ -z "$out" ]; then echo "[must pass: $1] OK"; else echo "[must pass: $1] FAIL: $out"; fi; }

# --- stage rules
t "lost without reason" "insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values (1,'setter_booked','lost','2026-10-03')"
t "lost with wrong category" "insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at,reason_code) values (1,'setter_booked','lost','2026-10-03','ns_forgot')"
t "regression without reason" "insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values (1,'setter_booked','contacted','2026-10-03')"
t "wrong from_stage" "insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values (1,'contacted','qualified','2026-10-03')"
t "time goes backwards" "insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values (1,'setter_booked','qualified','2026-09-03')"
t "direct stage update" "update crm_v2.opportunities set current_stage='won'"
t "edit history" "update crm_v2.opportunity_stage_history set note='x'"
# --- won = contract signed AND first payment cleared
t "won with contract but no payment" "$to_held insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values (1,'closer_held','won','2026-10-05 02:00')"
t "won with only a failed payment" "$to_held insert into crm_v2.payments(contract_id,txn_type,status,amount,attempted_at,resolved_at,reason_code) values (1,'charge','failed',1000,'2026-10-05 01:30','2026-10-05 01:30','pf_card_declined'); insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values (1,'closer_held','won','2026-10-05 02:00')"
t "won before the payment cleared" "$to_held insert into crm_v2.payments(contract_id,txn_type,status,amount,attempted_at,resolved_at) values (1,'charge','succeeded',1000,'2026-10-05 03:00','2026-10-05 03:00'); insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values (1,'closer_held','won','2026-10-05 02:00')"
t_ok "won after contract and cleared payment" "$to_held insert into crm_v2.payments(contract_id,txn_type,status,amount,attempted_at,resolved_at) values (1,'charge','succeeded',1000,'2026-10-05 01:30','2026-10-05 01:30'); insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values (1,'closer_held','won','2026-10-05 02:00')"
# --- skip-setter rule
t "skip setter from a paid source (intel 4)" "insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values (1,'setter_booked','closer_booked','2026-10-03')"
t "skip setter, referral but intel 2" "insert into crm_v2.opportunities(contact_id,created_at,source_touchpoint_id,intel_score,intel_scored_at) values (2,'2026-10-01',2,2,'2026-10-01'); insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values (2,'new_lead','closer_booked','2026-10-02')"
t "skip setter, referral, intel 4 scored after the move" "insert into crm_v2.opportunities(contact_id,created_at,source_touchpoint_id,intel_score,intel_scored_at) values (2,'2026-10-01',2,4,'2026-10-05'); insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values (2,'new_lead','closer_booked','2026-10-02')"
t "skip setter, no intel score" "insert into crm_v2.opportunities(contact_id,created_at,source_touchpoint_id) values (2,'2026-10-01',2); insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values (2,'new_lead','closer_booked','2026-10-02')"
t_ok "skip setter, referral, intel 4" "insert into crm_v2.opportunities(contact_id,created_at,source_touchpoint_id,intel_score,intel_scored_at) values (2,'2026-10-01',2,4,'2026-10-01'); insert into crm_v2.opportunity_stage_history(opportunity_id,from_stage,to_stage,changed_at) values (2,'new_lead','closer_booked','2026-10-02')"
t "intel score 5" "update crm_v2.opportunities set intel_score = 5"
t "intel score without timestamp" "insert into crm_v2.opportunities(contact_id,created_at,intel_score) values (2,'2026-10-01',3)"
t "source touch from another contact" "insert into crm_v2.opportunities(contact_id,created_at,source_touchpoint_id) values (2,'2026-10-01',1)"
# --- appointments, cancellations, confirmation
t "no_show without reason" "$appt,status) values (1,'setter_call',1,'self_scheduled','2026-10-02','2026-10-03','2026-10-03 00:30','no_show')"
t "no_show with cancel reason" "$appt,status,status_reason_code) values (1,'setter_call',1,'self_scheduled','2026-10-02','2026-10-03','2026-10-03 00:30','no_show','cx_not_interested')"
t "showed without actual_start" "$appt,status) values (1,'setter_call',1,'self_scheduled','2026-10-02','2026-10-03','2026-10-03 00:30','showed')"
t "booked after slot" "$appt) values (1,'setter_call',1,'self_scheduled','2026-10-04','2026-10-03','2026-10-03 00:30')"
t "canceled but canceled_by rep" "$appt,status,canceled_at,canceled_by,status_reason_code) values (1,'setter_call',1,'self_scheduled','2026-10-02','2026-10-03','2026-10-03 00:30','canceled','2026-10-02 12:00','rep','cx_not_interested')"
t "canceled_by_us but canceled_by contact" "$appt,status,canceled_at,canceled_by,status_reason_code,confirmation_status,confirmation_requested_at,confirmation_status_at) values (1,'setter_call',1,'self_scheduled','2026-10-02','2026-10-03','2026-10-03 00:30','canceled_by_us','2026-10-02 12:00','contact','cbu_not_confirmed','unconfirmed','2026-10-02 01:00','2026-10-02 12:00')"
t "canceled_by_us with a contact cancel reason" "$appt,status,canceled_at,canceled_by,status_reason_code,confirmation_status,confirmation_requested_at,confirmation_status_at) values (1,'setter_call',1,'self_scheduled','2026-10-02','2026-10-03','2026-10-03 00:30','canceled_by_us','2026-10-02 12:00','system','cx_not_interested','unconfirmed','2026-10-02 01:00','2026-10-02 12:00')"
t "canceled_by_us for no confirmation while confirmed" "$appt,status,canceled_at,canceled_by,status_reason_code,confirmation_status,confirmation_requested_at,confirmed_at,confirmation_status_at) values (1,'setter_call',1,'self_scheduled','2026-10-02','2026-10-03','2026-10-03 00:30','canceled_by_us','2026-10-02 12:00','system','cbu_not_confirmed','confirmed','2026-10-02 01:00','2026-10-02 02:00','2026-10-02 02:00')"
t "confirmed without confirmation date" "$appt,confirmation_status,confirmation_requested_at,confirmation_status_at) values (1,'setter_call',1,'self_scheduled','2026-10-02','2026-10-03','2026-10-03 00:30','confirmed','2026-10-02 01:00','2026-10-02 02:00')"
t "unconfirmed but never asked" "$appt,confirmation_status,confirmation_status_at) values (1,'setter_call',1,'self_scheduled','2026-10-02','2026-10-03','2026-10-03 00:30','unconfirmed','2026-10-02 12:00')"
t "confirmed before booking" "$appt,confirmation_status,confirmed_at,confirmation_status_at) values (1,'setter_call',1,'self_scheduled','2026-10-02','2026-10-03','2026-10-03 00:30','confirmed','2026-10-01','2026-10-01')"
t_ok "canceled_by_us for no confirmation while unconfirmed" "$appt,status,canceled_at,canceled_by,status_reason_code,confirmation_status,confirmation_requested_at,confirmation_status_at) values (1,'setter_call',1,'self_scheduled','2026-10-02','2026-10-03','2026-10-03 00:30','canceled_by_us','2026-10-02 12:00','system','cbu_not_confirmed','unconfirmed','2026-10-02 01:00','2026-10-02 12:00')"
# --- people, money, pay
t "reassign without reason" "insert into crm_v2.opportunity_assignments(opportunity_id,role,rep_id,assigned_at) values (1,'setter',2,'2026-10-03')"
t "overlapping role" "insert into crm_v2.rep_role_assignments(rep_id,team_id,role,valid_from) values (1,1,'setter','2026-06-01')"
t "discount without reason" "insert into crm_v2.contracts(opportunity_id,offer_id,closer_rep_id,signed_at,list_price_at_sale,discount_amount) values (1,1,2,'2026-10-05',5000,100)"
t "refund without parent" "insert into crm_v2.contracts(opportunity_id,offer_id,closer_rep_id,signed_at,list_price_at_sale) values (1,1,2,'2026-10-05',5000); insert into crm_v2.payments(contract_id,txn_type,status,amount,attempted_at,resolved_at,reason_code) values (1,'refund','succeeded',10,'2026-10-06','2026-10-06','rf_goodwill')"
t "plan v2 without reason" "insert into crm_v2.contracts(opportunity_id,offer_id,closer_rep_id,signed_at,list_price_at_sale) values (1,1,2,'2026-10-05',5000); insert into crm_v2.payment_plans(contract_id,version,plan_type,frequency,effective_from) values (1,2,'installments','monthly','2026-10-05')"
t "commission without contract" "insert into crm_v2.rep_compensation(rep_id,comp_type,amount,earned_at) values (2,'commission',100,'2026-10-05')"
t "base pay without period" "insert into crm_v2.rep_compensation(rep_id,comp_type,amount,earned_at) values (1,'base_pay',3000,'2026-10-31')"
t "clawback without reason" "insert into crm_v2.contracts(opportunity_id,offer_id,closer_rep_id,signed_at,list_price_at_sale) values (1,1,2,'2026-10-05',5000); insert into crm_v2.rep_compensation(rep_id,comp_type,amount,contract_id,earned_at) values (2,'clawback',10,1,'2026-10-06')"
t "clawback with wrong reason category" "insert into crm_v2.contracts(opportunity_id,offer_id,closer_rep_id,signed_at,list_price_at_sale) values (1,1,2,'2026-10-05',5000); insert into crm_v2.rep_compensation(rep_id,comp_type,amount,contract_id,earned_at,reason_code) values (2,'clawback',10,1,'2026-10-06','rf_goodwill')"
