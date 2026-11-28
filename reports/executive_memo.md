# Executive Memo: Retail AOV Stabilization & B2B Promo Governance

> **Status:** Quantitative Decision Framework (Populate live `$` / `%` figures after running `sql/01_metrics_check.sql`, `dbt build`, `reports/sales_diagnostic.ipynb`, and `sql/04_forecast.sql` against your production BigQuery dataset.)

---

## 1. Executive Summary

Blended Average Order Value (AOV) metrics previously obscured true retail (B2C) performance because newly onboarded wholesale/B2B orders—particularly orders redeeming the **`BIZWELCOME`** promotional code—were aggregated alongside B2C orders without channel separation.

To eliminate reporting distortion and margin leakage:
1. **Data Modeling (`dbt_project/`)**: Standardized `is_b2b_order` in `stg_orders.sql`, eliminated 1:N line-item fan-out in `fct_customer_orders.sql` (daily partitioned by `order_date`, clustered by `is_b2b_order, customer_id, promo_code`), and enforced `unique` + `not_null` schema and unit tests.
2. **Semantic Layer (`models/semantic/`)**: Exposed `retail_aov` in MetricFlow `metrics.yml` so BI dashboards consume a single governed definition with zero hard-coded BI filters.
3. **Diagnostic & Forecasting (`reports/sales_diagnostic.ipynb`, `sql/04_forecast.sql`)**: Isolated the `BIZWELCOME` B2B onboarding cohort and defined a 30-day BigQuery `AI.FORECAST` / `ARIMA_PLUS` comparison (95% confidence intervals) between unmitigated status quo and controlled promo guardrails.

---

## 2. Forecast Scenario Comparison (30-Day Horizon, 95% Confidence Interval)

Run `sql/04_forecast.sql` and record the `ARIMA_PLUS` / `AI.FORECAST` outputs below:

| Scenario | Description | 30-Day Projected Net Revenue (`$`) | 95% CI Lower Bound (`$`) | 95% CI Upper Bound (`$`) | Delta vs. Baseline (`$` / `%`) |
| :--- | :--- | :---: | :---: | :---: | :---: |
| **Scenario A — Baseline (Status Quo)** | Uncapped `BIZWELCOME` B2B promo usage and blended channel dynamics | `<POPULATE_FROM_04_FORECAST>` | `<POPULATE_CI_LOWER>` | `<POPULATE_CI_UPPER>` | Baseline (`$0` / `0.0%`) |
| **Scenario B — Controlled Guardrail** | Strict B2B/B2C segmentation + `BIZWELCOME` discount cap & minimum order threshold | `<POPULATE_FROM_04_FORECAST>` | `<POPULATE_CI_LOWER>` | `<POPULATE_CI_UPPER>` | `<+$X>` / `<+Y%>` |
| **Retail-Only Baseline** | Pure B2C revenue trajectory (`is_b2b_order = FALSE`) | `<POPULATE_FROM_04_FORECAST>` | `<POPULATE_CI_LOWER>` | `<POPULATE_CI_UPPER>` | N/A (Clean B2C Baseline) |

---

## 3. Quantitative Next Steps & Accountability Matrix

| Priority | Action Item | Quantified Target Impact (`$` / `%`) | Trigger / Action Threshold | Owner (Department) | Timeline |
| :---: | :--- | :--- | :--- | :--- | :--- |
| **P0** | **Enforce Semantic Layer `retail_aov` across all BI executive dashboards** | Eliminates 100% of B2B distortion from retail baseline reporting (`0%` BI-filter drift) | Immediate: block legacy blended AOV tiles; migrate 100% of executive KPI cards to MetricFlow `retail_aov` | **Data Engineering & BI Analytics** | Week 1 |
| **P0** | **Cap & Gate `BIZWELCOME` Promo Eligibility** (enforce B2B account verification + minimum order value floor + max `$` discount cap) | Reduce promo discount rate on B2B onboarding orders by **30%–45%** relative to uncapped baseline; recover **`+5%` to `+8%`** net margin on affected B2B revenue | Trigger automated promo pause if `promo_discount_rate > 18%` OR single-account `BIZWELCOME` redemptions `> 1` | **Growth Marketing & Pricing Ops** | Week 1–2 |
| **P1** | **Dedicated Wholesale Tiered Pricing & Account Onboarding** | Shift high-volume `BIZWELCOME` buyers into structured B2B contract tiers; target **`+10%` to `+15%`** 90-day B2B repeat retention | Trigger B2B Sales outreach when an account places `>= 2` orders or `>= $1,500` cumulative gross spend within 14 days | **B2B Sales Operations** | Week 2–4 |
| **P1** | **Automated Cross-Source Reconciliation & CI/CD Gates** | Maintain `< $0.01` net revenue variance across BigQuery, Cloud SQL, and GCS; `0` failed dbt schema/unit tests | Alert on-call & block PR merge if `dbt build` exits non-zero or `sql/01_metrics_check.sql` parity delta `> $0.01` | **Data Platform / Analytics Engineering** | Ongoing |
| **P2** | **Weekly `AI.FORECAST` Variance Monitoring** | Keep actual 7-day rolling retail net revenue within the 95% prediction interval | Escalate root-cause review if actual daily `retail_net_revenue` falls below `ci_95_lower_bound` for `>= 3` consecutive days | **Finance FP&A & Commercial Ops** | Weekly |

---

## 4. Verification Checklist Before Sign-Off

- [ ] `sql/01_metrics_check.sql` dry-run logged in `logs/bq_dryrun.txt` and cross-source deltas verified at `0` / `<= $0.01`.
- [ ] `dbt build` executed against BigQuery with `logs/dbt_run_results.json` (`status: pass`) and `logs/ci_run.log` (`exit 0`).
- [ ] `reports/sales_diagnostic.ipynb` executed end-to-end against `fct_customer_orders` with `BIZWELCOME` numbers verified 100% against the dbt mart.
- [ ] `sql/04_forecast.sql` executed and Section 2 forecast table updated with live `$` and 95% confidence interval figures.
