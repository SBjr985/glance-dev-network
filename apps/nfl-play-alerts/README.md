# NFL Play Alerts

A 128x32 Glance LED app. It shows recent NFL touchdowns
and big plays from ESPN's public play-by-play, across every game or for one
team. It shows only public NFL information: no accounts, no API keys, no
personal data.

## What an alert shows

Every alert shows:

- the team that made the play, with its nickname
- the player (full name on touchdowns, ESPN's abbreviated name on big plays)
- yards and play type (PASS, RUSH, INT RET, FUM RET, KICK RET, PUNT RET, BLK PUNT, BLK FG, INTERCEPTION, FUMBLE LOST, MUFFED PUNT)
- the matchup (for example `SF @ KC`)
- the score after the play (away-home, same order as the matchup), quarter and game clock
- how long ago the play happened, and its place in the list when several are recent (for example `2/5`)

Touchdowns use a red header with gold text. Big plays use a blue header.
Turnovers use an orange header.

## Which alert each page shows

Recent alerts are ordered newest first. A touchdown sorts ahead of a big play
only when both carry the same wall-clock second, so an older touchdown never
moves ahead of a newer play.

When 7 or fewer games are live or just finished, every page sees every game:

- **Page 1** always shows the newest recent alert.
- **Pages 2 and 3** show the 2nd and 3rd newest.
- When more than 3 alerts are recent, page 3 steps through the 3rd newest and
  the older ones, one step per redraw (every 2 minutes), so every older alert
  gets shown across redraws. With 3 or fewer, nothing rotates.

When more than 7 games are live or just finished, the pages split the games
into groups of 7 (see below), and each page shows the newest recent alert in
its own group.

## Settings

| Setting | Choices | Default |
| --- | --- | --- |
| Team | ALL TEAMS plus the 32 NFL teams | ALL TEAMS |
| Big plays | OFF, 20, 30 | 20 |

With a team picked, only plays from that team's games are shown, by either
side.

## How plays are detected

- **Touchdowns** are the entries in `scoringPlays` whose `scoringType.name`
  is `touchdown`. That covers passing, rushing, interception-return,
  fumble-return, kickoff-return, punt-return, blocked-punt and
  blocked-field-goal return touchdowns. Touchdowns nullified by penalty or
  reversed on review never appear in `scoringPlays`, so they are not shown.
  The player, yards and type come from the scoring text. The matching drive
  play (same `id`) supplies the wall-clock time.
- **Big plays** come from the drive plays:
  - pass completions and runs of at least the chosen yards
  - punt returns of at least the chosen yards
  - kickoff returns of at least the chosen yards plus 20 (40 at the default),
    because ordinary kickoff returns are often 20-30 yards
  - interceptions, fumbles lost to the other team, muffed punts recovered by
    the other team, and blocked punts or field goals, whatever the yardage
- A touchdown is never also shown as a big play. Plays nullified by penalty
  or reversed are skipped.
- **Recent** means the play's ESPN `wallclock` is within the last 15 minutes.
  With a redraw every 2 minutes, a 15-minute window gives each play about
  seven redraws.

## Refresh and request limits

`refresh: 120` (2 minutes). Glance's rules:

- 60 s is the minimum, and apps that refresh every 60-119 s may not fetch live data.
- Apps that refresh every 120-299 s may fetch live data, but only with
  pick-list settings, at most 100 setting combinations and at most 3 pages.

These two dropdowns allow 33 x 3 = 99 combinations, and the app has 3 pages,
so 120 s is allowed. `http.get` responses are cached for 60 seconds
(`ttl_seconds`).

An app may make at most 8 uncached `http.get` calls per render. Each render
reads the scoreboard once, then up to 7 game summaries. Only games that are
live, or finished and kicked off within the last 6 hours, are checked. When
more than 7 such games exist (common late on a Sunday afternoon, when the
early games have just finished and the late games are on), page 1 checks
games 1-7, page 2 checks games 8-14 and page 3 checks the rest.

The panel redraws every 2 minutes and shows this app only on its turn in the
rotation, so an alert can still appear a couple of minutes after the play.

## Data

- `https://site.api.espn.com/apis/site/v2/sports/football/nfl/scoreboard`
- `https://site.api.espn.com/apis/site/v2/sports/football/nfl/summary?event=<id>`
  (fields used: `scoringPlays`, `drives.previous[].plays`, `drives.current[].plays`, `header.competitions[].competitors`)

## Preview locally

```bash
gdn check .
gdn validate .
gdn render . --out preview.png
gdn render . --page 2 --out preview_p2.png
```
