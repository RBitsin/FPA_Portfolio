/* =====================================================================
   01_build_fact_gl.sql
   Purpose : Build a clean general-ledger fact table (fpa.FactGL) with
             one correct accounting period per row, shifted to 2024-2026.
   Run     : Run the WHOLE script (F5 with nothing highlighted).
             Safe to re-run: it drops and rebuilds its own tables.
   Database: AdventureWorksDW2025
   ---------------------------------------------------------------------
   WHY THIS SCRIPT EXISTS (findings from 00_explore.sql, Q2 and Q7)

   1. Raw FactFinance dates drift around month boundaries
      (e.g. 2010-12-29, 2011-01-29, 2011-03-01, 2011-03-31, 2011-05-01).
      Taking the calendar month of the raw date gives two Marches and
      no February in 2011, so that approach is wrong.
      Every monthly close date sits within 4 days BEFORE (or on) the
      first day of the month it belongs to. Adding 4 days and taking
      that month gives exactly one close per month, 12 per year.

   2. One small batch per year (2011-12-28, 2012-12-27, 2013-12-28),
      under 40 rows each, holds offsetting entries: revenue and
      expenditure of the SAME amount, liabilities of 0. They have no
      net profit impact. They are treated as year-end adjustments of
      December of that year and flagged with BatchType.

   3. Result: Actuals = 36 months (Jan 2011 - Dec 2013)
              Budget  = 12 months (Jan 2011 - Dec 2011)
      Shifted +13 years: Actuals Jan 2024 - Dec 2026, Budget FY2024.

   4. Amount is stored as FLOAT in the source (e.g. 464.300000000001).
      Money should never be FLOAT, so it is converted to DECIMAL(19,2).
   ===================================================================== */

USE AdventureWorksDW2025;
GO

/* ---------------------------------------------------------------------
   STEP 0. Create a schema to keep all project objects separate from
           Microsoft's original tables (dbo stays untouched).
   --------------------------------------------------------------------- */
IF SCHEMA_ID('fpa') IS NULL
    EXEC('CREATE SCHEMA fpa');
GO


/* ---------------------------------------------------------------------
   STEP 1. Period map: one row per distinct raw date.
           Decides which accounting month each raw date belongs to.
   --------------------------------------------------------------------- */
DROP TABLE IF EXISTS fpa.PeriodMap;

DECLARE @YearShift        int = 13;   -- 2011 -> 2024
DECLARE @SmallBatchLimit  int = 100;  -- monthly closes have 700+ rows

WITH DateBatches AS (
    SELECT CAST(f.Date AS date) AS OriginalDate,
           COUNT(*)             AS RowsInBatch
    FROM dbo.FactFinance f
    GROUP BY CAST(f.Date AS date)
)
SELECT b.OriginalDate,
       b.RowsInBatch,
       x.BatchType,
       x.OriginalPeriod,
       DATEADD(YEAR, @YearShift, x.OriginalPeriod) AS PeriodStart
INTO fpa.PeriodMap
FROM DateBatches b
CROSS APPLY (
    SELECT
        CASE WHEN b.RowsInBatch < @SmallBatchLimit
             THEN 'Year-end adjustment'
             ELSE 'Monthly close'
        END AS BatchType,
        CASE WHEN b.RowsInBatch < @SmallBatchLimit
             -- year-end adjustment -> December of the same year
             THEN DATEFROMPARTS(YEAR(b.OriginalDate), 12, 1)
             -- monthly close -> month of (raw date + 4 days)
             ELSE DATEFROMPARTS(YEAR (DATEADD(DAY, 4, b.OriginalDate)),
                                MONTH(DATEADD(DAY, 4, b.OriginalDate)), 1)
        END AS OriginalPeriod
) x;
GO


/* ---------------------------------------------------------------------
   STEP 2. Clean fact table.
   --------------------------------------------------------------------- */
DROP TABLE IF EXISTS fpa.FactGL;

CREATE TABLE fpa.FactGL (
    FinanceKey          int            NOT NULL PRIMARY KEY,  -- source row id
    PeriodStart         date           NOT NULL,  -- first day of the (shifted) month
    ScenarioKey         int            NOT NULL,
    ScenarioName        nvarchar(50)   NOT NULL,  -- Actual / Budget
    AccountKey          int            NOT NULL,
    OrganizationKey     int            NOT NULL,
    DepartmentGroupKey  int            NOT NULL,
    Amount              decimal(19,2)  NOT NULL,
    BatchType           varchar(20)    NOT NULL,  -- Monthly close / Year-end adjustment
    OriginalDate        date           NOT NULL,  -- raw date, for traceability
    OriginalPeriod      date           NOT NULL   -- period before the year shift
);

INSERT INTO fpa.FactGL (
    FinanceKey, PeriodStart, ScenarioKey, ScenarioName, AccountKey,
    OrganizationKey, DepartmentGroupKey, Amount, BatchType,
    OriginalDate, OriginalPeriod)
SELECT f.FinanceKey,
       p.PeriodStart,
       f.ScenarioKey,
       s.ScenarioName,
       f.AccountKey,
       f.OrganizationKey,
       f.DepartmentGroupKey,
       CAST(f.Amount AS decimal(19,2)),
       p.BatchType,
       p.OriginalDate,
       p.OriginalPeriod
FROM dbo.FactFinance f
JOIN fpa.PeriodMap   p ON CAST(f.Date AS date) = p.OriginalDate
JOIN dbo.DimScenario s ON f.ScenarioKey = s.ScenarioKey;
GO


/* =====================================================================
   VALIDATION CHECKS  -- every result is described with what to expect
   ===================================================================== */

/* CHECK A. Every month has exactly ONE monthly close.
   Expect: 0 rows. Any row returned means the period rule is wrong. */
SELECT 'CHECK A - months with <> 1 close' AS CheckName,
       PeriodStart, COUNT(*) AS MonthlyCloses
FROM fpa.PeriodMap
WHERE BatchType = 'Monthly close'
GROUP BY PeriodStart
HAVING COUNT(*) <> 1;

/* CHECK B. Periods covered per scenario.
   Expect: Actual 2024-01-01 -> 2026-12-01, 36 months
           Budget 2024-01-01 -> 2024-12-01, 12 months */
SELECT 'CHECK B - coverage' AS CheckName,
       ScenarioName,
       MIN(PeriodStart)            AS FirstPeriod,
       MAX(PeriodStart)            AS LastPeriod,
       COUNT(DISTINCT PeriodStart) AS Months
FROM fpa.FactGL
GROUP BY ScenarioName;

/* CHECK C. Reconciliation: no rows lost, amounts unchanged.
   Expect: SourceRows = NewRows, and AmountDifference within a few cents
           (only FLOAT -> DECIMAL rounding). */
SELECT 'CHECK C - reconciliation' AS CheckName,
       src.ScenarioName,
       src.SourceRows,
       new.NewRows,
       src.SourceAmount,
       new.NewAmount,
       new.NewAmount - src.SourceAmount AS AmountDifference
FROM (SELECT s.ScenarioName, COUNT(*) AS SourceRows,
             CAST(SUM(f.Amount) AS decimal(19,2)) AS SourceAmount
      FROM dbo.FactFinance f
      JOIN dbo.DimScenario s ON f.ScenarioKey = s.ScenarioKey
      GROUP BY s.ScenarioName) src
JOIN (SELECT ScenarioName, COUNT(*) AS NewRows, SUM(Amount) AS NewAmount
      FROM fpa.FactGL
      GROUP BY ScenarioName) new
  ON src.ScenarioName = new.ScenarioName;

/* CHECK D. The period map itself, for review (39 rows). */
SELECT 'CHECK D - period map' AS CheckName, *
FROM fpa.PeriodMap
ORDER BY OriginalDate;
