"""
03_load_budget_to_sql.py
Loads the 2027 budget from excel/Budget_2027.xlsx into SQL table fpa.Budget2027.

Excel calculates the formulas; this script reads the RESULTS (the values
Excel saved), so the workbook must have been opened in Excel and SAVED after
the last change. If it was not, the values are empty and the script stops.

Run (in the .venv Command Prompt):
  python E:\\FPA_Portfolio\\python\\03_load_budget_to_sql.py
"""

from pathlib import Path

import pandas as pd
from openpyxl import load_workbook

WORKBOOK = Path(__file__).resolve().parents[1] / "excel" / "Budget_2027.xlsx"


def read_budget(path: Path = WORKBOOK):
    # data_only=True reads the values Excel calculated (never save this object)
    wb = load_workbook(path, data_only=True, read_only=True)
    scenario = wb["Assumptions"]["C3"].value
    rows = []
    for key, entity, month, line, section, amount in wb["Budget_Monthly"].iter_rows(
            min_row=6, max_col=6, values_only=True):
        if key is None and line is None:
            break
        rows.append({"OrganizationKey": key, "Entity": entity, "PeriodStart": month,
                     "PLLine": line, "PLSection": section, "Amount": amount})
    annual_op = wb["Budget_Annual"].cell(
        row=6 + len({r["OrganizationKey"] for r in rows}), column=22).value  # column V total
    checks = (wb["Budget_Monthly"]["H7"].value, wb["Scenario_Summary"]["F15"].value)
    wb.close()

    df = pd.DataFrame(rows)
    if df.empty or df["Amount"].isna().any() or annual_op is None:
        raise SystemExit(
            "The workbook has no calculated values yet.\n"
            "Open excel\\Budget_2027.xlsx in Excel, let it calculate, SAVE it, then run "
            "this script again.")
    if any(c not in (0, None) and abs(c) > 0.01 for c in checks):
        raise SystemExit(f"Workbook checks are not zero {checks}: fix the workbook first.")
    df["PeriodStart"] = pd.to_datetime(df["PeriodStart"]).dt.date
    df["OrganizationKey"] = df["OrganizationKey"].astype(int)
    df["Amount"] = df["Amount"].astype(float).round(2)
    df.insert(0, "Scenario", f"Budget 2027 ({scenario})")
    return df, scenario, float(annual_op)


def summarise(df: pd.DataFrame, annual_op: float):
    totals = df.groupby("PLSection")["Amount"].sum()
    print("Budget 2027 totals by P&L section (USD at 2027 plan rates):")
    for section in ("Net Sales", "Cost of Sales", "Operating Expenses"):
        print(f"  {section:<20}: {totals.get(section, 0):>15,.0f}")
    op = df["Amount"].sum()
    print(f"  {'Operating Profit':<20}: {op:>15,.0f}")
    diff = op - annual_op
    print(f"Reconciliation with Budget_Annual: difference {diff:,.2f} "
          f"({'OK' if abs(diff) < 1 else 'CHECK'})")


if __name__ == "__main__":
    from db import get_engine

    df, scenario, annual_op = read_budget()
    print(f"Workbook: {WORKBOOK}\nScenario: {scenario}, {len(df)} rows "
          f"({df['OrganizationKey'].nunique()} entities x 12 months x "
          f"{df['PLLine'].nunique()} lines)\n")
    summarise(df, annual_op)
    df.to_sql("Budget2027", get_engine(), schema="fpa", if_exists="replace", index=False)
    print("\nLoaded into SQL table fpa.Budget2027.")
