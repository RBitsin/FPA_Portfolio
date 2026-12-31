/* =====================================================================
   03_build_fx.sql
   Purpose : Translate every entity's local-currency amounts to USD and
             prepare constant-currency figures for FX variance analysis.
               fpa.FxRateMonthly   monthly average and month-end rates
               fpa.FxPlanningRate  locked budget (2024) and plan (2027) rates
               fpa.vw_FactGL       extended with USD columns
   Run     : Run the WHOLE script (F5). Safe to re-run.
             Run order: 01 -> 02 -> 03 (this script replaces the view
             created in 02 with the full USD version).
   Database: AdventureWorksDW2025
   ---------------------------------------------------------------------
   FINDINGS (00_explore.sql, Q8)
   - dbo.FactCurrencyRate holds DAILY rates, 2010-12-29 -> 2014-02-28,
     for USD, CAD, EUR, AUD (1,158 days each).
   - Rates are USD per 1 unit of foreign currency (mean AUD 0.55,
     CAD 0.65, EUR 0.93; USD = 1). The opposite reading would mean
     1 CAD = 1.54 USD, which has never happened. So:
          USD amount = local amount x rate
   - The rates are synthetic sample data (they resemble early-2000s
     market rates), so they are used as given, not as real 2024-26 FX.

   TRANSLATION RULES (standard practice, IAS 21 style)
   - Income statement : monthly AVERAGE rate
   - Balance sheet    : MONTH-END rate
   - Statistical      : not translated (headcount, units are not money)

   BUDGET vs ACTUAL AND FX
   - The budget is translated at a BUDGET RATE locked when the budget
     was approved: the month-end rate of December 2023.
   - Actuals are ALSO restated at that budget rate ("constant
     currency", column SignedAmountUSD_CC). This splits a variance:
        Total variance       = Actual @ actual rates - Budget
        FX effect            = Actual @ actual rates - Actual @ budget rate
        Operational variance = Actual @ budget rate  - Budget
   - A plan rate for 2027 (month-end December 2026) is stored for the
     Excel budget and the Python forecast.
   ===================================================================== */

USE AdventureWorksDW2025;
GO


/* ---------------------------------------------------------------------
   STEP 1. fpa.FxRateMonthly
   Daily rates -> one row per currency per month.
   Rates use their real calendar month (they are daily, so the 4-day
   close rule from script 01 does not apply), then the same +13 years.
   --------------------------------------------------------------------- */
DROP TABLE IF EXISTS fpa.FxRateMonthly;

DECLARE @YearShift int = 13;

WITH Daily AS (
    SELECT r.CurrencyKey,
           CAST(r.Date AS date)                              AS RateDate,
           DATEFROMPARTS(YEAR(r.Date), MONTH(r.Date), 1)     AS OriginalMonth,
           r.AverageRate,
           r.EndOfDayRate,
           ROW_NUMBER() OVER (PARTITION BY r.CurrencyKey, YEAR(r.Date), MONTH(r.Date)
                              ORDER BY r.Date DESC)          AS DayRankFromEnd
    FROM dbo.FactCurrencyRate r
    WHERE r.CurrencyKey IN (SELECT DISTINCT CurrencyKey FROM fpa.DimOrganization)
)
SELECT d.CurrencyKey,
       c.CurrencyAlternateKey                                       AS CurrencyCode,
       d.OriginalMonth,
       DATEADD(YEAR, @YearShift, d.OriginalMonth)                   AS PeriodStart,
       CAST(AVG(d.AverageRate) AS decimal(18,10))                   AS AvgRate,
       CAST(MAX(CASE WHEN d.DayRankFromEnd = 1 THEN d.EndOfDayRate END)
            AS decimal(18,10))                                      AS MonthEndRate,
       COUNT(*)                                                     AS DaysWithRates
INTO fpa.FxRateMonthly
FROM Daily d
JOIN dbo.DimCurrency c ON c.CurrencyKey = d.CurrencyKey
GROUP BY d.CurrencyKey, c.CurrencyAlternateKey, d.OriginalMonth;
GO


/* ---------------------------------------------------------------------
   STEP 2. fpa.FxPlanningRate
   Budget 2024 rate = month-end December 2023 (when the budget was set)
   Plan 2027 rate   = month-end December 2026 (today, budget season)
   --------------------------------------------------------------------- */
DROP TABLE IF EXISTS fpa.FxPlanningRate;

SELECT CurrencyKey,
       CurrencyCode,
       CAST('Budget 2024' AS varchar(20)) AS RateType,
       PeriodStart                        AS RateMonth,
       MonthEndRate                       AS Rate
INTO fpa.FxPlanningRate
FROM fpa.FxRateMonthly
WHERE PeriodStart = '2023-12-01'

UNION ALL

SELECT CurrencyKey,
       CurrencyCode,
       'Plan 2027',
       PeriodStart,
       MonthEndRate
FROM fpa.FxRateMonthly
WHERE PeriodStart = '2026-12-01';
GO


/* ---------------------------------------------------------------------
   STEP 3. fpa.vw_FactGL  (full version, replaces the one from script 02)
   Columns:
     AmountLocal         amount as stored, local currency, expenses positive
     SignedAmountLocal   P&L sign applied, local currency
     ReportingRate       rate used for SignedAmountUSD
     SignedAmountUSD     reporting value in USD
                         (Actual @ actual rates, Budget @ budget rate)
     SignedAmountUSD_CC  constant currency: every row @ 2024 budget rate
   For statistical accounts (headcount, units) use AmountLocal.
   --------------------------------------------------------------------- */
CREATE OR ALTER VIEW fpa.vw_FactGL AS
SELECT f.FinanceKey,
       f.PeriodStart,
       f.ScenarioName,
       f.AccountKey,
       f.OrganizationKey,
       f.DepartmentGroupKey,
       f.BatchType,
       a.Statement,
       o.CurrencyCode,
       f.Amount                                                      AS AmountLocal,
       CAST(f.Amount * a.SignToRoot AS decimal(19,2))                AS SignedAmountLocal,
       r.ReportingRate,
       CAST(f.Amount * a.SignToRoot * r.ReportingRate AS decimal(19,2)) AS SignedAmountUSD,
       CAST(f.Amount * a.SignToRoot * r.ConstantRate  AS decimal(19,2)) AS SignedAmountUSD_CC
FROM fpa.FactGL f
JOIN fpa.DimAccount      a ON a.AccountKey      = f.AccountKey
JOIN fpa.DimOrganization o ON o.OrganizationKey = f.OrganizationKey
LEFT JOIN fpa.FxRateMonthly  fx ON fx.CurrencyKey = o.CurrencyKey
                               AND fx.PeriodStart = f.PeriodStart
LEFT JOIN fpa.FxPlanningRate br ON br.CurrencyKey = o.CurrencyKey
                               AND br.RateType    = 'Budget 2024'
CROSS APPLY (
    SELECT
        CASE WHEN a.Statement    = 'Statistical'   THEN 1
             WHEN f.ScenarioName = N'Budget'       THEN br.Rate
             WHEN a.Statement    = 'Balance Sheet' THEN fx.MonthEndRate
             ELSE fx.AvgRate
        END AS ReportingRate,
        CASE WHEN a.Statement    = 'Statistical'   THEN 1
             ELSE br.Rate
        END AS ConstantRate
) r;
GO


/* =====================================================================
   VALIDATION CHECKS
   ===================================================================== */

/* CHECK J. Every GL row found an exchange rate.
   Expect: 0 rows. */
SELECT 'CHECK J - missing rates' AS CheckName,
       CurrencyCode, ScenarioName, Statement, COUNT(*) AS Rows_
FROM fpa.vw_FactGL
WHERE ReportingRate IS NULL OR SignedAmountUSD_CC IS NULL
GROUP BY CurrencyCode, ScenarioName, Statement;

/* CHECK K. Rates by year, plus the locked planning rates.
   Expect: USD = 1 everywhere; other rates in the 0.5 - 1.0 range. */
SELECT 'CHECK K - rates' AS CheckName,
       CurrencyCode,
       CAST(YEAR(PeriodStart) AS varchar(10))    AS Period,
       CAST(AVG(AvgRate) AS decimal(10,4))       AS Rate,
       'Average of monthly averages'             AS RateType
FROM fpa.FxRateMonthly
WHERE PeriodStart BETWEEN '2024-01-01' AND '2026-12-01'
GROUP BY CurrencyCode, YEAR(PeriodStart)
UNION ALL
SELECT 'CHECK K - rates', CurrencyCode, CONVERT(varchar(10), RateMonth, 23),
       CAST(Rate AS decimal(10,4)), RateType
FROM fpa.FxPlanningRate
ORDER BY CurrencyCode, Period;

/* CHECK L. GROUP P&L in USD: all 9 entities, by year and scenario.
   Expect: larger than the USA-only figures from CHECK H.
   Budget still excludes Europe, Australia, other income and taxes. */
WITH PL AS (
    SELECT YEAR(v.PeriodStart) AS [Year],
           v.ScenarioName,
           SUM(CASE WHEN a.PLSection = N'Net Sales'          THEN v.SignedAmountUSD ELSE 0 END) AS NetSales,
           SUM(CASE WHEN a.PLSection = N'Cost of Sales'      THEN v.SignedAmountUSD ELSE 0 END) AS CostOfSales,
           SUM(CASE WHEN a.PLSection = N'Operating Expenses' THEN v.SignedAmountUSD ELSE 0 END) AS OperatingExpenses,
           SUM(v.SignedAmountUSD)                                                               AS NetIncome
    FROM fpa.vw_FactGL v
    JOIN fpa.DimAccount a ON a.AccountKey = v.AccountKey
    WHERE v.Statement = 'Income Statement'
    GROUP BY YEAR(v.PeriodStart), v.ScenarioName
)
SELECT 'CHECK L - group P&L USD' AS CheckName,
       [Year], ScenarioName,
       NetSales,
       NetSales + CostOfSales                                                       AS GrossMargin,
       CAST(100.0 * (NetSales + CostOfSales) / NULLIF(NetSales, 0) AS decimal(5,1)) AS GrossMarginPct,
       OperatingExpenses,
       NetSales + CostOfSales + OperatingExpenses                                   AS OperatingProfit,
       NetIncome
FROM PL
ORDER BY [Year], ScenarioName;

/* CHECK M. Preview of the FX split: 2024 Operating Profit, budgeted
   countries only (United States, Canada).
   Expect: FX effect = 0 for the United States (USD has no FX);
           Total variance = FX effect + Operational variance.
   (Exact like-for-like account matching comes in the variance script.) */
WITH OP AS (
    SELECT o.Country,
           SUM(CASE WHEN v.ScenarioName = N'Actual' THEN v.SignedAmountUSD    ELSE 0 END) AS ActualUSD,
           SUM(CASE WHEN v.ScenarioName = N'Actual' THEN v.SignedAmountUSD_CC ELSE 0 END) AS ActualAtBudgetRate,
           SUM(CASE WHEN v.ScenarioName = N'Budget' THEN v.SignedAmountUSD    ELSE 0 END) AS BudgetUSD
    FROM fpa.vw_FactGL v
    JOIN fpa.DimAccount      a ON a.AccountKey      = v.AccountKey
    JOIN fpa.DimOrganization o ON o.OrganizationKey = v.OrganizationKey
    WHERE YEAR(v.PeriodStart) = 2024
      AND a.PLSection IN (N'Net Sales', N'Cost of Sales', N'Operating Expenses')
      AND o.Country   IN (N'United States', N'Canada')
    GROUP BY o.Country
)
SELECT 'CHECK M - 2024 OP variance split' AS CheckName,
       Country,
       ActualUSD,
       BudgetUSD,
       ActualUSD - BudgetUSD          AS TotalVariance,
       ActualUSD - ActualAtBudgetRate AS FXEffect,
       ActualAtBudgetRate - BudgetUSD AS OperationalVariance
FROM OP
ORDER BY Country DESC;
