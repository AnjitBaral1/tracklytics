# Tracklytics

A small data project on Snowflake that asks one question with real data:

> **What makes a Spotify track popular: how it sounds, or what genre it's in?**

**Hypothesis:** Sound matters more. High-energy, danceable tracks are more popular regardless of
genre, because algorithmic playlists and short-form video favour upbeat songs.

**Context:** This grew out of my university research on how Spotify's recommendation systems shape
what listeners discover. The project is built so the hypothesis **can be proven wrong**, and it
reports whatever the data shows.

> **Result: the hypothesis is not supported.** Genre explains far more of a track's popularity
> than how it sounds. Details in [FINDINGS.md](FINDINGS.md).

---

## Dataset

[Spotify Tracks Dataset](https://www.kaggle.com/datasets/maharshipandya/-spotify-tracks-dataset)
by Maharshi Pandya on Kaggle: one CSV (`dataset.csv`) with popularity (0–100), genre, and
Spotify audio features such as danceability, energy, valence and tempo. The file loaded here has
114,000 rows across 114 genres, 1,000 per genre (`outputs/raw_genre_summary.csv`); the Kaggle page
says 125 genres.

The CSV is **not** in this repo. To get it:

1. Download it from the Kaggle page above (free account needed), **or** with the Kaggle CLI:

   ```bash
   kaggle datasets download -d maharshipandya/-spotify-tracks-dataset -p data --unzip
   ```

2. Make sure the file is at `data/dataset.csv` (the `data/` folder is gitignored).

## How it works

| Phase | File | What it does |
|---|---|---|
| 1–2 Load | [sql/01_setup_and_load.sql](sql/01_setup_and_load.sql) | Database, CSV file format (`PARSE_HEADER`), internal stage, `INFER_SCHEMA`, `CREATE TABLE … USING TEMPLATE`, `COPY INTO RAW_TRACKS`, sanity checks |
| 3 Clean | [sql/02_clean_and_model.sql](sql/02_clean_and_model.sql) | `TRACKS_BY_GENRE` (one row per track and genre), `CLEAN_TRACKS` (one row per track), `IS_HIT` (top 20% by `PERCENT_RANK`), data-quality summary |
| 4 Explore | [sql/03_explore.sql](sql/03_explore.sql) | Popularity and hit rate by genre, hits vs non-hits, correlations, explicit vs not |
| 5 Test | [sql/04_genre_vs_sound.sql](sql/04_genre_vs_sound.sql) | Within-genre median split; variance explained by genre vs sound |
| 6 Model | [sql/05_classification_model.sql](sql/05_classification_model.sql) | Two `SNOWFLAKE.ML.CLASSIFICATION` models (sound only, sound + genre), test-set metrics vs a baseline, verdict |
| 7 Dashboard | [app/streamlit_app.py](app/streamlit_app.py), [sql/06_deploy_dashboard.sql](sql/06_deploy_dashboard.sql) | Streamlit in Snowflake app and its deploy script |
| 8 Runner | [scripts/run_sql.py](scripts/run_sql.py) | Runs the SQL in order and saves every result to `outputs/` |

Three independent checks decide the verdict (thresholds fixed before running anything):

1. **Within genre:** is the more energetic + danceable half of each genre more popular in at least
   two thirds of genres?
2. **Variance:** do sound buckets explain more of the variation in popularity than genre labels?
3. **Models:** does the sound-only model clearly beat guessing, with genre adding little on top?

## How to run

### 1. Set up

You need a Snowflake account (a free trial works) and Python 3.9+.

```bash
python -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
cp .env.example .env    # then fill in your values; .env is gitignored
set -a; source .env; set +a
```

Credentials are read **only** from environment variables: `SNOWFLAKE_ACCOUNT`, `SNOWFLAKE_USER`,
`SNOWFLAKE_ROLE`, `SNOWFLAKE_WAREHOUSE`, and either `SNOWFLAKE_PASSWORD` or
`SNOWFLAKE_PRIVATE_KEY_FILE` (+ `SNOWFLAKE_PRIVATE_KEY_FILE_PWD`). Key-pair authentication is
recommended; keep the key file outside the repo.

The role needs to be able to create a database, and the `CREATE SNOWFLAKE.ML.CLASSIFICATION`
privilege on the schema (the owner of `TRACKLYTICS.ANALYTICS` has it). On a trial account,
`ACCOUNTADMIN` or `SYSADMIN` with `COMPUTE_WH` works.

### 2. Check the plan (no connection needed)

```bash
python scripts/run_sql.py --dry-run
```

### 3. Run every phase

```bash
python scripts/run_sql.py
```

This runs `sql/01` … `sql/06` in order, uploads `data/dataset.csv` with `PUT`, writes each result
to `outputs/<name>.csv`, deploys the dashboard, and prints a summary with the headline numbers.

The first column of `dataset.csv` (the pandas row index) has an empty header, which
`INFER_SCHEMA` rejects. The runner therefore uploads a copy, `data/load/dataset.csv`, whose
first header cell is `row_index`; no data values change and that column is left out of the
table. It stops at the first
error. To run one phase again:

```bash
python scripts/run_sql.py 04_genre_vs_sound.sql
```

**Before phase 2 onwards:** open `outputs/infer_schema.csv` and check the column names match the
ones the later SQL uses (`"track_id"`, `"popularity"`, `"track_genre"`, …).

**Without Python:** you can paste each SQL file into a Snowsight worksheet and run it. `PUT` does
not work in worksheets, so upload `dataset.csv` to `TRACKLYTICS.RAW.TRACKS_STAGE` in the Snowsight
UI instead ([how](https://docs.snowflake.com/en/user-guide/data-load-local-file-system-stage-ui)),
skip the `PUT` line, and save results by hand.

### 4. Deploy the dashboard

`python scripts/run_sql.py` already deploys it with [sql/06_deploy_dashboard.sql](sql/06_deploy_dashboard.sql)
(app `TRACKLYTICS.ANALYTICS.TRACKLYTICS_DASHBOARD`). To do it by hand instead:

1. Run phases 1–6 first (the app reads tables they create).
2. In Snowsight, go to **Projects » Streamlit » + Streamlit App**.
3. Name it `Tracklytics`, choose database `TRACKLYTICS`, schema `ANALYTICS`, your warehouse,
   and the **warehouse** runtime.
4. Replace the example code with the contents of [app/streamlit_app.py](app/streamlit_app.py),
   add `altair` in the package picker (or use [app/environment.yml](app/environment.yml)),
   and click **Run**.

Newer Snowflake accounts create apps on the container runtime by default, which needs a compute
pool; the deploy script sets `RUNTIME_NAME = 'SYSTEM$WAREHOUSE_RUNTIME'` to avoid that.

**The first start is slow.** After a deploy the page can sit on "Starting…" (Step 4 of 6,
"Waiting for response from server") for several minutes while Snowflake installs the packages.
Leave it open; later visits start much faster.

![Dashboard screenshot](docs/dashboard.png)

### 5. Write up

Fill in [FINDINGS.md](FINDINGS.md) using only values from `outputs/`.

## Results

Verdict: **NOT SUPPORTED** (0 of 3 checks passed). Full write-up: **[FINDINGS.md](FINDINGS.md)**.

| | Result | Source (`outputs/`) |
|---|---|---|
| Rows loaded | 114,000 | `data_quality.csv` |
| Duplicate rows removed | 17,587 | `data_quality.csv` |
| Unique tracks analysed | 80,393 | `data_quality.csv` |
| Hit cutoff | popularity ≥ 55 | `hit_cutoff.csv` |
| Within genres: energetic + danceable half more popular | 52 of 114 genres | `within_genre_summary.csv` |
| Popularity variance explained: genre vs sound | 0.3788 vs 0.0383 | `variance_explained.csv` |
| Sound-only model: accuracy vs baseline | 0.8089 vs 0.8085 (recall 0.0258) | `model_metrics.csv` |
| Sound + genre model: accuracy vs baseline | 0.8562 vs 0.8085 (recall 0.4439, AUC 0.8867) | `model_metrics.csv` |
| Top feature of the best model | track_genre | `feature_importance_top3.csv` |

High-energy, danceable tracks were not more popular across genres; genre carried most of the
signal.

## What has and has not been run

| Step | Status |
|---|---|
| `sql/01` … `sql/05` | **Run on Snowflake** (2026-12-20) with `scripts/run_sql.py`; every result is in `outputs/`. |
| `sql/06` dashboard deploy | **Run**: app created as `TRACKLYTICS.ANALYTICS.TRACKLYTICS_DASHBOARD` (warehouse runtime). Checked running in Snowsight on 2026-12-20; every chart and table rendered (screenshot above). |
| Not done | Re-running with popularity = 0 rows kept (see Limitations in FINDINGS.md). |

## Tools

Snowflake (SQL, internal stage, `INFER_SCHEMA`, `SNOWFLAKE.ML.CLASSIFICATION`, Streamlit in
Snowflake), Python with `snowflake-connector-python`, Streamlit and Altair.

## Repo layout

```
tracklytics/
├── README.md
├── FINDINGS.md
├── .env.example
├── .gitignore
├── requirements.txt
├── sql/            01 … 05, run in order
├── scripts/        run_sql.py
├── outputs/        query results as CSV (committed)
├── app/            streamlit_app.py
└── data/           dataset.csv goes here (gitignored)
```
