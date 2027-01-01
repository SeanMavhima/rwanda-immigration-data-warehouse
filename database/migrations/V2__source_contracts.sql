-- =============================================================================
-- Migration V2: source data contracts (expected columns per source entity).
-- The extractor compares each extract's columns with this contract and records
-- additions or removals in ops.schema_drift_event, without failing the load.
-- Only contract columns are extracted (allow-list); new columns are reported as drift and
-- are not ingested until the contract is revised with DPO review.
-- =============================================================================
INSERT INTO ops.source_contract (source_entity, source_system, expected_columns, primary_key, change_column) VALUES
 ('visa_applicant','visa_sys','{applicant_id,full_name,date_of_birth,sex,nationality_code,passport_no,created_at,updated_at}','applicant_id','updated_at'),
 ('visa_application','visa_sys','{app_id,applicant_id,visa_type_code,channel,port_of_entry,submitted_at,status,decision_at,fee_usd,updated_at}','app_id','updated_at'),
 ('passport_citizen','passport_sys','{citizen_id,national_id,surname,given_names,date_of_birth,sex,residence_district,updated_at}','citizen_id','updated_at'),
 ('passport_application','passport_sys','{app_ref,citizen_id,passport_category,office_code,submitted_on,status,status_changed_on,issued_on,passport_number,fee_rwf,updated_at}','app_ref','updated_at'),
 ('permit_resident','permit_sys','{resident_id,family_name,first_name,birth_date,gender,nationality_iso3,passport_number,employer_sector,last_modified}','resident_id','last_modified'),
 ('permit_application','permit_sys','{permit_app_id,resident_id,permit_class,submitted_ts,decision_code,decision_ts,valid_from,valid_to,fee_amount,fee_currency,last_modified}','permit_app_id','last_modified'),
 ('border_crossing','border_sys','{event_id,post_code,direction,event_ts,doc_type,doc_number,doc_country,nationality,traveller_dob,traveller_sex,transport_mode,created_at}','event_id','created_at'),
 ('citizenship_case','nationality_sys','{case_id,applicant_ref,acquisition_route,submitted_date,outcome,outcome_date,updated_at}','case_id','updated_at'),
 ('payment_txn','payment_file','{payment_ref,service_code,application_ref,amount,currency,channel,paid_at,status}','payment_ref',NULL),
 ('api_flight_msg','api_events','{message_id,flight_no,carrier_code,other_airport,scheduled_at,direction,transmission,passengers_total,crew_total}','message_id',NULL);

-- Data minimisation: columns that exist in the source but are never extracted.
UPDATE ops.source_contract SET excluded_columns = '{email}'      WHERE source_entity = 'visa_applicant';
UPDATE ops.source_contract SET excluded_columns = '{officer_id}' WHERE source_entity = 'border_crossing';
