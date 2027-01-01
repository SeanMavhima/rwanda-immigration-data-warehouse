# Data Protection Impact Assessment: draft (RIDWIP)

> **Draft for the DPO.** This is a template filled with the design decisions of the prototype. It is **not** a completed or approved DPIA. The legal analysis must be confirmed by DGIE legal counsel and by the supervisory authority under Law No. 058/2021 (research S10; article references in secondary sources are not verified, so see research §6). The prototype processes **synthetic data only**.

## 1. Description of processing
- **Nature:** extract data from DGIE operational systems (visa, permits, passports, citizenship, border crossings, payments) and aggregate flight events, then integrate it into a pseudonymised analytical warehouse that serves aggregated dashboards and controlled analytical queries. No write-back and no operational decisions.
- **Scope:** applicants, travellers, payers and staff users. Volume is UNKNOWN (U3); the synthetic scales go up to 1M border events.
- **Context:** a public authority processing immigration data. Data subjects cannot opt out. Many subjects are foreign nationals. The data includes travel history, so the context is high-risk.
- **Purposes:** see the processing register (PA-01 to PA-05). **Excluded purposes:** individual risk scoring, watchlisting, nationality-based profiling, automated decisions, and case management.

## 2. Necessity and proportionality
| Question | Answer in the design |
|---|---|
| Is personal data needed? | Only to deduplicate and count persons correctly (unique travellers, repeat applicants). Dashboards need aggregates only |
| Minimisation | Source allow-list. No biometrics. No names, contact details or document numbers beyond Bronze. DOB is reduced to birth year in Gold |
| Pseudonymisation | Keyed HMAC tokens with a secret pepper; re-identification is limited to the DPO role |
| Storage limitation | Bronze superseded versions purged after 90 days (placeholder period). Other layers have placeholder retention; legal periods are UNKNOWN |
| Accuracy | 14 DQ rules, quarantine with reasons, reconciliation |
| Data-subject rights | Request register plus a DPO workflow (governance §8). Applicability is UNKNOWN (Q-LEG-05) |
| Transfers | None. In-country hosting is assumed (A2) |
| Processors | None in the prototype. Any hosting or cloud provider would need a contract and an assessment |

## 3. Risk assessment
Likelihood (L) and Severity (S) are rated 1–3; Risk = L × S.

| # | Risk to individuals | L | S | Inherent | Mitigations (I = implemented, D = designed) | Residual |
|---|---|---|---|---|---|---|
| R1 | Re-identification of a traveller from Gold or the marts (unique combination of nationality, post, date, birth year) | 2 | 3 | 6 | Small-cell suppression n<10 in fine marts (I). Gold access only for analyst roles with RLS and CLS (I). No person fields in the API (I). Query explorer row cap and audit (I). k-anonymity review before any publication (D) | 3 |
| R2 | Breach of the warehouse database | 2 | 3 | 6 | Tokens instead of document numbers (I). Names only in Bronze (I). Encryption at rest, segmentation, hardening (D) | 3 |
| R3 | Insider misuse by an analyst (searching for a known person) | 2 | 3 | 6 | Analysts cannot compute tokens (no pepper access) or read person_pid (I). Every query audited with its SQL text (I). Access reviews (D) | 3 |
| R4 | Function creep towards profiling or automated decisions | 2 | 3 | 6 | ADR-013 forbids autonomous decisions. No risk-score tables. Forecasting is aggregate only (I). Governance-council gate for new purposes (D) | 2 |
| R5 | Inaccurate data leading to wrong management conclusions | 2 | 2 | 4 | DQ rules plus a quality gate that blocks mart refresh on error-severity failures (I) | 2 |
| R6 | Excessive retention | 2 | 2 | 4 | Retention policy table and Bronze purge function (I, not scheduled). Legal periods UNKNOWN | 3 |
| R7 | Discriminatory analysis by nationality | 2 | 3 | 6 | Nationality shown in regional groupings by default, with suppression of small groups (I). Analytics bias review (`docs/analytics/advanced-analytics.md`) (D) | 3 |
| R8 | Unlawful cross-border transfer through a foreign cloud or AI service | 1 | 3 | 3 | No external services used. The architecture is cloud-agnostic and in-country (D, E) | 1 |
| R9 | Loss of the pepper (all tokens become unrecoverable) or a pepper leak (tokens become reversible by brute force over known document numbers) | 1 | 3 | 3 | HSM or KMS custody and split knowledge (D). Rotation procedure (D) | 2 |

## 4. Measures still required before any real data
1. Confirm the legal basis and purposes (Q-LEG-01), retention (Q-LEG-03) and the applicability of each data-subject right (Q-LEG-05).
2. Register or notify the processing with the supervisory authority as the law requires (U6).
3. Production identity provider with MFA, TLS everywhere, encryption at rest, vault/HSM for the pepper, external audit sink.
4. Independent security test and a privacy review of every mart before it is released.
5. Formal data-sharing agreements with each source owner (four template DSAs exist).
6. Staff training and an acceptable-use policy for the query explorer.

## 5. Sign-off (to be completed)
| Role | Name | Decision | Date |
|---|---|---|---|
| DPO | | | |
| Data Owner(s) | | | |
| CISO / Security | | | |
| DG / delegated authority | | | |
