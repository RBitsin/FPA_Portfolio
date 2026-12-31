"""
00_test_connection.py
Checks that Python can read the project's SQL views, and that the
numbers match what SSMS showed (05_trend_analysis.sql, CHECK P and A).

Run: open this file in VS Code and click the Run button (triangle, top right),
     or in Command Prompt:  cd /d E:\\FPA_Portfolio\\python
                            python 00_test_connection.py
"""

import pandas as pd

from db import get_engine

# Net income (USD) that SQL reported, used to prove Python reads the same data
EXPECTED_NET_INCOME = {
    ("Actual", 2024): 4_080_532.55,
    ("Actual", 2025): 6_443_849.86,
    ("Actual", 2026): 7_643_683.40,
}

engine = get_engine()

# 1. Can we connect at all?
version = pd.read_sql("SELECT @@VERSION AS v", engine).iloc[0, 0]
print("Connected to:", version.splitlines()[0])

# 2. Can we read the project view?
query = """
    SELECT ScenarioName,
           YEAR(PeriodStart)    AS Yr,
           SUM(SignedAmountUSD) AS NetIncomeUSD
    FROM fpa.vw_PLMonthly
    GROUP BY ScenarioName, YEAR(PeriodStart)
    ORDER BY ScenarioName, Yr
"""
df = pd.read_sql(query, engine)
df["NetIncomeUSD"] = df["NetIncomeUSD"].astype(float)  # SQL DECIMAL -> float

print("\nNet income by scenario and year (USD):")
print(df.to_string(index=False, float_format="{:,.2f}".format))

# 3. Do the numbers match SQL?
print("\nReconciliation with SSMS results:")
all_ok = True
for (scenario, year), expected in EXPECTED_NET_INCOME.items():
    row = df[(df["ScenarioName"] == scenario) & (df["Yr"] == year)]
    actual = row["NetIncomeUSD"].iloc[0] if not row.empty else None
    ok = actual is not None and abs(actual - expected) < 0.01
    all_ok = all_ok and ok
    print(f"  {scenario} {year}: expected {expected:,.2f}  got "
          f"{actual:,.2f}  {'OK' if ok else 'MISMATCH'}" if actual is not None
          else f"  {scenario} {year}: MISSING")

print("\nRESULT:", "ALL CHECKS PASSED - Python is ready." if all_ok
      else "Something does not match - send me this output.")
