"""
Tracklytics dashboard (Streamlit in Snowflake).

Reads the tables and views built by sql/02 ... sql/06 in TRACKLYTICS.ANALYTICS.
Nothing on this page is hard-coded: every number comes from a query.
Deploy steps are in the README.
"""

import altair as alt
import pandas as pd
import streamlit as st
from snowflake.snowpark.context import get_active_session

SCHEMA = "TRACKLYTICS.ANALYTICS"
session = get_active_session()

# One colour per kind of factor, used on every chart
GROUP_COLOURS = alt.Scale(
    domain=["Genre", "Who made it", "Sound", "Lyrics", "Music theory"],
    range=["#1DB954", "#2E77D0", "#9AA0A6", "#E8A33D", "#C77DBA"],
)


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
    return f"{float(value):.0%}"


def nice(name):
    """'duration_min' -> 'Duration (min)', 'explicit_lyrics' -> 'Explicit lyrics'."""
    name = name.lower().replace("duration_min", "duration (min)").replace("_share", "")
    return name.replace("_", " ").capitalize()


# ---------------------------------------------------------------------
# Data
# ---------------------------------------------------------------------
quality = query(f"SELECT metric, value FROM {SCHEMA}.DATA_QUALITY")
quality = dict(zip(quality["METRIC"], quality["VALUE"]))
leaderboard = query(f"SELECT * FROM {SCHEMA}.DRIVER_LEADERBOARD ORDER BY rank")
leaderboard["FACTOR_LABEL"] = leaderboard["FACTOR"].map(nice)
artist_seen = query(f"SELECT * FROM {SCHEMA}.ARTIST_SEEN_ONLY")
artist_seen = dict(zip(artist_seen["FACTOR"], artist_seen["SHARE_EXPLAINED"]))
artist_seen_tracks = int(query(f"SELECT MAX(test_tracks) AS N FROM {SCHEMA}.ARTIST_SEEN_ONLY")["N"][0])

# ---------------------------------------------------------------------
# Headline
# ---------------------------------------------------------------------
st.title("Tracklytics: what makes a Spotify track popular?")

first, second = leaderboard.iloc[0], leaderboard.iloc[1]
best_sound = leaderboard[leaderboard["FACTOR_GROUP"] == "Sound"].iloc[0]
st.markdown(
    f"Across **{int(quality['rows_out_clean_tracks']):,} songs**, the two factors that tell you "
    f"the most about a track's popularity are **{first['FACTOR_LABEL'].lower()}** "
    f"({pct(first['SHARE_EXPLAINED'])} of the variation) and "
    f"**{second['FACTOR_LABEL'].lower()}** ({pct(second['SHARE_EXPLAINED'])}). "
    f"The best single sound feature, {best_sound['FACTOR_LABEL'].lower()}, "
    f"explains {pct(best_sound['SHARE_EXPLAINED'])}."
)

a, b, c = st.columns(3)
a.metric("Songs analysed", f"{int(quality['rows_out_clean_tracks']):,}")
b.metric("A 'hit' is popularity of", f"{int(quality['hit_cutoff_popularity'])}+ / 100")
c.metric("Duplicates removed", f"{int(quality['total_duplicate_rows_removed']):,}")

# ---------------------------------------------------------------------
# 1. Leaderboard
# ---------------------------------------------------------------------
st.header("1. Which single factor tells you the most?")
st.markdown(
    "For each factor, the average popularity of every value was learned from 80% of the "
    "songs, then used to guess the popularity of the other 20%. The bar shows how much of "
    "the variation in popularity those guesses explain (0% = no better than guessing the average)."
)
bars = alt.Chart(leaderboard).mark_bar().encode(
    x=alt.X("SHARE_EXPLAINED:Q", title="Share of popularity explained (unseen songs)",
            axis=alt.Axis(format="%")),
    y=alt.Y("FACTOR_LABEL:N", sort="-x", title=None),
    color=alt.Color("FACTOR_GROUP:N", title="Kind of factor", scale=GROUP_COLOURS),
    tooltip=["FACTOR_LABEL", "FACTOR_GROUP",
             alt.Tooltip("SHARE_EXPLAINED:Q", format=".1%"), "LEVELS_IN_TRAIN"],
)
show_chart(bars)
artist_row = leaderboard[leaderboard["FACTOR"] == "artist"].iloc[0]
st.caption(
    f"Artist can only help when the artist has other songs to learn from. That was true for "
    f"{pct(artist_row['LEVEL_SEEN_SHARE'])} of the unseen songs. On just those "
    f"{artist_seen_tracks:,} songs, artist explains {pct(artist_seen['artist'])} "
    f"and genre {pct(artist_seen['genre'])}."
)

# ---------------------------------------------------------------------
# 2. Inside the same genre
# ---------------------------------------------------------------------
st.header("2. Inside the same genre, what do the top tracks share?")
st.markdown(
    "In each genre, the top 20% by popularity were compared with the rest of that genre. "
    "The bar shows in what share of genres the top tracks had **more** of each feature. "
    "50% is what a coin flip would give."
)
within = query(f"SELECT * FROM {SCHEMA}.GENRE_HIT_SUMMARY")
within["FEATURE_LABEL"] = within["FEATURE"].map(nice)
within_bars = alt.Chart(within).mark_bar().encode(
    x=alt.X("SHARE_HITS_HIGHER:Q", title="Share of genres where top tracks have more of it",
            axis=alt.Axis(format="%"), scale=alt.Scale(domain=[0, 1])),
    y=alt.Y("FEATURE_LABEL:N", sort="-x", title=None),
    color=alt.Color("PATTERN:N", title=None, scale=alt.Scale(
        domain=["hits higher in most genres", "no consistent pattern", "hits lower in most genres"],
        range=["#1DB954", "#9AA0A6", "#E06C5A"])),
    tooltip=["FEATURE_LABEL", "GENRES_HITS_HIGHER", "GENRES_TESTED",
             alt.Tooltip("SHARE_HITS_HIGHER:Q", format=".0%"), "MEDIAN_GAP_IN_SD", "PATTERN"],
)
half = alt.Chart(pd.DataFrame({"x": [0.5]})).mark_rule(strokeDash=[4, 4], color="#666").encode(x="x:Q")
show_chart(within_bars + half)
consistent = within[within["PATTERN"] != "no consistent pattern"]
gap_note = ""
if len(consistent):
    gaps = consistent["MEDIAN_GAP_IN_SD"].abs()
    gap_note = (f" Even the consistent patterns are small: in a typical genre the gap between top "
                f"tracks and the rest is {gaps.min():.2f} to {gaps.max():.2f} standard deviations "
                f"(about 0.2 is usually called small).")
st.caption(
    "A pattern counts as consistent when a split that uneven would happen less than 5% of the "
    "time by chance (sign test)." + gap_note
)

# ---------------------------------------------------------------------
# 3. Genres
# ---------------------------------------------------------------------
st.header("3. Genres with the highest hit rate")
genres = query(f"SELECT * FROM {SCHEMA}.GENRE_STATS ORDER BY hit_rate DESC LIMIT 20")
genre_chart = alt.Chart(genres).mark_bar(color="#1DB954").encode(
    x=alt.X("HIT_RATE:Q", title="Share of the genre's tracks that are hits", axis=alt.Axis(format="%")),
    y=alt.Y("TRACK_GENRE:N", sort="-x", title=None),
    tooltip=["TRACK_GENRE", "TRACKS", "AVG_POPULARITY", alt.Tooltip("HIT_RATE:Q", format=".1%")])
show_chart(genre_chart)
st.caption("Hit = popularity in the top 20% of all songs. A track listed under several genres counts in each.")

# ---------------------------------------------------------------------
# 4. One model with every factor
# ---------------------------------------------------------------------
st.header("4. Putting it together: predicting hits")
metrics = query(f"SELECT * FROM {SCHEMA}.MODEL_METRICS")
model = metrics[metrics["MODEL_NAME"] == "HIT_MODEL"].iloc[0]
st.markdown(
    "A Snowflake ML classification model learned from 80% of the songs, using genre, explicit "
    "lyrics and every audio feature (not the artist name), and was tested on the other 20%."
)
m1, m2, m3 = st.columns(3)
m1.metric("Real hits it found", pct(model["RECALL_HIT"]))
m2.metric("Its 'hit' calls that were right", pct(model["PRECISION_HIT"]))
m3.metric("Ranking score (AUC)", f"{float(model['AUC']):.2f}", help="0.5 = guessing, 1.0 = perfect")

importance = query(f"SELECT * FROM {SCHEMA}.FEATURE_IMPORTANCE ORDER BY score DESC")
importance["FEATURE_LABEL"] = importance["FEATURE"].map(nice)
importance["FACTOR_GROUP"] = importance["FEATURE"].str.lower().map(
    lambda f: "Genre" if f == "track_genre" else "Lyrics" if f == "explicit_lyrics"
    else "Music theory" if f in ("mode", "musical_key", "time_signature") else "Sound")
imp_chart = alt.Chart(importance).mark_bar().encode(
    x=alt.X("SCORE:Q", title="How much the model relies on it"),
    y=alt.Y("FEATURE_LABEL:N", sort="-x", title=None),
    color=alt.Color("FACTOR_GROUP:N", title="Kind of factor", scale=GROUP_COLOURS),
    tooltip=["FEATURE_LABEL", alt.Tooltip("SCORE:Q", format=".3f")])
show_chart(imp_chart)
st.dataframe(metrics)
st.caption(
    "The baseline always predicts 'not a hit', so its accuracy equals the share of non-hits. "
    "Precision, recall and F1 are for the hit class."
)

# ---------------------------------------------------------------------
# Limits
# ---------------------------------------------------------------------
with st.expander("What this can and cannot tell you"):
    st.markdown(
        "- **Patterns, not causes.** Genre and artist go with popularity; that does not mean "
        "changing them would change it.\n"
        "- **Genre stands for more than style.** A genre's hit rate also reflects its audience "
        "size, language and market (for example pop-film).\n"
        "- **The dataset was sampled by genre** (1,000 tracks each), so genre results partly "
        "reflect how the tracks were chosen.\n"
        "- **Spotify's popularity score favours recent plays**, so it is a snapshot in time."
    )
