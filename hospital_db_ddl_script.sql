------------------------------------------------------------
-- DATABASE
------------------------------------------------------------
 CREATE DATABASE hospital_db;
-- GO
USE hospital_db;
-- GO

------------------------------------------------------------
-- DDL: Core Hospital Billing Schema (HIPAA‑style)
------------------------------------------------------------

-- 1) patients
IF OBJECT_ID('patients', 'U') IS NOT NULL DROP TABLE patients;
CREATE TABLE patients (
    patient_id      INT IDENTITY(1,1) PRIMARY KEY,
    hospital_mrn    VARCHAR(50) NOT NULL UNIQUE,
    first_name      VARCHAR(50) NOT NULL,  -- coded label (e.g., Patient_000001)
    last_name       VARCHAR(50) NOT NULL,  -- non‑identifying (e.g., X)
    date_of_birth   DATE NOT NULL,         -- year-only representation (YYYY-01-01)
    gender          VARCHAR(10),
    city            VARCHAR(50),
    state           VARCHAR(50),
    country         VARCHAR(50)
);

-- 2) insurance_payer
IF OBJECT_ID('insurance_payer', 'U') IS NOT NULL DROP TABLE insurance_payer;
CREATE TABLE insurance_payer (
    payer_id    INT IDENTITY(1,1) PRIMARY KEY,
    payer_name  VARCHAR(100) NOT NULL,   -- synthetic payer label
    payer_type  VARCHAR(50),             -- Commercial / Medicare / Medicaid
    payer_code  VARCHAR(50)              -- synthetic code
);

-- 3) insurance_policy
IF OBJECT_ID('insurance_policy', 'U') IS NOT NULL DROP TABLE insurance_policy;
CREATE TABLE insurance_policy (
    policy_id        INT IDENTITY(1,1) PRIMARY KEY,
    patient_id       INT NOT NULL,
    payer_id         INT NOT NULL,
    policy_number    VARCHAR(50) NOT NULL,
    coverage_type    VARCHAR(20),   -- Primary, Secondary
    effective_date   DATE NOT NULL,
    termination_date DATE NULL,
    CONSTRAINT FK_insurancepolicy_patient
        FOREIGN KEY (patient_id) REFERENCES patients(patient_id),
    CONSTRAINT FK_insurancepolicy_payer
        FOREIGN KEY (payer_id)   REFERENCES insurance_payer(payer_id)
);

-- 4) physician
IF OBJECT_ID('physician', 'U') IS NOT NULL DROP TABLE physician;
CREATE TABLE physician (
    physician_id INT IDENTITY(1,1) PRIMARY KEY,
    first_name   VARCHAR(50) NOT NULL,   -- coded label (e.g., Provider_001)
    last_name    VARCHAR(50) NOT NULL,   -- non‑identifying
    specialty    VARCHAR(100),
    npi_number   VARCHAR(50)             -- synthetic NPI
);

-- 5) encounter
IF OBJECT_ID('encounter', 'U') IS NOT NULL DROP TABLE encounter;
CREATE TABLE encounter (
    encounter_id           INT IDENTITY(1,1) PRIMARY KEY,
    patient_id             INT NOT NULL,
    encounter_type         VARCHAR(50) NOT NULL,  -- ED / Outpatient / Inpatient
    admission_datetime     DATETIME2 NOT NULL,
    discharge_datetime     DATETIME2 NULL,
    attending_physician_id INT NULL,
    location               VARCHAR(100),         -- coded locations
    status                 VARCHAR(20),
    CONSTRAINT FK_encounter_patient
        FOREIGN KEY (patient_id) REFERENCES patients(patient_id),
    CONSTRAINT FK_encounter_physician
        FOREIGN KEY (attending_physician_id) REFERENCES physician(physician_id)
);

-- 6) charge_master
IF OBJECT_ID('charge_master', 'U') IS NOT NULL DROP TABLE charge_master;
CREATE TABLE charge_master (
    charge_code  VARCHAR(50) PRIMARY KEY,
    description  VARCHAR(200) NOT NULL,
    department   VARCHAR(100),
    cpt_code     VARCHAR(50),
    revenue_code VARCHAR(50),
    unit_price   DECIMAL(10,2) NOT NULL
);

-- 7) encounter_charge
IF OBJECT_ID('encounter_charge', 'U') IS NOT NULL DROP TABLE encounter_charge;
CREATE TABLE encounter_charge (
    encounter_charge_id INT IDENTITY(1,1) PRIMARY KEY,
    encounter_id        INT NOT NULL,
    charge_code         VARCHAR(50) NOT NULL,
    service_datetime    DATETIME2 NOT NULL,
    quantity            INT NOT NULL,
    net_amount          DECIMAL(10,2) NOT NULL,
    CONSTRAINT FK_encountercharge_encounter
        FOREIGN KEY (encounter_id) REFERENCES encounter(encounter_id),
    CONSTRAINT FK_encountercharge_charge
        FOREIGN KEY (charge_code)  REFERENCES charge_master(charge_code)
);

-- 8) billing_account
IF OBJECT_ID('billing_account', 'U') IS NOT NULL DROP TABLE billing_account;
CREATE TABLE billing_account (
    billing_account_id           INT IDENTITY(1,1) PRIMARY KEY,
    patient_id                   INT NOT NULL,
    encounter_id                 INT NULL,
    billing_start_date           DATE,
    billing_end_date             DATE,
    total_charges_amount         DECIMAL(10,2),
    total_paid_amount            DECIMAL(10,2),
    total_patient_responsibility DECIMAL(10,2),
    status                       VARCHAR(30),
    CONSTRAINT FK_billingaccount_patient
        FOREIGN KEY (patient_id)   REFERENCES patients(patient_id),
    CONSTRAINT FK_billingaccount_encounter
        FOREIGN KEY (encounter_id) REFERENCES encounter(encounter_id)
);

-- 9) claim
IF OBJECT_ID('claim', 'U') IS NOT NULL DROP TABLE claim;
CREATE TABLE claim (
    claim_id             INT IDENTITY(1,1) PRIMARY KEY,
    billing_account_id   INT NOT NULL,
    policy_id            INT NOT NULL,
    payer_id             INT NOT NULL,
    claim_number         VARCHAR(50),
    claim_type           VARCHAR(30),   -- Institutional / Professional
    submission_date      DATE,
    claim_status         VARCHAR(30),
    total_charge         DECIMAL(10,2),
    total_allowed        DECIMAL(10,2),
    total_paid           DECIMAL(10,2),
    total_patient_resp   DECIMAL(10,2),
    CONSTRAINT FK_claim_billingaccount
        FOREIGN KEY (billing_account_id) REFERENCES billing_account(billing_account_id),
    CONSTRAINT FK_claim_policy
        FOREIGN KEY (policy_id)          REFERENCES insurance_policy(policy_id),
    CONSTRAINT FK_claim_payer
        FOREIGN KEY (payer_id)           REFERENCES insurance_payer(payer_id)
);

-- 10) claim_line
IF OBJECT_ID('claim_line', 'U') IS NOT NULL DROP TABLE claim_line;
CREATE TABLE claim_line (
    claim_line_id       INT IDENTITY(1,1) PRIMARY KEY,
    claim_id            INT NOT NULL,
    encounter_charge_id INT NULL,
    line_number         INT NOT NULL,
    cpt_code            VARCHAR(50),
    icd_diagnosis_code  VARCHAR(50),
    units               INT NOT NULL,
    line_charge         DECIMAL(10,2),
    line_allowed        DECIMAL(10,2),
    line_paid           DECIMAL(10,2),
    line_patient_resp   DECIMAL(10,2),
    CONSTRAINT FK_claimline_claim
        FOREIGN KEY (claim_id) REFERENCES claim(claim_id),
    CONSTRAINT FK_claimline_encountercharge
        FOREIGN KEY (encounter_charge_id) REFERENCES encounter_charge(encounter_charge_id)
);

-- 11) payment
IF OBJECT_ID('payment', 'U') IS NOT NULL DROP TABLE payment;
CREATE TABLE payment (
    payment_id         INT IDENTITY(1,1) PRIMARY KEY,
    billing_account_id INT NOT NULL,
    source_type        VARCHAR(20),   -- Insurance / Patient
    payer_id           INT NULL,
    payment_date       DATE,
    payment_amount     DECIMAL(10,2),
    CONSTRAINT FK_payment_billingaccount
        FOREIGN KEY (billing_account_id) REFERENCES billing_account(billing_account_id),
    CONSTRAINT FK_payment_payer
        FOREIGN KEY (payer_id)           REFERENCES insurance_payer(payer_id)
);

-- 12) adjustment_reason
IF OBJECT_ID('adjustment_reason', 'U') IS NOT NULL DROP TABLE adjustment_reason;
CREATE TABLE adjustment_reason (
    adjustment_reason_code VARCHAR(20) PRIMARY KEY,
    description            VARCHAR(200)
);

-- 13) denial_reason
IF OBJECT_ID('denial_reason', 'U') IS NOT NULL DROP TABLE denial_reason;
CREATE TABLE denial_reason (
    denial_reason_code VARCHAR(20) PRIMARY KEY,
    description        VARCHAR(200)
);

-- 14) payment_application
IF OBJECT_ID('payment_application', 'U') IS NOT NULL DROP TABLE payment_application;
CREATE TABLE payment_application (
    payment_application_id INT IDENTITY(1,1) PRIMARY KEY,
    payment_id             INT NOT NULL,
    claim_id               INT NULL,
    claim_line_id          INT NULL,
    applied_amount         DECIMAL(10,2),
    adjustment_amount      DECIMAL(10,2),
    adjustment_reason_code VARCHAR(20) NULL,
    CONSTRAINT FK_papp_payment
        FOREIGN KEY (payment_id)             REFERENCES payment(payment_id),
    CONSTRAINT FK_papp_claim
        FOREIGN KEY (claim_id)               REFERENCES claim(claim_id),
    CONSTRAINT FK_papp_claimline
        FOREIGN KEY (claim_line_id)          REFERENCES claim_line(claim_line_id),
    CONSTRAINT FK_papp_adjustmentreason
        FOREIGN KEY (adjustment_reason_code) REFERENCES adjustment_reason(adjustment_reason_code)
);

-- 15) denial
IF OBJECT_ID('denial', 'U') IS NOT NULL DROP TABLE denial;
CREATE TABLE denial (
    denial_id          INT IDENTITY(1,1) PRIMARY KEY,
    claim_id           INT NOT NULL,
    claim_line_id      INT NULL,
    denial_date        DATE,
    denial_reason_code VARCHAR(20) NOT NULL,
    denied_amount      DECIMAL(10,2),
    appeal_status      VARCHAR(30),
    CONSTRAINT FK_denial_claim
        FOREIGN KEY (claim_id)      REFERENCES claim(claim_id),
    CONSTRAINT FK_denial_claimline
        FOREIGN KEY (claim_line_id) REFERENCES claim_line(claim_line_id),
    CONSTRAINT FK_denial_reason
        FOREIGN KEY (denial_reason_code) REFERENCES denial_reason(denial_reason_code)
);


