-- =====================================================================
-- Tracklytics | 04_genre_vs_sound.sql
-- Phase 5: test the hypothesis directly. Is popularity driven by how a
-- track sounds, or by which genre it is in?
--
-- Hypothesis: high-energy, danceable tracks are more popular REGARDLESS of genre.
--
-- Approach 1 - Within-genre test (WITHIN_GENRE_TEST, WITHIN_GENRE_SUMMARY)
--   Inside each genre, split tracks at that genre's median energy (and median
--   danceability, and the median of their average). Compare average popularity
--   above vs below the median. If sound matters regardless of genre, the
--   above-median half should win in most genres. If sound had no effect, we
--   would expect it to win in roughly half of the genres by chance.
--
-- Approach 2 - Variance comparison (VARIANCE_EXPLAINED)
--   Popularity varies a lot from track to track (total variance). Put tracks
--   into groups and ask: how much of that variance is just "which group are you
--   in"? That share is (between-group variance) / (total variance), also known
--   as eta squared. We compute it for:
--     genre             : ~114 groups (the genre labels)
--     sound_3_features  : 125 groups = 5 energy levels x 5 danceability levels x 5 valence levels
--                         (about as many groups as genres, so it is a fair comparison)
--     sound_6_features  : up to 729 groups (3 x 3 x 3 x 3 x 3 x 3) = 3 levels each of energy,
--                         danceability, valence, acousticness, loudness and speechiness;
--                         combinations with no tracks are not counted
--   More groups always explain a little more by luck alone, so we also show
--   chance_level = (groups - 1) / (rows - 1), the share you would expect from
--   random groups of the same number. Compare share_above_chance.
--
-- Thresholds used later by the verdict (05) were fixed before any data was run.
-- =====================================================================

USE SCHEMA TRACKLYTICS.ANALYTICS;

-- ---------------------------------------------------------------------
-- Approach 1: within-genre test
-- ---------------------------------------------------------------------
-- Tracks exactly at the median go in neither half.
CREATE OR REPLACE TABLE WITHIN_GENRE_TEST AS
WITH scored AS (
    SELECT
        track_genre,
        popularity,
        energy,
        danceability,
        (energy + danceability) / 2                                   AS sound_score,
        MEDIAN(energy)       OVER (PARTITION BY track_genre)          AS median_energy,
        MEDIAN(danceability) OVER (PARTITION BY track_genre)          AS median_danceability,
        MEDIAN((energy + danceability) / 2) OVER (PARTITION BY track_genre) AS median_sound_score,
        COUNT(*)             OVER (PARTITION BY track_genre)          AS genre_tracks
    FROM TRACKS_BY_GENRE
),
per_genre AS (
    SELECT
        track_genre,
        MAX(genre_tracks)                                               AS tracks,
        AVG(IFF(energy > median_energy, popularity, NULL))              AS pop_high_energy,
        AVG(IFF(energy < median_energy, popularity, NULL))              AS pop_low_energy,
        AVG(IFF(danceability > median_danceability, popularity, NULL))  AS pop_high_danceability,
        AVG(IFF(danceability < median_danceability, popularity, NULL))  AS pop_low_danceability,
        AVG(IFF(sound_score > median_sound_score, popularity, NULL))    AS pop_high_sound_score,
        AVG(IFF(sound_score < median_sound_score, popularity, NULL))    AS pop_low_sound_score
    FROM scored
    WHERE genre_tracks >= 100
    GROUP BY track_genre
)
SELECT
    track_genre,
    tracks,
    pop_high_energy,
    pop_low_energy,
    pop_high_energy - pop_low_energy              AS energy_gap,        -- > 0 means high-energy half is more popular
    pop_high_danceability,
    pop_low_danceability,
    pop_high_danceability - pop_low_danceability  AS danceability_gap,
    pop_high_sound_score,
    pop_low_sound_score,
    pop_high_sound_score - pop_low_sound_score    AS sound_score_gap
FROM per_genre;

-- One row per test: in how many genres did the high half win?
CREATE OR REPLACE TABLE WITHIN_GENRE_SUMMARY AS
SELECT 'energy' AS feature,
       COUNT(energy_gap)                                   AS genres_tested,
       COUNT_IF(energy_gap > 0)                            AS genres_high_more_popular,
       COUNT_IF(energy_gap < 0)                            AS genres_high_less_popular,
       ROUND(COUNT_IF(energy_gap > 0) / COUNT(energy_gap), 4) AS share_of_genres,
       ROUND(AVG(energy_gap), 2)                           AS avg_gap_points,
       ROUND(MEDIAN(energy_gap), 2)                        AS median_gap_points
FROM WITHIN_GENRE_TEST
UNION ALL
SELECT 'danceability',
       COUNT(danceability_gap),
       COUNT_IF(danceability_gap > 0),
       COUNT_IF(danceability_gap < 0),
       ROUND(COUNT_IF(danceability_gap > 0) / COUNT(danceability_gap), 4),
       ROUND(AVG(danceability_gap), 2),
       ROUND(MEDIAN(danceability_gap), 2)
FROM WITHIN_GENRE_TEST
UNION ALL
SELECT 'energy_and_danceability',
       COUNT(sound_score_gap),
       COUNT_IF(sound_score_gap > 0),
       COUNT_IF(sound_score_gap < 0),
       ROUND(COUNT_IF(sound_score_gap > 0) / COUNT(sound_score_gap), 4),
       ROUND(AVG(sound_score_gap), 2),
       ROUND(MEDIAN(sound_score_gap), 2)
FROM WITHIN_GENRE_TEST;

-- output: within_genre_summary
SELECT * FROM WITHIN_GENRE_SUMMARY;

-- output: within_genre_by_genre
SELECT *
FROM WITHIN_GENRE_TEST
ORDER BY sound_score_gap DESC;

-- ---------------------------------------------------------------------
-- Approach 2: variance explained by genre vs by sound
-- ---------------------------------------------------------------------
-- Uses TRACKS_BY_GENRE so every genre label is one the dataset really gave the
-- track (CLEAN_TRACKS keeps only one genre per track).
-- NTILE(5) splits the rows into 5 equal-sized levels. track_id and track_genre
-- break ties so the levels are the same on every run.
CREATE OR REPLACE TABLE VARIANCE_EXPLAINED AS
WITH buckets AS (
    SELECT
        popularity,
        track_genre AS genre,
        TO_VARCHAR(NTILE(5) OVER (ORDER BY energy,       track_id, track_genre)) || '-' ||
        TO_VARCHAR(NTILE(5) OVER (ORDER BY danceability, track_id, track_genre)) || '-' ||
        TO_VARCHAR(NTILE(5) OVER (ORDER BY valence,      track_id, track_genre)) AS sound_3_features,
        TO_VARCHAR(NTILE(3) OVER (ORDER BY energy,       track_id, track_genre)) || '-' ||
        TO_VARCHAR(NTILE(3) OVER (ORDER BY danceability, track_id, track_genre)) || '-' ||
        TO_VARCHAR(NTILE(3) OVER (ORDER BY valence,      track_id, track_genre)) || '-' ||
        TO_VARCHAR(NTILE(3) OVER (ORDER BY acousticness, track_id, track_genre)) || '-' ||
        TO_VARCHAR(NTILE(3) OVER (ORDER BY loudness,     track_id, track_genre)) || '-' ||
        TO_VARCHAR(NTILE(3) OVER (ORDER BY speechiness,  track_id, track_genre)) AS sound_6_features
    FROM TRACKS_BY_GENRE
),
long AS (
    -- one row per (track, grouping): which group is this track in?
    SELECT popularity, LOWER(grouping_name) AS grouping_name, group_key
    FROM buckets
    UNPIVOT (group_key FOR grouping_name IN (genre, sound_3_features, sound_6_features))
),
overall AS (
    SELECT
        AVG(popularity)                AS grand_mean,
        COUNT(*)                       AS n,
        VAR_POP(popularity) * COUNT(*) AS ss_total     -- sum of (popularity - mean)^2
    FROM TRACKS_BY_GENRE
),
group_means AS (
    SELECT grouping_name, group_key, COUNT(*) AS n_group, AVG(popularity) AS mean_group
    FROM long
    GROUP BY grouping_name, group_key
)
SELECT
    g.grouping_name,
    CASE g.grouping_name
        WHEN 'genre'            THEN 'Genre label'
        WHEN 'sound_3_features' THEN 'Energy x danceability x valence (5 levels each)'
        WHEN 'sound_6_features' THEN 'Energy, danceability, valence, acousticness, loudness, speechiness (3 levels each)'
    END                                                                       AS description,
    COUNT(*)                                                                  AS groups,
    -- between-group sum of squares / total sum of squares
    SUM(g.n_group * POWER(g.mean_group - o.grand_mean, 2)) / MAX(o.ss_total)  AS share_explained,
    (COUNT(*) - 1) / (MAX(o.n) - 1)                                           AS chance_level,
    SUM(g.n_group * POWER(g.mean_group - o.grand_mean, 2)) / MAX(o.ss_total)
      - (COUNT(*) - 1) / (MAX(o.n) - 1)                                       AS share_above_chance
FROM group_means g
CROSS JOIN overall o
GROUP BY g.grouping_name;

-- output: variance_explained
SELECT *
FROM VARIANCE_EXPLAINED
ORDER BY share_explained DESC;

-- For reference: the best single audio feature as a straight-line predictor
-- (r squared from 03_explore.sql, on CLEAN_TRACKS).
-- output: best_single_feature_r2
SELECT feature, r2_single_feature
FROM FEATURE_CORRELATIONS
ORDER BY r2_single_feature DESC
LIMIT 3;
