# Data Dictionary: Source Fields Used

This dictionary covers the 14 Freddie Mac source fields that the current analyses, segmentation, and review rules depend on, plus two columns added by the staging layer and two derived fields. All other source fields are loaded unchanged but are not interpreted here.

**Sources** (page numbers are PDF page numbers, which match the printed page footers):

- Release 47 (July 2026): *Single-Family Loan-Level Dataset General User Guide*, Release 47, July 2026 ("UG"), and *File Layout July 2026* for positions, types, and lengths.

**Reading the type column**: the official type and maximum length come from the File Layout. The staging tables store every field as `varchar2` text of that length without conversion. The arrow shows the converted type in the warehouse dimension or fact table.


## 1. Origination data file (one row per loan)


| Pos. | Official name | Staging column (`ods_orig`) | Type, length → warehouse | Meaning | Values | Page (UG) | Used for |
|---|---|---|---|---|---|---|---|
| 1 | Classic FICO® | `classic_fico` | Numeric 4 → number(4) | Borrower credit score at origination | 300–850; `9999` = Not Available (also used for values < 300 or > 850) | p.4 | Credit-score segments |
| 2 | First Payment Date | `first_payment_date` | Date 6 (YYYYMM) → date | Month of the first scheduled payment | YYYYMM | p.4 | Months on book; denominator of the cumulative 60+ curve |
| 12 | Original Loan-to-Value (LTV) | `original_loan_to_value_ltv` | Numeric 3 → number(3) | Loan amount divided by property value, in percent | 2018Q1 and prior: 6–105; 2018Q2 and later: 1–998; `999` = Not Available | p.6 | LTV segments |
| 14 | Channel | `channel` | Alpha 1 → varchar2(1) | Who originated the loan | `R` Retail, `B` Broker, `C` Correspondent, `T` Third Party Origination – Not Specified, `9` Not Available | p.6–7 | Channel segments |
| 17 | Property State | `property_state` | Alpha 2 → varchar2(2) | State or territory of the property | Two-letter code, e.g. `TX` | p.7 | State segments |
| 18 | Property Type | `property_type` | Alpha 2 → varchar2(2) | Type of property securing the loan | `SF` Single-Family, `CO` Condominium, `PU` Planned Unit Development, `CP` Cooperative, `MH` Manufactured Housing, `99` Not Available | p.7 | Property-type segments |
| 20 | Loan Identifier | `loan_identifier` | Alpha Numeric 12 (`PYYQnXXXXXXX`) → varchar2(12) | Unique loan ID; characters 2–5 are the origination year and quarter | `P` product, `YYQn` origination year and quarter, 7 random digits | p.7–8 | Business key in every table; origination year and quarter (section 3) |
| 21 | Loan Purpose | `loan_purpose` | Alpha 1 → varchar2(1) | Purchase or refinance | `P` Purchase, `C` Cash-out Refinance, `N` No Cash-out Refinance, `R` Refinance – Not Specified, `9` Not Available | p.8 | Loan-purpose segments |

## 2. Monthly performance data file (one row per loan per month)


| Pos. | Official name | Staging column (`ods_perf`) | Type, length → warehouse | Meaning | Values | Page (UG) | Used for |
|---|---|---|---|---|---|---|---|
| 1 | Loan Identifier | `loan_identifier` | Alpha Numeric 12 → varchar2(12) | Same loan ID, links monthly rows to origination data | As above | p.10 | Business key of the monthly fact table |
| 2 | Period | `monthly_reporting_period` | Date 6 (YYYYMM) → date | Month the row describes | YYYYMM | p.10 | Business key; months on book; join to the date dimension |
| 4 | Current Loan Delinquency Status | `current_loan_delinquency_status` | Alpha Numeric 3 → varchar2(3) | How far behind the borrower is this month | `00` current or < 30 days, `01` 30–59 days, `02` 60–89 days, and so on, capped at `99`; `RA` REO Acquisition; `XX` Not Available. | p.10 | 60+ delinquency flag; cumulative 60+ curve; review candidates; transitions |
| 5 | Loan Age | `loan_age` | Numeric 3 → number(3) | Official count of scheduled payments since origination | Integer | p.10 | **Deliberately not used** for months on book: it is reset after a modification, so months on book are computed from First Payment Date instead (metric definitions, section 2) |
| 8 | Modification Flag | `modification_flag` | Alpha 1 → varchar2(1) | Whether the loan's terms have been modified | `Y` modified this period, `P` modified in a prior period, null = not modified | p.11 | Modification-outcome analysis |
| 9 | Zero Balance Code | `zero_balance_code` | Numeric 2 → varchar2(2) | Why the balance went to zero, i.e. how the loan ended | `01` Prepaid or Matured, `02` Third Party Sale, `03` Short Sale or Charge Off, `09` REO Disposition, `15` Whole Loan Sales, `16` Reperforming Loan Securitizations, `96` defect prior to credit event | p.11 | Final outcomes and terminated state in transitions |
| 10 | Zero Balance Effective Date | `zero_balance_effective_date` | Date 6 (YYYYMM) → date | Month of the zero-balance event | YYYYMM | p.11 | Termination month in the loan-level summary |

## 3. Columns not in the source files: load metadata and derived fields

| Name | Where | Meaning | Source |
|---|---|---|---|
| `release_id` | Every staging, dimension, and fact table | Which publication the data came from (e.g. `R47`); supplied when loading | Internal convention (not an official rule); the dataset is periodically corrected and republished (UG p.2) |
| `source_file` | Every staging table | Source file each row came from | Internal convention (not an official rule), for traceability |
| `origination_year` | Loan dimension | Characters 2–3 of the loan ID; `99` → 1999, otherwise 20YY | UG p.7–8 ("YYQn = origination year and quarter"); loans start in 1999 (UG p.2); the century mapping is an internal convention |
| `origination_quarter` | Loan dimension | Character 5 of the loan ID | As above |

## 4. Notes

- The User Guide notes that, for periods on or before September 2025, `00` could also mean a cycle before the first payment date (p.10). The warehouse treats `00` as not 60+ delinquent in either case, so the 60+ flag is unaffected.
- Numeric columns keep the precision given in the File Layout (for example `Numeric 4` → `number(4)`, `Numeric - 12,2` → `number(12,2)`) instead of an unbounded `number`. Before conversion, rule DQ017 checks the integer and decimal digits of every value and rejects the whole batch if one does not fit, so Oracle never rounds a value silently. One field departs from the literal layout: column 12 of the monthly file (Current Non-Interest Bearing UPB) is listed as plain `Numeric` with no decimal places, but it is stored as 12,2 because the User Guide defines Current Actual UPB (12,2) as interest bearing plus non-interest bearing UPB (p.10) and lists the field as a $ Amount (p.12).
