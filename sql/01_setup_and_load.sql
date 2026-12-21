-- =====================================================================
-- Tracklytics | 01_setup_and_load.sql
-- Phase 1-2: create the database, load dataset.csv into RAW.RAW_TRACKS,
-- and run sanity checks on what was loaded.
--
-- How to run
--   Option A (recommended): python scripts/run_sql.py 01_setup_and_load.sql
--     The runner uploads data/dataset.csv with the PUT statement below.
--   Option B (Snowsight worksheet): PUT does not work in worksheets.
--     1. Run the statements down to CREATE STAGE.
--     2. Give the blank first header cell a name (see "Header fix" below), then
--        upload the file as dataset.csv to TRACKLYTICS.RAW.TRACKS_STAGE in Snowsight
--        (see https://docs.snowflake.com/en/user-guide/data-load-local-file-system-stage-ui).
--     3. Skip the PUT line and run the rest.
--
-- Header fix
--   The first column of dataset.csv is the pandas row index and its header cell
--   is empty. INFER_SCHEMA refuses that ("empty string in the header is not
--   allowed"), so the runner uploads a copy whose header starts with row_index
--   instead. No data values change. The column is then left out of the table.
--
-- Rules the runner relies on (scripts/run_sql.py)
--   * every statement ends with ';' at the end of a line
--   * a comment line '-- output: <name>' saves the next result to outputs/<name>.csv
-- =====================================================================

CREATE DATABASE IF NOT EXISTS TRACKLYTICS;
CREATE SCHEMA IF NOT EXISTS TRACKLYTICS.RAW;
USE SCHEMA TRACKLYTICS.RAW;

-- ---------------------------------------------------------------------
-- 1. CSV file format
-- ---------------------------------------------------------------------
-- PARSE_HEADER reads column names from the first row, which INFER_SCHEMA
-- and MATCH_BY_COLUMN_NAME both need. The header is lowercase, so the RAW
-- columns are lowercase too and must be written in double quotes
-- ("popularity") in later SQL.
CREATE OR REPLACE FILE FORMAT CSV_WITH_HEADER
  TYPE = CSV
  PARSE_HEADER = TRUE
  FIELD_OPTIONALLY_ENCLOSED_BY = '"'
  ESCAPE_UNENCLOSED_FIELD = NONE
  EMPTY_FIELD_AS_NULL = TRUE
  ERROR_ON_COLUMN_COUNT_MISMATCH = FALSE;
-- Why each option:
--   FIELD_OPTIONALLY_ENCLOSED_BY: track and album names can contain commas inside quotes.
--   ESCAPE_UNENCLOSED_FIELD = NONE: treat a backslash in a name as plain text.
--   ERROR_ON_COLUMN_COUNT_MISMATCH = FALSE: the file has one more column than the
--     table (the pandas index column row_index, which we skip). Snowflake needs
--     this set to FALSE when PARSE_HEADER and MATCH_BY_COLUMN_NAME are combined.

-- ---------------------------------------------------------------------
-- 2. Internal stage and upload
-- ---------------------------------------------------------------------
CREATE STAGE IF NOT EXISTS TRACKS_STAGE
  COMMENT = 'Internal stage for the Kaggle Spotify Tracks dataset.csv';

-- Runner only. It replaces file://data/dataset.csv with the path of the
-- header-fixed copy it writes to data/load/dataset.csv.
PUT file://data/dataset.csv @TRACKS_STAGE AUTO_COMPRESS = TRUE OVERWRITE = TRUE;

-- output: stage_files
LIST @TRACKS_STAGE;

-- ---------------------------------------------------------------------
-- 3. Look at the detected columns BEFORE creating the table
-- ---------------------------------------------------------------------
-- Check this output: the column names here are the ones every later file uses.
-- output: infer_schema
SELECT *
FROM TABLE(INFER_SCHEMA(
    LOCATION    => '@TRACKLYTICS.RAW.TRACKS_STAGE',
    FILE_FORMAT => 'TRACKLYTICS.RAW.CSV_WITH_HEADER'
));

-- ---------------------------------------------------------------------
-- 4. Create RAW_TRACKS from the detected columns
-- ---------------------------------------------------------------------
-- Two small changes to the detected schema:
--   * row_index (the pandas row index, see "Header fix" above) carries no
--     information, so it is left out of the table.
--   * Decimal columns are stored as FLOAT. Some audio features have tiny values
--     written like 1.01e-06; a fixed-scale NUMBER(p,s) could round them to 0.
--     Whole-number columns (popularity, key, ...) keep their NUMBER(p,0) type.
CREATE OR REPLACE TABLE RAW_TRACKS
  USING TEMPLATE (
    SELECT ARRAY_AGG(OBJECT_CONSTRUCT(
               'COLUMN_NAME', COLUMN_NAME,
               'TYPE', CASE
                         WHEN REPLACE(TYPE, ' ', '') LIKE 'NUMBER(%,0)' THEN TYPE
                         WHEN TYPE LIKE 'NUMBER%' OR TYPE = 'REAL'        THEN 'FLOAT'
                         ELSE TYPE
                       END,
               'NULLABLE', NULLABLE))
           WITHIN GROUP (ORDER BY ORDER_ID)
    FROM TABLE(INFER_SCHEMA(
        LOCATION    => '@TRACKLYTICS.RAW.TRACKS_STAGE',
        FILE_FORMAT => 'TRACKLYTICS.RAW.CSV_WITH_HEADER'
    ))
    WHERE COLUMN_NAME <> 'row_index'
  );

-- ---------------------------------------------------------------------
-- 5. Load the data
-- ---------------------------------------------------------------------
-- ON_ERROR = ABORT_STATEMENT: if any row fails to parse, load nothing, so a
-- partial load can never sneak into the analysis.
-- output: copy_into_result
COPY INTO RAW_TRACKS
  FROM @TRACKS_STAGE
  FILE_FORMAT = (FORMAT_NAME = 'TRACKLYTICS.RAW.CSV_WITH_HEADER')
  MATCH_BY_COLUMN_NAME = CASE_INSENSITIVE
  ON_ERROR = ABORT_STATEMENT;

-- ---------------------------------------------------------------------
-- 6. Sanity checks
-- ---------------------------------------------------------------------

-- Columns and types actually created
-- output: raw_columns
SELECT column_name, data_type, ordinal_position
FROM TRACKLYTICS.INFORMATION_SCHEMA.COLUMNS
WHERE table_schema = 'RAW' AND table_name = 'RAW_TRACKS'
ORDER BY ordinal_position;

-- Row count
-- output: raw_row_count
SELECT COUNT(*) AS raw_rows
FROM RAW_TRACKS;

-- Duplicates. One song can be listed under several genres (same track_id,
-- different track_genre). That is expected. The same (track_id, track_genre)
-- pair appearing twice is a true duplicate.
-- output: raw_duplicates
SELECT
    COUNT(*)                                          AS total_rows,
    COUNT(DISTINCT "track_id")                        AS distinct_track_ids,
    COUNT(DISTINCT "track_id", "track_genre")         AS distinct_track_genre_pairs,
    COUNT(*) - COUNT(DISTINCT "track_id", "track_genre") AS duplicate_track_genre_rows,
    COUNT(*) - COUNT(DISTINCT "track_id")             AS rows_beyond_first_per_track
FROM RAW_TRACKS;

-- Rows that are identical in every loaded column
-- output: raw_exact_duplicates
SELECT
    (SELECT COUNT(*) FROM RAW_TRACKS)
  - (SELECT COUNT(*) FROM (SELECT DISTINCT * FROM RAW_TRACKS)) AS exact_duplicate_rows;

-- Genres: how many, and how evenly the rows are spread
-- output: raw_genre_summary
SELECT
    COUNT(*)        AS genre_count,
    MIN(rows_in_genre) AS min_rows_per_genre,
    MAX(rows_in_genre) AS max_rows_per_genre
FROM (
    SELECT "track_genre", COUNT(*) AS rows_in_genre
    FROM RAW_TRACKS
    GROUP BY "track_genre"
);

-- output: raw_rows_per_genre
SELECT "track_genre" AS track_genre, COUNT(*) AS rows_in_genre
FROM RAW_TRACKS
GROUP BY "track_genre"
ORDER BY track_genre;

-- Popularity should be between 0 and 100
-- output: raw_popularity_range
SELECT
    MIN("popularity")                   AS min_popularity,
    MAX("popularity")                   AS max_popularity,
    ROUND(AVG("popularity"), 2)         AS avg_popularity,
    MEDIAN("popularity")                AS median_popularity,
    COUNT_IF("popularity" = 0)          AS rows_with_popularity_0,
    COUNT_IF("popularity" IS NULL)      AS rows_with_popularity_null,
    COUNT_IF("popularity" NOT BETWEEN 0 AND 100) AS rows_out_of_range
FROM RAW_TRACKS;

-- Missing values in the columns later phases depend on
-- output: raw_missing_values
SELECT
    COUNT_IF("track_id" IS NULL)         AS missing_track_id,
    COUNT_IF("track_name" IS NULL)       AS missing_track_name,
    COUNT_IF("artists" IS NULL)          AS missing_artists,
    COUNT_IF("album_name" IS NULL)       AS missing_album_name,
    COUNT_IF("track_genre" IS NULL)      AS missing_track_genre,
    COUNT_IF("popularity" IS NULL)       AS missing_popularity,
    COUNT_IF("danceability" IS NULL)     AS missing_danceability,
    COUNT_IF("energy" IS NULL)           AS missing_energy,
    COUNT_IF("tempo" IS NULL)            AS missing_tempo,
    COUNT_IF("explicit" IS NULL)         AS missing_explicit
FROM RAW_TRACKS;
