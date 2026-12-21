# Tracklytics findings

**Question:** What makes some Spotify tracks more popular than others?

**Short answer:** Mostly *which genre it is in* and *who made it*. Each of those alone explains
over 40% of the variation in popularity on songs the analysis had not seen. No single sound
feature explains more than about 4%. Inside a genre, the most popular tracks tend to be a little
louder and a little less wordy, live-sounding and instrumental than the rest, but those
differences are small.

Every number below is copied from a file in `outputs/`, produced by running
`python scripts/run_sql.py` on Snowflake. Long decimals are rounded.

> This is the second version of the project. The first asked "sound or genre?" and tested the
> hypothesis that sound matters more (it was not supported). That version is in the git history.

---

## 1. Data

| What | Value | Source |
|---|---|---|
| Rows loaded | 114,000 (0 load errors) | `data_quality.csv` `rows_in`; `copy_into_result.csv` |
| Genres in the file | 114, exactly 1,000 rows each | `raw_genre_summary.csv` |
| Rows dropped: missing key field | 1 | `data_quality.csv` |
| Rows dropped: popularity = 0 | 16,019 | `data_quality.csv` |
| **Total duplicate rows removed** | **17,587** | `data_quality.csv` `total_duplicate_rows_removed` |
| Rows in TRACKS_BY_GENRE (one per track and genre) | 97,706 | `data_quality.csv` |
| **Unique tracks analysed (CLEAN_TRACKS)** | **80,393** | `data_quality.csv` `rows_out_clean_tracks` |
| **Hit cutoff** | **popularity ≥ 55** (top 20%) | `hit_cutoff.csv` |
| Hits / actual hit rate | 15,340 tracks / 0.1908 | `hit_cutoff.csv` |
| Train / test split (by song) | 64,112 / 16,281 tracks | `split_check.csv` |

**Decisions**

- **popularity = 0 was dropped** (16,019 rows). Spotify gives 0 to tracks with (almost) no recent
  plays, which often means an old duplicate upload or a removed track. It falls very unevenly:
  jazz lost 681 of its 1,000 rows (`popularity_zero_by_genre.csv`).
- **One row per track** in `CLEAN_TRACKS`. 67,752 tracks are listed under one genre; the rest
  under 2 to 9 (`genre_count_distribution.csv`). Each keeps its alphabetically first genre, so
  `songwriter` has no tracks left in `CLEAN_TRACKS` (all of them are also listed as
  `singer-songwriter`; `genres_missing_from_clean_tracks.csv`). The within-genre test (section 4)
  uses all 114 genres.
- **Train/test split by song, not by track ID.** The same song released twice (for example as a
  single and on an album) has two track IDs; hashing the track name + artists keeps both copies
  on the same side, so no test song is "seen" through its twin.

## 2. First look: hits vs non-hits

From `features_hits_vs_non_hits.csv` (hits minus non-hits, in standard deviations):

- The biggest differences are **instrumentalness (-0.29)** and **liveness (-0.24)**: hits are
  less instrumental and sound less "live". Danceability is next (+0.17).
- Energy is slightly lower for hits (-0.06) and valence (mood) barely differs (+0.01).
- Explicit tracks have a higher hit rate than non-explicit ones: 0.2770 vs 0.1827
  (`explicit_vs_non_explicit.csv`).
- Genres differ enormously. 94% of pop-film tracks are hits, against 0% of iranian, romance,
  grindcore and tango tracks (`genre_top15_by_popularity.csv`, `genre_bottom15_by_popularity.csv`).

These comparisons mix genres together, which sections 3 and 4 deal with.

## 3. Which single factor tells you the most? (`sql/04_popularity_drivers.sql`)

**Method.** For each factor, the average popularity of every value (every artist, every genre,
every tenth of danceability, …) was learned from the 80% training songs. Those averages were then
used to guess the popularity of the 20% test songs. The score is how much of the variation in
popularity the guesses explain (R² on unseen songs: 0 = no better than guessing the average).
Scoring on unseen songs stops factors with many values, like artist, from looking good just by
memorising.

| Rank | Factor | Kind | Share of popularity explained |
|---|---|---|---|
| 1 | **Genre** | Genre | **0.4486** |
| 2 | **Artist** | Who made it | **0.4307** |
| 3 | Instrumentalness | Sound | 0.0415 |
| 4 | Duration | Sound | 0.0312 |
| 5 | Acousticness | Sound | 0.0282 |
| 6 | Energy | Sound | 0.0228 |
| 7 | Danceability | Sound | 0.0095 |
| 8 | Loudness | Sound | 0.0088 |
| 9 | Valence (mood) | Sound | 0.0070 |
| 10 | Speechiness | Sound | 0.0048 |
| 11 | Liveness | Sound | 0.0044 |
| 12 | Time signature | Music theory | 0.0038 |
| 13 | Explicit lyrics | Lyrics | 0.0031 |
| 14 | Tempo | Sound | 0.0023 |
| 15 | Musical key | Music theory | 0.0000 |
| 16 | Mode (major/minor) | Music theory | -0.0001 |

Source: `driver_leaderboard.csv`.

**Artist, looked at more closely.** Artist can only help when the artist has other songs in the
training set. That was true for 71% of test songs (`level_seen_share` 0.7137); the rest were
guessed with the overall average. On just those 11,620 songs, artist explains **0.6094** and genre
**0.4723** (`artist_seen_only.csv`). So when the artist is known, *who made the song* is the
strongest single clue in this data.

## 4. Inside the same genre, what do the top tracks share? (`sql/05_within_genre_hits.sql`)

**Method.** In each genre, the top 20% by popularity were compared with the rest of that genre,
feature by feature. If a feature had nothing to do with popularity, the top tracks would have
more of it in about half the genres. A sign test says whether the split is more uneven than
chance would give (|z| ≥ 1.96, under a 5% chance).

All 114 genres were tested; each had between 62 and 198 top tracks
(`genre_hit_sample_check.csv`). Explicit lyrics were compared in 105 genres: the other 9
(for example children, classical and sleep) have no explicit tracks at all (`genre_hit_gaps.csv`).

| Feature | Genres where top tracks have more | z | Pattern | Typical gap (SD) |
|---|---|---|---|---|
| Loudness | 82 of 114 | 4.68 | **louder** in most genres | 0.075 |
| Speechiness | 31 of 114 | -4.87 | **less spoken word** in most genres | -0.051 |
| Liveness | 35 of 114 | -4.12 | **less live-sounding** in most genres | -0.102 |
| Instrumentalness | 41 of 114 | -3.00 | **less instrumental** in most genres | -0.082 |
| Acousticness | 47 of 114 | -1.87 | no consistent pattern | -0.039 |
| Danceability | 66 of 114 | 1.69 | no consistent pattern | 0.068 |
| Duration | 48 of 114 | -1.69 | no consistent pattern | -0.037 |
| Explicit lyrics | 58 of 105 | 1.07 | no consistent pattern | 0.041 |
| Valence (mood) | 62 of 114 | 0.94 | no consistent pattern | 0.027 |
| Tempo | 58 of 114 | 0.19 | no consistent pattern | 0.002 |
| Energy | 56 of 114 | -0.19 | no consistent pattern | -0.007 |

Source: `genre_hit_summary.csv` (per genre: `genre_hit_gaps.csv`). "Typical gap" is the median
over genres of (top-track average − rest average) ÷ the genre's standard deviation; about 0.2 is
usually called a small effect.

**Reading it.** Within a genre, the most popular tracks lean polished and studio-made: a bit
louder, with fewer spoken words, less of a live feel and more vocals. These patterns are
consistent but small, all well under 0.2 standard deviations. Energy, tempo and mood show no
pattern once genre is held fixed. Explicit tracks' higher hit rate overall (section 2) does not
hold consistently inside genres, which suggests it mostly reflects which genres have explicit
lyrics.

## 5. Putting it together: one model (`sql/06_prediction_model.sql`)

A `SNOWFLAKE.ML.CLASSIFICATION` model was trained on the training songs with genre, explicit
lyrics and every audio feature (not the artist name: the training songs alone have 25,562 different
artist credits (`driver_leaderboard.csv`), which a model would mostly memorise). It was tested on the 16,281 test songs.

| Model | Accuracy | Precision (hit) | Recall (hit) | F1 | AUC |
|---|---|---|---|---|---|
| Baseline (always "not a hit") | 0.8036 | – | 0.0000 | – | 0.5000 |
| **HIT_MODEL** | **0.8549** | **0.7075** | **0.4448** | **0.5462** | **0.8870** |

Source: `model_metrics.csv`. In words: the model found 44% of the real hits, 71% of the tracks
it called hits really were hits, and it ranks a random hit above a random non-hit 89% of the time.

What it relies on most (`feature_importance.csv`): **track genre (0.2747)**, far ahead of
duration (0.0947), loudness (0.0720), valence (0.0690) and energy (0.0680). Explicit lyrics
(0.0137), mode (0.0053) and time signature (0.0033) matter least.

## 6. Conclusion

In this dataset, a track's popularity is mostly about **context**, not **sound**: which genre it
belongs to and which artist made it each explain over 40% of the variation on unseen songs, while
the best single sound feature explains about 4%. Inside a genre, popular tracks are slightly
louder and less spoken, live-sounding or instrumental, but those differences are small.
High-energy, upbeat or fast tracks are not more popular once genre is taken into account.

## 7. Limitations

- **Patterns, not causes.** Genre and artist go with popularity; this data cannot show that
  changing them would change it, or *why* they matter.
- **Genre stands for more than style.** A genre's popularity also reflects its audience size,
  language and market. Pop-film (Indian film music) has a 94% hit rate, which most likely reflects
  a very large audience rather than how the songs sound.
- **The dataset was sampled by genre.** The author collected 1,000 tracks per genre by searching,
  so part of genre's effect may come from how tracks were chosen in each genre.
- **Artist may be slightly flattered.** The split keeps exact repeats of a song together, but a
  re-titled version (for example "– Remastered") by the same artist could still be on the other
  side.
- **Spotify's popularity score rewards recent plays**, and the dataset is a one-time snapshot.
- **Dropping popularity = 0 matters.** 16,019 rows were removed; results with them kept were not
  tested.
- **Genres overlap.** A track can be listed under several genres, so the 114 within-genre
  comparisons are not fully independent; the sign test treats them as if they were.
- **Audio features are Spotify's own estimates**, not measurements of the audio.
