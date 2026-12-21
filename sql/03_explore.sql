-- =====================================================================
-- Tracklytics | 03_explore.sql
-- Phase 4: first look at what goes with popularity.
--
-- Builds, in TRACKLYTICS.ANALYTICS:
--   GENRE_STATS             view  popularity and hit rate per genre (>= 100 tracks)
--   CLEAN_TRACKS_LONG       view  one row per (track, audio feature): easier to aggregate
--   FEATURE_HIT_COMPARISON  view  average of each feature for hits vs non-hits
--   FEATURE_CORRELATIONS    view  correlation between popularity and each feature
-- =====================================================================

USE SCHEMA TRACKLYTICS.ANALYTICS;

-- ---------------------------------------------------------------------
-- 1. Popularity and hit rate by genre
-- ---------------------------------------------------------------------
-- Uses TRACKS_BY_GENRE so a song listed in two genres counts in both.
-- Genres with fewer than 100 tracks are left out: their averages are too noisy.
CREATE OR REPLACE VIEW GENRE_STATS AS
SELECT
    track_genre,
    COUNT(*)                   AS tracks,
    ROUND(AVG(popularity), 2)  AS avg_popularity,
    ROUND(AVG(is_hit), 4)      AS hit_rate
FROM TRACKS_BY_GENRE
GROUP BY track_genre
HAVING COUNT(*) >= 100;

-- How many genres pass the 100-track minimum?
-- output: genre_sample_size_check
SELECT
    (SELECT COUNT(DISTINCT track_genre) FROM TRACKS_BY_GENRE) AS genres_total,
    (SELECT COUNT(*) FROM GENRE_STATS)                        AS genres_with_100_plus_tracks;

-- CLEAN_TRACKS keeps one genre per track. Does any genre lose all its tracks
-- that way (because all of them are also listed under another genre)?
-- output: genres_missing_from_clean_tracks
SELECT DISTINCT track_genre
FROM TRACKS_BY_GENRE
WHERE track_genre NOT IN (SELECT track_genre FROM CLEAN_TRACKS)
ORDER BY track_genre;

-- output: genre_top15_by_popularity
SELECT *
FROM GENRE_STATS
ORDER BY avg_popularity DESC, track_genre
LIMIT 15;

-- output: genre_bottom15_by_popularity
SELECT *
FROM GENRE_STATS
ORDER BY avg_popularity ASC, track_genre
LIMIT 15;

-- output: genre_stats_all
SELECT *
FROM GENRE_STATS
ORDER BY hit_rate DESC, track_genre;

-- ---------------------------------------------------------------------
-- 2. Long format: one row per (track, feature)
-- ---------------------------------------------------------------------
-- UNPIVOT turns the feature columns into rows, so one GROUP BY feature can
-- compute the same statistic for every feature.
CREATE OR REPLACE VIEW CLEAN_TRACKS_LONG AS
SELECT
    track_id,
    track_genre,
    popularity,
    is_hit,
    LOWER(feature) AS feature,
    value
FROM (
    SELECT track_id, track_genre, popularity, is_hit,
           danceability, energy, loudness, speechiness, acousticness,
           instrumentalness, liveness, valence, tempo, duration_min
    FROM CLEAN_TRACKS
)
UNPIVOT (value FOR feature IN (
    danceability, energy, loudness, speechiness, acousticness,
    instrumentalness, liveness, valence, tempo, duration_min
));

-- ---------------------------------------------------------------------
-- 3. Average audio features: hits vs non-hits
-- ---------------------------------------------------------------------
-- difference_in_sd = (hit average - non-hit average) / standard deviation of the
-- feature. It puts tempo (BPM), loudness (dB) and 0-1 features on one scale.
CREATE OR REPLACE VIEW FEATURE_HIT_COMPARISON AS
SELECT
    feature,
    AVG(IFF(is_hit = 1, value, NULL))                                   AS avg_hits,
    AVG(IFF(is_hit = 0, value, NULL))                                   AS avg_non_hits,
    AVG(IFF(is_hit = 1, value, NULL)) - AVG(IFF(is_hit = 0, value, NULL)) AS difference,
    (AVG(IFF(is_hit = 1, value, NULL)) - AVG(IFF(is_hit = 0, value, NULL)))
        / NULLIF(STDDEV(value), 0)                                      AS difference_in_sd
FROM CLEAN_TRACKS_LONG
GROUP BY feature;

-- output: features_hits_vs_non_hits
SELECT *
FROM FEATURE_HIT_COMPARISON
ORDER BY ABS(difference_in_sd) DESC;

-- ---------------------------------------------------------------------
-- 4. Correlation between popularity and each feature
-- ---------------------------------------------------------------------
-- CORR is Pearson's r (-1 to 1). REGR_R2 is r squared: the share of the
-- variance in popularity a straight line on that one feature explains.
CREATE OR REPLACE VIEW FEATURE_CORRELATIONS AS
SELECT
    feature,
    CORR(popularity, value)    AS corr_with_popularity,
    REGR_R2(popularity, value) AS r2_single_feature
FROM CLEAN_TRACKS_LONG
GROUP BY feature;

-- output: feature_correlations
SELECT *
FROM FEATURE_CORRELATIONS
ORDER BY ABS(corr_with_popularity) DESC;

-- ---------------------------------------------------------------------
-- 5. Explicit vs non-explicit
-- ---------------------------------------------------------------------
-- output: explicit_vs_non_explicit
SELECT
    explicit,
    COUNT(*)                   AS tracks,
    ROUND(AVG(popularity), 2)  AS avg_popularity,
    ROUND(AVG(is_hit), 4)      AS hit_rate
FROM CLEAN_TRACKS
GROUP BY explicit
ORDER BY explicit;
