# Tracklytics

A small data project on Snowflake that asks one question with real data:

> **What makes a Spotify track popular: how it sounds, or what genre it's in?**

**Hypothesis:** Sound matters more. High-energy, danceable tracks are more popular regardless of
genre, because algorithmic playlists and short-form video favour upbeat songs.

**Context:** This grew out of my university research on how Spotify's recommendation systems shape
what listeners discover. The project is built so the hypothesis **can be proven wrong**, and it
reports whatever the data shows.

> **Status:** all code is written, but nothing has been run against Snowflake yet, so `outputs/`
> is empty and [FINDINGS.md](FINDINGS.md) contains `TODO: run and fill in` placeholders.
> See [What has and has not been run](#what-has-and-has-not-been-run).

---

## Dataset

[Spotify Tracks Dataset](https://www.kaggle.com/datasets/maharshipandya/-spotify-tracks-dataset)
by Maharshi Pandya on Kaggle: one CSV (`dataset.csv`, about 114,000 rows, 125 genres) with
popularity (0–100), genre, and Spotify audio features such as danceability, energy, valence and
tempo.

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
| 7 Dashboard | [app/streamlit_app.py](app/streamlit_app.py) | Streamlit in Snowflake app |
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

This runs `sql/01` … `sql/05` in order, uploads `data/dataset.csv` with `PUT`, writes each result
to `outputs/<name>.csv`, and prints a summary with the headline numbers. It stops at the first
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

1. Run phases 1–6 first (the app reads tables they create).
2. In Snowsight, go to **Projects » Streamlit » + Streamlit App**.
3. Name it `Tracklytics`, choose database `TRACKLYTICS`, schema `ANALYTICS`, and your warehouse.
4. Replace the example code with the contents of [app/streamlit_app.py](app/streamlit_app.py)
   and click **Run**.

The app uses only `streamlit`, `pandas` and `altair`, which Streamlit in Snowflake provides.

![Dashboard screenshot](docs/dashboard.png)
<!-- TODO: add a screenshot of the running dashboard at docs/dashboard.png -->

### 5. Write up

Fill in [FINDINGS.md](FINDINGS.md) using only values from `outputs/`.

## Results

See **[FINDINGS.md](FINDINGS.md)**. TODO: run and fill in a two-line summary of the verdict here.

## What has and has not been run

| Step | Status |
|---|---|
| `sql/01` … `sql/05` on Snowflake | **Not run.** No Snowflake credentials or `dataset.csv` were available where this was written. |
| `outputs/` | **Empty** until the runner is executed. |
| `scripts/run_sql.py --dry-run` | Run: all 5 files split into 76 statements as intended. |
| SQL syntax | Every statement parses with the `sqlglot` Snowflake parser (the ML-specific statements are not checked by it). |
| Logic of `sql/02`–`04` and the metric/verdict SQL in `sql/05` | Run on **synthetic** data in DuckDB, not Snowflake: the tests detected a planted sound effect, and also rejected it when only a genre effect was planted; accuracy/precision/recall/AUC matched a brute-force Python check. None of those synthetic numbers appear anywhere in this repo. |
| Model training, `PREDICT`, `SHOW_*` methods | **Not run** (Snowflake only). |
| Dashboard | Rendered without errors in Streamlit's test harness against the synthetic tables; **not** deployed to Snowflake. |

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
