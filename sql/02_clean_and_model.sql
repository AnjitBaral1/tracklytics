-- =====================================================================
-- Tracklytics | 02_clean_and_model.sql
-- Phase 3: clean the raw rows and build the analysis tables.
--
-- Builds, in TRACKLYTICS.ANALYTICS:
--   RAW_TRACKS_FLAGGED  view   raw rows + flags for "missing key field" and "popularity = 0"
--   TRACKS_BY_GENRE     table  one row per (track_id, track_genre), for genre analysis
--   CLEAN_TRACKS        table  one row per track_id, with IS_HIT, for modelling
--   HIT_CUTOFF          view   the popularity score that separates hits from non-hits
--   DATA_QUALITY        view   rows in, rows dropped and why, rows out
--
-- Decisions (also written up in FINDINGS.md)
--   * Missing key fields: a row is dropped if any column the analysis uses is NULL.
--   * popularity = 0: these rows are DROPPED. On Spotify a score of 0 usually means
--     the track has (almost) no recent plays, often because it is an old duplicate
--     upload, a removed track, or a version that is not the one people stream. Keeping
--     them would mix "unavailable" with "unpopular". The number of rows affected is
--     reported in DATA_QUALITY so the reader can judge the impact.
--   * IS_HIT = 1 for the top 20% of CLEAN_TRACKS by popularity, using PERCENT_RANK.
--     Ties: every track with the same popularity gets the same PERCENT_RANK, so
--     tracks at the cutoff score are either all hits or all non-hits. The real hit
--     share can therefore be a bit under 20%; it is reported in HIT_CUTOFF.
-- =====================================================================

CREATE SCHEMA IF NOT EXISTS TRACKLYTICS.ANALYTICS;
USE SCHEMA TRACKLYTICS.ANALYTICS;

-- ---------------------------------------------------------------------
-- 1. Flag rows we will drop (kept as a view so the counts can be audited)
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW RAW_TRACKS_FLAGGED AS
SELECT
    r.*,
    (   "track_id"         IS NULL OR "track_name"   IS NULL OR "artists"     IS NULL
     OR "track_genre"      IS NULL OR "popularity"   IS NULL OR "duration_ms" IS NULL
     OR "explicit"         IS NULL OR "danceability" IS NULL OR "energy"      IS NULL
     OR "key"              IS NULL OR "loudness"     IS NULL OR "mode"        IS NULL
     OR "speechiness"      IS NULL OR "acousticness" IS NULL OR "instrumentalness" IS NULL
     OR "liveness"         IS NULL OR "valence"      IS NULL OR "tempo"       IS NULL
     OR "time_signature"   IS NULL
    )                     AS is_missing_key_field,
    ("popularity" = 0)    AS is_zero_popularity
FROM TRACKLYTICS.RAW.RAW_TRACKS r;

-- ---------------------------------------------------------------------
-- 2. TRACKS_BY_GENRE: one row per (track_id, track_genre)
-- ---------------------------------------------------------------------
-- If the same (track_id, track_genre) pair appears more than once, keep one row.
-- ROW_NUMBER needs a full, fixed ORDER BY so the same row wins on every run.
CREATE OR REPLACE TABLE TRACKS_BY_GENRE AS
SELECT
    "track_id"                              AS track_id,
    "track_name"                            AS track_name,
    "artists"                               AS artists,
    "album_name"                            AS album_name,
    "track_genre"                           AS track_genre,
    "popularity"::INT                       AS popularity,
    "duration_ms"::INT                      AS duration_ms,
    ROUND("duration_ms" / 60000.0, 2)::FLOAT AS duration_min,
    "explicit"::BOOLEAN                     AS explicit,
    "danceability"::FLOAT                   AS danceability,
    "energy"::FLOAT                         AS energy,
    "key"::INT                              AS musical_key,
    "loudness"::FLOAT                       AS loudness,
    "mode"::INT                             AS mode,
    "speechiness"::FLOAT                    AS speechiness,
    "acousticness"::FLOAT                   AS acousticness,
    "instrumentalness"::FLOAT               AS instrumentalness,
    "liveness"::FLOAT                       AS liveness,
    "valence"::FLOAT                        AS valence,
    "tempo"::FLOAT                          AS tempo,
    "time_signature"::INT                   AS time_signature
FROM RAW_TRACKS_FLAGGED
WHERE NOT is_missing_key_field
  AND NOT is_zero_popularity
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY "track_id", "track_genre"
    ORDER BY "popularity" DESC, "album_name", "track_name", "artists",
             "duration_ms", "danceability", "energy", "tempo"
) = 1;

-- ---------------------------------------------------------------------
-- 3. CLEAN_TRACKS: one row per track_id, with IS_HIT
-- ---------------------------------------------------------------------
-- A track listed under several genres keeps the row of its alphabetically first
-- genre (after highest popularity). That choice is arbitrary but repeatable;
-- genre_count records how many genres the track was listed under.
CREATE OR REPLACE TABLE CLEAN_TRACKS AS
WITH one_row_per_track AS (
    SELECT
        t.*,
        COUNT(*) OVER (PARTITION BY track_id) AS genre_count
    FROM TRACKS_BY_GENRE t
    QUALIFY ROW_NUMBER() OVER (PARTITION BY track_id ORDER BY popularity DESC, track_genre) = 1
)
SELECT
    o.*,
    PERCENT_RANK() OVER (ORDER BY popularity)                    AS popularity_pct_rank,
    IFF(PERCENT_RANK() OVER (ORDER BY popularity) >= 0.8, 1, 0)  AS is_hit
FROM one_row_per_track o;

-- ---------------------------------------------------------------------
-- 4. HIT_CUTOFF: the exact popularity score where "hit" starts
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW HIT_CUTOFF AS
SELECT
    MIN(IFF(is_hit = 1, popularity, NULL)) AS hit_cutoff_popularity,
    MAX(IFF(is_hit = 0, popularity, NULL)) AS highest_non_hit_popularity,
    COUNT_IF(is_hit = 1)                   AS hit_tracks,
    COUNT(*)                               AS total_tracks,
    ROUND(AVG(is_hit), 4)                  AS hit_rate
FROM CLEAN_TRACKS;

-- Give TRACKS_BY_GENRE the same hit flag, using the same cutoff score,
-- so genre-level hit rates use the definition from CLEAN_TRACKS.
ALTER TABLE TRACKS_BY_GENRE ADD COLUMN is_hit INT;

UPDATE TRACKS_BY_GENRE t
SET is_hit = IFF(t.popularity >= c.hit_cutoff_popularity, 1, 0)
FROM HIT_CUTOFF c;

-- ---------------------------------------------------------------------
-- 5. Data-quality summary
-- ---------------------------------------------------------------------
-- Rows are removed in this order: missing key field -> popularity = 0 ->
-- duplicate (track_id, track_genre) -> extra genre rows of the same track.
CREATE OR REPLACE VIEW DATA_QUALITY AS
WITH c AS (
    SELECT
        (SELECT COUNT(*) FROM RAW_TRACKS_FLAGGED)                                         AS rows_in,
        (SELECT COUNT_IF(is_missing_key_field) FROM RAW_TRACKS_FLAGGED)                   AS dropped_missing,
        (SELECT COUNT_IF(NOT is_missing_key_field AND is_zero_popularity) FROM RAW_TRACKS_FLAGGED) AS dropped_zero,
        (SELECT COUNT(*) FROM TRACKS_BY_GENRE)                                            AS tbg_rows,
        (SELECT COUNT(*) FROM CLEAN_TRACKS)                                               AS clean_rows,
        (SELECT hit_cutoff_popularity FROM HIT_CUTOFF)                                    AS hit_cutoff,
        (SELECT hit_tracks FROM HIT_CUTOFF)                                               AS hit_tracks,
        (SELECT hit_rate FROM HIT_CUTOFF)                                                 AS hit_rate
)
SELECT 1 AS step, 'rows_in' AS metric, rows_in AS value,
       'Rows loaded into RAW.RAW_TRACKS' AS note FROM c
UNION ALL SELECT 2, 'dropped_missing_key_field', dropped_missing,
       'At least one column used by the analysis is NULL' FROM c
UNION ALL SELECT 3, 'dropped_popularity_zero', dropped_zero,
       'popularity = 0 (likely removed, duplicate or unplayed uploads)' FROM c
UNION ALL SELECT 4, 'duplicate_track_genre_rows_removed', rows_in - dropped_missing - dropped_zero - tbg_rows,
       'Same (track_id, track_genre) pair listed more than once' FROM c
UNION ALL SELECT 5, 'rows_out_tracks_by_genre', tbg_rows,
       'Rows in ANALYTICS.TRACKS_BY_GENRE' FROM c
UNION ALL SELECT 6, 'extra_genre_rows_collapsed', tbg_rows - clean_rows,
       'Same track_id under more than one genre; CLEAN_TRACKS keeps one row' FROM c
UNION ALL SELECT 7, 'total_duplicate_rows_removed', rows_in - dropped_missing - dropped_zero - clean_rows,
       'Step 4 + step 6: all rows removed because the track_id was already kept' FROM c
UNION ALL SELECT 8, 'rows_out_clean_tracks', clean_rows,
       'Rows in ANALYTICS.CLEAN_TRACKS (one per track_id)' FROM c
UNION ALL SELECT 9, 'hit_cutoff_popularity', hit_cutoff,
       'IS_HIT = 1 when popularity >= this value (top 20% by PERCENT_RANK)' FROM c
UNION ALL SELECT 10, 'hit_tracks', hit_tracks,
       'Tracks in CLEAN_TRACKS with IS_HIT = 1' FROM c
UNION ALL SELECT 11, 'hit_rate', hit_rate,
       'Share of CLEAN_TRACKS that are hits' FROM c;

-- output: data_quality
SELECT * FROM DATA_QUALITY ORDER BY step;

-- output: hit_cutoff
SELECT * FROM HIT_CUTOFF;

-- Where do the popularity = 0 rows come from? If they cluster in a few genres,
-- dropping them changes those genres the most.
-- output: popularity_zero_by_genre
SELECT
    "track_genre"                              AS track_genre,
    COUNT(*)                                   AS rows_total,
    COUNT_IF(is_zero_popularity)               AS rows_popularity_zero,
    ROUND(COUNT_IF(is_zero_popularity) / COUNT(*), 4) AS share_popularity_zero
FROM RAW_TRACKS_FLAGGED
WHERE NOT is_missing_key_field
GROUP BY "track_genre"
ORDER BY share_popularity_zero DESC, track_genre;

-- How many genres is a track listed under?
-- output: genre_count_distribution
SELECT genre_count, COUNT(*) AS tracks
FROM CLEAN_TRACKS
GROUP BY genre_count
ORDER BY genre_count;
