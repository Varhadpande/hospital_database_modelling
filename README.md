# Hospital Billing & Revenue Cycle: SQL Server Project

A SQL Server project that models a HIPAA-style hospital billing and revenue-cycle database (`hospital_db`). It includes about 20,000 synthetic patients and a set of reporting, data quality, auditing and maintenance objects. I built it to practice T-SQL for healthcare analytics and data engineering interviews.

> **All data is synthetic.** Patient names are coded labels (`Patient_000001`), the date of birth is year-only, and there are no real cities, ZIP codes or identifiers.

---

## Table of Contents
1. [Project Highlights](#project-highlights)
2. [Tech Stack](#tech-stack)
3. [Repository Structure](#repository-structure)
4. [Data Model](#data-model)
5. [Synthetic Data Volumes](#synthetic-data-volumes)
6. [Database Objects](#database-objects)
7. [How to Run](#how-to-run)
8. [Example Usage](#example-usage)
9. [Concepts Demonstrated](#concepts-demonstrated)
10. [Known Issues and Improvements](#known-issues-and-improvements)

---

## Project Highlights
- A 15-table normalized schema covering the billing flow: patient, encounter, charge, claim, payment and denial.
- A set-based DML script that generates about 20,000 rows per core table, using a numbers table instead of loops.
- 4 views, 14 stored procedures, 1 scalar function and 2 triggers for reporting and data integrity.
- Audit logging, error logging, a staging and upsert pattern, and index maintenance.

## Tech Stack
- SQL Server (T-SQL)
- SSMS or Azure Data Studio

## Data Model

| Domain | Tables |
|---|---|
| Patient and coverage | `patients`, `insurance_payer`, `insurance_policy` |
| Clinical | `physician`, `encounter` |
| Charges | `charge_master`, `encounter_charge` |
| Billing | `billing_account`, `claim`, `claim_line` |
| Payments | `payment`, `payment_application`, `adjustment_reason` |
| Denials | `denial`, `denial_reason` |

**Flow:** `patients → encounter → encounter_charge → billing_account → claim → claim_line → payment_application / denial`

Support tables added by the programmability script: `error_log`, `claim_audit`, `stg_charge_master`.

## Synthetic Data Volumes

| Table | Approx. rows | Notes |
|---|---|---|
| insurance_payer | 200 | Commercial / Medicare / Medicaid |
| patients | 20,000 | Coded names, year-only DOB |
| insurance_policy | 20,000 | One per patient |
| physician | 200 | Eight specialties |
| charge_master | 200 | Synthetic services and prices |
| encounter | 20,000 | ED / Outpatient / Inpatient |
| encounter_charge | 20,000 | One per encounter |
| billing_account | 20,000 | One per encounter |
| claim | 20,000 | One per billing account |
| claim_line | 20,000 | One per claim |
| payment | 20,000 | One per claim |
| payment_application | 20,000 | One per claim line |
| denial | ~10,000 | Even-numbered claims |
| adjustment_reason / denial_reason | 20 each | Coded lookups |

## Database Objects

### Views
| View | Purpose |
|---|---|
| `v_claim_payer_summary` | Monthly charges and payments per payer |
| `v_patient_billing_overview` | Account count and dollars per patient |
| `v_payer_denial_profile` | Denial count and amount per payer and reason |
| `v_claim_basic` | Base claim fields for dashboards |

### Stored Procedures
| # | Procedure | Technique | Purpose |
|---|---|---|---|
| 1 | `usp_get_monthly_payer_summary` | Temp table + view | Monthly billed vs paid per payer for a year |
| 2 | `usp_get_payer_performance_with_threshold` | Table variable | Payers above a charge threshold |
| 3 | `usp_get_encounter_billing_window` | Dynamic SQL + temp table | Encounters and billing with optional date filters |
| 4 | `usp_get_patient_360` | View + temp table | Billing snapshot by MRN |
| 5 | `usp_get_payer_denial_profile` | View + temp table | Denial reasons per payer |
| 6 | `usp_get_top_services_by_department` | Dynamic SQL + table variable | Top N revenue services |
| 7 | `usp_get_claim_aging` | Temp table | A/R aging buckets (0-29, 30-59, 60-89, 90+) |
| 8 | `usp_rolling_ed_utilization` | Window function | Rolling 7-day ED visit count |
| 9 | `usp_find_underpaid_high_value_claims` | `DENSE_RANK` | Worst-paid high-value claims |
| 10 | `usp_claim_dashboard` | Dynamic SQL + `STRING_SPLIT` | Claims by payer, status and year |
| 11 | `usp_encounter_claim_quality_check` | Dynamic SQL + table variable | Encounter vs claim charge mismatch |
| 12 | `usp_safe_insert_claim` | `TRY/CATCH`, `THROW` | Validated insert with error logging |
| 13 | `usp_upsert_charge_master_from_staging` | Update + insert | Sync charge master from staging |
| 14 | `usp_payer_mix_using_age_band` | UDF + grouping | Payer mix by age band |
| 15 | `usp_show_index_fragmentation` | DMV | Read-only fragmentation report |
| 16 | `usp_handle_index_fragmentation` | Cursor + dynamic SQL | Auto reorganize (≥10%) or rebuild (≥30%) |

### Function
- `dbo.fn_get_age_band(@date_of_birth)` returns `0-17`, `18-34`, `35-49`, `50-64`, `65-89`, `90+` or `unknown`.

### Triggers
- `trg_claim_update_audit` is an `AFTER UPDATE` trigger. It writes old and new status and paid amount to `claim_audit`.
- `trg_claim_prevent_delete_if_paid` is an `INSTEAD OF DELETE` trigger. It blocks deletes of claims whose billing account has payments.

## How to Run
1. Run `01_ddl_schema.sql`. Uncomment the `GO` lines after `CREATE DATABASE` and `USE`.
2. Run `02_dml_synthetic_data.sql` to load the data.
3. Run `03_programmability.sql` to create the views, procedures, function and triggers.

To re-run the DDL, drop child tables first (`denial`, `payment_application`, `payment`, `claim_line`, and so on), because the scripts drop tables in creation order.

## Example Usage
```sql
EXEC usp_get_monthly_payer_summary @year = 2026;
EXEC usp_get_payer_performance_with_threshold @min_total_charge = 500000;
EXEC usp_get_encounter_billing_window @start_date = '2025-12-01', @end_date = '2026-01-15';
EXEC usp_get_patient_360 @hospital_mrn = 'MRN100001';
EXEC usp_get_payer_denial_profile @payer_name_like = 'PAYER_000%';
EXEC usp_get_claim_aging @as_of_date = '2026-03-01';
EXEC usp_claim_dashboard @status_list = 'Paid,Denied', @year = 2026;
EXEC usp_encounter_claim_quality_check @tolerance_pct = 5;
EXEC usp_payer_mix_using_age_band;
EXEC usp_show_index_fragmentation;
```

## Concepts Demonstrated
- Views and aggregation
- Stored procedures for reporting
- Temp tables and table variables
- Parameterized dynamic SQL with `sp_executesql`
- Window functions and ranking
- Error handling and logging
- Business-rule validation
- Triggers and audit tables
- Staging and upsert patterns
- Scalar UDFs
- Index fragmentation analysis and maintenance

## Known Issues and Improvements
- **Table variables in dynamic SQL.** `usp_get_top_services_by_department` and `usp_encounter_claim_quality_check` pass an inline `table` definition to `sp_executesql`. SQL Server needs a user-defined table type (`CREATE TYPE ... AS TABLE`) for that. Alternatively, use a temp table, which dynamic SQL can see.
- **Synthetic data consistency.** Every claim is paid at 75% of its charge, even when the status is `Denied`. Denials are generated for even `claim_id` values, not for claims with `Denied` status. Denial-rate KPIs will not be realistic.
- **Claim aging.** `usp_get_claim_aging` includes all claims, not just unpaid ones.
- **Index maintenance.** `usp_handle_index_fragmentation` rebuilds with `ONLINE = OFF`, which locks the table. Run it in a maintenance window and not on production during business hours.
- **Age bands.** Age is calculated from `GETDATE()`, so results change over time.
- **Upsert.** The section is titled "Merge", but the procedure uses separate `UPDATE` and `INSERT` statements.

## License
MIT. Free to use for learning and interview practice.
