# Execution Evidence Logs (`logs/`)

This directory is tracked in Git to store real execution evidence generated against your live Google Cloud / BigQuery environment and GitHub Actions CI runner:

1. **`bq_dryrun.txt`** (Task 01 & Task 04):
   ```bash
   bq query --use_legacy_sql=false --dry_run < sql/01_metrics_check.sql > logs/bq_dryrun.txt
   bq query --use_legacy_sql=false --dry_run < sql/04_forecast.sql >> logs/bq_dryrun.txt
   ```
2. **`dbt_run_results.json`** (Task 02):
   ```bash
   cd dbt_project
   dbt deps
   dbt build --target prod
   cp target/run_results.json ../logs/dbt_run_results.json
   ```
3. **`ci_run.log`** (Task 02):
   Populated by `.github/workflows/dbt_ci.yml` (exit code `0`) and uploaded as a GitHub Actions workflow artifact (`dbt-ci-evidence`).
