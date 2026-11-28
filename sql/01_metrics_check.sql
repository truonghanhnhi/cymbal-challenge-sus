-- =============================================================================
-- Task 01: Cross-Source KPI & Reconciliation Query (BigQuery Standard SQL)
-- Reconciles BigQuery warehouse landing data against Cloud SQL (EXTERNAL_QUERY)
-- and GCS external table exports while enforcing strict BigQuery tuning:
--   1. No SELECT * (explicit column pruning)
--   2. Early partition filtering on order_date / order_timestamp
--   3. Deduplication prior to aggregation (prevents 1:N fan-out)
--   4. Explicit numerators & denominators for AOV, Net Revenue, B2B/B2C share, Promo Rate
--
-- Replace placeholders (<GCP_PROJECT_ID>, <RAW_DATASET>, <CLOUDSQL_CONNECTION_ID>)
-- before executing `bq query --use_legacy_sql=false --dry_run`.
-- =============================================================================

DECLARE lookback_start_date DATE DEFAULT DATE_SUB(CURRENT_DATE(), INTERVAL 90 DAY);
DECLARE lookback_end_date   DATE DEFAULT CURRENT_DATE();

WITH
  -- ---------------------------------------------------------------------------
  -- 1. BigQuery Raw Landing (partition-pruned & deduplicated)
  -- ---------------------------------------------------------------------------
  bq_orders_dedup AS (
    SELECT
      TRIM(CAST(order_id AS STRING)) AS order_id,
      TRIM(CAST(customer_id AS STRING)) AS customer_id,
      DATE(order_timestamp) AS order_date,
      LOWER(TRIM(COALESCE(order_status, 'unknown'))) AS order_status,
      LOWER(TRIM(COALESCE(order_channel, ''))) AS order_channel,
      LOWER(TRIM(COALESCE(customer_segment, ''))) AS customer_segment,
      NULLIF(UPPER(TRIM(promo_code)), '') AS promo_code,
      COALESCE(SAFE_CAST(gross_amount AS NUMERIC), NUMERIC '0') AS gross_amount,
      COALESCE(SAFE_CAST(discount_amount AS NUMERIC), NUMERIC '0') AS discount_amount,
      COALESCE(SAFE_CAST(net_amount AS NUMERIC), NUMERIC '0') AS net_amount,
      COALESCE(SAFE_CAST(is_b2b AS BOOL), FALSE) AS raw_is_b2b
    FROM `<GCP_PROJECT_ID>.<RAW_DATASET>.orders`
    WHERE DATE(order_timestamp) BETWEEN lookback_start_date AND lookback_end_date
      AND order_id IS NOT NULL
    QUALIFY ROW_NUMBER() OVER (
      PARTITION BY TRIM(CAST(order_id AS STRING))
      ORDER BY updated_at DESC
    ) = 1
  ),

  bq_orders_standardized AS (
    SELECT
      'BIGQUERY' AS source_system,
      order_id,
      order_date,
      promo_code,
      gross_amount,
      discount_amount,
      CASE
        WHEN net_amount > 0 THEN net_amount
        ELSE GREATEST(gross_amount - discount_amount, NUMERIC '0')
      END AS net_amount,
      (
        raw_is_b2b
        OR order_channel IN ('b2b', 'wholesale', 'enterprise')
        OR customer_segment IN ('b2b', 'wholesale')
        OR promo_code = 'BIZWELCOME'
      ) AS is_b2b_order
    FROM bq_orders_dedup
    WHERE order_status NOT IN ('cancelled', 'voided')
  ),

  -- ---------------------------------------------------------------------------
  -- 2. Cloud SQL Operational Source (predicate pushed down to OLTP engine)
  -- ---------------------------------------------------------------------------
  cloudsql_orders AS (
    SELECT
      'CLOUD_SQL' AS source_system,
      TRIM(CAST(order_id AS STRING)) AS order_id,
      DATE(order_timestamp) AS order_date,
      NULLIF(UPPER(TRIM(promo_code)), '') AS promo_code,
      COALESCE(SAFE_CAST(gross_amount AS NUMERIC), NUMERIC '0') AS gross_amount,
      COALESCE(SAFE_CAST(discount_amount AS NUMERIC), NUMERIC '0') AS discount_amount,
      GREATEST(
        COALESCE(SAFE_CAST(net_amount AS NUMERIC), SAFE_CAST(gross_amount AS NUMERIC) - SAFE_CAST(discount_amount AS NUMERIC)),
        NUMERIC '0'
      ) AS net_amount,
      (
        COALESCE(SAFE_CAST(is_b2b AS BOOL), FALSE)
        OR LOWER(TRIM(COALESCE(order_channel, ''))) IN ('b2b', 'wholesale', 'enterprise')
        OR LOWER(TRIM(COALESCE(customer_segment, ''))) IN ('b2b', 'wholesale')
        OR UPPER(TRIM(COALESCE(promo_code, ''))) = 'BIZWELCOME'
      ) AS is_b2b_order
    FROM EXTERNAL_QUERY(
      '<GCP_PROJECT_ID>.<REGION>.<CLOUDSQL_CONNECTION_ID>',
      '''
      SELECT
        order_id,
        order_timestamp,
        order_status,
        order_channel,
        customer_segment,
        promo_code,
        gross_amount,
        discount_amount,
        net_amount,
        is_b2b
      FROM orders
      WHERE order_timestamp >= CURRENT_DATE - INTERVAL '90 days'
        AND LOWER(COALESCE(order_status, 'unknown')) NOT IN ('cancelled', 'voided')
      '''
    )
    WHERE DATE(order_timestamp) BETWEEN lookback_start_date AND lookback_end_date
  ),

  -- ---------------------------------------------------------------------------
  -- 3. GCS External Table Source (column-pruned & partition-filtered)
  -- ---------------------------------------------------------------------------
  gcs_orders AS (
    SELECT
      'GCS' AS source_system,
      TRIM(CAST(order_id AS STRING)) AS order_id,
      DATE(order_timestamp) AS order_date,
      NULLIF(UPPER(TRIM(promo_code)), '') AS promo_code,
      COALESCE(SAFE_CAST(gross_amount AS NUMERIC), NUMERIC '0') AS gross_amount,
      COALESCE(SAFE_CAST(discount_amount AS NUMERIC), NUMERIC '0') AS discount_amount,
      GREATEST(
        COALESCE(SAFE_CAST(net_amount AS NUMERIC), SAFE_CAST(gross_amount AS NUMERIC) - SAFE_CAST(discount_amount AS NUMERIC)),
        NUMERIC '0'
      ) AS net_amount,
      (
        COALESCE(SAFE_CAST(is_b2b AS BOOL), FALSE)
        OR LOWER(TRIM(COALESCE(order_channel, ''))) IN ('b2b', 'wholesale', 'enterprise')
        OR LOWER(TRIM(COALESCE(customer_segment, ''))) IN ('b2b', 'wholesale')
        OR UPPER(TRIM(COALESCE(promo_code, ''))) = 'BIZWELCOME'
      ) AS is_b2b_order
    FROM `<GCP_PROJECT_ID>.<RAW_DATASET>.gcs_orders_external`
    WHERE DATE(order_timestamp) BETWEEN lookback_start_date AND lookback_end_date
      AND LOWER(TRIM(COALESCE(order_status, 'unknown'))) NOT IN ('cancelled', 'voided')
      AND order_id IS NOT NULL
    QUALIFY ROW_NUMBER() OVER (
      PARTITION BY TRIM(CAST(order_id AS STRING))
      ORDER BY order_timestamp DESC
    ) = 1
  ),

  -- ---------------------------------------------------------------------------
  -- 4. Unified Cross-Source KPI Aggregation (explicit numerators/denominators)
  -- ---------------------------------------------------------------------------
  all_sources AS (
    SELECT source_system, order_id, order_date, promo_code, gross_amount, discount_amount, net_amount, is_b2b_order FROM bq_orders_standardized
    UNION ALL
    SELECT source_system, order_id, order_date, promo_code, gross_amount, discount_amount, net_amount, is_b2b_order FROM cloudsql_orders
    UNION ALL
    SELECT source_system, order_id, order_date, promo_code, gross_amount, discount_amount, net_amount, is_b2b_order FROM gcs_orders
  ),

  kpi_by_source AS (
    SELECT
      source_system,
      COUNT(DISTINCT order_id) AS total_orders,
      COUNT(DISTINCT CASE WHEN NOT is_b2b_order THEN order_id END) AS retail_orders,
      COUNT(DISTINCT CASE WHEN is_b2b_order THEN order_id END) AS b2b_orders,
      SUM(gross_amount) AS gross_revenue,
      SUM(discount_amount) AS total_discount_amount,
      SUM(net_amount) AS net_revenue,
      SUM(CASE WHEN NOT is_b2b_order THEN net_amount ELSE NUMERIC '0' END) AS retail_net_revenue,
      SUM(CASE WHEN is_b2b_order THEN net_amount ELSE NUMERIC '0' END) AS b2b_net_revenue,
      COUNT(DISTINCT CASE WHEN promo_code IS NOT NULL THEN order_id END) AS promo_orders,
      COUNT(DISTINCT CASE WHEN promo_code = 'BIZWELCOME' THEN order_id END) AS bizwelcome_orders
    FROM all_sources
    GROUP BY source_system
  )

SELECT
  source_system,
  total_orders,
  retail_orders,
  b2b_orders,
  gross_revenue,
  total_discount_amount,
  net_revenue,
  retail_net_revenue,
  b2b_net_revenue,
  -- Blended vs. Standardized AOV
  ROUND(SAFE_DIVIDE(net_revenue, total_orders), 2) AS blended_aov,
  ROUND(SAFE_DIVIDE(retail_net_revenue, retail_orders), 2) AS retail_aov,
  ROUND(SAFE_DIVIDE(b2b_net_revenue, b2b_orders), 2) AS b2b_aov,
  -- B2B / B2C Share
  ROUND(SAFE_DIVIDE(b2b_net_revenue, net_revenue), 4) AS b2b_revenue_share,
  ROUND(SAFE_DIVIDE(retail_net_revenue, net_revenue), 4) AS b2c_revenue_share,
  ROUND(SAFE_DIVIDE(b2b_orders, total_orders), 4) AS b2b_order_share,
  -- Promo Rate
  ROUND(SAFE_DIVIDE(total_discount_amount, gross_revenue), 4) AS promo_discount_rate,
  ROUND(SAFE_DIVIDE(promo_orders, total_orders), 4) AS promo_order_rate,
  bizwelcome_orders,
  -- Parity Delta vs. BigQuery Baseline
  net_revenue - MAX(CASE WHEN source_system = 'BIGQUERY' THEN net_revenue END) OVER () AS net_revenue_delta_vs_bq,
  total_orders - MAX(CASE WHEN source_system = 'BIGQUERY' THEN total_orders END) OVER () AS order_count_delta_vs_bq
FROM kpi_by_source
ORDER BY source_system;
