# NFL Play Alerts - recent NFL touchdowns and big plays for a 128x32 Glance
# LED panel. Public ESPN data only (no key, no account, no personal data).
#
# Data
#   scoreboard: https://site.api.espn.com/apis/site/v2/sports/football/nfl/scoreboard
#   per game:   https://site.api.espn.com/apis/site/v2/sports/football/nfl/summary?event=<id>
# Touchdowns come from summary.scoringPlays entries whose scoringType.name is
# "touchdown" (nullified or reversed TDs never appear there). The matching
# drive play (same id) carries the wallclock time, quarter and clock.
# Big plays come from the drive plays (summary.drives.previous/current).
#
# Glance allows at most 8 uncached http.get calls per render, so one render
# can read the scoreboard plus 7 game summaries. On a busy Sunday more than 7
# games can be live or just finished, so the three pages split the candidate
# games into slices of 7 (page 1: games 1-7, page 2: 8-14, page 3: the rest).
# With 7 or fewer candidates every page sees every game and the pages rotate
# through the recent alerts instead.

SCOREBOARD_URL = "https://site.api.espn.com/apis/site/v2/sports/football/nfl/scoreboard"
SUMMARY_URL = "https://site.api.espn.com/apis/site/v2/sports/football/nfl/summary?event="
TTL = 60

# "Recent" = the play's ESPN wallclock is within this many seconds of now.
RECENT_SEC = 900
# Small allowance for ESPN/panel clock skew.
FUTURE_SEC = 120
# A finished game is still checked if it kicked off within this many seconds
# (covers overtime and delays; the longest 2026 game ran about 3h35m).
POST_LOOKBACK_SEC = 21600
MAX_GAMES_PER_PAGE = 7
# Must match `refresh` in manifest.yaml; drives the alert rotation.
REFRESH_SEC = 120

TD_BG = "#7A0010"
TD_ACCENT = "#FFC62B"
BIG_BG = "#003A75"
BIG_ACCENT = "#4FD2FF"
TO_BG = "#6B3300"
TO_ACCENT = "#FFA033"
WHITE = "#FFFFFF"
GREY = "#9A9A9A"
DIM = "#5A5A5A"
LIVE = "#00DC46"

TEAM_NAMES = {
    "ARI": "CARDINALS", "ATL": "FALCONS", "BAL": "RAVENS", "BUF": "BILLS",
    "CAR": "PANTHERS", "CHI": "BEARS", "CIN": "BENGALS", "CLE": "BROWNS",
    "DAL": "COWBOYS", "DEN": "BRONCOS", "DET": "LIONS", "GB": "PACKERS",
    "HOU": "TEXANS", "IND": "COLTS", "JAX": "JAGUARS", "KC": "CHIEFS",
    "LAC": "CHARGERS", "LAR": "RAMS", "LV": "RAIDERS", "MIA": "DOLPHINS",
    "MIN": "VIKINGS", "NE": "PATRIOTS", "NO": "SAINTS", "NYG": "GIANTS",
    "NYJ": "JETS", "PHI": "EAGLES", "PIT": "STEELERS", "SEA": "SEAHAWKS",
    "SF": "49ERS", "TB": "BUCCANEERS", "TEN": "TITANS", "WSH": "COMMANDERS",
}

# ---------- small helpers ----------

def get(obj, key, fallback = None):
    if type(obj) != "dict":
        return fallback
    value = obj.get(key, fallback)
    return fallback if value == None else value

def as_int(value, fallback = 0):
    if type(value) == "int":
        return value
    if type(value) == "float":
        return int(value)
    text = str(value).strip() if value != None else ""
    if text.startswith("-"):
        rest = text[1:]
        if rest.isdigit():
            return -int(rest)
        return fallback
    if text.isdigit():
        return int(text)
    return fallback

def clean(text):
    # Panel fonts are uppercase ASCII; drop anything else.
    out = ""
    up = str(text).upper()
    for i in range(len(up)):
        ch = up[i]
        o = ord(ch)
        if (o >= 32 and o <= 90) or (o >= 48 and o <= 57):
            out = out + ch
    return " ".join(out.split())

def fit(c, text, fonts, maxw):
    for f in fonts:
        if c.text_width(text, f) <= maxw:
            return f
    return fonts[len(fonts) - 1]

def clip(c, text, font, maxw):
    if c.text_width(text, font) <= maxw:
        return text
    t = text
    for i in range(len(text)):
        t = text[:len(text) - i - 1].rstrip() + "."
        if c.text_width(t, font) <= maxw:
            return t
    return ""

# ---------- time ----------

def days_from_civil(y, m, d):
    y = y - 1 if m <= 2 else y
    era = y // 400
    yoe = y - era * 400
    mp = m - 3 if m > 2 else m + 9
    doy = (153 * mp + 2) // 5 + d - 1
    doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
    return era * 146097 + doe - 719468

def iso_unix(s):
    # "2026-12-27T18:12:24Z" or "2026-12-27T18:00Z" -> unix seconds, or None.
    if type(s) != "string" or len(s) < 16:
        return None
    y = as_int(s[0:4], -1)
    mo = as_int(s[5:7], -1)
    d = as_int(s[8:10], -1)
    h = as_int(s[11:13], -1)
    mi = as_int(s[14:16], -1)
    se = as_int(s[17:19], 0) if len(s) >= 19 and s[16] == ":" else 0
    if y < 0 or mo < 1 or mo > 12 or d < 1 or h < 0 or mi < 0:
        return None
    return days_from_civil(y, mo, d) * 86400 + h * 3600 + mi * 60 + se

def ago_text(sec):
    if sec < 60:
        return "JUST NOW"
    return str(sec // 60) + " MIN AGO"

def period_text(n):
    n = as_int(n, 0)
    if n <= 0:
        return ""
    if n <= 4:
        return "Q" + str(n)
    if n == 5:
        return "OT"
    return str(n - 4) + "OT"

# ---------- text parsing ----------

def first_word(text):
    parts = text.strip().split(" ")
    return parts[0] if len(parts) > 0 else ""

def after(text, marker):
    i = text.find(marker)
    if i < 0:
        return ""
    return text[i + len(marker):]

def strip_team_prefix(name):
    # "HST-J.Smith" -> "J.Smith"
    i = name.find("-")
    if i > 0 and i <= 3 and name[:i].isupper():
        return name[i + 1:]
    return name

def yards_before_yd(text):
    # "Emeka Egbuka 16 Yd pass from ..." -> (player, 16, "pass from ...")
    up = text.upper()
    i = up.find(" YD ")
    if i < 0:
        return None
    left = text[:i].rstrip()
    j = left.rfind(" ")
    num = left[j + 1:] if j >= 0 else left
    if not num.isdigit():
        return None
    player = left[:j].strip() if j >= 0 else ""
    return (player, int(num), text[i + 4:].strip())

def return_yards_in(text):
    # Yards gained on a return, read from the play text ("for 27 yards",
    # "for 95 yards, TOUCHDOWN", "for no gain"). None if no return.
    i = text.find(" for ")
    if i < 0:
        return None
    rest = text[i + 5:]
    if rest.startswith("no gain"):
        return 0
    num = ""
    for k in range(len(rest)):
        ch = rest[k]
        if ch.isdigit() or (ch == "-" and num == ""):
            num = num + ch
        else:
            break
    if num == "" or num == "-":
        return None
    return int(num)

def returner_in(text):
    # Punt/kickoff: the sentence after the kick names the returner first.
    i = text.find(". ")
    if i < 0:
        return ""
    rest = text[i + 2:].strip()
    w = first_word(rest)
    if w.upper() in ("PENALTY", "TOUCHBACK"):
        return ""
    return w

# ---------- ESPN ----------

def fetch_json(url):
    resp = http.get(url, ttl_seconds = TTL)
    if resp["status_code"] != 200 or resp["json"] == None:
        return None
    return resp["json"]

def game_from_event(e):
    comp = get(e, "competitions", [])
    comp = comp[0] if type(comp) == "list" and len(comp) > 0 else {}
    status = get(comp, "status", {})
    state = get(get(status, "type", {}), "state", "")
    home = ""
    away = ""
    hs = ""
    as_ = ""
    ids = {}
    for x in get(comp, "competitors", []):
        ab = get(get(x, "team", {}), "abbreviation", "")
        ids[str(get(get(x, "team", {}), "id", ""))] = ab
        if get(x, "homeAway", "") == "home":
            home = ab
            hs = str(get(x, "score", ""))
        else:
            away = ab
            as_ = str(get(x, "score", ""))
    return {
        "id": str(get(e, "id", "")),
        "state": state,
        "detail": get(get(status, "type", {}), "shortDetail", ""),
        "kick": iso_unix(get(e, "date", "")),
        "home": home,
        "away": away,
        "home_score": hs,
        "away_score": as_,
        "ids": ids,
        "matchup": away + " @ " + home,
    }

def all_plays(summary):
    plays = []
    seen = {}
    drives = get(summary, "drives", {})
    for grp in ["previous", "current"]:
        v = get(drives, grp, [])
        if type(v) == "dict":
            v = [v]
        if type(v) != "list":
            continue
        for drv in v:
            for p in get(drv, "plays", []):
                if type(p) == "dict":
                    # ESPN lists the current drive in both "previous" and
                    # "current" while it is in progress; keep each play once.
                    pid = str(get(p, "id", ""))
                    if pid in seen:
                        continue
                    seen[pid] = True
                    plays.append(p)
    return plays

def play_teams(p, game):
    ids = game["ids"]
    out = {"offense": "", "defense": ""}
    for q in get(p, "teamParticipants", []):
        t = get(q, "type", "")
        if t in out:
            out[t] = ids.get(str(get(q, "id", "")), "")
    return out

def score_line(p, game):
    a = get(p, "awayScore", None)
    h = get(p, "homeScore", None)
    if a == None or h == None:
        return ""
    return game["away"] + " " + str(as_int(a)) + "  " + game["home"] + " " + str(as_int(h))

def td_kind(sp, play):
    t = get(get(sp, "type", {}), "text", "")
    text = (get(sp, "text", "") + " " + get(play, "text", "")).upper()
    if t == "Passing Touchdown":
        return "PASS"
    if t == "Rushing Touchdown":
        return "RUSH"
    if t == "Interception Return Touchdown":
        return "INT RET"
    if t == "Kickoff Return Touchdown":
        return "KICK RET"
    if t == "Punt Return Touchdown":
        return "PUNT RET"
    if t == "Blocked Punt Touchdown":
        return "BLK PUNT"
    if t == "Blocked Field Goal Touchdown":
        return "BLK FG"
    if t == "Fumble Return Touchdown":
        return "FUM RET"
    # ESPN sometimes files a TD under a generic type; read the scoring text.
    if "INTERCEPTION RETURN" in text:
        return "INT RET"
    if "KICKOFF RETURN" in text:
        return "KICK RET"
    if "PUNT RETURN" in text:
        return "PUNT RET"
    if "BLOCKED PUNT" in text:
        return "BLK PUNT"
    if "BLOCKED FIELD GOAL" in text:
        return "BLK FG"
    if "FUMBLE" in text:
        return "FUM RET"
    if " PASS FROM " in text:
        return "PASS"
    if " RUSH" in text or " RUN" in text:
        return "RUSH"
    return "TD"

def last_yards_in(text):
    # Last "for N yard(s)" in a play description, or None.
    low = text.lower()
    i = low.rfind(" for ")
    if i < 0:
        return None
    rest = low[i + 5:]
    num = ""
    for k in range(len(rest)):
        if rest[k].isdigit():
            num = num + rest[k]
        else:
            break
    if num == "" or not rest[len(num):].startswith(" yard"):
        return None
    return int(num)

def td_player_yards(sp, play):
    text = get(sp, "text", "").strip()
    low = text.lower()
    # Lateral TD: "Brock Purdy complete pass to Mike Evans for 2 yards, lateral to Deebo Samuel for 80 yards (...)"
    li = low.rfind("lateral to ")
    if li >= 0:
        rest = text[li + 11:]
        fi = rest.lower().find(" for ")
        player = rest[:fi].strip() if fi > 0 else first_word(rest)
        y = last_yards_in(rest)
        return (player, y if y != None else as_int(get(play, "statYardage", 0)))
    parsed = yards_before_yd(text)
    if parsed != None:
        return (parsed[0], parsed[1])
    up = text.upper()
    for marker in [" FUMBLE RECOVERY", " FUMBLE RETURN", " RECOVERY"]:
        i = up.find(marker)
        if i > 0:
            return (text[:i].strip(), as_int(get(play, "statYardage", 0)))
    # Rarely ESPN puts the play description in scoringPlays, e.g.
    # "(No Huddle) J.Gibbs up the middle for 1 yard, TOUCHDOWN. ..."
    if "TOUCHDOWN" in up:
        ptext = get(play, "text", text)
        kind = "PASS" if " PASS" in ptext.upper() else "RUSH"
        y = last_yards_in(ptext)
        return (offense_player(ptext, kind), y if y != None else as_int(get(play, "statYardage", 0)))
    return (first_word(text), as_int(get(play, "statYardage", 0)))

def dead_play(text):
    up = text.upper()
    return "NULLIFIED" in up or "REVERSED" in up or "NO PLAY" in up

def offense_player(text, kind):
    t = text.strip()
    for pre in ["(NO HUDDLE, SHOTGUN)", "(SHOTGUN)", "(NO HUDDLE)", "(PUNT FORMATION)"]:
        if t.upper().startswith(pre):
            t = t[len(pre):].strip()
    if kind == "PASS":
        i = t.find(" to ")
        if i >= 0:
            return first_word(t[i + 4:])
    return first_word(t)

def big_play_from(p, game, threshold, td_ids):
    # Returns an alert dict or None.
    pid = str(get(p, "id", ""))
    if pid in td_ids or get(p, "scoringPlay", False) == True:
        return None
    text = get(p, "text", "")
    if dead_play(text):
        return None
    t = get(get(p, "type", {}), "text", "")
    teams = play_teams(p, game)
    yards = as_int(get(p, "statYardage", 0))
    kind = ""
    label = "BIG PLAY"
    team = teams["offense"]
    player = ""
    turnover = False

    if t == "Pass Reception" or t == "Rush" or t == "Fumble Recovery (Own)":
        up = text.upper()
        if t == "Fumble Recovery (Own)" and "RECOVERED BY" in up:
            return None
        if yards < threshold:
            return None
        if t == "Rush" or (t == "Fumble Recovery (Own)" and " PASS" not in up):
            kind = "RUSH"
            player = offense_player(text, "RUSH")
        else:
            kind = "PASS"
            player = offense_player(text, "PASS")
    elif t == "Punt":
        ry = return_yards_in(text)
        if ry == None or ry < threshold or "FAIR CATCH" in text.upper():
            return None
        kind = "PUNT RET"
        yards = ry
        team = teams["defense"]
        player = returner_in(text)
    elif t == "Kickoff":
        ry = return_yards_in(text)
        if ry == None or ry < threshold + 20:
            return None
        kind = "KICK RET"
        yards = ry
        player = returner_in(text)
    elif t == "Pass Interception Return":
        turnover = True
        label = "TURNOVER"
        team = teams["defense"]
        player = first_word(after(text, "INTERCEPTED by "))
        ry = return_yards_in(after(text, "INTERCEPTED"))
        yards = ry if ry != None else 0
        kind = "INT RET" if yards >= threshold else "INTERCEPTION"
    elif t == "Fumble Recovery (Opponent)" or t == "Sack Opp Fumble Recovery" or t == "Muffed Punt Recovery (Opponent)":
        turnover = True
        label = "TURNOVER"
        team = teams["defense"]
        player = strip_team_prefix(first_word(after(text, "RECOVERED by ")))
        ry = return_yards_in(after(text, "RECOVERED"))
        yards = ry if ry != None else 0
        if t == "Muffed Punt Recovery (Opponent)":
            kind = "MUFFED PUNT"
        else:
            kind = "FUM RET" if yards >= threshold else "FUMBLE LOST"
    elif t == "Blocked Punt" or t == "Blocked Field Goal":
        turnover = True
        label = "TURNOVER"
        team = teams["defense"]
        kind = "BLK PUNT" if t == "Blocked Punt" else "BLK FG"
        player = ""
        yards = 0
    else:
        return None

    return {
        "id": pid,
        "td": False,
        "turnover": turnover,
        "label": label,
        "team": team,
        "player": clean(player),
        "yards": yards,
        "kind": kind,
        "matchup": game["matchup"],
        "score": score_line(p, game),
        "period": period_text(get(get(p, "period", {}), "number", 0)),
        "clock": get(get(p, "clock", {}), "displayValue", ""),
        "wall": iso_unix(get(p, "wallclock", "")),
        "game": game["id"],
    }

def alerts_from_summary(summary, game, threshold, now):
    plays = all_plays(summary)
    by_id = {}
    for p in plays:
        by_id[str(get(p, "id", ""))] = p
    alerts = []
    td_ids = {}
    for sp in get(summary, "scoringPlays", []):
        if get(get(sp, "scoringType", {}), "name", "") != "touchdown":
            continue
        pid = str(get(sp, "id", ""))
        td_ids[pid] = True
        p = by_id.get(pid, {})
        py = td_player_yards(sp, p)
        alerts.append({
            "id": pid,
            "td": True,
            "turnover": False,
            "label": "TOUCHDOWN",
            "team": get(get(sp, "team", {}), "abbreviation", ""),
            "player": clean(py[0]),
            "yards": py[1],
            "kind": td_kind(sp, p),
            "matchup": game["matchup"],
            "score": score_line(sp, game),
            "period": period_text(get(get(sp, "period", {}), "number", 0)),
            "clock": get(get(sp, "clock", {}), "displayValue", ""),
            "wall": iso_unix(get(p, "wallclock", "")),
            "game": game["id"],
        })
    if threshold > 0:
        for p in plays:
            a = big_play_from(p, game, threshold, td_ids)
            if a != None:
                alerts.append(a)
    recent = []
    for a in alerts:
        if a["wall"] == None:
            continue
        age = now - a["wall"]
        if age <= RECENT_SEC and age >= -FUTURE_SEC:
            a["age"] = age if age > 0 else 0
            recent.append(a)
    return recent

# ---------- gathering ----------

def team_abbr(choice):
    choice = str(choice).strip().upper()
    if choice == "" or choice.startswith("ALL"):
        return ""
    return choice.split(" ")[0]

def threshold_of(choice):
    choice = str(choice).strip().upper()
    if choice == "OFF" or choice == "":
        return 0
    n = as_int(choice, 20)
    return n if n > 0 else 20

def involves(game, abbr):
    return abbr == "" or game["home"] == abbr or game["away"] == abbr

def gather(team_choice, big_choice, page_index, now):
    abbr = team_abbr(team_choice)
    threshold = threshold_of(big_choice)
    sb = fetch_json(SCOREBOARD_URL)
    if sb == None:
        return {"mode": "ERROR"}
    games = [game_from_event(e) for e in get(sb, "events", [])]
    live = []
    done = []
    later = []
    team_games = []
    for g in games:
        if not involves(g, abbr):
            continue
        team_games.append(g)
        if g["state"] == "in":
            live.append(g)
        elif g["state"] == "post":
            if g["kick"] != None and now - g["kick"] <= POST_LOOKBACK_SEC:
                done.append(g)
        elif g["state"] == "pre":
            later.append(g)
    # Live games first, then the most recently started finished games.
    done = sorted(done, key = lambda g: g["kick"] if g["kick"] != None else 0, reverse = True)
    candidates = live + done
    start = page_index * MAX_GAMES_PER_PAGE
    if len(candidates) > MAX_GAMES_PER_PAGE and start < len(candidates):
        slice_ = candidates[start:start + MAX_GAMES_PER_PAGE]
        sliced = True
    elif len(candidates) > MAX_GAMES_PER_PAGE:
        slice_ = candidates[0:MAX_GAMES_PER_PAGE]
        sliced = True
    else:
        slice_ = candidates
        sliced = False

    alerts = []
    failed = 0
    for g in slice_:
        s = fetch_json(SUMMARY_URL + g["id"])
        if s == None:
            failed = failed + 1
            continue
        alerts = alerts + alerts_from_summary(s, g, threshold, now)

    # Newest first; a touchdown sorts ahead of a big play at the same second.
    alerts = sorted(alerts, key = lambda a: (a["wall"], 1 if a["td"] else 0), reverse = True)
    if len(alerts) > 0:
        n = len(alerts)
        # Newest first. Page 1 always shows the newest alert, so a new play is
        # never hidden behind an older one.
        # When more than 7 games are split across the pages, each page only
        # sees its own group of games, so each page shows the newest alert in
        # its own group.
        # Otherwise all pages see every game:
        #   pages 2 and 3 show the 2nd and 3rd newest;
        #   with more than 3 recent alerts, page 3 steps through the 3rd
        #   newest and the older ones, one step per redraw (every REFRESH_SEC
        #   seconds), so every older alert gets shown across redraws.
        if sliced or page_index == 0:
            idx = 0
        elif page_index == 1:
            idx = 1 if n > 1 else 0
        elif n <= 3:
            idx = 2 if n > 2 else n - 1
        else:
            idx = 2 + (now // REFRESH_SEC) % (n - 2)
        return {"mode": "ALERT", "alert": alerts[idx], "index": idx, "count": len(alerts)}
    if failed > 0 and failed == len(slice_):
        return {"mode": "ERROR"}
    return {
        "mode": "IDLE",
        "live": live,
        "later": later,
        "done": done,
        "team": abbr,
        "team_games": team_games,
        "any_games": len(games) > 0,
        "big": threshold > 0,
        "partial": sliced and page_index > 0,
    }

# ---------- drawing ----------

def header(c, text, bg, accent, right):
    c.rect(0, 0, c.width - 1, 8, fill = bg)
    c.rect(0, 9, c.width - 1, 9, fill = accent)
    c.text_stroke(text, 3, 1, font = "5x7", color = accent, stroke = "black")
    if right != "":
        c.text(right, c.width - 3, 2, font = "4x5", color = WHITE, align = "right")

def short_score(score):
    # "SF 14  KC 21" -> "14-21" (away-home, same order as the matchup).
    nums = [w for w in score.split(" ") if w.isdigit()]
    if len(nums) != 2:
        return ""
    return nums[0] + "-" + nums[1]

def draw_alert(c, a, index, count):
    c.fill("black")
    if a["td"]:
        bg, accent = TD_BG, TD_ACCENT
    elif a["turnover"]:
        bg, accent = TO_BG, TO_ACCENT
    else:
        bg, accent = BIG_BG, BIG_ACCENT
    right = ago_text(a["age"])
    if count > 1:
        right = str(index + 1) + "/" + str(count) + " " + right
    header(c, a["label"], bg, accent, right)

    # Row 1 (y 11-18): scoring team on the left, matchup on the right.
    team = a["team"]
    name = TEAM_NAMES.get(team, team)
    c.text(team, 3, 11, font = "6x8", color = accent)
    x = 3 + c.text_width(team, "6x8") + 4
    mw = c.text_width(a["matchup"], "5x7")
    c.text(clip(c, name, "5x7", c.width - 3 - mw - 4 - x), x, 12, font = "5x7", color = WHITE)
    c.text(a["matchup"], c.width - 3, 12, font = "5x7", color = GREY, align = "right")

    # Row 2 (y 19-25): player.
    player = a["player"] if a["player"] != "" else name
    pf = fit(c, player, ["5x7", "4x5"], c.width - 6)
    c.text(clip(c, player, pf, c.width - 6), 3, 19 if pf == "5x7" else 20, font = pf, color = WHITE)

    # Row 3 (y 26-30): yards + type on the left, score and quarter/clock right.
    if a["yards"] > 0:
        play = str(a["yards"]) + " YD " + a["kind"]
    else:
        play = a["kind"]
    tail = short_score(a["score"])
    if a["period"] != "":
        tail = (tail + " " + a["period"] + " " + a["clock"]).strip()
    tw = c.text_width(tail, "4x5") if tail != "" else 0
    c.text(clip(c, play, "4x5", c.width - 6 - tw - 4), 3, 26, font = "4x5", color = accent)
    if tail != "":
        c.text(tail, c.width - 3, 26, font = "4x5", color = GREY, align = "right")

def draw_message(c, top, bottom, top_color = WHITE):
    c.fill("black")
    header(c, "NFL PLAY ALERTS", "#202020", GREY, "")
    c.text(top, c.width // 2, 13, font = fit(c, top, ["6x8", "5x7", "4x5"], c.width - 6), color = top_color, align = "center")
    c.text(bottom, c.width // 2, 24, font = fit(c, bottom, ["5x7", "4x5"], c.width - 6), color = GREY, align = "center")

def draw_idle(c, v):
    live = v["live"]
    if len(live) > 0:
        c.fill("black")
        title = "NO RECENT TD" if not v["big"] else "NO RECENT PLAYS"
        if v["team"] != "":
            title = v["team"] + ": " + title
        header(c, title, "#102010", LIVE, str(len(live)) + " LIVE")
        y = 12
        for g in live[:2]:
            line = g["away"] + " " + g["away_score"] + "  " + g["home"] + " " + g["home_score"]
            c.text(line, 3, y, font = "5x7", color = WHITE)
            c.text(clean(g["detail"]), c.width - 3, y, font = "4x5", color = GREY, align = "right")
            y = y + 10
        if len(live) > 2:
            c.text("+" + str(len(live) - 2) + " MORE LIVE", 3, 26, font = "4x5", color = DIM)
        return
    if len(v["later"]) > 0:
        g = sorted(v["later"], key = lambda g: g["kick"] if g["kick"] != None else 0)[0]
        who = v["team"] if v["team"] != "" else "NFL"
        draw_message(c, who + ": NO GAME LIVE", "NEXT " + g["matchup"], WHITE)
        return
    if len(v["done"]) > 0:
        draw_message(c, "NO RECENT PLAYS", "GAMES FINAL", GREY)
        return
    if v["team"] != "" and len(v["team_games"]) == 0 and v["any_games"]:
        draw_message(c, v["team"] + " NOT PLAYING", "TODAY", GREY)
        return
    draw_message(c, "NO NFL GAMES", "TODAY", GREY)

def render(c, ctx, page_index):
    v = gather(ctx.inputs.get("team", "ALL TEAMS"), ctx.inputs.get("bigplays", "20"), page_index, ctx.now.unix)
    if v["mode"] == "ERROR":
        draw_message(c, "NO ESPN DATA", "RETRYING SOON", "#FFB81C")
        return
    if v["mode"] == "ALERT":
        draw_alert(c, v["alert"], v["index"], v["count"])
        return
    draw_idle(c, v)

def alerts(c, ctx):
    render(c, ctx, 0)

def more(c, ctx):
    render(c, ctx, 1)

def more2(c, ctx):
    render(c, ctx, 2)
