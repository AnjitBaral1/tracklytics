-- =====================================================================
-- Tracklytics | 05_classification_model.sql
-- Phase 6: can we predict a hit from how a track sounds? Does knowing the
-- genre help much on top of that?
--
--   SOUND_MODEL        audio features only
--   SOUND_GENRE_MODEL  audio features + track_genre
--
-- If genre adds a lot on top of sound, genre matters. If it adds little,
-- sound already carries the information. This is the cleanest answer to
-- "sound or genre?".
--
-- Features: danceability, energy, loudness, speechiness, acousticness,
--   instrumentalness, liveness, valence, tempo, duration_min, mode,
--   musical_key and time_signature (both as text, so they are treated as
--   categories rather than numbers).
-- Not used (on purpose):
--   popularity, popularity_pct_rank  -> they define IS_HIT (target leakage)
--   track_id, track_name, artists, album_name -> IDs and free text
--   explicit     -> about the lyrics, not the sound
--   genre_count  -> a property of how the dataset was collected, not of the sound
--
-- Needs the CREATE SNOWFLAKE.ML.CLASSIFICATION privilege on the schema
-- (the role that owns TRACKLYTICS.ANALYTICS has it).
-- =====================================================================

USE SCHEMA TRACKLYTICS.ANALYTICS;

-- ---------------------------------------------------------------------
-- 1. Reproducible 80/20 split
-- ---------------------------------------------------------------------
-- HASH(track_id) gives the same number for the same track_id every time, so a
-- track always lands in the same split. RANDOM() would change on every run.
CREATE OR REPLACE VIEW MODEL_DATA AS
SELECT
    track_id,
    IFF(MOD(ABS(HASH(track_id)), 10) < 8, 'train', 'test') AS split,
    danceability,
    energy,
    loudness,
    speechiness,
    acousticness,
    instrumentalness,
    liveness,
    valence,
    tempo,
    duration_min,
    mode,
    TO_VARCHAR(musical_key)    AS musical_key,
    TO_VARCHAR(time_signature) AS time_signature,
    track_genre,
    is_hit
FROM CLEAN_TRACKS;

CREATE OR REPLACE VIEW TRAIN_SET AS SELECT * FROM MODEL_DATA WHERE split = 'train';
CREATE OR REPLACE VIEW TEST_SET  AS SELECT * FROM MODEL_DATA WHERE split = 'test';

-- output: split_check
SELECT split, COUNT(*) AS tracks, ROUND(AVG(is_hit), 4) AS hit_rate
FROM MODEL_DATA
GROUP BY split
ORDER BY split;

-- Training inputs. Every column except IS_HIT is used as a feature, so these
-- views list exactly the features each model may see.
CREATE OR REPLACE VIEW TRAIN_SOUND AS
SELECT danceability, energy, loudness, speechiness, acousticness, instrumentalness,
       liveness, valence, tempo, duration_min, mode, musical_key, time_signature,
       is_hit
FROM TRAIN_SET;

CREATE OR REPLACE VIEW TRAIN_SOUND_GENRE AS
SELECT danceability, energy, loudness, speechiness, acousticness, instrumentalness,
       liveness, valence, tempo, duration_min, mode, musical_key, time_signature,
       track_genre,
       is_hit
FROM TRAIN_SET;

-- ---------------------------------------------------------------------
-- 2. Train the two models
-- ---------------------------------------------------------------------
CREATE OR REPLACE SNOWFLAKE.ML.CLASSIFICATION SOUND_MODEL(
    INPUT_DATA     => SYSTEM$REFERENCE('VIEW', 'TRACKLYTICS.ANALYTICS.TRAIN_SOUND'),
    TARGET_COLNAME => 'IS_HIT'
);

CREATE OR REPLACE SNOWFLAKE.ML.CLASSIFICATION SOUND_GENRE_MODEL(
    INPUT_DATA     => SYSTEM$REFERENCE('VIEW', 'TRACKLYTICS.ANALYTICS.TRAIN_SOUND_GENRE'),
    TARGET_COLNAME => 'IS_HIT'
);

-- ---------------------------------------------------------------------
-- 3. Snowflake's own evaluation (on a holdout it takes from the training data)
-- ---------------------------------------------------------------------
-- output: sound_model_evaluation_metrics
CALL SOUND_MODEL!SHOW_EVALUATION_METRICS();

-- output: sound_model_global_evaluation_metrics
CALL SOUND_MODEL!SHOW_GLOBAL_EVALUATION_METRICS();

-- output: sound_model_confusion_matrix
CALL SOUND_MODEL!SHOW_CONFUSION_MATRIX();

-- output: sound_genre_model_evaluation_metrics
CALL SOUND_GENRE_MODEL!SHOW_EVALUATION_METRICS();

-- output: sound_genre_model_global_evaluation_metrics
CALL SOUND_GENRE_MODEL!SHOW_GLOBAL_EVALUATION_METRICS();

-- output: sound_genre_model_confusion_matrix
CALL SOUND_GENRE_MODEL!SHOW_CONFUSION_MATRIX();

-- Feature importance. RESULT_SCAN(LAST_QUERY_ID()) reads the result of the CALL
-- right before it, so each CALL must be followed directly by its CREATE/INSERT.
-- Columns by position: rank, feature, score, feature_type.
-- output: sound_model_feature_importance
CALL SOUND_MODEL!SHOW_FEATURE_IMPORTANCE();

CREATE OR REPLACE TABLE FEATURE_IMPORTANCE AS
SELECT 'SOUND_MODEL'::VARCHAR(50) AS model_name,   -- wide enough for 'SOUND_GENRE_MODEL'
       $1::INT       AS feature_rank,
       $2::STRING    AS feature,
       $3::FLOAT     AS score,
       $4::STRING    AS feature_type
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

-- output: sound_genre_model_feature_importance
CALL SOUND_GENRE_MODEL!SHOW_FEATURE_IMPORTANCE();

INSERT INTO FEATURE_IMPORTANCE
SELECT 'SOUND_GENRE_MODEL', $1::INT, $2::STRING, $3::FLOAT, $4::STRING
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

-- output: feature_importance_top3
SELECT *
FROM FEATURE_IMPORTANCE
QUALIFY ROW_NUMBER() OVER (PARTITION BY model_name ORDER BY score DESC) <= 3
ORDER BY model_name, score DESC;

-- ---------------------------------------------------------------------
-- 4. Predict on OUR test set (tracks the models never saw)
-- ---------------------------------------------------------------------
-- PREDICT returns an object like {"class": "1", "probability": {"0": 0.7, "1": 0.3}}.
-- {*} passes every column of TEST_SET; columns the model was not trained on
-- (track_id, split, is_hit, and track_genre for SOUND_MODEL) are ignored.
-- The baseline "model" always says "not a hit".
CREATE OR REPLACE TABLE TEST_PREDICTIONS AS
WITH raw_predictions AS (
    SELECT
        track_id,
        is_hit,
        SOUND_MODEL!PREDICT(INPUT_DATA => {*})       AS sound_prediction,
        SOUND_GENRE_MODEL!PREDICT(INPUT_DATA => {*}) AS sound_genre_prediction
    FROM TEST_SET
),
stacked AS (
    SELECT track_id, is_hit AS actual, 'SOUND_MODEL' AS model_name, sound_prediction AS prediction
    FROM raw_predictions
    UNION ALL
    SELECT track_id, is_hit, 'SOUND_GENRE_MODEL', sound_genre_prediction
    FROM raw_predictions
),
parsed AS (
    SELECT
        track_id,
        actual,
        model_name,
        -- the class label comes back as text ("1"); TRY_TO_DOUBLE also accepts "1.0"
        IFF(TRY_TO_DOUBLE(prediction:class::STRING) = 1, 1, 0)        AS predicted,
        GET(prediction:probability, prediction:class::STRING)::FLOAT  AS prob_of_predicted_class
    FROM stacked
)
SELECT
    track_id,
    actual,
    model_name,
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
ORDER BY CASE model_name
             WHEN 'BASELINE_ALWAYS_NOT_HIT' THEN 1
             WHEN 'SOUND_MODEL' THEN 2
             ELSE 3
         END;

-- ---------------------------------------------------------------------
-- 6. Verdict, computed from the results (used by FINDINGS.md and the dashboard)
-- ---------------------------------------------------------------------
-- Three checks, each written so that the hypothesis ("sound matters more")
-- can fail. Thresholds were fixed before any data was run:
--   check 1: the high energy+danceability half is more popular in at least
--            two thirds of genres (chance alone would give about half)
--   check 2: the 125 sound buckets explain more popularity variance than the
--            genre labels do
--   check 3: the sound-only model beats guessing clearly (AUC > 0.60) AND adding
--            genre improves AUC by less than 0.02
-- 3 checks passed = SUPPORTED, 0 = NOT SUPPORTED, otherwise PARTLY SUPPORTED.
CREATE OR REPLACE VIEW VERDICT AS
WITH inputs AS (
    SELECT
        (SELECT share_of_genres FROM WITHIN_GENRE_SUMMARY
          WHERE feature = 'energy_and_danceability')                  AS within_genre_share,
        (SELECT genres_tested FROM WITHIN_GENRE_SUMMARY
          WHERE feature = 'energy_and_danceability')                  AS genres_tested,
        (SELECT genres_high_more_popular FROM WITHIN_GENRE_SUMMARY
          WHERE feature = 'energy_and_danceability')                  AS genres_high_more_popular,
        (SELECT share_explained FROM VARIANCE_EXPLAINED
          WHERE grouping_name = 'genre')                              AS variance_share_genre,
        (SELECT share_explained FROM VARIANCE_EXPLAINED
          WHERE grouping_name = 'sound_3_features')                   AS variance_share_sound,
        (SELECT auc FROM MODEL_METRICS WHERE model_name = 'SOUND_MODEL')       AS auc_sound,
        (SELECT auc FROM MODEL_METRICS WHERE model_name = 'SOUND_GENRE_MODEL') AS auc_sound_genre
),
checks AS (
    SELECT
        i.*,
        auc_sound_genre - auc_sound                                     AS auc_added_by_genre,
        (within_genre_share >= 2 / 3)                                   AS check1_pattern_holds_in_most_genres,
        (variance_share_sound > variance_share_genre)                   AS check2_sound_explains_more_variance,
        (auc_sound > 0.60 AND auc_sound_genre - auc_sound < 0.02)       AS check3_genre_adds_little_to_sound
    FROM inputs i
)
SELECT
    c.*,
    IFF(check1_pattern_holds_in_most_genres, 1, 0)
      + IFF(check2_sound_explains_more_variance, 1, 0)
      + IFF(check3_genre_adds_little_to_sound, 1, 0)                    AS checks_passed,
    CASE
        IFF(check1_pattern_holds_in_most_genres, 1, 0)
      + IFF(check2_sound_explains_more_variance, 1, 0)
      + IFF(check3_genre_adds_little_to_sound, 1, 0)
        WHEN 3 THEN 'SUPPORTED'
        WHEN 0 THEN 'NOT SUPPORTED'
        ELSE 'PARTLY SUPPORTED'
    END                                                                  AS verdict
FROM checks c;

-- output: verdict
SELECT * FROM VERDICT;
