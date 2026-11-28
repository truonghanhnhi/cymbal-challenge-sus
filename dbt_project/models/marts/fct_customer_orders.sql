{{
    config(
        materialized = "incremental",
        unique_key = "order_id",
        incremental_strategy = "merge",
        partition_by = {
            "field": "order_date",
            "data_type": "date",
            "granularity": "day",
        },
        cluster_by = ["is_b2b_order", "customer_id", "promo_code"],
        on_schema_change = "sync_all_columns",
    )
}}

-- Order-grain mart table (`fct_customer_orders`):
--   - Partitioned by `order_date` (DAY) and clustered by `(is_b2b_order, customer_id, promo_code)`
--   - Eliminates 1:N fan-out by pre-aggregating `stg_order_items` to `order_id` grain
--     and joining deduplicated `stg_customers` at `customer_id` grain
--   - Exposes canonical `is_b2b_order` and `is_retail_order` flags for MetricFlow

WITH orders AS (
    SELECT
        order_id,
        customer_id,
        order_timestamp,
        order_date,
        updated_at,
        order_status,
        order_channel,
        customer_segment AS order_customer_segment,
        promo_code,
        is_bizwelcome_promo,
        is_b2b_order AS order_level_is_b2b,
        gross_order_amount,
        discount_amount,
        net_order_amount
    FROM {{ ref('stg_orders') }}
    {% if is_incremental() %}
    WHERE order_date >= DATE_SUB(
        (SELECT COALESCE(MAX(order_date), DATE('1970-01-01')) FROM {{ this }}),
        INTERVAL 3 DAY
    )
    {% endif %}
),

order_items_agg AS (
    -- Pre-aggregate 1:N line items to 1:1 order_id grain before joining to prevent fan-out
    SELECT
        oi.order_id,
        COUNT(*) AS item_line_count,
        SUM(oi.quantity) AS total_units,
        SUM(oi.quantity * oi.unit_price) AS items_gross_amount,
        SUM(oi.item_discount_amount) AS items_discount_amount,
        SUM(oi.line_total_amount) AS items_net_amount
    FROM {{ ref('stg_order_items') }} AS oi
    WHERE EXISTS (
        SELECT 1
        FROM orders AS o
        WHERE o.order_id = oi.order_id
    )
    GROUP BY oi.order_id
),

customers AS (
    SELECT
        customer_id,
        customer_segment AS account_customer_segment,
        account_type,
        is_b2b_customer,
        customer_created_at
    FROM {{ ref('stg_customers') }}
)

SELECT
    o.order_id,
    o.customer_id,
    o.order_timestamp,
    o.order_date,
    o.updated_at AS order_updated_at,
    o.order_status,
    o.order_channel,
    COALESCE(NULLIF(c.account_customer_segment, 'unknown'), o.order_customer_segment) AS customer_segment,
    COALESCE(c.account_type, 'unknown') AS account_type,
    c.customer_created_at,
    o.promo_code,
    o.is_bizwelcome_promo,
    (o.order_level_is_b2b OR COALESCE(c.is_b2b_customer, FALSE)) AS is_b2b_order,
    NOT (o.order_level_is_b2b OR COALESCE(c.is_b2b_customer, FALSE)) AS is_retail_order,
    o.gross_order_amount,
    o.discount_amount,
    o.net_order_amount,
    COALESCE(oia.item_line_count, 0) AS item_line_count,
    COALESCE(oia.total_units, 0) AS total_units,
    COALESCE(oia.items_gross_amount, NUMERIC '0') AS items_gross_amount,
    COALESCE(oia.items_discount_amount, NUMERIC '0') AS items_discount_amount,
    COALESCE(oia.items_net_amount, NUMERIC '0') AS items_net_amount
FROM orders AS o
LEFT JOIN order_items_agg AS oia
    ON o.order_id = oia.order_id
LEFT JOIN customers AS c
    ON o.customer_id = c.customer_id
