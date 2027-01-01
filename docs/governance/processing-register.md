# Record of Processing Activities: RIDWIP (draft template)

> A **draft** for the DPO to complete. Law No. 058/2021 on the protection of personal data and privacy (research S10) requires controllers and processors to keep processing records and, for high-risk processing, to carry out a DPIA. The legal bases, retention periods and recipients below are **proposals marked UNKNOWN** until the DPO and DGIE legal counsel confirm them. The prototype itself processes **synthetic data only**, so no real personal data is processed today.

| Field | PA-01 Operational & management reporting | PA-02 Border movement statistics | PA-03 Revenue reporting | PA-04 Forecasting (aggregate) | PA-05 Platform security & audit |
|---|---|---|---|---|---|
| Controller | DGIE (UNKNOWN: confirm the legal entity) | DGIE | DGIE | DGIE | DGIE |
| Purpose | Monitor service delivery: volumes, processing times, backlog, approval rates | Movement volumes by post, direction, time and nationality group, for planning and staffing | Fee revenue by service and channel; reconciliation with payments | Capacity planning from aggregate time series | Accountability, intrusion detection, investigation |
| Legal basis (proposed) | Public-interest task / legal obligation of DGIE (UNKNOWN, Q-LEG-01) | Same (UNKNOWN) | Same + public finance obligations (UNKNOWN) | Same (UNKNOWN) | Legitimate security obligation (UNKNOWN) |
| Data subjects | Applicants (visa, permit, passport, citizenship) | Travellers crossing borders | Payers | None (aggregates only) | Platform users (staff) |
| Personal data categories | Pseudonymous person key, birth year, sex, nationality, application attributes | Pseudonymous key, nationality, sex, birth year, document type, post, time | Payment reference, amount, channel (no card data) | None | Username, roles, IP, actions |
| Special / sensitive categories | Nationality (sensitive in this context). **Biometrics excluded** | Travel history is sensitive; held pseudonymised in Gold only | None | None | None |
| Source | Visa, permit, passport, citizenship systems (read replicas) | Border system (replica), NPIU aggregate events | Payment feed (SFTP + manifest) | Marts | API and database |
| Recipients | DGIE management and analysts (aggregates only; analyst sees pseudonymous keys) | Same; aggregate publication only through a DSA | Finance | Management | Security auditor |
| International transfers | **None proposed.** In-country hosting assumed (A2); see the cross-border assessment | None | None | None | None |
| Retention (placeholder) | Gold 10 y, Silver 7 y, Bronze 90 d (superseded versions) | Same | Same | Aggregates indefinite | Audit 7 y |
| Security measures | Tokenisation (HMAC + pepper), RLS, CLS, RBAC, MFA, TLS, audit chain, suppression n<10 | Same | Same | Suppression | Append-only hash chain |
| DPIA required | **Yes** (large scale, sensitive, public authority) | Yes | Screening | No (screening) | Screening |
| Automated decisions | **None.** Analytics are descriptive / predictive only (ADR-013) | None | None | None | None |

## Notes
- **Data minimisation evidence:** the source allow-list (`ingestion/connectors/postgres_watermark.py`) admits only declared columns. Names, contact details and raw document numbers stop at Bronze. The `tests/security` suite asserts that no direct identifier appears in Gold, the marts or semantic.
- **Change control:** a new processing activity, a new source or a new recipient must update this register before implementation. This rule is proposed as a governance-council gate.
