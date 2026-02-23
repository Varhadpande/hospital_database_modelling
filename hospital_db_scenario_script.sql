use hospital_db;

CREATE OR ALTER PROCEDURE usp_GetClaimSummaryDynamic
    @PayerNameLike   VARCHAR(100) = NULL,
    @MinSubmission   DATE         = NULL,
    @MaxSubmission   DATE         = NULL,
    @StatusList      VARCHAR(200) = NULL   -- comma‑separated: 'Paid,Denied'
AS
BEGIN
    SET NOCOUNT ON;

    -- Temp table to hold final result
    CREATE TABLE #ClaimSummary (
        payer_name          VARCHAR(100),
        claim_status        VARCHAR(30),
        claim_count         INT,
        total_charge        DECIMAL(18,2),
        total_allowed       DECIMAL(18,2),
        total_paid          DECIMAL(18,2),
        total_patient_resp  DECIMAL(18,2)
    );

    DECLARE @sql NVARCHAR(MAX) = N'
        INSERT INTO #ClaimSummary (
            payer_name, claim_status, claim_count,
            total_charge, total_allowed, total_paid, total_patient_resp
        )
        SELECT
            ip.payer_name,
            c.claim_status,
            COUNT(*)                           AS claim_count,
            SUM(c.total_charge)                AS total_charge,
            SUM(c.total_allowed)               AS total_allowed,
            SUM(c.total_paid)                  AS total_paid,
            SUM(c.total_patient_resp)          AS total_patient_resp
        FROM claim c
        JOIN insurance_payer ip
          ON ip.payer_id = c.payer_id
        WHERE 1 = 1 ';

    -- dynamic filters
    IF @PayerNameLike IS NOT NULL
        SET @sql += N' AND ip.payer_name LIKE @PayerNameLike ';

    IF @MinSubmission IS NOT NULL
        SET @sql += N' AND c.submission_date >= @MinSubmission ';

    IF @MaxSubmission IS NOT NULL
        SET @sql += N' AND c.submission_date <= @MaxSubmission ';

    IF @StatusList IS NOT NULL
        SET @sql += N' AND c.claim_status IN (SELECT value FROM STRING_SPLIT(@StatusList, '','')) ';

    SET @sql += N'
        GROUP BY ip.payer_name, c.claim_status;
    ';

    EXEC sp_executesql
        @sql,
        N'@PayerNameLike VARCHAR(100),
          @MinSubmission DATE,
          @MaxSubmission DATE,
          @StatusList    VARCHAR(200)',
        @PayerNameLike = @PayerNameLike,
        @MinSubmission = @MinSubmission,
        @MaxSubmission = @MaxSubmission,
        @StatusList    = @StatusList;

    SELECT * FROM #ClaimSummary ORDER BY payer_name, claim_status;
END;
GO

EXEC usp_GetClaimSummaryDynamic
    @PayerNameLike = '%PAYER_00%',
    @MinSubmission = '2026-01-01',
    @MaxSubmission = '2026-12-31',
    @StatusList    = 'Paid,Denied';


-- 1) Create the user-defined table type (run this first, once)
IF TYPE_ID('dbo.PatientMrnList') IS NOT NULL
    DROP TYPE dbo.PatientMrnList;
GO

CREATE TYPE dbo.PatientMrnList AS TABLE (
    hospital_mrn VARCHAR(50) NOT NULL
);
GO

-- 2) Now create the stored procedure that uses the type
CREATE OR ALTER PROCEDURE usp_GetPatientEncounterDetails
    @PatientList dbo.PatientMrnList READONLY
AS
BEGIN
    SET NOCOUNT ON;

    -- Temp table for result
    CREATE TABLE #EncounterDetail (
        hospital_mrn       VARCHAR(50),
        patient_id         INT,
        encounter_id       INT,
        encounter_type     VARCHAR(50),
        admission_datetime DATETIME2,
        discharge_datetime DATETIME2,
        charge_code        VARCHAR(50),
        description        VARCHAR(200),
        units              INT,
        line_amount        DECIMAL(10,2)
    );

    INSERT INTO #EncounterDetail (
        hospital_mrn,
        patient_id,
        encounter_id,
        encounter_type,
        admission_datetime,
        discharge_datetime,
        charge_code,
        description,
        units,
        line_amount
    )
    SELECT
        p.hospital_mrn,
        p.patient_id,
        e.encounter_id,
        e.encounter_type,
        e.admission_datetime,
        e.discharge_datetime,
        ec.charge_code,
        cm.description,
        ec.quantity,
        ec.net_amount
    FROM @PatientList pl
    JOIN patients p
      ON p.hospital_mrn = pl.hospital_mrn
    JOIN encounter e
      ON e.patient_id = p.patient_id
    JOIN encounter_charge ec
      ON ec.encounter_id = e.encounter_id
    JOIN charge_master cm
      ON cm.charge_code = ec.charge_code;

    SELECT * FROM #EncounterDetail
    ORDER BY hospital_mrn, encounter_id;
END;
GO

DECLARE @P dbo.PatientMrnList;

INSERT INTO @P (hospital_mrn)
VALUES ('MRN100000'), ('MRN100001'), ('MRN100002');

EXEC usp_GetPatientEncounterDetails @PatientList = @P;



CREATE OR ALTER VIEW v_PayerPerformance AS
SELECT
    ip.payer_id,
    ip.payer_name,
    COUNT(DISTINCT c.claim_id)              AS claim_count,
    SUM(c.total_charge)                     AS total_charge,
    SUM(c.total_paid)                       AS total_paid,
    SUM(c.total_patient_resp)               AS total_patient_resp,
    SUM(d.denied_amount)                    AS total_denied_amount
FROM insurance_payer ip
LEFT JOIN claim c
  ON c.payer_id = ip.payer_id
LEFT JOIN denial d
  ON d.claim_id = c.claim_id
GROUP BY ip.payer_id, ip.payer_name;
GO

CREATE OR ALTER PROCEDURE usp_GetTopPayersByMetric
    @Metric       VARCHAR(50) = 'total_charge',  -- or 'total_paid', 'total_denied'
    @TopN         INT         = 10
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Result TABLE (
        payer_id           INT,
        payer_name         VARCHAR(100),
        claim_count        INT,
        total_charge       DECIMAL(18,2),
        total_paid         DECIMAL(18,2),
        total_patient_resp DECIMAL(18,2),
        total_denied_amount DECIMAL(18,2)
    );

    IF @Metric = 'total_paid'
    BEGIN
        INSERT INTO @Result
        SELECT TOP (@TopN) *
        FROM v_PayerPerformance
        ORDER BY total_paid DESC;
    END
    ELSE IF @Metric = 'total_denied'
    BEGIN
        INSERT INTO @Result
        SELECT TOP (@TopN) *
        FROM v_PayerPerformance
        ORDER BY total_denied_amount DESC;
    END
    ELSE  -- default: total_charge
    BEGIN
        INSERT INTO @Result
        SELECT TOP (@TopN) *
        FROM v_PayerPerformance
        ORDER BY total_charge DESC;
    END

    SELECT * FROM @Result ORDER BY payer_name;
END;
GO


EXEC usp_GetTopPayersByMetric @Metric = 'total_denied', @TopN = 5;
