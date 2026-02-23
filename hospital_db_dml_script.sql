--- DML Script
------------------------------------------------------------
-- 0) Numbers helper: 1..30000
------------------------------------------------------------
IF OBJECT_ID('tempdb..#Numbers') IS NOT NULL DROP TABLE #Numbers;

WITH L0 AS (SELECT 1 AS n UNION ALL SELECT 1),
     L1 AS (SELECT 1 AS n FROM L0 a CROSS JOIN L0 b),
     L2 AS (SELECT 1 AS n FROM L1 a CROSS JOIN L1 b),
     L3 AS (SELECT 1 AS n FROM L2 a CROSS JOIN L2 b),
     L4 AS (SELECT 1 AS n FROM L3 a CROSS JOIN L3 b),
     Nums AS (SELECT ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS n FROM L4)
SELECT TOP (30000) n
INTO #Numbers
FROM Nums
ORDER BY n;

CREATE CLUSTERED INDEX IX_Numbers_n ON #Numbers(n);

------------------------------------------------------------
-- 1) insurance_payer  (~200 synthetic payers)
------------------------------------------------------------
INSERT INTO insurance_payer (
    payer_name,
    payer_type,
    payer_code
)
SELECT TOP (200)
    CONCAT('PAYER_', FORMAT(n, '0000')) AS payer_name,
    CHOOSE((n % 3) + 1, 'Commercial', 'Medicare', 'Medicaid') AS payer_type,
    CONCAT('PY', FORMAT(n, '000000')) AS payer_code
FROM #Numbers
ORDER BY n;

------------------------------------------------------------
-- 2) patients (20,000; coded IDs, year‑only DOB, no city)
------------------------------------------------------------
INSERT INTO patients (
    hospital_mrn,
    first_name,
    last_name,
    date_of_birth,
    gender,
    city,
    state,
    country
)
SELECT TOP (20000)
    CONCAT('MRN', FORMAT(100000 + n, '000000')) AS hospital_mrn,
    CONCAT('Patient_', FORMAT(n, '000000')) AS first_name,  -- coded ID
    'X' AS last_name,                                      -- non‑identifying
    DATEFROMPARTS(1950 + (n % 60), 1, 1) AS date_of_birth, -- year only
    CHOOSE((n % 3) + 1, 'Male', 'Female', 'Unknown') AS gender,
    NULL AS city,                                          -- no city/ZIP
    'STATE_X' AS state,
    'TEST_COUNTRY' AS country
FROM #Numbers
ORDER BY n;

------------------------------------------------------------
-- 3) insurance_policy (20,000; 1 per first 20k patients)
------------------------------------------------------------
INSERT INTO insurance_policy (
    patient_id,
    payer_id,
    policy_number,
    coverage_type,
    effective_date,
    termination_date
)
SELECT
    p.patient_id,
    ((p.patient_id - 1) % 200) + 1 AS payer_id,
    CONCAT('POL', FORMAT(p.patient_id, '000000')) AS policy_number,
    CHOOSE((p.patient_id % 2) + 1, 'Primary', 'Secondary') AS coverage_type,
    DATEFROMPARTS(2018 + (p.patient_id % 7), 1, 1) AS effective_date,
    CASE WHEN p.patient_id % 11 = 0
         THEN DATEFROMPARTS(2026, 1, 1)
         ELSE NULL
    END AS termination_date
FROM patients p
WHERE p.patient_id <= 20000;

------------------------------------------------------------
-- 4) physician (200 coded providers)
------------------------------------------------------------
INSERT INTO physician (
    first_name,
    last_name,
    specialty,
    npi_number
)
SELECT TOP (200)
    CONCAT('Provider_', FORMAT(n, '000')) AS first_name,
    'X' AS last_name,
    CHOOSE((n % 8) + 1,
        'Cardiology','Emergency Medicine','Internal Medicine','Pediatrics',
        'General Surgery','Radiology','Orthopedics','Neurology'
    ) AS specialty,
    CONCAT('1', FORMAT(1000000000 + n, '0000000000')) AS npi_number
FROM #Numbers
ORDER BY n;

------------------------------------------------------------
-- 5) charge_master (200 synthetic services)
------------------------------------------------------------
INSERT INTO charge_master (
    charge_code,
    description,
    department,
    cpt_code,
    revenue_code,
    unit_price
)
SELECT TOP (200)
    CONCAT('CHG', FORMAT(1000 + n, '0000')) AS charge_code,
    CONCAT('Service_', FORMAT(n, '0000')) AS description,
    CHOOSE((n % 7) + 1,
        'Primary Care','Internal Medicine','Laboratory','Radiology',
        'Surgery','Cardiology','Therapy'
    ) AS department,
    FORMAT(90000 + (n % 9500), '00000') AS cpt_code,
    CONCAT('0', FORMAT(300 + (n % 100), '00')) AS revenue_code,
    CAST(50 + (n % 450) * 1.25 AS DECIMAL(10,2)) AS unit_price
FROM #Numbers
ORDER BY n;

------------------------------------------------------------
-- 6) encounter (20,000; coded locations, full timestamps OK)
------------------------------------------------------------
INSERT INTO encounter (
    patient_id,
    encounter_type,
    admission_datetime,
    discharge_datetime,
    attending_physician_id,
    location,
    status
)
SELECT TOP (20000)
    p.patient_id,
    CHOOSE((n % 3) + 1, 'ED','Outpatient','Inpatient') AS encounter_type,
    DATEADD(HOUR, (n % 720) * -1, '2026-01-15T08:00:00') AS admission_datetime,
    DATEADD(HOUR,
            CASE n % 3 WHEN 0 THEN 3 WHEN 1 THEN 6 ELSE 72 END,
            DATEADD(HOUR, (n % 720) * -1, '2026-01-15T08:00:00')) AS discharge_datetime,
    ((n % 200) + 1) AS attending_physician_id,
    CHOOSE((n % 4) + 1,
        'ED_MAIN',
        'CLINIC_IM',
        'CLINIC_CARD',
        'WARD_3A'
    ) AS location,
    CHOOSE((n % 4) + 1,
        'Open','Closed','In Review','Closed'
    ) AS status
FROM #Numbers n
JOIN patients p
  ON p.patient_id = n.n
ORDER BY n.n;

------------------------------------------------------------
-- 7) encounter_charge (20,000; 1 per encounter)
------------------------------------------------------------
INSERT INTO encounter_charge (
    encounter_id,
    charge_code,
    service_datetime,
    quantity,
    net_amount
)
SELECT
    e.encounter_id,
    cm.charge_code,
    DATEADD(MINUTE, (e.encounter_id % 360), e.admission_datetime) AS service_datetime,
    1 + (e.encounter_id % 3) AS quantity,
    cm.unit_price * (1 + (e.encounter_id % 3)) AS net_amount
FROM encounter e
JOIN charge_master cm
  ON cm.charge_code = (
       SELECT TOP 1 charge_code
       FROM charge_master x
       ORDER BY CHECKSUM(x.charge_code, e.encounter_id)
     );

------------------------------------------------------------
-- 8) billing_account (20,000; 1 per encounter)
------------------------------------------------------------
INSERT INTO billing_account (
    patient_id,
    encounter_id,
    billing_start_date,
    billing_end_date,
    total_charges_amount,
    total_paid_amount,
    total_patient_responsibility,
    status
)
SELECT
    e.patient_id,
    e.encounter_id,
    CAST(e.admission_datetime AS DATE) AS billing_start_date,
    CAST(e.discharge_datetime AS DATE) AS billing_end_date,
    SUM(ec.net_amount) AS total_charges_amount,
    CAST(SUM(ec.net_amount) * 0.75 AS DECIMAL(10,2)) AS total_paid_amount,
    CAST(SUM(ec.net_amount) * 0.25 AS DECIMAL(10,2)) AS total_patient_responsibility,
    CHOOSE((e.encounter_id % 3) + 1,
        'Open','Closed','In Collections'
    ) AS status
FROM encounter e
JOIN encounter_charge ec ON ec.encounter_id = e.encounter_id
GROUP BY e.patient_id, e.encounter_id, e.admission_datetime, e.discharge_datetime, e.encounter_id;

------------------------------------------------------------
-- 9) claim (20,000; 1 per billing_account)
------------------------------------------------------------
INSERT INTO claim (
    billing_account_id,
    policy_id,
    payer_id,
    claim_number,
    claim_type,
    submission_date,
    claim_status,
    total_charge,
    total_allowed,
    total_paid,
    total_patient_resp
)
SELECT
    ba.billing_account_id,
    ip.policy_id,
    ip.payer_id,
    CONCAT('CLM', FORMAT(ba.billing_account_id, '000000')) AS claim_number,
    CHOOSE((ba.billing_account_id % 2) + 1, 'Institutional','Professional') AS claim_type,
    DATEADD(DAY, 1 + (ba.billing_account_id % 5), ba.billing_start_date) AS submission_date,
    CHOOSE((ba.billing_account_id % 5) + 1,
        'Submitted','Processed','Paid','Denied','Pending'
    ) AS claim_status,
    ba.total_charges_amount AS total_charge,
    CAST(ba.total_charges_amount * 0.9 AS DECIMAL(10,2)) AS total_allowed,
    ba.total_paid_amount AS total_paid,
    ba.total_patient_responsibility AS total_patient_resp
FROM billing_account ba
JOIN insurance_policy ip
  ON ip.patient_id = ba.patient_id;

------------------------------------------------------------
-- 10) claim_line (20,000; 1 per claim)
------------------------------------------------------------
INSERT INTO claim_line (
    claim_id,
    encounter_charge_id,
    line_number,
    cpt_code,
    icd_diagnosis_code,
    units,
    line_charge,
    line_allowed,
    line_paid,
    line_patient_resp
)
SELECT
    c.claim_id,
    ec.encounter_charge_id,
    1 AS line_number,
    cm.cpt_code,
    CHOOSE((c.claim_id % 6) + 1,
        'R07.9',   -- Chest pain, unspecified
        'J18.9',   -- Pneumonia, unspecified
        'I10',     -- Hypertension
        'E11.9',   -- Type 2 DM
        'M54.5',   -- Low back pain
        'R51.9'    -- Headache
    ) AS icd_diagnosis_code,
    ec.quantity AS units,
    ec.net_amount AS line_charge,
    CAST(ec.net_amount * 0.9 AS DECIMAL(10,2)) AS line_allowed,
    CAST(ec.net_amount * 0.75 AS DECIMAL(10,2)) AS line_paid,
    CAST(ec.net_amount * 0.25 AS DECIMAL(10,2)) AS line_patient_resp
FROM claim c
JOIN billing_account ba ON ba.billing_account_id = c.billing_account_id
JOIN encounter e ON e.encounter_id = ba.encounter_id
JOIN encounter_charge ec ON ec.encounter_id = e.encounter_id
JOIN charge_master cm ON cm.charge_code = ec.charge_code;

------------------------------------------------------------
-- 11) payment (20,000; 1 per claim)
------------------------------------------------------------
INSERT INTO payment (
    billing_account_id,
    source_type,
    payer_id,
    payment_date,
    payment_amount
)
SELECT
    c.billing_account_id,
    CHOOSE((c.claim_id % 3) + 1, 'Insurance','Patient','Insurance') AS source_type,
    c.payer_id,
    DATEADD(DAY, 10 + (c.claim_id % 10), c.submission_date) AS payment_date,
    c.total_paid AS payment_amount
FROM claim c;

------------------------------------------------------------
-- 12) adjustment_reason (20 codes)
------------------------------------------------------------
INSERT INTO adjustment_reason (
    adjustment_reason_code,
    description
)
SELECT
    CONCAT('AR', FORMAT(n, '0000')) AS adjustment_reason_code,
    CHOOSE((n % 6) + 1,
        'Contractual adjustment',
        'Prompt pay discount',
        'Charity care',
        'Bad debt write-off',
        'Bundled service adjustment',
        'Other payer adjustment'
    ) + ' #' + CAST(n AS VARCHAR(10)) AS description
FROM #Numbers
WHERE n <= 20;

------------------------------------------------------------
-- 13) denial_reason (20 codes)
------------------------------------------------------------
INSERT INTO denial_reason (
    denial_reason_code,
    description
)
SELECT
    CONCAT('DR', FORMAT(n, '0000')) AS denial_reason_code,
    CHOOSE((n % 6) + 1,
        'Non-covered service',
        'Not medically necessary',
        'Missing or invalid authorization',
        'Duplicate claim',
        'Patient not eligible',
        'Timely filing exceeded'
    ) + ' #' + CAST(n AS VARCHAR(10)) AS description
FROM #Numbers
WHERE n <= 20;

------------------------------------------------------------
-- 14) payment_application (20,000; 1 per claim_line)
------------------------------------------------------------
INSERT INTO payment_application (
    payment_id,
    claim_id,
    claim_line_id,
    applied_amount,
    adjustment_amount,
    adjustment_reason_code
)
SELECT
    p.payment_id,
    c.claim_id,
    cl.claim_line_id,
    cl.line_paid AS applied_amount,
    CAST(cl.line_allowed - cl.line_paid AS DECIMAL(10,2)) AS adjustment_amount,
    (SELECT TOP 1 adjustment_reason_code
     FROM adjustment_reason ar
     ORDER BY CHECKSUM(ar.adjustment_reason_code, cl.claim_line_id)) AS adjustment_reason_code
FROM payment p
JOIN claim c
  ON c.billing_account_id = p.billing_account_id
JOIN claim_line cl
  ON cl.claim_id = c.claim_id;

------------------------------------------------------------
-- 15) denial (~10,000; about half the claim_lines)
------------------------------------------------------------
INSERT INTO denial (
    claim_id,
    claim_line_id,
    denial_date,
    denial_reason_code,
    denied_amount,
    appeal_status
)
SELECT
    cl.claim_id,
    cl.claim_line_id,
    DATEADD(DAY, 15 + (cl.claim_line_id % 7), c.submission_date) AS denial_date,
    (SELECT TOP 1 denial_reason_code
     FROM denial_reason dr
     ORDER BY CHECKSUM(dr.denial_reason_code, cl.claim_line_id)) AS denial_reason_code,
    CAST(cl.line_charge * 0.3 AS DECIMAL(10,2)) AS denied_amount,
    CHOOSE((cl.claim_line_id % 3) + 1,
        'Not_Appealed','Pending','Appealed') AS appeal_status
FROM claim_line cl
JOIN claim c ON c.claim_id = cl.claim_id
WHERE cl.claim_id % 2 = 0;


SELECT * FROM patients;

SELECT * FROM insurance_payer;

SELECT * FROM insurance_policy;

SELECT * FROM physician;

SELECT * FROM encounter;

SELECT * FROM charge_master;

SELECT * FROM encounter_charge;

SELECT * FROM billing_account;

SELECT * FROM claim;

SELECT * FROM claim_line;

SELECT * FROM payment;

SELECT * FROM adjustment_reason;

SELECT * FROM denial_reason;

SELECT * FROM payment_application;

SELECT * FROM denial;