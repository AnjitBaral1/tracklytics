-- =====================================================================
-- Tracklytics | 07_deploy_dashboard.sql
-- Phase 8: deploy app/streamlit_app.py as a Streamlit in Snowflake app.
-- Run after 01-06 (the app reads tables they create).
--
--   python scripts/run_sql.py 07_deploy_dashboard.sql
--
-- The runner swaps 'file://app/...' for the full path on your machine.
-- Without the runner, use the Snowsight steps in the README instead.
-- =====================================================================

USE SCHEMA TRACKLYTICS.ANALYTICS;

CREATE STAGE IF NOT EXISTS APP_STAGE
  COMMENT = 'Tracklytics Streamlit app files';

-- AUTO_COMPRESS = FALSE: Streamlit needs the files as plain text.
PUT 'file://app/streamlit_app.py' @APP_STAGE/dashboard AUTO_COMPRESS = FALSE OVERWRITE = TRUE;
PUT 'file://app/environment.yml' @APP_STAGE/dashboard AUTO_COMPRESS = FALSE OVERWRITE = TRUE;

-- RUNTIME_NAME is set on purpose: newer accounts default to the container runtime,
-- which needs a compute pool. The warehouse runtime only needs COMPUTE_WH and reads
-- its packages from environment.yml.
CREATE OR REPLACE STREAMLIT TRACKLYTICS_DASHBOARD
  FROM '@TRACKLYTICS.ANALYTICS.APP_STAGE/dashboard'
  MAIN_FILE = 'streamlit_app.py'
  RUNTIME_NAME = 'SYSTEM$WAREHOUSE_RUNTIME'
  QUERY_WAREHOUSE = COMPUTE_WH
  TITLE = 'Tracklytics';

ALTER STREAMLIT TRACKLYTICS_DASHBOARD ADD LIVE VERSION FROM LAST;

-- output: streamlit_apps
SHOW STREAMLITS IN SCHEMA TRACKLYTICS.ANALYTICS;
