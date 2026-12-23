"""Write Fixtures/golden.json: the desktop app's own answers, which the Swift port has to give too.

Run it from the repository root after changing the rules in dubchecker/ (needs the app's requirements):
    python ios/DubCheckerCore/Tests/make_golden.py
"""
from __future__ import annotations

import itertools
import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[2]))

from dubchecker.anilist import (has_season_marker, normalise, parse_anilist_id, short_title,  # noqa: E402
                                strip_season_marker, title_score)
from dubchecker.categorize import categorize_local, categorize_lookup, dub_tag, needs_lookup  # noqa: E402
from dubchecker.dub_sources import LookupResult  # noqa: E402
from dubchecker.media_probe import build_file_result, language_from_tag  # noqa: E402
from dubchecker.models import AirInfo, AniListMatch, Category, ShowGroup, strip_id_tags  # noqa: E402
from dubchecker.ui_common import DAY, mark_dub_timing, nyaa_search_url  # noqa: E402

TITLES = ["Attack on Titan", "Shingeki no Kyojin", "Shingeki no Kyojin Season 2", "Attack on Titan Season 3 Part 2",
          "Frieren: Beyond Journey’s End", "Sousou no Frieren", "Spy×Family", "SPY x FAMILY Season 2",
          "Kaguya-sama: Love Is War", "Kaguya-sama wa Kokurasetai? Tensai-tachi no Renai Zunousen", "Overlord II",
          "Overlord", "Mob Psycho 100", "Mob Psycho 100 II", "Oshi no Ko 2nd Season", "【OSHI NO KO】", "進撃の巨人",
          "葬送のフリーレン", "ＳＨＯＷ ＢＹ ＲＯＣＫ!!", "Re:ZERO -Starting Life in Another World-", "Fate/stay night",
          "Dr. STONE", "Pokémon", "Ranma ½", "Show_with_underscores", "Straße", "Tom & Jerry", "K", "86", "91 Days",
          "Link Click", "时光代理人", "나 혼자만 레벨업", "Solo Leveling", "The Eminence in Shadow", "X", "", "  ",
          "Steins;Gate 0", "JoJo's Bizarre Adventure: Stardust Crusaders", "Title - Subtitle - More", "Season 2",
          "DAN DA DAN Season 2", "Bleach: Thousand-Year Blood War", "がくえん ゆーとぴあ"]
TAGGED = ["Show {tvdb-123}", "Show (2013) [imdbid-tt123]", "Show {tmdb: 5} (2020)", "Show [Group]", "A  B",
          "[anidb-9] Show", "Show (tvdb=1)", "Show {edition-X}"]
LANGUAGES = ["jpn", "ja", "ja-JP", "Japanese", "JPN ", "kor", "ko_KR", "zho", "zh-TW", "cmn", "yue", "chi", "eng", "en-US",
             "English", "und", "", "fre", "Unknown", "mandarin", "japanesey"]
IDS = ["16498", " https://anilist.co/anime/16498/Shingeki-no-Kyojin/ ", "anilist.co/anime/5", "HTTPS://ANILIST.CO/ANIME/77",
       "", "abc", "0", "https://myanimelist.net/anime/16498", "https://anilist.co/manga/30002", "1234567890"]

NOW = 1_800_000_000
FILES = {"d": ["jpn", "eng"], "o": ["jpn"], "e": ["eng"], "u": [""], "k": ["kor"]}


def files(code: str, aired: list | None = None) -> list:
    made = [build_file_result(f"/tv/Show/Show - S01E{i:02}.mkv", 10, 0.0, [{"language": lang} for lang in FILES[c]],
                              True, "sonarr") for i, c in enumerate(code, 1)]
    for f, when in zip(made, aired or []):
        f.aired_at = when
    return made


def categories() -> list[dict]:
    group = ShowGroup("Show|S1", "Show", "Show", 2020, 1)
    out = []
    codes = ["d", "o", "e", "u", "dd", "do", "de", "du", "oo", "oe", "ee", "ou", "eu", "ok", "ddoo", "eeo"]
    for code, confidence, cast, mal in itertools.product(codes, (None, 60.4, 95), (None, True, False),
                                                         (None, "dubbed", "incomplete", "not_listed")):
        season_files = files(code)
        match = None if confidence is None else AniListMatch(1, "Show", confidence=confidence)
        if match is None and (cast is not None or mal is not None):
            continue
        if needs_lookup(season_files):
            result = categorize_lookup(group, season_files, LookupResult(match, cast, mal, ["A note"]), 80)
        else:
            result = categorize_local(group, season_files)
        out.append({"files": code, "confidence": confidence, "cast": cast, "mal": mal, "category": result.category.name,
                    "exists": result.dub.exists, "sources": result.dub.sources, "notes": result.notes,
                    "tag": dub_tag([result])})
    return out


def timings() -> list[dict]:
    out = []
    recent, old = NOW - 5 * DAY, NOW - 40 * DAY
    cases = [("ddo", None), ("ddo", [old, old, recent]), ("doo", [old, old, recent]), ("doo", [old, recent, recent]),
             ("ooo", None), ("dod", None), ("eoo", None), ("doo", [old, None, recent]), ("dd", None), ("uo", None)]
    for (code, aired), air, grace in itertools.product(cases, (None, "RELEASING", "FINISHED", "HIATUS"), (0, 21)):
        result = categorize_local(ShowGroup("Show|S1", "Show", "Show", None, 1), files(code, aired))
        result.air = AirInfo(air) if air else None
        mark_dub_timing(result, grace, NOW)
        out.append({"files": code, "aired": aired, "air": air, "grace": grace, "coming": result.dub_coming,
                    "expected": result.dub_expected, "pending": sorted(result.pending), "tag": dub_tag([result])})
    return out


def main() -> None:
    names = [t for t in TITLES if t.strip()]
    golden = {
        "normalise": [[t, normalise(t)] for t in TITLES],
        "stripIDTags": [[t, strip_id_tags(t)] for t in TAGGED + TITLES],
        "shortTitle": [[t, short_title(t)] for t in TITLES],
        "scores": [[a, b, title_score(a, {"title": {"romaji": b}})] for a, b in itertools.product(names, names)],
        "seasonMarkers": [[t, n, has_season_marker(t, n), strip_season_marker(t, n)]
                          for t in TITLES for n in (1, 2, 3, 10, 11)],
        "languages": [[tag, (lang.value if (lang := language_from_tag(tag)) else "Unknown")] for tag in LANGUAGES],
        "aniListIDs": [[t, parse_anilist_id(t)] for t in IDS],
        "nyaa": [[t, nyaa_search_url(t)] for t in ("Attack on Titan", "Frieren - Beyond", "A | B (2020) \"C\"")],
        "now": NOW,
        "categories": categories(),
        "timings": timings(),
    }
    assert {c["category"] for c in golden["categories"]} == {c.name for c in Category}
    path = HERE / "DubCheckerCoreTests" / "Fixtures" / "golden.json"
    path.write_text(json.dumps(golden, ensure_ascii=False, indent=0), encoding="utf-8")
    print(f"{path}: {sum(len(v) for v in golden.values() if isinstance(v, list)):,} answers")


if __name__ == "__main__":
    main()
