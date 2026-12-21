# Tracklytics findings

**Question:** What makes a Spotify track popular: how it sounds, or what genre it's in?

**Hypothesis:** Sound matters more. High-energy, danceable tracks are more popular regardless of
genre, because algorithmic playlists and short-form video favour upbeat songs.

**Verdict: NOT SUPPORTED** (0 of 3 checks passed, `outputs/verdict.csv`).

Every number below is copied from a file in `outputs/`, produced by running
`python scripts/run_sql.py` on Snowflake. Long decimals are rounded to 4 places. The pass/fail
thresholds were fixed before any data was run (`sql/05_classification_model.sql`, section 6).

---

## 1. Data

| What | Value | Source |
|---|---|---|
| Rows loaded | 114,000 (0 load errors) | `data_quality.csv` `rows_in`; `copy_into_result.csv` |
| Genres in the file | 114, exactly 1,000 rows each | `raw_genre_summary.csv` |
| Rows dropped: missing key field | 1 | `data_quality.csv` `dropped_missing_key_field` |
| Rows dropped: popularity = 0 | 16,019 | `data_quality.csv` `dropped_popularity_zero` |
| Duplicate (track_id, genre) rows removed | 274 | `data_quality.csv` `duplicate_track_genre_rows_removed` |
| Extra genre rows collapsed (same track, other genre) | 17,313 | `data_quality.csv` `extra_genre_rows_collapsed` |
| **Total duplicate rows removed** | **17,587** | `data_quality.csv` `total_duplicate_rows_removed` |
| Rows in TRACKS_BY_GENRE | 97,706 | `data_quality.csv` `rows_out_tracks_by_genre` |
| **Unique tracks analysed (CLEAN_TRACKS)** | **80,393** | `data_quality.csv` `rows_out_clean_tracks` |
| **Hit cutoff** | **popularity ≥ 55** (highest non-hit: 54) | `hit_cutoff.csv` |
| Hits / actual hit rate | 15,340 tracks / 0.1908 | `hit_cutoff.csv` |

Notes on the raw file (`raw_duplicates.csv`, `raw_exact_duplicates.csv`): 89,741 distinct
track IDs in 114,000 rows; 450 rows were exact copies of another row. The Kaggle page describes
125 genres, but the file contains 114.

**Decisions**

- **popularity = 0 was dropped** (16,019 rows, the single biggest cleaning step). Spotify gives 0
  to tracks with (almost) no recent plays, which often means an old duplicate upload or a removed
  track. `outputs/popularity_zero_by_genre.csv` shows how unevenly this falls across genres. This
  decision shapes every result below; rerunning with these rows kept is a sensible check.
- **One row per track for the models.** `TRACKS_BY_GENRE` keeps every genre a track is listed
  under; `CLEAN_TRACKS` keeps one. 67,752 tracks appear under exactly one genre; the rest appear
  under 2 to 9 (`genre_count_distribution.csv`).
- **IS_HIT** = top 20% by `PERCENT_RANK`. Because of ties at 55, the real hit rate is 0.1908.

## 2. What hits look like (exploration)

From `features_hits_vs_non_hits.csv` (differences in standard deviations, hits minus non-hits):

- The biggest differences are **instrumentalness (-0.2882)** and **liveness (-0.2415)**: hits are
  less instrumental and sound less "live". Danceability is next (+0.1689).
- **Energy is slightly *lower* for hits** (-0.0627), the opposite of the hypothesis.
- No single feature has a strong correlation with popularity. The strongest is instrumentalness
  (r = -0.1941, r² = 0.0377); energy is r = -0.0351 (`feature_correlations.csv`).
- Explicit tracks have a higher hit rate than non-explicit ones: 0.2770 vs 0.1827
  (`explicit_vs_non_explicit.csv`).

## 3. Within-genre test (does the pattern hold inside each genre?)

Inside each of the 114 genres, tracks above the genre's median were compared with tracks below
it. If a feature had no effect, the "high" half would win in about half the genres by chance.

| Feature split | Genres where the high half was more popular | Share | Median gap (popularity points) |
|---|---|---|---|
| Energy | 48 of 114 | 0.4211 | -0.53 |
| Danceability | 70 of 114 | 0.6140 | +0.33 |
| **Energy + danceability** | **52 of 114** | **0.4561** | **-0.11** |

Source: `within_genre_summary.csv` (per genre: `within_genre_by_genre.csv`).
High energy was *less* popular in most genres. Danceability alone leans the hypothesis's way, but
by a third of a popularity point and below the two-thirds bar. Together they look like chance.

## 4. Variance explained: genre vs sound

| Grouping | Groups | Share of popularity variance explained | Chance level |
|---|---|---|---|
| **Genre label** | 114 | **0.3788** | 0.0012 |
| Sound: 6 features, 3 levels each | 707 | 0.0745 | 0.0072 |
| Sound: energy × danceability × valence, 5 levels each | 125 | 0.0383 | 0.0013 |

Source: `variance_explained.csv`. Knowing a track's genre explains far more of the variation in
popularity than the comparable sound grouping (0.3788 vs 0.0383), and still far more than the
richer 6-feature grouping (0.0745). The best single feature as a straight line is
instrumentalness, r² = 0.0377 (`best_single_feature_r2.csv`).

## 5. Classification models (test set: 16,000 tracks never seen in training)

| Model | Accuracy | vs baseline | Precision (hit) | Recall (hit) | F1 (hit) | AUC |
|---|---|---|---|---|---|---|
| Always "not a hit" (baseline) | 0.8085 | — | — | 0.0000 | — | 0.5000 |
| SOUND_MODEL | 0.8089 | +0.0004 | 0.5232 | 0.0258 | 0.0491 | 0.7131 |
| **SOUND_GENRE_MODEL** | **0.8562** | **+0.0477** | **0.6949** | **0.4439** | **0.5417** | **0.8867** |

Source: `model_metrics.csv` (train/test split and hit rates: `split_check.csv`).

- The **sound-only model barely beats always guessing "not a hit"** (+0.0004 accuracy). It found
  79 of the 3,064 real hits (recall 0.0258). Its AUC of 0.7131 shows sound carries *some* signal
  for ranking tracks, just not enough to call hits.
- **Adding genre** lifts recall to 0.4439, F1 from 0.0491 to 0.5417 and AUC by 0.1736.

**Top 3 features** (`feature_importance_top3.csv`, Snowflake's importance score)

| Rank | SOUND_MODEL | SOUND_GENRE_MODEL |
|---|---|---|
| 1 | duration_min (0.1277) | **track_genre (0.2767)** |
| 2 | acousticness (0.1140) | duration_min (0.1047) |
| 3 | loudness (0.0977) | speechiness (0.0783) |

Energy and danceability are not in either model's top 3.

## 6. Verdict: NOT SUPPORTED

| Check | Result | Passed? |
|---|---|---|
| 1. Energetic + danceable half more popular in ≥ 2/3 of genres | 52 of 114 (0.4561) | No |
| 2. Sound buckets explain more variance than genre | 0.0383 vs 0.3788 | No |
| 3. Sound model AUC > 0.60 and genre adds < 0.02 AUC | 0.7131; genre adds 0.1736 | No |

In this dataset, genre matters far more than sound. High-energy, danceable tracks are **not**
more popular across genres: within genres, high energy was less popular more often than not,
and danceability's edge was small. Genre labels explain 0.3788 of the variation in popularity
against 0.0383 for comparable sound information, and adding genre turns a model that barely beats
guessing (recall 0.0258) into one that finds a large share of hits (recall 0.4439).

## 7. Limitations

- **Spotify's popularity score is not "how good" or "how loved".** It is computed from recent
  play counts, so it rewards recency: an older classic can score lower than a new release.
- **The dataset is a snapshot.** Popularity was captured once; it changes daily.
- **Genre labels come from the dataset author**, who collected 1,000 tracks per genre by searching
  genres. That sampling is not how music is streamed, and genre may partly stand in for *when*
  and *where* tracks were collected. For the models each track keeps only its alphabetically
  first genre.
- **Dropping popularity = 0 matters.** 16,019 rows were removed; results with them kept were not
  tested.
- **Correlation, not cause.** This data cannot show *why* genre matters, e.g. whether playlists,
  audience size or the dataset's sampling is responsible.
- **Audio features are Spotify's own estimates**, not measurements of the audio.
