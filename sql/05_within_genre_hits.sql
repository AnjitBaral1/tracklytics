-- =====================================================================
-- Tracklytics | 05_within_genre_hits.sql
-- Phase 6: inside the same genre, what do the most popular tracks have in common?
--
-- Why inside genres
--   Genres differ a lot in popularity (pop-film vs. a small niche genre), and
--   they also sound different. Comparing hits and non-hits across all genres
--   at once mixes those two things up. Comparing them inside each genre does not.
--
-- The test, in plain words
--   In each genre, call the top 20% by popularity that genre's "hits". For
--   each feature, check whether the genre's hits have a higher or lower
--   average than the rest of the genre. Then count in how many of the 114
--   genres the hits come out higher.
--
--   If a feature had nothing to do with popularity, the hits would come out
--   higher in about half the genres, like a coin flip. sign_test_z measures
--   how far the count is from half: |z| >= 1.96 means a split that uneven
--   would happen less than 5% of the time by chance.
--
--   gap_in_sd = (hits average - rest average) / that genre's standard deviation,
--   so tempo (BPM), loudness (dB) and 0-1 features share one scale. The median
--   over genres says how big the typical difference is: about 0.2 is small,
--   0.5 medium, 0.8 large.
--
-- Builds, in TRACKLYTICS.ANALYTICS:
--   GENRE_HIT_GAPS     table  one row per (genre, feature)
--   GENRE_HIT_SUMMARY  table  one row per feature, across genres
--
-- Uses TRACKS_BY_GENRE, so a track listed under two genres counts in both:
-- each genre is compared on all the tracks the dataset gives it.
-- =====================================================================

USE SCHEMA TRACKLYTICS.ANALYTICS;

CREATE OR REPLACE TABLE GENRE_HIT_GAPS AS
WITH ranked AS (
    SELECT
        t.*,
        -- top 20% inside the genre; tracks tied at the cutoff are all on one side
        IFF(PERCENT_RANK() OVER (PARTITION BY track_genre ORDER BY popularity) >= 0.8, 1, 0)
                                                    AS is_genre_hit,
        IFF(explicit, 1, 0)::FLOAT                  AS explicit_share
    FROM TRACKS_BY_GENRE t
),
long AS (
    SELECT track_genre, is_genre_hit, LOWER(feature) AS feature, value
    FROM (
        SELECT track_genre, is_genre_hit,
               danceability, energy, loudness, speechiness, acousticness,
               instrumentalness, liveness, valence, tempo, duration_min, explicit_share
        FROM ranked
    )
    UNPIVOT (value FOR feature IN (
        danceability, energy, loudness, speechiness, acousticness,
        instrumentalness, liveness, valence, tempo, duration_min, explicit_share
    ))
)
SELECT
    track_genre,
    feature,
    COUNT_IF(is_genre_hit = 1)                                          AS hit_tracks,
    COUNT_IF(is_genre_hit = 0)                                          AS other_tracks,
    AVG(IFF(is_genre_hit = 1, value, NULL))                             AS avg_hits,
    AVG(IFF(is_genre_hit = 0, value, NULL))                             AS avg_others,
    (AVG(IFF(is_genre_hit = 1, value, NULL)) - AVG(IFF(is_genre_hit = 0, value, NULL)))
        / NULLIF(STDDEV(value), 0)                                      AS gap_in_sd
FROM long
GROUP BY track_genre, feature
-- need enough tracks on both sides for an average to mean something
HAVING COUNT_IF(is_genre_hit = 1) >= 20 AND COUNT_IF(is_genre_hit = 0) >= 20;

CREATE OR REPLACE TABLE GENRE_HIT_SUMMARY AS
WITH counts AS (
    SELECT
        feature,
        COUNT(gap_in_sd)                 AS genres_tested,
        COUNT_IF(gap_in_sd > 0)          AS genres_hits_higher,
        COUNT_IF(gap_in_sd < 0)          AS genres_hits_lower,
        MEDIAN(gap_in_sd)                AS median_gap_in_sd
    FROM GENRE_HIT_GAPS
    GROUP BY feature
)
SELECT
    feature,
    genres_tested,
    genres_hits_higher,
    genres_hits_lower,
    ROUND(genres_hits_higher / genres_tested, 4)                        AS share_hits_higher,
    ROUND(median_gap_in_sd, 3)                                          AS median_gap_in_sd,
    -- sign test: (higher - lower) / sqrt(higher + lower); genres with a gap of exactly 0 are left out
    ROUND((genres_hits_higher - genres_hits_lower) / SQRT(genres_hits_higher + genres_hits_lower), 2) AS sign_test_z,
    CASE
        WHEN (genres_hits_higher - genres_hits_lower) / SQRT(genres_hits_higher + genres_hits_lower) >= 1.96
            THEN 'hits higher in most genres'
        WHEN (genres_hits_higher - genres_hits_lower) / SQRT(genres_hits_higher + genres_hits_lower) <= -1.96
            THEN 'hits lower in most genres'
        ELSE 'no consistent pattern'
    END                                                                 AS pattern
FROM counts;

-- output: genre_hit_summary
SELECT *
FROM GENRE_HIT_SUMMARY
ORDER BY ABS(sign_test_z) DESC;

-- How many genres were large enough to test, and how many tracks were hits?
-- output: genre_hit_sample_check
SELECT
    COUNT(DISTINCT track_genre)     AS genres_tested,
    MIN(hit_tracks)                 AS fewest_hits_in_a_genre,
    MAX(hit_tracks)                 AS most_hits_in_a_genre
FROM GENRE_HIT_GAPS
WHERE feature = 'energy';

-- output: genre_hit_gaps
SELECT *
FROM GENRE_HIT_GAPS
ORDER BY feature, gap_in_sd DESC;
