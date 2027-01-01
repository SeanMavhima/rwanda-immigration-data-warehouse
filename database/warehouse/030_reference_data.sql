-- =============================================================================
-- RIDWIP: REFERENCE AND MASTER DATA (schema ref)
-- -----------------------------------------------------------------------------
-- PUBLIC FACT:  ISO 3166-1 country codes, Rwanda's provinces and districts,
--               ICAO Doc 9303 special nationality codes (XXA, XXB, XXC, XXX).
-- FICTIONAL:    every service-category code, fee, charter target, office code,
--               border-post code and FX rate below is an ILLUSTRATIVE PROTOTYPE
--               VALUE, not an official DGIE value. Border-post NAMES are publicly
--               known crossing points, and their codes are invented.
-- Reference data is versioned with effective dates where policy can change.
-- =============================================================================

CREATE TABLE ref.geography (
    district_code   varchar(10) PRIMARY KEY,
    district_name   varchar(50) NOT NULL UNIQUE,
    province_name   varchar(50) NOT NULL
);

CREATE TABLE ref.country (
    iso3        char(3) PRIMARY KEY,
    iso2        char(2) UNIQUE,
    name        varchar(100) NOT NULL,
    region      varchar(30)  NOT NULL,
    subregion   varchar(40)  NOT NULL,
    is_eac      boolean      NOT NULL DEFAULT false,
    is_special  boolean      NOT NULL DEFAULT false   -- ICAO special codes
);

-- Source-specific or legacy code variants that resolve to a conformed code.
CREATE TABLE ref.code_map (
    source_system  varchar(30) NOT NULL,   -- '*' applies to all systems
    code_type      varchar(30) NOT NULL,
    source_code    varchar(30) NOT NULL,
    conformed_code varchar(30) NOT NULL,
    PRIMARY KEY (source_system, code_type, source_code)
);

CREATE TABLE ref.org_unit (
    org_code       varchar(10) PRIMARY KEY,
    org_name       varchar(100) NOT NULL,
    org_type       varchar(20)  NOT NULL CHECK (org_type IN ('HQ','PASSPORT_OFFICE','BORDER_POST')),
    district_code  varchar(10) REFERENCES ref.geography(district_code),
    parent_org     varchar(10) REFERENCES ref.org_unit(org_code)
);

CREATE TABLE ref.border_post (
    post_code          varchar(10) NOT NULL,
    post_name          varchar(100) NOT NULL,
    post_type          varchar(10)  NOT NULL CHECK (post_type IN ('AIR','LAND','LAKE')),
    district_code      varchar(10)  NOT NULL REFERENCES ref.geography(district_code),
    neighbour_iso3     char(3) REFERENCES ref.country(iso3),
    is_one_stop        boolean NOT NULL DEFAULT false,   -- illustrative
    effective_from     date NOT NULL,
    effective_to       date NOT NULL DEFAULT '9999-12-31',
    PRIMARY KEY (post_code, effective_from)
);

CREATE TABLE ref.service (
    service_code        varchar(20) PRIMARY KEY,
    service_name        varchar(100) NOT NULL,
    service_group       varchar(40)  NOT NULL,
    charter_target_days integer      NOT NULL   -- ILLUSTRATIVE service-charter target
);

CREATE TABLE ref.service_category (
    category_code   varchar(20) NOT NULL,
    service_code    varchar(20) NOT NULL REFERENCES ref.service(service_code),
    category_name   varchar(100) NOT NULL,
    fee_amount      numeric(12,2) NOT NULL,
    fee_currency    char(3)       NOT NULL,
    effective_from  date NOT NULL,
    effective_to    date NOT NULL DEFAULT '9999-12-31',
    PRIMARY KEY (category_code, effective_from)
);

CREATE TABLE ref.application_status (
    status_code   varchar(20) PRIMARY KEY,
    status_name   varchar(50) NOT NULL,
    stage         varchar(10) NOT NULL CHECK (stage IN ('OPEN','DECIDED','CLOSED')),
    outcome       varchar(10) CHECK (outcome IN ('APPROVED','REJECTED')),
    sort_order    smallint NOT NULL
);

CREATE TABLE ref.document_type (
    doc_type_code varchar(10) PRIMARY KEY,
    doc_type_name varchar(60) NOT NULL,
    is_mrtd       boolean NOT NULL       -- machine-readable travel document per ICAO Doc 9303
);

CREATE TABLE ref.fx_rate (
    month_start   date    NOT NULL,
    currency      char(3) NOT NULL,
    units_per_usd numeric(14,4) NOT NULL,     -- ILLUSTRATIVE rates
    PRIMARY KEY (month_start, currency)
);

-- ---------------------------------------------------------------------------
-- Seeds
-- ---------------------------------------------------------------------------
INSERT INTO ref.geography VALUES
 ('KG-GAS','Gasabo','Kigali City'),('KG-KIC','Kicukiro','Kigali City'),('KG-NYR','Nyarugenge','Kigali City'),
 ('NO-BUR','Burera','Northern'),('NO-GAK','Gakenke','Northern'),('NO-GIC','Gicumbi','Northern'),('NO-MUS','Musanze','Northern'),('NO-RUL','Rulindo','Northern'),
 ('SO-GIS','Gisagara','Southern'),('SO-HUY','Huye','Southern'),('SO-KAM','Kamonyi','Southern'),('SO-MUH','Muhanga','Southern'),
 ('SO-NYM','Nyamagabe','Southern'),('SO-NYZ','Nyanza','Southern'),('SO-NYU','Nyaruguru','Southern'),('SO-RUH','Ruhango','Southern'),
 ('EA-BUG','Bugesera','Eastern'),('EA-GAT','Gatsibo','Eastern'),('EA-KAY','Kayonza','Eastern'),('EA-KIR','Kirehe','Eastern'),
 ('EA-NGO','Ngoma','Eastern'),('EA-NYA','Nyagatare','Eastern'),('EA-RWA','Rwamagana','Eastern'),
 ('WE-KAR','Karongi','Western'),('WE-NGO','Ngororero','Western'),('WE-NYB','Nyabihu','Western'),('WE-NYM','Nyamasheke','Western'),
 ('WE-RUB','Rubavu','Western'),('WE-RUS','Rusizi','Western'),('WE-RUT','Rutsiro','Western');

INSERT INTO ref.country (iso3, iso2, name, region, subregion, is_eac) VALUES
 ('RWA','RW','Rwanda','Africa','Eastern Africa',true),
 ('UGA','UG','Uganda','Africa','Eastern Africa',true),
 ('TZA','TZ','Tanzania, United Republic of','Africa','Eastern Africa',true),
 ('KEN','KE','Kenya','Africa','Eastern Africa',true),
 ('BDI','BI','Burundi','Africa','Eastern Africa',true),
 ('COD','CD','Congo, Democratic Republic of the','Africa','Middle Africa',true),
 ('SSD','SS','South Sudan','Africa','Eastern Africa',true),
 ('SOM','SO','Somalia','Africa','Eastern Africa',true),
 ('ETH','ET','Ethiopia','Africa','Eastern Africa',false),
 ('ERI','ER','Eritrea','Africa','Eastern Africa',false),
 ('DJI','DJ','Djibouti','Africa','Eastern Africa',false),
 ('MDG','MG','Madagascar','Africa','Eastern Africa',false),
 ('MUS','MU','Mauritius','Africa','Eastern Africa',false),
 ('ZMB','ZM','Zambia','Africa','Eastern Africa',false),
 ('ZWE','ZW','Zimbabwe','Africa','Eastern Africa',false),
 ('MWI','MW','Malawi','Africa','Eastern Africa',false),
 ('MOZ','MZ','Mozambique','Africa','Eastern Africa',false),
 ('CMR','CM','Cameroon','Africa','Middle Africa',false),
 ('COG','CG','Congo','Africa','Middle Africa',false),
 ('AGO','AO','Angola','Africa','Middle Africa',false),
 ('GAB','GA','Gabon','Africa','Middle Africa',false),
 ('TCD','TD','Chad','Africa','Middle Africa',false),
 ('NGA','NG','Nigeria','Africa','Western Africa',false),
 ('GHA','GH','Ghana','Africa','Western Africa',false),
 ('SEN','SN','Senegal','Africa','Western Africa',false),
 ('CIV','CI','Côte d''Ivoire','Africa','Western Africa',false),
 ('BEN','BJ','Benin','Africa','Western Africa',false),
 ('MLI','ML','Mali','Africa','Western Africa',false),
 ('GIN','GN','Guinea','Africa','Western Africa',false),
 ('TGO','TG','Togo','Africa','Western Africa',false),
 ('SLE','SL','Sierra Leone','Africa','Western Africa',false),
 ('LBR','LR','Liberia','Africa','Western Africa',false),
 ('ZAF','ZA','South Africa','Africa','Southern Africa',false),
 ('NAM','NA','Namibia','Africa','Southern Africa',false),
 ('BWA','BW','Botswana','Africa','Southern Africa',false),
 ('EGY','EG','Egypt','Africa','Northern Africa',false),
 ('MAR','MA','Morocco','Africa','Northern Africa',false),
 ('TUN','TN','Tunisia','Africa','Northern Africa',false),
 ('DZA','DZ','Algeria','Africa','Northern Africa',false),
 ('LBY','LY','Libya','Africa','Northern Africa',false),
 ('SDN','SD','Sudan','Africa','Northern Africa',false),
 ('GBR','GB','United Kingdom','Europe','Northern Europe',false),
 ('IRL','IE','Ireland','Europe','Northern Europe',false),
 ('SWE','SE','Sweden','Europe','Northern Europe',false),
 ('NOR','NO','Norway','Europe','Northern Europe',false),
 ('DNK','DK','Denmark','Europe','Northern Europe',false),
 ('FRA','FR','France','Europe','Western Europe',false),
 ('DEU','DE','Germany','Europe','Western Europe',false),
 ('BEL','BE','Belgium','Europe','Western Europe',false),
 ('NLD','NL','Netherlands','Europe','Western Europe',false),
 ('CHE','CH','Switzerland','Europe','Western Europe',false),
 ('ITA','IT','Italy','Europe','Southern Europe',false),
 ('ESP','ES','Spain','Europe','Southern Europe',false),
 ('PRT','PT','Portugal','Europe','Southern Europe',false),
 ('POL','PL','Poland','Europe','Eastern Europe',false),
 ('RUS','RU','Russian Federation','Europe','Eastern Europe',false),
 ('USA','US','United States of America','Americas','Northern America',false),
 ('CAN','CA','Canada','Americas','Northern America',false),
 ('MEX','MX','Mexico','Americas','Central America',false),
 ('BRA','BR','Brazil','Americas','South America',false),
 ('ARG','AR','Argentina','Americas','South America',false),
 ('COL','CO','Colombia','Americas','South America',false),
 ('JAM','JM','Jamaica','Americas','Caribbean',false),
 ('CHN','CN','China','Asia','Eastern Asia',false),
 ('JPN','JP','Japan','Asia','Eastern Asia',false),
 ('KOR','KR','Korea, Republic of','Asia','Eastern Asia',false),
 ('IND','IN','India','Asia','Southern Asia',false),
 ('PAK','PK','Pakistan','Asia','Southern Asia',false),
 ('BGD','BD','Bangladesh','Asia','Southern Asia',false),
 ('ARE','AE','United Arab Emirates','Asia','Western Asia',false),
 ('SAU','SA','Saudi Arabia','Asia','Western Asia',false),
 ('QAT','QA','Qatar','Asia','Western Asia',false),
 ('ISR','IL','Israel','Asia','Western Asia',false),
 ('TUR','TR','Türkiye','Asia','Western Asia',false),
 ('LBN','LB','Lebanon','Asia','Western Asia',false),
 ('IDN','ID','Indonesia','Asia','South-eastern Asia',false),
 ('PHL','PH','Philippines','Asia','South-eastern Asia',false),
 ('SGP','SG','Singapore','Asia','South-eastern Asia',false),
 ('THA','TH','Thailand','Asia','South-eastern Asia',false),
 ('VNM','VN','Viet Nam','Asia','South-eastern Asia',false),
 ('MYS','MY','Malaysia','Asia','South-eastern Asia',false),
 ('AUS','AU','Australia','Oceania','Australia and New Zealand',false),
 ('NZL','NZ','New Zealand','Oceania','Australia and New Zealand',false);

INSERT INTO ref.country (iso3, iso2, name, region, subregion, is_special) VALUES
 ('XXA', NULL, 'Stateless person (ICAO)',                 'Special','ICAO special code', true),
 ('XXB', NULL, 'Refugee, 1951 Convention (ICAO)',         'Special','ICAO special code', true),
 ('XXC', NULL, 'Refugee, other (ICAO)',                   'Special','ICAO special code', true),
 ('XXX', NULL, 'Unspecified nationality (ICAO)',          'Special','ICAO special code', true);

-- alpha-2 -> alpha-3 for every country, plus legacy and variant codes seen in sources.
INSERT INTO ref.code_map SELECT '*', 'country', iso2, iso3 FROM ref.country WHERE iso2 IS NOT NULL;
INSERT INTO ref.code_map SELECT '*', 'country', iso3, iso3 FROM ref.country;
INSERT INTO ref.code_map VALUES
 ('*','country','UK','GBR'),        -- common non-ISO variant
 ('*','country','ZAR','COD'),       -- legacy (Zaire)
 ('*','country','D','DEU');         -- ICAO Doc 9303 code for Germany

INSERT INTO ref.org_unit (org_code, org_name, org_type, district_code, parent_org) VALUES
 ('HQ',     'DGIE Headquarters (prototype unit)', 'HQ', 'KG-NYR', NULL),
 ('PO-KGL', 'Kigali Passport Office (fictional)', 'PASSPORT_OFFICE', 'KG-GAS', 'HQ'),
 ('PO-HUY', 'Huye Regional Office (fictional)',   'PASSPORT_OFFICE', 'SO-HUY', 'HQ'),
 ('PO-MUS', 'Musanze Regional Office (fictional)','PASSPORT_OFFICE', 'NO-MUS', 'HQ'),
 ('PO-RBV', 'Rubavu Regional Office (fictional)', 'PASSPORT_OFFICE', 'WE-RUB', 'HQ'),
 ('PO-NYG', 'Nyagatare Regional Office (fictional)','PASSPORT_OFFICE','EA-NYA', 'HQ');

INSERT INTO ref.border_post (post_code, post_name, post_type, district_code, neighbour_iso3, is_one_stop, effective_from) VALUES
 ('KGL', 'Kigali International Airport', 'AIR',  'KG-KIC', NULL,  false, '2018-01-01'),
 ('KME', 'Kamembe Airport',              'AIR',  'WE-RUS', NULL,  false, '2018-01-01'),
 ('GTN', 'Gatuna',                       'LAND', 'NO-GIC', 'UGA', true,  '2018-01-01'),
 ('KGT', 'Kagitumba',                    'LAND', 'EA-NYA', 'UGA', false, '2018-01-01'),
 ('CYK', 'Cyanika',                      'LAND', 'NO-BUR', 'UGA', false, '2018-01-01'),
 ('RSM', 'Rusumo',                       'LAND', 'EA-KIR', 'TZA', true,  '2018-01-01'),
 ('RBG', 'Rubavu Grande Barrière',       'LAND', 'WE-RUB', 'COD', false, '2018-01-01'),
 ('RBP', 'Rubavu Petite Barrière',       'LAND', 'WE-RUB', 'COD', false, '2018-01-01'),
 ('RZ1', 'Rusizi I',                     'LAND', 'WE-RUS', 'COD', false, '2018-01-01'),
 ('RZ2', 'Rusizi II',                    'LAND', 'WE-RUS', 'COD', false, '2018-01-01'),
 ('NMB', 'Nemba',                        'LAND', 'EA-BUG', 'BDI', false, '2018-01-01');

-- Border posts are also organisational units (they drive row-level security scopes).
INSERT INTO ref.org_unit (org_code, org_name, org_type, district_code, parent_org)
SELECT post_code, post_name || ' border post', 'BORDER_POST', district_code, 'HQ' FROM ref.border_post;

INSERT INTO ref.service VALUES
 ('VISA',        'Visa',                       'Entry & stay', 3),
 ('PASSPORT',    'e-Passport',                 'Travel documents', 10),
 ('RES_PERMIT',  'Residence permit',           'Entry & stay', 30),
 ('WORK_PERMIT', 'Work permit',                'Entry & stay', 21),
 ('CITIZENSHIP', 'Citizenship (nationality)',  'Nationality', 180);

-- Illustrative categories and fees. V-AU shows a policy change (fee removed) handled as SCD2.
INSERT INTO ref.service_category (category_code, service_code, category_name, fee_amount, fee_currency, effective_from, effective_to) VALUES
 ('V-TOUR','VISA','Tourist / visitor visa',            50, 'USD', '2018-01-01', '9999-12-31'),
 ('V-TRAN','VISA','Transit visa',                      30, 'USD', '2018-01-01', '9999-12-31'),
 ('V-BUS', 'VISA','Business visa',                     50, 'USD', '2018-01-01', '9999-12-31'),
 ('V-EAT', 'VISA','East Africa Tourist Visa',         100, 'USD', '2018-01-01', '9999-12-31'),
 ('V-CONF','VISA','Conference visa',                   30, 'USD', '2018-01-01', '9999-12-31'),
 ('V-AU',  'VISA','Visa for African nationals',        50, 'USD', '2018-01-01', '2023-12-31'),
 ('V-AU',  'VISA','Visa for African nationals',         0, 'USD', '2024-01-01', '9999-12-31'),
 ('P-ORD', 'PASSPORT','Ordinary e-passport',        75000, 'RWF', '2018-01-01', '9999-12-31'),
 ('P-SRV', 'PASSPORT','Service e-passport',         50000, 'RWF', '2018-01-01', '9999-12-31'),
 ('P-DIP', 'PASSPORT','Diplomatic e-passport',          0, 'RWF', '2018-01-01', '9999-12-31'),
 ('R-TEMP','RES_PERMIT','Temporary residence permit', 100, 'USD', '2018-01-01', '9999-12-31'),
 ('R-PERM','RES_PERMIT','Permanent residence permit', 300, 'USD', '2018-01-01', '9999-12-31'),
 ('R-DEP', 'RES_PERMIT','Dependant permit',            50, 'USD', '2018-01-01', '9999-12-31'),
 ('W-EMP', 'WORK_PERMIT','Employment work permit',    150, 'USD', '2018-01-01', '9999-12-31'),
 ('W-INV', 'WORK_PERMIT','Investor work permit',      200, 'USD', '2018-01-01', '9999-12-31'),
 ('W-SELF','WORK_PERMIT','Self-employed work permit', 150, 'USD', '2018-01-01', '9999-12-31'),
 ('C-NAT', 'CITIZENSHIP','Naturalisation',              0, 'RWF', '2018-01-01', '9999-12-31'),
 ('C-MAR', 'CITIZENSHIP','By marriage',                 0, 'RWF', '2018-01-01', '9999-12-31'),
 ('C-ADO', 'CITIZENSHIP','By adoption',                 0, 'RWF', '2018-01-01', '9999-12-31'),
 ('C-STL', 'CITIZENSHIP','On grounds of statelessness', 0, 'RWF', '2021-07-28', '9999-12-31'),
 ('C-REA', 'CITIZENSHIP','Reacquisition',               0, 'RWF', '2018-01-01', '9999-12-31');

INSERT INTO ref.code_map VALUES
 -- visa system codes -> conformed categories
 ('visa_sys','visa_type','TOUR','V-TOUR'),('visa_sys','visa_type','TRAN','V-TRAN'),
 ('visa_sys','visa_type','BUS','V-BUS'),('visa_sys','visa_type','EATV','V-EAT'),
 ('visa_sys','visa_type','CONF','V-CONF'),('visa_sys','visa_type','AUV','V-AU'),
 -- permit system classes
 ('permit_sys','permit_class','TR','R-TEMP'),('permit_sys','permit_class','PR','R-PERM'),
 ('permit_sys','permit_class','DEP','R-DEP'),('permit_sys','permit_class','EMP','W-EMP'),
 ('permit_sys','permit_class','INV','W-INV'),('permit_sys','permit_class','SELF','W-SELF'),
 -- passport categories
 ('passport_sys','passport_category','ORD','P-ORD'),('passport_sys','passport_category','SRV','P-SRV'),
 ('passport_sys','passport_category','DIP','P-DIP'),
 -- citizenship routes
 ('nationality_sys','route','NATURALISATION','C-NAT'),('nationality_sys','route','MARRIAGE','C-MAR'),
 ('nationality_sys','route','ADOPTION','C-ADO'),('nationality_sys','route','STATELESSNESS','C-STL'),
 ('nationality_sys','route','REACQUISITION','C-REA'),
 -- status conformance
 ('visa_sys','status','SUBMITTED','SUBMITTED'),('visa_sys','status','UNDER_REVIEW','IN_REVIEW'),
 ('visa_sys','status','APPROVED','APPROVED'),('visa_sys','status','REJECTED','REJECTED'),
 ('visa_sys','status','ISSUED','ISSUED'),
 ('passport_sys','status','RECEIVED','SUBMITTED'),('passport_sys','status','ENROLLED','IN_REVIEW'),
 ('passport_sys','status','PRINTED','APPROVED'),('passport_sys','status','ISSUED','ISSUED'),
 ('passport_sys','status','REJECTED','REJECTED'),
 ('permit_sys','status','P','IN_REVIEW'),('permit_sys','status','A','APPROVED'),('permit_sys','status','R','REJECTED'),
 ('nationality_sys','status','PENDING','IN_REVIEW'),('nationality_sys','status','GRANTED','APPROVED'),
 ('nationality_sys','status','REFUSED','REJECTED'),
 -- sex
 ('*','sex','M','M'),('*','sex','F','F'),('*','sex','X','X'),
 ('*','sex','MALE','M'),('*','sex','FEMALE','F');

INSERT INTO ref.application_status VALUES
 ('SUBMITTED','Submitted','OPEN',NULL,1),
 ('IN_REVIEW','In review','OPEN',NULL,2),
 ('APPROVED','Approved','DECIDED','APPROVED',3),
 ('REJECTED','Rejected','DECIDED','REJECTED',4),
 ('ISSUED','Issued','CLOSED','APPROVED',5);

INSERT INTO ref.document_type VALUES
 ('P',  'Passport', true),
 ('ID', 'National / EAC identity card', false),
 ('LP', 'Laissez-passer', true),
 ('RTD','Refugee travel document', true),
 ('ETD','Emergency travel document', true);

-- Illustrative monthly FX (RWF per USD), generated as a smooth series. NOT official rates.
INSERT INTO ref.fx_rate
SELECT m::date, 'RWF', round((1150 + 6.5 * (extract(year from m) - 2022) * 12 + 6.5 * extract(month from m))::numeric, 4)
FROM generate_series('2022-01-01'::date, '2027-12-01'::date, interval '1 month') m;
INSERT INTO ref.fx_rate
SELECT m::date, 'USD', 1 FROM generate_series('2022-01-01'::date, '2027-12-01'::date, interval '1 month') m;
