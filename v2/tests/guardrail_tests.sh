#!/usr/bin/env bash
# Guardrail tests for crm_v2: each "must fail" case should print an ERROR, each
# "must pass" case should print OK. Any line containing FAIL means a rule is not working.
# WARNING: drops and recreates the crm_v2 schema for every case. Use a throwaway database only.
# Connection comes from the standard PG* variables, e.g. PGHOST=localhost PGUSER=postgres PGDATABASE=crm_test
SCHEMA_FILE="$(cd "$(dirname "$0")/.." && pwd)/schema/crm_v2.sql"
P="psql -q -X"

# Seeded ids: offers 1 free job post, 2 DIY, 3 DFY, 4 Ops systems, 5 training 5k, 6 training 497.
# Fee rules: 1 free post, 2 DIY post, 3 DFY admin, 4 DFY setter, 5 DFY CSM,
#            6 closer plan A (9% of earnings until $100k earned), 7 closer plan B (3% until $300k earned),
#            8 Ops monthly, 9 training 5k, 10 training 497, 11 DFY sales manager ($5,000),
#            12 $497 continuation ($97/month from day 91, automatic), 13 $5k continuation ($97/month after 365 days, opt-in).
#
# Shared setup:
#   lead 1 (Luis): paid social form, intel 2 (MQL), qualified after a held setter call
#   deal 1: new_business, training 5k, closer call held (outcome follow_up), stage closer_held
#   lead 2 (Rita): referral from Pat (contact 3), intel 4, still new / open
setup="set timezone = 'America/New_York';
begin;
insert into crm_v2.teams(name) values ('T');
insert into crm_v2.reps(full_name,email,hired_at) values ('S','s@example.com','2026-01-01'),('C','c@example.com','2026-01-01'),('A','a@example.com','2026-01-01');
insert into crm_v2.rep_role_assignments(rep_id,team_id,role,valid_from) values (1,1,'setter','2026-01-01'),(2,1,'closer','2026-01-01'),(3,1,'customer_success','2026-01-01');
insert into crm_v2.contacts(full_name,email,created_at) values ('Luis','l@example.com','2026-10-01'),('Rita','r@example.com','2026-10-01'),('Pat','p@example.com','2026-09-01');
insert into crm_v2.touchpoints(contact_id,touched_at,touch_type,channel_code,referred_by_contact_id) values
  (1,'2026-10-01 10:00','form_submit','paid_social',null),(2,'2026-10-01 10:00','referral','referral',3);
insert into crm_v2.leads(contact_id,business_line,source_touchpoint_id,created_at,intel_score,intel_scored_at) values
  (1,'training',1,'2026-10-01 10:00',2,'2026-10-01 10:01'),(2,'recruitment',2,'2026-10-01 10:00',4,'2026-10-01 10:01');
insert into crm_v2.owner_assignments(lead_id,rep_id,assigned_at) values (1,1,'2026-10-01 10:00');
insert into crm_v2.appointments(appointment_type,lead_id,host_rep_id,booking_method,booked_at,scheduled_start,scheduled_end,status,actual_start,ended_at,outcome)
  values ('setter_call',1,1,'self_scheduled','2026-10-01 10:05','2026-10-02 10:00','2026-10-02 10:30','showed','2026-10-02 10:00','2026-10-02 10:30','qualified');
insert into crm_v2.lead_history(lead_id,changed_at,from_stage,to_stage,from_status,to_status) values
  (1,'2026-10-01 10:05','new','setter_booked','open','open'),(1,'2026-10-02 10:30','setter_booked','setter_held','open','qualified');
insert into crm_v2.deals(contact_id,lead_id,offer_id,created_at) values (1,1,5,'2026-10-02 10:35');
insert into crm_v2.appointments(appointment_type,deal_id,host_rep_id,booking_method,booked_at,scheduled_start,scheduled_end,status,actual_start,ended_at,outcome)
  values ('closer_call',1,2,'self_scheduled','2026-10-02 10:35','2026-10-03 17:00','2026-10-03 18:00','showed','2026-10-03 17:00','2026-10-03 18:00','follow_up');
insert into crm_v2.deal_history(deal_id,changed_at,from_stage,to_stage,from_status,to_status) values (1,'2026-10-03 18:00','closer_booked','closer_held','open','open');"
# Contract 1 on deal 1 with its signing fee, a paid-in-full plan and a cleared payment.
contract="insert into crm_v2.contracts(deal_id,offer_id,closer_rep_id,signed_at) values (1,5,2,'2026-10-04 12:00');
insert into crm_v2.contract_fees(contract_id,fee_rule_id,incurred_at,list_amount) values (1,9,'2026-10-04 12:00',5000);
insert into crm_v2.payment_plans(contract_id,version,plan_type,frequency,effective_from) values (1,1,'paid_in_full','one_time','2026-10-04 12:00');
insert into crm_v2.installments(payment_plan_id,seq,due_date,amount_due) values (1,1,'2026-10-04',5000);"
paid="insert into crm_v2.payments(contract_id,installment_id,txn_type,status,amount,attempted_at,resolved_at) values (1,1,'charge','succeeded',5000,'2026-10-04 12:01','2026-10-04 12:02');"
signed="insert into crm_v2.deal_history(deal_id,changed_at,from_stage,to_stage,from_status,to_status) values (1,'2026-10-04 12:00','closer_held','contract_signed','open','open');"
won="insert into crm_v2.deal_history(deal_id,changed_at,from_stage,to_stage,from_status,to_status) values (1,'2026-10-04 12:05','contract_signed','contract_signed','open','won');"
# Rita skips the setter, DFY deal 2 won (contract 2, admin fee paid). Requires won deal 1 first only for ids: contract 1 must exist.
rita_dfy="insert into crm_v2.lead_history(lead_id,changed_at,from_stage,to_stage,from_status,to_status) values (2,'2026-10-01 10:30','new','new','open','qualified');
insert into crm_v2.deals(contact_id,lead_id,offer_id,created_at) values (2,2,3,'2026-10-01 10:35');
insert into crm_v2.appointments(appointment_type,deal_id,host_rep_id,booking_method,booked_at,scheduled_start,scheduled_end,status,actual_start,ended_at,outcome)
  values ('closer_call',2,2,'self_scheduled','2026-10-01 10:35','2026-10-02 15:00','2026-10-02 16:00','showed','2026-10-02 15:00','2026-10-02 16:00','won');
insert into crm_v2.contracts(deal_id,offer_id,closer_rep_id,signed_at) values (2,3,2,'2026-10-02 16:10');
insert into crm_v2.contract_fees(contract_id,fee_rule_id,incurred_at,list_amount) values (2,3,'2026-10-02 16:10',1000);
insert into crm_v2.payments(contract_id,txn_type,status,amount,attempted_at,resolved_at) values (2,'charge','succeeded',1000,'2026-10-02 16:11','2026-10-02 16:12');
insert into crm_v2.deal_history(deal_id,changed_at,from_stage,to_stage,from_status,to_status) values
  (2,'2026-10-02 16:00','closer_booked','closer_held','open','open'),(2,'2026-10-02 16:10','closer_held','contract_signed','open','open'),(2,'2026-10-02 16:15','contract_signed','contract_signed','open','won');"
won1="$contract $paid $signed $won"
# Rita wins a free job post instead (contract 1, $0, no payment needed).
freepost="insert into crm_v2.lead_history(lead_id,changed_at,from_stage,to_stage,from_status,to_status) values (2,'2026-10-01 10:30','new','new','open','qualified'); insert into crm_v2.deals(contact_id,lead_id,offer_id,created_at) values (2,2,1,'2026-10-01 10:35'); insert into crm_v2.contracts(deal_id,offer_id,closer_rep_id,signed_at) values (2,1,2,'2026-10-01 11:00'); insert into crm_v2.job_posts(contract_id,hire_role,title,published_at) values (1,'setter','S','2026-10-01 11:00'); insert into crm_v2.contract_fees(contract_id,fee_rule_id,incurred_at,job_post_id,list_amount) values (1,1,'2026-10-01 11:00',1,0); insert into crm_v2.deal_history(deal_id,changed_at,from_stage,to_stage,from_status,to_status) values (2,'2026-10-01 11:00','closer_booked','contract_signed','open','open'),(2,'2026-10-01 11:05','contract_signed','contract_signed','open','won');"
# Rita's DFY contract 2 signed but not won (for the not-yet-won expansion case).
rita_dfy_signed_only="insert into crm_v2.lead_history(lead_id,changed_at,from_stage,to_stage,from_status,to_status) values (2,'2026-10-01 10:30','new','new','open','qualified');
insert into crm_v2.deals(contact_id,lead_id,offer_id,created_at) values (2,2,3,'2026-10-01 10:35');
insert into crm_v2.contracts(deal_id,offer_id,closer_rep_id,signed_at) values (2,3,2,'2026-10-02 16:10');"
# Owen (contact 4), Luis's boss, referred by Luis: touch 3.
owen_touch="insert into crm_v2.contacts(full_name,email,company_name,created_at) values ('Owen','o@example.com','Bright Sales','2026-11-01'); insert into crm_v2.touchpoints(contact_id,touched_at,touch_type,channel_code,referred_by_contact_id) values (4,'2026-11-01','referral','referral',1);"
# Placements on Rita's DFY contract 2.
closerA="insert into crm_v2.placements(contract_id,hire_role,candidate_name,fee_rule_id,placed_at) values (2,'closer','C',6,'2026-10-20');"
closerB="insert into crm_v2.placements(contract_id,hire_role,candidate_name,fee_rule_id,placed_at) values (2,'closer','C',7,'2026-10-20');"
setterP="insert into crm_v2.placements(contract_id,hire_role,candidate_name,placed_at) values (2,'setter','S','2026-10-20'); insert into crm_v2.contract_fees(contract_id,fee_rule_id,incurred_at,placement_id,list_amount) values (2,4,'2026-10-20',1,3000);"

fresh(){ $P -c "drop schema if exists crm_v2 cascade" >/dev/null 2>&1; $P -f "$SCHEMA_FILE" >/dev/null 2>&1; }
# t497_ok: same as t_ok but deal 1 is the $497 program instead of the $5k training.
setup497="$(printf '%s' "$setup" | sed "s/values (1,1,5,'2026-10-02 10:35')/values (1,1,6,'2026-10-02 10:35')/")"
won497="insert into crm_v2.contracts(deal_id,offer_id,closer_rep_id,signed_at) values (1,6,2,'2026-10-04 12:00');
insert into crm_v2.contract_fees(contract_id,fee_rule_id,incurred_at,list_amount) values (1,10,'2026-10-04 12:00',497);
insert into crm_v2.payments(contract_id,txn_type,status,amount,attempted_at,resolved_at) values (1,'charge','succeeded',497,'2026-10-04 12:01','2026-10-04 12:02');
$signed $won"
t497_ok(){ fresh; out=$($P -c "$setup497 $2; rollback;" 2>&1 | grep -E 'ERROR' | head -1); if [ -z "$out" ]; then echo "[must pass: $1] OK"; else echo "[must pass: $1] FAIL: $out"; fi; }
t497(){ fresh; out=$($P -c "$setup497 $2; rollback;" 2>&1 | grep -E 'ERROR' | head -1); if [ -n "$out" ]; then echo "[must fail: $1] $out"; else echo "[must fail: $1] FAIL: NO ERROR"; fi; }
t(){ fresh; out=$($P -c "$setup $2; rollback;" 2>&1 | grep -E 'ERROR' | head -1); if [ -n "$out" ]; then echo "[must fail: $1] $out"; else echo "[must fail: $1] FAIL: NO ERROR"; fi; }
t_ok(){ fresh; out=$($P -c "$setup $2; rollback;" 2>&1 | grep -E 'ERROR' | head -1); if [ -z "$out" ]; then echo "[must pass: $1] OK"; else echo "[must pass: $1] FAIL: $out"; fi; }
chk(){ echo "do \$\$ begin if not ($1) then raise exception 'check failed: %', \$q\$$1\$q\$; end if; end \$\$;"; }

echo "== Lead layer"
t "lead stage edited directly"           "update crm_v2.leads set current_stage='connected' where lead_id=2"
t "lead history from wrong state"        "insert into crm_v2.lead_history(lead_id,changed_at,from_stage,to_stage,from_status,to_status) values (2,'2026-10-02','attempting','connected','open','open')"
t "lead stage backwards without reason"  "insert into crm_v2.lead_history(lead_id,changed_at,from_stage,to_stage,from_status,to_status) values (2,'2026-10-02','new','connected','open','open'),(2,'2026-10-02 01:00','connected','attempting','open','open')"
t "lead lost without reason"             "insert into crm_v2.lead_history(lead_id,changed_at,from_stage,to_stage,from_status,to_status) values (2,'2026-10-02','new','new','open','lost')"
t "lead lost with a DQ reason"           "insert into crm_v2.lead_history(lead_id,changed_at,from_stage,to_stage,from_status,to_status,reason_code) values (2,'2026-10-02','new','new','open','lost','dq_no_budget')"
t "lead history goes back in time"       "insert into crm_v2.lead_history(lead_id,changed_at,from_stage,to_stage,from_status,to_status) values (2,'2026-09-30','new','attempting','open','open')"
t "setter_held without a held call"      "insert into crm_v2.lead_history(lead_id,changed_at,from_stage,to_stage,from_status,to_status) values (2,'2026-10-02','new','setter_held','open','open')"
t "qualified without setter (paid social)" "insert into crm_v2.contacts(full_name,email) values ('X','x@example.com'); insert into crm_v2.touchpoints(contact_id,touched_at,touch_type,channel_code) values (4,'2026-10-01','form_submit','paid_social'); insert into crm_v2.leads(contact_id,business_line,source_touchpoint_id,created_at,intel_score,intel_scored_at) values (4,'training',3,'2026-10-01',4,'2026-10-01'); insert into crm_v2.lead_history(lead_id,changed_at,from_stage,to_stage,from_status,to_status) values (3,'2026-10-02','new','new','open','qualified')"
t "skip setter with intel 2 (referral)"  "insert into crm_v2.contacts(full_name,email) values ('X','x@example.com'); insert into crm_v2.touchpoints(contact_id,touched_at,touch_type,channel_code,referred_by_contact_id) values (4,'2026-10-01','referral','referral',3); insert into crm_v2.leads(contact_id,business_line,source_touchpoint_id,created_at,intel_score,intel_scored_at) values (4,'training',3,'2026-10-01',2,'2026-10-01'); insert into crm_v2.lead_history(lead_id,changed_at,from_stage,to_stage,from_status,to_status) values (3,'2026-10-02','new','new','open','qualified')"
t "closed lead changes stage"            "insert into crm_v2.lead_history(lead_id,changed_at,from_stage,to_stage,from_status,to_status,reason_code) values (2,'2026-10-02','new','new','open','lost','lost_not_interested'),(2,'2026-10-03','new','connected','lost','lost',null)"
t "lead_history is append-only"          "update crm_v2.lead_history set changed_at=now() where lead_id=1"
t "lead source touch of another contact" "insert into crm_v2.leads(contact_id,business_line,source_touchpoint_id,created_at) values (2,'training',1,'2026-10-02')"
t "referral touch without referrer"      "insert into crm_v2.touchpoints(contact_id,touched_at,touch_type,channel_code) values (1,'2026-10-01','referral','referral')"
t "self referral"                        "insert into crm_v2.touchpoints(contact_id,touched_at,touch_type,channel_code,referred_by_contact_id) values (1,'2026-10-01','referral','referral',1)"
t "owner reassignment without reason"    "update crm_v2.owner_assignments set unassigned_at='2026-10-02' where lead_id=1; insert into crm_v2.owner_assignments(lead_id,rep_id,assigned_at) values (1,2,'2026-10-02')"
t_ok "MQL set automatically (intel 2 hand-raise)" "$(chk "(select mql_at from crm_v2.leads where lead_id=1) = '2026-10-01 10:01'")"
t_ok "MQL cannot be typed by hand"       "insert into crm_v2.contacts(full_name,email) values ('X','x@example.com'); insert into crm_v2.touchpoints(contact_id,touched_at,touch_type,channel_code) values (4,'2026-10-01','page_view','direct'); insert into crm_v2.leads(contact_id,business_line,source_touchpoint_id,created_at,intel_score,intel_scored_at,mql_at) values (4,'training',3,'2026-10-01',4,'2026-10-01','2026-10-01'); $(chk "(select mql_at from crm_v2.leads where lead_id=3) is null")"
t_ok "SAL timestamp from first human outbound" "insert into crm_v2.outreach_attempts(lead_id,rep_id,channel,direction,attempted_at,connected) values (2,null,'email','outbound','2026-10-01 10:01',false),(2,1,'phone','outbound','2026-10-01 10:07',false); $(chk "(select sales_accepted_at from crm_v2.leads where lead_id=2) = '2026-10-01 10:07'")"
t_ok "skip setter: referral + intel 4"   "insert into crm_v2.lead_history(lead_id,changed_at,from_stage,to_stage,from_status,to_status) values (2,'2026-10-01 10:30','new','new','open','qualified')"
t_ok "reopen a lost lead with a reason"  "insert into crm_v2.lead_history(lead_id,changed_at,from_stage,to_stage,from_status,to_status,reason_code) values (2,'2026-10-02','new','new','open','lost','lost_timing'),(2,'2026-11-02','new','connected','lost','open','regr_reengaged')"

echo "== Deal layer"
t "deal from an unqualified lead"        "insert into crm_v2.deals(contact_id,lead_id,offer_id,created_at) values (2,2,3,'2026-10-02')"
t "deal contact differs from lead"       "insert into crm_v2.lead_history(lead_id,changed_at,from_stage,to_stage,from_status,to_status) values (2,'2026-10-01 10:30','new','new','open','qualified'); insert into crm_v2.deals(contact_id,lead_id,offer_id,created_at) values (1,2,3,'2026-10-02')"
t "deal stage edited directly"           "update crm_v2.deals set status='won' where deal_id=1"
t "closer_held without a held call"      "insert into crm_v2.lead_history(lead_id,changed_at,from_stage,to_stage,from_status,to_status) values (2,'2026-10-01 10:30','new','new','open','qualified'); insert into crm_v2.deals(contact_id,lead_id,offer_id,created_at) values (2,2,3,'2026-10-01 10:35'); insert into crm_v2.deal_history(deal_id,changed_at,from_stage,to_stage,from_status,to_status) values (2,'2026-10-02','closer_booked','closer_held','open','open')"
t "contract_signed without a contract"   "$signed"
t "won without a cleared payment"        "$contract $signed $won"
t "won without signing fees"             "insert into crm_v2.contracts(deal_id,offer_id,closer_rep_id,signed_at) values (1,5,2,'2026-10-04 12:00'); $signed $won"
t "won straight from closer_held"        "$contract $paid insert into crm_v2.deal_history(deal_id,changed_at,from_stage,to_stage,from_status,to_status) values (1,'2026-10-04 12:05','closer_held','closer_held','open','won')"
t "deal lost without reason"             "insert into crm_v2.deal_history(deal_id,changed_at,from_stage,to_stage,from_status,to_status) values (1,'2026-10-05','closer_held','closer_held','open','lost')"
t "deal lost with a nurture reason"      "insert into crm_v2.deal_history(deal_id,changed_at,from_stage,to_stage,from_status,to_status,reason_code) values (1,'2026-10-05','closer_held','closer_held','open','lost','nurture_later_date')"
t "upsell not on the offer ladder"       "$won1 $rita_dfy insert into crm_v2.deals(contact_id,deal_type,parent_contract_id,offer_id,created_at) values (2,'upsell',2,1,'2026-11-01')"
t "cross-sell labeled as upsell"         "$won1 $rita_dfy insert into crm_v2.deals(contact_id,deal_type,parent_contract_id,offer_id,created_at) values (2,'upsell',2,4,'2026-11-01')"
t "expansion of a contract not yet won"  "$rita_dfy_signed_only insert into crm_v2.deals(contact_id,deal_type,parent_contract_id,offer_id,created_at) values (2,'cross_sell',1,4,'2026-11-01')"
t "expansion for another contact"        "$won1 $rita_dfy insert into crm_v2.deals(contact_id,deal_type,parent_contract_id,offer_id,created_at) values (1,'cross_sell',2,4,'2026-11-01')"
t "upsell 5k > 497 (not an upsell)"      "$won1 insert into crm_v2.deals(contact_id,deal_type,parent_contract_id,offer_id,created_at) values (1,'upsell',1,6,'2026-11-01')"
t "training customer cross-sold Ops"     "$won1 insert into crm_v2.deals(contact_id,deal_type,parent_contract_id,offer_id,created_at) values (1,'cross_sell',1,4,'2026-11-01')"
t "training customer upsold to DFY recruitment" "$won1 insert into crm_v2.deals(contact_id,deal_type,parent_contract_id,offer_id,created_at) values (1,'upsell',1,3,'2026-11-01')"
t "sourced_from on a training lead"      "$won1 $owen_touch insert into crm_v2.leads(contact_id,business_line,source_touchpoint_id,created_at,intel_score,intel_scored_at,sourced_from_contract_id) values (4,'training',3,'2026-11-01',4,'2026-11-01',1)"
t "sourced_from a non-training contract" "$won1 $rita_dfy $owen_touch insert into crm_v2.leads(contact_id,business_line,source_touchpoint_id,created_at,intel_score,intel_scored_at,sourced_from_contract_id) values (4,'operations',3,'2026-11-01',4,'2026-11-01',2)"
t497_ok "upsell 497 > 5k (the only training upsell)" "$won497 insert into crm_v2.deals(contact_id,deal_type,parent_contract_id,offer_id,created_at) values (1,'upsell',1,5,'2026-11-01')"
t_ok "student's company buys Ops as new business (other buyer)" "$won1 $owen_touch insert into crm_v2.leads(contact_id,business_line,source_touchpoint_id,created_at,intel_score,intel_scored_at,sourced_from_contract_id) values (4,'operations',3,'2026-11-01',4,'2026-11-01',1); insert into crm_v2.lead_history(lead_id,changed_at,from_stage,to_stage,from_status,to_status) values (3,'2026-11-01 00:30','new','new','open','qualified'); insert into crm_v2.deals(contact_id,lead_id,deal_type,offer_id,created_at) values (4,3,'new_business',4,'2026-11-01 00:35'); $(chk "(select sourced_from_training from crm_v2.v_lead_funnel where lead_id=3)")"
t_ok "student's company buys DFY recruitment as new business" "$won1 $owen_touch insert into crm_v2.leads(contact_id,business_line,source_touchpoint_id,created_at,intel_score,intel_scored_at,sourced_from_contract_id) values (4,'recruitment',3,'2026-11-01',4,'2026-11-01',1); insert into crm_v2.lead_history(lead_id,changed_at,from_stage,to_stage,from_status,to_status) values (3,'2026-11-01 00:30','new','new','open','qualified'); insert into crm_v2.deals(contact_id,lead_id,deal_type,offer_id,created_at) values (4,3,'new_business',3,'2026-11-01 00:35')"
t_ok "won creates the enrollment"        "$won1 $(chk "exists (select 1 from crm_v2.enrollments where contract_id=1 and started_at='2026-10-04 12:05')")"

echo "== Offers, fees and delivery"
t "contract offer differs from deal"     "insert into crm_v2.contracts(deal_id,offer_id,closer_rep_id,signed_at) values (1,6,2,'2026-10-04')"
t "fee off the price list"               "insert into crm_v2.contracts(deal_id,offer_id,closer_rep_id,signed_at) values (1,5,2,'2026-10-04'); insert into crm_v2.contract_fees(contract_id,fee_rule_id,incurred_at,list_amount) values (1,9,'2026-10-04',4000)"
t "fee rule of another offer"            "insert into crm_v2.contracts(deal_id,offer_id,closer_rep_id,signed_at) values (1,5,2,'2026-10-04'); insert into crm_v2.contract_fees(contract_id,fee_rule_id,incurred_at,list_amount) values (1,10,'2026-10-04',497)"
t "discount without reason"              "insert into crm_v2.contracts(deal_id,offer_id,closer_rep_id,signed_at) values (1,5,2,'2026-10-04'); insert into crm_v2.contract_fees(contract_id,fee_rule_id,incurred_at,list_amount,discount_amount) values (1,9,'2026-10-04',5000,500)"
t "hire fee without a placement"         "$won1 $rita_dfy insert into crm_v2.contract_fees(contract_id,fee_rule_id,incurred_at,list_amount) values (2,4,'2026-10-20',3000)"
t "placement on a training contract"     "$won1 insert into crm_v2.placements(contract_id,hire_role,candidate_name,placed_at) values (1,'setter','S','2026-10-20')"
t "closer placed without a % plan"       "$won1 $rita_dfy insert into crm_v2.placements(contract_id,hire_role,candidate_name,placed_at) values (2,'closer','C','2026-10-20')"
t "closer plan on a setter"              "$won1 $rita_dfy insert into crm_v2.placements(contract_id,hire_role,candidate_name,fee_rule_id,placed_at) values (2,'setter','S',6,'2026-10-20')"
t "closer fee typed by hand"             "$won1 $rita_dfy $closerA insert into crm_v2.contract_fees(contract_id,fee_rule_id,incurred_at,placement_id,list_amount) values (2,6,'2026-10-20',1,9000)"
t "closer earnings after the cap"        "$won1 $rita_dfy $closerA insert into crm_v2.closer_earnings(placement_id,earned_at,amount) values (1,'2026-11-01',100000); insert into crm_v2.closer_earnings(placement_id,earned_at,amount) values (1,'2026-11-02',10)"
t "closer earnings before placed_at"     "$won1 $rita_dfy $closerA insert into crm_v2.closer_earnings(placement_id,earned_at,amount) values (1,'2026-10-19',1000)"
t "earnings for a setter"                "$won1 $rita_dfy $setterP insert into crm_v2.closer_earnings(placement_id,earned_at,amount) values (1,'2026-11-01',1000)"
t "completed_at typed by hand"           "$won1 $rita_dfy $closerA update crm_v2.placements set completed_at='2026-11-01' where placement_id=1"
t "placement ended without reason"       "$won1 $rita_dfy $setterP update crm_v2.placements set ended_at='2026-10-25' where placement_id=1"
t "closer replaced after reaching the cap" "$won1 $rita_dfy $closerA insert into crm_v2.closer_earnings(placement_id,earned_at,amount) values (1,'2026-11-01',100000); update crm_v2.placements set ended_at='2026-11-05', end_reason_code='pe_quit' where placement_id=1; insert into crm_v2.placements(contract_id,hire_role,candidate_name,placed_at,replaces_placement_id) values (2,'closer','C2','2026-11-10',1)"
t "setter replaced after the 30 days"    "$won1 $rita_dfy $setterP update crm_v2.placements set ended_at='2026-11-25', end_reason_code='pe_quit' where placement_id=1; insert into crm_v2.placements(contract_id,hire_role,candidate_name,placed_at,replaces_placement_id) values (2,'setter','S2','2026-11-30',1)"
t "replacement charged a new hire fee"   "$won1 $rita_dfy $setterP update crm_v2.placements set ended_at='2026-10-30', end_reason_code='pe_let_go' where placement_id=1; insert into crm_v2.placements(contract_id,hire_role,candidate_name,placed_at,replaces_placement_id) values (2,'setter','S2','2026-11-05',1); insert into crm_v2.contract_fees(contract_id,fee_rule_id,incurred_at,placement_id,list_amount) values (2,4,'2026-11-05',2,3000)"
t "replacement before the rep left"      "$won1 $rita_dfy $setterP insert into crm_v2.placements(contract_id,hire_role,candidate_name,placed_at,replaces_placement_id) values (2,'setter','S2','2026-11-05',1)"
t "sales manager fee off the price list" "$won1 $rita_dfy insert into crm_v2.placements(contract_id,hire_role,candidate_name,placed_at) values (2,'sales_manager','M','2026-10-20'); insert into crm_v2.contract_fees(contract_id,fee_rule_id,incurred_at,placement_id,list_amount) values (2,11,'2026-10-20',1,3000)"
t "replacement on a free job post (no guarantee)" "$freepost insert into crm_v2.placements(contract_id,job_post_id,hire_role,candidate_name,placed_at,ended_at,end_reason_code) values (1,1,'setter','S','2026-10-05','2026-10-10','pe_quit'); insert into crm_v2.placements(contract_id,job_post_id,hire_role,candidate_name,placed_at,replaces_placement_id) values (1,1,'setter','S2','2026-10-12',1)"
t "enrollment churn without reason"      "$won1 update crm_v2.enrollments set status='churned', status_changed_at='2026-11-01' where contract_id=1"
t_ok "plan A: 9% accrues, cap in one month" "$won1 $rita_dfy $closerA insert into crm_v2.closer_earnings(placement_id,earned_at,amount) values (1,'2026-10-31',60000); insert into crm_v2.closer_earnings(placement_id,earned_at,amount) values (1,'2026-11-15',55000); $(chk "(select sum(list_amount) from crm_v2.contract_fees where placement_id=1) = 9000 and (select completed_at from crm_v2.placements where placement_id=1) = '2026-11-15'")"
t_ok "plan B: 3% accrues until 300k earned" "$won1 $rita_dfy $closerB insert into crm_v2.closer_earnings(placement_id,earned_at,amount) values (1,'2026-10-31',250000); insert into crm_v2.closer_earnings(placement_id,earned_at,amount) values (1,'2026-11-15',80000); $(chk "(select array_agg(list_amount order by contract_fee_id) from crm_v2.contract_fees where placement_id=1) = '{7500,1500}'::numeric[] and (select completed_at from crm_v2.placements where placement_id=1) is not null")"
t_ok "closer below the cap is not completed" "$won1 $rita_dfy $closerB insert into crm_v2.closer_earnings(placement_id,earned_at,amount) values (1,'2026-10-31',120000); $(chk "(select completed_at is null and guarantee_active and accrued_fee = 3600 from crm_v2.v_placements where placement_id=1)")"
t_ok "closer replaced before the cap, cap shared" "$won1 $rita_dfy $closerA insert into crm_v2.closer_earnings(placement_id,earned_at,amount) values (1,'2026-10-31',40000); update crm_v2.placements set ended_at='2026-11-02', end_reason_code='pe_quit' where placement_id=1; insert into crm_v2.placements(contract_id,hire_role,candidate_name,placed_at,replaces_placement_id) values (2,'closer','C2','2026-11-10',1); insert into crm_v2.closer_earnings(placement_id,earned_at,amount) values (2,'2026-11-30',70000); $(chk "(select fee_rule_id from crm_v2.placements where placement_id=2) = 6 and (select sum(accrued_fee) from crm_v2.closer_earnings) = 9000 and (select completed_at from crm_v2.placements where placement_id=2) = '2026-11-30'")"
t_ok "setter replaced free within 30 days" "$won1 $rita_dfy $setterP update crm_v2.placements set ended_at='2026-11-10', end_reason_code='pe_quit' where placement_id=1; insert into crm_v2.placements(contract_id,hire_role,candidate_name,placed_at,replaces_placement_id) values (2,'setter','S2','2026-11-15',1); $(chk "not exists (select 1 from crm_v2.v_dq_issues where entity='placement')")"
t_ok "sales manager hire = \$5,000 like CSM" "$won1 $rita_dfy insert into crm_v2.placements(contract_id,hire_role,candidate_name,placed_at) values (2,'sales_manager','M','2026-10-20'); insert into crm_v2.contract_fees(contract_id,fee_rule_id,incurred_at,placement_id,list_amount) values (2,11,'2026-10-20',1,5000); $(chk "(select amount = 5000 and not price_pending from crm_v2.offer_fee_rules where fee_rule_id=11) and not exists (select 1 from crm_v2.v_dq_issues where entity='placement')")"
t_ok "free post placement has no guarantee" "$freepost insert into crm_v2.placements(contract_id,job_post_id,hire_role,candidate_name,placed_at) values (1,1,'setter','S','2026-10-05'); $(chk "(select not has_guarantee and guarantee_ends_at is null and not guarantee_active from crm_v2.v_placements where placement_id=1)")"
t_ok "free job post won with no payment" "$freepost"
t_ok "cross-sell Ops after DFY"          "$won1 $rita_dfy insert into crm_v2.deals(contact_id,deal_type,parent_contract_id,offer_id,created_at) values (2,'cross_sell',2,4,'2026-11-01')"

echo "== Training terms and continuation"
t497 "\$497 continuation before day 91"      "$won497 insert into crm_v2.contract_fees(contract_id,fee_rule_id,incurred_at,billing_month,list_amount) values (1,12,'2027-01-01 12:00','2027-01-01',97)"
t497 "continuation after the customer churned" "$won497 update crm_v2.enrollments set status='churned', status_changed_at='2027-01-02 13:00', status_reason_code='ec_canceled_continuation' where enrollment_id=1; insert into crm_v2.contract_fees(contract_id,fee_rule_id,incurred_at,billing_month,list_amount) values (1,12,'2027-01-03 12:00','2027-01-01',97)"
t497 "continuation fee without billing month" "$won497 insert into crm_v2.contract_fees(contract_id,fee_rule_id,incurred_at,list_amount) values (1,12,'2027-01-03 12:00',97)"
t497 "continuation at the wrong price"      "$won497 insert into crm_v2.contract_fees(contract_id,fee_rule_id,incurred_at,billing_month,list_amount) values (1,12,'2027-01-03 12:00','2027-01-01',497)"
t "\$5k continuation before the year ends" "$won1 insert into crm_v2.contract_fees(contract_id,fee_rule_id,incurred_at,billing_month,list_amount) values (1,13,'2027-06-01 12:00','2027-06-01',97)"
t "continuation after the \$5k program completed" "$won1 update crm_v2.enrollments set status='completed', completed_at='2027-10-04 12:05' where enrollment_id=1; insert into crm_v2.contract_fees(contract_id,fee_rule_id,incurred_at,billing_month,list_amount) values (1,13,'2027-10-10 12:00','2027-10-01',97)"
t "program_ends_at typed by hand"        "$won1 update crm_v2.enrollments set program_ends_at='2027-01-01' where enrollment_id=1"
t "continuation start on a non-monthly rule" "insert into crm_v2.offer_fee_rules(offer_id,fee_code,fee_type,amount,starts_after_days,description) values (5,'x','signing_flat',1,30,'x')"
t_ok "\$5k term is 365 days, signing price unchanged" "$won1 $(chk "(select program_ends_at = started_at + interval '365 days' from crm_v2.enrollments where enrollment_id=1) and crm_v2.offer_signing_price(5) = 5000 and crm_v2.offer_signing_price(6) = 497")"
t497_ok "\$497 term is 90 days, \$97 from day 91 is not expansion" "$won497 insert into crm_v2.contract_fees(contract_id,fee_rule_id,incurred_at,billing_month,list_amount) values (1,12,'2027-01-02 12:05','2027-01-01',97); $(chk "(select program_ends_at = started_at + interval '90 days' from crm_v2.enrollments where enrollment_id=1) and (select converted_to_continuation and continuation_months = 1 from crm_v2.v_training_retention where enrollment_id=1) and (select usage_fees_after_signing = 0 from crm_v2.v_contract_financials where contract_id=1)")"
t497_ok "\$497 cancel at day 90 = churn at term end" "$won497 update crm_v2.enrollments set status='churned', status_changed_at='2027-01-02 12:05', status_reason_code='ec_canceled_continuation' where enrollment_id=1; $(chk "(select churned_at_term_end and not churned_during_program from crm_v2.v_training_retention where enrollment_id=1)")"
t_ok "\$5k opt-in continuation after the year" "$won1 insert into crm_v2.contract_fees(contract_id,fee_rule_id,incurred_at,billing_month,list_amount) values (1,13,'2027-10-04 12:05','2027-10-01',97); $(chk "(select converted_to_continuation and not churned_at_term_end from crm_v2.v_training_retention where enrollment_id=1)")"
t_ok "\$5k not opting in = completed, not churn" "$won1 update crm_v2.enrollments set status='completed', completed_at='2027-10-04 12:05' where enrollment_id=1; $(chk "(select declined_continuation and not churned_at_term_end and not churned_during_program from crm_v2.v_training_retention where enrollment_id=1)")"
t_ok "closer plans: 9% to \$100k and 3% to \$300k" "$(chk "(select percent_rate = 0.09 and earnings_cap = 100000 from crm_v2.offer_fee_rules where fee_code='dfy_closer_plan_9pct') and (select percent_rate = 0.03 and earnings_cap = 300000 from crm_v2.offer_fee_rules where fee_code='dfy_closer_plan_3pct') and (select count(*) = 2 from crm_v2.offer_fee_rules where fee_type='per_hire_percent')")"

echo "== Activities"
onb="insert into crm_v2.appointments(appointment_type,enrollment_id,host_rep_id,booking_method,booked_at,scheduled_start,scheduled_end"
t "onboarding call on a training enrollment" "$won1 $onb) values ('onboarding_call',1,3,'self_scheduled','2026-10-04 13:00','2026-10-06 13:00','2026-10-06 14:00')"
t "onboarding call on a free job post"   "$freepost $onb) values ('onboarding_call',1,3,'self_scheduled','2026-10-01 12:00','2026-10-02 13:00','2026-10-02 14:00')"
t "DFY onboarding 6 days after the win"  "$won1 $rita_dfy $onb) values ('onboarding_call',2,3,'self_scheduled','2026-10-02 17:00','2026-10-08 17:00','2026-10-08 18:00')"
t "DFY onboarding booked before the win" "$won1 $rita_dfy $onb) values ('onboarding_call',2,3,'self_scheduled','2026-10-02 16:14','2026-10-04 17:00','2026-10-04 18:00')"
t_ok "DFY onboarding within 5 days of the win" "$won1 $rita_dfy $onb,status,actual_start,ended_at,outcome) values ('onboarding_call',2,3,'self_scheduled','2026-10-02 17:00','2026-10-07 15:00','2026-10-07 16:00','showed','2026-10-07 15:00','2026-10-07 16:00','completed'); $(chk "(select onboarding_within_5d and won_at = '2026-10-02 16:15' from crm_v2.v_enrollment_health where enrollment_id=2) and (select onboarding_within_5d is null from crm_v2.v_enrollment_health where enrollment_id=1)")"
t_ok "CR7 counts DFY recruitment customers only" "$won1 $rita_dfy $onb,status,actual_start,ended_at,outcome) values ('onboarding_call',2,3,'self_scheduled','2026-10-02 17:00','2026-10-05 15:00','2026-10-05 16:00','showed','2026-10-05 15:00','2026-10-05 16:00','completed'); $(chk "(select vm6_customers = 2 and dfy_recruitment_customers = 1 and cr7_onboarding_success = 1 from crm_v2.v_bowtie_right_monthly where cohort_month = '2026-10-01') and not exists (select 1 from crm_v2.v_dq_issues where issue = 'onboarding_call_late')")"
t "second onboarding booking"            "$won1 $rita_dfy $onb) values ('onboarding_call',2,3,'self_scheduled','2026-10-02 17:00','2026-10-04 13:00','2026-10-04 14:00'),('onboarding_call',2,3,'self_scheduled','2026-10-02 17:00','2026-10-05 13:00','2026-10-05 14:00')"
t "closer call attached to a lead"       "insert into crm_v2.appointments(appointment_type,lead_id,host_rep_id,booking_method,booked_at,scheduled_start,scheduled_end) values ('closer_call',2,2,'self_scheduled','2026-10-01','2026-10-02','2026-10-02 01:00')"
t "closer call with a setter outcome"    "update crm_v2.appointments set outcome='qualified' where appointment_id=2"
t "no-show without reason"               "update crm_v2.appointments set status='no_show', actual_start=null, ended_at=null, outcome=null where appointment_id=2"
t "canceled (by contact) marked by rep"  "insert into crm_v2.appointments(appointment_type,lead_id,host_rep_id,booking_method,booked_at,scheduled_start,scheduled_end,status,canceled_at,canceled_by,status_reason_code) values ('setter_call',2,1,'self_scheduled','2026-10-01','2026-10-02','2026-10-02 01:00','canceled','2026-10-01 05:00','rep','cx_no_reason')"
t "not-confirmed cancel on a confirmed call" "insert into crm_v2.appointments(appointment_type,lead_id,host_rep_id,booking_method,booked_at,scheduled_start,scheduled_end,status,canceled_at,canceled_by,status_reason_code,confirmation_status,confirmation_requested_at,confirmed_at,confirmation_status_at) values ('setter_call',2,1,'self_scheduled','2026-10-01','2026-10-02','2026-10-02 01:00','canceled_by_us','2026-10-01 05:00','system','cbu_not_confirmed','confirmed','2026-10-01 01:00','2026-10-01 02:00','2026-10-01 02:00')"
t "task completed without completed_at"  "insert into crm_v2.tasks(task_type,deal_id,owner_rep_id,created_at,due_at,status) values ('follow_up',1,2,'2026-10-03 18:05','2026-10-04 18:00','completed')"
t "task on both a lead and a deal"       "insert into crm_v2.tasks(task_type,lead_id,deal_id,owner_rep_id,created_at,due_at) values ('follow_up',1,1,2,'2026-10-03 18:05','2026-10-04 18:00')"
t "payment on another contract's installment" "$won1 $rita_dfy insert into crm_v2.payments(contract_id,installment_id,txn_type,status,amount,attempted_at,resolved_at) values (2,1,'charge','succeeded',10,'2026-10-05','2026-10-05')"
t_ok "onboarding reschedule may pass day 5" "$won1 $rita_dfy $onb,status,canceled_at,canceled_by,status_reason_code) values ('onboarding_call',2,3,'self_scheduled','2026-10-02 17:00','2026-10-06 13:00','2026-10-06 14:00','rescheduled','2026-10-06 09:00','contact','rs_contact_conflict'); $onb,rescheduled_from_appointment_id) values ('onboarding_call',2,3,'self_scheduled','2026-10-06 09:00','2026-10-09 13:00','2026-10-09 14:00',4)"
