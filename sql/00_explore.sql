/* =====================================================================
   00_explore.sql
   Purpose : Profile FactFinance before designing the data model.
   Run     : Highlight ONE query and press F5 to run only that query.
   Database: AdventureWorksDW2025
   ===================================================================== */

USE AdventureWorksDW2025;
GO

/* ---------------------------------------------------------------------
   Q1. Scenario summary  (already run)
   Result: Actual = 71 accounts, 9 orgs, Dec-2010 -> Dec-2013
           Budget = 28 accounts, 6 orgs, Dec-2010 -> Nov-2011
   --------------------------------------------------------------------- */
SELECT s.ScenarioName,
       MIN(f.Date)                          AS FirstDate,
       MAX(f.Date)                          AS LastDate,
       COUNT(*)                             AS Rows_,
       COUNT(DISTINCT f.AccountKey)         AS Accounts,
       COUNT(DISTINCT f.OrganizationKey)    AS Organizations,
       COUNT(DISTINCT f.DepartmentGroupKey) AS Departments
FROM dbo.FactFinance f
JOIN dbo.DimScenario s ON f.ScenarioKey = s.ScenarioKey
GROUP BY s.ScenarioName;


/* ---------------------------------------------------------------------
   Q2. Period map
   Question: the raw Date column falls on the 28th/29th. Does a row dated
   2010-12-29 belong to December 2010 or to January 2011?
   Result: 39 distinct dates. DateKey = Date (no hidden second date).
   Dates drift around month boundaries: 2011 has two "March" dates
   (03-01, 03-31) and none in February -> calendar month is WRONG.
   Each close is within 4 days before its real month. Three small
   batches (<40 rows) appear around each 28th of December.
   --------------------------------------------------------------------- */
SELECT f.DateKey,
       CAST(f.Date AS date)                                   AS DateColumn,
       d.CalendarYear                                         AS DateKey_Year,
       d.EnglishMonthName                                     AS DateKey_Month,
       SUM(CASE WHEN s.ScenarioName = 'Actual' THEN 1 ELSE 0 END) AS ActualRows,
       SUM(CASE WHEN s.ScenarioName = 'Budget' THEN 1 ELSE 0 END) AS BudgetRows
FROM dbo.FactFinance f
JOIN dbo.DimScenario s ON f.ScenarioKey = s.ScenarioKey
LEFT JOIN dbo.DimDate d ON f.DateKey = d.DateKey
GROUP BY f.DateKey, CAST(f.Date AS date), d.CalendarYear, d.EnglishMonthName
ORDER BY f.DateKey;


/* ---------------------------------------------------------------------
   Q7. What is inside the small batches (dates with < 100 rows)?
   Result: 2011-12-28, 2012-12-27, 2013-12-28. Actual only.
   Revenue and Expenditures carry the SAME amount (9,735.30; 464.30;
   -1,551.20) and Liabilities are 0 -> offsetting year-end entries
   with no net profit impact. Treated as December adjustments.
   --------------------------------------------------------------------- */
SELECT CAST(f.Date AS date) AS DateColumn,
       s.ScenarioName,
       a.AccountType,
       COUNT(*)                     AS Rows_,
       COUNT(DISTINCT f.AccountKey) AS Accounts,
       SUM(f.Amount)                AS Amount
FROM dbo.FactFinance f
JOIN dbo.DimScenario s ON f.ScenarioKey = s.ScenarioKey
JOIN dbo.DimAccount  a ON f.AccountKey  = a.AccountKey
WHERE CAST(f.Date AS date) IN (
      SELECT CAST(Date AS date)
      FROM dbo.FactFinance
      GROUP BY CAST(Date AS date)
      HAVING COUNT(*) < 100)
GROUP BY CAST(f.Date AS date), s.ScenarioName, a.AccountType
ORDER BY DateColumn, a.AccountType;


/* ---------------------------------------------------------------------
   Q8. Exchange rates: coverage and direction
   Question: is AverageRate "foreign currency per 1 USD" or
   "USD per 1 unit of foreign currency"? The EUR row decides it:
   ~0.7-0.8 -> EUR per USD (divide to get USD)
   ~1.3     -> USD per EUR (multiply to get USD)
   --------------------------------------------------------------------- */
SELECT c.CurrencyAlternateKey        AS Currency,
       c.CurrencyName,
       CAST(MIN(r.Date) AS date)     AS FirstDate,
       CAST(MAX(r.Date) AS date)     AS LastDate,
       COUNT(*)                      AS Rows_,
       MIN(r.AverageRate)            AS MinAverageRate,
       MAX(r.AverageRate)            AS MaxAverageRate,
       AVG(r.AverageRate)            AS MeanAverageRate,
       AVG(r.EndOfDayRate)           AS MeanEndOfDayRate
FROM dbo.FactCurrencyRate r
JOIN dbo.DimCurrency c ON c.CurrencyKey = r.CurrencyKey
WHERE c.CurrencyAlternateKey IN (N'USD', N'CAD', N'EUR', N'AUD')
GROUP BY c.CurrencyAlternateKey, c.CurrencyName
ORDER BY c.CurrencyAlternateKey;


/* ---------------------------------------------------------------------
   Q3. Which accounts have a budget?
   Shows every account used in FactFinance, and whether it was budgeted.
   --------------------------------------------------------------------- */
SELECT a.AccountKey,
       a.AccountDescription,
       a.AccountType,
       a.Operator,
       SUM(CASE WHEN s.ScenarioName = 'Actual' THEN 1 ELSE 0 END) AS ActualRows,
       SUM(CASE WHEN s.ScenarioName = 'Budget' THEN 1 ELSE 0 END) AS BudgetRows
FROM dbo.FactFinance f
JOIN dbo.DimScenario s ON f.ScenarioKey = s.ScenarioKey
JOIN dbo.DimAccount  a ON f.AccountKey  = a.AccountKey
GROUP BY a.AccountKey, a.AccountDescription, a.AccountType, a.Operator
ORDER BY a.AccountKey;


/* ---------------------------------------------------------------------
   Q4. Chart of accounts hierarchy (parent-child)
   Operator '+' adds to the parent, '-' subtracts (e.g. expenses).
   --------------------------------------------------------------------- */
SELECT a.AccountKey,
       a.ParentAccountKey,
       p.AccountDescription AS ParentAccount,
       a.AccountDescription,
       a.AccountType,
       a.Operator
FROM dbo.DimAccount a
LEFT JOIN dbo.DimAccount p ON a.ParentAccountKey = p.AccountKey
ORDER BY a.AccountKey;


/* ---------------------------------------------------------------------
   Q5. Organizations (legal entities) and their currencies
   --------------------------------------------------------------------- */
SELECT o.OrganizationKey,
       o.ParentOrganizationKey,
       p.OrganizationName AS ParentOrganization,
       o.OrganizationName,
       o.PercentageOfOwnership,
       c.CurrencyName
FROM dbo.DimOrganization o
LEFT JOIN dbo.DimOrganization p ON o.ParentOrganizationKey = p.OrganizationKey
LEFT JOIN dbo.DimCurrency     c ON o.CurrencyKey = c.CurrencyKey
ORDER BY o.OrganizationKey;


/* ---------------------------------------------------------------------
   Q6. Department groups
   --------------------------------------------------------------------- */
SELECT g.DepartmentGroupKey,
       g.ParentDepartmentGroupKey,
       g.DepartmentGroupName
FROM dbo.DimDepartmentGroup g
ORDER BY g.DepartmentGroupKey;
