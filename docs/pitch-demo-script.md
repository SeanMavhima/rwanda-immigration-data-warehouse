# Pitch demo script (5 minutes)

## Before you go on stage
1. Start PostgreSQL, the API and the console (README, *Quick start*).
2. Load the **medium** dataset, so the maps are full and the planted scenario events are detectable:
   ```bash
   python database/migrate.py --reset
   python synthetic-data/generate.py --scale medium
   python -m orchestration.runner --mode full
   python backend/app/seed_users.py
   ```
3. Log in as `analyst`. Get the code with `python backend/app/seed_users.py --otp analyst`; it changes every 30 seconds.
4. Open http://localhost:3000/pitch in a second tab. Press **F** for full screen. Use the **→** and **←** keys to move between slides.
5. Keep http://localhost:3000/command open in a third tab for the finale.

## The script

| Time | Slide | Say | Do |
|---|---|---|---|
| 0:00 | 1 · Title | "Rwanda serves travellers at 24 entry points, in 30 districts and through 50 missions abroad. Today no one can see all of it at once. RIDWIP is one warehouse for every border, office and embassy." | Let the counters run |
| 0:30 | 2 · Problem | "Nine systems, forty-three currencies, fifty time zones. We built a medallion warehouse: raw, cleaned, conformed, aggregated, governed." | Point at the flow |
| 1:05 | 3 · World | "This is a real map. Every embassy, high commission and honorary consulate of Rwanda, from public sources, and which mission serves each of 146 countries. It's versioned: here is mid-2024, when Brussels was still open and Madrid did not exist. Today: Luxembourg and Madrid are open. Every arc is a diplomatic bag." | Press **Mid-2024**, then **Today**; hover London |
| 1:40 | 4 · Drill-down | "Here is the whole country. Click: the domestic network. Click: a province. That is two clicks from national to one counter." | **Click** Domestic, then Western Province |
| 2:30 | 5 · Insights | "Nobody wrote these sentences. The warehouse found a visitor surge in the Western Province, at 15 standard deviations, and a slow diplomatic bag to London. Each comes with its evidence. It uses explainable statistics only: no AI service and no personal data." | Read the first two cards |
| 3:20 | 6 · Trust | "Every figure is reconciled from source to dashboard, across 11 of 11 entities, and 23 quality rules gate publication." | |
| 3:45 | 7 · Privacy | "Names never leave the raw layer. Access follows the organisation chart: our Europe analyst sees only European missions, never the national total." | Optional: log in as `consul_europe` in another tab |
| 4:20 | 8 · Impact | "From a prototype today, to a pilot at three missions, to national coverage." | Click **Open the Command Centre** |
| 4:40 | Command Centre | "This is the director's morning screen: live, national and scoped." | Let the ticker run, then stop |

## Likely questions from judges

- **"Is the embassy list real?"** Yes. The 50 missions match the published list, and MINAFFET gives 49 + 1. Each office cites its source, and you can open the table view under the map. The codes are fictional and the activity is synthetic.
- **Is the data real?** No. It is entirely synthetic. The network structure (entry points, missions, accreditation, holidays) comes from public sources cited in `docs/research/02-service-network-research.md`. The district offices are an assumption.
- **Are the insights AI?** No. They are transparent statistics (z-scores against a 12-month baseline, year-on-year comparisons, ratio outliers) with documented thresholds. They run in-country on aggregates. See `backend/app/services/insights.py`.
- **Were the surge and the London delay staged?** Yes. They are two documented **scenario events** in the synthetic generator (`SCENARIOS` in `synthetic-data/generate.py`), planted to show that the engine detects real signals. Say so if asked: it is a strength, because the engine found them without being told where to look.
- **How do you know the numbers are right?** Reconciliation runs on every load. The cube is tested so that every level adds up to the national total. There are 145 automated tests.
- **What does a real deployment need?** Data-sharing agreements, real source connections (change data capture at border posts), an in-country host, and DPO approval of the DPIA (`docs/security/dpia.md`).
