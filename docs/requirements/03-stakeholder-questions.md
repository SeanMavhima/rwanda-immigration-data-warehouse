# Questions for DGIE Stakeholders

These questions must be answered before the design can move from prototype to pilot. Each one names the unknown or assumption it resolves (see `docs/research/01-institutional-legal-research.md` §5) and the design elements that depend on it.

| ID | Question | For | Resolves | Affects |
|---|---|---|---|---|
| Q-ORG-01 | What is DGIE's organisational structure (departments, border posts, regional offices), and which units should have a scoped view? | DG office, HR | U2 | `ref.org_unit`, RLS scopes, stakeholder matrix |
| Q-ORG-02 | Who sponsors the platform, and who will own it operationally? | DG office | – | Governance council, budget |
| Q-SYS-01 | Which operational systems exist (vendor, DBMS, version, hosting) for visas, permits, passports, citizenship and border control? | ICT | U1, A1 | Connectors, CDC feasibility |
| Q-SYS-02 | Does a reporting database or warehouse already exist? What does it produce today? | ICT, Planning | U2 | Migration and coexistence plan |
| Q-SYS-03 | Can read replicas or CDC (log-based) be enabled on the source databases? | ICT, vendors | A1 | Ingestion pattern per source |
| Q-SYS-04 | Where is IREMBO application data held at rest, and what interface does DGIE receive? | ICT, IREMBO | U4 | SRC-01/02 integration |
| Q-DATA-01 | What are the actual volumes per service and per border post (per day and month, at peak)? | Planning, Border Mgmt | U3, A3 | Sizing, partitioning, SLOs |
| Q-DATA-02 | What is the official list of border posts and their codes? | Border Mgmt | U10 | `ref.border_post`, DQ07 |
| Q-DATA-03 | What are the official service, fee and status code lists, and their change history? | Visa & Permits, Finance | – | Effective-dated `ref` tables, DQ04 |
| Q-DATA-04 | Which identifiers are reliable for linking a person across services (passport, national ID, foreigner ID)? Is their use for analytics lawful? | Legal, DPO, ICT | A4 | Entity resolution |
| Q-DATA-05 | What are the reporting obligations (to which institutions, how often, in what format)? | Planning | U9 | Marts, publications |
| Q-LEG-01 | What is the legal basis under Law 058/2021 for each analytical purpose? | Legal, DPO | – | Processing register, DPIA |
| Q-LEG-02 | Is the processing registered with or notified to the supervisory authority? Do DPIAs already exist? | DPO | U6 | LR-02 |
| Q-LEG-03 | What are the statutory or records-management retention periods for each record type? | Legal, Records Mgmt | – | `gov.retention_policy`, purge jobs |
| Q-LEG-04 | Which API/PNR elements and retention periods apply under M.O. 001/01, and may any aggregate be used for planning? | NPIU, Legal | U7 | SRC-07, LR-04 |
| Q-LEG-05 | Which data-subject rights apply to immigration records held for analytics, and which exemptions apply? | Legal, DPO | – | DSR workflow |
| Q-SEC-01 | Has a national information classification scheme been adopted? What are its levels? | Security | – | Classification in the catalogue |
| Q-SEC-02 | Which identity provider and MFA should staff use (AD, Keycloak, national IdP)? | ICT, Security | U8 | Authentication |
| Q-SEC-03 | Is there an HSM or KMS for key custody (the tokenisation pepper)? | Security | – | Secrets design |
| Q-SEC-04 | Is there a SOC or SIEM to receive audit events? | Security | – | External audit sink |
| Q-INF-01 | What hosting is approved (government data centre or private cloud)? What network zones and DR site? | ICT, national ICT authority | U5, A2 | Deployment, LR-01, BC-04 |
| Q-INF-02 | What are the operating constraints (container platform allowed, patching windows, change management)? | ICT | – | DevOps |
| Q-GOV-01 | Who are the data owners and stewards per domain? | DG office | – | `gov.data_source`, DQ rule owners |
| Q-GOV-02 | Will DGIE adopt the NISR National Data Governance Framework terms and roles? | Governance | – | Governance framework |
| Q-GOV-03 | Who chairs the data governance council, and how often does it meet? | DG office | – | Change control |
| Q-BI-01 | Which indicators does management actually use today, and what are the service-charter targets? | Management | – | KPIs, `pct_within_target` |
| Q-BI-02 | Which users need regional or post-level views, and which need national views only? | Management | – | RLS scopes |
| Q-BI-03 | Which aggregates may be published externally (NISR, the data-sharing platform), and with what suppression threshold? | Planning, DPO | – | Suppression, DSA-PROTO-HUB |
| Q-AN-01 | Is forecasting wanted? For which horizon and which decisions (staffing, budget)? | Planning | – | Analytics scope |
