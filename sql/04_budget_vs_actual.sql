/* =====================================================================
   04_budget_vs_actual.sql
   Purpose : FY2024 budget vs. actual, like-for-like, with FX split.
               fpa.vw_BudgetVsActual   variance view (month x entity x
                                       department x account)
             followed by the analysis queries that answer
             "How did we perform against budget, and why?"
   Run     : Run the WHOLE script (F5). Safe to re-run.
             Run order: 01 -> 02 -> 03 -> 04.
   Database: AdventureWorksDW2025
   ---------------------------------------------------------------------
   LIKE-FOR-LIKE SCOPE
   The budget does not cover everything the actuals cover, so comparing
   totals would be misleading. Scope rules:
   - Year      : FY2024 (the only budgeted year)
   - Entities  : only entities that HAVE a budget (5 US divisions and
                 Canada). Europe and Australia have no budget.
   - P&L lines : Net Sales, Cost of Sales, Operating Expenses, i.e. down
                 to OPERATING PROFIT. Other income/expense and taxes
                 were never budgeted.
   - Accounts  : inside that scope EVERY actual is kept, even if its
                 account had no budget. Unbudgeted spending is a real
                 overspend and must stay visible (query E lists it).

   SIGN CONVENTION
   Amounts are signed (revenue +, costs -), so
        Variance = Actual - Budget
   is POSITIVE = FAVOURABLE for every line:
     revenue above budget   ->  +  (good)
     costs below budget     ->  -cost is less negative -> + (good)
   No separate "is this a cost?" logic is needed.
   ===================================================================== */

USE AdventureWorksDW2025;
GO


/* ---------------------------------------------------------------------
   STEP 1. fpa.vw_BudgetVsActual
   One row per month x entity x department x account in scope.
   Actual-only and budget-only combinations both appear, because the
   rows are aggregated with conditional SUMs instead of a join.
   --------------------------------------------------------------------- */
CREATE OR ALTER VIEW fpa.vw_BudgetVsActual AS
WITH BudgetEntities AS (
    SELECT DISTINCT OrganizationKey
    FROM fpa.FactGL
    WHERE ScenarioName = N'Budget'
),
Agg AS (
    SELECT v.PeriodStart,
           v.OrganizationKey,
           v.DepartmentGroupKey,
           v.AccountKey,
           SUM(CASE WHEN v.ScenarioName = N'Actual' THEN v.SignedAmountUSD    ELSE 0 END) AS ActualUSD,
           SUM(CASE WHEN v.ScenarioName = N'Actual' THEN v.SignedAmountUSD_CC ELSE 0 END) AS ActualAtBudgetRate,
           SUM(CASE WHEN v.ScenarioName = N'Budget' THEN v.SignedAmountUSD    ELSE 0 END) AS BudgetUSD,
           SUM(CASE WHEN v.ScenarioName = N'Budget' THEN 1 ELSE 0 END)                    AS BudgetRows
    FROM fpa.vw_FactGL v
    JOIN fpa.DimAccount a ON a.AccountKey = v.AccountKey
    WHERE v.Statement = 'Income Statement'
      AND a.PLSection IN (N'Net Sales', N'Cost of Sales', N'Operating Expenses')
      AND v.PeriodStart BETWEEN '2024-01-01' AND '2024-12-01'
      AND v.OrganizationKey IN (SELECT OrganizationKey FROM BudgetEntities)
    GROUP BY v.PeriodStart, v.OrganizationKey, v.DepartmentGroupKey, v.AccountKey
)
SELECT PeriodStart,
       OrganizationKey,
       DepartmentGroupKey,
       AccountKey,
       ActualUSD,
       ActualAtBudgetRate,
       BudgetUSD,
       ActualUSD - BudgetUSD          AS TotalVariance,
       ActualUSD - ActualAtBudgetRate AS FXEffect,
       ActualAtBudgetRate - BudgetUSD AS OperationalVariance,
       BudgetRows
FROM Agg;
GO


/* =====================================================================
   ANALYSIS AND CHECKS
   ===================================================================== */

/* CHECK N. Reconciliation with script 03, CHECK M.
   Expect: Actual 5,501,078.46 | Budget 7,425,795.72 | Variance -1,924,717.26 */
SELECT 'CHECK N - reconciliation' AS CheckName,
       SUM(ActualUSD)           AS ActualUSD,
       SUM(BudgetUSD)           AS BudgetUSD,
       SUM(TotalVariance)       AS TotalVariance,
       SUM(FXEffect)            AS FXEffect,
       SUM(OperationalVariance) AS OperationalVariance
FROM fpa.vw_BudgetVsActual;


/* A. FY2024 P&L variance statement (US + Canada, USD)
   ROLLUP adds a subtotal per section and a grand total (= Operating
   Profit, because the scope is Net Sales + Cost of Sales + OpEx). */
SELECT 'A - P&L variance FY2024' AS Analysis,
       CASE WHEN GROUPING(a.PLSection) = 1 THEN N'OPERATING PROFIT'
            WHEN GROUPING(a.PLLine)    = 1 THEN N'Total ' + a.PLSection
            ELSE N'    ' + a.PLLine
       END                                                       AS Line,
       SUM(b.ActualUSD)                                          AS ActualUSD,
       SUM(b.BudgetUSD)                                          AS BudgetUSD,
       SUM(b.TotalVariance)                                      AS Variance,
       CAST(100.0 * SUM(b.TotalVariance) / NULLIF(ABS(SUM(b.BudgetUSD)), 0)
            AS decimal(9,1))                                     AS VariancePct,
       CASE WHEN SUM(b.TotalVariance) >= 0 THEN 'Favourable' ELSE 'Unfavourable' END AS Direction,
       SUM(b.FXEffect)                                           AS FXEffect,
       SUM(b.OperationalVariance)                                AS OperationalVariance
FROM fpa.vw_BudgetVsActual b
JOIN fpa.DimAccount a ON a.AccountKey = b.AccountKey
GROUP BY ROLLUP (a.PLSection, a.PLLine)
ORDER BY GROUPING(a.PLSection),
         CASE a.PLSection WHEN N'Net Sales'          THEN 1
                          WHEN N'Cost of Sales'      THEN 2
                          WHEN N'Operating Expenses' THEN 3 END,
         GROUPING(a.PLLine),
         MIN(a.PLLineSort);


/* B. Operating Profit variance by entity, with FX split */
SELECT 'B - variance by entity' AS Analysis,
       o.Country,
       o.Entity,
       SUM(b.ActualUSD)           AS ActualUSD,
       SUM(b.BudgetUSD)           AS BudgetUSD,
       SUM(b.TotalVariance)       AS Variance,
       CAST(100.0 * SUM(b.TotalVariance) / NULLIF(ABS(SUM(b.BudgetUSD)), 0)
            AS decimal(9,1))      AS VariancePct,
       SUM(b.FXEffect)            AS FXEffect,
       SUM(b.OperationalVariance) AS OperationalVariance
FROM fpa.vw_BudgetVsActual b
JOIN fpa.DimOrganization o ON o.OrganizationKey = b.OrganizationKey
GROUP BY o.Country, o.Entity
ORDER BY SUM(b.TotalVariance);


/* C. Month by month, with year-to-date (window functions)
   SUM() OVER (ORDER BY ...) gives a running total. */
WITH Monthly AS (
    SELECT PeriodStart,
           SUM(ActualUSD) AS ActualUSD,
           SUM(BudgetUSD) AS BudgetUSD
    FROM fpa.vw_BudgetVsActual
    GROUP BY PeriodStart
)
SELECT 'C - monthly OP and YTD' AS Analysis,
       FORMAT(PeriodStart, 'yyyy-MM')                                       AS [Month],
       ActualUSD,
       BudgetUSD,
       ActualUSD - BudgetUSD                                                AS Variance,
       SUM(ActualUSD) OVER (ORDER BY PeriodStart ROWS UNBOUNDED PRECEDING)  AS YTDActual,
       SUM(BudgetUSD) OVER (ORDER BY PeriodStart ROWS UNBOUNDED PRECEDING)  AS YTDBudget,
       SUM(ActualUSD - BudgetUSD) OVER (ORDER BY PeriodStart ROWS UNBOUNDED PRECEDING) AS YTDVariance
FROM Monthly
ORDER BY PeriodStart;


/* D. Top 10 variance drivers (entity x P&L line), ranked by size of
   operational variance (FX removed). RANK() is a window function. */
WITH Drivers AS (
    SELECT o.Entity,
           a.PLLine,
           SUM(b.ActualUSD)           AS ActualUSD,
           SUM(b.BudgetUSD)           AS BudgetUSD,
           SUM(b.OperationalVariance) AS OperationalVariance
    FROM fpa.vw_BudgetVsActual b
    JOIN fpa.DimOrganization o ON o.OrganizationKey = b.OrganizationKey
    JOIN fpa.DimAccount      a ON a.AccountKey      = b.AccountKey
    GROUP BY o.Entity, a.PLLine
),
Ranked AS (
    SELECT *,
           RANK() OVER (ORDER BY ABS(OperationalVariance) DESC) AS DriverRank
    FROM Drivers
)
SELECT 'D - top 10 drivers' AS Analysis,
       DriverRank, Entity, PLLine, ActualUSD, BudgetUSD, OperationalVariance,
       CASE WHEN OperationalVariance >= 0 THEN 'Favourable' ELSE 'Unfavourable' END AS Direction
FROM Ranked
WHERE DriverRank <= 10
ORDER BY DriverRank;


/* E. Unbudgeted spending: entity x account with actuals but no budget
   for the whole year. */
SELECT 'E - unbudgeted accounts' AS Analysis,
       o.Entity,
       a.AccountName,
       a.PLLine,
       SUM(b.ActualUSD) AS ActualUSD
FROM fpa.vw_BudgetVsActual b
JOIN fpa.DimOrganization o ON o.OrganizationKey = b.OrganizationKey
JOIN fpa.DimAccount      a ON a.AccountKey      = b.AccountKey
GROUP BY o.Entity, a.AccountName, a.PLLine
HAVING SUM(b.BudgetRows) = 0
   AND SUM(b.ActualUSD) <> 0
ORDER BY ABS(SUM(b.ActualUSD)) DESC;


/* CHECK O. When did each entity start trading?
   Net Sales (USD) by entity and year, all entities, actuals only.
   Hypothesis: Europe and Australia have no 2024 activity, which would
   explain why they have no budget. */
SELECT 'CHECK O - entity activity' AS CheckName,
       o.Region,
       o.Entity,
       SUM(CASE WHEN YEAR(v.PeriodStart) = 2024 THEN v.SignedAmountUSD ELSE 0 END) AS NetSales2024,
       SUM(CASE WHEN YEAR(v.PeriodStart) = 2025 THEN v.SignedAmountUSD ELSE 0 END) AS NetSales2025,
       SUM(CASE WHEN YEAR(v.PeriodStart) = 2026 THEN v.SignedAmountUSD ELSE 0 END) AS NetSales2026,
       FORMAT(MIN(CASE WHEN v.SignedAmountUSD <> 0 THEN v.PeriodStart END), 'yyyy-MM') AS FirstMonthWithSales
FROM fpa.vw_FactGL v
JOIN fpa.DimAccount      a ON a.AccountKey      = v.AccountKey
JOIN fpa.DimOrganization o ON o.OrganizationKey = v.OrganizationKey
WHERE v.ScenarioName = N'Actual'
  AND a.PLSection    = N'Net Sales'
GROUP BY o.Region, o.Entity, o.OrganizationKey
ORDER BY o.OrganizationKey;
