# Phase 1b: DGIE Service Network Research (domestic offices, entry points, missions abroad)

**Project:** Rwanda Immigration Data Warehouse and Intelligence Platform (RIDWIP)
**Status:** Prototype research. NOT an officially approved DGIE document.
**Research date:** 2026-12-26
**Method:** Desk research using public web sources. Official sources were preferred: migration.gov.rw, minaffet.gov.rw, mininfra.gov.rw and the missions' own `rwandain<country>.gov.rw` sites. Secondary sources are marked as secondary. The reading rule of [01-institutional-legal-research.md](01-institutional-legal-research.md) applies: **VERIFIED**, **ASSUMPTION** or **UNKNOWN**.

The machine-readable result of this research is [`common/network.py`](../../common/network.py). It is the single source of truth for the warehouse reference data (generated into `V3__service_network_reference.sql`), for the synthetic generator and for the console maps.

---

## 1. Source register

| # | Source | URL | Key finding | How it is used | Confidence |
|---|---|---|---|---|---|
| N1 | DGIE: Border management | https://www.migration.gov.rw/our-services/border-management | DGIE manages entry and exit at two international airports (Kigali, and Bugesera, under construction), Kamembe airport, the lake ports of Nkora and Ruganda, and the land posts, listed by neighbouring country | 25 entry points in `ref.border_post` and `ref.org_unit`, each with post type (AIR / LAND / LAKE) and neighbour. Bugesera is `PLANNED` | High |
| N2 | MINAFFET: Diplomatic missions | https://minaffet.gov.rw/diplomatic-missions ; https://minaffet.gov.rw/diplomatic-missions-1 | Rwanda has about 49 embassies or high commissions and one consulate-general, accredited to about 147 countries, plus honorary consuls | 50 current missions (`MISSION` / `CONSULATE`) and `ref.mission_accreditation` (resident and non-resident) | High (network); Medium (exact country lists) |
| N3 | MINAFFET FAQ | https://minaffet.gov.rw/media-hub/faq | Missions provide consular services to Rwandans abroad | Consular service capability per mission | Medium |
| N4 | Wikipedia: List of diplomatic missions of Rwanda | https://en.wikipedia.org/wiki/List_of_diplomatic_missions_of_Rwanda | City-level list of current missions. Brussels closed in 2025; some missions are planned | Mission cities and coordinates. M-BRU is end-dated 2025-03-16 as an SCD2 / effective-dated record | Medium (secondary) |
| N5 | Embassy of Rwanda in Canada: e-passport | https://www.rwandaincanada.gov.rw/services/service-details/cnd-e-passport | The diaspora applies on Irembo, then gives biometrics at the mission. The booklet is printed in Kigali and collected at the mission | The consular process: `PASSPORT_BIOMETRICS` → diplomatic bag (`fact_document_dispatch`) → `PASSPORT_COLLECTION` | High |
| N6 | Embassy of Rwanda in the USA: passport | https://www.rwandainusa.gov.rw/services/service-details/passport-3usa | The same Irembo + mission biometrics flow, with collection at the embassy | As N5 | High |
| N7 | Rwanda High Commission in Kenya: e-passport step by step | https://www.rwandainkenya.gov.rw/fileadmin/user_upload/Kenya_user_upload/Documents/e-Passport_step_by_step_application.pdf | Step-by-step diaspora application | As N5 | High |
| N8 | Rwanda missions in Zimbabwe, the Netherlands and Sudan: announcements to Rwandans abroad | https://www.rwandainzimbabwe.gov.rw/actualites/info-details/public-announcement-for-rwandan-community-living-abroad-7 ; https://www.rwandainthenetherlands.gov.rw/info/info-details/public-announcement-for-rwandan-community-living-abroad ; https://www.rwandainsudan.gov.rw/services/service-details/e-passport | Missions run diaspora e-passport and ID services | Consular demand at every consular mission | Medium |
| N9 | DGIE: e-Passport | https://www.migration.gov.rw/our-services/e-passport-1 | The e-passport is applied for online (Irembo) | `channel` = ONLINE for application, plus the service point that captures biometrics | High |
| N10 | MININFRA: Rusizi II one-stop border post handed over | https://mininfra.gov.rw/updates/news-details/government-of-rwanda-receives-new-rusizi-ii-osbp-facility-enhancing-domestic-and-regional-trade | A new Rusizi II OSBP facility was received in 2025 | RZ2 has two SCD2 versions in `ref.border_post` and `gold.dim_border_post`, `is_one_stop` from 2025-06-05 | High (facility); Medium (exact effective date) |
| N11 | TradeMark Africa: Kagitumba OSBP; Gatuna OSBP | https://trademarkafrica.com/onestopborderposts/border_post/kagitumba-rw ; https://www.trademarkafrica.com/news/works-on-gatuna-one-stop-border-post-near-completion | Kagitumba, Gatuna and Rusumo operate as one-stop border posts | `is_one_stop` flags | Medium (secondary) |
| N12 | Wikipedia: Rusumo | https://en.wikipedia.org/wiki/Rusumo,_Rwanda | Location of the Rusumo crossing with Tanzania | Coordinates | Medium (secondary) |
| N13 | Women Connect: permits and foreigner IDs | https://www.womenconnect.org/web/rwanda/immigration-info/-/asset_publisher/H9Rs5TzVjWP8/content/permits-and-foreigner-ids | Foreigner ID and permit services, including through the RDB One Stop Centre | `SD-RDB` service desk; `FOREIGNER_ID` service | Low (secondary) |
| N14 | Irembo support: visa application | https://support.irembo.gov.rw/en/support/solutions/articles/47001155415-how-to-apply-for-a-visa-on-irembogov | Visas are applied for online and decided centrally | Online visas are attributed to HQ | Medium |
| N15 | Public holidays: Wikipedia, gov.rw, Office Holidays, Swiss FDFA | https://en.wikipedia.org/wiki/Public_holidays_in_Rwanda ; https://www.gov.rw/holidays ; https://www.officeholidays.com/countries/rwanda/2026 ; https://www.eda.admin.ch/countries/rwanda/en/home/news/official-holidays.html | Fixed-date national holidays, Easter-related holidays, Eid al-Fitr and Eid al-Adha (dates vary). Umuganda community work is on the last Saturday of the month | `ref.public_holiday` (2022–2027), `dim_date.is_public_holiday`, `is_umuganda`, `is_working_day`. Office queues are generated on working days only | High (fixed dates); Medium (Eid dates, which are announced each year) |

## 2. What the warehouse models, and on what basis

| Element | Count | Basis |
|---|---|---|
| Networks (top of the hierarchy below HQ) | 3: domestic (`NET-DOM`), border (`NET-BRD`), overseas (`NET-OVS`) | **ASSUMPTION**: an analytical grouping, not DGIE's legal structure |
| Regions | 5 provinces (`PRV-*`); 6 border sectors (`BR-AIR`, `BR-LAKE`, one per neighbour); 4 continents (`CONT-*`) | Provinces VERIFIED (administrative map). The sector and continent groupings are an ASSUMPTION |
| Regional passport offices | 5 (`PO-KGL`, `PO-HUY`, `PO-MUS`, `PO-RBV`, `PO-NYG`) | Codes kept from v1. Names are fictional. **UNKNOWN**: the real list of DGIE regional offices |
| District immigration offices | 30 (`DO-<district>`), one per district | **ASSUMPTION**. No official public list was found. Each district is modelled as a service point offering passport enrolment, laissez-passer and foreigner-ID enrolment. To be validated (Q-N1) |
| Service desk | 1 (`SD-RDB`) | N13 (secondary) |
| Entry points | 25: 3 airports (1 planned), 2 lake ports, 20 land posts | N1. Volumes and weights are fictional |
| Missions abroad | 50 current (49 embassies / high commissions + 1 consulate-general), plus Brussels end-dated in 2025 | N2, N4. Permanent missions (Geneva, New York) carry no consular capability: an **ASSUMPTION** |
| Accreditations | 146 countries served today, plus history (V5) | Resident: VERIFIED by the mission's location. Non-resident: 83 countries from the published list of concurrent accreditations (S-WIKI-LIST, V5); the remaining 16 are a **rule-based ASSUMPTION** by region (`basis = 'RULE'`). See section 5 |
| Services | 10 (5 from v1, plus laissez-passer, foreigner ID, border pass, ETD, diaspora NID) | Service names follow DGIE pages. Charter target days are **illustrative** |
| Currencies | 41 mission currencies, with monthly FX to USD | **ILLUSTRATIVE** rates (deterministic, not official). Their purpose is to exercise multi-currency conversion |
| Time zones | One IANA zone per service point | VERIFIED by city. The consular source deliberately stores naive local time |

## 3. Unknowns turned into discovery questions

| # | Question for DGIE / MINAFFET | Why it matters |
|---|---|---|
| Q-N1 | Which districts host a DGIE office, and which services does each provide? | Replaces the 30-district assumption. The hierarchy and coverage fact change, but the schema does not |
| Q-N2 | Does a consular case-management system exist at missions, and who owns it (DGIE or MINAFFET)? | Decides whether SRC-08 is a real source, the data-sharing agreement and the RLS ownership |
| Q-N3 | How are printed passports tracked from Kigali to missions (diplomatic bag references, milestones)? | Grain and milestones of `fact_document_dispatch` |
| Q-N4 | Is there a queue / visitor management system at offices and posts? | SRC-09 and `fact_office_visit` |
| Q-N5 | The official accreditation list per mission, with effective dates | Replaces the RULE-based accreditations |
| Q-N6 | Which consular fees are charged locally, in which currency, and at which official rate? | Fee conversion (DQ16) and the revenue mart |

## 4. Deliberately not modelled
- Honorary consuls' **transactions**: they run no DGIE system, so they carry no facts. Since V5 the honorary consulates themselves are modelled as reference data (section 5). Consuls' personal names are never stored.
- Officers and staff at service points: no person-level staff analytics.
- Applicant-level consular data in Gold: only the consular request type, service, mission, dates, status and fees. The national ID in the consular source is excluded by the ingestion contract, so it never reaches Bronze.

## 5. World presence (V5): Rwanda's missions and honorary consulates abroad

Retrieved 2026-12-26. Each fact is in `ref.reference_source`, and every overseas org unit and published accreditation cites one (`source_code`). Personal names of ambassadors and honorary consuls appear in some sources; they are deliberately **not** stored.

| Code | Source | URL | Used for | Evidence |
|---|---|---|---|---|
| S-MINAFFET | MINAFFET: diplomatic missions | https://www.minaffet.gov.rw/diplomatic-missions-1 | "49 diplomatic missions and 1 consulate-general covering 147 countries, and 37 honorary consuls in 17 countries" (check totals: warehouse has 50 missions and 146 countries served) | OFFICIAL |
| S-WIKI-LIST | List of diplomatic missions of Rwanda | https://en.wikipedia.org/wiki/List_of_diplomatic_missions_of_Rwanda | The 50 current missions (all match `common/network.py`), the concurrent accreditations, the closures (Brussels 2025) and the planned openings (Baku, Muscat, Brussels reopening) | SECONDARY |
| S-WIKI-ESP | Rwanda–Spain relations | https://en.wikipedia.org/wiki/Rwanda%E2%80%93Spain_relations | Spain covered from Paris, with an honorary consulate in Madrid, before the embassy opened | SECONDARY |
| S-NT-MAD | The New Times: Madrid embassy | https://www.newtimes.co.rw/article/39412 | Embassy established on 2 October 2026 (credentials presented). Read through search snippets only: the site refuses automated fetches | SECONDARY |
| S-IGIHE-LUX | IGIHE: first embassy in Luxembourg | https://en.igihe.com/news/article/amb-aurore-mimosa-presents-credentials-as-rwanda-opens-first-embassy-in | Resident embassy from 20 March 2025; previously an honorary consulate, with accreditation from Brussels | SECONDARY |
| S-MOFA-JP | Ministry of Foreign Affairs of Japan: foreign consulates | https://www.mofa.go.jp/about/emb_cons/protocol/ | Honorary consulate of Rwanda in Kobe, established 1 April 2026 | OFFICIAL |
| S-NT-KOB | The New Times: consulate in Kansai | https://www.newtimes.co.rw/article/38979/news/international/photos-rwanda-opens-consulate-in-japans-kansai-region | Kobe inauguration ceremony, 15 September 2026 | SECONDARY |
| S-HC-IN-CCU | High Commission of Rwanda in India: Kolkata | https://www.rwandainindia.gov.rw/actualites/info-details/rwanda-officially-opens-its-honorary-consulate-in-kolkata-the-third-in-india-and-commissions-mr-rudra-chatterjee | Kolkata, opened 31 January 2023, "the third in India" (with Mumbai and Bengaluru) | OFFICIAL |
| S-HC-IN-KTM | High Commission of Rwanda in India: Kathmandu | https://www.rwandainindia.gov.rw/actualites/info-details/rwanda-signs-a-bilateral-air-service-agreement-with-nepal-and-opens-a-honorary-consulate-in-kathmandu | Kathmandu, inaugurated during the 3–5 December 2023 visit (day approximate) | OFFICIAL |
| S-EMB-DE | Embassy of Rwanda in Germany: honorary consulates | https://www.rwandaingermany.gov.rw/cooperation | Magdeburg, Tutzing (Bavaria), Hamburg, Frankfurt (Hesse); no dates | OFFICIAL |
| S-HCCD-IN | HCCD India: honorary consuls by city | https://www.hccdindia.com/hony-cosuls-of-city-state | Corroborates Mumbai and Bengaluru | SECONDARY |
| S-EMBPAGES | EmbassyPages: Rwanda abroad | https://www.embassypages.com/rwanda | Chicago and Melbourne honorary consulates (read through search snippets: the site refuses automated fetches) | SECONDARY |
| S-AGACIRO-AZE | Agaciro Press: embassy in Azerbaijan | https://agaciropress.com/rwanda-plans-to-open-embassy-in-azerbaijan/ | Baku announced | SECONDARY |

**What changed in the warehouse (`V5__world_presence.sql`, generated by `database/tools/generate_world_presence.py`):**

- **Honorary consulates:** `org_type = 'HONORARY_CONSULATE'` was added. There are 13 units, each under its continent with a `supervising_org` mission. Two of them (Luxembourg and Madrid) are end-dated when the embassy opened; that closure date is an **ASSUMPTION**. The 13 found are fewer than MINAFFET's 37, because only the ones with a public source are recorded.
- **Opening dates as SCD2 history:**
  - Luxembourg opened on 2025-03-20 and Madrid on 2026-10-02.
  - Before those dates, LUX was served from Brussels and ESP from Paris.
  - Rule-based rows that pointed at Madrid (Serbia, Croatia) are split at the opening date.
  - The generator creates no activity before a mission opens.
- **Published accreditations:** these replace the V3 rule-based guesses as a type-1 correction, because the guesses never described a real period. V3 had labelled its illustrative pairs "PUBLISHED"; they are now honestly `RULE`.
- **ISO numeric codes** were added to `ref.country` and `gold.dim_country`. They are the join key to the Natural Earth geometry (world-atlas 50m, ISC licence), which is bundled in `frontend/public/geo/`, so no map tile server is called.
- **Planned missions** are in `ref.mission_plan`.
- **DQ23** checks that every country is served by a mission today.

**Not used:** the MINAFFET PDF "List of honorary consuls" (April 2025) lists **foreign** honorary consuls accredited **in Kigali**, not Rwanda's consuls abroad.

**Discovery question Q-N7:** the official MINAFFET list of Rwanda's 37 honorary consulates, with opening dates and the services each offers (for example passport hand-over). This would complete the HONORARY_CONSULATE rows and might give them a service capability.
