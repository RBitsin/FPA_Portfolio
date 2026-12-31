/* =====================================================================
   06_powerbi_views.sql
   Purpose : A small, clean star schema for Power BI.
               fpa.vw_PBI_FactPL         ONE P&L fact for every scenario:
                                         Actual, Budget 2024, Budget 2027,
                                         Forecast 2027
               fpa.vw_PBI_FactHeadcount  monthly headcount by entity
               fpa.vw_PBI_DimEntity      trading entities with segment
             Power BI also imports the table fpa.DimMonth.
   Run     : Run the WHOLE script (F5). Safe to re-run.
             Needs: scripts 01-05, python 01_forecast_2027.py and
             03_load_budget_to_sql.py (fpa.Forecast2027, fpa.Budget2027).
   Database: AdventureWorksDW2025
   ---------------------------------------------------------------------
   AMOUNT COLUMNS (all signed: revenue +, costs -)
     AmountUSD       reported USD: actuals at actual rates, Budget 2024 at
                     the 2024 budget rate, 2027 figures at plan rates
     AmountUSD_CC    constant currency (2024 budget rate), actuals and
                     Budget 2024 only: used for the FX split and FX-free growth
     AmountPlanRate  everything at 2027 plan rates: compares 2026 actuals
                     with the 2027 plan and forecast like-for-like
   InBudgetScope2024 = 1 marks the like-for-like FY2024 budget comparison
   (US and Canada, Net Sales to Operating Expenses), as in script 04.
   Column names MonthStart and OrganizationKey match the dimension tables,
   so Power BI detects the relationships automatically.
   ===================================================================== */

USE AdventureWorksDW2025;
GO

CREATE OR ALTER VIEW fpa.vw_PBI_FactPL AS
WITH BudgetEntities AS (
    SELECT DISTINCT OrganizationKey FROM fpa.FactGL WHERE ScenarioName = N'Budget'
),
Hist AS (    -- actuals 2024-2026 and Budget 2024, by entity and P&L line
    SELECT CAST(p.PeriodStart AS date)                                  AS MonthStart,
           CAST(CASE p.ScenarioName WHEN N'Budget' THEN N'Budget 2024'
                                    ELSE p.ScenarioName END AS nvarchar(30)) AS Scenario,
           CAST(p.OrganizationKey AS int)                               AS OrganizationKey,
           CAST(p.PLSection AS nvarchar(50))                            AS PLSection,
           CAST(p.PLLine AS nvarchar(100))                              AS PLLine,
           CAST(p.PLLineSort AS int)                                    AS PLLineSort,
           CAST(p.SignedAmountUSD AS decimal(19,2))                     AS AmountUSD,
           CAST(p.SignedAmountUSD_CC AS decimal(19,2))                  AS AmountUSD_CC,
           CAST(p.SignedAmountLocal * r.Rate AS decimal(19,2))          AS AmountPlanRate,
           CAST(CASE WHEN YEAR(p.PeriodStart) = 2024
                      AND p.PLSection IN (N'Net Sales', N'Cost of Sales', N'Operating Expenses')
                      AND p.OrganizationKey IN (SELECT OrganizationKey FROM BudgetEntities)
                     THEN 1 ELSE 0 END AS int)                          AS InBudgetScope2024,
           CAST(NULL AS decimal(19,2)) AS ForecastLo80,
           CAST(NULL AS decimal(19,2)) AS ForecastHi80,
           CAST(NULL AS decimal(19,2)) AS ForecastLo95,
           CAST(NULL AS decimal(19,2)) AS ForecastHi95
    FROM fpa.vw_PLMonthly p
    JOIN fpa.DimOrganization o ON o.OrganizationKey = p.OrganizationKey
    JOIN fpa.FxPlanningRate  r ON r.CurrencyKey = o.CurrencyKey AND r.RateType = 'Plan 2027'
),
PlanRows AS (    -- 2027 budget from Excel, by entity (already at plan rates)
    SELECT CAST(b.PeriodStart AS date)                        AS MonthStart,
           CAST(N'Budget 2027' AS nvarchar(30))               AS Scenario,
           CAST(b.OrganizationKey AS int)                     AS OrganizationKey,
           CAST(b.PLSection AS nvarchar(50))                  AS PLSection,
           CAST(b.PLLine AS nvarchar(100))                    AS PLLine,
           CAST(CASE CAST(b.PLLine AS nvarchar(100))
                    WHEN N'Net Sales'      THEN 10
                    WHEN N'Cost of Sales'  THEN 40
                    WHEN N'Labor Expenses' THEN 50
                    ELSE 125 END AS int)                      AS PLLineSort,
           CAST(b.Amount AS decimal(19,2))                    AS AmountUSD,
           CAST(NULL AS decimal(19,2))                        AS AmountUSD_CC,
           CAST(b.Amount AS decimal(19,2))                    AS AmountPlanRate,
           CAST(0 AS int)                                     AS InBudgetScope2024,
           CAST(NULL AS decimal(19,2))                        AS ForecastLo80,
           CAST(NULL AS decimal(19,2))                        AS ForecastHi80,
           CAST(NULL AS decimal(19,2))                        AS ForecastLo95,
           CAST(NULL AS decimal(19,2))                        AS ForecastHi95
    FROM fpa.Budget2027 b
),
ForecastRows AS (    -- 2027 statistical forecast, group level (no entity)
    SELECT CAST(f.PeriodStart AS date)                        AS MonthStart,
           CAST(N'Forecast 2027' AS nvarchar(30))             AS Scenario,
           CAST(NULL AS int)                                  AS OrganizationKey,
           CAST(f.PLSection AS nvarchar(50))                  AS PLSection,
           CAST(f.PLSection AS nvarchar(100))                 AS PLLine,
           CAST(CASE CAST(f.PLSection AS nvarchar(50))
                    WHEN N'Net Sales'     THEN 10
                    WHEN N'Cost of Sales' THEN 40
                    ELSE 50 END AS int)                       AS PLLineSort,
           CAST(f.Forecast AS decimal(19,2))                  AS AmountUSD,
           CAST(NULL AS decimal(19,2))                        AS AmountUSD_CC,
           CAST(f.Forecast AS decimal(19,2))                  AS AmountPlanRate,
           CAST(0 AS int)                                     AS InBudgetScope2024,
           CAST(f.Lo80 AS decimal(19,2))                      AS ForecastLo80,
           CAST(f.Hi80 AS decimal(19,2))                      AS ForecastHi80,
           CAST(f.Lo95 AS decimal(19,2))                      AS ForecastLo95,
           CAST(f.Hi95 AS decimal(19,2))                      AS ForecastHi95
    FROM fpa.Forecast2027 f
    WHERE CAST(f.PLSection AS nvarchar(50)) <> N'Operating Profit'   -- subtotal, done in DAX
),
AllRows AS (
    SELECT * FROM Hist
    UNION ALL SELECT * FROM PlanRows
    UNION ALL SELECT * FROM ForecastRows
)
SELECT MonthStart, Scenario, OrganizationKey,
       PLSection,
       CASE PLSection WHEN N'Net Sales'                THEN 1
                      WHEN N'Cost of Sales'            THEN 2
                      WHEN N'Operating Expenses'       THEN 3
                      WHEN N'Other Income and Expense' THEN 4
                      WHEN N'Taxes'                    THEN 5 END AS PLSectionSort,
       PLLine, PLLineSort,
       AmountUSD, AmountUSD_CC, AmountPlanRate, InBudgetScope2024,
       ForecastLo80, ForecastHi80, ForecastLo95, ForecastHi95
FROM AllRows;
GO


CREATE OR ALTER VIEW fpa.vw_PBI_FactHeadcount AS
SELECT v.PeriodStart                              AS MonthStart,
       CAST(v.OrganizationKey AS int)             AS OrganizationKey,
       CAST(SUM(v.AmountLocal) AS decimal(19,2))  AS Headcount
FROM fpa.vw_FactGL v
JOIN fpa.DimAccount a ON a.AccountKey = v.AccountKey
WHERE v.Statement = 'Statistical'
  AND a.AccountName = N'Headcount'
  AND v.ScenarioName = N'Actual'
GROUP BY v.PeriodStart, v.OrganizationKey;
GO


CREATE OR ALTER VIEW fpa.vw_PBI_DimEntity AS
WITH FirstSale AS (
    SELECT OrganizationKey, MIN(PeriodStart) AS FirstSalesMonth
    FROM fpa.vw_PLMonthly
    WHERE ScenarioName = N'Actual' AND PLSection = N'Net Sales' AND SignedAmountUSD <> 0
    GROUP BY OrganizationKey
)
SELECT CAST(o.OrganizationKey AS int)  AS OrganizationKey,
       o.Entity,
       o.Region,
       o.Country,
       o.CurrencyCode,
       o.EffectiveOwnershipPct,
       CASE WHEN fs.FirstSalesMonth <= '2024-01-01' THEN N'Existing markets'
            ELSE N'New markets' END     AS Segment,
       YEAR(fs.FirstSalesMonth)         AS LaunchYear
FROM fpa.DimOrganization o
JOIN FirstSale fs ON fs.OrganizationKey = o.OrganizationKey
WHERE o.IsLeaf = 1;
GO


/* =====================================================================
   CHECKS: Power BI should show exactly these numbers
   ===================================================================== */

/* CHECK Q. Totals by scenario and year (sum of all lines = Net Income for
   actuals, Operating Profit for budgets and forecast).
   Expect: Actual 2024 4,080,532.55 | 2025 6,443,849.86 | 2026 7,643,683.40
           Budget 2024 7,425,795.72
           Budget 2027 about 12,194,743 | Forecast 2027 about 12,716,989 */
SELECT 'CHECK Q - totals' AS CheckName,
       Scenario, YEAR(MonthStart) AS Yr,
       SUM(AmountUSD)      AS AmountUSD,
       SUM(AmountPlanRate) AS AmountPlanRate,
       COUNT(*)            AS Rows_
FROM fpa.vw_PBI_FactPL
GROUP BY Scenario, YEAR(MonthStart)
ORDER BY YEAR(MonthStart), Scenario;

/* CHECK R. FY2024 like-for-like scope matches script 04.
   Expect: Actual 5,501,078.46 | Budget 7,425,795.72 */
SELECT 'CHECK R - 2024 budget scope' AS CheckName,
       Scenario, SUM(AmountUSD) AS AmountUSD
FROM fpa.vw_PBI_FactPL
WHERE InBudgetScope2024 = 1
GROUP BY Scenario;

/* CHECK S. Dimensions: 9 trading entities, headcount months. */
SELECT 'CHECK S - entities' AS CheckName, * FROM fpa.vw_PBI_DimEntity ORDER BY OrganizationKey;
SELECT 'CHECK S - headcount' AS CheckName, YEAR(MonthStart) AS Yr,
       CAST(SUM(Headcount) / COUNT(DISTINCT MonthStart) AS decimal(9,1)) AS AvgHeadcount
FROM fpa.vw_PBI_FactHeadcount
GROUP BY YEAR(MonthStart) ORDER BY Yr;
