#!/usr/bin/env python3
"""Independent re-computation of import statistics for a Wallet export, used by PrivateDataTests.

    python3 scripts/expected_from_csv.py Core/Tests/Fixtures/private/wallet_records.csv \
        > Core/Tests/Fixtures/private/expected.json

Implements the same rules as BudgetFlowCore (signs from `type`, transfer pairing, FX outliers) in plain Python so
the Swift importer is checked against a second implementation. Keep both files out of git.
"""
import collections, csv, datetime as dt, json, statistics, sys

def main(path, tz_hours=8, reference="PHP"):
    with open(path, encoding="utf-8-sig") as f:
        sample = f.readline()
        f.seek(0)
        rows = list(csv.DictReader(f, delimiter=";" if sample.count(";") > sample.count(",") else ","))
    tz = dt.timezone(dt.timedelta(hours=tz_hours))
    recs = []
    for r in rows:
        s = 1 if r["type"].strip().lower() == "income" else -1
        t = dt.datetime.fromisoformat(r["date"].replace("Z", "+00:00"))
        recs.append(dict(acct=r["account"], cur=r["currency"], amt=s * abs(float(r["amount"])),
                         ref=s * abs(float(r["ref_currency_amount"])), tr=r["transfer"] == "true", t=t))
    outs = [i for i, r in enumerate(recs) if r["tr"] and r["ref"] < 0]
    ins = [i for i, r in enumerate(recs) if r["tr"] and r["ref"] > 0]
    cands = []
    for o in outs:
        for i in ins:
            a, b = recs[o], recs[i]
            if a["acct"] == b["acct"]:
                continue
            sec = abs((b["t"] - a["t"]).total_seconds())
            if sec > 900:
                continue
            oa, ia = abs(a["ref"]), abs(b["ref"])
            den = max(oa, ia)
            rd = abs(oa - ia) / den if den > 0 else 0
            exact = sec < 0.001
            if exact or rd <= 0.02:
                cands.append((0 if exact else 1, rd, sec, o, i))
    cands.sort()
    used_o, used_i, pairs = set(), set(), 0
    for c in cands:
        if c[3] in used_o or c[4] in used_i:
            continue
        used_o.add(c[3]); used_i.add(c[4]); pairs += 1
    regular = [r for r in recs if not r["tr"]]
    per_acct = collections.defaultdict(float)
    days = collections.defaultdict(float)
    for r in recs:
        per_acct[r["acct"]] += r["amt"]
        days[r["t"].astimezone(tz).date().isoformat()] += r["ref"]
    rates = collections.defaultdict(list)
    for r in recs:
        if r["cur"] != reference and r["amt"] != 0:
            rates[r["cur"]].append(r["ref"] / r["amt"])
    med = {k: statistics.median(v) for k, v in rates.items()}
    fx = sum(1 for r in recs if r["cur"] != reference and r["amt"] != 0
             and (r["ref"] / r["amt"] <= 0 or (r["ref"] / r["amt"]) / med[r["cur"]] > 3 or med[r["cur"]] / (r["ref"] / r["amt"]) > 3))
    out = dict(rowCount=len(recs), totalRef=round(sum(r["ref"] for r in recs), 2),
               regularIncome=round(sum(r["ref"] for r in regular if r["ref"] > 0), 2),
               regularExpense=round(sum(-r["ref"] for r in regular if r["ref"] < 0), 2),
               transferLegs=sum(1 for r in recs if r["tr"]), pairs=pairs,
               externalLegs=sum(1 for r in recs if r["tr"]) - 2 * pairs,
               accounts={k: round(v, 2) for k, v in per_acct.items()},
               firstDayLocal=min(days), lastDayLocal=max(days), distinctDays=len(days),
               dayNet={k: round(v, 2) for k, v in sorted(days.items())[-40:]},
               referenceCurrency=reference, fxWarnings=fx)
    json.dump(out, sys.stdout, indent=1)

if __name__ == "__main__":
    main(sys.argv[1])
