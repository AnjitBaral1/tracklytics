-- =====================================================================
-- Tracklytics | 04_popularity_drivers.sql
-- Phase 5: which single factor tells you the most about a track's popularity?
--
-- The test, in plain words
--   Hide 20% of the songs. For each factor (artist, genre, explicit lyrics,
--   danceability, ...), use only the other 80% to work out the average
--   popularity of every value of that factor. Then guess each hidden song's
--   popularity from its value alone, and score how good the guesses are.
--
--   share_explained = 1 - (squared error of the guesses)
--                         / (squared error of always guessing the average)
--   This is R squared on unseen songs: 0 = no better than guessing the average,
--   1 = perfect. Scoring on hidden songs keeps factors with many values (like
--   artist) from looking good just by memorising the songs they were built on.
--
-- Builds, in TRACKLYTICS.ANALYTICS:
--   TRACK_SPLIT         view   80/20 train/test split, by song (used again in 06)
--   FACTOR_LEVELS       table  one row per (track, factor): the track's value
--   DRIVER_LEADERBOARD  table  one row per factor, ranked by share_explained
--
-- Decisions
--   * The split hashes the song (track name + artists), not track_id, so the
--     same song released twice (single + album) is always on one side.
--   * Numeric features are cut into 10 equal-sized levels (deciles) with NTILE.
--     Ties are broken by track_id, so a value shared by many tracks (e.g.
--     instrumentalness = 0) can fall in more than one level. That only adds
--     a little noise.
--   * A hidden song whose value never appears in the 80% (mostly new artists)
--     is guessed with the overall average. level_seen_share reports how often.
-- =====================================================================

USE SCHEMA TRACKLYTICS.ANALYTICS;

-- ---------------------------------------------------------------------
-- 0. Remove objects from the first version of this project
--    ("sound vs genre"). That version is kept in the git history.
-- ---------------------------------------------------------------------
DROP VIEW IF EXISTS VERDICT;
DROP TABLE IF EXISTS WITHIN_GENRE_TEST;
DROP TABLE IF EXISTS WITHIN_GENRE_SUMMARY;
DROP TABLE IF EXISTS VARIANCE_EXPLAINED;
DROP VIEW IF EXISTS TRAIN_SOUND;
DROP VIEW IF EXISTS TRAIN_SOUND_GENRE;
DROP SNOWFLAKE.ML.CLASSIFICATION IF EXISTS SOUND_MODEL;
DROP SNOWFLAKE.ML.CLASSIFICATION IF EXISTS SOUND_GENRE_MODEL;

-- ---------------------------------------------------------------------
-- 1. Train/test split by song
-- ---------------------------------------------------------------------
-- HASH gives the same number for the same input every run, so a song always
-- lands on the same side. RANDOM() would change on every run.
CREATE OR REPLACE VIEW TRACK_SPLIT AS
SELECT
    track_id,
    IFF(MOD(ABS(HASH(LOWER(track_name), LOWER(artists))), 10) < 8, 'train', 'test') AS split
FROM CLEAN_TRACKS;

-- output: split_check
SELECT
    s.split,
    COUNT(*)                         AS tracks,
    ROUND(AVG(c.popularity), 2)      AS avg_popularity,
    ROUND(AVG(c.is_hit), 4)          AS hit_rate
FROM CLEAN_TRACKS c
JOIN TRACK_SPLIT s ON s.track_id = c.track_id
GROUP BY s.split
ORDER BY s.split;

-- ---------------------------------------------------------------------
-- 2. Every track's value for every factor, as text
-- ---------------------------------------------------------------------
-- UNPIVOT turns the factor columns into rows, so one GROUP BY factor can
-- score every factor the same way. UNPIVOT needs one data type, so all
-- values are VARCHAR.
CREATE OR REPLACE TABLE FACTOR_LEVELS AS
WITH levels AS (
    SELECT
        c.track_id,
        s.split,
        c.popularity,
        c.artists::VARCHAR                                     AS artist,
        c.track_genre::VARCHAR                                 AS genre,
        IFF(c.explicit, 'explicit', 'not explicit')::VARCHAR   AS explicit_lyrics,
        TO_VARCHAR(c.musical_key)                              AS musical_key,
        TO_VARCHAR(c.mode)                                     AS mode,
        TO_VARCHAR(c.time_signature)                           AS time_signature,
        TO_VARCHAR(NTILE(10) OVER (ORDER BY c.danceability,     c.track_id)) AS danceability,
        TO_VARCHAR(NTILE(10) OVER (ORDER BY c.energy,           c.track_id)) AS energy,
        TO_VARCHAR(NTILE(10) OVER (ORDER BY c.loudness,         c.track_id)) AS loudness,
        TO_VARCHAR(NTILE(10) OVER (ORDER BY c.speechiness,      c.track_id)) AS speechiness,
        TO_VARCHAR(NTILE(10) OVER (ORDER BY c.acousticness,     c.track_id)) AS acousticness,
        TO_VARCHAR(NTILE(10) OVER (ORDER BY c.instrumentalness, c.track_id)) AS instrumentalness,
        TO_VARCHAR(NTILE(10) OVER (ORDER BY c.liveness,         c.track_id)) AS liveness,
        TO_VARCHAR(NTILE(10) OVER (ORDER BY c.valence,          c.track_id)) AS valence,
        TO_VARCHAR(NTILE(10) OVER (ORDER BY c.tempo,            c.track_id)) AS tempo,
        TO_VARCHAR(NTILE(10) OVER (ORDER BY c.duration_min,     c.track_id)) AS duration_min
    FROM CLEAN_TRACKS c
    JOIN TRACK_SPLIT s ON s.track_id = c.track_id
)
SELECT track_id, split, popularity, LOWER(factor) AS factor, level
FROM levels
UNPIVOT (level FOR factor IN (
    artist, genre, explicit_lyrics, musical_key, mode, time_signature,
    danceability, energy, loudness, speechiness, acousticness,
    instrumentalness, liveness, valence, tempo, duration_min
));

-- ---------------------------------------------------------------------
-- 3. Score each factor on the hidden 20%
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE DRIVER_LEADERBOARD AS
WITH train_average AS (
    SELECT AVG(popularity) AS overall_mean
    FROM FACTOR_LEVELS
    WHERE split = 'train' AND factor = 'genre'          -- one row per train track
),
level_means AS (
    -- what we learn from the 80%: average popularity for each value of each factor
    SELECT factor, level, AVG(popularity) AS mean_popularity
    FROM FACTOR_LEVELS
    WHERE split = 'train'
    GROUP BY factor, level
),
guesses AS (
    SELECT
        t.factor,
        t.popularity,
        COALESCE(m.mean_popularity, a.overall_mean)     AS guess,
        IFF(m.level IS NULL, 0, 1)                      AS level_seen,
        AVG(t.popularity) OVER (PARTITION BY t.factor)  AS test_mean
    FROM FACTOR_LEVELS t
    LEFT JOIN level_means m ON m.factor = t.factor AND m.level = t.level
    CROSS JOIN train_average a
    WHERE t.split = 'test'
),
groups AS (
    SELECT factor, COUNT(*) AS levels_in_train
    FROM level_means
    GROUP BY factor
)
SELECT
    RANK() OVER (ORDER BY 1 - SUM(POWER(g.popularity - g.guess, 2))
                            / SUM(POWER(g.popularity - g.test_mean, 2)) DESC) AS rank,
    g.factor,
    CASE
        WHEN g.factor = 'artist'                                   THEN 'Who made it'
        WHEN g.factor = 'genre'                                    THEN 'Genre'
        WHEN g.factor = 'explicit_lyrics'                          THEN 'Lyrics'
        WHEN g.factor IN ('musical_key', 'mode', 'time_signature') THEN 'Music theory'
        ELSE 'Sound'
    END                                                            AS factor_group,
    MAX(gr.levels_in_train)                                        AS levels_in_train,
    COUNT(*)                                                       AS test_tracks,
    ROUND(AVG(g.level_seen), 4)                                    AS level_seen_share,
    ROUND(1 - SUM(POWER(g.popularity - g.guess, 2))
            / SUM(POWER(g.popularity - g.test_mean, 2)), 4)        AS share_explained
FROM guesses g
JOIN groups gr ON gr.factor = g.factor
GROUP BY g.factor;

-- output: driver_leaderboard
SELECT *
FROM DRIVER_LEADERBOARD
ORDER BY rank;

-- ---------------------------------------------------------------------
-- 4. Artist, looked at more closely
-- ---------------------------------------------------------------------
-- Artist can only help when the hidden song's artist also has songs in the 80%.
-- This scores artist on just those songs, and genre on the same songs, so the
-- two are compared on equal terms.
CREATE OR REPLACE TABLE ARTIST_SEEN_ONLY AS
WITH train_artist AS (
    SELECT DISTINCT level AS artist
    FROM FACTOR_LEVELS
    WHERE split = 'train' AND factor = 'artist'
),
seen_tracks AS (
    SELECT f.track_id
    FROM FACTOR_LEVELS f
    JOIN train_artist a ON a.artist = f.level
    WHERE f.split = 'test' AND f.factor = 'artist'
),
level_means AS (
    SELECT factor, level, AVG(popularity) AS mean_popularity
    FROM FACTOR_LEVELS
    WHERE split = 'train' AND factor IN ('artist', 'genre')
    GROUP BY factor, level
),
guesses AS (
    SELECT
        t.factor,
        t.popularity,
        m.mean_popularity                               AS guess,
        AVG(t.popularity) OVER (PARTITION BY t.factor)  AS test_mean
    FROM FACTOR_LEVELS t
    JOIN seen_tracks s  ON s.track_id = t.track_id
    JOIN level_means m  ON m.factor = t.factor AND m.level = t.level
    WHERE t.split = 'test' AND t.factor IN ('artist', 'genre')
)
SELECT
    factor,
    COUNT(*)                                                       AS test_tracks,
    ROUND(1 - SUM(POWER(popularity - guess, 2))
            / SUM(POWER(popularity - test_mean, 2)), 4)            AS share_explained
FROM guesses
GROUP BY factor;

-- output: artist_seen_only
SELECT *
FROM ARTIST_SEEN_ONLY
ORDER BY share_explained DESC;
