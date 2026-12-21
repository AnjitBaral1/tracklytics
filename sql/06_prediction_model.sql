-- =====================================================================
-- Tracklytics | 06_prediction_model.sql
-- Phase 7: put the factors together. Can one model predict whether a track
-- is a hit (top 20% by popularity), and which factors does it lean on most?
--
--   HIT_MODEL  SNOWFLAKE.ML.CLASSIFICATION trained on every factor below
--
-- Features: track_genre, explicit, danceability, energy, loudness, speechiness,
--   acousticness, instrumentalness, liveness, valence, tempo, duration_min,
--   mode, musical_key and time_signature (the last three as text, so they are
--   treated as categories rather than numbers).
-- Not used (on purpose):
--   popularity, popularity_pct_rank  -> they define IS_HIT (target leakage)
--   artists      -> tens of thousands of different names; the model would mostly learn
--                   names. Artist is measured on its own in 04 instead.
--   track_id, track_name, album_name -> IDs and free text
--   genre_count  -> a property of how the dataset was collected
--
-- Train/test split: TRACK_SPLIT from 04 (80/20, by song). The model never sees
-- the 20% test songs; every metric below is measured on them.
--
-- Needs the CREATE SNOWFLAKE.ML.CLASSIFICATION privilege on the schema
-- (the role that owns TRACKLYTICS.ANALYTICS has it).
-- =====================================================================

USE SCHEMA TRACKLYTICS.ANALYTICS;

-- ---------------------------------------------------------------------
-- 1. Model inputs
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW MODEL_DATA AS
SELECT
    c.track_id,
    s.split,
    c.track_genre,
    IFF(c.explicit, 'explicit', 'not explicit') AS explicit_lyrics,
    c.danceability,
    c.energy,
    c.loudness,
    c.speechiness,
    c.acousticness,
    c.instrumentalness,
    c.liveness,
    c.valence,
    c.tempo,
    c.duration_min,
    TO_VARCHAR(c.mode)           AS mode,
    TO_VARCHAR(c.musical_key)    AS musical_key,
    TO_VARCHAR(c.time_signature) AS time_signature,
    c.is_hit
FROM CLEAN_TRACKS c
JOIN TRACK_SPLIT s ON s.track_id = c.track_id;

CREATE OR REPLACE VIEW TEST_SET AS SELECT * FROM MODEL_DATA WHERE split = 'test';

-- Training input. Every column except IS_HIT is used as a feature, so this
-- view lists exactly the features the model may see.
CREATE OR REPLACE VIEW TRAIN_HIT_MODEL AS
SELECT track_genre, explicit_lyrics, danceability, energy, loudness, speechiness,
       acousticness, instrumentalness, liveness, valence, tempo, duration_min,
       mode, musical_key, time_signature,
       is_hit
FROM MODEL_DATA
WHERE split = 'train';

-- Old views from the first version that this file used to build
DROP VIEW IF EXISTS TRAIN_SET;

-- ---------------------------------------------------------------------
-- 2. Train
-- ---------------------------------------------------------------------
CREATE OR REPLACE SNOWFLAKE.ML.CLASSIFICATION HIT_MODEL(
    INPUT_DATA     => SYSTEM$REFERENCE('VIEW', 'TRACKLYTICS.ANALYTICS.TRAIN_HIT_MODEL'),
    TARGET_COLNAME => 'IS_HIT'
);

-- ---------------------------------------------------------------------
-- 3. Which factors does the model lean on?
-- ---------------------------------------------------------------------
-- RESULT_SCAN(LAST_QUERY_ID()) reads the result of the CALL right before it,
-- so the CALL must be followed directly by the CREATE.
-- Columns by position: rank, feature, score, feature_type.
-- output: hit_model_feature_importance_raw
CALL HIT_MODEL!SHOW_FEATURE_IMPORTANCE();

CREATE OR REPLACE TABLE FEATURE_IMPORTANCE AS
SELECT $1::INT    AS feature_rank,
       $2::STRING AS feature,
       $3::FLOAT  AS score,
       $4::STRING AS feature_type
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

-- output: feature_importance
SELECT *
FROM FEATURE_IMPORTANCE
ORDER BY score DESC;

-- ---------------------------------------------------------------------
-- 4. Predict on the test songs
-- ---------------------------------------------------------------------
-- PREDICT returns an object like {"class": "1", "probability": {"0": 0.7, "1": 0.3}}.
-- {*} passes every column of TEST_SET; columns the model was not trained on
-- (track_id, split, is_hit) are ignored.
-- The baseline "model" always says "not a hit".
CREATE OR REPLACE TABLE TEST_PREDICTIONS AS
WITH raw_predictions AS (
    SELECT
        track_id,
        is_hit                                AS actual,
        HIT_MODEL!PREDICT(INPUT_DATA => {*})  AS prediction
    FROM TEST_SET
),
parsed AS (
    SELECT
        track_id,
        actual,
        -- the class label comes back as text ("1"); TRY_TO_DOUBLE also accepts "1.0"
        IFF(TRY_TO_DOUBLE(prediction:class::STRING) = 1, 1, 0)        AS predicted,
        GET(prediction:probability, prediction:class::STRING)::FLOAT  AS prob_of_predicted_class
    FROM raw_predictions
)
SELECT
    track_id,
    actual,
    'HIT_MODEL'::VARCHAR(50)                                                 AS model_name,
    predicted,
    IFF(predicted = 1, prob_of_predicted_class, 1 - prob_of_predicted_class) AS prob_hit
FROM parsed
UNION ALL
SELECT track_id, is_hit, 'BASELINE_ALWAYS_NOT_HIT', 0, 0.0
FROM TEST_SET;

-- ---------------------------------------------------------------------
-- 5. Metrics, computed by hand from the predictions
-- ---------------------------------------------------------------------
-- accuracy  = share of all test tracks predicted correctly
-- precision = of the tracks predicted to be hits, the share that really are hits
-- recall    = of the real hits, the share the model found
-- F1        = balance of precision and recall: 2PR / (P + R)
-- AUC       = chance that a random hit gets a higher hit-probability than a random
--             non-hit (0.5 = guessing, 1.0 = perfect). It does not depend on the
--             0.5 cut-off, which matters because only ~20% of tracks are hits.
--             Computed with the rank formula (Mann-Whitney U); tied scores get
--             their average rank.
-- Precision and F1 are NULL for the baseline because it never predicts a hit.
CREATE OR REPLACE TABLE MODEL_METRICS AS
WITH counts AS (
    SELECT
        model_name,
        COUNT(*)                                AS test_rows,
        COUNT_IF(actual = 1 AND predicted = 1)  AS tp,
        COUNT_IF(actual = 0 AND predicted = 1)  AS fp,
        COUNT_IF(actual = 1 AND predicted = 0)  AS fn,
        COUNT_IF(actual = 0 AND predicted = 0)  AS tn
    FROM TEST_PREDICTIONS
    GROUP BY model_name
),
ranked AS (
    SELECT
        model_name,
        actual,
        RANK() OVER (PARTITION BY model_name ORDER BY prob_hit)
          + (COUNT(*) OVER (PARTITION BY model_name, prob_hit) - 1) / 2  AS avg_rank,
        SUM(actual)     OVER (PARTITION BY model_name)                   AS n_pos,
        SUM(1 - actual) OVER (PARTITION BY model_name)                   AS n_neg
    FROM TEST_PREDICTIONS
),
auc AS (
    SELECT
        model_name,
        (SUM(IFF(actual = 1, avg_rank, 0)) - MAX(n_pos) * (MAX(n_pos) + 1) / 2)
          / (MAX(n_pos) * MAX(n_neg))                                    AS auc
    FROM ranked
    GROUP BY model_name
),
scores AS (
    SELECT
        c.model_name, c.test_rows, c.tp, c.fp, c.fn, c.tn,
        (c.tp + c.tn) / c.test_rows                AS accuracy,
        c.tp / NULLIF(c.tp + c.fp, 0)              AS precision_hit,
        c.tp / NULLIF(c.tp + c.fn, 0)              AS recall_hit,
        a.auc
    FROM counts c
    JOIN auc a ON a.model_name = c.model_name
)
SELECT
    s.model_name,
    s.test_rows, s.tp, s.fp, s.fn, s.tn,
    ROUND(s.accuracy, 4)                                                     AS accuracy,
    ROUND(s.precision_hit, 4)                                                AS precision_hit,
    ROUND(s.recall_hit, 4)                                                   AS recall_hit,
    ROUND(2 * s.precision_hit * s.recall_hit
          / NULLIF(s.precision_hit + s.recall_hit, 0), 4)                    AS f1_hit,
    ROUND(s.auc, 4)                                                          AS auc,
    ROUND(b.accuracy, 4)                                                     AS baseline_accuracy,
    ROUND(s.accuracy - b.accuracy, 4)                                        AS accuracy_vs_baseline
FROM scores s
CROSS JOIN (SELECT accuracy FROM scores WHERE model_name = 'BASELINE_ALWAYS_NOT_HIT') b;

-- output: model_metrics
SELECT *
FROM MODEL_METRICS
ORDER BY IFF(model_name = 'BASELINE_ALWAYS_NOT_HIT', 1, 2);
