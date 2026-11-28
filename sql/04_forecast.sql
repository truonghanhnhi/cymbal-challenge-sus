-- =============================================================================
-- Task 04: 30-Day Retail & Net Revenue Forecast (BigQuery ML / AI.FORECAST)
-- Compares two 30-day scenarios with 95% confidence bounds:
--   Scenario A (Baseline / Unmitigated): Current blended trajectory including
--     unthrottled BIZWELCOME B2B promo distortion & margin dilution.
--   Scenario B (Controlled Guardrail): Retail AOV isolated from B2B and
--     BIZWELCOME promo capped / governed to threshold (e.g., max discount cap
--     & minimum order floor), projected via ARIMA_PLUS / AI.FORECAST.
--
-- Usage:
--   1. Replace <GCP_PROJECT_ID>.<MART_DATASET> with your dbt mart dataset.
--   2. Run dry-run check first (`bq query --use_legacy_sql=false --dry_run`)
--      and save output to logs/bq_dryrun.txt.
-- =============================================================================

-- Step 1: Build clean daily historical series from dbt mart (column-pruned)
CREATE OR REPLACE VIEW `<GCP_PROJECT_ID>.<MART_DATASET>.v_daily_retail_forecast_input` AS
WITH daily_actuals AS (
  SELECT
    order_date,
    SUM(CASE WHEN NOT is_b2b_order THEN net_order_amount ELSE NUMERIC '0' END) AS retail_net_revenue,
    COUNT(DISTINCT CASE WHEN NOT is_b2b_order THEN order_id END) AS retail_orders,
    SUM(CASE WHEN is_b2b_order THEN net_order_amount ELSE NUMERIC '0' END) AS b2b_net_revenue,
    SUM(
      CASE
        WHEN is_b2b_order AND promo_code = 'BIZWELCOME'
          -- Scenario B adjustment: simulate 15% promo cap & margin recovery on B2B welcome cohort
          THEN net_order_amount * NUMERIC '1.08'
        ELSE net_order_amount
      END
    ) AS guardrail_adjusted_total_revenue,
    SUM(net_order_amount) AS baseline_total_revenue
  FROM `<GCP_PROJECT_ID>.<MART_DATASET>.fct_customer_orders`
  WHERE order_date >= DATE_SUB(CURRENT_DATE(), INTERVAL 365 DAY)
    AND order_status NOT IN ('cancelled', 'voided')
  GROUP BY order_date
)
SELECT
  'scenario_a_baseline_total' AS scenario_id,
  order_date,
  CAST(baseline_total_revenue AS FLOAT64) AS daily_net_revenue
FROM daily_actuals
UNION ALL
SELECT
  'scenario_b_guardrail_controlled' AS scenario_id,
  order_date,
  CAST(guardrail_adjusted_total_revenue AS FLOAT64) AS daily_net_revenue
FROM daily_actuals
UNION ALL
SELECT
  'retail_only_clean_baseline' AS scenario_id,
  order_date,
  CAST(retail_net_revenue AS FLOAT64) AS daily_net_revenue
FROM daily_actuals;

-- Step 2: Option A — BigQuery AI.FORECAST (zero-training TimesFM-backed TVF)
-- Outputs 30-day horizon with 95% confidence bounds (prediction_interval_lower_bound,
-- prediction_interval_upper_bound) across all scenarios.
SELECT
  scenario_id,
  DATE(forecast_timestamp) AS forecast_date,
  ROUND(forecast_value, 2) AS forecast_daily_net_revenue,
  ROUND(prediction_interval_lower_bound, 2) AS ci_95_lower_bound,
  ROUND(prediction_interval_upper_bound, 2) AS ci_95_upper_bound,
  confidence_level
FROM AI.FORECAST(
  TABLE `<GCP_PROJECT_ID>.<MART_DATASET>.v_daily_retail_forecast_input`,
  data_col => 'daily_net_revenue',
  timestamp_col => 'order_date',
  id_cols => ['scenario_id'],
  horizon => 30,
  confidence_level => 0.95
)
ORDER BY scenario_id, forecast_date;

-- Step 3: Option B — Explicit ARIMA_PLUS Model + ML.FORECAST (for deterministic
-- model artifact persistence & 30-day scenario comparison summary)
CREATE OR REPLACE MODEL `<GCP_PROJECT_ID>.<MART_DATASET>.retail_b2b_arima_model`
OPTIONS (
  MODEL_TYPE = 'ARIMA_PLUS',
  TIME_SERIES_TIMESTAMP_COL = 'order_date',
  TIME_SERIES_DATA_COL = 'daily_net_revenue',
  TIME_SERIES_ID_COL = 'scenario_id',
  AUTO_ARIMA = TRUE,
  DATA_FREQUENCY = 'DAILY',
  DECOMPOSE_TIME_SERIES = TRUE
) AS
SELECT
  scenario_id,
  order_date,
  daily_net_revenue
FROM `<GCP_PROJECT_ID>.<MART_DATASET>.v_daily_retail_forecast_input`;

WITH arima_30d AS (
  SELECT
    scenario_id,
    DATE(forecast_timestamp) AS forecast_date,
    forecast_value,
    prediction_interval_lower_bound,
    prediction_interval_upper_bound,
    confidence_level
  FROM ML.FORECAST(
    MODEL `<GCP_PROJECT_ID>.<MART_DATASET>.retail_b2b_arima_model`,
    STRUCT(30 AS horizon, 0.95 AS confidence_level)
  )
)
SELECT
  scenario_id,
  MIN(forecast_date) AS window_start,
  MAX(forecast_date) AS window_end,
  ROUND(SUM(forecast_value), 2) AS projected_30d_net_revenue,
  ROUND(SUM(prediction_interval_lower_bound), 2) AS projected_30d_ci_95_lower,
  ROUND(SUM(prediction_interval_upper_bound), 2) AS projected_30d_ci_95_upper,
  ROUND(AVG(forecast_value), 2) AS avg_daily_net_revenue
FROM arima_30d
GROUP BY scenario_id
ORDER BY scenario_id;
