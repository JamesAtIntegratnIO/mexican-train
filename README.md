# Mexican Train

Real-time online Mexican Train dominoes. Start a table, share the link, play. No
accounts, no database — sessions live in memory and vanish when everyone leaves.

```bash
nix develop      # or: direnv allow
npm install && npm run build && npm start
```

The flake pins Node 24, Terraform and jq; wrangler and esbuild come from
`package-lock.json`. Without Nix, Node 24+ and `npm install` are enough to run
the game locally.

Then open http://localhost:3000, hit **Start a new game**, and send the link to
your friends. They open it on their own phones or laptops and play in real time.

## Deploying

A table is a single piece of live state that several people mutate at once, so
it needs one owner. Durable Objects are how it gets one, and they are the only
thing this ships to.

### Cloudflare Workers + Durable Objects

One Durable Object per table: a DO is a single addressable instance with its own
storage, which is exactly the guarantee a room needs. Sockets use WebSocket
Hibernation, so an idle table costs nothing and the bot clock runs on DO alarms
rather than timers. It fits inside the Workers **free** plan.

Infrastructure is Terraform, run and stored in the homelab Terrakube — see [terraform/README.md](terraform/README.md)
for the one-time setup.

**Analytics Engine has to be switched on for the account first**, at
[dash.cloudflare.com → Workers → Analytics Engine](https://dash.cloudflare.com/?to=/:account/workers/analytics-engine).
It is included on the free plan but off until enabled, and a deploy that binds a
dataset without it fails outright — `wrangler` stops with *"You need to enable
Analytics Engine"* (code 10089) and publishes nothing. `--dry-run` will not warn
you: it never calls the API. If you would rather not enable it, delete the two
`[[analytics_engine_datasets]]` blocks from `wrangler.toml` and everything else
deploys and runs unchanged, counting nothing on this build.

```bash
npm run tf:plan     # bundle the worker, then plan
npm run tf:apply    # bundle, then deploy script + DO + hostname
```

`npm run cf:dev` runs the whole thing locally, Durable Objects included.

### The second host, which is not a deployment

There is another host in this repo and it deploys nowhere. `npm run dev` and
`npm start` run a Node process that holds every table in its own memory; it is
the dev server, and it is what the suites drive over real HTTP and real
WebSockets. Keeping it working is the point — the table logic can then be tested
under plain `node --test` with no Workers runtime anywhere, and
`worker/tsconfig.json` re-checking the shared files under Workers globals only
means something because there is a second host to be independent *of*.

What it is not is somewhere to put the game. Tables live in one process's
memory, so there could only ever be one of it: a second instance would hold
different games and players would land on the wrong one. That is precisely the
constraint a Durable Object removes, each table being its own object.

Just want friends on it for one evening? `npx localtunnel --port 3000` puts the
dev server in front of them, which is the one honest use of it — a tunnel and a
table both stop existing when you shut the laptop.

### Serverless functions won't work

Netlify and Vercel functions can't host this — not because of WebSockets alone,
but because they're stateless and short-lived. A table created in one invocation
wouldn't exist in the next. Durable Objects are the exception: they're serverless
*with* identity and storage.

### Configuration

Most of it is read by both hosts, from `[vars]` in `wrangler.toml` on the
deployed one and from the environment on the other. Both get strings, so
[shared/flags.ts](shared/flags.ts) does the parsing once rather than at each
reader — otherwise `0` could quietly come to mean two different things on the
two builds.

| Variable | Default | Meaning |
| --- | --- | --- |
| `ALLOWED_ORIGINS` | *(same-origin only)* | Comma-separated hosts allowed to call the API and open sockets. Only needed if the front end is served from a different host. |
| `EMPTY_GRACE_MIN` | `15` | Minutes with nobody connected before an unstarted lobby is cleared |
| `EMPTY_GRACE_GAME_MIN` | `720` | The same, for a table with a game in it |
| `MAX_LIFETIME_HOURS` | `24` | Hours from creation before a table is cleared no matter what |
| `CHAT_ENABLED` | `0` | Player-to-player chat. See [Chat](#chat) before turning it on. |
| `LOG_LEVEL` | `info` | `error`, `warn`, `info` or `debug` |

Three more are questions only a process has to answer, so they mean nothing on
Workers: there is no port to bind, no registry above the Durable Objects to hold
a count, and the client's address arrives on `cf-connecting-ip` with the edge
vouching for it. Only the Node host reads these, which makes them a local and
test concern now rather than a production one.

| Variable | Default | Meaning |
| --- | --- | --- |
| `PORT` | `3000` | Listen port |
| `MAX_ROOMS` | `500` | Hard cap on the tables one process will hold at once |
| `TRUST_PROXY` | `0` | Whether to read the client IP out of `x-forwarded-for` at all |

`TRUST_PROXY` is off because the safe default is the one that assumes nothing.
With no proxy in front, anyone can send an `x-forwarded-for` of their choosing
and so pick which rate-limit bucket their requests are charged to, which turns
the throttle into a thing you opt out of; the socket's own address is then the
only honest answer available. Turn it on when a reverse proxy genuinely stands
in front of the process, and the hop that counts is the *last* one — the one the
proxy appended — because everything before it came from the caller.

One thing is not a variable and has to be edited: the `og:image` tag in
[public/index.html](public/index.html) names its host in full, because a link
scraper fetches that image with no page to resolve a relative path against. A
deployment somewhere else changes that one line, or its shared links preview
with somebody else's train.

### Logs

One JSON object per line on stdout, which is all either host writes — on Workers
that goes to the tail `[observability]` enables, and locally it is the terminal
you started the dev server in. Workers Logs bills per line, so the volume is
kept deliberately low: **a table costs one line**, written when it is cleared,
carrying how long it lived, how many people were ever at it, and whether a game
was played and finished. Everything else at `info` is the process starting and
stopping.

```json
{"ts":"…","level":"info","evt":"room_disposed","code":"B2UEJF","why":"empty",
 "scoring":"house","max":12,"foot":1,"ageMin":47,"peakPlayers":4,
 "peakWatchers":1,"humans":3,"bots":1,"rounds":6,"finished":false,"moves":812}
```

`why` is a code (`empty`, `ceiling`, `evicted`), not the sentence the players are shown — a
sentence is the right thing to put on someone's screen and the wrong thing to
group a metric by. The counts are **peaks, not survivors**: a table is cleared
because everyone left, and a lobby seat is removed the moment its player goes,
so anything counted at the end reports an empty room and an abandoned lobby of
six looks identical to a table nobody ever opened.

Errors are never silent, but anything a stranger can trigger on repeat — a
rejected origin, a 429, a flood-closed socket — is collapsed to at most one line
a minute, with the suppressed count attached to the next one. Otherwise the
cheapest way to run up a logging bill would be to attack the server. The same
applies to a fault that recurs, keyed on the error itself so a *different* fault
still reports immediately.

`LOG_LEVEL=debug` adds a line per join and per table created. Useful locally,
expensive in production. Hands, chat text and player names are never logged.

### Usage

The same numbers, somewhere you can add them up without parsing a log. Nothing
here identifies anyone: it is a tally of moments, with no id, no cookie and
nothing that could follow one person between two of them.

Some of it the server cannot see at all. Everyone who lands on the front page
and leaves, or opens a shared link and never says who they are, creates no table
and produces no line anywhere — so the browser reports those few steps itself,
by name, to `POST /api/event?e=NAME`:

| | |
| --- | --- |
| `home` / `link` | the front door was shown / a shared link found its table |
| `made` / `code` | a table was started / joined by typing its code |
| `seat` / `watch` | a shared link was entered, to play or to watch |
| `returned` | a shared link was reopened by someone already known there |

The first two are the denominators; the rest are what people did next. The names
are a closed set — anything else is a 400 — and the route is throttled per IP,
answers 204, stores nothing about the caller and **never writes a log line**,
since otherwise the cheapest way to run up a logging bill would be to click.
Refusals are counted rather than logged. It is same-origin, so the app's own
`connect-src 'self'` already allows it and no CSP is loosened to let telemetry
out. There is no third-party analytics here and adding one would mean opening
that policy up.

**On the Node host** — so, locally — everything counted since boot is at
`GET /api/stats`: tables cleared and why, people who sat down, bots, games
started and finished, rounds, moves, table-minutes, and the funnel above. In
memory like everything else, so a restart is a reset. It is a way to watch what
a soak or an evening of testing did, not a production dashboard.

```json
{"ok":true,"uptime":88400,"rooms":3,
 "counts":{"tables":112,"games":74,"games.finished":31,"players":389,
           "cleared.empty":95,"funnel.home":1204,"funnel.made":118}}
```

**In production** there is nowhere to keep a counter — a Worker has no memory
that outlives a request, and each table is its own Durable Object with no
registry above it — so samples go to **Analytics Engine**, which is written to
rather than logged and so is not billed by the line. It is on the free plan too:
[100,000 data points a day](https://developers.cloudflare.com/analytics/analytics-engine/pricing/),
10,000 read queries, kept for three months — but it has to be
[enabled for the account](https://dash.cloudflare.com/?to=/:account/workers/analytics-engine)
before a deploy that binds a dataset will succeed at all. A table costs one point and a whole
session's funnel costs a handful, so ordinary play is nowhere near that ceiling
— a flood of funnel events is the only realistic way to approach it, which is
why the event route is throttled harder here than it needs to be for its own
sake. Three months is also the horizon of every question you can ask: this is a
"how is it going" store, not an archive.

Two datasets, `mt_tables` (one row per table) and `mt_funnel` — separate partly
so the noisy half can be dropped on its own, by deleting the `FUNNEL` binding,
without losing the table rows. The column layout is in
[worker/analytics.ts](worker/analytics.ts) and is the query contract, since
Analytics Engine has columns by position and not by name. Query it over the
[SQL API](https://developers.cloudflare.com/analytics/analytics-engine/sql-api/):

These go in the **Query** tab, not the filter box on a dataset's own tab — that
one takes a bare condition like `index1 = 'home'`, and a full statement pasted
into it fails on the first keyword it cannot use in an expression.

```sql
SELECT index1, sum(_sample_interval)
FROM mt_funnel
WHERE timestamp > NOW() - INTERVAL '7' DAY
GROUP BY index1
```

That is the whole funnel in one result: how many landed, how many started a
table, how many opened a shared link and how many of those sat down. The
drop-off is the arithmetic between them.

```sql
SELECT toDate(timestamp) AS day_utc,
       sum(_sample_interval) AS n_tables,
       sum(_sample_interval * double3) AS n_people,
       sumIf(_sample_interval, double6 > 0) AS n_games,
       sumIf(_sample_interval, double7 = 1) AS n_finished
FROM mt_tables
WHERE timestamp > NOW() - INTERVAL '30' DAY
GROUP BY day_utc
ORDER BY day_utc
```

Tables cleared, people seated, how many dealt a round, how many finished —
though **`mt_tables` lags, by design**. A table's row is written when it is
cleared, and a table with a game in it is held for 12 hours after the last
person leaves, so tonight's games arrive in tomorrow's data. An empty result
after an evening of play is the sweeper waiting, not a fault. `mt_funnel` is
the live half: those rows land as they happen.

**`GROUP BY` takes column names and nothing else.** Grouping by a computed
expression is a 422 — *"in the GROUP BY clause you may only provide column
names"* — so anything computed has to be aliased in the `SELECT` list and
grouped by that alias, as `day_utc` is here. The funnel query above needs no
alias because `index1` is already a column.

And a query that runs is not yet a query that is right — see sampling, below.

`_sample_interval` is not decoration. Past a certain rate Analytics Engine keeps
one stored row to stand for several real ones, and that column says how many —
so a count is `sum(_sample_interval)` rather than `count()`, a total is
`sum(_sample_interval * doubleN)`, and an average has to weight both halves.
Sampling picks on busy index values, so `mt_funnel` will reach it first and
`home` will be the value within it.

Or let the script do it:

```bash
npm run usage                  # the last 30 days
npm run usage -- --days 7
npm run usage -- --html usage.html
```

It runs both queries and reports what they mean rather than what they say — how
many arrived and left without playing, how many shared links turned into someone
at the table, what share of tables ever dealt a round and what share of those
finished. `--html` writes a self-contained page with the same numbers.

It needs an API token with **Account | Account Analytics | Read**, which is *not*
a permission a deploy token carries, so this is usually a second token. It goes
in `.env.local` — gitignored, and direnv already loads it:

```bash
export ANALYTICS_TOKEN="..."
export CLOUDFLARE_ACCOUNT_ID="..."     # or leave it in terraform/terraform.tfvars
```

There is deliberately no dashboard route on the Worker. One would mean keeping a
token that reads the whole account's analytics inside a game that has no
accounts, and hanging an admin surface off it; a script you run when you want
the numbers costs nothing and risks nothing.

Both datasets are optional bindings: delete the two
`[[analytics_engine_datasets]]` blocks from `wrangler.toml` and the app deploys
and runs exactly as before, counting nothing.

### What a deploy reaches

The shell is never cached and the files it names are cached for an hour, which
between them used to mean a deploy took up to an hour to reach anyone who had
played recently — and reached them *badly*, pairing the new `app.js` with the
previous stylesheet. So the Worker stamps the deployed version onto the shell's
own `href`/`src` URLs on the way out (`stampAssets` in
[worker/index.ts](worker/index.ts)): a new deploy is a new URL, and within one
the URLs are stable so the hour still does its job. The stamped shell drops its
`etag` and `last-modified`, because a validator that outlives the stamp is the
same bug wearing a different hat. Nothing is stamped when there is no version
binding to stamp with — an hour stale beats a shell that doesn't load.

The Node host serves every asset `no-cache` and never had the problem, so it is
unchanged; it matches on path, so a stamped URL resolves there too.

### Chat

**Off, and not deployed.** The code is still here, behind `CHAT_ENABLED`, and
both sides of the flag are tested — but the shipped build has no chat in it.

The reasoning isn't about players being rude to each other; a table is eight
people who arrived by invitation, and that problem is small and self-policing.
It's that the properties which make this a nice card game — anyone can mint a
table in one click, no account, nothing logged, gone within the hour, reachable
only by a link — are also the exact properties of a disposable private channel.
Someone can set one up to talk, not to play, and there is nothing on this side
of the wire that would ever know. Moderation tools don't help with that: they
address who says what at a table, not what the table is being used for.

So the feature is gone rather than governed. Turning it back on means accepting
that you are hosting anonymous ephemeral chat rooms with a domino game attached,
which is a different service with different obligations.

The refusal lives in `Room.chatFrom()` — the only door into the table for a
chat line — rather than in the client or the socket layer, so a hand-written
message gets the same answer the missing button does. The flag is read from the
environment on every wake and never persisted, so a table minted while chat was
on goes silent as soon as the deploy that turned it off reaches it.

What remains is the table's own notices — *Ana joined*, *Kit is now played by a
bot* — which the server writes and nobody can put words into. They appear under
the activity tab.

### Session lifetime

People play this around work and dinner and bedtime, so a table has to survive
somebody's evening getting away from them — without turning into something that
sits on a server for days. How long one is held depends on what is in it:

| What's at the table | Held for |
| --- | --- |
| Nobody, no game started | 15 min (`EMPTY_GRACE_MIN`) |
| Nobody, game in progress | 12 hours (`EMPTY_GRACE_GAME_MIN`) |
| Anyone at all | until the ceiling |
| — anything, regardless — | 24 hours from creation (`MAX_LIFETIME_HOURS`) |

An unstarted lobby is a click to recreate. A game five rounds in holds hands
nobody can reconstruct, so it is held long enough to sleep on. The ceiling is
the only bound nothing can extend, and it is what keeps "nothing is kept" true.

**There is no idle rule.** A table with people sitting at it is not idle just
because nobody has moved — that is what waiting for someone looks like — and the
old 30-minute `IDLE_MIN` cleared lobbies out from under people who were still in
them. That variable is retired; the ceiling does the job it was really there for
(stopping a forgotten tab from holding a table open for ever).

**The bot clock stops when the last person leaves.** Every seat reads as absent
once everyone has gone, so bots used to take the table over and play the game
out — holding the table open would have been pointless if you came back to a
finished game. Nothing moves on an empty table.

**Nobody's hand is played for them.** Somebody who drops mid-turn is waited on
for as long as it takes, and the table says who it's waiting for. A socket goes
down for reasons that say nothing at all about the player — a locked phone, a
lift, a tab the browser decided to suspend — and none of those are separable
here from someone who has walked off, so a timer cannot tell them apart either.
It used to try: a bot took the seat over after 90 seconds, which meant sitting
and watching your own hand be played on a bad connection, and that is the one
thing at this table nobody can undo. Deciding that somebody isn't coming back is
now a decision a person makes. The host gets the seat on the turn that is stuck,
and in the players list before the table gets that far, and can hand it either
to a bot — which only stands in, and gives the seat straight back the moment its
player returns — or to somebody who is watching, who takes it over for good.

A seat is the unit, not the player: the hand, the train and the score belong to
it, and only who is sitting in it changes. Handing it to a spectator moves the
seat's identity across with them, which is what stops the player who left from
walking back into a seat somebody else is now playing — their browser's saved
claim is nobody's, so they are turned away like any latecomer and offered the
door again, where mid-game the only way in is to watch.

Getting back in is a seat token in `localStorage`, so tables you still hold a
seat at are listed on the front page — a game held overnight is no use if the
link is buried in a group chat.

In production, holding a game costs essentially nothing: the Durable Object
hibernates, the state is a few KB, and the alarm just fires later. The Node host
keeps every table in resident memory instead, so there `MAX_ROOMS` is the real
constraint — when it's reached, the oldest empty lobby is dropped to make room,
and abandoned *games* are never dropped for this, because turning someone away
beats deleting the evening they were coming back to. That used to be the
constraint a deployment ran under; it is now a property of the dev server, and
of the eviction the suites exercise.

## Security

The server is authoritative: it validates every move, and clients only ever
receive their own hand. Spectators get the public view with no hand at all.

What's in place:

- **Room codes** are 6 characters from crypto-random bytes (≈1.07 billion), so
  the code space isn't worth sweeping for live games.
- **Rate limiting** per IP on table creation and lookup, plus a per-socket
  message budget and an 8 KB frame cap.
- **Origin checks** on both the API and the WebSocket upgrade, rejected before
  the handshake.
- **Security headers** including a CSP with no `unsafe-eval` and no external
  origins. `style-src` allows inline attributes because tile colours ride on
  them.
- **A bound on how many tables can be minted.** In production that is the
  throttle on creation, since each table is its own Durable Object and there is
  no shared pool to exhaust; on the Node host, where they all sit in one
  process, it is `MAX_ROOMS` as well.

Worth knowing: there are no accounts. Anyone holding a table's link can join it
or watch it, and seat identity is a random token in `localStorage`. That's
deliberate for a game you share by pasting a link, but don't treat a table as
private in any stronger sense. A client IP is used only for throttling and never
for authorisation, and where it comes from depends on who is vouching for it: in
production, `cf-connecting-ip` from the edge, and on the Node host the socket's
own address unless `TRUST_PROXY` says a reverse proxy is in front.

## Rules

Two games share one engine. Everything below the line is chosen by the host in
the lobby, starting with which of the two you are playing.

**Always on, in both games**

- 13 rounds for a double-12 set, counting the engine down from 12 to blank.
- Everything is dealt, engine included. Whoever holds the round's double lays it
  and leads. If nobody was dealt it, *everybody* draws one tile at the same time
  — keeping what they draw — over and over until it turns up. Simultaneously and
  not in turn: drawing round the table gives the lead seat more chances at the
  double and leaves the table holding uneven hands before a tile has been
  played. The boneyard will not sit on it for longer
  than three to six times round the table, drawn fresh each round. Buried deeper
  than that, the double is floated up into that window: at two players on a
  double-12 set it otherwise sits about thirty draws down, which is a quarter of
  an hour of taking turns to flip a tile over before anything happens. It is a
  ceiling and not a target — a double near the top is left where the shuffle put
  it, so a round can still open on the very first draw.
- One tile per turn — laying a double does not earn you a second play.
- You draw only when nothing in your hand plays anywhere. If the drawn tile
  plays, you must play it.
- A round ends when someone plays their last tile, or everyone is blocked with an
  empty boneyard. Lowest total after the final round wins.
- Anyone down to one tile is called out automatically — the digital version of
  tapping the table.

**Mexican Train**

- Your first tile must start your own train off the engine.
- After that: one tile per turn, on your own train, the Mexican Train, or any
  train whose marker is up.
- The Mexican Train is communal and open from the start.

**Chicken Foot**

- The engine goes in the middle and wants **a ring of tiles around it** before
  anything else can happen. Until it is ringed, the only legal play on the table
  is another tile matching it, and those tiles become the board's live ends. Six
  is the common rule and four is the short version; groups play both, so the
  host picks. Six is also the ceiling: a ring is built from tiles bearing the
  engine's own value and the smallest set offered has exactly six of them, so
  asking for more would open a hub that could never fill.
- After that: one tile per turn, on any open end. There are no trains of your
  own and no markers — the board belongs to everybody, all the time.
- Every double must be footed by three tiles, and because there is only one
  board that freeze stops the whole table rather than one player's train.
- Deals by the published double-9 table — 21 tiles at two players, 14 at three,
  11, 8, 7, 6, and 5 at eight. It looks arbitrary because it is holding
  something else steady: the yard keeps eleven to fifteen tiles whatever the
  table size. That depth is the game rather than a detail, since a double stops
  the board until three toes land and the yard is where a toe comes from when
  nobody holds one. The other two sets have no published table and are dealt to
  the same yard depth.
- Rounds end blocked far more often than in Mexican Train — around a third of
  them at four to six players, against almost never. That is the game, not a
  fault: a blocked round still scores, and the tension of a board that might
  seize up is most of the point. Mexican Train gives every player a train of
  their own to escape onto; Chicken Foot deliberately does not.

**Host options**

| Setting | Choices |
| --- | --- |
| Game | Mexican Train · Chicken Foot |
| Set | double-12 (13 rounds, up to 8 players), double-9, double-6 |
| Ring | four · six (Chicken Foot only — tiles round the opening double) |
| Doubles | cover once · 2 tiles + fork · 3 tiles + fork (Mexican Train only — Chicken Foot fixes it at 3) |
| Scoring | house · official · just pips |

*Doubles are never an obligation.* A double is simply the open end of its branch:
match it if you want to carry that branch on, or ignore it and play somewhere
else entirely. Nobody is ever forced onto a double — yours or anyone's. You draw
only when you have no legal play anywhere on the table.

With a foot of 2 or 3, a double becomes a branch point that takes that many tiles,
and **until every toe is down that whole train is frozen** — none of its branches
can grow, not the toes already laid and not ones that forked off an earlier double.
Once the foot fills, the branch forks into that many live ends.

In Mexican Train the freeze is per-train, not table-wide: every other train carries
on as normal, and you are never forced to feed a foot instead of playing somewhere
else. Put your marker up and opponents get every one of your branches. In Chicken
Foot there is only one train, so the same per-train freeze *is* a whole-board
freeze — which is the rule, and is why the two games share the mechanism rather
than each having one.

*Scoring.* House: blank halves are worth 0, but getting caught with the 0|0 costs
50. Official: every blank half is 25, the 0|0 is 50. Just pips: straight dot
count.

*A marker is raised for you and lowered by you, and only once you have earned
it.* Being unable to play raises it — that is what it is for — and it comes back
down only after you have put a tile somewhere. A turn that ended in a draw and a
shrug leaves your train open, because a marker you could take straight off again
would cost nothing, and the cost is the point: the table gets a lap at your
train.

*When* it comes down is entirely yours, though, turn or no turn. Nothing lowers
it automatically, and playing a tile ends your turn on the spot, so a marker you
could only move on your own turn would have to stay up for a full lap after the
play that should have brought it down.

## Notes

- **Joining.** Opening a table's link asks who you are, then offers a seat or a
  spectator slot. Once a game is under way the seat option disappears and only
  watching is left.
- **Spectators** see the table and the activity log, but never anyone's hand —
  the server sends them the public view and rejects every game action. They have
  to give a name, and the table lists who's watching. Someone who turned up too
  late to be dealt in isn't stuck there: the host can give them any seat nobody
  is sitting in — a bot's, or one whose player has dropped — and they inherit
  the hand it holds.
- **Leaving by accident.** On a phone the back swipe is a thumb's width from
  every other gesture, so a table with a game in it keeps a spare history entry
  behind it: the swipe spends that instead of the table, and you get asked
  whether you meant it. A real entry rather than a `beforeunload` handler,
  because a table opened from a shared link has somebody else's site behind it,
  and going back there would take the page down before it could ask. Swiping
  again while the card is up is an answer, not a repeat of the question. A lobby
  is never guarded — backing out of one costs nothing, and asking would only be
  in the way.
- **Rejoining.** Your seat is remembered in `localStorage`, so a refresh or a
  dropped phone puts you back in the same game — and so does coming back
  tomorrow, since the front page lists the tables you still hold a seat at.
  While the socket is down a banner says so, because everything on screen is
  stale until it comes back. Leaving the table takes its socket with it, and
  coming back opens exactly one: two racing each other is what used to leave a
  returning player watching that banner until they reloaded. A tab that was
  hidden, or a page pulled back out of the browser's back/forward cache, asks
  again the moment it is on screen rather than at the end of a backoff that was
  frozen along with it — and a socket that claims to be open after all that is
  made to prove it before it is believed.
- **Bots** fill empty seats, and never take an occupied one. Someone who drops
  mid-turn is waited on for as long as it takes — the table says who it's
  waiting for, and if they aren't coming back the host hands the seat over,
  to a bot or to somebody watching, rather than a clock doing it for them. A
  bot gives the seat back when its player returns. On an empty table nothing
  moves at all: see [Session lifetime](#session-lifetime).
- **Bot temperament.** Every bot rolls a hidden disposition from obliging to
  ruthless. A ruthless one will drop a double on your open train to freeze it —
  especially when you're close to going out — while an obliging one will feed
  your foot to set you free again. It's random, nobody can set it, and it's only
  revealed on the final scoreboard.
- **Playing a tile.** Tap one and the branches it will go on light up; tap one
  of those to lay it. Or pick the tile up and carry it there — the same branches
  light up, and once the tile is over one it turns to lie the way it will land,
  matching end first. Let go anywhere else and the tile stays picked, so a carry
  that missed can still be finished with a tap. On a phone the hand still scrolls
  sideways under a finger; it is the lift *out* of it that carries a tile, and
  holding one near the top or bottom of the board scrolls the lanes past it.
- **Arranging your hand.** *Arrange* turns the hand into grab handles: drag a
  tile to reorder it, tap one to turn it around so a planned run reads left to
  right, and drop in *dividers* — half a tile wide — to keep the runs you are
  planning for each branch apart. Tap a divider to take it out; *Reset* puts
  everything back to the dealt order. While you are arranging, a hand too wide
  for the screen wraps into rows rather than scrolling sideways, so all of it is
  in reach of a thumb at once — sliding a stack of a dozen dominoes back and
  forth to find one is no way to sort them. It goes back to a single row the
  moment you are done, because during play the board is what wants the space; a
  hand big enough to outgrow even the rows scrolls, and a tile held at the top or
  bottom edge winds it along. It's a view of your own hand, so it works on
  anybody's turn and never leaves your browser — but it does outlive the page
  now, so a reload, or the back swipe that is far too easy to catch on a phone,
  no longer costs you the sorting you did.
- **Stacking a set you have finished with.** A hand you have been arranging for
  a while runs out of room long before the tiles run out. The ⊟ handle at the
  end of a set folds it into a pile: the tile that goes down first lies on top
  and the rest fan out to its right underneath, each keeping the sliver its
  numbers move onto, so the run still reads in the order you built it in about
  half the width. Stack the sets you are done with and leave the rest open —
  it's per set, never all or nothing. A pile is one thing: it drags around as a
  set, taking a divider either side of it wherever it lands, and a tap on it (or
  on its ⊞ handle, which works outside arrange mode too) opens it up again. Drag
  a tile onto a pile and it goes into the run at the gap you drop it on, so a set
  can be added to without opening it first, and the tiles underneath keep their
  slivers, so you can play straight out of a stack too.
- **Per-player display.** Tile size (a zoom slider — pips fall back to numerals
  once tiles get too small to read), numerals vs. pips, and sound on/off. All
  local preferences, so everyone at the table sets their own.
- Rooms are swept once everyone has been gone a while — 15 minutes for a lobby
  that never started, 12 hours for a table with a game in it. See
  [Session lifetime](#session-lifetime).

## Layout

```
shared/
  protocol.ts   the wire contract — every shape that crosses the socket,
                checked against all three build targets
  flags.ts      deployment flags, parsed the same way on both hosts
server/
  game.ts       rules engine — pure state and transitions, no I/O
  bots.ts       bot move selection and temperament
  room-core.ts  the table: lobby, membership, bot driver — knows nothing about
                sockets or timers, and is shared by both hosts
  dispatch.ts   what a client message means — shared, so the two can't drift
  log.ts        structured logs, shared by both hosts
  metrics.ts    usage counters and the sink each host plugs into
  rooms.ts      Node transport: in-memory registry, real sockets, setTimeout
  index.ts      Node host: composes the two halves, owns the process.
                The dev server and what the suites drive; deployed nowhere
  http.ts         the JSON API and the static files
  sockets.ts      the upgrade gate and a socket's lifetime
  security.ts   rate limiting, origin checks, security headers
worker/
  index.ts      Cloudflare Worker: assets, /api, socket routing — what ships
  room.ts       the Durable Object — one per table, alarms + hibernation
  env.ts        the bindings, as declared in wrangler.toml
  analytics.ts  the Analytics Engine sink, and the column layout it writes
client/                                    bundled to public/app.js
  app.ts       entry — page-level wiring, then go
  dom.ts         escaping, $, toasts, the modal        ─┐ leaves: import
  state.ts       everything the client remembers        │ nothing of ours
  sound.ts       the table noises                      ─┘
  tiles.ts       how a domino and a player are drawn
  net.ts         the socket and the reconnect ladder
  seats.ts       the tables this browser still holds a seat at
  actions.ts     committing a tile
  lift.ts        carrying a tile from your hand to a branch
  lanes.ts       the board — one lane per train, one rail per branch
  modals.ts      rules, scoreboard, end of round
  lobby.ts       the pre-game table and its settings
  hand.ts        your hand: drawing, arranging, tapping
  turnbar.ts     what the table is waiting for
  panel.ts       scores and activity
  table.ts       the shell around all of it
  session.ts     what a fresh snapshot means
  entry.ts       the front door and the shared-link gate
  track.ts       the funnel: the few steps that never reach a socket
public/
  index.html app shell, and the tags a shared link previews with
  styles.css
  og.png     the link-preview card — drawn by scripts/og-image.ts
  app.js     built from client/ — not checked in, never edit it
test/
  server.test.ts          the Node transport, over real HTTP and sockets
  durable-object.test.ts  the Cloudflare transport, against a fake runtime
  resilience.test.ts      what a crash costs, in real processes
  lifetime.test.ts        how long a table is held, and who the clock runs for
  log.test.ts             log levels, throttling, the table lifecycle line
  metrics.test.ts         that the usage numbers are true, peaks especially
  usage.test.ts           the arithmetic the usage report does on them
scripts/
  soak.ts     plays thousands of games and asserts the rules hold
  usage.ts    reads the Analytics Engine datasets back and reports them
  og-image.ts rasterises the locomotive into public/og.png (`npm run og`)
```

## Tests

```bash
npm run dev       # tsx runs the sources, reloads on save — no build
npm run dev:client # rebuild the client bundle on save, in a second terminal
npm run build     # tsc -> dist/, esbuild -> public/app.js
npm test          # builds, then the suites above, then the soak
npm run types     # all three projects, no emit
npm run lint      # the complexity gate
npm run soak -- 5 # more games per rule combination
npm run check     # everything, plus a wrangler dry run over the Worker config
```

The suites run against `dist/`, not the sources — compiled first, so what they
drive is what the compiler accepted rather than the sources sitting beside it.
Nearly all of what they cover is the half both hosts share, which is the half
that ships.

## TypeScript

Three projects, because this repo targets three runtimes and they do not share
globals:

| project | runtime | emits |
|---|---|---|
| `tsconfig.json` | Node | `dist/` — the dev server, and what the suites run against |
| `client/tsconfig.json` | the browser | nothing; esbuild bundles it |
| `worker/tsconfig.json` | Workers | nothing; wrangler bundles it |

Splitting them is what stops `process.env` reaching browser code and `document`
reaching the server. The Worker project re-checks the files `worker/` imports
from `server/` under Workers globals, which mechanically enforces the claim
`room-core.ts` makes about knowing nothing of its host.

Everything is compiled rather than run from source. Node can execute `.ts`
directly now by stripping types, but stripping only handles erasable syntax — an
`enum` added a year from now would be a runtime failure in production rather
than a compile error — and the browser needed a build step regardless.

`shared/protocol.ts` is the contract the two ends previously only implied. It
compiles to nothing and ships nothing.

Locally, `npm run dev` skips the build entirely — tsx runs the TypeScript
sources on Node and reloads on save. It does not type-check, so `npm run types`
is still the thing that says whether the code is sound.

Deliberately still Node rather than bun: the suites assert on signal handling
and the fault breaker, and the socket upgrade writes raw HTTP bytes before the
handshake. Those are exactly the places runtimes differ, and a bug that only
appears in production is the one thing this layout is arranged to avoid.

## The complexity gate

`npm run lint` is not a style checker and not a bug finder — there is no
formatter here and no `recommended` rule set. It asks one question, in four
ways, because no single metric catches everything: cyclomatic complexity ≤ 10,
nesting ≤ 4, statements per function ≤ 25, and lines per function ≤ 60. A flat
90-line function scores fine on complexity; a tight 6-line one can still be
nested five deep.

The numbers were picked against a census of this codebase rather than out of the
air — the median function scores 2 and the 90th percentile scores 7 — so passing
is the normal state and a failure means something actually grew. Complexity uses
ESLint's `modified` variant, which scores a `switch` as one branch: a flat
dispatch switch is the most readable form of multi-way dispatch, and the only
way to satisfy the classic count is to turn it into a lookup table, which serves
the metric rather than the reader. Tests keep the complexity and nesting limits
but not the length ones — a long list of assertions is a legitimate shape for a
test. It runs in CI ahead of the suites, and again before a deploy.

No test framework and no test dependencies — `node --test` and the one runtime
dependency the app already has. The suites run the real entrypoint as a child
process rather than importing it, because half of what they check (signal
handling, the fault floor, the bound port) only exists at the process level.

The Cloudflare build gets the same scrutiny as the Node one against a stand-in
for the Durable Object runtime — storage that persists, sockets that carry an
attachment across hibernation, and a counter on writes, so "a heartbeat must not
cost a storage write" is a test rather than a hope. It is the build that serves
players and the one no local tool otherwise exercises.

`scripts/soak.mjs` is the rules engine's own harness: it plays every combination
of set size, foot rule, scoring mode and table size, asserting after every turn
that nothing illegal was offered, that no tile exists twice, and that the pigeon
foot binds its own branch and no other. It fails if a run never exercises that
last case, so a green run can't be vacuous.

### CI

`ci.yml` runs on every pull request: tests, the soak, and a `wrangler --dry-run`
that validates the Worker bundle and its bindings without deploying. `deploy.yml`
repeats the tests before shipping, because `main` can be pushed to directly.

### If a deploy goes wrong

The health check in `deploy.yml` fails the job but does not revert — Workers keeps
serving the last good version until told otherwise. To go back:

```bash
npx wrangler deployments list   # find the previous version id
npx wrangler rollback [<version-id>]
```

`/api/health` reports the deployed version id, so you can confirm which build is
answering. A rollback takes the tables with it either way — sessions are in
memory, and there is nothing to migrate.

---

`game.js` has no dependencies and no side effects, so it can be driven headlessly
to explore rule changes by hand:

```bash
node -e "import('./server/game.js').then(async ({Game}) => {
  const {chooseMove} = await import('./server/bots.js');
  const g = new Game({players:[{id:'a',name:'A'},{id:'b',name:'B'}], max:12, foot:3});
  while (g.status !== 'gameOver') {
    if (g.status === 'roundOver') { g.startRound(); continue; }
    const id = g.current.id, mv = chooseMove(g, id);
    if (mv.type === 'play') g.play(id, mv.tile, mv.train, mv.seg);
    else if (mv.type === 'draw') g.draw(id); else { g.marker(id, true); g.pass(id); }
  }
  console.log(g.players.map(p => p.name + ': ' + p.score).join('  '));
})"
```

## Licence

[PolyForm Noncommercial 1.0.0](LICENSE) — Copyright (c) 2026 James D.

Play it, self-host it, fork it, change it: all fine for any **noncommercial**
purpose, which explicitly covers private entertainment, hobby projects and
study. Charities, schools and public institutions are covered too.

What it does not permit is commercial use. You may not run it as a paid or
revenue-generating service, or fold it into a commercial product, without
written permission. If you want to do something commercial with it, ask.

If you redistribute any part of it, you must pass on this licence and the
`Required Notice` line at the top of it.
