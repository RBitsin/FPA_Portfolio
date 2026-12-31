/* =====================================================================
   05_trend_analysis.sql
   Purpose : Three-year trend analysis of ACTUALS, Jan 2024 - Dec 2026.
               fpa.vw_PLMonthly   P&L by month x scenario x entity x line
                                  (input for Python, Excel and Power BI)
             followed by the analysis queries that answer
             "How has the business developed, and what drives it?"
   Run     : Run the WHOLE script (F5). Safe to re-run.
             Run order: 01 -> 02 -> 03 -> 04 -> 05.
   Database: AdventureWorksDW2025
   ---------------------------------------------------------------------
   SQL TECHNIQUES USED
   LAG()                      previous year's value for YoY growth
   SUM() OVER (PARTITION BY)  share of a total within each year
   SUM() OVER (ROWS 11 PRECEDING)  rolling last-twelve-months (LTM)
   AVG() OVER (PARTITION BY)  seasonal index (month vs. average month)
   RANK() OVER                league table
   POWER()                    compound annual growth rate (CAGR)
   ===================================================================== */

USE AdventureWorksDW2025;
GO


/* ---------------------------------------------------------------------
   STEP 1. fpa.vw_PLMonthly
   Income statement only, aggregated to P&L line level. Much smaller
   than the GL and easy to load into Python or Excel.
   --------------------------------------------------------------------- */
CREATE OR ALTER VIEW fpa.vw_PLMonthly AS
SELECT v.PeriodStart,
       v.ScenarioName,
       v.OrganizationKey,
       a.PLSection,
       a.PLLine,
       a.PLLineSort,
       SUM(v.SignedAmountLocal)  AS SignedAmountLocal,
       SUM(v.SignedAmountUSD)    AS SignedAmountUSD,
       SUM(v.SignedAmountUSD_CC) AS SignedAmountUSD_CC
FROM fpa.vw_FactGL v
JOIN fpa.DimAccount a ON a.AccountKey = v.AccountKey
WHERE v.Statement = 'Income Statement'
GROUP BY v.PeriodStart, v.ScenarioName, v.OrganizationKey,
         a.PLSection, a.PLLine, a.PLLineSort;
GO


/* CHECK P. The new view loses nothing.
   Expect: Difference = 0.00 for Actual and Budget. */
SELECT 'CHECK P - reconciliation' AS CheckName,
       g.ScenarioName,
       g.GLTotal,
       p.PLTotal,
       p.PLTotal - g.GLTotal AS Difference
FROM (SELECT ScenarioName, SUM(SignedAmountUSD) AS GLTotal
      FROM fpa.vw_FactGL WHERE Statement = 'Income Statement'
      GROUP BY ScenarioName) g
JOIN (SELECT ScenarioName, SUM(SignedAmountUSD) AS PLTotal
      FROM fpa.vw_PLMonthly
      GROUP BY ScenarioName) p
  ON p.ScenarioName = g.ScenarioName;


/* =====================================================================
   A. Group P&L by year with year-on-year growth and margins (USD)
   ===================================================================== */
WITH Y AS (
    SELECT YEAR(PeriodStart) AS Yr,
           SUM(CASE WHEN PLSection = N'Net Sales' THEN SignedAmountUSD ELSE 0 END)                       AS NetSales,
           SUM(CASE WHEN PLSection IN (N'Net Sales', N'Cost of Sales') THEN SignedAmountUSD ELSE 0 END)  AS GrossMargin,
           SUM(CASE WHEN PLSection = N'Operating Expenses' THEN SignedAmountUSD ELSE 0 END)              AS OperatingExpenses,
           SUM(CASE WHEN PLSection IN (N'Net Sales', N'Cost of Sales', N'Operating Expenses')
                    THEN SignedAmountUSD ELSE 0 END)                                                     AS OperatingProfit,
           SUM(SignedAmountUSD)                                                                          AS NetIncome
    FROM fpa.vw_PLMonthly
    WHERE ScenarioName = N'Actual'
    GROUP BY YEAR(PeriodStart)
)
SELECT 'A - annual P&L' AS Analysis,
       Yr,
       NetSales,
       CAST(100.0 * (NetSales / NULLIF(LAG(NetSales) OVER (ORDER BY Yr), 0) - 1) AS decimal(9,1))  AS SalesGrowthPct,
       GrossMargin,
       CAST(100.0 * GrossMargin / NULLIF(NetSales, 0) AS decimal(9,1))                            AS GrossMarginPct,
       OperatingExpenses,
       CAST(100.0 * (OperatingExpenses / NULLIF(LAG(OperatingExpenses) OVER (ORDER BY Yr), 0) - 1)
            AS decimal(9,1))                                                                      AS OpexGrowthPct,
       CAST(100.0 * -OperatingExpenses / NULLIF(NetSales, 0) AS decimal(9,1))                     AS OpexPctOfSales,
       OperatingProfit,
       CAST(100.0 * OperatingProfit / NULLIF(NetSales, 0) AS decimal(9,1))                        AS OperatingMarginPct,
       CAST(100.0 * (OperatingProfit / NULLIF(LAG(OperatingProfit) OVER (ORDER BY Yr), 0) - 1)
            AS decimal(9,1))                                                                      AS OPGrowthPct,
       NetIncome,
       CAST(100.0 * NetIncome / NULLIF(NetSales, 0) AS decimal(9,1))                              AS NetMarginPct
FROM Y
ORDER BY Yr;


/* =====================================================================
   B. Existing markets vs. new markets
   "New" = entities whose first sales month is after January 2024.
   Decided from the data, not hard-coded.
   ===================================================================== */
WITH FirstSale AS (
    SELECT OrganizationKey, MIN(PeriodStart) AS FirstSalesMonth
    FROM fpa.vw_PLMonthly
    WHERE ScenarioName = N'Actual' AND PLSection = N'Net Sales' AND SignedAmountUSD <> 0
    GROUP BY OrganizationKey
),
Seg AS (
    SELECT OrganizationKey,
           CASE WHEN FirstSalesMonth <= '2024-01-01' THEN 'Existing markets (US, Canada)'
                ELSE 'New markets (Europe 2025, Australia 2026)' END AS Segment
    FROM FirstSale
)
SELECT 'B - existing vs new markets' AS Analysis,
       s.Segment,
       YEAR(p.PeriodStart) AS Yr,
       SUM(CASE WHEN p.PLSection = N'Net Sales' THEN p.SignedAmountUSD ELSE 0 END) AS NetSales,
       CAST(100.0 * SUM(CASE WHEN p.PLSection = N'Net Sales' THEN p.SignedAmountUSD ELSE 0 END)
            / NULLIF(SUM(SUM(CASE WHEN p.PLSection = N'Net Sales' THEN p.SignedAmountUSD ELSE 0 END))
                     OVER (PARTITION BY YEAR(p.PeriodStart)), 0) AS decimal(9,1))  AS ShareOfGroupSalesPct,
       SUM(CASE WHEN p.PLSection IN (N'Net Sales', N'Cost of Sales', N'Operating Expenses')
                THEN p.SignedAmountUSD ELSE 0 END)                                  AS OperatingProfit,
       CAST(100.0 * SUM(CASE WHEN p.PLSection IN (N'Net Sales', N'Cost of Sales', N'Operating Expenses')
                             THEN p.SignedAmountUSD ELSE 0 END)
            / NULLIF(SUM(CASE WHEN p.PLSection = N'Net Sales' THEN p.SignedAmountUSD ELSE 0 END), 0)
            AS decimal(9,1))                                                        AS OperatingMarginPct
FROM fpa.vw_PLMonthly p
JOIN Seg s ON s.OrganizationKey = p.OrganizationKey
WHERE p.ScenarioName = N'Actual'
GROUP BY s.Segment, YEAR(p.PeriodStart)
ORDER BY s.Segment, Yr;


/* =====================================================================
   C. Reported vs. constant-currency sales growth
   Constant currency = every year at the same rate (2024 budget rate),
   so the growth shown is pure business growth with FX removed.
   ===================================================================== */
WITH Y AS (
    SELECT YEAR(PeriodStart) AS Yr,
           SUM(SignedAmountUSD)    AS NetSalesReported,
           SUM(SignedAmountUSD_CC) AS NetSalesConstantFX
    FROM fpa.vw_PLMonthly
    WHERE ScenarioName = N'Actual' AND PLSection = N'Net Sales'
    GROUP BY YEAR(PeriodStart)
)
SELECT 'C - FX and sales growth' AS Analysis,
       Yr,
       NetSalesReported,
       NetSalesConstantFX,
       NetSalesReported - NetSalesConstantFX                                                   AS FXImpact,
       CAST(100.0 * (NetSalesReported   / NULLIF(LAG(NetSalesReported)   OVER (ORDER BY Yr), 0) - 1)
            AS decimal(9,1))                                                                   AS ReportedGrowthPct,
       CAST(100.0 * (NetSalesConstantFX / NULLIF(LAG(NetSalesConstantFX) OVER (ORDER BY Yr), 0) - 1)
            AS decimal(9,1))                                                                   AS ConstantFXGrowthPct
FROM Y
ORDER BY Yr;


/* =====================================================================
   D. Operating expense lines: which costs are growing fastest?
   Costs shown as positive numbers for readability.
   CAGR 2024-2026 = (Cost2026 / Cost2024)^(1/2) - 1
   ===================================================================== */
WITH Sales AS (
    SELECT SUM(CASE WHEN YEAR(PeriodStart) = 2024 THEN SignedAmountUSD ELSE 0 END) AS NS2024,
           SUM(CASE WHEN YEAR(PeriodStart) = 2026 THEN SignedAmountUSD ELSE 0 END) AS NS2026
    FROM fpa.vw_PLMonthly
    WHERE ScenarioName = N'Actual' AND PLSection = N'Net Sales'
),
Lines AS (
    SELECT PLLine,
           MIN(PLLineSort)                                                           AS SortKey,
           -SUM(CASE WHEN YEAR(PeriodStart) = 2024 THEN SignedAmountUSD ELSE 0 END)  AS Cost2024,
           -SUM(CASE WHEN YEAR(PeriodStart) = 2025 THEN SignedAmountUSD ELSE 0 END)  AS Cost2025,
           -SUM(CASE WHEN YEAR(PeriodStart) = 2026 THEN SignedAmountUSD ELSE 0 END)  AS Cost2026
    FROM fpa.vw_PLMonthly
    WHERE ScenarioName = N'Actual' AND PLSection = N'Operating Expenses'
    GROUP BY PLLine
)
SELECT 'D - opex lines' AS Analysis,
       l.PLLine,
       l.Cost2024,
       l.Cost2025,
       l.Cost2026,
       CAST(100.0 * (POWER(CAST(l.Cost2026 AS float) / NULLIF(CAST(l.Cost2024 AS float), 0), 0.5) - 1)
            AS decimal(9,1))                                          AS CAGR_2024_2026_Pct,
       CAST(100.0 * l.Cost2024 / NULLIF(s.NS2024, 0) AS decimal(9,2)) AS PctOfSales2024,
       CAST(100.0 * l.Cost2026 / NULLIF(s.NS2026, 0) AS decimal(9,2)) AS PctOfSales2026
FROM Lines l
CROSS JOIN Sales s
ORDER BY CAGR_2024_2026_Pct DESC;


/* =====================================================================
   E. Seasonality: each calendar month vs. the average month of its year
   Index 1.20 = month sells 20% more than an average month.
   Averaging the index over 3 years gives a seasonal profile that the
   forecast and the 2027 budget can use.
   ===================================================================== */
WITH M AS (
    SELECT PeriodStart,
           SUM(CASE WHEN PLSection = N'Net Sales' THEN SignedAmountUSD ELSE 0 END) AS NetSales,
           SUM(CASE WHEN PLSection IN (N'Net Sales', N'Cost of Sales', N'Operating Expenses')
                    THEN SignedAmountUSD ELSE 0 END)                               AS OperatingProfit
    FROM fpa.vw_PLMonthly
    WHERE ScenarioName = N'Actual'
    GROUP BY PeriodStart
),
Idx AS (
    SELECT MONTH(PeriodStart) AS MonthNumber,
           YEAR(PeriodStart)  AS Yr,
           OperatingProfit,
           NetSales / NULLIF(AVG(NetSales) OVER (PARTITION BY YEAR(PeriodStart)), 0) AS SeasonalIndex
    FROM M
)
SELECT 'E - seasonality' AS Analysis,
       MonthNumber,
       LEFT(DATENAME(MONTH, DATEFROMPARTS(2024, MonthNumber, 1)), 3)            AS [Month],
       CAST(AVG(SeasonalIndex) AS decimal(5,2))                                 AS AvgSeasonalIndex,
       CAST(MAX(CASE WHEN Yr = 2024 THEN SeasonalIndex END) AS decimal(5,2))    AS Index2024,
       CAST(MAX(CASE WHEN Yr = 2025 THEN SeasonalIndex END) AS decimal(5,2))    AS Index2025,
       CAST(MAX(CASE WHEN Yr = 2026 THEN SeasonalIndex END) AS decimal(5,2))    AS Index2026,
       CAST(AVG(OperatingProfit) AS decimal(19,0))                              AS AvgMonthlyOP
FROM Idx
GROUP BY MonthNumber
ORDER BY MonthNumber;


/* =====================================================================
   F. Entity league table: size, growth and profitability (USD)
   ===================================================================== */
WITH E AS (
    SELECT p.OrganizationKey,
           SUM(CASE WHEN YEAR(p.PeriodStart) = 2024 AND p.PLSection = N'Net Sales' THEN p.SignedAmountUSD ELSE 0 END) AS NS2024,
           SUM(CASE WHEN YEAR(p.PeriodStart) = 2025 AND p.PLSection = N'Net Sales' THEN p.SignedAmountUSD ELSE 0 END) AS NS2025,
           SUM(CASE WHEN YEAR(p.PeriodStart) = 2026 AND p.PLSection = N'Net Sales' THEN p.SignedAmountUSD ELSE 0 END) AS NS2026,
           SUM(CASE WHEN YEAR(p.PeriodStart) = 2026
                     AND p.PLSection IN (N'Net Sales', N'Cost of Sales', N'Operating Expenses')
                    THEN p.SignedAmountUSD ELSE 0 END)                                                              AS OP2026
    FROM fpa.vw_PLMonthly p
    WHERE p.ScenarioName = N'Actual'
    GROUP BY p.OrganizationKey
)
SELECT 'F - entity league 2026' AS Analysis,
       RANK() OVER (ORDER BY e.NS2026 DESC)                                  AS SalesRank2026,
       o.Region,
       o.Entity,
       e.NS2024,
       e.NS2025,
       e.NS2026,
       CAST(100.0 * (e.NS2026 / NULLIF(e.NS2025, 0) - 1) AS decimal(9,1))     AS Growth2026Pct,
       e.OP2026,
       CAST(100.0 * e.OP2026 / NULLIF(e.NS2026, 0) AS decimal(9,1))           AS OPMargin2026Pct
FROM E e
JOIN fpa.DimOrganization o ON o.OrganizationKey = e.OrganizationKey
ORDER BY SalesRank2026;


/* =====================================================================
   G. Rolling last-twelve-months (LTM): smooths seasonality so the
   underlying trend is visible month by month. First 11 months have no
   full 12-month window, so they are left empty.
   ===================================================================== */
WITH M AS (
    SELECT PeriodStart,
           SUM(CASE WHEN PLSection = N'Net Sales' THEN SignedAmountUSD ELSE 0 END) AS NetSales,
           SUM(CASE WHEN PLSection IN (N'Net Sales', N'Cost of Sales', N'Operating Expenses')
                    THEN SignedAmountUSD ELSE 0 END)                               AS OperatingProfit
    FROM fpa.vw_PLMonthly
    WHERE ScenarioName = N'Actual'
    GROUP BY PeriodStart
),
R AS (
    SELECT PeriodStart, NetSales, OperatingProfit,
           ROW_NUMBER() OVER (ORDER BY PeriodStart)                                          AS MonthNo,
           SUM(NetSales)        OVER (ORDER BY PeriodStart ROWS BETWEEN 11 PRECEDING AND CURRENT ROW) AS LTMNetSales,
           SUM(OperatingProfit) OVER (ORDER BY PeriodStart ROWS BETWEEN 11 PRECEDING AND CURRENT ROW) AS LTMOperatingProfit
    FROM M
)
SELECT 'G - LTM trend' AS Analysis,
       FORMAT(PeriodStart, 'yyyy-MM')                                             AS [Month],
       NetSales,
       OperatingProfit,
       CASE WHEN MonthNo >= 12 THEN LTMNetSales END                               AS LTMNetSales,
       CASE WHEN MonthNo >= 12 THEN LTMOperatingProfit END                        AS LTMOperatingProfit,
       CASE WHEN MonthNo >= 12
            THEN CAST(100.0 * LTMOperatingProfit / NULLIF(LTMNetSales, 0) AS decimal(9,1)) END AS LTMOPMarginPct
FROM R
ORDER BY PeriodStart;


/* =====================================================================
   H. Statistical accounts (non-financial drivers such as headcount or
   units). Which ones exist, and how do they move? Candidates for the
   driver-based 2027 budget in Excel.
   Balances (e.g. headcount): AvgPerMonth is the meaningful figure.
   Flow (e.g. units sold): YearTotal is the meaningful figure.
   ===================================================================== */
SELECT 'H - statistical accounts' AS Analysis,
       a.AccountName,
       a.AccountType,
       YEAR(v.PeriodStart)                                                    AS Yr,
       COUNT(DISTINCT v.OrganizationKey)                                      AS Entities,
       SUM(v.AmountLocal)                                                     AS YearTotal,
       CAST(SUM(v.AmountLocal) / COUNT(DISTINCT v.PeriodStart) AS decimal(19,2)) AS AvgPerMonth
FROM fpa.vw_FactGL v
JOIN fpa.DimAccount a ON a.AccountKey = v.AccountKey
WHERE v.Statement = 'Statistical'
  AND v.ScenarioName = N'Actual'
GROUP BY a.AccountName, a.AccountType, YEAR(v.PeriodStart)
ORDER BY a.AccountName, Yr;
