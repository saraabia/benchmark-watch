"""
Run the pipeline: load CSVs, build the base tables, validate, then compute
competitive position. Stops on any failed validation check.

  python3 -I run.py               # real PUF data in data/
  python3 -I run.py --fixture     # synthetic fixture in fixture/
"""
import glob
import os
import sys

import duckdb

HERE = os.path.dirname(os.path.abspath(__file__))
SQL = os.path.join(HERE, "sql")
OUT = os.path.join(HERE, "out")
os.makedirs(OUT, exist_ok=True)

FIXTURE = "--fixture" in sys.argv
SRC = os.path.join(HERE, "fixture" if FIXTURE else "data")
DB = os.path.join(OUT, "fixture.duckdb" if FIXTURE else "marketplace.duckdb")


def main():
    rate_glob = os.path.join(SRC, "rate_*.csv")
    plan_glob = os.path.join(SRC, "plan_attributes_*.csv")
    if not glob.glob(rate_glob) or not glob.glob(plan_glob):
        sys.exit(f"no input CSVs under {SRC}; run fetch.py first")

    if os.path.exists(DB):
        os.remove(DB)
    con = duckdb.connect(DB)
    con.execute("SET threads TO 2")
    con.execute(f"SET VARIABLE rate_glob = '{rate_glob}'")
    con.execute(f"SET VARIABLE plan_glob = '{plan_glob}'")

    for step in sorted(os.listdir(SQL)):
        if not step.endswith(".sql"):
            continue
        print(f"-- {step}")
        con.execute(open(os.path.join(SQL, step)).read())

        if step.startswith("11_"):
            checks = con.execute(
                "SELECT check_name, description, observed, expected, status "
                "FROM validation ORDER BY status DESC, check_name"
            ).fetchall()
            width = max(len(c[0]) for c in checks)
            for name, desc, obs, exp, status in checks:
                print(f"   [{status}] {name.ljust(width)}  observed={obs}  expected={exp}")
            # The fixture is synthetic, so it cannot match the real CMS totals;
            # that one check only means something on the real files.
            failed = [c for c in checks if c[4] == "FAIL"
                      and not (FIXTURE and c[0] == "source_reconciliation")]
            if failed:
                con.close()
                sys.exit(f"\n{len(failed)} validation check(s) failed; stopping before any figure is reported.")

    # Headline counts, so the run is self-describing.
    rows = con.execute("""
        SELECT plan_year,
               COUNT(*)                        AS priced_plans,
               COUNT(DISTINCT issuer_id)       AS carriers,
               COUNT(DISTINCT state)           AS states,
               COUNT(DISTINCT state || '|' || rating_area) AS rating_areas
        FROM market GROUP BY 1 ORDER BY 1
    """).fetchall()
    print("\nmarket coverage")
    for y, p, c, s, a in rows:
        print(f"   {y}: {p:,} priced plans | {c} carriers | {s} states | {a:,} rating areas")

    con.close()
    print(f"\ndatabase -> {DB}")


if __name__ == "__main__":
    main()
