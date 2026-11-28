{{
    config(
        materialized = "view",
    )
}}

-- Staging model for order line items (1:N to orders):
--   Deduplicates by order_item_id so downstream marts can safely aggregate
--   to order_id grain without 1:N fan-out.

WITH source_items AS (
    SELECT
        NULLIF(TRIM(CAST(order_item_id AS STRING)), '') AS order_item_id,
        NULLIF(TRIM(CAST(order_id AS STRING)), '') AS order_id,
        NULLIF(TRIM(CAST(product_id AS STRING)), '') AS product_id,
        COALESCE(SAFE_CAST(quantity AS INT64), 0) AS quantity,
        COALESCE(SAFE_CAST(unit_price AS NUMERIC), NUMERIC '0') AS unit_price,
        COALESCE(SAFE_CAST(item_discount_amount AS NUMERIC), NUMERIC '0') AS item_discount_amount,
        COALESCE(SAFE_CAST(line_total_amount AS NUMERIC), NUMERIC '0') AS line_total_amount,
        SAFE_CAST(updated_at AS TIMESTAMP) AS updated_at
    FROM {{ source('raw_ecommerce', 'order_items') }}
    WHERE order_item_id IS NOT NULL
      AND order_id IS NOT NULL
)

SELECT
    order_item_id,
    order_id,
    product_id,
    GREATEST(quantity, 0) AS quantity,
    GREATEST(unit_price, NUMERIC '0') AS unit_price,
    GREATEST(item_discount_amount, NUMERIC '0') AS item_discount_amount,
    GREATEST(line_total_amount, NUMERIC '0') AS line_total_amount,
    updated_at
FROM source_items
WHERE order_item_id IS NOT NULL
  AND order_id IS NOT NULL
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY order_item_id
    ORDER BY updated_at DESC
) = 1
