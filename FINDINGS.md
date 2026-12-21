# Tracklytics findings

> **Status: not run yet.** The SQL has not been executed against Snowflake, so no results exist.
> Every `TODO: run and fill in` below must be replaced with the value from the named file in
> `outputs/` after running `python scripts/run_sql.py`. Do not write any number here that is not
> in `outputs/`.

**Question:** What makes a Spotify track popular: how it sounds, or what genre it's in?

**Hypothesis:** Sound matters more. High-energy, danceable tracks are more popular regardless of
genre, because algorithmic playlists and short-form video favour upbeat songs.

The tests below were designed so the hypothesis can fail, and the pass/fail thresholds were fixed
before any data was run (see `sql/05_classification_model.sql`, section 6).

---

## 1. Data

| What | Value | Source |
|---|---|---|
| Rows loaded | TODO: run and fill in | `outputs/data_quality.csv`, metric `rows_in` |
| Rows dropped: missing key field | TODO: run and fill in | `data_quality.csv`, `dropped_missing_key_field` |
| Rows dropped: popularity = 0 | TODO: run and fill in | `data_quality.csv`, `dropped_popularity_zero` |
| Duplicate (track_id, genre) rows removed | TODO: run and fill in | `data_quality.csv`, `duplicate_track_genre_rows_removed` |
| Extra genre rows collapsed (same track, other genre) | TODO: run and fill in | `data_quality.csv`, `extra_genre_rows_collapsed` |
| Total duplicate rows removed | TODO: run and fill in | `data_quality.csv`, `total_duplicate_rows_removed` |
| Unique tracks analysed (CLEAN_TRACKS) | TODO: run and fill in | `data_quality.csv`, `rows_out_clean_tracks` |
| Hit cutoff (popularity ≥) | TODO: run and fill in | `data_quality.csv`, `hit_cutoff_popularity` |
| Actual hit rate | TODO: run and fill in | `data_quality.csv`, `hit_rate` |

**Decisions**

- **popularity = 0 was dropped.** Spotify gives 0 to tracks with (almost) no recent plays, which
  often means an old duplicate upload or a removed track rather than a song people chose not to
  play. The count is above; `outputs/popularity_zero_by_genre.csv` shows whether the drop hits
  some genres harder than others.
- **One row per track.** `TRACKS_BY_GENRE` keeps every genre a track is listed under (used for
  genre analysis); `CLEAN_TRACKS` keeps one row per track (used for the models).
- **IS_HIT** = top 20% of `CLEAN_TRACKS` by popularity (`PERCENT_RANK() >= 0.8`). Tied scores at
  the cutoff are treated the same, so the real hit rate can be slightly under 20%.

## 2. Within-genre test (does the pattern hold inside each genre?)

Inside each genre, tracks above the genre's median were compared with tracks below it.
If sound had no effect, the "high" half would win in about half the genres by chance.

| Feature split | Genres where the high half was more popular | Share | Median gap (popularity points) |
|---|---|---|---|
| Energy | TODO: run and fill in | TODO: run and fill in | TODO: run and fill in |
| Danceability | TODO: run and fill in | TODO: run and fill in | TODO: run and fill in |
| Energy + danceability | TODO: run and fill in | TODO: run and fill in | TODO: run and fill in |

Source: `outputs/within_genre_summary.csv` (per genre: `outputs/within_genre_by_genre.csv`).

## 3. Variance explained: genre vs sound

Share of the variance in popularity explained by which group a track is in
(between-group variance ÷ total variance). `chance_level` is what random groups of the same size
would explain.

| Grouping | Groups | Share explained | Chance level |
|---|---|---|---|
| Genre label | TODO: run and fill in | TODO: run and fill in | TODO: run and fill in |
| Sound: energy × danceability × valence (5 levels each) | TODO: run and fill in | TODO: run and fill in | TODO: run and fill in |
| Sound: 6 features (3 levels each) | TODO: run and fill in | TODO: run and fill in | TODO: run and fill in |

Source: `outputs/variance_explained.csv`. Best single feature as a straight line:
`outputs/best_single_feature_r2.csv` — TODO: run and fill in.

## 4. Classification models (test set, ~20% of tracks, never seen in training)

| Model | Accuracy | Baseline accuracy | Precision (hit) | Recall (hit) | F1 (hit) | AUC |
|---|---|---|---|---|---|---|
| Always "not a hit" (baseline) | TODO: run and fill in | — | — | TODO: run and fill in | — | TODO: run and fill in |
| SOUND_MODEL | TODO: run and fill in | TODO: run and fill in | TODO: run and fill in | TODO: run and fill in | TODO: run and fill in | TODO: run and fill in |
| SOUND_GENRE_MODEL | TODO: run and fill in | TODO: run and fill in | TODO: run and fill in | TODO: run and fill in | TODO: run and fill in | TODO: run and fill in |

Source: `outputs/model_metrics.csv`. Snowflake's own evaluation is in
`outputs/*_evaluation_metrics.csv` and `outputs/*_confusion_matrix.csv`.

**Top 3 features** (`outputs/feature_importance_top3.csv`)

| Rank | SOUND_MODEL | SOUND_GENRE_MODEL |
|---|---|---|
| 1 | TODO: run and fill in | TODO: run and fill in |
| 2 | TODO: run and fill in | TODO: run and fill in |
| 3 | TODO: run and fill in | TODO: run and fill in |

## 5. Verdict

**TODO: run and fill in** — copy `verdict` and `checks_passed` from `outputs/verdict.csv`
(SUPPORTED / PARTLY SUPPORTED / NOT SUPPORTED), then write two or three plain sentences that
explain it using only the numbers above.

The three checks (all must pass for SUPPORTED, none for NOT SUPPORTED):

1. The more energetic + danceable half is more popular in at least two thirds of genres.
2. The 125 sound buckets explain more popularity variance than the genre labels.
3. The sound-only model clearly beats guessing (AUC > 0.60) and adding genre improves AUC by less
   than 0.02.

## 6. Limitations

- **Spotify's popularity score is not "how good" or "how loved".** It is computed from recent
  play counts, so it rewards recency: an older classic can score lower than a new release.
- **The dataset is a snapshot.** Popularity was captured once; it changes daily.
- **Genre labels come from the dataset author**, who collected tracks by searching genres.
  One track can sit in several genres, and for the models each track keeps only its
  alphabetically first genre.
- **Correlation, not cause.** Even if upbeat tracks are more popular, this data cannot show that
  playlists or short-form video are the reason.
- **Sample design.** Tracks were collected genre by genre (see `outputs/raw_genre_summary.csv`
  for how evenly rows are spread), which is not how music is actually streamed.
