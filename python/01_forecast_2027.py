# %% [markdown]
# # 01_forecast_2027.py - Statistical baseline forecast for 2027
#
# **Question:** if the business keeps behaving the way it did in 2024-2026,
# what will 2027 look like? This "statistical baseline" is later compared with
# the driver-based 2027 budget built in Excel (management's plan).
#
# **Method**
# 1. Read monthly actuals 2024-2026 from SQL, restated at the **2027 plan
#    exchange rates**, so FX movements do not distort the trend and the
#    forecast is directly comparable with the Excel budget.
# 2. Forecast **Net Sales** with two statistical models, plus a naive benchmark:
#    - Seasonal naive with growth (benchmark): last year x last year's growth
#    - Log-linear regression: log(sales) = trend + month effects (OLS)
#    - ETS: exponential smoothing, damped trend, multiplicative seasonality
# 3. **Backtest:** train on 2024-2025, forecast 2026, compare with actual 2026.
#    The model with the lowest WAPE wins (the naive benchmark is only used to
#    show whether the statistical models add value).
# 4. Refit the winner on all 36 months and forecast 2027 with 80% and 95%
#    prediction intervals, monthly and for the full year (by simulation).
# 5. Derive a baseline P&L: Cost of Sales at the 2026 ratio to sales,
#    Operating Expenses at the 2026 ratio to sales, phased evenly.
# 6. Write results to SQL (schema fpa) and save charts to python/output/.
#
# Run: in the (.venv) Command Prompt
#      python E:\FPA_Portfolio\python\01_forecast_2027.py
# or open in VS Code and run cell by cell (each "# %%" is a cell).

# %% Imports and settings
from pathlib import Path

import matplotlib

matplotlib.use("Agg")  # save charts to files, no pop-up windows
import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
import statsmodels.api as sm
from statsmodels.tsa.exponential_smoothing.ets import ETSModel

OUTPUT_DIR = Path(__file__).resolve().parent / "output"
HORIZON = 12              # months to forecast
SEASON = 12               # monthly data, yearly seasonality
N_SIMULATIONS = 2000      # paths for full-year prediction intervals
RANDOM_SEED = 42
PLAN_YEAR = 2027

QUERY = """
SELECT p.PeriodStart,
       p.PLSection,
       SUM(p.SignedAmountLocal * r.Rate) AS AmountAtPlanRate
FROM fpa.vw_PLMonthly p
JOIN fpa.DimOrganization o ON o.OrganizationKey = p.OrganizationKey
JOIN fpa.FxPlanningRate  r ON r.CurrencyKey     = o.CurrencyKey
                          AND r.RateType        = 'Plan 2027'
WHERE p.ScenarioName = N'Actual'
  AND p.PLSection IN (N'Net Sales', N'Cost of Sales', N'Operating Expenses')
GROUP BY p.PeriodStart, p.PLSection
"""


# %% Data loading
def load_history(engine) -> pd.DataFrame:
    """Monthly actuals at 2027 plan rates, one column per P&L section."""
    df = pd.read_sql(QUERY, engine)
    df["AmountAtPlanRate"] = df["AmountAtPlanRate"].astype(float)
    df["PeriodStart"] = pd.to_datetime(df["PeriodStart"])
    wide = (df.pivot(index="PeriodStart", columns="PLSection", values="AmountAtPlanRate")
              .rename(columns={"Net Sales": "NetSales",
                               "Cost of Sales": "CostOfSales",
                               "Operating Expenses": "OperatingExpenses"})
              .sort_index()
              .asfreq("MS"))
    return wide


# %% Models
# Every model takes a monthly series y and returns:
#   frame : DataFrame indexed by month with Forecast, Lo80, Hi80, Lo95, Hi95
#   paths : array (N_SIMULATIONS x HORIZON) of simulated futures, or None
def future_index(y: pd.Series, h: int) -> pd.DatetimeIndex:
    return pd.date_range(y.index[-1] + pd.offsets.MonthBegin(1), periods=h, freq="MS")


def seasonal_naive_growth(y: pd.Series, h: int):
    """Benchmark: same month last year x growth of the last 12 months."""
    last12, prior12 = y.iloc[-12:], y.iloc[-24:-12]
    growth = last12.sum() / prior12.sum()
    values = np.resize(last12.values * growth, h)
    frame = pd.DataFrame({"Forecast": values}, index=future_index(y, h))
    for col in ("Lo80", "Hi80", "Lo95", "Hi95"):
        frame[col] = np.nan
    return frame, None


def _design(index: pd.DatetimeIndex, t: np.ndarray) -> pd.DataFrame:
    """Constant + linear trend + 11 month dummies (January is the base)."""
    month = pd.Categorical(index.month, categories=range(1, 13))
    dummies = pd.get_dummies(month, prefix="m", drop_first=True, dtype=float)
    dummies.index = index
    X = pd.concat([pd.Series(t, index=index, name="t"), dummies], axis=1)
    return sm.add_constant(X, has_constant="add")


def log_linear_regression(y: pd.Series, h: int):
    """OLS on log(sales): constant growth rate + fixed monthly seasonality.
    Point forecast = exp(predicted log) = median forecast."""
    t = np.arange(len(y))
    X = _design(y.index, t)
    fit = sm.OLS(np.log(y.values), X).fit()

    idx = future_index(y, h)
    Xf = _design(idx, np.arange(len(y), len(y) + h))
    pred80 = fit.get_prediction(Xf).summary_frame(alpha=0.20)
    pred95 = fit.get_prediction(Xf).summary_frame(alpha=0.05)
    frame = pd.DataFrame({
        "Forecast": np.exp(pred80["mean"].values),
        "Lo80": np.exp(pred80["obs_ci_lower"].values),
        "Hi80": np.exp(pred80["obs_ci_upper"].values),
        "Lo95": np.exp(pred95["obs_ci_lower"].values),
        "Hi95": np.exp(pred95["obs_ci_upper"].values),
    }, index=idx)

    # Simulated paths: parameter uncertainty + residual noise
    rng = np.random.default_rng(RANDOM_SEED)
    betas = rng.multivariate_normal(fit.params, fit.cov_params(), size=N_SIMULATIONS)
    noise = rng.normal(0.0, np.sqrt(fit.scale), size=(N_SIMULATIONS, h))
    paths = np.exp(betas @ Xf.values.T + noise)
    return frame, paths


def ets_damped(y: pd.Series, h: int):
    """ETS(M, Ad, M): multiplicative errors, damped additive trend,
    multiplicative seasonality. Intervals by simulation."""
    model = ETSModel(y, error="mul", trend="add", damped_trend=True,
                     seasonal="mul", seasonal_periods=SEASON,
                     initialization_method="heuristic")
    fit = model.fit(disp=False)
    # The seed argument is called "random_state" in statsmodels 0.14 and
    # "rng" in 0.15+; try the new name first, fall back to the old one.
    sim_args = dict(nsimulations=h, anchor="end", repetitions=N_SIMULATIONS)
    try:
        sims = fit.simulate(**sim_args, rng=np.random.default_rng(RANDOM_SEED))
    except TypeError:
        sims = fit.simulate(**sim_args, random_state=RANDOM_SEED)
    paths = np.asarray(sims).T  # (repetitions x h)
    idx = future_index(y, h)
    frame = pd.DataFrame({
        "Forecast": np.asarray(fit.forecast(h)),
        "Lo80": np.percentile(paths, 10, axis=0),
        "Hi80": np.percentile(paths, 90, axis=0),
        "Lo95": np.percentile(paths, 2.5, axis=0),
        "Hi95": np.percentile(paths, 97.5, axis=0),
    }, index=idx)
    return frame, paths


MODELS = {
    "Seasonal naive + growth (benchmark)": seasonal_naive_growth,
    "Log-linear regression": log_linear_regression,
    "ETS damped trend": ets_damped,
}
BENCHMARK = "Seasonal naive + growth (benchmark)"


# %% Backtest
def backtest(y: pd.Series):
    """Train on all but the last 12 months, forecast them, score each model."""
    train, test = y.iloc[:-HORIZON], y.iloc[-HORIZON:]
    scores, forecasts = [], []
    for name, model in MODELS.items():
        try:
            frame, _ = model(train, HORIZON)
        except Exception as exc:  # a model can fail on short data; record it
            print(f"  {name}: failed ({exc})")
            continue
        err = frame["Forecast"].values - test.values
        inside80 = ((test.values >= frame["Lo80"].values) &
                    (test.values <= frame["Hi80"].values))
        scores.append({
            "Model": name,
            "MAPE_Pct": 100 * np.mean(np.abs(err) / test.values),
            "WAPE_Pct": 100 * np.abs(err).sum() / test.values.sum(),
            "AnnualErrorPct": 100 * (frame["Forecast"].sum() / test.sum() - 1),
            "Coverage80_Pct": (100 * inside80.mean()
                               if frame["Lo80"].notna().all() else np.nan),
        })
        f = frame.copy()
        f["Model"], f["Actual"] = name, test.values
        forecasts.append(f)
    scores = pd.DataFrame(scores)
    candidates = scores[scores["Model"] != BENCHMARK]
    winner = candidates.loc[candidates["WAPE_Pct"].idxmin(), "Model"]
    scores["Selected"] = scores["Model"] == winner
    return scores, pd.concat(forecasts), winner


# %% Baseline P&L
def baseline_pl(history: pd.DataFrame, sales_fc: pd.DataFrame) -> pd.DataFrame:
    """Cost of Sales and Opex at their last-12-month ratio to Net Sales.
    Cost of Sales follows monthly sales (variable cost); Opex is phased
    evenly over the year (mostly salaries and rent, not seasonal)."""
    last12 = history.iloc[-12:]
    cos_ratio = last12["CostOfSales"].sum() / last12["NetSales"].sum()
    opex_ratio = last12["OperatingExpenses"].sum() / last12["NetSales"].sum()
    pl = pd.DataFrame(index=sales_fc.index)
    pl["NetSales"] = sales_fc["Forecast"]
    pl["CostOfSales"] = pl["NetSales"] * cos_ratio
    pl["OperatingExpenses"] = opex_ratio * pl["NetSales"].sum() / len(pl)
    pl["OperatingProfit"] = pl.sum(axis=1)
    return pl, cos_ratio, opex_ratio


# %% Charts
def save_charts(y, backtest_fc, scores, final_fc, winner):
    OUTPUT_DIR.mkdir(exist_ok=True)
    m = 1e6

    # Chart 1: backtest - each model's 2026 forecast vs. actual 2026
    fig, ax = plt.subplots(figsize=(11, 5))
    ax.plot(y.index, y / m, color="black", linewidth=2, label="Actual")
    for name, grp in backtest_fc.groupby("Model"):
        wape = scores.loc[scores["Model"] == name, "WAPE_Pct"].iloc[0]
        ax.plot(grp.index, grp["Forecast"] / m, linestyle="--",
                label=f"{name} (WAPE {wape:.1f}%)")
    ax.axvline(y.index[-HORIZON], color="grey", linewidth=0.8)
    ax.set_title("Backtest: models trained on 2024-2025, forecasting 2026")
    ax.set_ylabel("Net Sales, USD millions (2027 plan rates)")
    ax.legend(loc="upper left", fontsize=8)
    fig.tight_layout()
    fig.savefig(OUTPUT_DIR / "forecast_backtest.png", dpi=150)
    plt.close(fig)

    # Chart 2: history + 2027 forecast with prediction intervals
    fig, ax = plt.subplots(figsize=(11, 5))
    ax.plot(y.index, y / m, color="black", linewidth=2, label="Actual 2024-2026")
    ax.plot(final_fc.index, final_fc["Forecast"] / m, color="tab:blue",
            linewidth=2, label=f"Forecast 2027 ({winner})")
    ax.fill_between(final_fc.index, final_fc["Lo95"] / m, final_fc["Hi95"] / m,
                    color="tab:blue", alpha=0.15, label="95% interval")
    ax.fill_between(final_fc.index, final_fc["Lo80"] / m, final_fc["Hi80"] / m,
                    color="tab:blue", alpha=0.30, label="80% interval")
    ax.set_title("Net Sales: 2027 statistical baseline forecast")
    ax.set_ylabel("Net Sales, USD millions (2027 plan rates)")
    ax.legend(loc="upper left", fontsize=8)
    fig.tight_layout()
    fig.savefig(OUTPUT_DIR / "forecast_2027.png", dpi=150)
    plt.close(fig)


# %% Write results to SQL
def write_to_sql(engine, scores, backtest_fc, final_fc, pl, annual):
    def tidy(df):
        out = df.reset_index().rename(columns={"index": "PeriodStart"})
        out["PeriodStart"] = pd.to_datetime(out["PeriodStart"]).dt.date
        return out

    scores.to_sql("ForecastModelScores", engine, schema="fpa",
                  if_exists="replace", index=False)
    tidy(backtest_fc).to_sql("ForecastBacktest", engine, schema="fpa",
                             if_exists="replace", index=False)

    # Long format: one row per month x P&L line, intervals for Net Sales only
    lines = []
    for col, label in [("NetSales", "Net Sales"), ("CostOfSales", "Cost of Sales"),
                       ("OperatingExpenses", "Operating Expenses"),
                       ("OperatingProfit", "Operating Profit")]:
        part = pd.DataFrame({"PLSection": label, "Forecast": pl[col]}, index=pl.index)
        for c in ("Lo80", "Hi80", "Lo95", "Hi95"):
            part[c] = final_fc[c] if col == "NetSales" else np.nan
        lines.append(part)
    forecast = tidy(pd.concat(lines))
    forecast.insert(1, "Scenario", "Statistical forecast")
    forecast.to_sql("Forecast2027", engine, schema="fpa",
                    if_exists="replace", index=False)
    annual.to_sql("Forecast2027Annual", engine, schema="fpa",
                  if_exists="replace", index=False)


# %% Main
def run(history: pd.DataFrame, engine=None):
    y = history["NetSales"]
    print(f"History: {y.index[0]:%Y-%m} to {y.index[-1]:%Y-%m}, {len(y)} months")

    # 1. Backtest
    print("\n1. BACKTEST (train 2024-2025, test 2026)")
    scores, backtest_fc, winner = backtest(y)
    print(scores.round(2).to_string(index=False))
    bench = scores.loc[scores["Model"] == BENCHMARK, "WAPE_Pct"].iloc[0]
    best = scores.loc[scores["Selected"], "WAPE_Pct"].iloc[0]
    print(f"\nSelected model: {winner}")
    print(f"Skill vs. naive benchmark: WAPE {best:.1f}% vs {bench:.1f}% "
          f"({'better' if best < bench else 'NOT better'} than the benchmark)")

    # 2. Final forecast on all 36 months
    print(f"\n2. FORECAST {PLAN_YEAR} ({winner}, trained on all {len(y)} months)")
    final_fc, paths = MODELS[winner](y, HORIZON)
    annual_total = final_fc["Forecast"].sum()
    q = np.percentile(paths.sum(axis=1), [2.5, 10, 90, 97.5])
    last_year = y.iloc[-12:].sum()
    annual = pd.DataFrame([{
        "PlanYear": PLAN_YEAR, "Model": winner,
        "NetSales2026Actual": last_year, "NetSalesForecast": annual_total,
        "GrowthPct": 100 * (annual_total / last_year - 1),
        "Lo95": q[0], "Lo80": q[1], "Hi80": q[2], "Hi95": q[3],
    }])
    print(f"Net Sales 2026 actual   : {last_year:,.0f}")
    print(f"Net Sales 2027 forecast : {annual_total:,.0f} "
          f"({100 * (annual_total / last_year - 1):+.1f}%)")
    print(f"80% interval            : {q[1]:,.0f} to {q[2]:,.0f}")
    print(f"95% interval            : {q[0]:,.0f} to {q[3]:,.0f}")

    # 3. Baseline P&L
    pl, cos_ratio, opex_ratio = baseline_pl(history, final_fc)
    print(f"\n3. BASELINE P&L {PLAN_YEAR} (cost ratios from last 12 months: "
          f"COS {cos_ratio:.1%}, Opex {opex_ratio:.1%} of sales)")
    totals = pl.sum()
    for k in pl.columns:
        print(f"  {k:<18}: {totals[k]:>15,.0f}")
    print(f"  Operating margin  : {totals['OperatingProfit'] / totals['NetSales']:.1%}")

    # 4. Outputs
    save_charts(y, backtest_fc, scores, final_fc, winner)
    print(f"\nCharts saved to {OUTPUT_DIR}")
    if engine is not None:
        write_to_sql(engine, scores, backtest_fc, final_fc, pl, annual)
        print("Results written to SQL: fpa.Forecast2027, fpa.Forecast2027Annual, "
              "fpa.ForecastBacktest, fpa.ForecastModelScores")
    return scores, final_fc, pl, annual


if __name__ == "__main__":
    from db import get_engine

    engine = get_engine()
    run(load_history(engine), engine)
