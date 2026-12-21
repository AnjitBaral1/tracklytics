"""
Tracklytics dashboard (Streamlit in Snowflake).

Reads the tables and views built by sql/02 ... sql/05 in TRACKLYTICS.ANALYTICS.
Nothing on this page is hard-coded: every number and the verdict come from queries.
Deploy steps are in the README.
"""

import altair as alt
import pandas as pd
import streamlit as st
from snowflake.snowpark.context import get_active_session

SCHEMA = "TRACKLYTICS.ANALYTICS"
session = get_active_session()


@st.cache_data
def query(sql):
    """Run a query and return a pandas DataFrame (column names are UPPERCASE)."""
    df = session.sql(sql).to_pandas()
    # Snowflake NUMBER columns can arrive as Python Decimals; charts need plain numbers.
    for col in df.columns:
        if df[col].dtype == object:
            try:
                df[col] = pd.to_numeric(df[col])
            except (ValueError, TypeError):
                pass  # a text column: leave it as it is
    return df


def show_chart(chart, where=st):
    """Full-width chart on both newer (width=) and older (use_container_width=) Streamlit."""
    try:
        where.altair_chart(chart, width="stretch")
    except Exception:
        where.altair_chart(chart, use_container_width=True)


def pct(value):
    return f"{float(value):.1%}"


# ---------------------------------------------------------------------
# Headline: question, hypothesis, verdict
# ---------------------------------------------------------------------
st.title("Tracklytics: what makes a Spotify track popular?")
st.markdown(
    "**Question:** Is a track's popularity driven more by how it *sounds* or by its *genre*?\n\n"
    "**Hypothesis:** Sound matters more. High-energy, danceable tracks are more popular "
    "regardless of genre."
)

verdict = query(f"SELECT * FROM {SCHEMA}.VERDICT").iloc[0]
st.subheader(f"Verdict: {verdict['VERDICT']} ({int(verdict['CHECKS_PASSED'])} of 3 checks passed)")


def check_line(passed, text):
    return ("✅ " if passed else "❌ ") + text


st.markdown(
    "\n".join([
        "- " + check_line(
            verdict["CHECK1_PATTERN_HOLDS_IN_MOST_GENRES"],
            f"Within genres, the more energetic + danceable half was more popular in "
            f"{int(verdict['GENRES_HIGH_MORE_POPULAR'])} of {int(verdict['GENRES_TESTED'])} genres "
            f"({pct(verdict['WITHIN_GENRE_SHARE'])}; needed at least two thirds).",
        ),
        "- " + check_line(
            verdict["CHECK2_SOUND_EXPLAINS_MORE_VARIANCE"],
            f"Sound buckets explain {pct(verdict['VARIANCE_SHARE_SOUND'])} of the variance in "
            f"popularity; genre labels explain {pct(verdict['VARIANCE_SHARE_GENRE'])}.",
        ),
        "- " + check_line(
            verdict["CHECK3_GENRE_ADDS_LITTLE_TO_SOUND"],
            f"Sound-only model AUC {float(verdict['AUC_SOUND']):.3f}; adding genre changes it by "
            f"{float(verdict['AUC_ADDED_BY_GENRE']):+.3f} (needed AUC > 0.60 and a gain under 0.02).",
        ),
    ])
)

# ---------------------------------------------------------------------
# Chart: audio features for hits vs non-hits
# ---------------------------------------------------------------------
st.header("How hits sound compared with non-hits")
features = query(f"SELECT * FROM {SCHEMA}.FEATURE_HIT_COMPARISON")
# Only the features measured on a 0-1 scale share one axis; the table shows all of them.
zero_to_one = ["danceability", "energy", "valence", "acousticness",
               "instrumentalness", "liveness", "speechiness"]
small = features[features["FEATURE"].isin(zero_to_one)]
long = small.melt(id_vars="FEATURE", value_vars=["AVG_HITS", "AVG_NON_HITS"],
                  var_name="GROUP", value_name="AVERAGE")
long["GROUP"] = long["GROUP"].map({"AVG_HITS": "Hits", "AVG_NON_HITS": "Non-hits"})

lines = alt.Chart(small).mark_rule(color="#bbbbbb").encode(
    y=alt.Y("FEATURE:N", title=None), x="AVG_NON_HITS:Q", x2="AVG_HITS:Q")
dots = alt.Chart(long).mark_circle(size=140).encode(
    y=alt.Y("FEATURE:N", title=None),
    x=alt.X("AVERAGE:Q", title="Average value (0 to 1)"),
    color=alt.Color("GROUP:N", title=None),
    tooltip=["FEATURE", "GROUP", alt.Tooltip("AVERAGE:Q", format=".3f")])
show_chart(lines + dots)
st.dataframe(features.sort_values("DIFFERENCE_IN_SD", key=abs, ascending=False))

# ---------------------------------------------------------------------
# Chart: top genres by hit rate
# ---------------------------------------------------------------------
st.header("Genres with the highest hit rate")
genres = query(f"SELECT * FROM {SCHEMA}.GENRE_STATS ORDER BY HIT_RATE DESC LIMIT 20")
genre_chart = alt.Chart(genres).mark_bar().encode(
    x=alt.X("HIT_RATE:Q", title="Share of tracks that are hits", axis=alt.Axis(format="%")),
    y=alt.Y("TRACK_GENRE:N", sort="-x", title=None),
    tooltip=["TRACK_GENRE", "TRACKS", "AVG_POPULARITY", alt.Tooltip("HIT_RATE:Q", format=".1%")])
show_chart(genre_chart)
st.caption("Genres with at least 100 tracks. A track listed under several genres counts in each.")

# ---------------------------------------------------------------------
# Chart: feature importance for both models, side by side
# ---------------------------------------------------------------------
st.header("What each model relies on")
importance = query(f"SELECT * FROM {SCHEMA}.FEATURE_IMPORTANCE")
left, right = st.columns(2)
for column, model in [(left, "SOUND_MODEL"), (right, "SOUND_GENRE_MODEL")]:
    top = importance[importance["MODEL_NAME"] == model].nlargest(10, "SCORE")
    chart = alt.Chart(top).mark_bar().encode(
        x=alt.X("SCORE:Q", title="Importance"),
        y=alt.Y("FEATURE:N", sort="-x", title=None),
        tooltip=["FEATURE", alt.Tooltip("SCORE:Q", format=".3f")])
    column.subheader(model.replace("_", " ").title())
    show_chart(chart, column)

# ---------------------------------------------------------------------
# Table: model metrics vs the baseline
# ---------------------------------------------------------------------
st.header("Model results on the test set")
metrics = query(f"""
    SELECT model_name, accuracy, baseline_accuracy, accuracy_vs_baseline,
           precision_hit, recall_hit, f1_hit, auc, test_rows
    FROM {SCHEMA}.MODEL_METRICS
    ORDER BY CASE model_name WHEN 'BASELINE_ALWAYS_NOT_HIT' THEN 1
                             WHEN 'SOUND_MODEL' THEN 2 ELSE 3 END
""")
st.dataframe(metrics)
st.caption(
    "The baseline always predicts 'not a hit', so its accuracy equals the share of non-hits. "
    "A useful model must beat it. Precision, recall and F1 are for the hit class; AUC 0.5 = guessing."
)
