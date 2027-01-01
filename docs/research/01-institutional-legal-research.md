# Phase 1: Institutional and Legal Research Report

**Project:** Rwanda Immigration Data Warehouse and Intelligence Platform (RIDWIP)
**Status:** Prototype research. NOT an officially approved DGIE document.
**Research date:** 2026-12-18
**Method:** Desk research using public web sources. Official sources were preferred (migration.gov.rw, Official Gazette copies, statistics.gov.rw, ICAO, IATA). Secondary sources such as law-firm summaries and news reports were used only where no primary text was retrieved, and they are marked as secondary.

> **Reading rule.** Every statement in this project falls into one of three categories:
> - **VERIFIED**: supported by a cited public source (the confidence level is shown).
> - **ASSUMPTION**: an architectural choice made for the prototype that DGIE must validate.
> - **UNKNOWN**: not publicly available. It leads to a discovery question in [../requirements/03-stakeholder-questions.md](../requirements/03-stakeholder-questions.md).

---

## 1. Source register

| # | Source | URL | Publication date | Key finding | Architectural implication | Confidence |
|---|--------|-----|------------------|-------------|---------------------------|------------|
| S1 | DGIE: Visa services | https://migration.gov.rw/visa | Undated web page | DGIE publishes visa categories and a visa service catalogue | A visa-type reference dimension is needed, and it must be maintained as reference data rather than hard-coded | High |
| S2 | DGIE: e-Passport general information | https://migration.gov.rw/our-services/e-passport/general-information | Undated | DGIE issues ordinary, service and diplomatic passports | `dim_document_type` must distinguish passport categories | High |
| S3 | DGIE: Service e-passport | https://migration.gov.rw/our-services/e-passport/service-e-passport | Undated | Applications are submitted through the IREMBO platform | Applications likely start in an external citizen-service channel, so integration is via an interface. Data ownership boundaries are UNKNOWN | High (channel); UNKNOWN (data flow) |
| S4 | DGIE: Permits general information | https://migration.gov.rw/our-services/permit/general-information | Undated | DGIE administers residence and other permits | A permit domain and `dim_permit_type` are needed | High |
| S5 | DGIE: Permanent permits | https://migration.gov.rw/our-services/permit/permanent-permits | Undated | Permanent residence permit categories exist | Permit categories need SCD handling as policy changes | Medium |
| S6 | DGIE: Visa on arrival / General information | https://migration.gov.rw/index.php?id=11 ; https://migration.gov.rw/visa-on-arrival | Undated | From 1 Jan 2018, nationals of all countries can obtain a visa on arrival at Kigali International Airport and land borders | Visa issuance happens at border posts, so visa facts need a `border_post` (issuing location) role | High |
| S7 | RRA: Emigration and Immigration (related agencies) | https://www.rra.gov.rw/en/customs-services/related-agencies/national-level/emigration-and-immigration | Undated | DGIE operates alongside the Rwanda Revenue Authority at borders | Revenue reconciliation with external payment or revenue systems is a likely integration. The interface is UNKNOWN | Medium |
| S8 | Law N°57/2018 of 13/08/2018 on Immigration and Emigration (Refworld listing) | https://www.refworld.org/node/113261 ; Gazette listing: https://rwandalii.africanlii.org/content/official-gazette-n%C2%BA-special-2092018 | O.G. Special of 20/09/2018 | Primary legal framework governing entry, stay and exit | Defines lawful purposes for processing movement, visa and permit data. It is the basis of the processing register | High (existence); operative articles not reviewed in full |
| S9 | Ministerial Order N°06/01 of 29/05/2019 relating to Immigration and Emigration | https://www.refworld.org/type,LEGISLATION,,,6087443c4,0.html (UNHCR web archive) | O.G. Special of 30/05/2019 | Implementing rules. DGIE's carrier guidance also cites it for carrier sanctions | Visa and permit category reference data should be sourced from this order and later amendments | Medium |
| S10 | Law No. 058/2021 of 13/10/2021 on the Protection of Personal Data and Privacy | Gazette: https://archive.gazettes.africa/archive/rw/2021/rw-government-gazette-dated-2021-10-15-no-special.pdf ; summary: https://www.dlapiperdataprotection.com/?c=RW&t=law | O.G. Special of 15/10/2021 | Controllers and processors register with NCSA. A DPO is required. Storage outside Rwanda requires a valid registration certificate authorising it (Art. 50, per secondary sources). Cross-border transfer requires a legal ground (Art. 48) | **Data residency in Rwanda is the default design constraint.** No foreign cloud or SaaS hosting. DPIA, processing records, retention schedules and data subject rights workflows are mandatory artefacts | High (law exists); Medium (article numbers taken from secondary sources) |
| S11 | PwC Rwanda: cross-border data transfer alert | https://www.pwc.com/rw/en/assets/pdf/legal-alert-navigating-cross-border-data-transfer.pdf | Undated (post-2021) | A transfer authorisation application needs a DPIA of high-risk processing and a contract with the recipient | External analytics services, SaaS BI and foreign AI APIs are excluded by design | Medium (secondary) |
| S12 | Organic Law N° 002/2021.OL of 16/07/2021 governing Rwandan Nationality | https://www.refworld.org/legal/legislation/natlegbod/2021/en/124149 | O.G. Special of 28/07/2021 | Repeals Organic Law 30/2008. Nationality is acquired by application, including a statelessness route. Dual nationality is permitted | The citizenship domain must model the acquisition route and multiple nationalities, so the person–nationality relationship is M:N and needs a bridge table | High (existence); Medium (content, from secondary sources) |
| S13 | Ministerial Order N° 007/01 of 23/03/2022 relating to Rwandan nationality | Listed with S12 on Refworld | 2022 | Implementing rules for nationality | Reference data for nationality acquisition routes | Low (listing only) |
| S14 | Law N° 042/2024 of 19/04/2024 governing Refugees and Applicants for Refugee Status | https://www.migration.gov.rw/fileadmin/user_upload/pdf_files/law_n___042_2024_of_19_04_2024_governing_refugees_and___applicants_for_refugee_status___in_rwanda.pdf ; https://www.refworld.org/node/149472 | 19/04/2024 | Repeals Law 13ter/2014. Sets eligibility (Art. 3) and exclusion (Art. 4). Establishes an appeal tribunal | Refugee data is **special-category, high-risk** data. The prototype holds only aggregate refugee-travel-document statistics and no case-level refugee data in marts | High |
| S15 | Law No. 006/2024 of 19/01/2024 governing API and PNR data (cited in S16) | Gazette text not retrieved | 19/01/2024 | Regulates collection, transmission, assessment and sharing of API/PNR data | API/PNR is a **separate, restricted domain**. The warehouse receives only de-identified, aggregated flight and passenger counts unless the law explicitly authorises more | Medium (confirmed through S16's preamble) |
| S16 | Ministerial Order No 001/01 of 10/05/2024 determining API and PNR data elements and transmission times | https://www.migration.gov.rw/fileadmin/user_upload/ministerial_order_no_00101_of_api_-_pnr_-_may_2024.pdf | 10/05/2024 | Defines the API/PNR data elements, transmission times, faults and sanctions | The data element list must drive the source contract for the API/PNR feed. **The exact elements and timings are UNKNOWN here** (full text not reviewed) | Medium |
| S17 | DGIE NPIU: API implementation guide / iAPI general information / carrier guidance | https://migration.gov.rw/our-services/npiu/api/implementation-guide ; https://migration.gov.rw/our-services/npiu/iapi/general-information ; https://migration.gov.rw/our-services/npiu/iapi/carrier-guidance | Undated | A National Passenger Information Unit (NPIU) exists. Interactive API is required for all travellers flying to and from Rwanda, with transmissions at check-in closure and at off-blocks | Event-driven ingestion is genuinely justified for API messages, so the streaming path is designed but kept outside the analytical core | High |
| S18 | IOM: Strengthening border management through API/PNR in Rwanda | https://iom.int/project/strengthening-border-management-and-border-security-rwanda-through-implementation-advanced-passenger-information-api-passenger-name-record-pnr | Undated | Donor-supported API/PNR implementation | An existing passenger-data system probably exists. Its vendor and interface are UNKNOWN | Medium |
| S19 | Rwanda National Data Sharing Policy (NISR / MINICT) | https://statistics.gov.rw/documents/strategies-and-policies/rwanda-national-data-sharing-policy | Cabinet approval 26/05/2025 (per digitalpolicyalert.org) | Governs government-to-government data exchange. Institutions keep ownership and share under governed agreements | Each inbound or outbound feed needs a **data sharing agreement** record in the governance catalogue (`gov.data_sharing_agreement`) | High |
| S20 | National Data Governance Framework 2025 (NISR) | https://statistics.gov.rw/sites/default/files/documents/2025-11/National%20Data%20Governance%20Framework.pdf | 2025 | National principles and standards for data governance | Align the catalogue, classification and stewardship roles with the national framework once its terms are reviewed | Medium (not read in full) |
| S21 | RISA: GoR Data Hub Strategy (UN DESA hosted) | https://publicadministration.desa.un.org/sites/default/files/list-of-files/2024/2.4.3%29%20GoR%20Data%20Hub%20Strategy%20RISA.pdf | 2024 | Goal: producers and consumers exchange data reliably, securely and at scale. Notes that many KPIs are still uploaded manually via Excel | The warehouse exposes a governed **publish interface** (aggregates via REST/OpenAPI) for the Data Hub, and supports Excel/CSV ingestion | Medium |
| S22 | The New Times: data sharing platform to go live in 2026 | https://www.newtimes.co.rw/article/30040/news/technology/govt-moves-ahead-with-data-sharing-platform-to-go-live-in-2026 | Sept 2025 | A national data sharing platform with common API, metadata and format standards, expected in 2026 | The interface contract is UNKNOWN, so a pluggable connector is designed | Low–Medium (news) |
| S23 | ICAO: API Guidelines and PNR Reporting Standards | https://www.icao.int/facilitation-programmes/api-guidelines-and-pnr-reporting-standards | June 2022 (API Guidelines) | API uses the UN/EDIFACT PAXLST message per the WCO/IATA/ICAO Guidelines. PNR follows ICAO Doc 9944 and the WCO PNRGOV messages | The API/PNR connector parses PAXLST/PNRGOV upstream (in the NPIU domain), and only derived and minimised attributes cross into the warehouse | High |
| S24 | IATA API-PNR toolkit | https://www.iata.org/en/publications/api-pnr-toolkit/ | Ongoing | Lists PNRGOV EDIFACT implementation guides 17.1, 18.1 and 21.1, and cites ICAO Doc 9303 for MRTDs | Document-number formats in the synthetic data follow the Doc 9303 MRZ character set (A–Z, 0–9) | High |
| S25 | ICAO Annex 9 API/PNR seminar (WACAF 2023) | https://www.icao.int/WACAF/Documents/2023/FAL%20Seminar/ICAO%20Annex%209%20API%20and%20PNR%20Passenger%20Data%20Exchange%20Systems.pdf | 2023 | Standard 9.8: passport data according to Doc 9303 | Same as S24 | High |
| S26 | UNHCR RIMAP: Rwanda law entries | https://rimap.unhcr.org/node/39828 | Updated periodically | DGIE issues refugee travel documents to registered refugees | The refugee domain inside DGIE scope is limited to the travel-document service | Medium |

---

## 2. What DGIE does, from public sources (VERIFIED)

1. **Service catalogue** on migration.gov.rw: e-Passport, Visa, Permit, Laissez-Passer, Citizenship, Foreigners ID cards, Refugee Travel Document, Border services. [S1–S6]
2. **Passports:** ordinary, service and diplomatic. [S2]
3. **Visa policy:** visa on arrival for all nationalities since 1 January 2018, at Kigali International Airport and land borders. Online application through IREMBO. [S6] Visa fees and exemptions differ across sources and have changed over time (an announcement in 2023 concerned removing fees for African visitors), so **fees are reference data with effective dates** and must not be hard-coded.
4. **Passenger information:** an NPIU operates an interactive API regime. A 2024 law and ministerial order govern API/PNR. [S15–S17]
5. **Digital channel:** many applications go through IREMBO. [S3]

## 3. Legal framework summary and design consequences

| Instrument | Relevance | Design consequence in RIDWIP |
|---|---|---|
| Law 57/2018 (Immigration & Emigration) + M.O. 06/01 of 2019 | Lawful basis for processing entry, stay and exit data | Processing register entries `PR-01...PR-06` in [../governance/processing-register.md](../governance/processing-register.md) |
| Law 058/2021 (Personal Data Protection) | Applies to all personal data in scope | Pseudonymisation at the Silver->Gold boundary. Residency-in-Rwanda constraint. DPIA. Retention schedule. Audit logging. DPO role. Subject-rights workflow |
| Organic Law 002/2021 (Nationality) | Citizenship applications | M:N person–nationality bridge. Acquisition-route dimension |
| Law 042/2024 (Refugees) | Refugee status data is highly sensitive | **Excluded from the analytical marts** except aggregated travel-document counts. Case data stays in its operational system |
| Law 006/2024 + M.O. 001/01 of 2024 (API/PNR) | Strict purpose limitation for passenger data | API/PNR stays in the NPIU domain. The warehouse receives flight-level aggregates only. No PNR attributes (payment, contact, itinerary details) are stored |
| National Data Sharing Policy (2025) | Interagency exchange | Data-sharing-agreement registry. Every source is linked to an agreement ID |

## 4. Standards selection and relevance

| Standard / framework | Selected? | Why it is relevant here |
|---|---|---|
| Kimball dimensional modelling | **Yes** (Gold layer) | Conformed dimensions across visa, permit, passport and border facts. Easy for BI users to understand |
| Inmon EDW (3NF integrated layer) | **Partly** (Silver layer) | A normalised, integrated "single version" of immigration events before dimensionalisation, which helps lineage and reconciliation |
| Data Vault 2.0 | **Deferred** | Strong for auditability with many volatile sources. Adds hubs, links and satellites that a new team must operate. Recommended for re-evaluation once more than ~10 sources with frequent schema change are confirmed (see ADR-002) |
| Medallion (Bronze/Silver/Gold) | **Yes** (layer naming) | Gives clear quality contracts between layers |
| ISO/IEC 27001 / 27701 | **Yes** (control mapping) | Information security and privacy management systems. Mapped in [../security/control-mapping.md](../security/control-mapping.md) |
| NIST CSF 2.0 | **Yes** (organising lens) | Govern / Identify / Protect / Detect / Respond / Recover structure for the security plan |
| DAMA-DMBOK | **Yes** | Knowledge areas structure the governance framework |
| DCAM | Reference only | Maturity assessment, useful after go-live. Not a build artefact |
| TOGAF | **Lightweight** | Architecture views (business, data, application, technology) and ADRs. A full ADM is out of scope for a prototype |
| W3C (DCAT, PROV-O) | **Yes, conceptually** | The catalogue fields align with DCAT (dataset, distribution). Lineage aligns with PROV (entity, activity, agent) |
| OpenAPI 3.1 | **Yes** | FastAPI publishes an OpenAPI contract for every endpoint |
| HL7/FHIR | **No** | No justified health-data integration exists. (Yellow-fever certificate checks, if ever integrated, would need their own assessment) |
| ICAO Doc 9303 | **Yes** (data validation) | Travel-document number character set and formats. MRZ is not stored in the warehouse |
| WCO/IATA/ICAO API Guidelines (PAXLST), ICAO Doc 9944, PNRGOV | **Yes** (upstream contract only) | These define what the NPIU receives. RIDWIP consumes only a minimised derivative |
| ISO 3166-1 (countries), ISO 4217 (currencies), ISO 8601 (dates) | **Yes** | Reference data standards for `dim_country`, revenue and timestamps |

## 5. Confirmed facts, assumptions and unknowns

### 5.1 Confirmed (public)
- C1. DGIE's public service catalogue (section 2).
- C2. The laws listed in section 3 exist, with the dates shown.
- C3. IREMBO is an application channel for DGIE services.
- C4. An NPIU and an interactive API regime exist.
- C5. A national data sharing policy was approved in 2025, and a government data hub and interoperability platform are being implemented.

### 5.2 Architectural assumptions (must be validated)
- A1. DGIE's operational systems are relational databases that can support read replicas or CDC. *(The vendor is UNKNOWN. Connectors are vendor-neutral.)*
- A2. Hosting will be in-country, in a government data centre or an approved private cloud.
- A3. Data volumes in the synthetic generator are **illustrative scales**, not estimates of DGIE workloads.
- A4. Identity resolution across services is possible using a combination of document number, name, date of birth and nationality, and may later use a national ID or foreigner ID reference where lawful.
- A5. Analysts need aggregated data only. Case-level access stays in operational systems.
- A6. PostgreSQL skills are available or can be built locally (a large open-source community, no licence cost).

### 5.3 Unknowns (selected; the full list is in the stakeholder questions)
- U1. Existing DGIE databases, vendors and versions.
- U2. Whether an internal data warehouse or reporting database already exists.
- U3. Real transaction volumes per service and per border post.
- U4. The integration contract with IREMBO (who holds application data at rest).
- U5. The approved hosting environment and network zones.
- U6. NCSA registration status and existing DPIAs.
- U7. API/PNR data elements and retention periods (M.O. 001/01, full text).
- U8. Identity providers (Active Directory or another) and MFA infrastructure.
- U9. Statutory reporting obligations (to MINEMA, MINALOC, NISR, Parliament, and others).
- U10. Official border post list and codes.

## 6. Limits of this research
- Article-level content of Law 058/2021, Law 006/2024 and M.O. 001/01 was taken from secondary summaries or the documents' front matter. **A legal officer must verify the article references before they are relied on.**
- No contact was made with DGIE, and no internal information was used.
- Border post names used in the synthetic data are publicly known crossing points, chosen for realism. **Their codes, operating hours and volumes are fictional.**
