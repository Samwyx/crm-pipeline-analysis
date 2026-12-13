-- Checks after loading data/seed_data.sql. Read-only: safe to run on any copy.
--   psql -f data/validate.sql
\echo '== row counts'
select 'contacts' as table_name, count(*) as row_count from crm_v2.contacts
union all select 'touchpoints', count(*) from crm_v2.touchpoints
union all select 'leads', count(*) from crm_v2.leads
union all select 'lead_history', count(*) from crm_v2.lead_history
union all select 'outreach_attempts', count(*) from crm_v2.outreach_attempts
union all select 'owner_assignments', count(*) from crm_v2.owner_assignments
union all select 'appointments', count(*) from crm_v2.appointments
union all select 'tasks', count(*) from crm_v2.tasks
union all select 'deals', count(*) from crm_v2.deals
union all select 'deal_history', count(*) from crm_v2.deal_history
union all select 'contracts', count(*) from crm_v2.contracts
union all select 'contract_fees', count(*) from crm_v2.contract_fees
union all select 'payment_plans', count(*) from crm_v2.payment_plans
union all select 'installments', count(*) from crm_v2.installments
union all select 'payments', count(*) from crm_v2.payments
union all select 'enrollments', count(*) from crm_v2.enrollments
union all select 'job_posts', count(*) from crm_v2.job_posts
union all select 'placements', count(*) from crm_v2.placements
union all select 'closer_earnings', count(*) from crm_v2.closer_earnings
union all select 'rep_compensation', count(*) from crm_v2.rep_compensation
union all select 'campaigns', count(*) from crm_v2.campaigns
union all select 'ad_spend_daily', count(*) from crm_v2.ad_spend_daily
union all select 'reps', count(*) from crm_v2.reps
union all select 'change_log', count(*) from crm_v2.change_log;

\echo '== data quality issues (expect 0 rows)'
select issue, count(*) from crm_v2.v_dq_issues group by issue order by issue;

\echo '== headline metrics (all history)'
with f as (
  select sum(vm2_leads) as leads, sum(vm3_mqls) as mqls, sum(vm4_sqls) as sqls,
         sum(vm5_opportunities) as opportunities, sum(vm6_wins) as wins, sum(vm7_committed_revenue) as committed
    from crm_v2.v_bowtie_left_monthly
), a as (
  select count(*) filter (where status = 'showed')::numeric
         / nullif(count(*) filter (where status in ('showed', 'no_show')), 0) as show_rate
    from crm_v2.appointments where appointment_type in ('setter_call', 'closer_call') and status <> 'scheduled'
), m as (
  select sum(total_billed) as billed, sum(net_cash_collected) as net_cash from crm_v2.v_contract_financials
), c as (
  select sum(media_spend) as media, sum(fully_loaded_cost) as loaded, sum(customers) as customers
    from crm_v2.v_channel_economics_monthly where model = 'last_touch'
), r as (
  select sum(retained_base) as base, sum(original_contract_losses) as losses, sum(expansion_revenue) as expansion
    from crm_v2.v_bowtie_right_monthly
)
select f.leads, f.mqls, f.sqls, f.opportunities, f.wins,
       round(f.mqls::numeric / f.leads, 3) as lead_to_mql,
       round(f.sqls::numeric / f.mqls, 3) as mql_to_sql,
       round(f.wins::numeric / f.sqls, 3) as sql_to_won,
       round(a.show_rate, 3) as show_rate,
       round(f.wins::numeric / f.opportunities, 3) as win_rate,
       f.committed as committed_revenue, m.billed as billed_to_date, m.net_cash as net_cash_collected,
       c.media as media_spend, round(c.media / c.customers, 2) as cac_media, round(c.loaded / c.customers, 2) as cac_fully_loaded,
       round((r.base - r.losses) / r.base, 3) as grr, round((r.base - r.losses + r.expansion) / r.base, 3) as nrr
  from f, a, m, c, r;
