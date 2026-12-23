# Tracklytics

A small data project on Snowflake that asks one question with real data:

> **What makes some Spotify tracks more popular than others?**

**Context:** This grew out of my university research on how Spotify's recommendation systems shape
what listeners discover. Instead of testing one guess, the project ranks every factor in the data
by how much it tells you about popularity, and reports whatever comes out on top.

> **Result:** Genre and artist each explain over 40% of the variation in popularity on unseen
> songs; no single sound feature explains more than about 4%. Inside a genre, popular tracks are
> slightly louder and less spoken, live-sounding or instrumental. Details in
> [FINDINGS.md](FINDINGS.md).

![Tracklytics dashboard: genre and artist explain far more of a track's popularity than any sound feature](docs/screenshots/01_headline_and_drivers.png)

---

## Dataset

[Spotify Tracks Dataset](https://www.kaggle.com/datasets/maharshipandya/-spotify-tracks-dataset)
by Maharshi Pandya on Kaggle: one CSV (`dataset.csv`) with popularity (0–100), artists, genre,
explicit flag and Spotify audio features such as danceability, energy, valence and tempo. The file
loaded here has 114,000 rows across 114 genres, 1,000 per genre (`outputs/raw_genre_summary.csv`);
the Kaggle page says 125 genres.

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
| 5 Drivers | [sql/04_popularity_drivers.sql](sql/04_popularity_drivers.sql) | Train/test split by song; scores every factor (artist, genre, lyrics, each audio feature) on unseen songs; leaderboard |
| 6 Within genre | [sql/05_within_genre_hits.sql](sql/05_within_genre_hits.sql) | In each genre, top 20% vs the rest, feature by feature, with a sign test across genres |
| 7 Model | [sql/06_prediction_model.sql](sql/06_prediction_model.sql) | One `SNOWFLAKE.ML.CLASSIFICATION` model on every factor except artist; feature importance; test-set metrics vs a baseline |
| 8 Dashboard | [app/streamlit_app.py](app/streamlit_app.py), [sql/07_deploy_dashboard.sql](sql/07_deploy_dashboard.sql) | Streamlit in Snowflake app and its deploy script |
| Runner | [scripts/run_sql.py](scripts/run_sql.py) | Runs the SQL in order and saves every result to `outputs/` |

The three analysis steps answer the question from different angles:

1. **Leaderboard:** if you only knew one thing about a song, which one would let you guess its
   popularity best? Each factor's averages are learned from 80% of the songs and scored on the
   other 20%, so factors with many values (like artist) cannot win by memorising.
2. **Within genre:** genres differ hugely in popularity and in sound. Comparing the top tracks
   with the rest *inside* each genre shows what matters once genre is held fixed.
3. **Model:** how well can everything together predict a hit, and which factors does the model
   lean on?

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

This runs `sql/01` … `sql/07` in order, uploads `data/dataset.csv` with `PUT`, writes each result
to `outputs/<name>.csv`, deploys the dashboard, and prints a summary with the headline numbers.
It stops at the first error.

The first column of `dataset.csv` (the pandas row index) has an empty header, which
`INFER_SCHEMA` rejects. The runner therefore uploads a copy, `data/load/dataset.csv`, whose
first header cell is `row_index`; no data values change and that column is left out of the
table.

To run one phase again:

```bash
python scripts/run_sql.py 04_popularity_drivers.sql
```

**Before phase 2 onwards:** open `outputs/infer_schema.csv` and check the column names match the
ones the later SQL uses (`"track_id"`, `"popularity"`, `"track_genre"`, …).

**Without Python:** you can paste each SQL file into a Snowsight worksheet and run it. `PUT` does
not work in worksheets, so upload `dataset.csv` to `TRACKLYTICS.RAW.TRACKS_STAGE` in the Snowsight
UI instead ([how](https://docs.snowflake.com/en/user-guide/data-load-local-file-system-stage-ui)),
skip the `PUT` line, and save results by hand.

### 4. Deploy the dashboard

`python scripts/run_sql.py` already deploys it with [sql/07_deploy_dashboard.sql](sql/07_deploy_dashboard.sql)
(app `TRACKLYTICS.ANALYTICS.TRACKLYTICS_DASHBOARD`). To do it by hand instead:

1. Run phases 01–06 first (the app reads tables they create).
2. In Snowsight, go to **Projects » Streamlit » + Streamlit App**.
3. Name it `Tracklytics`, choose database `TRACKLYTICS`, schema `ANALYTICS`, your warehouse,
   and the **warehouse** runtime.
4. Replace the example code with the contents of [app/streamlit_app.py](app/streamlit_app.py),
   add `altair` in the package picker (or use [app/environment.yml](app/environment.yml)),
   and click **Run**.

Newer Snowflake accounts create apps on the container runtime by default, which needs a compute
pool; the deploy script sets `RUNTIME_NAME = 'SYSTEM$WAREHOUSE_RUNTIME'` to avoid that.

**The first start can be slow.** After a deploy the page can sit on "Starting…" for several
minutes while Snowflake installs the packages. Leave it open; later visits start much faster.

## Results

Full write-up: **[FINDINGS.md](FINDINGS.md)**.

| | Result | Source (`outputs/`) |
|---|---|---|
| Rows loaded | 114,000 | `data_quality.csv` |
| Duplicate rows removed | 17,587 | `data_quality.csv` |
| Unique tracks analysed | 80,393 | `data_quality.csv` |
| Hit cutoff | popularity ≥ 55 (top 20%) | `hit_cutoff.csv` |
| Share of popularity explained on unseen songs: genre | 0.4486 | `driver_leaderboard.csv` |
| … artist | 0.4307 (0.6094 when the artist has other songs to learn from) | `driver_leaderboard.csv`, `artist_seen_only.csv` |
| … best single sound feature (instrumentalness) | 0.0415 | `driver_leaderboard.csv` |
| Within genres: top tracks louder | 82 of 114 genres | `genre_hit_summary.csv` |
| Within genres: energy higher for top tracks | 56 of 114 genres (no pattern) | `genre_hit_summary.csv` |
| Hit model vs baseline accuracy | 0.8549 vs 0.8036 (recall 0.4448, precision 0.7075, AUC 0.8870) | `model_metrics.csv` |
| Model's most important feature | track_genre | `feature_importance.csv` |

## More of the dashboard

**Inside each genre:** top tracks are louder in most genres, and less spoken, live-sounding or
instrumental.

![Share of genres where top tracks have more of each feature](docs/screenshots/02_inside_each_genre.png)

**Genres with the highest hit rate:**

![Top 20 genres by share of tracks that are hits](docs/screenshots/03_genre_hit_rate.png)

**The hit model:** genre matters far more to it than anything else.

![Hit model results and feature importance](docs/screenshots/04_hit_model.png)

## What has and has not been run

| Step | Status |
|---|---|
| `sql/01` … `sql/06` | **Run on Snowflake** (2026-12-21) with `scripts/run_sql.py`; every result is in `outputs/`. |
| `sql/07` dashboard deploy | **Run**: app `TRACKLYTICS.ANALYTICS.TRACKLYTICS_DASHBOARD` (warehouse runtime). Checked running in Snowsight on 2026-12-21; every section rendered (screenshot above). |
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
├── sql/            01 … 07, run in order
├── scripts/        run_sql.py
├── outputs/        query results as CSV (committed)
├── app/            streamlit_app.py, environment.yml
├── docs/           dashboard screenshots
└── data/           dataset.csv goes here (gitignored)
```
