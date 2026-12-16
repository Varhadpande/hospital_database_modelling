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

## Repository Structure
