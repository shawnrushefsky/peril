#!/usr/bin/env python3
"""
Preprocesses and translates open-licensed trivia datasets (OpenTriviaQA CC BY-SA 4.0,
The Trivia API, and optional OpenTDB CC BY-SA 4.0) into a single offline,
Jeopardy-style declarative clue bank bundled directly inside Peril.app.

Output: Sources/PerilApp/Resources/bundled_trivia_bank.json
"""

import html
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT_DIR = Path(__file__).resolve().parent.parent
OUT_PATH = ROOT_DIR / "Sources" / "PerilApp" / "Resources" / "bundled_trivia_bank.json"

OPENTRIVIAQA_CATEGORIES = [
    ("animals", "ANIMALS"),
    ("brain-teasers", "BRAIN TEASERS"),
    ("celebrities", "CELEBRITIES"),
    ("entertainment", "ENTERTAINMENT"),
    ("for-kids", "EVERYDAY TRIVIA"),
    ("general", "GENERAL KNOWLEDGE"),
    ("geography", "GEOGRAPHY"),
    ("history", "HISTORY"),
    ("hobbies", "HOBBIES & GAMES"),
    ("humanities", "ARTS & HUMANITIES"),
    ("literature", "LITERATURE"),
    ("movies", "MOVIES"),
    ("music", "MUSIC"),
    ("newest", "MODERN TRIVIA"),
    ("people", "FAMOUS PEOPLE"),
    ("religion-faith", "MYTH & RELIGION"),
    ("science-technology", "SCIENCE & TECH"),
    ("sports", "SPORTS"),
    ("television", "TELEVISION"),
    ("video-games", "VIDEO GAMES"),
    ("world", "WORLD CULTURES"),
]

THE_TRIVIA_API_CATEGORIES = [
    ("science", "SCIENCE & TECH"),
    ("history", "HISTORY"),
    ("geography", "GEOGRAPHY"),
    ("film_and_tv", "MOVIES & TV"),
    ("music", "MUSIC"),
    ("arts_and_literature", "ARTS & LITERATURE"),
    ("sport_and_leisure", "SPORTS"),
    ("food_and_drink", "FOOD & DRINK"),
    ("general_knowledge", "GENERAL KNOWLEDGE"),
    ("society_and_culture", "WORLD CULTURES"),
]

PARTICIPLES = (
    r"born|signed|founded|built|created|discovered|invented|released|published|opened|closed|"
    r"established|formed|adopted|abolished|assassinated|elected|crowned|destroyed|sunk|fought|"
    r"launched|landed|completed|finished|written|painted|composed|recorded|patented|introduced|"
    r"declared|passed|ratified|held|played|made|set|named|captured|liberated|united|reunified|"
    r"divided|partitioned|ended|begun|started|located|found|situated|based|headquartered|spoken|"
    r"grown|manufactured|produced|filmed|shot|directed|awarded|killed|buried|exiled|imprisoned|"
    r"developed|known|called|used|held|staged|hosted|designed|carved|sculpted|erected|banned"
)

PAST_VERBS = {
    "be": "was", "begin": "began", "become": "became", "break": "broke", "bring": "brought",
    "build": "built", "buy": "bought", "catch": "caught", "choose": "chose", "come": "came",
    "cut": "cut", "do": "did", "draw": "drew", "drink": "drank", "drive": "drove",
    "eat": "ate", "fall": "fell", "feel": "felt", "fight": "fought", "find": "found",
    "fly": "flew", "get": "got", "give": "gave", "go": "went", "grow": "grew",
    "have": "had", "hear": "heard", "hit": "hit", "hold": "held", "keep": "kept",
    "know": "knew", "lead": "led", "leave": "left", "lose": "lost", "make": "made",
    "meet": "met", "pay": "paid", "put": "put", "read": "read", "ride": "rode",
    "ring": "rang", "rise": "rose", "run": "ran", "say": "said", "see": "saw",
    "sell": "sold", "send": "sent", "set": "set", "shoot": "shot", "show": "showed",
    "sing": "sang", "sink": "sank", "sit": "sat", "sleep": "slept", "speak": "spoke",
    "spend": "spent", "split": "split", "stand": "stood", "steal": "stole", "strike": "struck",
    "swim": "swam", "take": "took", "teach": "taught", "tell": "told", "think": "thought",
    "throw": "threw", "wear": "wore", "win": "won", "write": "wrote",
    "abolish": "abolished", "adopt": "adopted", "air": "aired", "arrive": "arrived",
    "assassinate": "assassinated", "call": "called", "capture": "captured", "climb": "climbed",
    "close": "closed", "collapse": "collapsed", "compose": "composed", "create": "created",
    "cross": "crossed", "debut": "debuted", "declare": "declared", "defeat": "defeated",
    "design": "designed", "develop": "developed", "die": "died", "direct": "directed",
    "discover": "discovered", "end": "ended", "erupt": "erupted", "establish": "established",
    "film": "filmed", "finish": "finished", "form": "formed", "found": "founded",
    "happen": "happened", "host": "hosted", "introduce": "introduced", "invade": "invaded",
    "invent": "invented", "join": "joined", "kill": "killed", "land": "landed",
    "launch": "launched", "live": "lived", "marry": "married", "move": "moved",
    "name": "named", "occur": "occurred", "open": "opened", "orbit": "orbited",
    "paint": "painted", "pass": "passed", "play": "played", "premiere": "premiered",
    "produce": "produced", "publish": "published", "reach": "reached", "record": "recorded",
    "release": "released", "resign": "resigned", "retire": "retired", "rule": "ruled",
    "sail": "sailed", "score": "scored", "serve": "served", "sign": "signed",
    "star": "starred", "start": "started", "surrender": "surrendered", "travel": "traveled",
    "use": "used", "visit": "visited", "walk": "walked", "work": "worked",
}

BAD_MC_PHRASES = (
    "which of the following",
    "which of these",
    "which one of these",
    "which one of the following",
    "all of the following",
    "none of the above",
    "all of the above",
    "not one of the following",
    "is not a ",
    "was not a ",
    "are not ",
    "were not ",
    "does not ",
    "did not ",
    "cannot ",
    "seen here",
    "heard here",
    "pictured here",
    "true or false",
    "according to the",
    "fill in the blank",
    "___",
)

STOP_ANSWERS = {"true", "false", "yes", "no", "all of the above", "none of the above", "both", "neither"}


def clean_text(raw: str) -> str:
    s = html.unescape(raw or "")
    s = re.sub(r"<[^>]+>", "", s)
    s = re.sub(r"\s+", " ", s).strip()
    if len(s) > 2 and s[0] == "'" and s[-1] == "'":
        s = s[1:-1].strip()
    return s


def is_playable(prompt: str, answer: str) -> bool:
    p = prompt.strip()
    a = answer.strip()
    if not (18 <= len(p) <= 210):
        return False
    if not (1 <= len(a) <= 55):
        return False
    lp = p.lower()
    la = a.lower()
    if la in STOP_ANSWERS:
        return False
    if any(bad in lp for bad in BAD_MC_PHRASES):
        return False
    # Reject multi-sentence questions with multiple question marks (confusing spoken aloud)
    if p.count("?") > 1:
        return False
    # Reject weird formatting artifacts or URLs
    if "http://" in lp or "https://" in lp or "www." in lp:
        return False
    # Reject answers with slashes/parenthetical dumps that are awkward to judge
    if a.count("/") > 1 or len(a.split()) > 7:
        return False
    return True


def conjugate_clause_past(clause: str):
    tokens = clause.split(" ")
    if len(tokens) < 2:
        return clause, False
    for i in range(1, len(tokens)):
        raw_tok = tokens[i]
        if raw_tok and raw_tok[0].isupper():
            continue
        clean = re.sub(r"[^\w]", "", raw_tok).lower()
        if clean in PAST_VERBS:
            tokens[i] = raw_tok.replace(clean, PAST_VERBS[clean], 1)
            return " ".join(tokens), True
    return clause, False


def conjugate_clause_third_singular(clause: str):
    tokens = clause.split(" ")
    if len(tokens) < 2:
        return clause, False
    for i in range(1, len(tokens)):
        raw_tok = tokens[i]
        if raw_tok and raw_tok[0].isupper():
            continue
        clean = re.sub(r"[^\w]", "", raw_tok).lower()
        if clean == "have":
            tokens[i] = "has"
            return " ".join(tokens), True
        if clean in PAST_VERBS:
            if clean.endswith(("s", "sh", "ch", "x", "o")):
                sing = clean + "es"
            elif clean.endswith("y") and len(clean) > 1 and clean[-2] not in "aeiou":
                sing = clean[:-1] + "ies"
            else:
                sing = clean + "s"
            tokens[i] = raw_tok.replace(clean, sing, 1)
            return " ".join(tokens), True
    return clause, False


def finalize_sentence(s: str) -> str:
    s = re.sub(r"\s+", " ", s).strip()
    if not s:
        return s
    s = s[0].upper() + s[1:]
    if not s.endswith((".", "!", '"')):
        s += "."
    return s


def to_jeopardy_clue(raw: str):
    """
    Translates a standard trivia question into a clean Jeopardy-style declarative clue.
    Returns (clue_text, high_confidence_bool).
    """
    trimmed = raw.strip()
    if not trimmed:
        return "", False

    lower = trimmed.lower()
    question_prefixes = (
        "who ", "who's ", "what ", "what's ", "which ", "where ", "where's ",
        "when ", "how ", "in what ", "in which ", "for what ", "for which ",
        "on what ", "on which ", "by what ", "from what ", "from which ",
        "at what ", "at which ", "to what ", "to which ", "name ", "whose ",
    )
    starts_q = lower.startswith(question_prefixes)

    # Already declarative!
    if not trimmed.endswith("?") and not starts_q:
        return finalize_sentence(trimmed), True

    # Skip yes/no or inverted-auxiliary questions ("Is ...", "Are ...", "Was ...", "Did ...", "Do ...", "Does ...", "Can ...", "Has ...", "Have ...")
    if re.match(r"^(is|are|was|were|did|do|does|can|could|has|have|had|will|would|should)\b", lower):
        return "", False

    core = trimmed.rstrip("?").strip()
    if not core:
        return "", False

    # 1. "What does/do X stand for [tail]"
    m = re.match(r"^what\s+(does|do)\s+(.+?)\s+stand\s+for(.*)$", core, re.I)
    if m:
        verb = "stand" if m.group(1).lower() == "do" else "stands"
        tail = f" {m.group(3).strip()}" if m.group(3).strip() else ""
        return finalize_sentence(f"{m.group(2).strip()} {verb} for this{tail}"), True

    # 2. "What does X mean [tail]"
    m = re.match(r"^what\s+does\s+(.+?)\s+mean(.*)$", core, re.I)
    if m:
        tail = f" {m.group(2).strip()}" if m.group(2).strip() else ""
        return finalize_sentence(f"{m.group(1).strip()} means this{tail}"), True

    # 3. "In what year / What year / When + was/were/did"
    m = re.match(rf"^(?:in\s+)?(?:what|which)\s+year\s+(was|were)\s+(.+?)\s+({PARTICIPLES})(.*)$", core, re.I)
    if m:
        tail = f" {m.group(4).strip()}" if m.group(4).strip() else ""
        return finalize_sentence(f"{m.group(2).strip()} {m.group(1).lower()} {m.group(3).lower()}{tail} in this year"), True

    m = re.match(r"^(?:in\s+)?(?:what|which)\s+year\s+(was|were)\s+(.+)$", core, re.I)
    if m:
        return finalize_sentence(f"{m.group(2).strip()} took place in this year"), True

    m = re.match(r"^(?:in\s+)?(?:what|which)\s+year\s+did\s+(.+)$", core, re.I)
    if m:
        conv, ok = conjugate_clause_past(m.group(1).strip())
        if ok:
            return finalize_sentence(f"This is the year {conv}"), True
        return "", False

    m = re.match(rf"^when\s+(was|were)\s+(.+?)\s+({PARTICIPLES})(.*)$", core, re.I)
    if m:
        tail = f" {m.group(4).strip()}" if m.group(4).strip() else ""
        return finalize_sentence(f"{m.group(2).strip()} {m.group(1).lower()} {m.group(3).lower()}{tail} at this time"), True

    m = re.match(r"^when\s+did\s+(.+)$", core, re.I)
    if m:
        conv, ok = conjugate_clause_past(m.group(1).strip())
        if ok:
            return finalize_sentence(f"This is when {conv}"), True
        return "", False

    # 4. "In/On/At/From/By/For what/which <noun> ..."
    m = re.match(rf"^(in|on|at|from|by|for|to|into|with|under)\s+(?:what|which)\s+(.+?)\s+(was|were|is|are)\s+(.+?)\s+({PARTICIPLES})(.*)$", core, re.I)
    if m:
        tail = f" {m.group(6).strip()}" if m.group(6).strip() else ""
        return finalize_sentence(f"{m.group(4).strip()} {m.group(3).lower()} {m.group(5).lower()}{tail} {m.group(1).lower()} this {m.group(2).strip()}"), True

    m = re.match(r"^(in|on|at|from|by|for|to|into|with|under)\s+(?:what|which)\s+(.+?)\s+(was|were|is|are)\s+(.+)$", core, re.I)
    if m:
        return finalize_sentence(f"{m.group(4).strip()} {m.group(3).lower()} {m.group(1).lower()} this {m.group(2).strip()}"), True

    m = re.match(r"^(in|on|at|from|by|for|to|into|with|under)\s+(?:what|which)\s+(.+?)\s+did\s+(.+)$", core, re.I)
    if m:
        conv, ok = conjugate_clause_past(m.group(3).strip())
        if ok:
            return finalize_sentence(f"{conv} {m.group(1).lower()} this {m.group(2).strip()}"), True
        return "", False

    # 5. "Where is/was/are/were/did ..."
    m = re.match(rf"^where\s+(is|was|are|were)\s+(.+?)\s+({PARTICIPLES})(.*)$", core, re.I)
    if m:
        tail = f" {m.group(4).strip()}" if m.group(4).strip() else ""
        return finalize_sentence(f"{m.group(2).strip()} {m.group(1).lower()} {m.group(3).lower()} here{tail}"), True

    m = re.match(r"^where\s+(is|was|are|were)\s+(.+)$", core, re.I)
    if m:
        return finalize_sentence(f"{m.group(2).strip()} {m.group(1).lower()} located here"), True

    m = re.match(r"^where\s+did\s+(.+)$", core, re.I)
    if m:
        conv, ok = conjugate_clause_past(m.group(1).strip())
        if ok:
            return finalize_sentence(f"{conv} here"), True
        return "", False

    m = re.match(r"^where\s+does\s+(.+)$", core, re.I)
    if m:
        conv, ok = conjugate_clause_third_singular(m.group(1).strip())
        if ok:
            return finalize_sentence(f"{conv} here"), True
        return "", False

    # 6. "Who ..."
    m = re.match(r"^who(?:'s|\s+(is|was))\s+(?:the\s+)?(.+)$", core, re.I)
    if m:
        verb = (m.group(1) or "is").lower()
        return finalize_sentence(f"This person {verb} the {m.group(2).strip()}"), True

    m = re.match(r"^who\s+(are|were)\s+(.+)$", core, re.I)
    if m:
        return finalize_sentence(f"These figures {m.group(1).lower()} {m.group(2).strip()}"), True

    m = re.match(r"^who\s+did\s+(.+)$", core, re.I)
    if m:
        conv, ok = conjugate_clause_past(m.group(1).strip())
        if ok:
            return finalize_sentence(f"{conv} this person"), True
        return "", False

    m = re.match(r"^who\s+does\s+(.+)$", core, re.I)
    if m:
        conv, ok = conjugate_clause_third_singular(m.group(1).strip())
        if ok:
            return finalize_sentence(f"{conv} this person"), True
        return "", False

    m = re.match(r"^who\s+(.+)$", core, re.I)
    if m:
        # Guard against "who do/can/would..."
        if re.match(r"^(do|can|could|would|should|has|have|had)\b", m.group(1), re.I):
            return "", False
        return finalize_sentence(f"This person {m.group(1).strip()}"), True

    # 7. "What/Which <noun> did/does/do <subject> <verb> ..."
    m = re.match(r"^(?:what|which)\s+(.+?)\s+did\s+(.+)$", core, re.I)
    if m:
        conv, ok = conjugate_clause_past(m.group(2).strip())
        if ok:
            return finalize_sentence(f"{conv} this {m.group(1).strip()}"), True
        return "", False

    m = re.match(r"^(?:what|which)\s+(.+?)\s+does\s+(.+)$", core, re.I)
    if m:
        conv, ok = conjugate_clause_third_singular(m.group(2).strip())
        if ok:
            return finalize_sentence(f"{conv} this {m.group(1).strip()}"), True
        return "", False

    m = re.match(r"^(?:what|which)\s+(.+?)\s+do\s+(.+)$", core, re.I)
    if m:
        return finalize_sentence(f"{m.group(2).strip()} this {m.group(1).strip()}"), True

    # 8. "Which <noun> <verb> ..."
    m = re.match(r"^which\s+(.+)$", core, re.I)
    if m:
        rest = m.group(1).strip()
        if re.match(r"^(is|was|are|were|can|could|would|should)\b", rest, re.I):
            return finalize_sentence(f"This one {rest}"), True
        return finalize_sentence(f"This {rest}"), True

    # 9. "What is/was/are/were/did/does ..."
    m = re.match(r"^what(?:'s|\s+(is|was))\s+the\s+capital(?:\s+city)?\s+of\s+(.+)$", core, re.I)
    if m:
        verb = (m.group(1) or "is").lower()
        return finalize_sentence(f"This city {verb} the capital of {m.group(2).strip()}"), True

    m = re.match(r"^what(?:'s|\s+(is|was))\s+(.+)$", core, re.I)
    if m:
        verb = (m.group(1) or "is").lower()
        return finalize_sentence(f"This {verb} {m.group(2).strip()}"), True

    m = re.match(r"^what\s+(are|were)\s+(.+)$", core, re.I)
    if m:
        return finalize_sentence(f"These {m.group(1).lower()} {m.group(2).strip()}"), True

    m = re.match(r"^what\s+did\s+(.+)$", core, re.I)
    if m:
        conv, ok = conjugate_clause_past(m.group(1).strip())
        if ok:
            return finalize_sentence(f"{conv} this"), True
        return "", False

    m = re.match(r"^what\s+does\s+(.+)$", core, re.I)
    if m:
        conv, ok = conjugate_clause_third_singular(m.group(1).strip())
        if ok:
            return finalize_sentence(f"{conv} this"), True
        return "", False

    m = re.match(r"^what\s+(.+)$", core, re.I)
    if m:
        rest = m.group(1).strip()
        if re.match(r"^(do|can|could|would|should)\b", rest, re.I):
            return "", False
        return finalize_sentence(f"This {rest}"), True

    # 10. "How many / How <adj>"
    m = re.match(r"^how\s+many\s+(.+?)\s+does\s+(.+?)\s+have(.*)$", core, re.I)
    if m:
        tail = f" {m.group(3).strip()}" if m.group(3).strip() else ""
        return finalize_sentence(f"{m.group(2).strip()} has this many {m.group(1).strip()}{tail}"), True

    m = re.match(r"^how\s+many\s+(.+?)\s+do\s+(.+?)\s+have(.*)$", core, re.I)
    if m:
        tail = f" {m.group(3).strip()}" if m.group(3).strip() else ""
        return finalize_sentence(f"{m.group(2).strip()} have this many {m.group(1).strip()}{tail}"), True

    m = re.match(r"^how\s+many\s+(.+?)\s+(are|were)\s+(.+)$", core, re.I)
    if m:
        return finalize_sentence(f"There {m.group(2).lower()} this many {m.group(1).strip()} {m.group(3).strip()}"), True

    m = re.match(r"^how\s+(tall|long|high|deep|far|old|much|fast)\s+(is|was|are|were)\s+(.+)$", core, re.I)
    if m:
        return finalize_sentence(f"{m.group(3).strip()} {m.group(2).lower()} this {m.group(1).lower()}"), True

    # 11. "Name the ..."
    m = re.match(r"^name\s+(.+)$", core, re.I)
    if m:
        return finalize_sentence(f"This is {m.group(1).strip()}"), True

    # If it had a '?' and didn't match any clean pattern, drop it so only crisp Jeopardy clues enter the offline bank!
    return "", False


def fetch_text(url: str, timeout: int = 20) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": "PerilTriviaOfflineBuilder/1.0"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        raw = resp.read()
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError:
        return raw.decode("latin-1", errors="ignore")


def estimate_difficulty(prompt: str, answer: str) -> int:
    # Heuristic spread when source lacks difficulty tags
    score = 0
    if len(prompt) > 95:
        score += 1
    if len(answer) > 14 or len(answer.split()) >= 3:
        score += 1
    if re.search(r"\b1[0-8]\d\d\b", prompt):
        score += 1
    if score == 0:
        return 1
    if score == 1:
        return 2
    return 3


def parse_opentriviaqa(text: str, category: str, limit: int = 280):
    items = []
    cur_q = []
    cur_a = None

    def flush():
        nonlocal cur_q, cur_a
        if cur_q and cur_a:
            raw_p = clean_text(" ".join(cur_q))
            ans = clean_text(cur_a)
            if is_playable(raw_p, ans):
                clue, ok = to_jeopardy_clue(raw_p)
                if ok and clue and "?" not in clue and 18 <= len(clue) <= 220:
                    items.append({
                        "source": "OpenTriviaQA",
                        "category": category,
                        "prompt": clue,
                        "answer": ans,
                        "difficultyRank": estimate_difficulty(clue, ans),
                    })
        cur_q = []
        cur_a = None

    for raw_line in text.splitlines():
        line = raw_line.strip()
        if line.startswith("#Q "):
            if cur_q and cur_a:
                flush()
            cur_q = [line[3:]]
            cur_a = None
        elif line.startswith("^ "):
            cur_a = line[2:]
        elif not line:
            if cur_q and cur_a:
                flush()
        elif cur_a is None and cur_q and not re.match(r"^[A-D]\s+", line):
            cur_q.append(line)
    if cur_q and cur_a:
        flush()

    # Keep a balanced spread across difficulty ranks 1, 2, 3
    if len(items) > limit:
        by_diff = {1: [], 2: [], 3: []}
        for it in items:
            by_diff[it["difficultyRank"]].append(it)
        per = limit // 3
        trimmed = by_diff[1][:per] + by_diff[2][:per] + by_diff[3][:per]
        # Fill remaining quota
        seen = {x["prompt"] for x in trimmed}
        for it in items:
            if len(trimmed) >= limit:
                break
            if it["prompt"] not in seen:
                trimmed.append(it)
                seen.add(it["prompt"])
        return trimmed
    return items


def fetch_the_trivia_api():
    results = []
    diff_map = {"easy": 1, "medium": 2, "hard": 3}
    for slug, cat_title in THE_TRIVIA_API_CATEGORIES:
        for diff in ("easy", "medium", "hard"):
            url = f"https://the-trivia-api.com/v2/questions?categories={slug}&difficulties={diff}&limit=50"
            try:
                data = json.loads(fetch_text(url, timeout=15))
                for q in data:
                    raw_p = clean_text((q.get("question") or {}).get("text", ""))
                    ans = clean_text(q.get("correctAnswer", ""))
                    if not is_playable(raw_p, ans):
                        continue
                    clue, ok = to_jeopardy_clue(raw_p)
                    if ok and clue and "?" not in clue and 18 <= len(clue) <= 220:
                        results.append({
                            "source": "The Trivia API",
                            "category": cat_title,
                            "prompt": clue,
                            "answer": ans,
                            "difficultyRank": diff_map.get(diff, 2),
                        })
            except Exception as e:
                print(f"  [warn] The Trivia API {slug}/{diff}: {e}", file=sys.stderr)
    return results


def main():
    print("Building pre-translated offline Jeopardy trivia bank...")
    all_items = []

    # 1. OpenTriviaQA (CC BY-SA 4.0)
    print("1/2 Fetching & translating OpenTriviaQA (21 categories, CC BY-SA 4.0)...")
    for slug, cat_title in OPENTRIVIAQA_CATEGORIES:
        url = f"https://raw.githubusercontent.com/uberspot/OpenTriviaQA/master/categories/{slug}"
        try:
            text = fetch_text(url, timeout=20)
            parsed = parse_opentriviaqa(text, cat_title, limit=260)
            all_items.extend(parsed)
            print(f"  + {cat_title:20s}: {len(parsed):3d} Jeopardy clues")
        except Exception as e:
            print(f"  [warn] OpenTriviaQA {slug}: {e}", file=sys.stderr)

    # 2. The Trivia API v2 (rich modern & graded easy/medium/hard clues)
    print("2/2 Fetching & translating The Trivia API v2 (10 categories x 3 difficulties)...")
    t_items = fetch_the_trivia_api()
    all_items.extend(t_items)
    print(f"  + The Trivia API total: {len(t_items)} Jeopardy clues")

    # Deduplicate by normalized prompt + assign stable deterministic IDs
    seen_keys = set()
    final_bank = []
    for item in all_items:
        key = re.sub(r"[^a-z0-9]", "", item["prompt"].lower())
        if not key or key in seen_keys:
            continue
        seen_keys.add(key)
        idx = len(final_bank) + 1
        final_bank.append({
            "id": f"off-{idx:05d}",
            "source": item["source"],
            "category": item["category"],
            "prompt": item["prompt"],
            "answer": item["answer"],
            "difficultyRank": item["difficultyRank"],
        })

    if len(final_bank) < 500:
        print(f"ERROR: Only gathered {len(final_bank)} clues; aborting.", file=sys.stderr)
        sys.exit(1)

    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    with open(OUT_PATH, "w", encoding="utf-8") as f:
        json.dump(final_bank, f, ensure_ascii=False, separators=(",", ":"))

    size_kb = OUT_PATH.stat().st_size / 1024.0
    cats = sorted({x["category"] for x in final_bank})
    print(f"\nWrote {len(final_bank)} pre-translated Jeopardy clues across {len(cats)} categories ({size_kb:.1f} KB) -> {OUT_PATH}")


if __name__ == "__main__":
    main()
