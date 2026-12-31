# Adventure Works FP&A Model — Budget vs. Actual, Forecast & 2027 Plan

An end-to-end Financial Planning & Analysis (FP&A) project built with **SQL Server, Python, Excel and Power BI**.

## Business scenario

This is a personal portfolio project using Microsoft's fictional sample company, Adventure Works, a multi-entity
bicycle manufacturer. I take the role of its FP&A analyst in December 2026: budget season.
Management wants to know:

1. **How did we perform against budget?** (like-for-like variance by account, entity and department)
2. **How has the business trended over the last three years?** (P&L trends, growth, margins)
3. **What do the numbers predict for 2027?** (statistical forecast with prediction intervals)
4. **What is our 2027 plan, and how far is it from the forecast?** (driver-based budget with scenarios)

## Tools and what each one does

| Tool | Role in the project |
|---|---|
| **SQL Server 2025** | Stores the data; cleaning, date standardisation, star schema, P&L account hierarchy |
| **Python** | Exploratory analysis, time-series forecast for 2027, writes results back to SQL |
| **Excel** | Driver-based 2027 budget model, best/base/worst scenarios, reconciliation checks |
| **Power BI** | Final interactive report: P&L, budget vs. actual, trends, forecast vs. plan |

## Data

**Source:** Microsoft's AdventureWorksDW2025 sample data warehouse
([download](https://github.com/microsoft/sql-server-samples/releases/tag/adventureworks)).

Main tables used:

| Table | Content |
|---|---|
| `FactFinance` | General-ledger amounts by date, organization, department, account and scenario |
| `DimScenario` | Actual / Budget / Forecast |
| `DimAccount` | Chart of accounts (parent-child hierarchy, account type, rollup operator) |
| `DimOrganization` | Legal entities (parent-child) and their currencies |
| `DimDepartmentGroup` | Departments |
| `DimDate` | Calendar and fiscal periods |
| `FactCurrencyRate` | Exchange rates (FX analysis) |

**Date shift:** the sample data covers 2011–2013. All periods are shifted forward 13 years so the actuals run
January 2024 – December 2026. The original dates and periods are kept in separate columns for traceability.

### Data findings

| | Actual | Budget |
|---|---|---|
| Raw dates | 2010-12-29 → 2013-12-28 | 2010-12-29 → 2011-11-29 |
| Accounting periods (after cleaning) | Jan 2011 – Dec 2013 (36 months) | Jan 2011 – Dec 2011 (12 months) |
| Periods after +13-year shift | **Jan 2024 – Dec 2026** | **Jan – Dec 2024** |
| Accounts | 71 | 28 |
| Organizations | 9 | 6 |
| Departments | 7 | 7 |

- **Raw dates do not equal accounting periods.** Monthly close dates drift around month boundaries
  (2011 has two "March" dates and no "February"). Each close falls within 4 days before the month it belongs to,
  so the rule is *period = month of (raw date + 4 days)*. Validated: exactly one close per month.
- **Three small year-end batches** (2011-12-28, 2012-12-27, 2013-12-28, under 40 rows each) contain offsetting
  revenue and expenditure entries of equal amount, with no net profit impact. They are assigned to December and
  flagged as `Year-end adjustment`.
- The **Forecast** scenario exists in `DimScenario` but has **no rows** → the 2027 forecast is built in Python.
- The budget covers **one year** and **fewer accounts and organizations** than actuals → variance must be like-for-like.
- `Amount` is stored as FLOAT in the source → converted to DECIMAL(19,2), the correct type for money.
- `SUM(Amount)` across all accounts is meaningless until account signs are applied through the `DimAccount` hierarchy.
- **Expenses are stored as positive amounts** (validated: all cost lines positive; Returns has 6 negative adjustment rows).
- GL content: Income Statement 35 accounts (Actual) / 28 (Budget), Balance Sheet 33 accounts (Actual only),
  Statistical 3 accounts (Actual only, potential budget drivers).
- **Budget scope is narrower than actuals:** no budget for Other Income and Expense or Taxes, and no budget for
  Europe (France, Germany) or Australia. Only the 5 US divisions and Canada are budgeted.
- Entities report in local currency (USD, CAD, EUR, AUD) and some are partly owned
  (Canada 75%, France 50%, Germany 25%, Australia 37.5% effective).

### First look: US entities P&L (USD)

| Year | Scenario | Net Sales | Gross Margin % | Operating Profit | Net Income |
|---|---|---|---|---|---|
| 2024 | Actual | 16.10M | 66.5% | 4.29M | 3.25M |
| 2024 | Budget | 17.79M | 66.6% | 5.58M | (no tax/other budget) |
| 2025 | Actual | 23.19M | 69.8% | 6.28M | 4.61M |
| 2026 | Actual | 25.33M | 69.1% | 6.16M | 4.75M |

US entities only: 2024 sales missed budget by about 9.5%; sales grew 44% in 2025 but only 9% in 2026, while operating
expenses grew 14% in 2026, so operating profit fell slightly despite higher sales.

### Group P&L in USD (all entities, after FX translation)

| Year | Scenario | Net Sales | Gross Margin % | Operating Profit | Net Income |
|---|---|---|---|---|---|
| 2024 | Actual | 19.97M | 66.2% | 5.50M | 4.08M |
| 2024 | Budget (US + Canada only) | 22.11M | 65.7% | 7.43M | n/a |
| 2025 | Actual | 31.57M | 69.9% | 8.95M | 6.44M |
| 2026 | Actual | 39.99M | 68.6% | 9.99M | 7.64M |

FY2024 Operating Profit missed budget by **1.92M**: United States −1.30M (no FX effect), Canada −0.63M
(FX effect only +1.2K, so the miss is operational).

### FY2024 budget vs. actual: key findings (`04_budget_vs_actual.sql`)

Scope: US divisions and Canada, down to Operating Profit, USD.

| | Actual | Budget | Variance | % |
|---|---|---|---|---|
| Net Sales | 19.97M | 22.11M | −2.14M | −9.7% |
| Cost of Sales | −6.75M | −7.58M | +0.83M | +11.0% |
| Gross Margin | 13.23M | 14.53M | −1.31M | |
| Operating Expenses | −7.73M | −7.11M | −0.62M | |
| **Operating Profit** | **5.50M** | **7.43M** | **−1.92M** | **−25.9%** |

1. **About two-thirds of the miss (−1.31M) is sales volume.** Gross Sales were 9.8% below budget. Cost of Sales came in
   lower with the lower volume, and **gross margin % actually beat budget (66.2% vs 65.7%)**, so pricing and product
   cost were not the problem. Volume was.
2. **About one-third (−0.62M) is operating-expense overspend**, led by **Labor (−0.44M, 8.1% over budget)**.
   **Canada's labor cost was 53% over budget** (0.98M vs 0.64M), the single largest cost driver.
3. **Every entity missed except Central Division** (on budget, −0.3%). Largest misses: Canada −0.63M,
   Southwest −0.50M, Northeast −0.30M.
4. **The miss built up steadily:** actual was below budget in 11 of 12 months (only July beat budget), so this is a
   structural shortfall, not a one-off event. January, July and December are loss months in both actual
   and budget, January being the deepest (−204K actual): seasonality, relevant for the forecast.
5. **FX impact was negligible** (+1.2K), because the Canadian dollar averaged almost exactly the budget rate.
6. **Unbudgeted spend:** "Other Travel Related" was never budgeted but was spent in all six entities (about 7.8K, immaterial).
7. **Europe started trading in January 2025 and Australia in 2026**, which explains why they have no 2024 budget
   (France and Germany: zero 2024 sales; Australia: zero sales until 2026).

### Three-year trends 2024–2026: key findings (`05_trend_analysis.sql`)

| Year | Net Sales | Growth | Gross Margin % | Opex % of Sales | Operating Margin % | Avg Headcount |
|---|---|---|---|---|---|---|
| 2024 | 19.97M | | 66.2% | 38.7% | 27.5% | 126 |
| 2025 | 31.57M | +58.0% | 69.9% | 41.6% | 28.3% | 185 |
| 2026 | 39.99M | +26.7% | 68.6% | 43.6% | 25.0% | 273 |

1. **Sales doubled in two years, but profit did not keep up.** Operating margin fell from 27.5% to 25.0%; in 2026 sales
   grew 26.7% but operating profit only 11.7%. Rolling 12-month operating profit has been flat at about 9.3–10.0M
   since mid-2026 while LTM sales kept rising.
2. **Labor is the cause.** Labor cost grew from 5.95M to 13.85M (52.6% a year vs. 41.5% for sales) and rose from
   29.8% to 34.6% of sales, which accounts for almost the entire 4.9-point rise in opex as a share of sales.
   **Headcount more than doubled (126 → 273, +117%) while sales doubled (+100%)**: sales per head fell from about
   159K to 146K, and cost per head rose about 7% (47K → 51K).
3. **2026 growth came mainly from new markets.** Of the 8.42M sales increase in 2026, **6.30M (75%) came from
   Europe and Australia**. Existing markets (US, Canada) slowed from +49.6% to **+7.1%**. New markets are already
   profitable (20.1% operating margin in 2026, up from 9.4%).
4. **Problem entities in existing markets:** Northeast (sales −22.8%, 3.8% operating margin), Southeast
   (operating loss, −2.2% margin), Canada and Central flat (−0.3%, −2.6%). Northwest is the growth star (+83.4%).
5. **Currency was a headwind:** at constant exchange rates 2026 growth would have been 29.3% instead of 26.7%
   (−1.57M FX impact).
6. **Strong quarterly seasonality:** the second month of each quarter is the peak (Feb 1.37, May 1.42, Aug 1.12,
   Nov 1.36 × an average month) and the first month the trough (Jan 0.72, Apr 0.73, Jul 0.56, Oct 0.75).
   July is the weakest month for profit: about −41K in 2024 and −83K in 2026, but a small profit (about +67K) in 2025.
   The forecast must model this.
7. **At least 8 of the 10 operating expense lines grew faster than sales** (CAGRs of 42–69% vs. 41.5% for sales),
   but Labor is the only one large enough to matter; the others shown are each under 2% of sales.
8. **Non-financial drivers available for planning:** Headcount, Square Footage and Units. Units need checking before
   use (they grew much faster than sales between 2024 and 2025).

## Data model (schema `fpa`)

Microsoft's original tables in `dbo` are never changed. All project objects live in the `fpa` schema.

| Object | Type | Grain / content |
|---|---|---|
| `fpa.PeriodMap` | table | One row per raw date → accounting month (+13-year shift) |
| `fpa.FactGL` | table | One row per GL posting: month, scenario, account, entity, department, amount (DECIMAL) |
| `fpa.DimAccount` | table | Chart of accounts: hierarchy levels, statement, P&L section and line, `SignToRoot` |
| `fpa.DimOrganization` | table | Entities: region, country, currency, ownership % and effective ownership % |
| `fpa.DimDepartment` | table | Departments |
| `fpa.DimMonth` | table | Months Jan 2024 – Dec 2027 (3 actual years + plan year) |
| `fpa.FxRateMonthly` | table | Monthly average and month-end exchange rates (USD per 1 unit of local currency) |
| `fpa.FxPlanningRate` | table | Locked rates: Budget 2024 (Dec 2023 month-end) and Plan 2027 (Dec 2026 month-end) |
| `fpa.vw_FactGL` | view | `FactGL` + signed amounts in local currency, USD, and USD at constant (budget) rates. Source for Power BI and Python |
| `fpa.vw_PLMonthly` | view | P&L by month, scenario, entity and P&L line (local, USD, constant FX). Input for Python and Excel |
| `fpa.Forecast2027`, `fpa.Forecast2027Annual`, `fpa.ForecastBacktest`, `fpa.ForecastModelScores` | tables | Written by Python: the 2027 statistical forecast, backtest and model scores |
| `fpa.Budget2027` | table | Loaded from Excel: the 2027 plan by entity, month and P&L line |
| `fpa.vw_PBI_FactPL` | view | **Power BI fact:** one P&L table for Actual, Budget 2024, Budget 2027 and Forecast 2027, in reported USD, constant currency and 2027 plan rates |
| `fpa.vw_PBI_FactHeadcount`, `fpa.vw_PBI_DimEntity` | views | Power BI headcount fact and entity dimension |
| `fpa.vw_BudgetVsActual` | view | FY2024 like-for-like budget vs. actual by month, entity, department, account: variance, FX effect, operational variance |

**Currency translation.** Entities report in local currency. Income statement amounts are translated at the monthly
average rate, balance sheet amounts at the month-end rate, and the budget at a locked budget rate. Actuals are also
restated at the budget rate (constant currency), which splits every budget variance into an **FX effect** and an
**operational variance**. The sample rates are synthetic and are used as given.

**Account signs.** Each account's operator (`+`, `-`, `~`) says how it rolls into its parent. Multiplying the
operators along the path to Net Income gives `SignToRoot` (+1 revenue, −1 costs, 0 statistical).
`SignedAmount = Amount × SignToRoot`, so every P&L subtotal (Gross Margin, Operating Profit, Net Income) is a plain sum.

## Project plan

| # | Part | Tools | Status |
|---|---|---|---|
| 0 | Setup and data exploration (`00_explore.sql`) | SQL | Done |
| 1 | Data model: clean GL fact table (`01_build_fact_gl.sql`), dimensions and P&L hierarchy (`02_build_dimensions.sql`), FX translation (`03_build_fx.sql`) | SQL | Done |
| 2 | Budget vs. actual FY2024, like-for-like, FX split (`04_budget_vs_actual.sql`) | SQL, Power BI | Done |
| 3 | Three-year trend analysis (`05_trend_analysis.sql`) | SQL, Power BI | Done |
| 4 | 2027 statistical forecast (`python/01_forecast_2027.py`) | Python | Done |
| 5 | 2027 driver-based budget and scenarios (`excel/Budget_2027.xlsx`) | Excel, Python | Done |
| 6 | Final report: actual vs. budget vs. forecast vs. plan (`06_powerbi_views.sql`, `powerbi/measures.dax`, `powerbi/FPA_Report.pbix`) | SQL, Power BI | Done |

## Folder structure

```
FPA_Portfolio/
├── README.md        Project overview (this file)
├── sql/             SQL scripts, numbered in run order
├── python/          Python scripts (connection test, 2027 forecast); charts in python/output/
├── excel/           Driver-based 2027 budget (Budget_2027.xlsx)
├── powerbi/         Power BI report (.pbix) and screenshots
└── docs/            Source lookup lists: accounts, entities, departments
```

## 2027 statistical forecast (Python)

`python/01_forecast_2027.py` builds a **statistical baseline**: what 2027 looks like if the business keeps behaving
as it did in 2024–2026. It is compared later with the driver-based plan built in Excel.

- **Data:** monthly actuals restated at the **2027 plan exchange rates**, so currency movements do not distort the
  trend and the forecast is directly comparable with the Excel budget.
- **Models for Net Sales:** seasonal naive with growth (benchmark), log-linear regression (log sales = trend + month
  effects, OLS), and ETS with damped trend and multiplicative seasonality.
- **Model selection by backtest:** train on 2024–2025, forecast 2026, score against actual 2026 (WAPE, MAPE,
  annual error, 80% interval coverage). The statistical model with the lowest WAPE is selected; the naive benchmark
  shows whether the models add value.
- **Uncertainty:** 80% and 95% prediction intervals per month, and for the full-year total by simulation.
- **Baseline P&L:** Cost of Sales and Operating Expenses at their 2026 ratios to sales.
- **Outputs:** SQL tables `fpa.Forecast2027`, `fpa.Forecast2027Annual`, `fpa.ForecastBacktest`,
  `fpa.ForecastModelScores`; charts in `python/output/`.
- **Limitation:** 36 months of history is short (three seasonal cycles) and includes new-market launches in 2025
  and 2026, which a single group-level model treats as part of the trend.

### Forecast results

**Backtest (train 2024–2025, forecast 2026):**

| Model | WAPE | Annual error | 80% interval coverage |
|---|---|---|---|
| Seasonal naive + growth (benchmark) | 25.5% | +24.7% | n/a |
| Log-linear regression | 35.1% | +35.1% | 75% |
| **ETS damped trend (selected)** | **18.3%** | **+3.7%** | **92%** |

The benchmark and the regression both assume growth continues at the same rate, so they carried 2025's +58% growth
(boosted by the European launch) into 2026 and over-forecast by 25–35%. Actual 2026 growth slowed to about 27%.
**ETS with a damped trend lets growth slow down**, which is what happened: it missed the 2026 total by only 3.7%.

**2027 statistical baseline (ETS, trained on all 36 months, USD at 2027 plan rates):**

| | 2026 Actual | 2027 Forecast |
|---|---|---|
| Net Sales | 40.62M | **50.84M (+25.2%)** |
| 80% interval (full year) | | 42.26M – 60.09M |
| 95% interval (full year) | | 38.21M – 65.97M |
| Cost of Sales (31.4% of sales) | | −15.95M |
| Operating Expenses (43.6% of sales) | | −22.17M |
| **Operating Profit** | | **12.72M (25.0% margin)** |

The wide interval is an honest result of only three years of history in a fast-changing business. The baseline
assumes cost ratios stay at 2026 levels; the Excel plan tests what happens if they do not.

![Backtest](python/output/forecast_backtest.png)
![2027 forecast](python/output/forecast_2027.png)

## 2027 driver-based budget (Excel)

`excel/Budget_2027.xlsx` is management's plan, built bottom-up from drivers. Every calculation is a live Excel
formula, so changing an assumption updates the whole plan.

- **Built by** `python/02_build_budget_workbook.py`, which pulls 2026 actuals by entity (USD at 2027 plan rates),
  the seasonality profile and the Python forecast from SQL, and writes the workbook with formulas.
- **Drivers:** Net Sales = 2026 full-year run-rate × (1 + growth); Cost of Sales and Other Opex = Net Sales × 2026
  ratio; **Labor = average headcount × cost per head**. Entities that traded only part of 2026 are annualised
  using the seasonal share of the months traded.
- **Default assumptions** (blue inputs, editable): existing markets +7% sales with a **hiring freeze**, new markets
  +35% sales with +15% headcount, so headcount grows slower than sales and labor productivity recovers.
- **Scenarios:** Worst / Base / Best switch from one cell and change sales growth, cost of sales ratio, wage
  inflation and other opex. `Scenario_Summary` shows all three side by side.
- **Plan vs. forecast:** compares the plan with the statistical forecast and its 80% interval, labelling the plan
  conservative, realistic or stretch.
- **Monthly phasing:** sales and cost of sales follow the seasonality profile; operating expenses are phased evenly.
- **Back into SQL:** after saving the workbook in Excel, `python/03_load_budget_to_sql.py` loads the monthly budget
  into `fpa.Budget2027` for Power BI, with reconciliation checks.

### Budget results (USD at 2027 plan rates)

| | 2026 Actual | Worst | **Base (loaded)** | Best | Python forecast |
|---|---|---|---|---|---|
| Net Sales | 40.62M | 41.82M | **45.88M** | 47.91M | 50.84M |
| Sales growth | | +3.0% | **+13.0%** | +18.0% | +25.2% |
| Operating Profit | 10.16M | 8.85M | **12.19M** | 14.03M | 12.72M |
| Operating margin | 25.0% | 21.2% | **26.6%** | 29.3% | 25.0% |
| Labor % of sales | 34.6% | 36.9% | **33.0%** | 31.3% | |

1. **The base plan is more cautious on sales but more profitable.** It plans 9.8% less sales than the statistical
   forecast (still inside the forecast's 80% interval, so realistic), yet operating profit is only 4.1% lower,
   because holding headcount flat lifts the operating margin from 25.0% to 26.6% and cuts labor from 34.6% to 33.0%
   of sales. Operating profit grows 20% on 13% sales growth.
2. **Southeast and Northeast are the productivity problem.** Together they employ **104 of 273 people (38%) but
   generate only 17% of sales**. Southeast has the largest headcount of any entity (64) and stays loss-making even
   in the base plan; sales per head is about 45K there vs. about 287K in Southwest. This points to a restructuring
   decision that growth assumptions alone cannot fix.
3. **The downside matters:** in the worst case (demand −10 pts, higher wage inflation and costs) operating profit
   falls to 8.85M, 13% below 2026, because the cost base does not shrink with sales.

## Power BI report (`powerbi/FPA_Report.pbix`)

Star schema with two facts (`FactPL`, `FactHeadcount`), two dimensions (`DimMonth`, `DimEntity`), four
relationships and 51 DAX measures. Model totals were checked against the SQL results before building any visuals.

| Page | Question it answers | Main message |
|---|---|---|
| 1. Executive Summary | How are we doing overall? | Sales doubled in two years, but operating margin fell from 27.5% to 25.0% |
| 2. Budget vs Actual | Why did 2024 miss its budget? | Operating profit missed by 1.92M: about two-thirds sales, one-third operating expenses |
| 3. Trends 2024-2026 | What is driving growth and cost? | New markets drive most of 2026 growth; labor rose from 29.8% to 34.6% of sales |
| 4. Entity Performance | Which entities need attention? | Southeast and Northeast have 38% of staff but 17% of sales |
| 5. 2027 Plan vs Forecast | Is the 2027 plan realistic? | Plan sales are 9.8% below the forecast but inside its 80% range, with a 26.6% margin |

A PDF copy is in `powerbi/FPA_Report.pdf`, for readers without Power BI.

![Executive Summary](powerbi/screenshots/1_executive_summary.png)
![Budget vs Actual](powerbi/screenshots/2_budget_vs_actual.png)
![Trends 2024-2026](powerbi/screenshots/3_trends.png)
![Entity Performance](powerbi/screenshots/4_entity_performance.png)
![2027 Plan vs Forecast](powerbi/screenshots/5_plan_vs_forecast.png)

**Known limitation:** the plan is phased by the average seasonality of 2024-2026. January 2024 was unusually weak,
so the January 2027 plan falls slightly below the forecast's 80% range, although the full year is inside it.

## How to reproduce

1. Install SQL Server 2025 Developer and SSMS 22.
2. Restore `AdventureWorksDW2025.bak`.
3. Run the scripts in `sql/` in number order.
4. Create the Python environment and install the libraries:
   `py -V:3.14 -m venv .venv`, then `.venv\Scripts\activate`, then `pip install -r requirements.txt`.
5. Run `python/00_test_connection.py`, then `python/01_forecast_2027.py`.
6. Run `python/02_build_budget_workbook.py`, open `excel/Budget_2027.xlsx` in Excel, choose the scenario, save,
   then run `python/03_load_budget_to_sql.py`.
7. Open the report in `powerbi/`.
