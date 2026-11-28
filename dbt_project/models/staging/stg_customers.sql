{{
    config(
        materialized = "view",
    )
}}

-- Staging model for customers:
--   Deduplicates customer master records to 1 row per customer_id and
--   standardizes B2B/wholesale account classification.

WITH source_customers AS (
    SELECT
        NULLIF(TRIM(CAST(customer_id AS STRING)), '') AS customer_id,
        LOWER(COALESCE(NULLIF(TRIM(CAST(customer_segment AS STRING)), ''), 'unknown')) AS customer_segment,
        LOWER(COALESCE(NULLIF(TRIM(CAST(account_type AS STRING)), ''), 'standard')) AS account_type,
        SAFE_CAST(created_at AS TIMESTAMP) AS customer_created_at,
        COALESCE(SAFE_CAST(updated_at AS TIMESTAMP), SAFE_CAST(created_at AS TIMESTAMP)) AS updated_at
    FROM {{ source('raw_ecommerce', 'customers') }}
    WHERE customer_id IS NOT NULL
)

SELECT
    customer_id,
    customer_segment,
    account_type,
    (
        customer_segment IN ('b2b', 'wholesale')
        OR account_type IN ('b2b', 'business', 'wholesale', 'enterprise')
    ) AS is_b2b_customer,
    customer_created_at,
    updated_at
FROM source_customers
WHERE customer_id IS NOT NULL
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY customer_id
    ORDER BY updated_at DESC
) = 1
