{{
    config(
        materialized = "table",
    )
}}

-- Daily calendar time spine required by dbt MetricFlow

SELECT
    date_day
FROM UNNEST(
    GENERATE_DATE_ARRAY(
        DATE('2020-01-01'),
        DATE_ADD(CURRENT_DATE(), INTERVAL 365 DAY),
        INTERVAL 1 DAY
    )
) AS date_day
