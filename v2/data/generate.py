#!/usr/bin/env python3
"""Dummy data generator for crm_v2.

Everything it writes is fake: invented people and companies, example.com emails.
It writes plain SQL that inserts through the schema, so every trigger and
guardrail runs on every row. Same seed = same file, byte for byte.

Usage:
  python3 data/generate.py                      # writes data/seed_data.sql
  python3 data/generate.py --seed 7 --out x.sql
  psql -v ON_ERROR_STOP=1 -f schema/crm_v2.sql -f data/seed_data.sql

The file must be loaded into an empty crm_v2 schema (it checks this first).
All dates are relative to AS_OF; work that would happen after AS_OF is left
open (future calls, open follow-ups, unpaid future installments).
"""
import argparse
import random
from datetime import datetime, date, timedelta
from zoneinfo import ZoneInfo

TZ = ZoneInfo("America/New_York")
AS_OF = datetime(2026, 12, 12, 12, 0, tzinfo=TZ)
START = datetime(2025, 7, 1, tzinfo=TZ)

# ----------------------------------------------------------------------------
# SQL helpers
# ----------------------------------------------------------------------------
class R(str):
    """Raw SQL (a variable or a sub-query), written as is."""


def lit(v):
    if v is None:
        return "null"
    if isinstance(v, R):
        return str(v)
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, int):
        return str(v)
    if isinstance(v, float):
        return f"{v:.2f}"
    if isinstance(v, datetime):
        return "'" + v.isoformat(sep=" ", timespec="minutes") + "'"
    if isinstance(v, date):
        return "'" + v.isoformat() + "'"
    return "'" + str(v).replace("'", "''") + "'"


class Story:
    """One DO block: a contact's whole journey."""

    def __init__(self, start, label):
        self.start, self.label, self.stmts, self.n = start, label, [], 0

    def _var(self):
        self.n += 1
        return R(f"v{self.n}")

    def ins(self, table, ret=None, **cols):
        sql = (f"insert into crm_v2.{table} ({', '.join(cols)}) values "
               f"({', '.join(lit(v) for v in cols.values())})")
        if ret:
            v = self._var()
            self.stmts.append(f"{sql} returning {ret} into {v};")
            return v
        self.stmts.append(sql + ";")

    def sel(self, sql):
        v = self._var()
        self.stmts.append(sql.replace("INTO", f"into {v}", 1) + ";")
        return v

    def upd(self, table, where, **cols):
        sets = ", ".join(f"{k} = {lit(v)}" for k, v in cols.items())
        self.stmts.append(f"update crm_v2.{table} set {sets} where {where};")

    def render(self):
        decl = "".join(f" v{i} bigint;" for i in range(1, self.n + 1))
        body = "\n  ".join(self.stmts)
        return f"-- {self.label}\ndo $s$\ndeclare{decl or ' x int;'}\nbegin\n  {body}\nend $s$;\n"


# ----------------------------------------------------------------------------
# Fake names
# ----------------------------------------------------------------------------
FIRST = ("Aaron Abby Adele Alan Alma Amir Andre Anika Arlo Aubrey Beatriz Blake Bruno Cara Cedric Chloe Cole Dalia Dante Delia "
         "Elias Elsa Emil Esme Ezra Fabio Faye Felix Gemma Gideon Greta Hector Holly Ian Ines Ivo Jade Jasper Joel June Kai "
         "Keira Kian Lara Leon Lina Lucas Mabel Mateo Maya Milo Nadia Nico Nora Oscar Paige Pablo Quinn Rafael Rhea Rocco "
         "Rosa Ruben Sadie Silas Sonia Theo Tessa Uma Valen Vida Wade Willa Xavi Yara Yusuf Zane Zoe").split()
LAST = ("Abbott Acosta Ainsley Barlow Bauer Bianchi Brandt Calder Carvalho Castell Dahl Delgado Dorsey Easton Ellery Falk "
        "Farrow Fenwick Galloway Garrick Hadley Halvorsen Hartwell Ibarra Iverson Jansen Jarvis Keane Kessler Lacroix Lindqvist "
        "Lowell Marlow Mendel Moreau Navarro Nyberg Oakes Ortega Pacheco Pemberton Quade Radcliff Rivas Rook Salcedo Selby "
        "Strand Tamura Thorne Ulloa Vance Varga Wexler Whitlock Yates Zeller Zubiri").split()
CO_A = "Blue North Bright Clear Summit Red Iron Silver Swift True Prime Oak Cedar Harbor Atlas Nova Peak Pine Stone Lumen".split()
CO_B = "Ridge Line Path Bridge Field Point Forge Wave Gate Grove Leaf Rock Arc Spark Trail Crest Mark Loop Shore Beam".split()
CO_C = ["Sales", "Coaching", "Media", "Consulting", "Digital", "Growth", "Agency", "Partners", "Labs", "Group"]


class Names:
    def __init__(self, rng):
        self.rng, self.used, self.companies = rng, set(), set()

    def person(self):
        f, l = self.rng.choice(FIRST), self.rng.choice(LAST)
        base, n = f"{f}.{l}".lower(), 1
        email = f"{base}@example.com"
        while email in self.used:
            n += 1
            email = f"{base}{n}@example.com"
        self.used.add(email)
        return f"{f} {l}", email

    def company(self):
        while True:
            c = f"{self.rng.choice(CO_A)}{self.rng.choice(CO_B).lower()} {self.rng.choice(CO_C)} (example)"
            if c not in self.companies:
                self.companies.add(c)
                return c

    def candidate(self):
        return f"{self.rng.choice(FIRST)} {self.rng.choice(LAST)}"


# ----------------------------------------------------------------------------
# Config: seeded offers and fee rules (ids from schema/crm_v2.sql seeds)
# ----------------------------------------------------------------------------
OFFER = {"free": 1, "diy": 2, "dfy": 3, "ops": 4, "t5k": 5, "t497": 6}
OFFER_LINE = {"free": "recruitment", "diy": "recruitment", "dfy": "recruitment", "ops": "operations",
              "t5k": "training", "t497": "training"}
FEE = {"free_post": 1, "diy_post": 2, "dfy_admin": 3, "hire_setter": 4, "hire_csm": 5, "plan9": 6, "plan3": 7,
       "ops_month": 8, "t5k": 9, "t497": 10, "hire_sm": 11, "cont497": 12, "cont5k": 13}
HIRE_FEE = {"setter": ("hire_setter", 3000), "csm": ("hire_csm", 5000), "sales_manager": ("hire_sm", 5000)}

TEAMS = ["Setter team", "Closer team", "Customer success", "Leadership"]
# (key, name, email, hired, terminated, [(role, team_idx, valid_from, valid_to)])
REPS = [
    ("s1", "Alicia Moreno", "alicia.moreno@example.com", date(2025, 6, 1), None, [("setter", 1, date(2025, 6, 1), None)]),
    ("s2", "Derek Lang", "derek.lang@example.com", date(2025, 6, 1), date(2026, 4, 30), [("setter", 1, date(2025, 6, 1), date(2026, 4, 30))]),
    ("s3", "Priya Nair", "priya.nair@example.com", date(2025, 6, 1), None,
     [("setter", 1, date(2025, 6, 1), date(2026, 3, 1)), ("closer", 2, date(2026, 3, 1), None)]),
    ("s4", "Marcus Reed", "marcus.reed@example.com", date(2025, 9, 1), None, [("setter", 1, date(2025, 9, 1), None)]),
    ("s5", "Lena Fischer", "lena.fischer@example.com", date(2026, 2, 1), None, [("setter", 1, date(2026, 2, 1), None)]),
    ("s6", "Tomas Silva", "tomas.silva@example.com", date(2026, 5, 1), None, [("setter", 1, date(2026, 5, 1), None)]),
    ("c1", "Jordan Blake", "jordan.blake@example.com", date(2025, 6, 1), None, [("closer", 2, date(2025, 6, 1), None)]),
    ("c2", "Nadia Petrova", "nadia.petrova@example.com", date(2025, 6, 1), None, [("closer", 2, date(2025, 6, 1), None)]),
    ("c3", "Victor Hale", "victor.hale@example.com", date(2025, 6, 1), date(2026, 6, 30), [("closer", 2, date(2025, 6, 1), date(2026, 6, 30))]),
    ("c5", "Grace Okafor", "grace.okafor@example.com", date(2026, 7, 1), None, [("closer", 2, date(2026, 7, 1), None)]),
    ("cs1", "Hannah Cole", "hannah.cole@example.com", date(2025, 6, 1), None, [("customer_success", 3, date(2025, 6, 1), None)]),
    ("cs2", "Ben Ortiz", "ben.ortiz@example.com", date(2026, 1, 15), None, [("customer_success", 3, date(2026, 1, 15), None)]),
    ("m1", "Elena Ruiz", "elena.ruiz@example.com", date(2025, 6, 1), None, [("manager", 4, date(2025, 6, 1), None)]),
]
REP_ID = {r[0]: i + 1 for i, r in enumerate(REPS)}
BASE_PAY = {"setter": 2500, "closer": 3000, "customer_success": 3500, "manager": 6000}

# (channel, business line, platform, daily spend range) per half-year
CAMPAIGN_DEFS = [("paid_social", "training", "meta", (95, 180)), ("paid_social", "recruitment", "meta", (40, 85)),
                 ("paid_search", "recruitment", "google", (35, 65)), ("paid_search", "training", "google", (25, 50)),
                 ("paid_video", "training", "youtube", (20, 40))]
HALVES = [("H2 2025", date(2025, 7, 1), date(2025, 12, 31)), ("H1 2026", date(2026, 1, 1), date(2026, 6, 30)),
          ("H2 2026", date(2026, 7, 1), date(2026, 12, 31))]

CHANNEL_MIX = [("paid_social", 30), ("paid_search", 12), ("paid_video", 6), ("organic_social", 14), ("organic_video", 5),
               ("organic_search", 8), ("linkedin_inbound", 8), ("email", 5), ("referral", 8), ("direct", 4)]
LINE_BY_CHANNEL = {"paid_social": [("training", 72), ("recruitment", 28)], "paid_search": [("recruitment", 60), ("training", 40)],
                   "paid_video": [("training", 100)], "organic_social": [("training", 65), ("recruitment", 30), ("operations", 5)],
                   "organic_video": [("training", 80), ("recruitment", 20)],
                   "organic_search": [("recruitment", 55), ("operations", 15), ("training", 30)],
                   "linkedin_inbound": [("recruitment", 70), ("operations", 20), ("training", 10)],
                   "email": [("training", 60), ("recruitment", 30), ("operations", 10)],
                   "referral": [("recruitment", 50), ("training", 35), ("operations", 15)],
                   "direct": [("training", 50), ("recruitment", 40), ("operations", 10)]}


class Gen:
    def __init__(self, seed):
        self.rng = random.Random(seed)
        self.names = Names(self.rng)
        self.txn = 0
        self.stories = []
        self.customers = []          # (won_at, email) of new_business winners, for referrals
        self.partners = []           # emails of referral partners
        self.campaign_ids = {}       # (channel, line, half) -> id

    # random helpers --------------------------------------------------------
    def p(self, x):
        return self.rng.random() < x

    def pick(self, weighted):
        tot = sum(w for _, w in weighted)
        r = self.rng.uniform(0, tot)
        for v, w in weighted:
            r -= w
            if r <= 0:
                return v
        return weighted[-1][0]

    def mins(self, a, b):
        return timedelta(minutes=self.rng.randint(a, b))

    def biz_time(self, day, h0=9, h1=18):
        """A business-hours time on a given day (America/New_York)."""
        d = datetime(day.year, day.month, day.day, tzinfo=TZ)
        return d + timedelta(hours=self.rng.randint(h0, h1 - 1), minutes=self.rng.choice([0, 15, 30, 45]))

    def next_id(self, prefix):
        self.txn += 1
        return f"{prefix}_{self.txn:06d}"

    # reps ------------------------------------------------------------------
    def reps_for(self, role, t, horizon_days):
        """Reps holding a role from t through t + horizon (so ownership never outlives the role)."""
        d0, d1 = t.date(), (t + timedelta(days=horizon_days)).date()
        out = []
        for key, _, _, _, _, roles in REPS:
            for r, _, vf, vt in roles:
                if r == role and vf <= d0 and (vt is None or vt > d1):
                    out.append(REP_ID[key])
        return out

    def rep(self, role, t, horizon_days=60):
        c = self.reps_for(role, t, horizon_days) or self.reps_for(role, t, 0)
        return self.rng.choice(c)

    # ----------------------------------------------------------------------
    # Config block
    # ----------------------------------------------------------------------
    def config_sql(self):
        out = ["-- Config: teams, reps, roles, campaigns, ad spend, rep base pay"]
        out.append("insert into crm_v2.teams (name) values " + ", ".join(f"({lit(t)})" for t in TEAMS) + ";")
        out.append("insert into crm_v2.reps (full_name, email, hired_at, terminated_at) values\n  " + ",\n  ".join(
            f"({lit(n)}, {lit(e)}, {lit(h)}, {lit(tm)})" for _, n, e, h, tm, _ in REPS) + ";")
        rows = []
        for key, *_x, roles in REPS:
            for role, team, vf, vt in roles:
                rows.append(f"({REP_ID[key]}, {team}, {lit(role)}, {lit(vf)}, {lit(vt)})")
        out.append("insert into crm_v2.rep_role_assignments (rep_id, team_id, role, valid_from, valid_to) values\n  " + ",\n  ".join(rows) + ";")
        cid, crow, spend = 0, [], []
        for ch, line, plat, (lo, hi) in CAMPAIGN_DEFS:
            for hname, d0, d1 in HALVES:
                cid += 1
                self.campaign_ids[(ch, line, hname)] = cid
                utm = f"{line[:3]}_{ch}_{hname.replace(' ', '').lower()}"
                crow.append(f"({lit(ch)}, {lit(plat)}, {lit(f'{plat}-{cid:04d}')}, {lit(f'{plat.title()} | {line} | {hname} (example)')}, "
                            f"{lit(utm)}, {lit(line)}, {lit(d0)}, {lit(d1 if d1 < AS_OF.date() else None)})")
                d = d0
                last = min(d1, AS_OF.date() - timedelta(days=1))
                while d <= last:
                    amt = round(self.rng.uniform(lo, hi), 2)
                    imp = int(amt * self.rng.uniform(55, 90))
                    clicks = int(imp * self.rng.uniform(0.008, 0.02))
                    spend.append(f"({cid}, {lit(d)}, {amt:.2f}, {imp}, {clicks})")
                    d += timedelta(days=1)
        out.append("insert into crm_v2.campaigns (channel_code, platform, platform_campaign_id, name, utm_campaign, business_line, started_on, ended_on) values\n  "
                   + ",\n  ".join(crow) + ";")
        for i in range(0, len(spend), 500):
            out.append("insert into crm_v2.ad_spend_daily (campaign_id, spend_date, spend_amount, impressions, clicks) values\n  "
                       + ",\n  ".join(spend[i:i + 500]) + ";")
        # base pay per rep per full month in role, through the last closed month
        pay = []
        for key, _, _, _, _, roles in REPS:
            for role, _, vf, vt in roles:
                m = date(max(vf, START.date()).year, max(vf, START.date()).month, 1)
                while True:
                    nm = date(m.year + (m.month == 12), m.month % 12 + 1, 1)
                    if nm > date(AS_OF.year, AS_OF.month, 1) or (vt and m >= vt):
                        break
                    earned = datetime(nm.year, nm.month, nm.day, 9, tzinfo=TZ)
                    pay.append(f"({REP_ID[key]}, 'base_pay', {BASE_PAY[role]}, {lit(m)}, {lit(nm)}, {lit(earned)}, "
                               f"{lit(earned + timedelta(days=4) if earned + timedelta(days=4) <= AS_OF else None)}, {lit(role + ' base pay')})")
                    m = nm
        out.append("insert into crm_v2.rep_compensation (rep_id, comp_type, amount, period_start, period_end, earned_at, paid_at, note) values\n  "
                   + ",\n  ".join(pay) + ";")
        return "\n".join(out) + "\n"

    def campaign_for(self, ch, line, t):
        for hname, d0, d1 in HALVES:
            if d0 <= t.date() <= d1:
                return self.campaign_ids.get((ch, line, hname)), f"{line[:3]}_{ch}_{hname.replace(' ', '').lower()}"
        return None, None

    # ----------------------------------------------------------------------
    # Money helpers
    # ----------------------------------------------------------------------
    def charge(self, s, k, amount, t, installment=None, fee=None, fail_first=0.0):
        """Charge, optionally after a failed try. Returns (payment var, cleared time) or (None, None) after AS_OF."""
        if fail_first and self.p(fail_first):
            if t > AS_OF:
                return None, None
            s.ins("payments", contract_id=k, installment_id=installment, contract_fee_id=fee, txn_type="charge", status="failed",
                  amount=amount, attempted_at=t, resolved_at=t, processor_txn_id=self.next_id("ch"),
                  reason_code=self.rng.choice(["pf_card_declined", "pf_card_expired", "pf_insufficient_funds"]))
            t = t + timedelta(days=self.rng.randint(1, 4))
        if t > AS_OF:
            return None, None
        done = t + self.mins(1, 5)
        v = s.ins("payments", ret="payment_id", contract_id=k, installment_id=installment, contract_fee_id=fee, txn_type="charge",
                  status="succeeded", amount=amount, attempted_at=t, resolved_at=done, processor_txn_id=self.next_id("ch"))
        return v, done

    def fee(self, s, k, fee_key, t, amount, **links):
        return s.ins("contract_fees", ret="contract_fee_id", contract_id=k, fee_rule_id=FEE[fee_key], incurred_at=t,
                     list_amount=amount, **links)

    def bill_fee(self, s, k, fee_key, t, amount, fail=0.03, **links):
        f = self.fee(s, k, fee_key, t, amount, **links)
        self.charge(s, k, amount, t + self.mins(5, 60 * 24), fee=f, fail_first=fail)
        return f

    # ----------------------------------------------------------------------
    # Lead and deal state machines
    # ----------------------------------------------------------------------
    def lead_move(self, s, L, t, stage=None, status=None, rep=None, reason=None):
        stage, status = stage or L["stage"], status or L["status"]
        t = max(t, L["t"])
        s.ins("lead_history", lead_id=L["id"], changed_at=t, from_stage=L["stage"], to_stage=stage, from_status=L["status"],
              to_status=status, changed_by_rep_id=rep, reason_code=reason)
        L.update(stage=stage, status=status, t=t)
        return t

    def deal_move(self, s, D, t, stage=None, status=None, rep=None, reason=None):
        stage, status = stage or D["stage"], status or D["status"]
        t = max(t, D["t"])
        s.ins("deal_history", deal_id=D["id"], changed_at=t, from_stage=D["stage"], to_stage=stage, from_status=D["status"],
              to_status=status, changed_by_rep_id=rep, reason_code=reason)
        D.update(stage=stage, status=status, t=t)
        return t

    def appointment(self, s, kind, parent, host, booked_at, start, booking_rep, outcome_weights, reason_sets,
                    duration=45, rescheduled_from=None):
        """Book one call and resolve it as of AS_OF. Returns (status, appointment var, end time, outcome)."""
        end = start + timedelta(minutes=duration)
        cols = dict(appointment_type=kind, host_rep_id=host,
                    booking_method="rep_booked" if booking_rep else "self_scheduled", booked_by_rep_id=booking_rep,
                    booked_at=booked_at, scheduled_start=start, scheduled_end=end, rescheduled_from_appointment_id=rescheduled_from)
        cols.update(parent)
        req = max(booked_at + timedelta(minutes=5), start - timedelta(hours=20))
        if req >= start:
            req = None
        status = self.pick(outcome_weights)
        if end > AS_OF:                                   # not happened yet (or not yet resolved): stays scheduled
            if req and req <= AS_OF:
                cols.update(confirmation_requested_at=req)
                ct = req + self.mins(10, 300)
                if self.p(0.7) and ct <= AS_OF and ct <= end:
                    cols.update(confirmation_status="confirmed", confirmed_at=ct, confirmation_status_at=ct)
            v = s.ins("appointments", ret="appointment_id", **cols)
            return "scheduled", v, end, None
        outcome = None
        if status in ("showed", "no_show"):
            if req:
                cols.update(confirmation_requested_at=req)
                if self.p(0.85 if status == "showed" else 0.45):
                    ct = min(req + self.mins(10, 300), start)
                    cols.update(confirmation_status="confirmed", confirmed_at=ct, confirmation_status_at=ct)
                else:
                    cols.update(confirmation_status="unconfirmed", confirmation_status_at=max(req, start - timedelta(hours=1)))
            if status == "showed":
                a = start + self.mins(0, 6)
                cols.update(status="showed", actual_start=a, ended_at=end - self.mins(0, 10))
                end = cols["ended_at"]
            else:
                cols.update(status="no_show", status_reason_code=self.rng.choice(reason_sets["no_show"]))
        elif status == "canceled_by_us":
            if req:
                ct = max(req, start - timedelta(hours=2))
                cols.update(confirmation_requested_at=req, confirmation_status="unconfirmed", confirmation_status_at=ct,
                            status="canceled_by_us", canceled_at=ct, canceled_by="system", status_reason_code="cbu_not_confirmed")
            else:
                ct = booked_at + (start - booked_at) / 2
                cols.update(status="canceled_by_us", canceled_at=ct, canceled_by="rep", status_reason_code="cbu_duplicate_booking")
            end = cols["canceled_at"]
        else:                                             # canceled or rescheduled by the contact
            ct = booked_at + (start - booked_at) * self.rng.uniform(0.2, 0.9)
            if req and req <= ct:
                cols.update(confirmation_requested_at=req, confirmation_status="declined", confirmation_status_at=ct)
            cols.update(status=status, canceled_at=ct, canceled_by="contact",
                        status_reason_code=self.rng.choice(reason_sets[status]))
            end = ct
        v = s.ins("appointments", ret="appointment_id", **cols)
        return status, v, end, outcome

    REASONS = {"no_show": ["ns_conflict", "ns_forgot", "ns_tech_issue", "ns_unknown"],
               "canceled": ["cx_conflict_no_rebook", "cx_not_interested", "cx_no_reason", "cx_bought_elsewhere"],
               "rescheduled": ["rs_contact_conflict"]}

    def run_calls(self, s, kind, parent, host_fn, t, booking_rep, weights, max_calls=3):
        """Book calls until one is held, the contact drops, or AS_OF. Returns (result, time, appointment var)."""
        prev = None
        for i in range(max_calls):
            start = self.biz_time((t + timedelta(days=self.rng.randint(1, 3))).date())
            if start <= t:
                start = t + timedelta(hours=2)
            host = host_fn(start)
            status, v, end, _ = self.appointment(s, kind, parent, host, t, start, booking_rep, weights, self.REASONS,
                                                 rescheduled_from=prev)
            prev = None
            if status in ("scheduled", "showed"):
                return status, end, v
            # missed: maybe book again
            again = {"no_show": 0.55, "canceled": 0.35, "canceled_by_us": 0.6, "rescheduled": 1.0}[status]
            if i == max_calls - 1 or not self.p(again):
                return "dropped", end, v
            t = end + self.mins(10, 60 * 20)
            if t > AS_OF:
                return "pending", end, v
            if status == "rescheduled":
                prev = v
                booking_rep = None
            if status == "no_show" and "lead_id" in parent:
                s.ins("tasks", task_type="rebook", lead_id=parent["lead_id"], owner_rep_id=host, created_at=end,
                      due_at=end + timedelta(hours=24), status="completed", completed_at=t, channel="phone", result="booked_call")
        return "dropped", t, None

    # ----------------------------------------------------------------------
    # Contracts and delivery
    # ----------------------------------------------------------------------
    def close_won(self, s, D, contact_email, offer, closer, signed, deal_type, setter=None):
        """Contract, signing fees, plan, first payment, won. Returns contract info dict or None if not won by AS_OF."""
        if signed + timedelta(minutes=20) > AS_OF:
            return None
        k = s.ins("contracts", ret="contract_id", deal_id=D["id"], offer_id=OFFER[offer], closer_rep_id=closer, signed_at=signed)
        info = {"k": k, "offer": offer, "signed": signed, "email": contact_email, "installments": []}
        if offer == "free":
            jp = s.ins("job_posts", ret="job_post_id", contract_id=k, hire_role="setter", title="Appointment setter (free post)", published_at=signed)
            self.fee(s, k, "free_post", signed, 0, job_post_id=jp)
            info["posts"] = [("setter", jp, signed)]
            value = 0
        elif offer == "diy":
            role = self.pick([("setter", 60), ("closer", 30), ("csm", 10)])
            jp = s.ins("job_posts", ret="job_post_id", contract_id=k, hire_role=role, title=f"{role.replace('_', ' ').title()} (DIY post)", published_at=signed)
            self.fee(s, k, "diy_post", signed, 497, job_post_id=jp)
            info["posts"] = [(role, jp, signed)]
            value = 497
        elif offer == "dfy":
            self.fee(s, k, "dfy_admin", signed, 1000)
            value = 1000
        elif offer == "ops":
            self.fee(s, k, "ops_month", signed, 5000, billing_month=date(signed.year, signed.month, 1))
            value = 5000
        elif offer == "t497":
            self.fee(s, k, "t497", signed, 497)
            value = 497
        else:
            if self.p(0.35):
                s.ins("contract_fees", contract_id=k, fee_rule_id=FEE["t5k"], incurred_at=signed, list_amount=5000,
                      discount_amount=500, discount_reason_code="disc_pif")
                value = 4500
            else:
                self.fee(s, k, "t5k", signed, 5000)
                value = 5000
        info["value"] = value
        first_pay, paid_at = None, signed
        D_t = self.deal_move(s, D, signed, stage="contract_signed", rep=closer)
        if value > 0:
            if offer == "t5k" and value == 5000:
                plan = s.ins("payment_plans", ret="payment_plan_id", contract_id=k, version=1, plan_type="deposit_plus_installments",
                             frequency="monthly", effective_from=signed)
                for seq, (amt, months) in enumerate([(1000, 0), (2000, 1), (2000, 2)], start=1):
                    due = (signed + timedelta(days=30 * months)).date()
                    inst = s.ins("installments", ret="installment_id", payment_plan_id=plan, seq=seq, due_date=due, amount_due=amt,
                                 is_deposit=(seq == 1))
                    info["installments"].append((inst, due, amt))
            else:
                plan = s.ins("payment_plans", ret="payment_plan_id", contract_id=k, version=1, plan_type="paid_in_full",
                             frequency="one_time", effective_from=signed)
                inst = s.ins("installments", ret="installment_id", payment_plan_id=plan, seq=1, due_date=signed.date(), amount_due=value)
                info["installments"].append((inst, signed.date(), value))
            inst, _, amt = info["installments"][0]
            first_pay, paid_at = self.charge(s, k, amt, signed + self.mins(1, 8), installment=inst, fail_first=0.04)
            if first_pay is None:
                # signed, first charge not cleared yet: deal stays at contract_signed with a follow-up to collect
                s.ins("tasks", task_type="follow_up", deal_id=D["id"], owner_rep_id=closer, created_at=signed + timedelta(minutes=15),
                      due_at=max(AS_OF + timedelta(days=1), signed + timedelta(days=1)), channel="phone", note="collect the first payment")
                return {"pending": True}
        won = max(paid_at, D_t) + self.mins(1, 5)
        if won > AS_OF:
            return {"pending": True}
        self.deal_move(s, D, won, status="won", rep=closer)
        info["won"] = won
        info["en"] = s.sel(f"select enrollment_id INTO from crm_v2.enrollments where contract_id = {k}")
        info["first_pay"] = first_pay
        # commissions
        comms = []
        if value > 0:
            amt = round(value * 0.10, 2)
            comms.append((closer, amt))
            s.ins("rep_compensation", rep_id=closer, comp_type="commission", amount=amt, contract_id=k, payment_id=first_pay,
                  earned_at=won, paid_at=self.payday(won), note="closer 10% of signing value")
            if setter:
                comms.append((setter, 100))
                s.ins("rep_compensation", rep_id=setter, comp_type="commission", amount=100, contract_id=k, payment_id=first_pay,
                      earned_at=won, paid_at=self.payday(won), note="setter flat per sale")
        info["comms"] = comms
        return info

    def payday(self, t):
        d = date(t.year + (t.month == 12), t.month % 12 + 1, 5)
        pd = datetime(d.year, d.month, d.day, 10, tzinfo=TZ)
        return pd if pd <= AS_OF else None

    def clawback(self, s, info, t, reason):
        for rep, amt in info["comms"]:
            s.ins("rep_compensation", rep_id=rep, comp_type="clawback", amount=amt, contract_id=info["k"], earned_at=t,
                  paid_at=self.payday(t), reason_code=reason, note="commission clawback")

    @staticmethod
    def add_months(t, n):
        if n == 0:
            return t
        y, m = t.year + (t.month - 1 + n) // 12, (t.month - 1 + n) % 12 + 1
        return t.replace(year=y, month=m, day=min(t.day, 28))

    def deliver(self, s, info):
        """Everything after the win, up to AS_OF. Returns the time the customer left (or None)."""
        o, k, en, won = info["offer"], info["k"], info["en"], info["won"]
        if o in ("t497", "t5k"):
            j = won + self.mins(10, 60 * 60)
            if j <= AS_OF:
                s.upd("enrollments", f"enrollment_id = {en}", community_joined_at=j)
            return self.deliver_training(s, info)
        if o == "ops":
            return self.deliver_ops(s, info)
        return self.deliver_recruitment(s, info)

    def deliver_training(self, s, info):
        o, k, en, won = info["offer"], info["k"], info["en"], info["won"]
        # remaining installments ($5k plan)
        for inst, due, amt in info["installments"][1:]:
            t = self.biz_time(due)
            if t > AS_OF:
                break
            if self.p(0.05):          # default: two failed tries, then written off
                for d in (0, 3):
                    if t + timedelta(days=d) <= AS_OF:
                        s.ins("payments", contract_id=k, installment_id=inst, txn_type="charge", status="failed", amount=amt,
                              attempted_at=t + timedelta(days=d), resolved_at=t + timedelta(days=d), processor_txn_id=self.next_id("ch"),
                              reason_code="pf_insufficient_funds")
                dt = t + timedelta(days=15)
                if dt <= AS_OF:
                    s.upd("contracts", f"contract_id = {k}", status="defaulted", status_changed_at=dt, status_reason_code="cc_payment_default")
                    s.upd("enrollments", f"enrollment_id = {en}", status="churned", status_changed_at=dt, status_reason_code="ec_payment_default")
                    self.clawback(s, info, dt, "cl_default")
                    return dt
                return None
            self.charge(s, k, amt, t, installment=inst, fail_first=0.07)
        # refund or chargeback early on
        if info["value"] > 0 and self.p(0.07):
            t = won + timedelta(days=self.rng.randint(2, 13), hours=self.rng.randint(0, 6))
            if t <= AS_OF:
                cb = self.p(0.3)
                paid = info["installments"][0][2]
                s.ins("payments", contract_id=k, parent_payment_id=info["first_pay"], txn_type="chargeback" if cb else "refund",
                      status="succeeded", amount=paid, attempted_at=t, resolved_at=t + timedelta(hours=1),
                      processor_txn_id=self.next_id("rf"), reason_code="cb_fraud_claim" if cb else self.rng.choice(["rf_buyers_remorse", "rf_not_as_expected"]))
                end = t + timedelta(hours=2)
                s.upd("contracts", f"contract_id = {k}", status="canceled", status_changed_at=end,
                      status_reason_code="cc_chargeback" if cb else "cc_refunded")
                s.upd("enrollments", f"enrollment_id = {en}", status="churned", status_changed_at=end, status_reason_code="ec_refunded")
                self.clawback(s, info, end, "cl_chargeback" if cb else "cl_refund")
                return end
        days = 90 if o == "t497" else 365
        term_end = won + timedelta(days=days)
        # churn during the program
        if self.p(0.04 if o == "t497" else 0.03):
            t = won + timedelta(days=self.rng.randint(20, days - 5))
            if t <= AS_OF:
                s.upd("enrollments", f"enrollment_id = {en}", status="churned", status_changed_at=t,
                      status_reason_code=self.rng.choice(["ec_no_results", "ec_no_longer_needed"]))
                return t
            return None
        if info.get("upsold_at"):
            return None
        if term_end > AS_OF:
            return None
        if o == "t497":
            if self.p(0.27):          # cancels at day 90: churn at term end
                t = term_end + timedelta(days=1, hours=2)
                if t <= AS_OF:
                    s.upd("enrollments", f"enrollment_id = {en}", status="churned", status_changed_at=t, status_reason_code="ec_canceled_continuation")
                    return t
                return None
            churn = 0.09
        else:
            if not self.p(0.35):      # does not opt in: completed, not churn
                s.upd("enrollments", f"enrollment_id = {en}", status="completed", completed_at=term_end + timedelta(days=1), status_changed_at=term_end + timedelta(days=1))
                return term_end
            churn = 0.06
        first = term_end + timedelta(days=1)
        n = 0
        while True:
            t = self.add_months(first, n)
            if t > AS_OF:
                return None
            if n > 0 and self.p(churn):
                c = t - timedelta(days=2)
                s.upd("enrollments", f"enrollment_id = {en}", status="churned", status_changed_at=c, status_reason_code="ec_canceled_continuation")
                return c
            self.bill_fee(s, k, "cont497" if o == "t497" else "cont5k", t, 97, fail=0.04, billing_month=date(t.year, t.month, 1))
            n += 1

    def deliver_ops(self, s, info):
        k, en, won = info["k"], info["en"], info["won"]
        live = won + timedelta(days=self.rng.randint(6, 21))
        if live <= AS_OF:
            s.upd("enrollments", f"enrollment_id = {en}", systems_live_at=live)
        n = 1
        while True:
            t = self.add_months(won, n)
            if t > AS_OF:
                return None
            if self.p(0.07):
                c = t - timedelta(days=3)
                s.upd("enrollments", f"enrollment_id = {en}", status="churned", status_changed_at=c,
                      status_reason_code=self.rng.choice(["ec_no_longer_needed", "ec_no_results"]))
                s.upd("contracts", f"contract_id = {k}", status="canceled", status_changed_at=c, status_reason_code="cc_service_canceled")
                return c
            self.bill_fee(s, k, "ops_month", t, 5000, fail=0.05, billing_month=date(t.year, t.month, 1))
            n += 1

    def deliver_recruitment(self, s, info):
        o, k, en, won = info["offer"], info["k"], info["en"], info["won"]
        if o == "dfy":
            cs = self.rep("customer_success", won, 10)
            start = self.biz_time((won + timedelta(days=self.rng.randint(1, 3))).date())
            booked = won + self.mins(10, 120)
            if start <= booked:
                start = booked + timedelta(hours=20)
            par = {"enrollment_id": en}
            if self.p(0.12) and start + timedelta(days=1) <= won + timedelta(days=4):
                st, v, end, _ = self.appointment(s, "onboarding_call", par, cs, booked, start, cs, [("rescheduled", 1)], self.REASONS)
                if st == "rescheduled":
                    booked, start = end, start + timedelta(days=1)
                    st, v2, end, _ = self.appointment(s, "onboarding_call", par, cs, booked, start, None, [("showed", 1)], self.REASONS,
                                                      rescheduled_from=v)
                    v = v2
            else:
                st, v, end, _ = self.appointment(s, "onboarding_call", par, cs, booked, start, cs, [("showed", 1)], self.REASONS)
            if st == "showed":
                s.upd("appointments", f"appointment_id = {v}", outcome="completed")
            roles = ["setter"] + (["setter"] if self.p(0.3) else []) + (["closer"] if self.p(0.6) else []) \
                + (["csm"] if self.p(0.3) else []) + (["sales_manager"] if self.p(0.2) else [])
            posts = {}
            for role in roles:
                if role not in posts:
                    pt = self.biz_time((won + timedelta(days=self.rng.randint(1, 6))).date())
                    if pt <= AS_OF:
                        posts[role] = (s.ins("job_posts", ret="job_post_id", contract_id=k, hire_role=role,
                                             title=f"{role.replace('_', ' ').title()} (DFY search)", published_at=pt), pt)
            for role in roles:
                if role in posts:
                    self.place_dfy(s, info, role, *posts[role])
            return None
        # DIY and free: the customer runs the posts; some hires come through them, no fee or guarantee
        posts = list(info["posts"])
        if o == "diy":
            t = won
            for _ in range(self.rng.choice([0, 0, 1, 1, 2, 3])):
                t = self.biz_time((t + timedelta(days=self.rng.randint(15, 60))).date())
                if t > AS_OF or (info.get("upsold_at") and t >= info["upsold_at"]):
                    break
                role = self.pick([("setter", 55), ("closer", 35), ("csm", 10)])
                jp = s.ins("job_posts", ret="job_post_id", contract_id=k, hire_role=role, title=f"{role.title()} (DIY post)", published_at=t)
                self.bill_fee(s, k, "diy_post", t, 497, job_post_id=jp)
                posts.append((role, jp, t))
        for role, jp, pt in posts:
            if self.p(0.45 if o == "diy" else 0.3):
                pl = pt + timedelta(days=self.rng.randint(8, 35))
                if pl <= AS_OF:
                    s.ins("placements", contract_id=k, job_post_id=jp, hire_role=role, candidate_name=self.names.candidate(), placed_at=pl)
        return None

    def place_dfy(self, s, info, role, jp, posted):
        k = info["k"]
        placed = posted + timedelta(days=self.rng.randint(10, 35), hours=self.rng.randint(0, 5))
        if placed > AS_OF:
            return
        if role == "closer":
            plan = "plan9" if self.p(0.6) else "plan3"
            pv = s.ins("placements", ret="placement_id", contract_id=k, job_post_id=jp, hire_role="closer",
                       candidate_name=self.names.candidate(), fee_rule_id=FEE[plan], placed_at=placed)
            cap, mean = (100000, 13000) if plan == "plan9" else (300000, 24000)
            total, cur, cur_placed = 0.0, pv, placed
            leave_month = self.rng.randint(1, 6) if self.p(0.15) else None
            m = 1
            while True:
                t = self.add_months(cur_placed, 1) if m == 1 else self.add_months(t, 1)
                if t > AS_OF:
                    return
                if leave_month and m == leave_month:
                    left = t - timedelta(days=5)
                    s.upd("placements", f"placement_id = {cur}", ended_at=left, end_reason_code=self.rng.choice(["pe_quit", "pe_let_go"]))
                    rp = left + timedelta(days=self.rng.randint(10, 30))
                    if rp > AS_OF:      # guarantee owed: keep the departure only if the replacement is in place
                        s.stmts.pop()
                        return
                    cur = s.ins("placements", ret="placement_id", contract_id=k, job_post_id=jp, hire_role="closer",
                                candidate_name=self.names.candidate(), placed_at=rp, replaces_placement_id=cur)
                    cur_placed, leave_month, m = rp, None, 1
                    continue
                amt = round(max(1500, self.rng.gauss(mean, mean * 0.4)), 2)
                ev = s.ins("closer_earnings", ret="closer_earning_id", placement_id=cur, earned_at=t, amount=amt, source="customer report")
                f = s.sel(f"select contract_fee_id INTO from crm_v2.contract_fees where closer_earning_id = {ev}")
                fee_amt = round(min(amt, cap - total) * (0.09 if plan == "plan9" else 0.03), 2)
                self.charge(s, k, R(f"(select amount from crm_v2.contract_fees where contract_fee_id = {f})"),
                            t + timedelta(days=3), fee=f, fail_first=0.03)
                total += amt
                if total >= cap or fee_amt <= 0:
                    return
                m += 1
        fee_key, amount = HIRE_FEE[role]
        pv = s.ins("placements", ret="placement_id", contract_id=k, job_post_id=jp, hire_role=role,
                   candidate_name=self.names.candidate(), placed_at=placed)
        self.bill_fee(s, k, fee_key, placed, amount, placement_id=pv)
        if self.p(0.12):            # leaves inside the 30-day guarantee: replaced at no new fee
            left = placed + timedelta(days=self.rng.randint(3, 28))
            rp = left + timedelta(days=self.rng.randint(7, 20))
            if rp <= AS_OF:
                s.upd("placements", f"placement_id = {pv}", ended_at=left, end_reason_code=self.rng.choice(["pe_quit", "pe_no_start", "pe_let_go"]))
                s.ins("placements", contract_id=k, job_post_id=jp, hire_role=role, candidate_name=self.names.candidate(),
                      placed_at=rp, replaces_placement_id=pv)
        elif self.p(0.12):          # leaves after the guarantee: no replacement owed
            left = placed + timedelta(days=self.rng.randint(45, 200))
            if left <= AS_OF:
                s.upd("placements", f"placement_id = {pv}", ended_at=left, end_reason_code=self.rng.choice(["pe_quit", "pe_let_go"]))

    # ----------------------------------------------------------------------
    # Expansion (upsell, cross-sell) on the same contact
    # ----------------------------------------------------------------------
    def expansion(self, s, cid, info, to_offer, dtype, t):
        closer = self.rep("closer", t, 45)
        d = s.ins("deals", ret="deal_id", contact_id=cid, deal_type=dtype, parent_contract_id=info["k"], offer_id=OFFER[to_offer], created_at=t)
        s.ins("owner_assignments", deal_id=d, rep_id=closer, assigned_at=t)
        D = {"id": d, "stage": "closer_booked", "status": "open", "t": t}
        res, end, v = self.run_calls(s, "closer_call", {"deal_id": d}, lambda st: closer, t, None,
                                     [("showed", 80), ("no_show", 10), ("rescheduled", 6), ("canceled", 4)], max_calls=2)
        if res == "dropped":
            lt = end + timedelta(days=2)
            if lt <= AS_OF:
                self.deal_move(s, D, lt, status="lost", rep=closer, reason="lost_ghosted")
            return None
        if res != "showed":
            return None
        held = self.deal_move(s, D, end, stage="closer_held", rep=closer)
        if self.p(0.55):
            s.upd("appointments", f"appointment_id = {v}", outcome="won")
            new = self.close_won(s, D, info["email"], to_offer, closer, held + self.mins(2, 10), dtype)
            if new and not new.get("pending"):
                info["upsold_at"] = new["won"]
                if info["offer"] == "t497" and to_offer == "t5k":
                    s.upd("enrollments", f"enrollment_id = {info['en']}", status="completed", completed_at=new["won"],
                          status_changed_at=new["won"])
                self.deliver(s, new)
            return new
        s.upd("appointments", f"appointment_id = {v}", outcome="not_interested")
        self.deal_move(s, D, held + self.mins(5, 30), status="lost", rep=closer, reason=self.rng.choice(["lost_price", "lost_timing"]))
        return None

    # ----------------------------------------------------------------------
    # A contact's journey
    # ----------------------------------------------------------------------
    def journey(self, t0, channel=None, line=None, referrer=None, company_of=None, person=None, company=None):
        s = Story(t0, "contact")
        name, email = person or self.names.person()
        channel = channel or self.pick(CHANNEL_MIX)
        line = line or self.pick(LINE_BY_CHANNEL[channel])
        if channel == "referral" and referrer is None:
            pool = [e for (w, e) in self.customers if w < t0 - timedelta(days=7)]
            referrer = self.rng.choice(pool) if pool and self.p(0.45) else (self.rng.choice(self.partners) if self.partners else None)
            if referrer is None:
                channel = "direct"
        if line in ("recruitment", "operations") and company is None:
            company = self.names.company()
        s.label = f"{name} <{email}> {channel}/{line}"
        prospect_only = company_of is None and channel != "referral" and self.p(0.14)
        pre = 0 if channel == "referral" else self.rng.choice([0, 1, 1, 2, 2, 3])
        first_touch = t0 - timedelta(days=self.rng.randint(0, 20)) if pre else t0
        cid = s.ins("contacts", ret="contact_id", full_name=name, email=email, phone=f"+1555{self.rng.randint(1000000, 9999999)}",
                    company_name=company, country_code=self.pick([("US", 70), ("CA", 8), ("GB", 7), ("MX", 5), ("ES", 5), ("AU", 5)]),
                    timezone="America/New_York", created_at=first_touch)
        camp, utm = (None, None)
        if channel.startswith("paid_"):
            camp, utm = self.campaign_for(channel, line, t0)
            if camp is None:
                camp, utm = self.campaign_for(channel, "training", t0)
        tt = first_touch
        for i in range(pre):
            kind = "ad_click" if camp and i == 0 else self.rng.choice(["page_view", "content_view", "newsletter_signup", "webinar", "email_click"])
            ch = channel if kind == "ad_click" else self.pick([("direct", 3), ("organic_social", 2), ("email", 2), ("organic_search", 1), (channel, 3)])
            s.ins("touchpoints", contact_id=cid, touched_at=tt, touch_type=kind, channel_code=ch,
                  campaign_id=camp if kind == "ad_click" else None, utm_source=None, utm_campaign=utm if kind == "ad_click" else None)
            tt = tt + (t0 - tt) * self.rng.uniform(0.3, 0.9) if i < pre - 1 else tt
        if prospect_only:
            self.stories.append(s)
            return
        hand = {"paid_social": ["form_submit", "application"], "paid_search": ["form_submit", "application"],
                "paid_video": ["form_submit"], "organic_social": ["dm", "form_submit"], "organic_video": ["form_submit"],
                "organic_search": ["calendar_booking", "form_submit"], "linkedin_inbound": ["dm", "application"],
                "email": ["form_submit"], "referral": ["referral"], "direct": ["form_submit", "application"]}[channel]
        kind = self.rng.choice(hand)
        src = s.ins("touchpoints", ret="touchpoint_id", contact_id=cid, touched_at=t0, touch_type=kind, channel_code=channel,
                    campaign_id=camp, utm_source={"meta": "meta", "google": "google", "youtube": "youtube"}.get(
                        {"paid_social": "meta", "paid_search": "google", "paid_video": "youtube"}.get(channel, ""), None),
                    utm_campaign=utm,
                    referred_by_contact_id=R(f"(select contact_id from crm_v2.contacts where email = {lit(referrer)})") if referrer else None)
        intel = self.pick([(1, 22), (2, 30), (3, 30), (4, 18)] if channel not in ("referral", "linkedin_inbound") else [(1, 8), (2, 22), (3, 40), (4, 30)])
        scored = t0 + self.mins(1, 30)
        lead = s.ins("leads", ret="lead_id", contact_id=cid, business_line=line, source_touchpoint_id=src, created_at=t0,
                     intel_score=intel, intel_scored_at=scored,
                     sourced_from_contract_id=R(f"(select k.contract_id from crm_v2.contracts k join crm_v2.deals d on d.deal_id = k.deal_id "
                                                f"join crm_v2.contacts c on c.contact_id = d.contact_id where c.email = {lit(company_of)} "
                                                f"order by k.signed_at limit 1)") if company_of else None)
        L = {"id": lead, "stage": "new", "status": "open", "t": t0}
        skip = intel >= 3 and ((channel == "organic_search" and kind == "calendar_booking") or channel in ("linkedin_inbound", "referral"))
        setter = None
        if not skip or self.p(0.2):
            setter = self.rep("setter", t0, 45)
            s.ins("owner_assignments", lead_id=lead, rep_id=setter, assigned_at=t0)
            if self.p(0.03):
                new = self.rep("setter", t0 + timedelta(hours=2), 45)
                if new != setter:
                    s.upd("owner_assignments", f"lead_id = {lead} and unassigned_at is null", unassigned_at=t0 + timedelta(hours=2))
                    s.ins("owner_assignments", lead_id=lead, rep_id=new, assigned_at=t0 + timedelta(hours=2),
                          reason_code=self.rng.choice(["ra_language_fit", "ra_round_robin"]))
                    setter = new
        qualified_at, held_by_setter = None, False
        if skip and setter is None:
            qt = scored + self.mins(5, 180)
            if qt > AS_OF:
                return self.stories.append(s)
            qualified_at = self.lead_move(s, L, qt, status="qualified")
        else:
            # spam check
            if self.p(0.025):
                t = scored + self.mins(5, 120)
                if t <= AS_OF:
                    self.lead_move(s, L, t, status="disqualified", rep=setter, reason=self.rng.choice(["dq_spam_or_fake", "dq_duplicate"]))
                return self.stories.append(s)
            # outreach until connected
            t = t0 + self.mins(2, 90 if self.p(0.7) else 600)
            p_conn = {1: 0.4, 2: 0.6, 3: 0.72, 4: 0.8}[intel]
            connected = None
            for i in range(self.rng.randint(3, 6)):
                if t > AS_OF:
                    break
                ok = self.p(p_conn / (1 + i * 0.3))
                s.ins("outreach_attempts", lead_id=lead, rep_id=setter, channel=self.pick([("phone", 5), ("sms", 2), ("whatsapp", 2), ("email", 1), ("dm", 1)]),
                      direction="outbound", attempted_at=t, connected=ok, duration_seconds=self.rng.randint(60, 900) if ok else self.rng.randint(0, 40))
                if i == 0:
                    self.lead_move(s, L, t, stage="attempting", rep=setter)
                if ok:
                    connected = t
                    break
                t = t + timedelta(hours=self.rng.randint(3, 40))
            if connected is None:
                lt = t + timedelta(days=1)
                if t <= AS_OF and lt <= AS_OF:
                    if self.p(0.6):
                        self.lead_move(s, L, lt, status="lost", rep=setter, reason="lost_ghosted")
                    else:
                        self.lead_move(s, L, lt, status="disqualified", rep=setter, reason="dq_unreachable")
                return self.stories.append(s)
            ct = self.lead_move(s, L, connected + self.mins(1, 15), stage="connected", rep=setter)
            r = self.rng.random()
            if intel == 1 and r < 0.6:
                self.lead_move(s, L, ct + self.mins(2, 30), status="disqualified", rep=setter, reason=self.rng.choice(["dq_not_icp", "dq_no_budget"]))
                return self.stories.append(s)
            if r < 0.12:
                self.lead_move(s, L, ct + self.mins(2, 30), status="lost", rep=setter, reason="lost_not_interested")
                return self.stories.append(s)
            if r < 0.19:
                nt = self.lead_move(s, L, ct + self.mins(2, 30), status="nurture", rep=setter, reason=self.rng.choice(["nurture_later_date", "nurture_saving_money"]))
                s.upd("leads", f"lead_id = {lead}", nurture_until=(nt + timedelta(days=self.rng.randint(45, 120))).date())
                return self.stories.append(s)
            if skip and self.p(0.6):
                qualified_at = self.lead_move(s, L, ct + self.mins(2, 20), status="qualified", rep=setter)
            else:
                bt = ct + self.mins(1, 10)
                res, end, v = self.run_calls(s, "setter_call", {"lead_id": lead}, lambda st: setter, bt, setter,
                                             [("showed", 68), ("no_show", 15), ("canceled", 7), ("canceled_by_us", 4), ("rescheduled", 6)])
                self.lead_move(s, L, bt, stage="setter_booked", rep=setter)
                if res == "dropped":
                    lt = end + timedelta(days=1)
                    if lt <= AS_OF:
                        self.lead_move(s, L, lt, status="lost", rep=setter, reason=self.rng.choice(["lost_ghosted", "lost_not_interested"]))
                    return self.stories.append(s)
                if res != "showed":
                    return self.stories.append(s)
                held = self.lead_move(s, L, end, stage="setter_held", rep=setter)
                held_by_setter = True
                out = self.pick([("qualified", 64), ("disqualified", 13), ("not_interested", 11), ("nurture", 8), ("follow_up", 4)] if intel > 1
                                else [("qualified", 30), ("disqualified", 45), ("not_interested", 15), ("nurture", 10)])
                s.upd("appointments", f"appointment_id = {v}", outcome=out)
                if out == "follow_up":
                    due = held + timedelta(hours=24)
                    done = held + timedelta(hours=self.rng.randint(4, 23))
                    if done > AS_OF:
                        s.ins("tasks", task_type="follow_up", lead_id=lead, owner_rep_id=setter, created_at=held + self.mins(1, 10), due_at=due, channel="phone")
                        return self.stories.append(s)
                    s.ins("tasks", task_type="follow_up", lead_id=lead, owner_rep_id=setter, created_at=held + self.mins(1, 10), due_at=due,
                          status="completed", completed_at=done, channel="phone", result="reached")
                    out, held = ("qualified" if self.p(0.6) else "not_interested"), done
                if out == "qualified":
                    qualified_at = self.lead_move(s, L, held + self.mins(1, 5), status="qualified", rep=setter)
                elif out == "disqualified":
                    self.lead_move(s, L, held + self.mins(1, 5), status="disqualified", rep=setter, reason=self.rng.choice(["dq_no_budget", "dq_no_authority", "dq_not_icp"]))
                elif out == "not_interested":
                    self.lead_move(s, L, held + self.mins(1, 5), status="lost", rep=setter, reason=self.rng.choice(["lost_not_interested", "lost_timing", "lost_no_trust"]))
                else:
                    nt = self.lead_move(s, L, held + self.mins(1, 5), status="nurture", rep=setter, reason="nurture_saving_money")
                    s.upd("leads", f"lead_id = {lead}", nurture_until=(nt + timedelta(days=self.rng.randint(45, 120))).date())
                if out != "qualified":
                    return self.stories.append(s)
        # ---------------- deal ----------------
        if line == "training":
            offer = self.pick([("t497", 58), ("t5k", 42)] if intel < 4 else [("t497", 35), ("t5k", 65)])
        elif line == "operations":
            offer = "ops"
        else:
            offer = self.pick([("free", 30), ("diy", 30), ("dfy", 40)] if intel < 4 else [("free", 15), ("diy", 25), ("dfy", 60)])
        dt = qualified_at + self.mins(1, 10)
        closer = self.rep("closer", dt, 60)
        deal = s.ins("deals", ret="deal_id", contact_id=cid, lead_id=lead, deal_type="new_business", offer_id=OFFER[offer], created_at=dt)
        s.ins("owner_assignments", deal_id=deal, rep_id=closer, assigned_at=dt)
        D = {"id": deal, "stage": "closer_booked", "status": "open", "t": dt}
        # a few post-lead touches (multi-touch attribution)
        for _ in range(self.rng.choice([0, 0, 1, 2])):
            tt = dt + self.mins(30, 60 * 30)
            if tt <= AS_OF:
                s.ins("touchpoints", contact_id=cid, touched_at=tt, touch_type=self.rng.choice(["email_click", "page_view", "content_view", "webinar"]),
                      channel_code=self.rng.choice(["email", "direct", "organic_video"]))
        res, end, v = self.run_calls(s, "closer_call", {"deal_id": deal}, lambda st: closer, dt, setter if setter and self.p(0.7) else None,
                                     [("showed", 72), ("no_show", 12), ("canceled", 6), ("canceled_by_us", 4), ("rescheduled", 6)])
        if res == "dropped":
            lt = end + timedelta(days=1)
            if lt <= AS_OF:
                self.deal_move(s, D, lt, status="lost", rep=closer, reason=self.rng.choice(["lost_ghosted", "lost_timing"]))
            return self.stories.append(s)
        if res != "showed":
            return self.stories.append(s)
        held = self.deal_move(s, D, end, stage="closer_held", rep=closer)
        out = self.pick([("won", 17), ("follow_up", 43), ("not_interested", 17), ("disqualified", 8), ("nurture", 15)])
        info = None
        if out == "won":
            signed = held + self.mins(2, 12)
            info = self.close_won(s, D, email, offer, closer, signed, "new_business", setter if held_by_setter else None)
            if info is None:
                out = "follow_up"           # the signature lands after AS_OF: still awaiting the decision
        if out == "follow_up":
            # follow-up tasks until a decision (or AS_OF)
            t, decision = held, None
            final = self.pick([("decision_won", 25), ("decision_lost", 57), ("ghost", 18)])
            n = self.rng.randint(1, 3)
            for i in range(n):
                created = t + self.mins(5, 30)
                due = created + timedelta(hours=self.rng.choice([24, 24, 48]))
                done = created + (due - created) * self.rng.uniform(0.1, 0.95) if self.p(0.85) else due + self.mins(30, 600)
                if created > AS_OF:
                    break
                if done > AS_OF:
                    if due <= AS_OF:
                        done = AS_OF - self.mins(5, 60)
                        if done < created:
                            done = created
                    else:
                        s.ins("tasks", task_type="follow_up", deal_id=deal, owner_rep_id=closer, created_at=created, due_at=due,
                              channel=self.rng.choice(["phone", "whatsapp", "email", "video_call"]))
                        break
                last = i == n - 1
                result = ("no_answer" if self.p(0.4) else "reached") if not last else {"decision_won": "decision_won", "decision_lost": "decision_lost", "ghost": "no_answer"}[final]
                s.ins("tasks", task_type="follow_up", deal_id=deal, owner_rep_id=closer, created_at=created, due_at=due, status="completed",
                      completed_at=done, channel=self.rng.choice(["phone", "whatsapp", "email", "video_call"]), result=result)
                t = done
                if last:
                    decision = final
            s.upd("appointments", f"appointment_id = {v}", outcome="follow_up")
            if decision == "decision_won":
                info = self.close_won(s, D, email, offer, closer, t + self.mins(5, 60), "new_business", setter if held_by_setter else None)
            elif decision == "decision_lost":
                self.deal_move(s, D, t + self.mins(1, 10), status="lost", rep=closer,
                               reason=self.pick([("lost_price", 35), ("lost_spouse_partner", 15), ("lost_timing", 25), ("lost_competitor", 10), ("lost_no_trust", 15)]))
            elif decision == "ghost":
                lt = t + timedelta(days=3)
                if lt <= AS_OF:
                    self.deal_move(s, D, lt, status="lost", rep=closer, reason="lost_ghosted")
                else:
                    s.ins("tasks", task_type="follow_up", deal_id=deal, owner_rep_id=closer, created_at=t + self.mins(5, 30),
                          due_at=max(AS_OF + timedelta(days=1), t + timedelta(days=2)), channel="phone")
        elif out == "won":
            s.upd("appointments", f"appointment_id = {v}", outcome="won")
        else:
            s.upd("appointments", f"appointment_id = {v}", outcome=out)
            reason = {"not_interested": ["lost_not_interested", "lost_price"], "disqualified": ["dq_no_budget", "dq_no_authority"],
                      "nurture": ["lost_timing"]}[out]
            self.deal_move(s, D, held + self.mins(2, 20), status="lost", rep=closer, reason=self.rng.choice(reason))
        if info is None or info.get("pending"):
            return self.stories.append(s)
        self.customers.append((info["won"], email))
        self.deliver(s, info)
        # expansion on the ladder (same contact)
        ladder = {"t497": [("t5k", "upsell", 0.22)], "free": [("diy", "upsell", 0.22), ("dfy", "upsell", 0.10), ("ops", "cross_sell", 0.04)],
                  "diy": [("dfy", "upsell", 0.18), ("ops", "cross_sell", 0.06)], "dfy": [("ops", "cross_sell", 0.18)]}.get(offer, [])
        for to, dtype, pr in ladder:
            if self.p(pr):
                et = self.biz_time((info["won"] + timedelta(days=self.rng.randint(15, 80))).date())
                if et <= AS_OF:
                    self.expansion(s, cid, info, to, dtype, et)
                break
        # a student's company becomes new business (own lead, different buyer)
        if offer in ("t497", "t5k") and self.p(0.15):
            ct = self.biz_time((info["won"] + timedelta(days=self.rng.randint(20, 120))).date())
            if ct < AS_OF - timedelta(days=2):
                self.pending.append((ct, dict(channel="referral", line=self.pick([("recruitment", 70), ("operations", 30)]),
                                              referrer=email, company_of=email)))
        self.stories.append(s)

    # ----------------------------------------------------------------------
    def build(self):
        out = [HEADER, self.config_sql()]
        # referral partners (non-clients who may never buy)
        ps = Story(START, "referral partners")
        for _ in range(12):
            n, e = self.names.person()
            ps.ins("contacts", full_name=n, email=e, company_name=self.names.company(), is_partner=True, country_code="US",
                   timezone="America/New_York", created_at=START - timedelta(days=self.rng.randint(10, 200)))
            self.partners.append(e)
        out.append(ps.render())
        # arrivals: ~75 a month growing to ~110
        arrivals = []
        d = START.date()
        while d <= AS_OF.date():
            months = (d.year - 2025) * 12 + d.month - 7
            rate = (75 + 2.2 * months) / 30.0
            for _ in range(self.poisson(rate)):
                arrivals.append(self.biz_time(d, 7, 22) + self.mins(0, 14))
            d += timedelta(days=1)
        arrivals = sorted(t for t in arrivals if t < AS_OF)
        self.pending = []
        i = 0
        while i < len(arrivals) or self.pending:
            self.pending.sort(key=lambda x: x[0])
            if self.pending and (i >= len(arrivals) or self.pending[0][0] <= arrivals[i]):
                t, kw = self.pending.pop(0)
                self.journey(t, **kw)
            else:
                self.journey(arrivals[i])
                i += 1
        for st in self.stories:
            out.append(st.render())
        out.append(FOOTER)
        return "\n".join(out)

    def poisson(self, lam):
        import math
        L, k, p = math.exp(-lam), 0, 1.0
        while True:
            p *= self.rng.random()
            if p <= L:
                return k
            k += 1


HEADER = f"""-- crm_v2 dummy data. GENERATED by data/generate.py: do not edit by hand.
-- Every person, company and email is fake (example.com). As-of date: {AS_OF.isoformat()}.
-- Load into an EMPTY crm_v2 schema right after schema/crm_v2.sql.
do $guard$
begin
  if exists (select 1 from crm_v2.contacts) or exists (select 1 from crm_v2.reps) then
    raise exception 'crm_v2 already has data: load the dummy data only into an empty schema';
  end if;
end $guard$;
"""
FOOTER = """-- end of dummy data
"""

if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--seed", type=int, default=20261212)
    ap.add_argument("--out", default="data/seed_data.sql")
    a = ap.parse_args()
    sql = Gen(a.seed).build()
    with open(a.out, "w") as f:
        f.write(sql)
    print(f"wrote {a.out}: {len(sql) / 1e6:.1f} MB")
