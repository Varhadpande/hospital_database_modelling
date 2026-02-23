use hospital_db;
go

/* 

The code below contain scenarios from the below topics and concepts

1. Views and aggregation
Monthly claim summaries per payer (v_claim_payer_summary, v_patient_billing_overview, v_payer_denial_profile, v_claim_basic).

2. Stored procedures for reporting/analytics
Payer performance, encounter/billing windows, patient 360 view, denial profiles, claim aging, ED utilization, underpaid claims, claim dashboards, payer mix by age band.

3. Temporary tables
Used in many procs for intermediate results: #summary, #result, #patient_360, #profile, #aging, #daily_ed, #claims, #dashboard, #qc, #idx_frag.

4. Table variables
In‑memory tables inside procedures for small result sets (e.g., @t, @params).

5. Dynamic SQL
sp_executesql with parameterized filters for dates, payer name, status lists, departments, and tolerance thresholds.

6. Window functions and ranking
Rolling 7‑day ED counts (sum() over rows between preceding) and dense_rank() for underpaid claims.

7. Error handling and logging
try/catch, custom error_log table, and re‑throwing errors (;throw) in usp_safe_insert_claim.

8. Business‑rule validation
Foreign key existence checks before inserting claims (billing account, policy, payer).

9. Triggers
Audit trigger for claim changes (trg_claim_update_audit).
Business rule trigger to prevent deleting paid claims (trg_claim_prevent_delete_if_paid).

10. Audit tables
claim_audit to track status and payment changes.

11. Staging and upsert patterns
Staging table stg_charge_master and upsert procedure usp_upsert_charge_master_from_staging (update + insert).

12. User-defined functions
Scalar function fn_get_age_band to classify patients into age bands.

13. Function + procedure combination
Using fn_get_age_band inside usp_payer_mix_using_age_band for grouped reporting.

14. Index fragmentation analysis
Read‑only fragmentation report via sys.dm_db_index_physical_stats (usp_show_index_fragmentation).

15. Index maintenance
Automatic reorganize/rebuild of fragmented indexes with thresholds (usp_handle_index_fragmentation).
*/

-- 1. Monthly Payer Summary (Temporary Table + Views)

/*
You want to see, for each insurance company, how much was billed and how much was paid every month in a given year. 
The view groups all claims by payer and calendar month, calculating the total charges and payments. 
The stored procedure then filters this view to the year you care about, puts the results into a temporary table (so it’s easy to extend later), and returns a month‑by‑month summary for each payer.
*/

create or alter view v_claim_payer_summary as
select
    c.payer_id,
    ip.payer_name,
    datefromparts(year(c.submission_date), month(c.submission_date), 1) as month_start,
    sum(c.total_charge) as total_charge,
    sum(c.total_paid)  as total_paid
from claim c
join insurance_payer ip on ip.payer_id = c.payer_id
group by
    c.payer_id,
    ip.payer_name,
    year(c.submission_date),
    month(c.submission_date);
go

create or alter procedure usp_get_monthly_payer_summary
    @year int
as
begin
    set nocount on;

    create table #summary (
        payer_name   varchar(100),
        month_start  date,
        total_charge decimal(18,2),
        total_paid   decimal(18,2)
    );

    insert into #summary (payer_name, month_start, total_charge, total_paid)
    select
        payer_name,
        month_start,
        total_charge,
        total_paid
    from v_claim_payer_summary
    where year(month_start) = @year;

    select * from #summary
    order by payer_name, month_start;
end;
go



-- 2. Payer Performance with Thresholds (Table Variable + Views)

/*
You want to know which insurers bring in the most money. 
The stored procedure first calculates, per payer, how many claims they have and how much total money was billed and paid. 
It stores this in an in‑memory table. 
Then it filters to only show payers whose total charges are above a threshold you choose, so you can focus on your biggest business partners.
*/

create or alter procedure usp_get_payer_performance_with_threshold
    @min_total_charge decimal(18,2)
as
begin
    set nocount on;

    declare @t table (
        payer_name    varchar(100),
        claim_count   int,
        total_charge  decimal(18,2),
        total_paid    decimal(18,2)
    );

    insert into @t (payer_name, claim_count, total_charge, total_paid)
    select
        ip.payer_name,
        count(c.claim_id),
        sum(c.total_charge),
        sum(c.total_paid)
    from claim c
    join insurance_payer ip on ip.payer_id = c.payer_id
    group by ip.payer_name;

    select *
    from @t
    where total_charge >= @min_total_charge
    order by total_charge desc;
end;
go


-- 3. Dynamic date window for encounter and billing (dynamic sql + temporary table)

/*
You want a report of visits (encounters) and their billing information, but with flexible date filters that end users may or may not provide. 
The stored procedure builds a query as text (dynamic SQL) that adds “from date” and “to date” filters only if those parameters are supplied. 
It loads the filtered results into a temporary table and then returns all encounters and their associated billing numbers (charges and payments) for that time window.
*/

create or alter procedure usp_get_encounter_billing_window
    @start_date date = null,
    @end_date   date = null
as
begin
    set nocount on;

    create table #result (
        encounter_id      int,
        patient_id        int,
        encounter_type    varchar(50),
        billing_account_id int,
        total_charges     decimal(18,2),
        total_paid        decimal(18,2)
    );

    declare @sql nvarchar(max) = '
        insert into #result (encounter_id, patient_id, encounter_type, billing_account_id, total_charges, total_paid)
        select
            e.encounter_id,
            e.patient_id,
            e.encounter_type,
            ba.billing_account_id,
            ba.total_charges_amount,
            ba.total_paid_amount
        from encounter e
        join billing_account ba on ba.encounter_id = e.encounter_id
        where 1 = 1 ';

    if @start_date is not null
        set @sql += ' and cast(e.admission_datetime as date) >= @start_date ';

    if @end_date is not null
        set @sql += ' and cast(e.admission_datetime as date) <= @end_date ';

    exec sp_executesql
        @sql,
        N'@start_date date, @end_date date',
        @start_date = @start_date,
        @end_date   = @end_date;

    select * from #result order by encounter_id;
end;
go

-- 4. Patient 360 mini report (View + Temporary Table)

/* 
You want a quick “snapshot” of a patient: how many billing accounts they have, how much has been charged and paid, and their latest visit. 
The view summarizes the number of billing accounts and total dollars per patient. The stored procedure takes a patient’s MRN, uses that view, looks up their most recent encounter, 
and returns a single compact row with all of this, giving a simple 360‑degree billing snapshot.
*/

create or alter view v_patient_billing_overview as
select
    p.patient_id,
    p.hospital_mrn,
    count(distinct ba.billing_account_id) as account_count,
    sum(ba.total_charges_amount)          as total_charges,
    sum(ba.total_paid_amount)             as total_paid
from patients p
left join billing_account ba on ba.patient_id = p.patient_id
group by p.patient_id, p.hospital_mrn;
go

create or alter procedure usp_get_patient_360
    @hospital_mrn varchar(50)
as
begin
    set nocount on;

    create table #patient_360 (
        hospital_mrn     varchar(50),
        account_count    int,
        total_charges    decimal(18,2),
        total_paid       decimal(18,2),
        last_encounter_id int
    );

    insert into #patient_360 (
        hospital_mrn, account_count, total_charges, total_paid, last_encounter_id
    )
    select
        v.hospital_mrn,
        v.account_count,
        v.total_charges,
        v.total_paid,
        max(e.encounter_id)
    from v_patient_billing_overview v
    left join encounter e on e.patient_id = v.patient_id
    where v.hospital_mrn = @hospital_mrn
    group by v.hospital_mrn, v.account_count, v.total_charges, v.total_paid;

    select * from #patient_360;
end;
go


-- 5. Payer-specific denial profile (Temporary Table + View)

/*
You want to understand why each payer is denying money. The view summarizes, for every payer and denial reason code, how many denials occurred and how much money was denied. 
The stored procedure lets you optionally filter by payer name (e.g., a single insurer) and returns a table that shows, per denial reason, how many times it happened and the total dollars denied. 
This feels like a “denial dashboard” for each insurer.
*/

create or alter view v_payer_denial_profile as
select
    ip.payer_id,
    ip.payer_name,
    dr.denial_reason_code,
    dr.description as denial_reason_desc,
    sum(d.denied_amount) as total_denied_amount,
    count(d.denial_id)   as denial_count
from insurance_payer ip
left join claim c on c.payer_id = ip.payer_id
left join denial d on d.claim_id = c.claim_id
left join denial_reason dr on dr.denial_reason_code = d.denial_reason_code
group by ip.payer_id, ip.payer_name, dr.denial_reason_code, dr.description;
go

create or alter procedure usp_get_payer_denial_profile
    @payer_name_like varchar(100) = null
as
begin
    set nocount on;

    create table #profile (
        payer_name         varchar(100),
        denial_reason_code varchar(20),
        denial_reason_desc varchar(200),
        total_denied_amount decimal(18,2),
        denial_count       int
    );

    insert into #profile
    select
        payer_name,
        denial_reason_code,
        denial_reason_desc,
        total_denied_amount,
        denial_count
    from v_payer_denial_profile
    where (@payer_name_like is null or payer_name like @payer_name_like);

    select * from #profile
    order by payer_name, total_denied_amount desc;
end;
go


-- 6. Dynamic top services by department (Dynamic Sql + Table Variable)

/*
You want a ranked list of procedures or services that bring in the most revenue, optionally for a specific department. 
The procedure builds a query text that says “find the top N procedures by revenue, and if a department filter is provided, add that condition.” 
It stores the results in a small in‑memory table and returns the most lucrative services, which is helpful for understanding which procedures drive income in each department.
*/

create or alter procedure usp_get_top_services_by_department
    @department_like varchar(100) = null,
    @top_n           int          = 10
as
begin
    set nocount on;

    declare @t table (
        charge_code varchar(50),
        description varchar(200),
        department  varchar(100),
        total_units int,
        total_rev   decimal(18,2)
    );

    declare @sql nvarchar(max) = '
        insert into @t (charge_code, description, department, total_units, total_rev)
        select top (@top_n)
            cm.charge_code,
            cm.description,
            cm.department,
            sum(ec.quantity) as total_units,
            sum(ec.net_amount) as total_rev
        from encounter_charge ec
        join charge_master cm on cm.charge_code = ec.charge_code
        where 1 = 1 ';

    if @department_like is not null
        set @sql += ' and cm.department like @department_like ';

    set @sql += '
        group by cm.charge_code, cm.description, cm.department
        order by total_rev desc;';

    exec sp_executesql
        @sql,
        N'@top_n int, @department_like varchar(100), @t table (charge_code varchar(50), description varchar(200), department varchar(100), total_units int, total_rev decimal(18,2)) readonly',
        @top_n = @top_n,
        @department_like = @department_like,
        @t = @t;

    select * from @t order by total_rev desc;
end;
go


-- 7. Claim aging buckets (Temporary Table + Views)

/*
You want to see unpaid claims grouped by how old they are, like “0–29 days, 30–59 days, etc.” 
The procedure calculates, for each claim, the number of days since it was submitted, assigns it into an age bucket, and stores that in a temporary table. 
It then summarizes how many claims and how much money is in each bucket, which is the classic “accounts receivable aging” view finance and revenue cycle teams use..
*/

create or alter procedure usp_get_claim_aging
    @as_of_date date
as
begin
    set nocount on;

    create table #aging (
        claim_id   int,
        claim_number varchar(50),
        age_days   int,
        bucket     varchar(20),
        total_charge decimal(18,2),
        total_paid   decimal(18,2)
    );

    insert into #aging (
        claim_id, claim_number, age_days, bucket, total_charge, total_paid
    )
    select
        c.claim_id,
        c.claim_number,
        datediff(day, c.submission_date, @as_of_date) as age_days,
        case
            when datediff(day, c.submission_date, @as_of_date) < 30 then '0-29'
            when datediff(day, c.submission_date, @as_of_date) < 60 then '30-59'
            when datediff(day, c.submission_date, @as_of_date) < 90 then '60-89'
            else '90+'
        end as bucket,
        c.total_charge,
        c.total_paid
    from claim c;

    select bucket,
           count(*) as claim_count,
           sum(total_charge) as total_charge,
           sum(total_paid)   as total_paid
    from #aging
    group by bucket
    order by bucket;
end;
go

-- 8. Rolling 7‑day ED utilization (Temporary table + Window functions)

/*
You want to track how busy the emergency department is over time, smoothed over a week. 
The procedure counts the number of ED visits per day and stores those counts in a temporary table. 
Then it uses a windowing calculation to compute, for each day, the total number of ED visits in the last 7 days combined. 
The result shows whether ED volume is trending up or down, not just day‑by‑day spikes.
*/

create or alter procedure usp_rolling_ed_utilization
as
begin
    set nocount on;

    -- temp table to store daily ed counts
    create table #daily_ed (
        day_date   date,
        ed_count   int,
        rolling_7d int
    );

    insert into #daily_ed (day_date, ed_count)
    select
        cast(e.admission_datetime as date) as day_date,
        count(*) as ed_count
    from encounter e
    where e.encounter_type = 'ed'
    group by cast(e.admission_datetime as date);

    -- compute rolling 7 day sum
    update d
    set rolling_7d = x.rolling_sum
    from #daily_ed d
    join (
        select
            day_date,
            sum(ed_count) over (
                order by day_date
                rows between 6 preceding and current row
            ) as rolling_sum
        from #daily_ed
    ) x on x.day_date = d.day_date;

    select * from #daily_ed order by day_date;
end;
go


-- 9. Finding underpaid high‑value claims (Temporary table + Ranking)

/*
You want to find big claims where the payer isn’t paying much. 
The procedure looks at claims above a certain dollar amount, computes a “payment ratio” (paid ÷ charged) for each, and ranks them from worst to best. 
It stores this in a temporary table and returns the worst‑paid 20 claims. This helps staff focus on the largest, most underpaid claims to investigate and appeal.
*/

create or alter procedure usp_find_underpaid_high_value_claims
    @min_charge decimal(18,2) = 5000
as
begin
    set nocount on;

    create table #claims (
        claim_id       int,
        claim_number   varchar(50),
        payer_name     varchar(100),
        total_charge   decimal(18,2),
        total_paid     decimal(18,2),
        pay_ratio      decimal(18,4),
        pay_rank       int
    );

    insert into #claims (
        claim_id, claim_number, payer_name, total_charge, total_paid, pay_ratio, pay_rank
    )
    select
        c.claim_id,
        c.claim_number,
        ip.payer_name,
        c.total_charge,
        c.total_paid,
        case when c.total_charge = 0 then 0 else c.total_paid / c.total_charge end as pay_ratio,
        dense_rank() over (order by case when c.total_charge = 0 then 1 else c.total_paid / c.total_charge end) as pay_rank
    from claim c
    join insurance_payer ip on ip.payer_id = c.payer_id
    where c.total_charge >= @min_charge;

    select *
    from #claims
    where pay_rank <= 20
    order by pay_ratio asc, total_charge desc;
end;
go


-- 10. Multi-payer, Multi-Status Dashboard (Stored procedure + View + Temporary table + Dynamic sql)

/*
You want a flexible dashboard showing claim counts and dollars by payer, claim status (e.g., submitted, paid, denied), and year. 
A view exposes basic claim fields, and the stored procedure builds a query that adds optional filters for payer name, claim statuses, and year. 
It aggregates the results into a temporary table and returns a neat summary that can feed dashboards like “Paid vs Denied by payer for 2025.”
*/

-- view for base claim metrics
create or alter view v_claim_basic as
select
    c.claim_id,
    c.billing_account_id,
    c.payer_id,
    c.claim_status,
    c.submission_date,
    c.total_charge,
    c.total_paid
from claim c;
go

create or alter procedure usp_claim_dashboard
    @payer_name_like varchar(100) = null,
    @status_list     varchar(200) = null,   -- 'paid,denied'
    @year            int = null
as
begin
    set nocount on;

    create table #dashboard (
        payer_name   varchar(100),
        claim_status varchar(30),
        year_val     int,
        claim_count  int,
        total_charge decimal(18,2),
        total_paid   decimal(18,2)
    );

    declare @sql nvarchar(max) = '
        insert into #dashboard (payer_name, claim_status, year_val, claim_count, total_charge, total_paid)
        select
            ip.payer_name,
            v.claim_status,
            year(v.submission_date) as year_val,
            count(*) as claim_count,
            sum(v.total_charge) as total_charge,
            sum(v.total_paid)   as total_paid
        from v_claim_basic v
        join insurance_payer ip on ip.payer_id = v.payer_id
        where 1 = 1 ';

    if @payer_name_like is not null
        set @sql += ' and ip.payer_name like @payer_name_like ';

    if @status_list is not null
        set @sql += ' and v.claim_status in (select value from string_split(@status_list, '','')) ';

    if @year is not null
        set @sql += ' and year(v.submission_date) = @year ';

    set @sql += '
        group by ip.payer_name, v.claim_status, year(v.submission_date);';

    exec sp_executesql
        @sql,
        N'@payer_name_like varchar(100), @status_list varchar(200), @year int',
        @payer_name_like = @payer_name_like,
        @status_list     = @status_list,
        @year            = @year;

    select * from #dashboard
    order by payer_name, year_val, claim_status;
end;
go

-- 11. Encounter & Claim quality check with dynamic tolerance (Stored procedure + Temporary table + Table variable + Dynamic sql)

/*
You want to make sure that the total of all charges recorded for a visit (encounter) roughly matches the total charges on the claim that was sent to the payer. 
The procedure calculates, per encounter, the sum of charges vs the claim total, computes the difference and the percentage difference, and filters to only show encounters where the gap 
exceeds a tolerance you define (e.g., more than 5%). 
It highlights suspicious cases where billing and claims don’t line up, which might indicate data or process issues.
*/

create or alter procedure usp_encounter_claim_quality_check
    @tolerance_pct decimal(5,2) = 5.0  -- allowed difference %
as
begin
    set nocount on;

    -- table variable holds tolerance as fractional value
    declare @params table (
        tolerance_fraction decimal(10,4)
    );
    insert into @params values (@tolerance_pct / 100.0);

    create table #qc (
        encounter_id           int,
        billing_account_id     int,
        total_encounter_charge decimal(18,2),
        total_claim_charge     decimal(18,2),
        diff_amount            decimal(18,2),
        diff_pct               decimal(10,4)
    );

    declare @sql nvarchar(max) = '
        insert into #qc (
            encounter_id, billing_account_id,
            total_encounter_charge, total_claim_charge,
            diff_amount, diff_pct
        )
        select
            e.encounter_id,
            ba.billing_account_id,
            sum(ec.net_amount) as total_encounter_charge,
            c.total_charge     as total_claim_charge,
            c.total_charge - sum(ec.net_amount) as diff_amount,
            case when sum(ec.net_amount) = 0 then 0
                 else (c.total_charge - sum(ec.net_amount)) / sum(ec.net_amount)
            end as diff_pct
        from encounter e
        join encounter_charge ec on ec.encounter_id = e.encounter_id
        join billing_account ba on ba.encounter_id = e.encounter_id
        join claim c on c.billing_account_id = ba.billing_account_id
        group by e.encounter_id, ba.billing_account_id, c.total_charge
        having abs(
            case when sum(ec.net_amount) = 0 then 0
                 else (c.total_charge - sum(ec.net_amount)) / sum(ec.net_amount)
            end
        ) > (select top 1 tolerance_fraction from @params);';

    exec sp_executesql
        @sql,
        N'@params table (tolerance_fraction decimal(10,4)) readonly',
        @params = @params;

    select * from #qc
    order by abs(diff_pct) desc;
end;
go


-- 12. Safe claim insert with validation and error log (Stored procedure + Error handling + Simple logging)

/*
You want to safely create a claim for a billing account without breaking data rules, and you want a record if something goes wrong. 
The procedure checks that the billing account, policy, and payer all exist; if any are missing, it raises an error. 
If everything is valid, it inserts a new claim, calculates the allowed amount and expected patient responsibility, and sets the status to “submitted.” 
If any error happens in this process, a try/catch block records the error and procedure name in an error_log table and rethrows the error so the caller knows something failed.
*/

-- creating error log table first

if object_id('dbo.error_log') is null
begin
    create table dbo.error_log (
        error_id      int identity(1,1) primary key,
        proc_name     sysname,
        error_message nvarchar(4000),
        error_time    datetime2 default sysdatetime()
    );
end;
go

create or alter procedure usp_safe_insert_claim
    @billing_account_id int,
    @policy_id          int,
    @payer_id           int,
    @claim_type         varchar(30),
    @submission_date    date
as
begin
    set nocount on;

    begin try
        -- basic validation
        if not exists (select 1 from billing_account where billing_account_id = @billing_account_id)
            raiserror('invalid billing_account_id', 16, 1);

        if not exists (select 1 from insurance_policy where policy_id = @policy_id)
            raiserror('invalid policy_id', 16, 1);

        if not exists (select 1 from insurance_payer where payer_id = @payer_id)
            raiserror('invalid payer_id', 16, 1);

        insert into claim (
            billing_account_id, policy_id, payer_id,
            claim_number, claim_type, submission_date,
            claim_status, total_charge, total_allowed,
            total_paid, total_patient_resp
        )
        select
            @billing_account_id,
            @policy_id,
            @payer_id,
            concat('clm_safe_', format(@billing_account_id, '000000')),  -- simpler, no claim_id
            @claim_type,
            @submission_date,
            'submitted',
            ba.total_charges_amount,
            ba.total_charges_amount * 0.9,
            0,
            ba.total_charges_amount * 0.1
        from billing_account ba
        where ba.billing_account_id = @billing_account_id;
    end try
    begin catch
        insert into dbo.error_log (proc_name, error_message)
        values ('usp_safe_insert_claim', error_message());

        ;throw;
    end catch;
end;
go


-- 13. Audit trigger on claim changes (Triggers)

/*
You want a history of important changes to a claim, especially status and paid amount, without asking every user to log it manually. 
The trigger runs after a claim row is updated and compares the “before” and “after” values. 
If either the claim status or the total paid amount changed, it inserts a row into claim_audit with the old and new values, the time of change, and the user. 
This gives you an automatic audit trail for key financial events.
*/

-- audit table
if object_id('dbo.claim_audit') is null
begin
    create table dbo.claim_audit (
        audit_id        int identity(1,1) primary key,
        claim_id        int,
        old_status      varchar(30),
        new_status      varchar(30),
        old_total_paid  decimal(18,2),
        new_total_paid  decimal(18,2),
        changed_at      datetime2 default sysdatetime(),
        changed_by      sysname    default suser_sname()
    );
end;
go

-- trigger
if object_id('dbo.trg_claim_update_audit') is not null
    drop trigger dbo.trg_claim_update_audit;
go

create trigger dbo.trg_claim_update_audit
on dbo.claim
after update
as
begin
    set nocount on;

    insert into dbo.claim_audit (
        claim_id,
        old_status, new_status,
        old_total_paid, new_total_paid
    )
    select
        d.claim_id,
        d.claim_status,
        i.claim_status,
        d.total_paid,
        i.total_paid
    from deleted d
    join inserted i on i.claim_id = d.claim_id
    where (d.claim_status <> i.claim_status
           or d.total_paid <> i.total_paid);
end;
go

-- 14. Prevent deletion of paid claims (Triggers)

/*
You want to prevent accidental or improper deletion of claims that already have money applied. 
The trigger intercepts any attempt to delete a claim. It checks whether there are payments associated with the claim’s billing account. 
If there are, it raises an error and rolls back the delete, blocking the operation. If not, it proceeds to delete the claim. 
This protects financial integrity and compliance by ensuring paid claims are not silently removed.
*/

if object_id('dbo.trg_claim_prevent_delete_if_paid') is not null
    drop trigger dbo.trg_claim_prevent_delete_if_paid;
go

create trigger dbo.trg_claim_prevent_delete_if_paid
on dbo.claim
instead of delete
as
begin
    set nocount on;

    -- check for any payment linked to deleted claim's billing_account
    if exists (
        select 1
        from deleted d
        join billing_account ba on ba.billing_account_id = d.billing_account_id
        join payment p on p.billing_account_id = ba.billing_account_id
    )
    begin
        raiserror('cannot delete claims that have payments.', 16, 1);
        rollback transaction;
        return;
    end;

    -- safe to delete
    delete c
    from claim c
    join deleted d on d.claim_id = c.claim_id;
end;
go


-- 15. Inner join–based upsert into charge_master (Merge)

/*
You want to update your price list (charge master) from an external file without duplicating or losing entries. 
A staging table holds the new/updated codes and prices. The procedure first updates any existing rows in charge_master that match on charge_code, bringing descriptions and prices up to date. 
Then it inserts new charge_codes that are in staging but not yet in the main table. 
This pattern keeps your master price list in sync with the latest data.
*/

-- example staging table (run once)
if object_id('dbo.stg_charge_master') is null
begin
    create table dbo.stg_charge_master (
        charge_code  varchar(50) not null,
        description  varchar(200) not null,
        department   varchar(100) null,
        cpt_code     varchar(50) null,
        revenue_code varchar(50) null,
        unit_price   decimal(10,2) not null
    );
end;
go

create or alter procedure usp_upsert_charge_master_from_staging
as
begin
    set nocount on;

    /*
      logic:
      - step 1: update existing charges via inner join on charge_code
      - step 2: insert new charges that do not exist in target
      this avoids merge and uses simple join logic
    */

    -- step 1: update existing
    update cm
    set
        cm.description  = s.description,
        cm.department   = s.department,
        cm.cpt_code     = s.cpt_code,
        cm.revenue_code = s.revenue_code,
        cm.unit_price   = s.unit_price
    from charge_master cm
    inner join dbo.stg_charge_master s
        on s.charge_code = cm.charge_code;

    -- step 2: insert new codes
    insert into charge_master (
        charge_code,
        description,
        department,
        cpt_code,
        revenue_code,
        unit_price
    )
    select
        s.charge_code,
        s.description,
        s.department,
        s.cpt_code,
        s.revenue_code,
        s.unit_price
    from dbo.stg_charge_master s
    left join charge_master cm
        on cm.charge_code = s.charge_code
    where cm.charge_code is null;

    -- optional: clear staging table
    -- truncate table dbo.stg_charge_master;
end;
go


-- 16. Patient age bands

/*
You want to understand your payer mix by patient age group, but age calculation logic should live in one place. 
The function takes a date of birth, calculates the person’s age, and returns a label like “18–34” or “65–89”. 
The stored procedure joins patients, billing, claims, and payers, calls the function to assign each patient to an age band, and then sums claim counts and dollars per payer and age band. 
This helps you see, for example, how Medicare vs commercial plans vary across age groups.
*/

create or alter function dbo.fn_get_age_band
(
    @date_of_birth date
)
returns varchar(20)
as
begin
    declare @age int;

    if @date_of_birth is null
        return 'unknown';

    set @age = datediff(year, @date_of_birth, cast(getdate() as date));

    if dateadd(year, @age, @date_of_birth) > cast(getdate() as date)
        set @age = @age - 1;

    return case
        when @age < 0      then 'unknown'
        when @age < 18     then '0-17'
        when @age < 35     then '18-34'
        when @age < 50     then '35-49'
        when @age < 65     then '50-64'
        when @age < 90     then '65-89'
        else                 '90+'
    end;
end;
go

create or alter procedure usp_payer_mix_using_age_band
as
begin
    set nocount on;

    select
        dbo.fn_get_age_band(p.date_of_birth) as age_band,
        ip.payer_name,
        count(distinct c.claim_id)           as claim_count,
        sum(c.total_charge)                  as total_charge,
        sum(c.total_paid)                    as total_paid
    from patients p
    join billing_account ba on ba.patient_id = p.patient_id
    join claim c           on c.billing_account_id = ba.billing_account_id
    join insurance_payer ip on ip.payer_id = c.payer_id
    group by
        dbo.fn_get_age_band(p.date_of_birth),
        ip.payer_name
    order by age_band, total_charge desc;
end;
go


-- 17. Index Fragmentation Check

/*
Index fragmentation report
You want to know whether your database indexes (structures that speed up queries) are getting fragmented and hurting performance. 
The stored procedure calls a system function that measures fragmentation on indexes and then filters down to the main tables in your schema. 
It shows, for each index, how many pages it uses and what percentage is fragmented, sorted from worst to best. 
This is a diagnostic report for the DBA to see if any index needs maintenance.
*/

create or alter procedure usp_show_index_fragmentation
as
begin
    set nocount on;

    /*
      what this does:
      - looks at indexes on your main tables
      - uses sys.dm_db_index_physical_stats to get fragmentation %
      - returns a list of indexes sorted by fragmentation
    */

    select
        s.name  as schema_name,
        o.name  as table_name,
        ix.name as index_name,
        ips.index_id,
        ips.page_count,
        ips.avg_fragmentation_in_percent as avg_fragmentation_pct
    from sys.dm_db_index_physical_stats(
            db_id(),   -- current database
            null,      -- all objects
            null,      -- all indexes
            null,      -- all partitions
            null       -- default mode
         ) ips
    join sys.indexes ix
      on ix.object_id = ips.object_id
     and ix.index_id  = ips.index_id
    join sys.objects o
      on o.object_id = ips.object_id
    join sys.schemas s
      on s.schema_id = o.schema_id
    where
        o.type = 'U'  -- user tables
        and o.name in ('claim','encounter','billing_account','patients')
        and ix.name is not null
        and ips.page_count > 50    -- ignore tiny indexes
    order by
        ips.avg_fragmentation_in_percent desc,
        ips.page_count desc;
end;
go

exec usp_show_index_fragmentation;

go

-- 18. Index Fragmentation Handling

/*
Index fragmentation handling (reorganize vs rebuild)
You want an automatic way to clean up sloppy indexes without manually checking each one. 
The stored procedure first measures fragmentation on indexes for key tables and stores the results in a temporary table. 
Then it loops over any index whose fragmentation is above a “reorganize” threshold; for moderately fragmented indexes it runs a light “reorganize” command, 
and for heavily fragmented ones it runs a full “rebuild” command. 
It prints what it is doing for each index and finally shows a report, giving you a simple, automated index maintenance routine that keeps the database performing well.
*/

create or alter procedure usp_handle_index_fragmentation
    @frag_threshold_reorganize float = 10,   -- percent
    @frag_threshold_rebuild    float = 30    -- percent
as
begin
    set nocount on;

    /*
      logic:
      - get fragmentation for indexes on key tables
      - if avg_fragmentation_in_percent >= @frag_threshold_rebuild: rebuild
      - else if >= @frag_threshold_reorganize: reorganize
      - else: do nothing
    */

    if object_id('tempdb..#idx_frag') is not null
        drop table #idx_frag;

    create table #idx_frag (
        schema_name   sysname,
        table_name    sysname,
        index_name    sysname,
        index_id      int,
        avg_frag_pct  float,
        page_count    int
    );

    insert into #idx_frag (schema_name, table_name, index_name, index_id, avg_frag_pct, page_count)
    select
        s.name  as schema_name,
        o.name  as table_name,
        ix.name as index_name,
        ips.index_id,
        ips.avg_fragmentation_in_percent,
        ips.page_count
    from sys.dm_db_index_physical_stats(
            db_id(),      -- current database
            null,         -- all objects
            null,         -- all indexes
            null,          -- all partitions
			null
         ) ips
    join sys.indexes ix
      on ix.object_id = ips.object_id
     and ix.index_id  = ips.index_id
    join sys.objects o
      on o.object_id = ips.object_id
    join sys.schemas s
      on s.schema_id = o.schema_id
    where
        o.type = 'U'  -- user tables
        and o.name in ('patients','encounter','billing_account','claim','claim_line')
        and ix.name is not null
        and ips.page_count > 50;  -- ignore very small indexes

    declare
        @schema_name sysname,
        @table_name  sysname,
        @index_name  sysname,
        @idx_id      int,
        @frag        float,
        @sql         nvarchar(max);

    declare idx_cursor cursor fast_forward for
        select schema_name, table_name, index_name, index_id, avg_frag_pct
        from #idx_frag
        where avg_frag_pct >= @frag_threshold_reorganize;

    open idx_cursor;
    fetch next from idx_cursor into @schema_name, @table_name, @index_name, @idx_id, @frag;

    while @@fetch_status = 0
    begin
        if @index_name is not null
        begin
            if @frag >= @frag_threshold_rebuild
            begin
                set @sql = concat(
                    'alter index ', quotename(@index_name),
                    ' on ', quotename(@schema_name), '.', quotename(@table_name),
                    ' rebuild with (online = off);'
                );
                print concat('rebuilding ', @schema_name, '.', @table_name, '.', @index_name,
                             ' (fragmentation = ', cast(@frag as varchar(20)), '%)');
                exec (@sql);
            end
            else
            begin
                set @sql = concat(
                    'alter index ', quotename(@index_name),
                    ' on ', quotename(@schema_name), '.', quotename(@table_name),
                    ' reorganize;'
                );
                print concat('reorganizing ', @schema_name, '.', @table_name, '.', @index_name,
                             ' (fragmentation = ', cast(@frag as varchar(20)), '%)');
                exec (@sql);
            end
        end;

        fetch next from idx_cursor into @schema_name, @table_name, @index_name, @idx_id, @frag;
    end;

    close idx_cursor;
    deallocate idx_cursor;

    -- optional: final report
    select *
    from #idx_frag
    order by avg_frag_pct desc, page_count desc;
end;
go


-- default thresholds: reorganize >= 10%, rebuild >= 30%
exec usp_handle_index_fragmentation;

-- more aggressive:
exec usp_handle_index_fragmentation
    @frag_threshold_reorganize = 5,
    @frag_threshold_rebuild    = 20;


