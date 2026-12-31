/* =====================================================================
   02_build_dimensions.sql
   Purpose : Build the dimension tables for the star schema and a view
             that gives every GL row a correctly SIGNED amount.
               fpa.DimAccount       chart of accounts, P&L lines, signs
               fpa.DimOrganization  entities, region, country, currency,
                                    ownership %
               fpa.DimDepartment    departments
               fpa.DimMonth         calendar Jan 2024 - Dec 2027
               fpa.vw_FactGL        FactGL + SignedAmount (first version;
                                    03_build_fx.sql replaces it with the
                                    full USD version)
   Run     : Run the WHOLE script (F5 with nothing highlighted).
             Safe to re-run. Run order: 01 -> 02 -> 03.
   Database: AdventureWorksDW2025
   ---------------------------------------------------------------------
   KEY IDEA: ACCOUNT SIGNS
   In dbo.DimAccount every account has an Operator that says how it
   rolls into its PARENT:  '+' adds, '-' subtracts, '~' is ignored
   (statistical accounts such as Headcount).
   Example: Salaries (+) -> Labor Expenses (+) -> Operating Expenses (-)
            -> Operating Profit (+) -> Net Income
   Multiplying the operators along the path gives the sign of the
   account relative to Net Income:  (+1)(+1)(-1)(+1) = -1.
   Expenses are stored as POSITIVE amounts, so
        SignedAmount = Amount * SignToRoot
   turns them negative, and every P&L subtotal becomes a simple SUM:
        Gross Margin     = SUM(SignedAmount) for Net Sales + Cost of Sales
        Operating Profit = ... + Operating Expenses
        Net Income       = SUM(SignedAmount) for the whole P&L
   ===================================================================== */

USE AdventureWorksDW2025;
GO


/* ---------------------------------------------------------------------
   STEP 1. fpa.DimAccount
   P&L report lines: finance teams keep a mapping from detailed GL
   accounts to the lines shown in management reports. Each line below is
   "anchored" on one account; every account underneath it inherits the
   line. Accounts ABOVE the anchors (Net Income, Operating Profit, Gross
   Margin, Net Sales, Operating Expenses, Other Income and Expense) are
   subtotals and are calculated, not mapped.
   --------------------------------------------------------------------- */
DROP TABLE IF EXISTS fpa.DimAccount;

WITH Lines AS (
    SELECT * FROM (VALUES
        ( 51, N'Gross Sales',                      10, N'Net Sales'),
        ( 53, N'Returns and Adjustments',          20, N'Net Sales'),
        ( 54, N'Discounts',                        30, N'Net Sales'),
        ( 55, N'Cost of Sales',                    40, N'Cost of Sales'),
        ( 59, N'Labor Expenses',                   50, N'Operating Expenses'),
        ( 63, N'Commissions',                      60, N'Operating Expenses'),
        ( 64, N'Travel Expenses',                  70, N'Operating Expenses'),
        ( 70, N'Marketing',                        80, N'Operating Expenses'),
        ( 73, N'Office Supplies',                  90, N'Operating Expenses'),
        ( 74, N'Professional Services',           100, N'Operating Expenses'),
        ( 75, N'Telephone and Utilities',         110, N'Operating Expenses'),
        ( 78, N'Other Expenses',                  120, N'Operating Expenses'),
        ( 79, N'Depreciation',                    130, N'Operating Expenses'),
        ( 87, N'Rent',                            140, N'Operating Expenses'),
        ( 89, N'Interest Income',                 150, N'Other Income and Expense'),
        ( 90, N'Interest Expense',                160, N'Other Income and Expense'),
        ( 91, N'Gain/Loss on Sale of Assets',     170, N'Other Income and Expense'),
        ( 92, N'Other Income',                    180, N'Other Income and Expense'),
        ( 93, N'Currency Exchange Gain/(Loss)',   190, N'Other Income and Expense'),
        ( 94, N'Taxes',                           200, N'Taxes')
    ) v (LineAccountKey, PLLine, PLLineSort, PLSection)
),
Acct AS (
    -- source accounts, tagged with their own line anchor (if they are one)
    SELECT a.AccountKey,
           a.ParentAccountKey,
           CAST(a.AccountDescription AS nvarchar(100)) AS AccountName,
           a.AccountType,
           LTRIM(RTRIM(a.Operator))                    AS Operator,
           l.LineAccountKey
    FROM dbo.DimAccount a
    LEFT JOIN Lines l ON l.LineAccountKey = a.AccountKey
),
Tree AS (
    -- Anchor member: the three roots (Balance Sheet, Net Income, Statistical Accounts)
    SELECT a.AccountKey,
           a.ParentAccountKey,
           a.AccountName,
           a.AccountType,
           a.Operator,
           1                                        AS Depth,
           CAST(a.AccountName AS nvarchar(500))     AS HierarchyPath,
           a.AccountName                            AS RootName,
           CAST(CASE WHEN a.AccountType = N'Statistical' THEN 0 ELSE 1 END AS int) AS SignToRoot,
           a.AccountName                            AS Level1,
           CAST(NULL AS nvarchar(100))              AS Level2,
           CAST(NULL AS nvarchar(100))              AS Level3,
           CAST(NULL AS nvarchar(100))              AS Level4,
           CAST(NULL AS nvarchar(100))              AS Level5,
           CAST(NULL AS nvarchar(100))              AS Level6,
           a.LineAccountKey
    FROM Acct a
    WHERE a.ParentAccountKey IS NULL

    UNION ALL

    -- Recursive member: walk down one level at a time
    SELECT c.AccountKey,
           c.ParentAccountKey,
           c.AccountName,
           c.AccountType,
           c.Operator,
           t.Depth + 1,
           CAST(t.HierarchyPath + N' > ' + c.AccountName AS nvarchar(500)),
           t.RootName,
           t.SignToRoot * CASE c.Operator WHEN '+' THEN 1 WHEN '-' THEN -1 ELSE 0 END,
           t.Level1,
           CASE WHEN t.Depth + 1 = 2 THEN c.AccountName ELSE t.Level2 END,
           CASE WHEN t.Depth + 1 = 3 THEN c.AccountName ELSE t.Level3 END,
           CASE WHEN t.Depth + 1 = 4 THEN c.AccountName ELSE t.Level4 END,
           CASE WHEN t.Depth + 1 = 5 THEN c.AccountName ELSE t.Level5 END,
           CASE WHEN t.Depth + 1 = 6 THEN c.AccountName ELSE t.Level6 END,
           COALESCE(t.LineAccountKey, c.LineAccountKey)   -- inherit the line from above
    FROM Acct c
    JOIN Tree t ON c.ParentAccountKey = t.AccountKey
)
SELECT t.AccountKey,
       t.AccountName,
       t.ParentAccountKey,
       CAST(p.AccountDescription AS nvarchar(100)) AS ParentAccountName,
       t.AccountType,
       t.Operator,
       CASE t.RootName
            WHEN N'Net Income'    THEN 'Income Statement'
            WHEN N'Balance Sheet' THEN 'Balance Sheet'
            ELSE 'Statistical'
       END                                          AS Statement,
       t.Depth                                      AS HierarchyLevel,
       t.HierarchyPath,
       -- ragged hierarchy filled down, so Power BI drill-downs have no blanks
       t.Level1,
       COALESCE(t.Level2, t.Level1)                                           AS Level2,
       COALESCE(t.Level3, t.Level2, t.Level1)                                 AS Level3,
       COALESCE(t.Level4, t.Level3, t.Level2, t.Level1)                       AS Level4,
       COALESCE(t.Level5, t.Level4, t.Level3, t.Level2, t.Level1)             AS Level5,
       COALESCE(t.Level6, t.Level5, t.Level4, t.Level3, t.Level2, t.Level1)   AS Level6,
       t.SignToRoot,
       l.PLSection,
       l.PLLine,
       l.PLLineSort,
       CASE WHEN EXISTS (SELECT 1 FROM dbo.DimAccount ch
                         WHERE ch.ParentAccountKey = t.AccountKey)
            THEN 0 ELSE 1 END                       AS IsLeaf
INTO fpa.DimAccount
FROM Tree t
LEFT JOIN Lines          l ON l.LineAccountKey = t.LineAccountKey
LEFT JOIN dbo.DimAccount p ON p.AccountKey     = t.ParentAccountKey;
GO


/* ---------------------------------------------------------------------
   STEP 2. fpa.DimOrganization
   Entities roll up: AdventureWorks Cycle > Region > Country > Division.
   PercentageOfOwnership is the parent's stake in the entity.
   EffectiveOwnership multiplies the stakes along the path
   (e.g. Australia 50% owned by Pacific Operations, which is 75% owned
   by the group -> 37.5% effective). Needed later for consolidation.
   NOTE: FactFinance amounts are in each entity's LOCAL currency.
         They are translated to USD in a later script (FX step).
   --------------------------------------------------------------------- */
DROP TABLE IF EXISTS fpa.DimOrganization;

WITH OrgTree AS (
    SELECT o.OrganizationKey,
           o.ParentOrganizationKey,
           CAST(o.OrganizationName AS nvarchar(100))           AS OrganizationName,
           o.CurrencyKey,
           CAST(o.PercentageOfOwnership AS decimal(9,4))       AS OwnershipPct,
           CAST(o.PercentageOfOwnership AS decimal(9,4))       AS EffectiveOwnershipPct,
           1                                                   AS Depth,
           CAST(o.OrganizationName AS nvarchar(100))           AS Level1,
           CAST(NULL AS nvarchar(100))                         AS Level2,
           CAST(NULL AS nvarchar(100))                         AS Level3,
           CAST(NULL AS nvarchar(100))                         AS Level4
    FROM dbo.DimOrganization o
    WHERE o.ParentOrganizationKey IS NULL

    UNION ALL

    SELECT c.OrganizationKey,
           c.ParentOrganizationKey,
           CAST(c.OrganizationName AS nvarchar(100)),
           c.CurrencyKey,
           CAST(c.PercentageOfOwnership AS decimal(9,4)),
           CAST(t.EffectiveOwnershipPct * CAST(c.PercentageOfOwnership AS decimal(9,4)) AS decimal(9,4)),
           t.Depth + 1,
           t.Level1,
           CASE WHEN t.Depth + 1 = 2 THEN CAST(c.OrganizationName AS nvarchar(100)) ELSE t.Level2 END,
           CASE WHEN t.Depth + 1 = 3 THEN CAST(c.OrganizationName AS nvarchar(100)) ELSE t.Level3 END,
           CASE WHEN t.Depth + 1 = 4 THEN CAST(c.OrganizationName AS nvarchar(100)) ELSE t.Level4 END
    FROM dbo.DimOrganization c
    JOIN OrgTree t ON c.ParentOrganizationKey = t.OrganizationKey
)
SELECT t.OrganizationKey,
       t.OrganizationName                                      AS Entity,
       t.ParentOrganizationKey,
       CAST(p.OrganizationName AS nvarchar(100))               AS ParentEntity,
       t.Depth                                                 AS HierarchyLevel,
       CASE t.Level2
            WHEN N'North America Operations' THEN N'North America'
            WHEN N'European Operations'      THEN N'Europe'
            WHEN N'Pacific Operations'       THEN N'Pacific'
            ELSE N'Group'
       END                                                     AS Region,
       CASE t.Level3
            WHEN N'USA Operations'    THEN N'United States'
            WHEN N'Canadian Division' THEN N'Canada'
            ELSE COALESCE(t.Level3, N'Group')
       END                                                     AS Country,
       t.CurrencyKey,
       cur.CurrencyAlternateKey                                AS CurrencyCode,
       cur.CurrencyName,
       t.OwnershipPct,
       t.EffectiveOwnershipPct,
       CASE WHEN EXISTS (SELECT 1 FROM dbo.DimOrganization ch
                         WHERE ch.ParentOrganizationKey = t.OrganizationKey)
            THEN 0 ELSE 1 END                                  AS IsLeaf
INTO fpa.DimOrganization
FROM OrgTree t
LEFT JOIN dbo.DimOrganization p   ON p.OrganizationKey = t.ParentOrganizationKey
LEFT JOIN dbo.DimCurrency     cur ON cur.CurrencyKey   = t.CurrencyKey;
GO


/* ---------------------------------------------------------------------
   STEP 3. fpa.DimDepartment
   --------------------------------------------------------------------- */
DROP TABLE IF EXISTS fpa.DimDepartment;

SELECT g.DepartmentGroupKey,
       CAST(g.DepartmentGroupName AS nvarchar(100)) AS Department,
       CAST(p.DepartmentGroupName AS nvarchar(100)) AS ParentDepartment
INTO fpa.DimDepartment
FROM dbo.DimDepartmentGroup g
LEFT JOIN dbo.DimDepartmentGroup p ON p.DepartmentGroupKey = g.ParentDepartmentGroupKey;
GO


/* ---------------------------------------------------------------------
   STEP 4. fpa.DimMonth  (Jan 2024 - Dec 2027: 3 years actual + plan year)
   Monthly grain matches the GL. Fiscal year = calendar year.
   --------------------------------------------------------------------- */
DROP TABLE IF EXISTS fpa.DimMonth;

WITH Months AS (
    SELECT CAST('2024-01-01' AS date) AS MonthStart
    UNION ALL
    SELECT DATEADD(MONTH, 1, MonthStart)
    FROM Months
    WHERE MonthStart < '2027-12-01'
)
SELECT MonthStart,
       EOMONTH(MonthStart)                               AS MonthEnd,
       YEAR(MonthStart)                                  AS [Year],
       DATEPART(QUARTER, MonthStart)                     AS QuarterNumber,
       CONCAT('Q', DATEPART(QUARTER, MonthStart))        AS [Quarter],
       MONTH(MonthStart)                                 AS MonthNumber,
       LEFT(DATENAME(MONTH, MonthStart), 3)              AS MonthShort,
       FORMAT(MonthStart, 'yyyy-MM')                     AS YearMonth,
       DATEDIFF(MONTH, '2024-01-01', MonthStart) + 1     AS MonthIndex,
       CASE WHEN MonthStart <= '2026-12-01'
            THEN 'Actual period' ELSE 'Plan period' END  AS PeriodType
INTO fpa.DimMonth
FROM Months
OPTION (MAXRECURSION 100);
GO


/* ---------------------------------------------------------------------
   STEP 5. fpa.vw_FactGL  -- the fact view Power BI and Python will read
   --------------------------------------------------------------------- */
CREATE OR ALTER VIEW fpa.vw_FactGL AS
SELECT f.FinanceKey,
       f.PeriodStart,
       f.ScenarioName,
       f.AccountKey,
       f.OrganizationKey,
       f.DepartmentGroupKey,
       f.Amount,                                              -- as stored (expenses positive)
       CAST(f.Amount * a.SignToRoot AS decimal(19,2)) AS SignedAmount,  -- P&L sign applied
       a.Statement,
       f.BatchType
FROM fpa.FactGL f
JOIN fpa.DimAccount a ON a.AccountKey = f.AccountKey;
GO


/* =====================================================================
   VALIDATION CHECKS
   ===================================================================== */

/* CHECK E. Every GL account exists in fpa.DimAccount, and every
   Income Statement account used in the GL has a P&L line.
   Expect: 0 rows. */
SELECT 'CHECK E - unmapped accounts' AS CheckName,
       f.AccountKey, a.AccountName, a.Statement, COUNT(*) AS Rows_
FROM fpa.FactGL f
LEFT JOIN fpa.DimAccount a ON a.AccountKey = f.AccountKey
WHERE a.AccountKey IS NULL
   OR (a.Statement = 'Income Statement' AND a.PLLine IS NULL)
GROUP BY f.AccountKey, a.AccountName, a.Statement;

/* CHECK F. What does the GL contain, by statement?
   Tells us how much is P&L vs balance sheet vs statistical (drivers). */
SELECT 'CHECK F - rows by statement' AS CheckName,
       a.Statement, f.ScenarioName,
       COUNT(DISTINCT f.AccountKey) AS Accounts,
       COUNT(*)                     AS Rows_
FROM fpa.FactGL f
JOIN fpa.DimAccount a ON a.AccountKey = f.AccountKey
GROUP BY a.Statement, f.ScenarioName
ORDER BY a.Statement, f.ScenarioName;

/* CHECK G. Are expenses stored as positive numbers?
   Expect: Cost of Sales and Operating Expenses mostly in PositiveRows.
   If they were mostly negative, the sign logic would need flipping. */
SELECT 'CHECK G - natural signs' AS CheckName,
       a.PLSection,
       a.PLLine,
       SUM(CASE WHEN f.Amount > 0 THEN 1 ELSE 0 END) AS PositiveRows,
       SUM(CASE WHEN f.Amount < 0 THEN 1 ELSE 0 END) AS NegativeRows,
       SUM(CASE WHEN f.Amount = 0 THEN 1 ELSE 0 END) AS ZeroRows
FROM fpa.FactGL f
JOIN fpa.DimAccount a ON a.AccountKey = f.AccountKey
WHERE a.Statement = 'Income Statement'
GROUP BY a.PLSection, a.PLLine
ORDER BY MIN(a.PLLineSort);

/* CHECK H. First P&L: United States entities only (all in USD, so the
   totals are meaningful before FX translation). By year and scenario.
   Expect: positive Net Sales, negative costs, Gross Margin % that looks
   like a real business. Budget covers fewer accounts, so it is NOT yet
   comparable with Actual - that is fixed in the variance script. */
WITH PL AS (
    SELECT m.[Year],
           v.ScenarioName,
           SUM(CASE WHEN a.PLSection = N'Net Sales'          THEN v.SignedAmount ELSE 0 END) AS NetSales,
           SUM(CASE WHEN a.PLSection = N'Cost of Sales'      THEN v.SignedAmount ELSE 0 END) AS CostOfSales,
           SUM(CASE WHEN a.PLSection = N'Operating Expenses' THEN v.SignedAmount ELSE 0 END) AS OperatingExpenses,
           SUM(CASE WHEN a.PLSection IN (N'Other Income and Expense', N'Taxes')
                    THEN v.SignedAmount ELSE 0 END)                                          AS OtherAndTaxes,
           SUM(v.SignedAmount)                                                               AS NetIncome
    FROM fpa.vw_FactGL v
    JOIN fpa.DimAccount      a ON a.AccountKey      = v.AccountKey
    JOIN fpa.DimOrganization o ON o.OrganizationKey = v.OrganizationKey
    JOIN fpa.DimMonth        m ON m.MonthStart      = v.PeriodStart
    WHERE v.Statement = 'Income Statement'
      AND o.Country   = N'United States'
    GROUP BY m.[Year], v.ScenarioName
)
SELECT 'CHECK H - USA P&L' AS CheckName,
       [Year], ScenarioName,
       NetSales,
       CostOfSales,
       NetSales + CostOfSales                                        AS GrossMargin,
       CAST(100.0 * (NetSales + CostOfSales) / NULLIF(NetSales, 0) AS decimal(5,1)) AS GrossMarginPct,
       OperatingExpenses,
       NetSales + CostOfSales + OperatingExpenses                    AS OperatingProfit,
       OtherAndTaxes,
       NetIncome
FROM PL
ORDER BY [Year], ScenarioName;

/* CHECK I. Entities used in the GL: currency and ownership.
   Expect: 9 entities with Actual rows, 6 with Budget rows. */
SELECT 'CHECK I - entities' AS CheckName,
       o.OrganizationKey, o.Entity, o.Region, o.Country, o.CurrencyCode,
       o.OwnershipPct, o.EffectiveOwnershipPct,
       SUM(CASE WHEN f.ScenarioName = N'Actual' THEN 1 ELSE 0 END) AS ActualRows,
       SUM(CASE WHEN f.ScenarioName = N'Budget' THEN 1 ELSE 0 END) AS BudgetRows
FROM fpa.FactGL f
JOIN fpa.DimOrganization o ON o.OrganizationKey = f.OrganizationKey
GROUP BY o.OrganizationKey, o.Entity, o.Region, o.Country, o.CurrencyCode,
         o.OwnershipPct, o.EffectiveOwnershipPct
ORDER BY o.OrganizationKey;
