{{
    config(
        materialized = "view",
    )
}}

-- Staging model for orders:
--   1. Explicit column pruning (no SELECT *)
--   2. Safe type casting & whitespace normalization preserving case on IDs
--   3. Deduplication at order_id grain via QUALIFY ROW_NUMBER()
--   4. Standardized is_b2b_order flag isolating wholesale/B2B & BIZWELCOME cohorts

WITH source_orders AS (
    SELECT
        NULLIF(TRIM(CAST(order_id AS STRING)), '') AS order_id,
        NULLIF(TRIM(CAST(customer_id AS STRING)), '') AS customer_id,
        COALESCE(
            SAFE_CAST(order_timestamp AS TIMESTAMP),
            SAFE.PARSE_TIMESTAMP('%Y-%m-%d %H:%M:%S', TRIM(CAST(order_timestamp AS STRING))),
            SAFE.PARSE_TIMESTAMP('%Y-%m-%dT%H:%M:%E*SZ', TRIM(CAST(order_timestamp AS STRING)))
        ) AS order_timestamp,
        COALESCE(
            SAFE_CAST(updated_at AS TIMESTAMP),
            SAFE_CAST(order_timestamp AS TIMESTAMP)
        ) AS updated_at,
        LOWER(COALESCE(NULLIF(TRIM(CAST(order_status AS STRING)), ''), 'unknown')) AS order_status,
        LOWER(COALESCE(NULLIF(TRIM(CAST(order_channel AS STRING)), ''), 'unknown')) AS order_channel,
        LOWER(COALESCE(NULLIF(TRIM(CAST(customer_segment AS STRING)), ''), 'unknown')) AS customer_segment,
        NULLIF(UPPER(TRIM(CAST(promo_code AS STRING))), '') AS promo_code,
        COALESCE(SAFE_CAST(gross_amount AS NUMERIC), NUMERIC '0') AS gross_order_amount,
        COALESCE(SAFE_CAST(discount_amount AS NUMERIC), NUMERIC '0') AS discount_amount,
        SAFE_CAST(net_amount AS NUMERIC) AS raw_net_order_amount,
        COALESCE(SAFE_CAST(is_b2b AS BOOL), FALSE) AS raw_is_b2b
    FROM {{ source('raw_ecommerce', 'orders') }}
    WHERE order_id IS NOT NULL
),

deduped_orders AS (
    SELECT
        order_id,
        customer_id,
        order_timestamp,
        DATE(order_timestamp) AS order_date,
        updated_at,
        order_status,
        order_channel,
        customer_segment,
        promo_code,
        gross_order_amount,
        discount_amount,
        CASE
            WHEN raw_net_order_amount IS NOT NULL THEN GREATEST(raw_net_order_amount, NUMERIC '0')
            ELSE GREATEST(gross_order_amount - discount_amount, NUMERIC '0')
        END AS net_order_amount,
        raw_is_b2b
    FROM source_orders
    WHERE order_id IS NOT NULL
      AND order_timestamp IS NOT NULL
    QUALIFY ROW_NUMBER() OVER (
        PARTITION BY order_id
        ORDER BY updated_at DESC, order_timestamp DESC
    ) = 1
)

SELECT
    order_id,
    customer_id,
    order_timestamp,
    order_date,
    updated_at,
    order_status,
    order_channel,
    customer_segment,
    promo_code,
    (promo_code = 'BIZWELCOME') AS is_bizwelcome_promo,
    (
        raw_is_b2b
        OR order_channel IN ('b2b', 'wholesale', 'enterprise')
        OR customer_segment IN ('b2b', 'wholesale')
        OR promo_code = 'BIZWELCOME'
    ) AS is_b2b_order,
    gross_order_amount,
    discount_amount,
    net_order_amount
FROM deduped_orders
