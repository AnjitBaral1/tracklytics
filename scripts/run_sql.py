"""
Run the Tracklytics SQL files in order and save every result to outputs/.

Usage
    python scripts/run_sql.py                    # run sql/01 ... sql/05 in order
    python scripts/run_sql.py 03_explore.sql     # run only the files you name
    python scripts/run_sql.py --dry-run          # list the statements without connecting

Credentials come only from environment variables (see .env.example):
    SNOWFLAKE_ACCOUNT, SNOWFLAKE_USER, SNOWFLAKE_ROLE, SNOWFLAKE_WAREHOUSE, and either
    SNOWFLAKE_PASSWORD or SNOWFLAKE_PRIVATE_KEY_FILE (+ SNOWFLAKE_PRIVATE_KEY_FILE_PWD).

How the SQL files are read
    * A statement ends at a line that ends with ';'.
    * Whole-line comments (-- ...) are skipped.
    * A comment line '-- output: <name>' saves the next statement's result to
      outputs/<name>.csv. Other SELECT / WITH / CALL results are saved to
      outputs/<file>_<n>.csv.
"""

import argparse
import csv
import os
import re
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SQL_DIR = ROOT / "sql"
OUT_DIR = ROOT / "outputs"
DATA_FILE = ROOT / "data" / "dataset.csv"
LOAD_FILE = ROOT / "data" / "load" / "dataset.csv"  # header-fixed copy that gets uploaded

# Statements whose results are saved even without an '-- output:' line
SAVE_KINDS = {"SELECT", "WITH", "CALL"}
OUTPUT_MARKER = re.compile(r"^--\s*output:\s*([A-Za-z0-9_]+)\s*$")
# The PUT statement in 01 uses this placeholder path; we swap in the real one.
PUT_PLACEHOLDER = "file://data/dataset.csv"


def split_statements(sql_text):
    """Return a list of (statement, output_name) pairs from one SQL file."""
    statements = []
    lines = []
    output_name = None
    for line in sql_text.splitlines():
        stripped = line.strip()
        marker = OUTPUT_MARKER.match(stripped)
        if marker:
            output_name = marker.group(1)
            continue
        if stripped.startswith("--"):
            continue  # whole-line comment
        if not lines and not stripped:
            continue  # blank line between statements
        lines.append(line)
        if stripped.endswith(";"):
            statement = "\n".join(lines).strip().rstrip(";").strip()
            statements.append((statement, output_name))
            lines = []
            output_name = None
    if any(l.strip() for l in lines):  # last statement without a ';'
        statements.append(("\n".join(lines).strip(), output_name))
    return statements


def first_keyword(statement):
    return statement.split(None, 1)[0].upper()


def connect():
    """Open a Snowflake connection using environment variables only."""
    import snowflake.connector  # imported here so --dry-run works without it

    required = ["SNOWFLAKE_ACCOUNT", "SNOWFLAKE_USER", "SNOWFLAKE_ROLE", "SNOWFLAKE_WAREHOUSE"]
    missing = [name for name in required if not os.environ.get(name)]
    if missing:
        sys.exit("Missing environment variables: " + ", ".join(missing) + ". See .env.example.")

    params = {
        "account": os.environ["SNOWFLAKE_ACCOUNT"],
        "user": os.environ["SNOWFLAKE_USER"],
        "role": os.environ["SNOWFLAKE_ROLE"],
        "warehouse": os.environ["SNOWFLAKE_WAREHOUSE"],
    }
    key_file = os.environ.get("SNOWFLAKE_PRIVATE_KEY_FILE")
    if key_file:
        params["authenticator"] = "SNOWFLAKE_JWT"
        params["private_key_file"] = key_file
        if os.environ.get("SNOWFLAKE_PRIVATE_KEY_FILE_PWD"):
            params["private_key_file_pwd"] = os.environ["SNOWFLAKE_PRIVATE_KEY_FILE_PWD"]
    elif os.environ.get("SNOWFLAKE_PASSWORD"):
        params["password"] = os.environ["SNOWFLAKE_PASSWORD"]
    else:
        sys.exit("Set SNOWFLAKE_PASSWORD or SNOWFLAKE_PRIVATE_KEY_FILE. See .env.example.")

    return snowflake.connector.connect(**params)


def write_load_file():
    """Copy dataset.csv, naming the blank first header cell row_index.

    The first column is the pandas row index and its header is empty, which
    INFER_SCHEMA rejects. Only the header line changes; data rows are copied as-is.
    """
    if not DATA_FILE.exists():
        sys.exit(f"{DATA_FILE} not found. Download dataset.csv first (see README).")
    LOAD_FILE.parent.mkdir(exist_ok=True)
    with open(DATA_FILE, encoding="utf-8", newline="") as src, \
            open(LOAD_FILE, "w", encoding="utf-8", newline="") as dst:
        header = src.readline()
        if header.startswith(","):
            header = "row_index" + header
        dst.write(header)
        for line in src:
            dst.write(line)


def prepare(statement):
    """Swap the placeholder path in the PUT statement for the header-fixed copy."""
    if first_keyword(statement) == "PUT" and PUT_PLACEHOLDER in statement:
        write_load_file()
        statement = statement.replace(PUT_PLACEHOLDER, f"'file://{LOAD_FILE.as_posix()}'")
    # 06_deploy_dashboard.sql uploads files from app/ with relative paths
    if first_keyword(statement) == "PUT" and "'file://app/" in statement:
        statement = statement.replace("'file://app/", f"'file://{(ROOT / 'app').as_posix()}/")
    return statement


def save_csv(cursor, path):
    """Write the cursor's rows to a CSV file and return the row count."""
    columns = [col[0] for col in cursor.description]
    rows = cursor.fetchall()
    with open(path, "w", newline="", encoding="utf-8") as f:
        writer = csv.writer(f)
        writer.writerow(columns)
        writer.writerows(rows)
    return len(rows)


def run_file(conn, sql_path, dry_run):
    statements = split_statements(sql_path.read_text(encoding="utf-8"))
    saved = 0
    started = time.time()
    print(f"\n== {sql_path.name}: {len(statements)} statements")

    for number, (statement, output_name) in enumerate(statements, start=1):
        kind = first_keyword(statement)
        will_save = output_name is not None or kind in SAVE_KINDS
        if will_save:
            name = output_name or f"{sql_path.stem}_{saved + 1}"
        preview = statement.splitlines()[0][:70]
        label = f"  [{number:>2}] {preview}"

        if dry_run:
            print(label + (f"  -> outputs/{name}.csv" if will_save else ""))
            if will_save:
                saved += 1
            continue

        print(label, end="", flush=True)
        cursor = conn.cursor()
        try:
            cursor.execute(prepare(statement))
            if will_save and cursor.description:
                rows = save_csv(cursor, OUT_DIR / f"{name}.csv")
                saved += 1
                print(f"  -> outputs/{name}.csv ({rows} rows)")
            else:
                print("  ok")
        except Exception as error:  # stop at the first failure so later steps don't run on bad data
            print(f"\n\nFAILED in {sql_path.name}, statement {number}:\n{statement}\n\n{error}")
            sys.exit(1)
        finally:
            cursor.close()

    return len(statements), saved, time.time() - started


def read_output(name):
    """Read outputs/<name>.csv as a list of dicts with lowercase keys (or [] if missing)."""
    path = OUT_DIR / f"{name}.csv"
    if not path.exists():
        return []
    with open(path, encoding="utf-8") as f:
        return [{k.lower(): v for k, v in row.items()} for row in csv.DictReader(f)]


def print_headlines():
    """Print the key numbers straight from outputs/, if those files exist."""
    quality = {row["metric"]: row["value"] for row in read_output("data_quality")}
    metrics = read_output("model_metrics")
    top3 = read_output("feature_importance_top3")
    verdict = read_output("verdict")
    if not (quality or metrics or verdict):
        return
    print("\n== Headline numbers (from outputs/)")
    for key in ["rows_in", "total_duplicate_rows_removed", "rows_out_clean_tracks", "hit_cutoff_popularity"]:
        if key in quality:
            print(f"  {key}: {quality[key]}")
    for row in metrics:
        print(f"  {row['model_name']}: accuracy={row['accuracy']} baseline={row['baseline_accuracy']} "
              f"precision={row['precision_hit']} recall={row['recall_hit']} f1={row['f1_hit']} auc={row['auc']}")
    for row in top3:
        print(f"  top feature ({row['model_name']}): #{row['feature_rank']} {row['feature']} score={row['score']}")
    for row in verdict:
        print(f"  verdict: {row['verdict']} ({row['checks_passed']} of 3 checks passed)")


def main():
    parser = argparse.ArgumentParser(description="Run the Tracklytics SQL files in order.")
    parser.add_argument("files", nargs="*", help="SQL file names in sql/ (default: all, in order)")
    parser.add_argument("--dry-run", action="store_true", help="list statements without connecting")
    args = parser.parse_args()

    sql_files = [SQL_DIR / name for name in args.files] if args.files else sorted(SQL_DIR.glob("[0-9][0-9]_*.sql"))
    for path in sql_files:
        if not path.exists():
            sys.exit(f"No such file: {path}")

    OUT_DIR.mkdir(exist_ok=True)
    conn = None if args.dry_run else connect()
    summary = []
    try:
        for path in sql_files:
            summary.append((path.name,) + run_file(conn, path, args.dry_run))
    finally:
        if conn is not None:
            conn.close()

    print("\n== Summary")
    for name, statements, saved, seconds in summary:
        print(f"  {name:<32} {statements:>3} statements  {saved:>3} results saved  {seconds:6.1f}s")
    if not args.dry_run:
        print_headlines()


if __name__ == "__main__":
    main()
