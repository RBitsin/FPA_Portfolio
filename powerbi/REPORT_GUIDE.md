# Power BI report build guide (FPA_Report.pbix)

Model: `FactPL`, `FactHeadcount` (facts) → `DimMonth`, `DimEntity` (dimensions), `_Measures` (51 measures from
`measures.dax`). All measures are self-contained: for example `[Plan Net Sales]` only has values in 2027 and
`[BvA Variance]` only in 2024, so most visuals need no extra filters.

---

## B0. One-time setup (formats and sort order)

**Number formats** (Model view → Data pane → expand `_Measures`; Ctrl+click several measures to format them together
in the Properties pane → Formatting):

| Measures | Format |
|---|---|
| All measures with **%** in the name (type `%` in the Data pane search box, then select them all) | Percentage, 1 decimal |
| `Avg Headcount` | Decimal number, 0 decimals |
| All other measures | Currency ($), 0 decimals, thousands separator on |

**Sort order** (Table view → click the column → Column tools → Sort by column):

| Column | Sort by |
|---|---|
| `DimMonth[MonthShort]` | `MonthNumber` |
| `FactPL[PLLine]` | `PLLineSort` |
| `FactPL[PLSection]` | `PLSectionSort` |

**Theme:** View → Themes → pick one clean theme and keep it for all pages.

---

## Page 1. Executive summary

**Story:** sales doubled in two years but profit did not keep up; labor is the cause; the 2027 plan fixes productivity.

| Visual | Fields |
|---|---|
| Text box (title) | "Adventure Works FP&A: 2024–2027" |
| 5 × Card | `[BvA Variance]` (FY2024 vs budget) · `[Plan Net Sales]` · `[Plan Operating Profit]` · `[Plan Operating Margin %]` · `[Forecast Net Sales]` |
| Table | Rows `DimMonth[Year]`; values `[Net Sales]`, `[Net Sales YoY %]`, `[Gross Margin %]`, `[Operating Profit]`, `[Operating Margin %]`, `[Labor % of Sales]`, `[Avg Headcount]`. Visual filter: `DimMonth[PeriodType]` = Actual period |
| Line and clustered column chart | X `DimMonth[Year]` (Actual period); columns `[Net Sales]`; line `[Operating Margin %]` |
| Text box (key insights) | 3 bullets from the README findings |

## Page 2. Budget vs actual FY2024

**Story:** Operating Profit missed by 1.92M (−25.9%): two-thirds sales volume, one-third labor overspend; FX negligible.

| Visual | Fields |
|---|---|
| Waterfall chart | Category `FactPL[PLLine]`; Y `[BvA Variance]` |
| Matrix | Rows `FactPL[PLSection]` → `FactPL[PLLine]`; values `[BvA Actual]`, `[BvA Budget]`, `[BvA Variance]`, `[BvA Variance %]`, `[BvA FX Effect]`, `[BvA Operational Variance]` |
| Clustered bar chart | Y `DimEntity[Entity]`; X `[BvA Variance]` |
| Line chart | X `DimMonth[MonthShort]`; Y `[BvA Actual]`, `[BvA Budget]`; visual filter `DimMonth[Year]` = 2024 |

## Page 3. Trends 2024–2026

**Story:** fast growth that is slowing, rising labor share, growth shifting to new markets, quarterly seasonality.

Page filter: `DimMonth[PeriodType]` = Actual period.

| Visual | Fields |
|---|---|
| Line chart | X `DimMonth[MonthStart]` (not the date hierarchy); Y `[LTM Net Sales]`, `[LTM Operating Profit]` |
| Clustered column chart | X `DimMonth[Year]`; Y `[Labor % of Sales]`, `[Opex % of Sales]` |
| Stacked column chart | X `DimMonth[Year]`; Y `[Net Sales]`; Legend `DimEntity[Segment]` |
| Clustered column chart (seasonality) | X `DimMonth[MonthShort]`; Y `[Net Sales]`; Legend `DimMonth[Year]` |

## Page 4. Entity performance

**Story:** Southeast and Northeast hold 38% of headcount but 17% of sales; Northwest and new markets drive growth.

| Visual | Fields |
|---|---|
| Slicer | `DimMonth[Year]` (single select, default 2026; filter PeriodType = Actual period) |
| Table | `DimEntity[Entity]`, `DimEntity[Segment]`, `[Net Sales]`, `[Net Sales YoY %]`, `[Operating Margin %]`, `[Avg Headcount]`, `[Sales per Head]` |
| Scatter chart | X `[Avg Headcount]`; Y `[Net Sales]`; Values `DimEntity[Entity]`; category labels on |
| Clustered bar chart | Y `DimEntity[Entity]`; X `[Sales per Head]` |

## Page 5. 2027 plan vs forecast

**Story:** the plan is cautious on sales (+13% vs +25% forecast, inside the 80% range) but more profitable.

Page filter: `DimMonth[Year]` = 2027.

| Visual | Fields |
|---|---|
| 4 × Card | `[Plan Sales Growth %]`, `[Forecast Sales Growth %]`, `[Plan vs Forecast %]`, `[Plan Operating Margin %]` |
| Line chart | X `DimMonth[MonthShort]`; Y `[Plan Net Sales]`, `[Forecast Net Sales]`, `[Forecast 80% Low]`, `[Forecast 80% High]` (format the two bounds as dashed grey lines) |
| Clustered bar chart | Y `DimEntity[Entity]`; X `[Net Sales PY @ Plan Rate]` (2026), `[Plan Net Sales]` (2027) |
| Table | `DimEntity[Entity]`, `[Plan Net Sales]`, `[Plan Sales Growth %]`, `[Plan Operating Profit]`, `[Plan Operating Margin %]` |

---

## Finishing

- Add the same small title text box and page name on every page.
- File → Save. Export screenshots of each page to `powerbi/screenshots/` for the README and GitHub.
