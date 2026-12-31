"""
02_build_budget_workbook.py
Builds excel/Budget_2027.xlsx: a driver-based 2027 budget with live formulas.

Inputs (from SQL, all USD at the 2027 plan exchange rates):
  - 2026 actuals by entity: net sales, cost of sales, labor, other opex,
    average headcount, months trading
  - seasonality: average share of annual sales per calendar month 2024-2026
  - the Python statistical forecast (fpa.Forecast2027, fpa.Forecast2027Annual)

The workbook (every calculation is an Excel formula, so changing an
assumption updates the whole plan):
  Cover            how to use, colour legend, sources
  Assumptions      scenario selector + scenario drivers + entity drivers
  Budget_Annual    2027 P&L by entity, driver by driver
  Budget_Monthly   phased by month (sales and cost of sales follow
                   seasonality, operating expenses evenly)
  Scenario_Summary Worst / Base / Best side by side
  Plan_vs_Forecast management plan vs. the statistical forecast
  Data_2026, Seasonality, Forecast   source data from SQL (values)

Run (in the .venv Command Prompt):
  python E:\\FPA_Portfolio\\python\\02_build_budget_workbook.py
Then open the workbook in Excel, choose the scenario, adjust drivers,
SAVE, and run 03_load_budget_to_sql.py.
"""

from datetime import datetime
from pathlib import Path

import pandas as pd
from openpyxl import Workbook
from openpyxl.chart import LineChart, Reference
from openpyxl.comments import Comment
from openpyxl.styles import Alignment, Border, Font, PatternFill, Side
from openpyxl.utils import get_column_letter
from openpyxl.worksheet.datavalidation import DataValidation

PROJECT_DIR = Path(__file__).resolve().parents[1]
OUTPUT_FILE = PROJECT_DIR / "excel" / "Budget_2027.xlsx"

# Default management assumptions (blue inputs in the workbook, all editable)
DEFAULTS = {
    "Existing": {"growth": 0.07, "hiring": 0.00,
                 "why": "Existing markets grew 7.1% in 2026 (05_trend_analysis B). "
                        "Hiring freeze: 2024-26 headcount +117% vs sales +100%."},
    "New": {"growth": 0.35, "hiring": 0.15,
            "why": "New market still ramping up; hiring below sales growth "
                   "to lift productivity."},
}
SCENARIOS = [  # label, Worst, Base, Best, number format, explanation
    ("Sales growth adjustment (pts vs. entity base growth)", -0.10, 0.0, 0.05, "0.0%",
     "Added to every entity's base growth. Worst: demand weakens; Best: stronger demand."),
    ("Cost of sales adjustment (pts of sales, + = higher cost)", 0.01, 0.0, -0.005, "0.0%",
     "Applied to each entity's 2026 cost-of-sales ratio. Gross margin % was 66-70% in 2024-26."),
    ("Wage inflation (cost per head)", 0.06, 0.04, 0.03, "0.0%",
     "Cost per head rose about 7% over 2024-26 (47K to 51K)."),
    ("Other opex adjustment (pts of sales, + = higher cost)", 0.005, 0.0, -0.005, "0.0%",
     "Applied to each entity's 2026 other-opex ratio (travel, rent, marketing, etc.)."),
]

# ---------------------------------------------------------------- styling
ARIAL = "Arial"
F_BASE = Font(name=ARIAL, size=10)
F_BOLD = Font(name=ARIAL, size=10, bold=True)
F_TITLE = Font(name=ARIAL, size=14, bold=True)
F_SUB = Font(name=ARIAL, size=10, italic=True, color="595959")
F_INPUT = Font(name=ARIAL, size=10, color="0000FF")
F_LINK = Font(name=ARIAL, size=10, color="008000")
F_HEAD = Font(name=ARIAL, size=10, bold=True, color="FFFFFF")
FILL_HEAD = PatternFill("solid", fgColor="1F3864")
FILL_KEY = PatternFill("solid", fgColor="FFFF00")
FILL_TOTAL = PatternFill("solid", fgColor="D9E1F2")
THIN = Side(style="thin", color="BFBFBF")
BOX = Border(top=THIN, bottom=THIN, left=THIN, right=THIN)
TOP_RULE = Border(top=Side(style="thin", color="000000"))

USD = '$#,##0;($#,##0);"-"'
PCT = '0.0%;(0.0%);"-"'
NUM = '#,##0.0;(#,##0.0);"-"'


def put(ws, ref, value, font=F_BASE, fmt=None, fill=None, bold=False, wrap=False):
    c = ws[ref]
    c.value = value
    c.font = Font(name=font.name, size=font.size, bold=bold or font.bold,
                  italic=font.italic, color=font.color)
    if fmt:
        c.number_format = fmt
    if fill:
        c.fill = fill
    if wrap:
        c.alignment = Alignment(wrap_text=True, vertical="top")
    return c


def header_row(ws, row, labels, start_col=1, height=30):
    for i, label in enumerate(labels):
        c = ws.cell(row=row, column=start_col + i, value=label)
        c.font, c.fill = F_HEAD, FILL_HEAD
        c.alignment = Alignment(wrap_text=True, vertical="center", horizontal="center")
        c.border = BOX
    ws.row_dimensions[row].height = height


def widths(ws, mapping):
    for col, w in mapping.items():
        ws.column_dimensions[col].width = w


def title(ws, text, subtitle):
    put(ws, "A1", text, F_TITLE)
    put(ws, "A2", subtitle, F_SUB)


# ------------------------------------------------------------- SQL inputs
Q_ENTITIES = """
WITH pl AS (
    SELECT p.OrganizationKey,
           SUM(CASE WHEN p.PLSection = N'Net Sales'     THEN p.SignedAmountLocal * r.Rate ELSE 0 END) AS NetSales,
           SUM(CASE WHEN p.PLSection = N'Cost of Sales' THEN p.SignedAmountLocal * r.Rate ELSE 0 END) AS CostOfSales,
           SUM(CASE WHEN p.PLLine    = N'Labor Expenses' THEN p.SignedAmountLocal * r.Rate ELSE 0 END) AS Labor,
           SUM(CASE WHEN p.PLSection = N'Operating Expenses' AND p.PLLine <> N'Labor Expenses'
                    THEN p.SignedAmountLocal * r.Rate ELSE 0 END)                                    AS OtherOpex,
           COUNT(DISTINCT CASE WHEN p.PLSection = N'Net Sales' AND p.SignedAmountLocal <> 0
                               THEN p.PeriodStart END)                                               AS MonthsTrading
    FROM fpa.vw_PLMonthly p
    JOIN fpa.DimOrganization o ON o.OrganizationKey = p.OrganizationKey
    JOIN fpa.FxPlanningRate  r ON r.CurrencyKey = o.CurrencyKey AND r.RateType = 'Plan 2027'
    WHERE p.ScenarioName = N'Actual' AND YEAR(p.PeriodStart) = 2026
    GROUP BY p.OrganizationKey
),
hc AS (
    SELECT v.OrganizationKey,
           SUM(v.AmountLocal) / COUNT(DISTINCT v.PeriodStart) AS AvgHeadcount
    FROM fpa.vw_FactGL v
    JOIN fpa.DimAccount a ON a.AccountKey = v.AccountKey
    WHERE v.ScenarioName = N'Actual' AND a.AccountName = N'Headcount'
      AND YEAR(v.PeriodStart) = 2026
    GROUP BY v.OrganizationKey
),
fs AS (
    SELECT OrganizationKey, MIN(PeriodStart) AS FirstSalesMonth
    FROM fpa.vw_PLMonthly
    WHERE ScenarioName = N'Actual' AND PLSection = N'Net Sales' AND SignedAmountUSD <> 0
    GROUP BY OrganizationKey
)
SELECT o.OrganizationKey, o.Entity, o.Region, o.Country, o.CurrencyCode,
       CASE WHEN fs.FirstSalesMonth <= '2024-01-01' THEN 'Existing' ELSE 'New' END AS Segment,
       pl.MonthsTrading, pl.NetSales, pl.CostOfSales, pl.Labor, pl.OtherOpex,
       COALESCE(hc.AvgHeadcount, 0) AS AvgHeadcount
FROM pl
JOIN fpa.DimOrganization o ON o.OrganizationKey = pl.OrganizationKey
LEFT JOIN hc ON hc.OrganizationKey = pl.OrganizationKey
LEFT JOIN fs ON fs.OrganizationKey = pl.OrganizationKey
ORDER BY CASE WHEN fs.FirstSalesMonth <= '2024-01-01' THEN 0 ELSE 1 END, pl.NetSales DESC
"""

Q_MONTHLY_SALES = """
SELECT p.PeriodStart, SUM(p.SignedAmountLocal * r.Rate) AS NetSales
FROM fpa.vw_PLMonthly p
JOIN fpa.DimOrganization o ON o.OrganizationKey = p.OrganizationKey
JOIN fpa.FxPlanningRate  r ON r.CurrencyKey = o.CurrencyKey AND r.RateType = 'Plan 2027'
WHERE p.ScenarioName = N'Actual' AND p.PLSection = N'Net Sales'
GROUP BY p.PeriodStart
"""

Q_FORECAST_ANNUAL = "SELECT * FROM fpa.Forecast2027Annual"
Q_FORECAST_MONTHLY = """
SELECT f.PeriodStart, f.Forecast, f.Lo80, f.Hi80
FROM fpa.Forecast2027 f WHERE f.PLSection = 'Net Sales' ORDER BY f.PeriodStart
"""
Q_FORECAST_OP = "SELECT SUM(Forecast) AS OP FROM fpa.Forecast2027 WHERE PLSection = 'Operating Profit'"
Q_FX = """
SELECT CurrencyCode, Rate FROM fpa.FxPlanningRate
WHERE RateType = 'Plan 2027' ORDER BY CurrencyCode
"""


def seasonal_weights(monthly: pd.DataFrame) -> list:
    """Average share of annual sales per calendar month, over full years."""
    m = monthly.copy()
    m["PeriodStart"] = pd.to_datetime(m["PeriodStart"])
    m["NetSales"] = m["NetSales"].astype(float)
    m["Year"], m["Month"] = m["PeriodStart"].dt.year, m["PeriodStart"].dt.month
    m["Share"] = m["NetSales"] / m.groupby("Year")["NetSales"].transform("sum")
    w = m.groupby("Month")["Share"].mean().reindex(range(1, 13)).fillna(0)
    return list(w / w.sum())


def load_inputs(engine) -> dict:
    ent = pd.read_sql(Q_ENTITIES, engine)
    for c in ("NetSales", "CostOfSales", "Labor", "OtherOpex", "AvgHeadcount"):
        ent[c] = ent[c].astype(float)
    fa = pd.read_sql(Q_FORECAST_ANNUAL, engine).iloc[0]
    fm = pd.read_sql(Q_FORECAST_MONTHLY, engine)
    fm["PeriodStart"] = pd.to_datetime(fm["PeriodStart"])
    return {
        "entities": ent,
        "weights": seasonal_weights(pd.read_sql(Q_MONTHLY_SALES, engine)),
        "forecast_annual": {k: float(fa[k]) for k in
                            ("NetSalesForecast", "Lo80", "Hi80", "Lo95", "Hi95")},
        "forecast_op": float(pd.read_sql(Q_FORECAST_OP, engine).iloc[0, 0]),
        "forecast_monthly": fm,
        "fx": pd.read_sql(Q_FX, engine),
    }


# ------------------------------------------------------------ the builder
def build(inputs: dict, out_path: Path = OUTPUT_FILE) -> Path:
    ent = inputs["entities"].reset_index(drop=True)
    n = len(ent)
    wb = Workbook()

    # Sheet order as the reader should see it
    ws_cover = wb.active
    ws_cover.title = "Cover"
    ws_a = wb.create_sheet("Assumptions")
    ws_b = wb.create_sheet("Budget_Annual")
    ws_m = wb.create_sheet("Budget_Monthly")
    ws_s = wb.create_sheet("Scenario_Summary")
    ws_p = wb.create_sheet("Plan_vs_Forecast")
    ws_d = wb.create_sheet("Data_2026")
    ws_z = wb.create_sheet("Seasonality")
    ws_f = wb.create_sheet("Forecast")

    # ---------------- Data_2026 (values from SQL)
    title(ws_d, "2026 actuals by entity (source data)",
          "Source: SQL view fpa.vw_PLMonthly (Actual, 2026), USD at 2027 plan rates; "
          "headcount: statistical account 'Headcount', average per month traded.")
    d_cols = ["Key", "Entity", "Region", "Country", "Currency", "Segment", "Months trading 2026",
              "Net Sales ($)", "Cost of Sales ($)", "Labor ($)", "Other Opex ($)", "Avg Headcount"]
    header_row(ws_d, 5, d_cols)
    D0 = 6                       # first entity row on Data_2026
    DN = D0 + n - 1              # last entity row
    src = ["OrganizationKey", "Entity", "Region", "Country", "CurrencyCode", "Segment",
           "MonthsTrading", "NetSales", "CostOfSales", "Labor", "OtherOpex", "AvgHeadcount"]
    for i, row in ent.iterrows():
        r = D0 + i
        for j, col in enumerate(src, start=1):
            v = row[col]
            v = int(v) if col in ("OrganizationKey", "MonthsTrading") else v
            c = ws_d.cell(row=r, column=j, value=v)
            c.font, c.border = F_BASE, BOX
            if 8 <= j <= 11:
                c.number_format = USD
            if j == 12:
                c.number_format = NUM
    tr = DN + 1
    put(ws_d, f"B{tr}", "Total", F_BOLD)
    for col in "HIJKL":
        put(ws_d, f"{col}{tr}", f"=SUM({col}{D0}:{col}{DN})", F_BOLD,
            USD if col != "L" else NUM, FILL_TOTAL)
    fx_row = tr + 3
    put(ws_d, f"A{fx_row}", "2027 plan exchange rates (USD per 1 unit, month-end Dec 2026)", F_BOLD)
    header_row(ws_d, fx_row + 1, ["Currency", "Rate"])
    for k, (_, fxr) in enumerate(inputs["fx"].iterrows()):
        put(ws_d, f"A{fx_row + 2 + k}", fxr["CurrencyCode"])
        put(ws_d, f"B{fx_row + 2 + k}", float(fxr["Rate"]), fmt="0.0000")
    widths(ws_d, {"A": 7, "B": 22, "C": 15, "D": 15, "E": 10, "F": 11, "G": 11,
                  "H": 15, "I": 15, "J": 15, "K": 15, "L": 11})
    ws_d.freeze_panes = "C6"

    # ---------------- Seasonality (values from SQL)
    title(ws_z, "Seasonality: share of annual net sales by month",
          "Average of 2024, 2025 and 2026 actuals (group, USD at plan rates). "
          "Used to phase sales and cost of sales.")
    header_row(ws_z, 4, ["Month no.", "Month", "Share of year", "Index vs. average month"])
    for k, w in enumerate(inputs["weights"]):
        r = 5 + k
        put(ws_z, f"A{r}", k + 1)
        put(ws_z, f"B{r}", datetime(2027, k + 1, 1).strftime("%b"))
        put(ws_z, f"C{r}", float(w), fmt="0.00%")
        put(ws_z, f"D{r}", f"=C{r}*12", fmt="0.00")
    put(ws_z, "B17", "Total (must be 100%)", F_BOLD)
    put(ws_z, "C17", "=SUM(C5:C16)", F_BOLD, "0.00%", FILL_TOTAL)
    widths(ws_z, {"A": 10, "B": 22, "C": 14, "D": 14})

    # ---------------- Forecast (values from SQL)
    fa = inputs["forecast_annual"]
    title(ws_f, "Statistical forecast 2027 (from Python)",
          "Source: python/01_forecast_2027.py -> SQL tables fpa.Forecast2027Annual and "
          "fpa.Forecast2027 (ETS damped trend, USD at plan rates).")
    labels = [("Net Sales forecast 2027", fa["NetSalesForecast"]),
              ("80% interval - low", fa["Lo80"]), ("80% interval - high", fa["Hi80"]),
              ("95% interval - low", fa["Lo95"]), ("95% interval - high", fa["Hi95"]),
              ("Operating Profit, baseline (2026 cost ratios)", inputs["forecast_op"])]
    for k, (lab, val) in enumerate(labels):
        put(ws_f, f"B{5 + k}", lab)
        put(ws_f, f"C{5 + k}", float(val), fmt=USD)
    header_row(ws_f, 13, ["Month", "Forecast ($)", "80% low ($)", "80% high ($)"])
    for k, (_, fr) in enumerate(inputs["forecast_monthly"].iterrows()):
        r = 14 + k
        put(ws_f, f"A{r}", fr["PeriodStart"].to_pydatetime(), fmt="mmm-yyyy")
        put(ws_f, f"B{r}", float(fr["Forecast"]), fmt=USD)
        put(ws_f, f"C{r}", float(fr["Lo80"]), fmt=USD)
        put(ws_f, f"D{r}", float(fr["Hi80"]), fmt=USD)
    widths(ws_f, {"A": 12, "B": 44, "C": 16, "D": 16})

    # ---------------- Assumptions
    title(ws_a, "Assumptions",
          "Blue = input you can change. Yellow = key decision. Change the scenario in C3.")
    put(ws_a, "B3", "Scenario selected", F_BOLD)
    put(ws_a, "C3", "Base", F_INPUT, fill=FILL_KEY)
    dv = DataValidation(type="list", formula1='"Worst,Base,Best"', allow_blank=False)
    ws_a.add_data_validation(dv)
    dv.add("C3")
    ws_a["C3"].comment = Comment("Pick Worst, Base or Best from the drop-down.", "FP&A")
    put(ws_a, "B4", "Scenario number")
    put(ws_a, "C4", "=MATCH(C3,$C$7:$E$7,0)")
    header_row(ws_a, 7, ["Scenario driver", "Worst", "Base", "Best", "Selected", "Explanation"],
               start_col=2)
    for k, (lab, w, b, be, fmt, why) in enumerate(SCENARIOS):
        r = 8 + k
        put(ws_a, f"B{r}", lab)
        for col, val in zip("CDE", (w, b, be)):
            put(ws_a, f"{col}{r}", val, F_INPUT, fmt)
        put(ws_a, f"F{r}", f"=INDEX(C{r}:E{r},$C$4)", F_BOLD, fmt)
        put(ws_a, f"G{r}", why, F_SUB, wrap=True)
        ws_a.row_dimensions[r].height = 28
    A0, AN = 15, 15 + n - 1      # entity driver rows on Assumptions
    put(ws_a, "B13", "Entity drivers (base case, before scenario adjustment)", F_BOLD)
    header_row(ws_a, 14, ["Key", "Entity", "Segment", "Region", "Base sales growth %",
                          "Hiring: avg headcount growth %", "Rationale"], start_col=2)
    for i, row in ent.iterrows():
        r = A0 + i
        d = DEFAULTS[row["Segment"]]
        put(ws_a, f"B{r}", f"=Data_2026!A{D0 + i}", F_LINK)
        put(ws_a, f"C{r}", f"=Data_2026!B{D0 + i}", F_LINK)
        put(ws_a, f"D{r}", f"=Data_2026!F{D0 + i}", F_LINK)
        put(ws_a, f"E{r}", f"=Data_2026!C{D0 + i}", F_LINK)
        put(ws_a, f"F{r}", d["growth"], F_INPUT, PCT, FILL_KEY)
        put(ws_a, f"G{r}", d["hiring"], F_INPUT, PCT, FILL_KEY)
        put(ws_a, f"H{r}", d["why"], F_SUB)
    widths(ws_a, {"A": 2, "B": 50, "C": 24, "D": 12, "E": 15, "F": 14, "G": 16, "H": 90})
    ws_a.freeze_panes = "A5"

    # ---------------- Budget_Annual (all formulas)
    title(ws_b, "Budget 2027 by entity (USD at 2027 plan rates)",
          "Every cell is a formula. Change drivers on the Assumptions sheet. "
          "Costs are negative.")
    b_cols = ["Key", "Entity", "Segment",
              "Net Sales 2026 actual", "Operating Profit 2026 actual", "Months trading 2026",
              "Seasonal share of year covered", "Net Sales 2026 full-year run-rate",
              "Sales growth % (incl. scenario)", "Net Sales 2027",
              "Cost of sales % of sales 2026", "Cost of Sales 2027", "Gross Margin 2027",
              "Avg headcount 2026", "Hiring growth %", "Avg headcount 2027",
              "Labor cost per head 2026 (annualised)", "Labor cost per head 2027",
              "Labor 2027", "Other opex % of sales 2026", "Other Opex 2027",
              "Operating Profit 2027", "Operating margin 2027", "Sales growth vs. 2026 actual",
              "Labor % of sales 2027", "Sales per head 2027"]
    header_row(ws_b, 5, b_cols, height=58)
    B0, BN = 6, 6 + n - 1
    BT = BN + 1                  # total row
    asum = "Assumptions"
    for i in range(n):
        r, d = B0 + i, D0 + i
        f = {
            "A": (f"=Data_2026!A{d}", F_LINK, None),
            "B": (f"=Data_2026!B{d}", F_LINK, None),
            "C": (f"=Data_2026!F{d}", F_LINK, None),
            "D": (f"=Data_2026!H{d}", F_LINK, USD),
            "E": (f"=Data_2026!H{d}+Data_2026!I{d}+Data_2026!J{d}+Data_2026!K{d}", F_LINK, USD),
            "F": (f"=Data_2026!G{d}", F_LINK, "0"),
            "G": (f"=SUMPRODUCT((Seasonality!$A$5:$A$16>12-F{r})*Seasonality!$C$5:$C$16)",
                  F_BASE, PCT),
            "H": (f"=IF(G{r}=0,0,D{r}/G{r})", F_BASE, USD),
            "I": (f"=INDEX({asum}!$F${A0}:$F${AN},MATCH(A{r},{asum}!$B${A0}:$B${AN},0))"
                  f"+{asum}!$F$8", F_BASE, PCT),
            "J": (f"=H{r}*(1+I{r})", F_BASE, USD),
            "K": (f"=IF(Data_2026!H{d}=0,0,Data_2026!I{d}/Data_2026!H{d})", F_BASE, PCT),
            "L": (f"=J{r}*(K{r}-{asum}!$F$9)", F_BASE, USD),
            "M": (f"=J{r}+L{r}", F_BASE, USD),
            "N": (f"=Data_2026!L{d}", F_LINK, NUM),
            "O": (f"=INDEX({asum}!$G${A0}:$G${AN},MATCH(A{r},{asum}!$B${A0}:$B${AN},0))",
                  F_BASE, PCT),
            "P": (f"=N{r}*(1+O{r})", F_BASE, NUM),
            "Q": (f"=IF(OR(N{r}=0,F{r}=0),0,-Data_2026!J{d}/N{r}*12/F{r})", F_BASE, USD),
            "R": (f"=Q{r}*(1+{asum}!$F$10)", F_BASE, USD),
            "S": (f"=-P{r}*R{r}", F_BASE, USD),
            "T": (f"=IF(Data_2026!H{d}=0,0,Data_2026!K{d}/Data_2026!H{d})", F_BASE, PCT),
            "U": (f"=J{r}*(T{r}-{asum}!$F$11)", F_BASE, USD),
            "V": (f"=M{r}+S{r}+U{r}", F_BOLD, USD),
            "W": (f"=IF(J{r}=0,0,V{r}/J{r})", F_BASE, PCT),
            "X": (f"=IF(D{r}=0,0,J{r}/D{r}-1)", F_BASE, PCT),
            "Y": (f"=IF(J{r}=0,0,-S{r}/J{r})", F_BASE, PCT),
            "Z": (f"=IF(P{r}=0,0,J{r}/P{r})", F_BASE, USD),
        }
        for col, (formula, font, fmt) in f.items():
            c = put(ws_b, f"{col}{r}", formula, font, fmt)
            c.border = BOX
    put(ws_b, f"B{BT}", "Total", F_BOLD, fill=FILL_TOTAL)
    for col in "DEHJLMNPSUV":
        put(ws_b, f"{col}{BT}", f"=SUM({col}{B0}:{col}{BN})", F_BOLD,
            NUM if col in "NP" else USD, FILL_TOTAL)
    totals = {"I": f"=IF(H{BT}=0,0,J{BT}/H{BT}-1)", "W": f"=IF(J{BT}=0,0,V{BT}/J{BT})",
              "X": f"=IF(D{BT}=0,0,J{BT}/D{BT}-1)", "Y": f"=IF(J{BT}=0,0,-S{BT}/J{BT})",
              "Z": f"=IF(P{BT}=0,0,J{BT}/P{BT})"}
    for col, formula in totals.items():
        put(ws_b, f"{col}{BT}", formula, F_BOLD, USD if col == "Z" else PCT, FILL_TOTAL)
    for col in range(1, len(b_cols) + 1):
        ws_b.cell(row=BT, column=col).border = TOP_RULE
        ws_b.cell(row=BT, column=col).fill = FILL_TOTAL
    put(ws_b, f"B{BT + 2}", "Scenario in use:", F_BOLD)
    put(ws_b, f"C{BT + 2}", f"={asum}!C3", F_LINK)
    widths(ws_b, {"A": 6, "B": 22, "C": 10, **{get_column_letter(c): 14
                                                for c in range(4, len(b_cols) + 1)}})
    ws_b.freeze_panes = "C6"

    # ---------------- Budget_Monthly (formulas, long format for SQL)
    title(ws_m, "Budget 2027 by month (USD at 2027 plan rates)",
          "Net Sales and Cost of Sales follow the seasonality profile; operating expenses "
          "are phased evenly. One row per entity x month x line (loaded into SQL).")
    lines = [("Net Sales", "Net Sales", "J", True),
             ("Cost of Sales", "Cost of Sales", "L", True),
             ("Labor Expenses", "Operating Expenses", "S", False),
             ("Other Operating Expenses", "Operating Expenses", "U", False)]
    header_row(ws_m, 5, ["Key", "Entity", "Month", "P&L line", "P&L section", "Amount ($)"])
    r = 6
    for i in range(n):
        for mth in range(1, 13):
            for line, section, col, seasonal in lines:
                put(ws_m, f"A{r}", f"=Budget_Annual!A{B0 + i}", F_LINK)
                put(ws_m, f"B{r}", f"=Budget_Annual!B{B0 + i}", F_LINK)
                put(ws_m, f"C{r}", datetime(2027, mth, 1), fmt="mmm-yyyy")
                put(ws_m, f"D{r}", line)
                put(ws_m, f"E{r}", section)
                annual = (f"INDEX(Budget_Annual!${col}${B0}:${col}${BN},"
                          f"MATCH($A{r},Budget_Annual!$A${B0}:$A${BN},0))")
                phase = f"INDEX(Seasonality!$C$5:$C$16,MONTH($C{r}))" if seasonal else "(1/12)"
                put(ws_m, f"F{r}", f"={annual}*{phase}", fmt=USD)
                r += 1
    MLAST = r - 1
    put(ws_m, "H5", "Check", F_BOLD)
    put(ws_m, "H6", "Monthly total minus annual Operating Profit (must be 0):")
    put(ws_m, "H7", f"=ROUND(SUM(F6:F{MLAST})-Budget_Annual!V{BT},2)", F_BOLD, USD, FILL_TOTAL)
    widths(ws_m, {"A": 6, "B": 22, "C": 11, "D": 24, "E": 20, "F": 15, "H": 52})
    ws_m.freeze_panes = "A6"

    # ---------------- Scenario_Summary (formulas, independent of the selector)
    title(ws_s, "Scenario summary: group 2027 (USD at 2027 plan rates)",
          "All three scenarios calculated side by side, whatever scenario is selected.")
    header_row(ws_s, 4, ["Line", "Worst", "Base", "Best", "2026 Actual", "Python forecast"],
               start_col=2)
    H, K, P, Q, T = (f"Budget_Annual!${c}${B0}:${c}${BN}" for c in "HKPQT")
    G = f"{asum}!$F${A0}:$F${AN}"
    rows = ["Net Sales", "Cost of Sales", "Gross Margin", "Labor", "Other Opex",
            "Operating Profit", "Operating margin", "Sales growth vs. 2026", "Labor % of sales"]
    for k, lab in enumerate(rows):
        put(ws_s, f"B{5 + k}", lab, F_BOLD if lab in ("Net Sales", "Operating Profit") else F_BASE)
    for col in "CDE":       # same letters as the scenario columns on Assumptions
        put(ws_s, f"{col}5", f"=SUMPRODUCT({H},1+{G}+{asum}!{col}$8)", F_BOLD, USD)
        put(ws_s, f"{col}6", f"=SUMPRODUCT({H}*(1+{G}+{asum}!{col}$8)*({K}-{asum}!{col}$9))",
            fmt=USD)
        put(ws_s, f"{col}7", f"={col}5+{col}6", fmt=USD)
        put(ws_s, f"{col}8", f"=-SUMPRODUCT({P},{Q})*(1+{asum}!{col}$10)", fmt=USD)
        put(ws_s, f"{col}9", f"=SUMPRODUCT({H}*(1+{G}+{asum}!{col}$8)*({T}-{asum}!{col}$11))",
            fmt=USD)
        put(ws_s, f"{col}10", f"={col}7+{col}8+{col}9", F_BOLD, USD)
        put(ws_s, f"{col}11", f"=IF({col}5=0,0,{col}10/{col}5)", fmt=PCT)
        put(ws_s, f"{col}12", f"=IF($F$5=0,0,{col}5/$F$5-1)", fmt=PCT)
        put(ws_s, f"{col}13", f"=IF({col}5=0,0,-{col}8/{col}5)", fmt=PCT)
    tD = f"Data_2026!$H${tr}"
    actual = {5: f"={tD}", 6: f"=Data_2026!$I${tr}", 7: "=F5+F6", 8: f"=Data_2026!$J${tr}",
              9: f"=Data_2026!$K${tr}", 10: "=F7+F8+F9", 11: "=IF(F5=0,0,F10/F5)",
              13: "=IF(F5=0,0,-F8/F5)"}
    for rr, formula in actual.items():
        put(ws_s, f"F{rr}", formula, F_LINK, PCT if rr in (11, 13) else USD)
    put(ws_s, "G5", "=Forecast!C5", F_LINK, USD)
    put(ws_s, "G10", "=Forecast!C10", F_LINK, USD)
    put(ws_s, "G11", "=IF(G5=0,0,G10/G5)", fmt=PCT)
    put(ws_s, "G12", "=IF(F5=0,0,G5/F5-1)", fmt=PCT)
    put(ws_s, "B15", "Check: selected scenario equals Budget_Annual total (must be 0)")
    put(ws_s, "F15", f"=ROUND(INDEX(C10:E10,{asum}!C4)-Budget_Annual!V{BT},2)", F_BOLD, USD,
        FILL_TOTAL)
    widths(ws_s, {"A": 2, "B": 30, "C": 16, "D": 16, "E": 16, "F": 16, "G": 16})

    # ---------------- Plan_vs_Forecast
    title(ws_p, "Management plan vs. statistical forecast, 2027",
          "Plan = Budget_Annual (selected scenario). Forecast = Python ETS model. "
          "How ambitious is the plan?")
    header_row(ws_p, 4, ["Measure", "2026 Actual", "Plan 2027", "Forecast 2027",
                         "Plan minus forecast", "Plan vs. forecast %"], start_col=2)
    put(ws_p, "B5", "Net Sales", F_BOLD)
    put(ws_p, "C5", f"=Budget_Annual!D{BT}", F_LINK, USD)
    put(ws_p, "D5", f"=Budget_Annual!J{BT}", F_LINK, USD)
    put(ws_p, "E5", "=Forecast!C5", F_LINK, USD)
    put(ws_p, "B6", "Operating Profit", F_BOLD)
    put(ws_p, "C6", f"=Budget_Annual!E{BT}", F_LINK, USD)
    put(ws_p, "D6", f"=Budget_Annual!V{BT}", F_LINK, USD)
    put(ws_p, "E6", "=Forecast!C10", F_LINK, USD)
    put(ws_p, "B7", "Operating margin")
    put(ws_p, "C7", "=IF(C5=0,0,C6/C5)", fmt=PCT)
    put(ws_p, "D7", "=IF(D5=0,0,D6/D5)", fmt=PCT)
    put(ws_p, "E7", "=IF(E5=0,0,E6/E5)", fmt=PCT)
    for rr in (5, 6):
        put(ws_p, f"F{rr}", f"=D{rr}-E{rr}", fmt=USD)
        put(ws_p, f"G{rr}", f"=IF(E{rr}=0,0,D{rr}/E{rr}-1)", fmt=PCT)
    put(ws_p, "F7", "=D7-E7", fmt=PCT)
    put(ws_p, "B9", "Forecast 80% interval, Net Sales", F_BOLD)
    put(ws_p, "C9", "=Forecast!C6", F_LINK, USD)
    put(ws_p, "D9", "to")
    put(ws_p, "E9", "=Forecast!C7", F_LINK, USD)
    put(ws_p, "B10", "Where does the plan sit?", F_BOLD)
    put(ws_p, "C10", '=IF(D5<C9,"Below the 80% range: conservative plan",'
                     'IF(D5>E9,"Above the 80% range: stretch plan",'
                     '"Inside the 80% range: realistic plan"))', F_BOLD)
    header_row(ws_p, 13, ["Month", "Plan Net Sales", "Forecast", "Forecast 80% low",
                          "Forecast 80% high"], start_col=2)
    for k in range(12):
        rr = 14 + k
        put(ws_p, f"B{rr}", f"=Forecast!A{14 + k}", F_LINK, "mmm-yyyy")
        put(ws_p, f"C{rr}", f'=SUMIFS(Budget_Monthly!$F$6:$F${MLAST},Budget_Monthly!$C$6:'
                            f'$C${MLAST},B{rr},Budget_Monthly!$D$6:$D${MLAST},"Net Sales")',
            fmt=USD)
        put(ws_p, f"D{rr}", f"=Forecast!B{14 + k}", F_LINK, USD)
        put(ws_p, f"E{rr}", f"=Forecast!C{14 + k}", F_LINK, USD)
        put(ws_p, f"F{rr}", f"=Forecast!D{14 + k}", F_LINK, USD)
    put(ws_p, "B26", "Total", F_BOLD, fill=FILL_TOTAL)
    for col in "CDEF":
        put(ws_p, f"{col}26", f"=SUM({col}14:{col}25)", F_BOLD, USD, FILL_TOTAL)
    put(ws_p, "B27", "Note: monthly 80% bounds do not add up to the annual 80% interval "
                     "(the annual interval comes from simulated full years).", F_SUB)
    chart = LineChart()
    chart.title = "Net Sales 2027: plan vs. statistical forecast"
    chart.y_axis.title = "USD"
    chart.x_axis.title = "Month"
    chart.height, chart.width = 9, 20
    data = Reference(ws_p, min_col=3, max_col=6, min_row=13, max_row=25)
    chart.add_data(data, titles_from_data=True)
    chart.set_categories(Reference(ws_p, min_col=2, min_row=14, max_row=25))
    chart.x_axis.number_format = "mmm"
    for s, color, dash in zip(chart.series, ("1F3864", "C00000", "A6A6A6", "A6A6A6"),
                              (None, None, "dash", "dash")):
        s.graphicalProperties.line.solidFill = color
        s.graphicalProperties.line.width = 22000
        if dash:
            s.graphicalProperties.line.dashStyle = dash
        s.smooth = False
    chart.roundedCorners = False
    chart.legend.position = "b"
    chart.legend.overlay = False
    chart.title.overlay = False
    chart.x_axis.title.overlay = False
    chart.y_axis.title.overlay = False
    chart.x_axis.delete = False
    chart.y_axis.delete = False
    ws_p.add_chart(chart, "H4")
    widths(ws_p, {"A": 2, "B": 34, "C": 18, "D": 18, "E": 18, "F": 18, "G": 18})

    # ---------------- Cover
    title(ws_cover, "Adventure Works: 2027 Budget (driver-based)",
          f"Built {datetime.now():%d %b %Y} by python/02_build_budget_workbook.py. "
          "All amounts in USD at 2027 plan exchange rates.")
    notes = [
        ("Purpose", "Management's 2027 plan, built bottom-up from drivers, compared with the "
                    "statistical forecast from Python."),
        ("How to use", "1. Assumptions: choose Worst / Base / Best in cell C3.\n"
                       "2. Adjust blue inputs: base sales growth and hiring growth per entity, "
                       "scenario drivers.\n"
                       "3. Review Budget_Annual, Scenario_Summary and Plan_vs_Forecast.\n"
                       "4. SAVE the file, then run python/03_load_budget_to_sql.py to load the "
                       "monthly budget into SQL."),
        ("Drivers", "Net Sales = 2026 full-year run-rate x (1 + growth).\n"
                    "Cost of Sales and Other Opex = Net Sales x 2026 ratio (+ scenario "
                    "adjustment).\n"
                    "Labor = average headcount x cost per head (+ wage inflation)."),
        ("Run-rate", "Entities that traded only part of 2026 are annualised: 2026 sales / "
                     "seasonal share of the months traded."),
        ("Colours", "Blue text = input. Yellow fill = key decision. Black = formula. "
                    "Green = link to another sheet."),
        ("Checks", "Budget_Monthly H7 and Scenario_Summary F15 must both show '-' (zero)."),
        ("Sources", "Data_2026, Seasonality and Forecast sheets: values exported from SQL "
                    "Server database AdventureWorksDW2025, schema fpa."),
    ]
    for k, (lab, txt) in enumerate(notes):
        r = 4 + k
        put(ws_cover, f"A{r}", lab, F_BOLD)
        put(ws_cover, f"B{r}", txt, wrap=True)
        ws_cover.row_dimensions[r].height = 15 * (txt.count("\n") + 1) + 8
    put(ws_cover, "A12", "Scenario in use", F_BOLD)
    put(ws_cover, "B12", "=Assumptions!C3", F_LINK)
    widths(ws_cover, {"A": 18, "B": 110})

    for ws in wb.worksheets:
        ws.sheet_view.showGridLines = False
    out_path.parent.mkdir(parents=True, exist_ok=True)
    wb.save(out_path)
    return out_path


if __name__ == "__main__":
    from db import get_engine

    path = build(load_inputs(get_engine()))
    print(f"Workbook created: {path}")
    print("Next: open it in Excel, choose the scenario on 'Assumptions', adjust the blue "
          "inputs, SAVE, then run 03_load_budget_to_sql.py")
