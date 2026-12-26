# Safari, measured

Measured by `scripts/probe-safari.mjs` on macOS 26.6. Re-run on a granted machine after
`packages/safari` was built; the numbers below are from that second run (7,814 history items,
76 open tabs). The schema fingerprint was unchanged between runs, so the DDL is stable.
Regenerate on each new macOS release. Output is redacted harder than any other surface: **no URLs,
no page titles, no domains**. A single URL can name a person, an employer and a medical condition, so
tab URLs are masked to a shape (`https://<host:25>/<1 segments>`) before they can reach the report.

**Conclusion: two lanes that are not fallbacks for each other.** Every other surface has two routes
to the same data, and the choice is about speed. Safari's lanes see almost disjoint things — Apple
Events sees only what is open right now, the file lane sees everything except that. An ungranted
Safari server is not a slower Safari server; it is a different and much smaller one.

## The files

| File              | Size      | Notes                                                |
| ----------------- | --------- | ---------------------------------------------------- |
| `History.db`      | 6,615,040 | 16 objects, 9 tables, fingerprint `1d20bcd2b9a5`     |
| `Bookmarks.plist` | 880,559   | binary plist — holds the Reading List                |
| `Downloads.plist` | 9,431     | unexamined — this server reports it, never parses it |
| `CloudTabs.db`    | absent    | not present on this machine                          |

All under `~/Library/Safari/`, all EPERM without Full Disk Access. Opened `mode=ro` in 0 ms.

## The file lane is cheap

|                        |                        |
| ---------------------- | ---------------------- |
| History items          | 7,814                  |
| History visits         | 19,384                 |
| `LIKE` search on url   | **16 ms** — 7,424 hits |
| `LIKE` search on title | **4 ms** — 14,833 hits |

There is no index-vs-Apple-Events tradeoff to litigate here, because there is nothing to trade: the
store is small, the queries are milliseconds, and Apple Events cannot answer them at any price.

## The Reading List is not a database

It lives inside `Bookmarks.plist` as a folder whose `Title` is the literal `com.apple.ReadingList`.
Entries carry a `ReadingList` dictionary with `DateAdded` and, once opened, `DateLastViewed` — that
last field is the entire unread/read distinction, and the reason a Reading List tool is worth having.
A server that goes looking for a `.db` will not find any of it.

**Reading it is harder than it looks.** The obvious approach fails outright:

```
$ plutil -convert json -o - ~/Library/Safari/Bookmarks.plist
~/Library/Safari/Bookmarks.plist: Invalid object in plist for JSON format
```

Reading List entries carry `NSData` preview images, and JSON has no representation for it, so the
whole conversion aborts — not just the offending key. Converting to XML and pattern-matching it can
count fixed literals but cannot track nesting, and nesting is the entire question: _which_ leaves sit
under the Reading List folder.

The probe reads the plist as an `NSDictionary` through the osascript boundary already in use for
everything else, walking it with `objectForKey`/`objectAtIndex`. The data keys are simply never
touched, so their unrepresentability stops mattering. `osascript` inherits Full Disk Access from
whatever launched it, exactly as the rest of the file lane does.

## Only 55.3% of open tabs resolve to a history row

> **Superseded. The rate is not "about half" — it is unbounded below.** A third run, measured
> 2026-08-30 on macOS 26.6 against the shipped 1.4.0 build with the variant ladder in place, matched
> **5 of 60 open tabs — 8.3%**, all of them exact. The ladder's extra rungs fired **zero** times.
> See "Why the match rate collapsed" below; the table in this section is the first run and is kept
> because the two together are the finding.

Safari offers no opaque id shared between the lanes. **The only join key is the URL itself**, which
makes the join trivially available and trivially lossy:

| Of 76 open tabs           |        |
| ------------------------- | ------ |
| Exact URL match           | 19     |
| Match after stripping `?` | 23     |
| **Unmatched**             | **34** |

A tool that enriches a live tab with its history — visit count, last visited, title — **must treat a
miss as normal rather than as an error**. Redirects, session parameters and pages never committed to
history all produce a tab whose URL is simply not there. The URL column is `history_items.url`,
confirmed by scanning every TEXT column.

**The query-string fallback is the larger half of this working.** Stripping `?` takes the match rate
from 19 to 42 out of 76 — it more than doubles it. The first run, over 28 tabs, made it look like a
5-of-17 tidy-up; at 76 tabs it is 23 of 42. `packages/safari` applies it on every lookup, and this
is the measurement that justifies the second round trip.

Both runs agree on the shape and disagree on the rate: 60.7% over 28 tabs, 55.3% over 76. Neither is
"the" number, which is the useful finding — a tool description should treat any particular figure as
a sample.

## Why the match rate collapsed to 8.3%

The third run is not a worse sample of the same distribution. It is a different failure, and it says
the join was built facing the wrong way.

| Of 61 open tabs, 1 window |       |
| ------------------------- | ----- |
| Exact URL match           | 5     |
| Normalized (any rung)     | **0** |
| Query-stripped            | **0** |
| Unmatched                 | 56    |

**The ladder is one-directional, and reality points the other way.** Every rung in `match.ts` takes
cruft OFF the tab's URL and looks for a bare row in history. The measured tab set is the inverse: the
tab holds the CANONICAL url and history holds the cruft. Open tab
`https://eu.qidi3d.com/products/plus5`; history has that path three times and never bare —
`?variant=45906184536147`, `?variant=45906184503379`, and a 300-character `?cs_link_idx=…utm_source=…`
campaign URL. Nothing the ladder can generate from the tab reaches any of them, because the ladder
can only remove and this gap requires adding.

That also explains why the first two runs looked healthy: their tabs were the ones carrying session
and tracking parameters, which is exactly the direction the `?`-strip fallback was built for. It was
never a general normaliser, and 55.3% was measuring how often the cruft happened to sit on the side
it could reach.

**Single-page apps are the second cause, and no URL rewriting fixes them.** A tab open on
`https://github.com/mgcrea/mcp-cupertino` does not match, and a full-history search shows why: the
only row for that repo is `/blob/main/docs/notes.md`. The repo root was reached by pushState, which
committed no history row. The page was genuinely visited and genuinely is not in the store.

**A fix has to normalise BOTH sides.** Comparing a canonical form of the tab URL against a canonical
form of the stored URL — or an indexed prefix probe on `scheme://host/path`, bounded so `/plus5`
cannot match `/plus5-pro` — is the shape that reaches these rows. It is unbuilt. The ladder as
shipped is correct and simply cannot see them, which is why it reported five honest matches and
invented nothing.

> **Built, as the bounded probe.** A tab the faithful rungs miss is looked up once more, for a
> history row that EXTENDS its URL: the tab's URL without its fragment, followed by `?` (or `&` when
> it already has a query) or `#`. Each is a half-open string range on the unique `url` index
> (`extensionRanges` in `match.ts`, `extending` in `store.ts`), so `/plus5` reaches
> `/plus5?variant=…` and never `/plus5-pro`. The most visited row in range answers, as
> `historyMatch: "query-added"`, ranked below `normalized` and above `query-stripped`. It does not
> help the single-page-app misses below, which have no row at all. How far it lifts the 8.3% is
> **unmeasured**; it needs `probe-safari.mjs` re-run from a process with Full Disk Access.

## An exact URL match is not proof the row is about that page

Also from the third run, and worth more than the rate: one tab was `http://localhost:4321/`, titled
"Bastion — one MCP server, running once, for every client". It matched **exactly**, to a history row
titled "Skirdv — Trouvez votre moniteur de ski indépendant".

Both are true. `localhost:4321` is whatever dev server ran last, so a URL that is a perfect join key
by construction is here a nearly meaningless one. Any local address, and any URL a person reaches
through more than one site, carries this. A caller must not present a matched title or visit count as
describing the page on screen when the tab's own title disagrees with it.

## What the file lane buys

Everything about the past, none of which the live lane can see at any speed:

| Capability       | Columns                                                    |
| ---------------- | ---------------------------------------------------------- |
| Visit timestamps | `history_visits.visit_time`                                |
| Visit counts     | `visit_count`, `daily_visit_counts`, `weekly_visit_counts` |
| Redirects        | `redirect_source`, `redirect_destination`                  |
| Page titles      | `history_visits.title`                                     |
| Load outcome     | `load_successful`, `http_non_get`                          |
| Synced deletions | `history_tombstones`                                       |
| Attribution      | `history_visits.origin`                                    |

And the live lane buys the present: 2 windows, 28–30 tabs, read in 95–1,482 ms.

## Safari needs a third permission state

This is the finding with consequences outside this document.

| Permission                             | Buys               | Modelled in `Permissions.swift`? |
| -------------------------------------- | ------------------ | -------------------------------- |
| Full Disk Access                       | history, bookmarks | yes                              |
| Automation for `com.apple.Safari`      | live tabs          | yes                              |
| **Allow JavaScript from Apple Events** | `do JavaScript`    | **no**                           |

The third is a Safari developer-menu toggle, not a TCC grant, and `apps/apple/Cupertino/Permissions.swift`
has no concept of it. If Safari ships, diagnostics will otherwise report a healthy surface whose most
powerful verb cannot be predicted to work.

> **Corrected below.** This paragraph originally said that verb "silently fails", and the sentence
> after it says the probe deliberately never attempts it. Both are superseded: it was attempted on
> 2026-08-30 and the refusal is loud and specific — see
> [The `do JavaScript` refusal is loud](#the-do-javascript-refusal-is-loud-and-the-received-rationale-overstated-it).

The toggle's own state is hard to read: `defaults read com.apple.Safari
AllowJavaScriptFromAppleEvents` is itself TCC-protected and returned nothing here, so the probe
reports **unknown** rather than guessing. It deliberately did not attempt `do JavaScript` to find
out — a failed attempt is user-visible, and a probe should not be the thing that teaches someone
their browser can be scripted.

## Built

`packages/safari` shipped this surface as six read tools with no write tool, and now ships
**nineteen**: the reads (with `wait_for` among them), plus two Apple Events writes and four
extension-lane actions, all behind `allowWrites`, `find_codes` behind `allowCodes`, the three network tools behind `allowNetwork`, and `cookies` behind `allowCookies` and a host list.
Each arrival is recorded further down, under [Writes, built](#writes-built),
[Acting on a page, built](#acting-on-a-page-built) and [Network capture](#network-capture). Three
decisions came out of building the read half that this document did not anticipate.

**The epoch is detected at runtime, not hardcoded.** The obvious response to the `visit_time` bug
below was to write the corrected value into the code. That would have been wrong. A misread epoch
produces dates that are well-formed and off by 31 years, which no test on synthetic data catches
and no reader notices. So `introspect()` reads the store's own newest timestamp and resolves the
epoch from it, and when nothing fits it reports `confident: false` and every date renders **null**.
An absent timestamp is a visible gap somebody reports; a confident wrong one is not.

**The schema is treated as unconfirmed, because it is.** The fixture below was never captured, so
every column in `store.ts` sits behind a `#col()` guard that yields `NULL AS alias` when absent,
and the visits→items join column is DISCOVERED at open time from a candidate list rather than
named. `SchemaDriftError` fires for exactly one condition — a missing `history_items` — and
everything else is a reported capability downgrade. `test/store.test.ts` pins that: a renamed join
column, an absent visits table and a missing title column each yield a working server with null
fields, not an exception.

**The third permission is avoided rather than modelled.** Since `do JavaScript` is the only verb
needing "Allow JavaScript from Apple Events", not shipping that verb removes the problem entirely.
`test/jxa.test.ts` asserts no script contains `doJavaScript`, so this cannot erode quietly. The
finding below stands for whenever that verb is wanted; it is no longer a blocker.

## Page text is unreachable, and it is an absence rather than a price

**RETRACTED 2026-09-06 — the absence was an artefact of System Events.** The section is kept in full
below because the shape of the error is worth more than the conclusion was, and because it is quoted
elsewhere. What it got wrong, measured natively against the same Safari by
[`scripts/probe-desktop.swift`](../scripts/probe-desktop.swift) — see [`desktop.md`](desktop.md):

```
AXWebArea               1        <- this document measured 0
AXLink                  26
AXHeading               17
AXStaticText with text  343 nodes, 10735 chars
total nodes             694
max depth               12
```

Sixty-nine times more elements than System Events exposed, and ten kilobytes of readable text. The
census below did not measure Safari; it measured what System Events forwards, which bottoms out at
the window chrome. The paragraph headed "It does not generalise from Mail" reasoned from that census
to a process boundary that is not where the limit sat — Safari's page is out of process, and the
native `AXUIElement` API reaches into it anyway.

**This is the expensive kind of error, by this document's own argument.** It says below that "a cost
can be engineered around; an absence cannot" — which is exactly why stating a false absence closes a
lane harder than quoting a slow number does. The same document was right that the content exists and
named the wrong door: the door is `AXUIElement`, not `AXManualAccessibility`.

**It changes the record rather than the product.** Page reading and page acting shipped over the
Safari extension (`apple_safari_read_page`, `apple_safari_page_elements`,
[`tools/actions.ts`](../packages/safari/src/tools/actions.ts)), which needs no TCC grant at all and is
consented per site — a better lane than either of the two weighed here. What the correction buys is a
**fallback for when the extension is not installed or not enabled on a site**, and the removal of a
false absence from the record.

---

The surface cannot read a word of any page, which is the most common thing to expect of it. Measured
2026-08-30 on macOS 26.6 by `scripts/spike-safari-page-text.mjs` and
`scripts/spike-safari-ax-census.mjs`, against a real Safari with 2 windows and 64 tabs.

**The Accessibility lane does not reach the page at all.** Not slowly — at all. System Events sees
the window and enumerates its chrome, and that is the whole tree:

| Under Safari's front window |                     |
| --------------------------- | ------------------- |
| `AXButton`                  | 3                   |
| `AXStaticText`              | 2                   |
| `AXGroup`                   | 2                   |
| `AXTextField`               | 1 (the address bar) |
| `AXImage`                   | 1                   |
| `AXToolbar`                 | 1                   |
| **`AXWebArea`**             | **0**               |
| max depth                   | 3                   |

Ten elements, bottoming out at depth 3 — so the depth-12 bound in the hunting spike was never the
limitation. Safari renders web content in a separate process and does not expose it down this path.

This changes the shape of the argument, not just its answer. `docs/surfaces.md` rejected the
Accessibility read lane for Maps on **cost** — ~206 elements at 33.6 ms a round trip, ~14 s, no bulk
fetch. Here there is nothing to price. A cost can be engineered around; an absence cannot, so this
is the stronger reason to leave the surface alone, and it should not be filed under the Maps
finding.

**It does not generalise from Mail, and that was the assumption worth killing.** `packages/mail`
really does read attributes inside a WebKit `AXWebArea` (`findBodyArea` in
`src/client/jxa/core.ts`), which is what made this look promising. That composer is an _in-process_
WebKit view. Safari's page is not, and the precedent transfers no further than the process boundary.

**Still open, deliberately unattempted:** VoiceOver reads web pages, so the content is in the
accessibility API — just not through this door. WebKit builds that tree lazily for clients it treats
as assistive, which some tools trigger by setting `AXManualAccessibility` or
`AXEnhancedUserInterface` on the application element. That is undocumented and app-specific, which
is the same class of unmodellable dependency as the toggle below — so it was not tried.

> **Closed 2026-09-06.** The premise was right and the door was wrong. No undocumented attribute was
> needed: calling `AXUIElementCopyAttributeValue` directly reaches the `AXWebArea` and everything
> under it. Nothing was triggered, and nothing app-specific was relied on.

### The `do JavaScript` refusal is loud, and the received rationale overstated it

This document, `jxa/tabs.ts` and `surfaces.json` all argue the verb must not ship because it would
report a healthy surface whose best capability **silently fails**. Attempted once, it does not fail
silently. It returns error **code 8**:

> You must enable 'Allow JavaScript from Apple Events' in the Developer section of Safari Settings
> to use 'do JavaScript'.

That names the toggle, the pane and the fix. A tool passing it straight through would leave a user
knowing exactly what to do.

**What survives is the narrower half**, and it is the half worth arguing from: the toggle's own
state is still unreadable, so `apple_safari_diagnostics` cannot say in advance whether the verb will
work — only afterwards, by attempting it and reporting what came back. That is a real objection to
promising the capability in a tool list. It is not "fails silently", and the difference matters if
the verb is ever reconsidered: the cost is one honest diagnostics row, not a broken promise.

The decision does not change on this evidence. The recorded reason for it does.

**The Reading List walker now runs for real.** Not against a real `Bookmarks.plist` — that still
needs the grant — but against a synthetic binary plist checked in at
`packages/safari/test/fixtures/Bookmarks.plist`, which reproduces the exact `plutil` failure
(verified by a test that asserts `plutil -convert json` still fails on it), executed through the
real `osascript` runner. That found one bug this document's version also has: the ROOT node is a
`WebBookmarkTypeList` whose `Title` is the empty string, so treating any non-null title as a path
segment prefixes every folder path with a leading slash.

## The Safari Web Extension lane, built

**Shipped.** `apps/apple/CupertinoSafariExtension` captures a page when it loads on a website the
user has allowed it on, and `apple_safari_read_page` reads it. Verified end to end against a real
page — Hacker News, 3,681 characters of text and 34,907 of HTML, returned through the built server
over stdio on a run where that same server reported `history=UNREADABLE`. The three lanes really are
independent: this one needs neither Full Disk Access nor an Automation grant.

**The app reports it, because nothing else can.** The Safari pane carries a Page content card
beside Access and Store — the three cards are the three lanes — saying whether the extension is
enabled, how many pages it holds and how old the newest is. That last part is the point:
`getStateOfSafariExtension` answers about a SWITCH, and Safari grants the extension one website at
a time, so "enabled" and "allowed on nothing" are the same answer until something counts the
captures. `apple_safari_diagnostics` cannot make up the difference from its side — a disabled
extension leaves its last captures in place and stops adding more, so the store looks healthy while
answering with an ever-older page.

Two things measured while building it. `SFSafariApplication.showPreferencesForExtension` does open
Safari's Extensions pane with our row selected, which the previous plain launch did not; its
completion handler carries an error, so the launch is kept as the fallback. And `SFErrorCode` has
three cases where the code matched only the domain — `noExtensionFound` is 1, and 2 and 3 are
"could not ask", which had been reporting as an extension that is not installed.

The rest of this section is the Phase 0 evidence that said it was payable, kept because the traps it
names cost real time and will cost it again on the next Apple app that grows an extension.

Measured 2026-08-30/31 on macOS 26.6, against a throwaway signed and notarized probe app. The
question was whether an extension could do what neither `do JavaScript` nor Accessibility can, and
do it without costing something this project cannot pay.

**It can be a Developer-ID app, and the container does NOT have to be sandboxed.** This is the
finding that decides the direction, because `docs/distribution.md` forecloses the App Store — the
sandbox denies the store lanes outright — and Apple's own `safari-web-extension-converter` template
sets `ENABLE_APP_SANDBOX = YES` on _both_ the app and the extension. Overriding the app target to
`NO`, leaving the appex sandboxed, still builds, signs, notarizes (`Accepted`), passes
`spctl` as `Notarized Developer ID`, registers in `pluginkit`, and appears in Safari's Settings →
Extensions where it can be enabled. No Develop-menu "Allow unsigned extensions" is involved.

**The whole chain runs with real page content, and the appex needs no app group — so Cupertino
needs no new entitlement.** Measured end to end on `https://example.com`: a content script extracted
the page, a background service worker relayed it through `browser.runtime.sendNativeMessage`, the
sandboxed appex wrote it as JSON into its container, and a shell with no Full Disk Access read it
back — 125 characters of text alongside `htmlLength: 544` for the raw `outerHTML`, which is both
halves of the `format: "text" | "html"` split the tool is specified to offer. A sandboxed appex's own
container — `~/Library/Containers/<appex-id>/Data/…`, `drwx------` and owned by the user — is
readable by any same-user process outside the sandbox, so the node server can read what the
extension writes. Measured with a negative control: a shell that is DENIED on
`~/Library/Safari/History.db`, `~/Library/Mail` and `~/Library/Messages/chat.db` nonetheless reads
the containers of `uBlock Origin Lite`, `Keepa` and the probe. `~/Library/Containers` is not
TCC-protected for same-user access.

That matters more than it sounds. The alternative — an app-group container — means adding
`com.apple.security.application-groups` to an entitlements file that today holds exactly one key,
and `docs/distribution.md` calls the bundle identity "the most expensive string in the project:
changing it is a new TCC identity, so every existing user re-grants Full Disk Access". The container
route avoids that entirely.

**It costs the network audit nothing.** `scripts/audit-network.sh` discovers Mach-O binaries under
`Contents/` by `file -b` rather than from a list, so an appex is scanned automatically — and a
`SafariWebExtensionHandler` linking `SafariServices` introduces **zero** denied symbols
(`nm -u` and `otool -L` both empty against the DENY list). It adds exactly one audited binary.

### Three costs that are not obvious until you build one

**Safari will not list an extension whose container app is not notarized AND stapled.** Signing is
not enough, and the failure is silent: no error, no entry, nothing in the system log. Measured
twice, in both directions. The consequence is that `make app` and `make run` cannot exercise an
extension at all — Debug builds are signed with Apple Development and never notarized — so this work
needs the full `make build-release` path, an Apple round trip per iteration.

**Apple's template grants the CONTAINING app `com.apple.security.network.client`.** On a project
that advertises no network and gates it in CI, that would ship a network entitlement under a
no-network claim — and `audit-network.sh` inspects symbols, not entitlements, so it would pass
straight through. Strip it deliberately, and consider asserting its absence in the audit.

**Xcode's automatic signing adds `com.apple.security.get-task-allow`, which notarization rejects
outright.** The first submission came back `Invalid` naming that entitlement on both binaries. The
appex must be hand-signed with its own entitlements file, inside `make sign`, before the outer app
is sealed — the same inner-out rule the bundle already follows for Sparkle, node and the bridge.

**The converter references resource files individually, not as a folder.** `manifest.json` and
`content.js` each get their own `PBXFileReference` and an entry in the resources build phase. Add a
`background.js` without wiring it in and the build SUCCEEDS, the bundle ships without it, and the
only evidence is a line in Safari's own extension error list — "Unable to find background.js in the
extension's resources" — which nothing in the toolchain surfaces. This cost several build,
notarize and restart cycles to find. Whatever ships here wants a check that the files in
`Resources/` match what `manifest.json` names.

> **No longer true of this repo, and the check exists.** `CupertinoSafariExtension` is a
> `PBXFileSystemSynchronizedRootGroup` with only `Info.plist` excepted, so a new file in
> `Resources/` is picked up with no `project.pbxproj` edit — `actions.js` was added that way.
> Anyone reaching for the pbxproj on the strength of the paragraph above is about to hand-edit
> something that maintains itself. The trap it describes is real for a converter-generated project
> and is guarded here regardless: `scripts/verify-extension.sh` fails the build when the bundle
> does not carry a file `manifest.json` names.

Also: the appex bundle identifier must be prefixed by the app's, so Debug
(`io.mgcrea.cupertino.debug`) and Release get different extension identifiers — and Safari keys
enablement state to that identifier. The two builds hold separate extension state.

### `document_idle` is before a single-page app has rendered anything

The content script captured once, on injection, and then only after a route change. On a
server-rendered page that is right immediately. On a single-page app it captures the shell, and
because the store is keyed by URL, that shell was then the **permanent** answer for the page — no
amount of waiting before `read_page` improved it, because nothing captured a second time.

Measured on x.com, from four captures in one session:

| URL                     | text  | `<title>` | `#placeholder` in html |
| ----------------------- | ----- | --------- | ---------------------- |
| `x.com/`                | 172   | empty     | yes                    |
| `x.com/mgcrea`          | 2 763 | set       | no                     |
| `x.com/i/article/…`     | 172   | empty     | yes                    |
| `x.com/mgcrea/status/…` | 172   | empty     | yes                    |

The 172 characters are the same every time, and they read as a site failure:

> Something went wrong, but don't fret — let's give it another shot. Try again ⚠️ Some privacy
> related extensions may cause issues on x.com. Please disable them and try again.

**That text is not an error. It is `<div id="ScriptLoadFailure">`, which X ships inside every
initial response and hides once its bundle boots.** The capture that worked contains that div too;
what separates it is `#placeholder`, X's loading spinner, which is present in all three failures and
gone from the one success. An empty `document.title` says the same thing. So the honest reading is
"captured before the app rendered", and the misreading it invites — a privacy extension is blocking
the site — sends someone to Safari's settings for a bug in this file.

The same signature is in the store for other apps: `console.x.com/` captured 0 characters of text,
its sub-pages 17, while Hacker News, `mg-crea.com` and `cupertino.mgcrea.io` captured 4 000 to
26 000 in the same session.

**The fix is a settle watcher, and it needs both halves.** A `MutationObserver` on
`documentElement` re-captures once the DOM has held still for 500 ms — cheap, because it costs
nothing while a page is quiet, and precise, because the `<title>` a framework sets on boot is itself
a mutation. But a debounce alone would never fire on a live timeline: video, ads and ticking
timestamps mean x.com's feed is never quiet for 500 ms. So a deadline captures regardless (5 s at
first, 10 s since the change below). The
deadline is the common case on exactly the pages this lane is for, not a safety net.

The rejected alternative was folding the check into the command poll, which already runs every
second and would have needed no new timer. It is worse: deciding whether the page changed means
computing `readableText()`, a full body clone and an `innerText` that forces layout — 300 KB and a
reflow every second on a page like x.com, forever, to notice one change in the first few seconds.

**The immediate capture stays.** It costs one message, it is already correct for most of the web,
and a tab closed within the second still leaves something behind. The settle capture overwrites it.

**What this still did not fix — and the second version.** Measured on 2026-09-29 against Shopify's
app-submission form (`apps.shopify.com/services/partner-app-submissions/…`), open for over five
minutes: `read_page` returned "Skip to content" and nothing else, while `page_elements` on the same
tab enumerated 183 fields. The stored HTML was Polaris's frame with an empty
`<div class="Polaris-Frame__Content"></div>`. The app had rendered its frame and then gone quiet
while it fetched the form, the 500 ms debounce read that silence as "settled", and the watcher
stopped for good — the next capture would have come only from a route change. X never hit this
because its timeline never goes quiet; an app that renders in two phases with a fetch between them
hits it every time.

Two changes, because each covers the other's gap:

- **A quiet moment no longer ends the watch.** Each 500 ms of stillness captures, and the watcher
  keeps going to the deadline, now 10 s. A capture identical to the last costs no round trip, so a
  finished page pays one extraction per quiet moment and nothing more. Pinned in
  `packages/safari/test/capture.test.ts`, whose new case fails against the first version.
- **`read_page` asks the tab first.** A `read` command over the channel `page_elements` already
  uses returns the text as it is now, clipped in the page to the caller's `maxChars`. It waits
  `APPLE_SAFARI_LIVE_READ_TIMEOUT_MS` (2.5 s): a visible tab polls every second, so it answers; a
  hidden one polls every ten seconds while idle and can fall through to the capture instead of making every
  background read slow. The fallback says so in `source: "capture"` and `liveRead`, including "reload
  the tab" when it is running a content script from before `read` existed. Unlike the rejected
  poll-folded check above, this extracts only when someone asks.

The extraction is one function, defined in `actions.js` and used by `content.js`, so a live read
and a capture of the same page cannot disagree about what its text is. That relies on the manifest
loading `actions.js` first, and `capture.test.ts` now evaluates both in that order.

The live read still cannot help a page that has not rendered yet: a read issued a second after
`open_url` gets whatever the tab holds at that second. `apple_safari_open_url` says the page was
asked for and not waited for.

### Replacing the app under a running Safari can crash Safari

Observed on macOS 26.6, Safari 26.6, reinstalling `/Applications/Cupertino.app` while Safari was
open with the extension enabled. Safari aborted, and the backtrace is unambiguous about the
mechanism:

```
_extensionDiscoveryHasNewResults           the bundle at a known path changed
  _extensionWasAdded -> insertRowsAtIndexes
    tableView:viewForTableColumn:row:      drawing the new row
      isEnabledInAnyNamedProfile
        extensionDataForExtension:
          _disableAndBlockExtension:       decides to block it, mid-draw
            removeExtension:
              _extensionWasRemoved -> removeRowsAtIndexes    re-entrant mutation
                                                             -> NSTableView raises -> abort
```

Safari starts inserting a row for the newly-discovered extension and, while asking its own delegate
to draw that row, decides the extension must be blocked — which removes it, which mutates the same
table inside the insert. That is a re-entrancy bug in `ExtensionsPreferences`; nothing an extension
does in its own code reaches it, and the app's signature was valid and notarized throughout.

**The reason to record it is Sparkle.** The updater replaces the whole app bundle in place, which is
exactly the trigger. A user running Safari with the extension enabled when Cupertino updates itself
is in the same position as this measurement — with their extension blocked, and possibly their
browser gone. `Sessions.swift` already postpones a relaunch while an MCP client is connected; it
knows nothing about Safari.

Unmeasured, and worth knowing before this ships: whether the block persists across a Safari restart
(i.e. whether the user must re-enable the extension by hand), whether Sparkle's replacement is
gentler than a `ditto` over the top, and whether staging the update and swapping on quit avoids it.
Installing while Safari is closed is the obvious workaround for development and says nothing about
what users will do.

### What is not yet measured

**Whether the app can PULL from the extension on demand** (`SFSafariApplication.dispatchMessage`),
as opposed to the extension pushing. This decides whether a tool returns live content or a cache
carrying a `capturedAt`, and it is the one thing Phase 0 did not settle. Push demonstrably works, so
a push-with-freshness-disclosure design is shippable without it.

**There is a second door to that API, and it is the better one.** Safari's dictionary carries a
hidden command — `dispatch message to extension` (`sfridste`), direct parameter "a dictionary
describing the message" — which is `SFSafariApplication.dispatchMessage` reachable by Apple Event.
Confirmed present in `sdef /Applications/Safari.app` on macOS 26.6 by
`scripts/probe-safari-write.mjs` (Q1); its dictionary shape, and whether it wakes a non-persistent
MV3 service worker, are unmeasured.

Why it matters more than the Swift call: `SafariWebExtensionHandler.swift` records that there is no
channel from the app into a running MCP server, so an app-driven pull could not be triggered by a
tool. An Apple Event can be sent BY the server, which removes the app from the path entirely. That
makes it the candidate for a command channel into the extension — the thing a click-or-fill tool
would need, and the reason such a tool is not on the Apple Events lane. See "Writes, built" below.

## Writes, built

**Shipped, and smaller than the surface could support on purpose.** Two verbs:
`apple_safari_open_url` and `apple_safari_add_reading_list_item`, behind `APPLE_SAFARI_ALLOW_WRITES`
like every other surface's writes. `surfaces.json` flipped `supportsWrites` to true with them.

**The reason `supportsWrites` was false was half right, and the half that was wrong chose the first
verb.** This document said opening a URL or adding to the Reading List "is an Apple Event that
navigates a real, visible browser". True of the first. `add reading list item` opens nothing, loads
nothing and moves nothing on screen — it is the only write in the bundle with no visible effect at
all, which is why it was the one to build first.

**Neither write needs Full Disk Access.** Both are Apple Events, so this is the one surface in the
bundle whose write lane works on a machine where its read lane does not. The `verified` field on the
Reading List add is the exception and degrades honestly when the grant is missing.

### The scheme allowlist is the security boundary, not input validation

`do JavaScript` is still not shipped, for the reasons this document has given since the beginning:
the toggle is global, permanent, unscoped, and its state cannot be read, so diagnostics can never say
in advance whether the verb would work.

Adding a navigation verb puts that decision under pressure from an unexpected direction. **Navigating
a tab to a `javascript:` URL is `do JavaScript` through the front door** — same capability, no
toggle, no consent, reached through a tool whose description says it opens web pages. `file:` is the
same shape one step down: a navigation verb that reads local files.

So the write lane accepts `http` and `https` and nothing else, as an allowlist rather than a
blocklist, enforced in `client/safari.ts` before any Apple Event is sent AND again inside the JXA.
`test/writes.test.ts` asserts a refusal sends no Apple Event at all — a refusal that still dispatched
would be a refusal in name only.

Whether Safari itself would accept such a URL is unmeasured; `scripts/probe-safari-write.mjs
--scheme-gate` asks. The allowlist does not depend on the answer.

### `liveTabs: false` outranks `allowWrites`

That flag is documented as leaving a server that "never sends an Apple Event and so never triggers
the Automation prompt". A write that ignored it would break the promise silently, on the one machine
whose owner asked for it — and invisibly, because the tool list does not vary with runtime state. So
both writes refuse when it is off, naming the variable.

### `activate` is driving, so it goes through Cupertino's driver

`open_url` with `activate: true` used to end with `Safari.activate()`, an Apple Event that takes the
front with no driving notice, no consent and no record in the driving session. Since 2026-11-03,
when Cupertino hosts this server, the script opens the page without activating and the client then
asks the lent driver: `apple_desktop_activate` for Safari, then `apple_desktop_lent_release` with
`handBack: false`. The release is there because a session left to its idle release hands the front
back to the previous app 45 s later, which would undo exactly what was asked; it ends only a session
that drove Safari alone (`DrivingSession.release(drivenOnly:)`). The result carries `activated`, and
`activationNote` when the person said no or Accessibility is not granted, or when the session
was not ended here because it also drove another application; the page is open either way. Without Cupertino, the script's `activate` stays. Not yet run live.

### The Reading List lags its own file, and the tool says so rather than guessing

Safari owns `Bookmarks.plist` and writes it on its own schedule, so an item that was genuinely added
can be absent from the file a moment later. `verified` therefore has three states and not two: `true`
(re-read and found), `null` with a reason (not visible yet, or the file is unreadable), and **never
`false`**. Reporting an unconfirmed write as a failed one is the worse error, because the caller
retries — and the Reading List accepts duplicates while `sdef` offers no verb to remove one. The lag
itself is unmeasured; `--reading-list` in the probe measures it, and if it turns out to be instant the
tool can promise more than it does now.

Safari's hidden `sync all plist to disk` (`sfriplst`) looks like the fix for the lag. It is
undocumented and unmeasured, and is not used.

### What is deliberately not here

> **Superseded.** This said acting inside a page needed a command channel that did not exist. It
> exists — see [Acting on a page, built](#acting-on-a-page-built). What survives is the reason those
> verbs are NOT on the Apple Events lane, which is the paragraph below and is unchanged.

**Anything that acts inside a page, ON THIS LANE** — click, fill, scroll. The only Apple Event that
could is `do JavaScript`, and the argument above rules it out. That capability belongs on the
extension lane, where Safari grants access one website at a time rather than all of them forever.

**The value of a credential field**, on any lane. `page_elements` reports what a text field holds,
and `input[type=password]` is a text field — the first version of it returned passwords, from a tool
marked `readOnlyHint` whose description did not mention values at all. A field classified as a
credential now comes back `redacted: "credential"` with `hasValue` and no value, and **no setting
returns it**. The one-time-code setting is named for codes and does not widen past them; see
[Reading a code](#reading-a-code-and-the-two-places-one-can-be).

**Closing a tab that is not the agent's.** Closing destroys state that cannot be recovered — a
half-filled form, a page that no longer resolves — and it is the one verb here that doing again
differently does not undo. This paragraph used to rule out `close_tab` altogether; the decision has
since been made the narrow way, see [Closing a tab, built](#closing-a-tab-built).

**`search_web`**, which is `open_url` with the search engine's URL.

### Measured

Written before it was measured — reasoned from the dictionary on a machine with no Automation grant,
which is the reverse of how every other lane here landed — and then measured by
`scripts/probe-safari-write.mjs` on macOS 26.6, Safari 26.6, against a live browser with 1 window and
22 tabs.

**The uncertain idiom works, and no fallback fired.**

| Verb                    | Route         | Cost   |
| ----------------------- | ------------- | ------ |
| `open_url`, new tab     | `tab-push`    | 166 ms |
| `open_url`, current tab | `current-tab` | 108 ms |
| `add reading list item` | —             | 148 ms |

`Safari.Tab({url}).push()` into a window's tab list is what actually places the tab, so
`open location` stays a fallback that has never been needed. The dictionary still carries
`add reading list item` with both optional parameters, and `tab.URL` is still writable.

**The freshly opened tab came back titled "Untitled".** That is the `loadNote` disclosure showing up
in the first measurement taken of it: the read-back happens immediately, the page has not loaded, and
a caller that treated `tab.title` as the page's title would report a wrong one. The current-tab
navigation, going to a URL already loaded in another tab, came back titled correctly — so this is not
reliably visible and must not be inferred from one run either way.

### Safari accepts a `javascript:` URL through the navigation verb

**Measured, and it is the finding that justifies the allowlist.** Asked to push a tab whose URL is
`javascript:void(document.title)`, Safari took it — no refusal, no error, no toggle involved.

So the boundary really is the allowlist and nothing else. "Allow JavaScript from Apple Events" gates
`do JavaScript`; it does not gate a tab whose URL happens to be a script. Any Safari automation that
accepts an arbitrary URL string offers script execution in the page whether its author intended to or
not, and this one would have, which is why the check is duplicated across the TypeScript and the JXA
and why `test/writes.test.ts` asserts a refused URL dispatches nothing at all.

### `with title` and `and preview text` are nearly decorative

**Measured, after the shipped tool was found advertising something it does not deliver.** The probe
added an item with `withTitle: "Cupertino probe"`; reading the Reading List back gave the entry the
title **"Example Domain"** — the page's own — along with preview text the probe never supplied.

The obvious diagnosis, a JXA parameter name that does not map, is wrong. Sending the same custom
title with a URL that cannot resolve (`https://example.invalid/…`, a reserved TLD per RFC 2606) kept
it: the entry came back titled `TITLE-PARAM-SURVIVED` with a null preview. So `withTitle` really does
reach `with title`, and **Safari overwrites it from the page it fetched**. The parameter takes effect
only where Safari cannot reach the page, which is the case nobody has.

**And that is how we know this verb hits the network.** `add reading list item` was described here
and in the tool itself as changing nothing — "no tab opens and no page loads". The first half is
true. The second was false and is now corrected in both: Safari fetches the URL in the background,
from the user's browser, to build the entry. Adding a URL to somebody's Reading List is a network
action taken on their behalf, and a caller deciding whether to save a link should know that the link
gets contacted.

### The Reading List lag is 2 seconds, and the first attempt to measure it was wrong

The probe polls `Bookmarks.plist` for the item it just added. Run from an unprivileged process every
poll returns `EPERM`, the loop times out, and the first version of it printed "NOT visible after 30 s
— which is the lag `verified: null` exists for": a permission failure rendered as a measurement of
Safari's write behaviour, in the exact shape this document warns about everywhere else. It now checks
whether it can read the file at all first — `grep` exits 1 for "no match" and 2 for "cannot read",
and only the second says anything about the instrument — and reports the lag as unmeasurable rather
than as absent.

The add itself succeeded in 148 ms. What remains unknown is the LOWER bound — how quickly Safari
writes it down — which needs a re-run from a process holding Full Disk Access.

**Measured: 2 s.** Re-run from a terminal holding Full Disk Access, the probe added an item in 85 ms
and found it in `Bookmarks.plist` 2 s later. So Safari writes promptly rather than at some later
checkpoint.

**That number falsified the confirmation design.** `addReadingListItem` re-read the file
IMMEDIATELY after the add — a walk of an 880 KB plist that could not yet contain the answer. It
would have reported `verified: null` on essentially every successful add, at full cost, and the note
attached to it would have blamed a lag that had already been paid for elsewhere. The confirmation is
now two looks a beat apart (`APPLE_SAFARI_READING_LIST_CONFIRM_MS`, default 1,500 ms), which
straddles the measured lag and still gives up rather than blocking. `test/writes.test.ts` pins both
arms: a hit stops after one walk, a miss costs two.

The three-state design stands regardless — the cost of being wrong in the other direction is a
duplicate nothing can remove.

## Closing a tab, built

**`apple_safari_close_tabs` closes only tabs an agent opened, and only while each still shows the URL
it was opened on.** It came from cleaning up after research: an agent had opened thirteen tabs in the
user's Safari and could not close any of them.

### A tab has no identity, so the agent's tabs are written down

Safari's `tab` class has `URL`, `name`, `index`, `visible`, `text`, `source` and a hidden `pid` (the
WebContent process, shared between tabs and replaced on navigation), and no id. The extension lane
has none to offer either: its manifest asked for `nativeMessaging` only when this was built (it now
also asks for `cookies`, see [Reading cookies](#reading-cookies)), and `tabs` would change the
permission Safari asks the user for. So "a tab the agent opened" cannot be read off Safari; it has to
be recorded when it is opened.

`open_url` with `target: "new-tab"` writes one JSON file per tab into
`~/Library/Application Support/io.mgcrea.cupertino/safari/opened-tabs/` (`APPLE_SAFARI_OPENED_TABS`
overrides it): the URL asked for, the Safari window id the tab was pushed into (null when Safari
chose the window), and when. It returns `ref: "st1:<uuid>"`. `current-tab` records nothing — that
tab was the user's, and the agent only navigated it. Every server process shares the directory,
which is what lets one session close what another opened; one file per entry means two servers
recording at once cannot lose each other's entries. Entries expire after seven days.

### Found again by URL, and nothing is chosen when two tabs could be it

`close_tabs` (`refs`, or `all: true`) reads the live tabs and, for each entry, looks for tabs on its
URL — compared after WHATWG parsing, so a bare host and its trailing slash agree, while query and
fragment stay significant. It looks in the entry's window while that window is open, and in every
window once it has gone, since window ids do not survive a relaunch and session restore brings the
tabs back. Then:

- as many tabs on the URL as agent entries claim it: each entry takes one, and they are closed;
- MORE tabs than entries: one of them is the user's, so every one is reported `ambiguous` and left
  open, and the entry kept. A tab whose URL could not be read — loading, a native error page, a
  window whose tab list failed — counts as one that might show it, so it makes its window
  ambiguous too: `LIVE_TABS` reports such tabs in `unreadable` rather than dropping them, since
  a list that silently omitted the agent's own tab would let the user's copy of the page pass
  for it;
- no tab on the URL: `notFound`, and the entry forgotten. The tab was closed, or it moved to another
  page, and this version cannot tell which.

Entries whose window is still open are matched first, inside it; entries whose window has gone are
matched afterwards, across every window, among the tabs the first pass did not take — so an old
entry can never claim a live one's tab. A ref given twice is closed once.

The close script checks each tab again immediately before `close` — window by Safari's id
(`windows.byId`, confirmed, never a position in the window list), tab position, exact URL — and skips one that no longer matches as `stale`, so a tab dragged between the read and
the close is never mistaken for its new neighbour. Targets go rightmost first within a window, so
one close never moves the next. Safari is not launched, and nothing is forgotten while it is quit.

### What this costs, and the version that would not pay it

**A tab that leaves its URL is let go.** A redirect on load, a link the agent followed with `click`
or `submit`, or the user navigating all turn the agent's tab into one this tool cannot close, and the
result can only say `notFound`, not where the tab went. And with two tabs on one page, one of which
moved away, the remaining one is closed whichever of the two it was — the same page, but not
necessarily the same form state.

The fuller version follows a tab through navigation by position. Each entry keeps the window's whole
list of tab URLs as last seen, refreshed whenever the server reads tabs (`list_tabs` too), and finds
the tab again by aligning the old list against the current one: neighbours that still match pin the
gap the tab sits in, and a single changed tab in that gap is it. That turns `notFound` into "this tab,
now on this URL", which is where a confirmation belongs — close it only on `confirm: true`, after the
agent has asked the user. It was designed and set aside for the simpler rule: the alignment is the
one part that could close the user's tab by mistake, and it is worth building only once redirects
turn out to be common in practice. The live run below is what would say.

**Unmeasured.** `tab.close()` from JXA against a live Safari, the window id read back by `open_url`,
`windows.byId`, and how often a freshly opened tab's URL differs from the one asked for. The scripts
are run in tests (`test/jxa-run.test.ts`) against a fake that resolves specifiers by position the
way JXA does, which is not Safari. `scripts/probe-safari-write.mjs` does not cover closing yet.

**Tab Groups are the open risk.** If `tabs of window` lists only the group on screen — believed, not
measured — then an agent tab in a hidden group is invisible, and the user's own tab on the same URL
in the visible group would pass for it. Window scoping does not help, since both are in one window.
This has to be measured before the tool is trusted with a Safari that uses Tab Groups.

## Acting on a page, built

**Shipped:** `apple_safari_page_elements`, `apple_safari_click`, `apple_safari_fill`,
`apple_safari_scroll`, `apple_safari_submit`, `apple_safari_key` and `apple_safari_wait_for`. This is the capability `do JavaScript` would have bought, taken through the
extension instead, and it is the first lane in the bundle that needs **no TCC grant of any kind**.

### The channel, and the two candidates it beat

Reading a page needed one direction: the extension pushes, the server reads. Acting needs the other,
and the push-only design could not carry it.

| Route                                              | Verdict                                                            |
| -------------------------------------------------- | ------------------------------------------------------------------ |
| `do JavaScript`                                    | Refused since v0.1. Global, permanent, unscoped, state unreadable. |
| `dispatch message to extension`                    | **Measured and rejected — see below.**                             |
| `SFSafariApplication.dispatchMessage` from the app | Works, reports errors, but the app cannot reach a running server.  |
| **Files in the appex container**                   | **Shipped.** No Apple Event, no grant, no app in the path.         |

**`dispatch message to extension` is a bad channel on its own merits, and that is worth recording
because it looked like the answer.** It is Safari's hidden scripting counterpart to
`SFSafariApplication.dispatchMessage`, and the server could have called it directly, cutting the app
out. Probed on macOS 26.6 with six dictionary shapes — `name`/`extensionIdentifier`,
`messageName`/…, `withName`/…, an **empty dictionary**, and a **bogus extension identifier**. All six
were accepted. None returned anything. First call 66 ms, the rest under 1 ms.

So the verb validates nothing and reports nothing: a message delivered to the right extension and a
message delivered nowhere are indistinguishable from the caller. That is the same silent-failure
property this document rejected `do JavaScript` for, arrived at from the other direction.

**What shipped instead needs nothing from Safari but the per-site grant it already collects.** The
appex container is writable as well as readable by a same-user unsandboxed process — measured, both
directions, including creating a subdirectory. So the server writes `commands/<uuid>.json`, the
content script's poll claims it, runs it, and the answer lands in `results/<uuid>.json`. Three
directories in one container, no Apple Event anywhere in the path.

### `fill` has to get past React, and the first version did not

The first `fill` assigned `el.value` and fired `input` and `change`, and its own comment claimed that
made React and Vue see the value. For React it does not, and nothing shows it: React installs a
`value` accessor on each input instance that records every write, and on `input` it calls `onChange`
only when the DOM disagrees with that record. `el.value =` goes through the accessor, so the record
and the DOM always agree — the text appears in the box, the component's state keeps the old value,
and a Save sends the old one. Shopify's app-listing form, the case that prompted this, is React.

`fill` now writes through the setter on the element's PROTOTYPE, the nearest one up the chain, which
changes the DOM without touching React's record — what a keystroke does. The events still fire, and
a page with no tracking sees the same write. `content-script.test.ts` stands in for the tracker, and
its React case fails against the first version.

Two more refusals came with it. A select is chosen by its option text, the words `page_elements`
reports, with the hidden `value` accepted too and nothing looser: a near miss fails and lists the
real options, because a wrong option submitted with confidence is worse than one more call. A
checkbox or radio is refused with a pointer to `click`, since "fill with true" is not a verb a
caller could rely on and a click toggles. A link, a button or any other non-field control is refused
too: `el.value = text` succeeds on all of them and changes nothing anyone can see, and the old
answer — `{filled}` — reported typing into a field that did not exist.

### File fields

A file input was listed as a text field, and only when the input itself had a box. Almost no upload
control has one: a drop zone hides its `<input type="file">` (`display: none`, as react-dropzone
builds them) and draws the zone instead, so the INPI Guichet unique's three attachment zones were
invisible to `page_elements`, and an agent left the person to drag the documents in by hand.

Now a file input is `kind: "file"`, listed when it or its nearest visible ancestor has a box, named
by its own label or else the zone's text, and reported with `accept`, `multiple` and the names of
the `files` it holds. `fill` takes `files`, absolute paths, instead of `text`. The content script
still cannot read the disk, and the picker is Safari's own window, so the SERVER reads the files
and their bytes travel base64 with the command, through the same command file, handler and poll as
anything else. The page makes `File`s of them, puts them in a `DataTransfer` (the one way a script
gets a `FileList`), assigns that to `input.files`, and fires `input` and `change` as the picker
does. React reads a file input through the native `change`, and tracks nothing about `files`, so
no setter trick is needed here.

Refused before anything is attached: a file outside `accept`, read as the picker reads it, and a
second file in a single-file field. react-dropzone would reject either quietly, through
`onDropRejected`, after `fill` had already said `{filled}`. Refused by the server: more than 10 MiB
in all, since the bytes cross Safari's extension messaging, whose limits are not documented; and
any file under `~/Library` other than iCloud Drive and `CloudStorage`, resolved through links and
in the case on disk. That last rule exists because this server may run with Full Disk Access the
agent lacks, and a file field on an allowed site would otherwise carry Mail's or Messages' stores
off the Mac.

A pure drop target with no input behind it is not handled. A synthetic `drop` would need a
`DragEvent` built with a `dataTransfer`, untested in Safari, for a markup no form seen so far uses.

### The page polls, and what that costs

Nothing outside Safari can wake a content script, and both push routes are the ones ruled out above.
So the page asks: **one native round trip per second while its tab is visible, one per ten seconds
while it is hidden.** A hidden tab is slowed rather than stopped, because a background tab is a
legitimate target and a loop that stopped would make "not in front" look exactly like "not
installed".

That is the floor on every action tool's latency, and it is why the timeout defaults to 12 s
(`APPLE_SAFARI_ACTION_TIMEOUT_MS`).

### At-most-once, and never at-least-once

A command is deleted as it is handed out, so two tabs on the same URL cannot both run one click —
and a click or fill goes only to the tab whose ids it names (see "An id names its page load"). The
consequence is deliberate: a page that dies mid-command loses it, and the server reports a timeout
rather than retrying. **A click that MIGHT have landed must never be repeated automatically** — that
is how one purchase becomes two. The tool descriptions say so, and the timeout message tells the
caller to look at the page rather than try again.

The command also carries an `expiresAt` tied to the same deadline the server gives up on, and the
server deletes the command file when it times out. Either alone would prevent a click landing minutes
after the caller was told it had not.

### Submit, wait and filter: three verbs a long form needed

Added 2026-10-27, unit-tested in the page (`content-script.test.ts`) and against the fake extension
(`actions.test.ts`), and **not yet run in a real Safari**: like everything on this lane, that needs a
notarized build.

**`submit` is not "press Enter".** A content script's `KeyboardEvent` arrives with
`isTrusted: false`, and the browser runs no default action for it, so a synthetic Enter submits
nothing and says nothing. `submit` does what Enter does instead: it clicks the form's default
button (its first submit button), so a page that sends the form from that button's click handler
does so, and the button's `name=value`, `formaction` and `formmethod` come along. A disabled default
button means Enter would do nothing, so `submit` refuses. With no default button it calls
`requestSubmit()`, which fires `submit`, where a React form does its work (`form.submit()` would
skip it). A form that fails validation is not submitted, and the error names each field with the
browser's own message, unless the form or button says `novalidate`. The form's `action` and
`method` are read through `HTMLFormElement`'s own getters, because `<input name="action">` makes
`form.action` that input. It is gated like `click`, checks the URL like `click`, and lights its own
notice in the app.

**`wait_for` loops on the server, not in the page.** The page runs one command per poll,
synchronously, so a wait inside it would hold up that tab's other commands. The page answers a cheap
`find` (whether the text is there, and a short passage around it) and the server asks again until
the deadline. With no `url` the frontmost tab is resolved again on every check, so "click, then wait
for the confirmation" follows the navigation. A tab whose content script predates `find` gets a live
`read` searched on the server instead, so the tool works against an extension that does not have
the new command.

**Filters on `page_elements` run before the cap.** On the 183-field Shopify form the field wanted is
rarely among the first sixty, and a filter applied after a capped enumeration cannot find what the
cap dropped. `query` matches a label or a link's address and never a value, so it cannot be used to
probe a withheld field. An older content script ignores the filters, and the server then filters its
capped list itself and says the list may be short.

**`url` is optional on the reading tools.** `read_page`, `page_elements`, `find_codes` and
`wait_for` default to the frontmost tab, found with the live-tabs script, and answer with
`tab: "frontmost"` and the URL they used. The acting tools keep their required `url`: the element id
is what picks their page, and the URL is the check that it has not moved.

### Elements are addressed by ID, never by selector

`click(selector)` is the obvious design and the wrong one. It requires the caller to already know the
DOM, which means shipping it the page's HTML and hoping the selector still matches on arrival — and
when it does not match, it does not fail, it matches something else and clicks the wrong thing.

So the page hands out the list. `page_elements` enumerates the interactive nodes with a short id
apiece, and the acting tools take one of those ids. **A stale id is an error rather than a different
element**, which is the whole property: ids are handed out per enumeration and die on navigation.

### An id names its page load, because a URL does not name a tab

**The first ids broke that property for two tabs on one URL.** They were `e1`, `e2`, … counted from
1 in every content script, and the handler gave a command to the first tab that polled with a
matching URL. So `page_elements` answered by tab A, then `click e12`, could be claimed by tab B —
which had its own `e12`. The wrong button was clicked, irreversibly, and the result said nothing
about which tab had acted. Deleting a command after reading it also let concurrent polls
return duplicate claims.

The server publishes each complete command by renaming a temporary file into the queue. After
checking the target, the handler renames the command to a unique private name. Only the poll
whose rename succeeds can return the command. It removes the private copy before replying.
The concurrency regression test lives in `packages/safari/test/native/main.swift`.

Now every content-script instance draws a random page token at load (`crypto.getRandomValues`, 32
bits) and every id carries it: `3f9a2c1d-e12`. Three places enforce it, so no one of them has to be
right on its own:

| Where              | What it does                                                                                                                                                                                                                        |
| ------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| The server         | Takes the token from the id and puts it on the command as `page`. An id with no token — a bare `e12`, or one a caller invented — is refused before anything is written.                                                             |
| The native handler | Gives a command carrying `page` ONLY to the tab that polls with that token, which `content.js` sends on every poll. Its URL is not consulted for routing; a poll with no token claims no such command.                              |
| The content script | Refuses a command whose `page`, or whose id's token, is not its own — so a misrouted command is an error and never a click. It also refuses a click or fill whose `url` is no longer `location.href`, saying where the page now is. |

**A reload kills an id the way a navigation does**, because a reload is a new content script with a
new token. Nothing then owns the old one, so the command goes unclaimed and the timeout says why.

The `page_elements` result also carries `page` once, and a click's `clicked` echoes the id it ran,
so an answer always names the page load that gave it. Thirty-two bits is enough because the token
only has to separate the content scripts alive at one moment, and it is paid for once per id in
every enumeration. `test/content-script.test.ts` runs two instances of `actions.js` side by side on
the same URL and pins that a click minted on one is refused by the other.

Commands that name no element — `elements`, `read`, `scroll`, `codes` — are still routed by URL, to
whichever matching tab polls first. With two tabs on one URL, which one answers `page_elements` is
not chosen; what changed is that everything after it goes to the same one.

`page_elements` is ungated: it changes nothing, and asking what is on a page is the class of act
this surface already performs when it reads one. The three that act are behind `allowWrites` — a
second lock on top of the per-site grant, not the only one.

**What IS gated on `page_elements` is not the tool but a field's contents.** A credential field's
value is never returned, and a one-time-code field's only under `APPLE_SAFARI_ALLOW_CODES`. That
split lives in the content script rather than the server on purpose: a result crosses the boundary
as a file in the appex container, which is readable by any same-user process, so redacting after the
write would mean writing the secret down first and removing it after.

### Reading a code, and the two places one can be

**Shipped, behind `APPLE_SAFARI_ALLOW_CODES`** — a gate of its own rather than `allowWrites`, for
the reason Messages gives: that flag means "may change something", and reaching a read through it
would mean granting the right to click a button in order to see a number.

A 2FA code on a web page is in one of two places, and they need different mechanisms:

| Where it is                       | What reads it                       | Why the other cannot                 |
| --------------------------------- | ----------------------------------- | ------------------------------------ |
| In a field, put there by AutoFill | `page_elements`, `value` unredacted | Not text; nothing to scan            |
| **Rendered as text on the page**  | `find_codes`, a live DOM scan       | Not an element; nothing to enumerate |

**The second is the ordinary case and it is the one that needed new code.** A code arrives in a
webmail message, an issuer's dashboard, a bank's confirmation panel. There is no input to enumerate,
so no amount of toggling makes `page_elements` see it.

**And `read_page` could not substitute for it.** When this was written it read only the capture
store, written at `document_idle`, again when the DOM settles, and again after a route change. A
code delivered by XHR into an already-open tab
**was never captured**. The `codes` action scans the DOM at command time, which is the only thing
that sees it — and is the reason this is a new action rather than server-side extraction over a
capture. `read_page` now reads the tab live when it can (see "What this still did not fix"), but
that hands back the whole page for the caller to search, where this returns bounded excerpts judged
on the server. The cheap version was considered and is strictly worse: stale by up to 30 minutes, blind to
post-load codes, and it drags a page of text through `results/` for a six-digit answer.

**The page returns text and judges nothing.** `findCodes` walks text nodes and hands back bounded
excerpts; `extractCode` runs on the server. That keeps one tested copy of a heuristic that exists
precisely because the naive version is wrong — and it is why the heuristic could be lifted to
`packages/core` when Safari became its second caller rather than duplicated.

**The excerpt window creeps, and that is not cosmetic.** A fixed ±120-character slice can cut
`4111 1111 1111 1111` in half and hand the extractor a fragment that its own card-number
disqualification would have caught in full. Each boundary therefore extends outward while it is
still inside a number. The window must also stay wider than `NEAR + LONGEST_KEYWORD` in `codes.ts`,
or the extractor's keyword reach silently shrinks; both are pinned by tests.

**Freshness has no `ageSeconds` and cannot have one.** A message carries the time it arrived; a
paragraph does not. What the tool reports instead:

| Field            | Means                                                          |
| ---------------- | -------------------------------------------------------------- |
| `scannedAt`      | the DOM was in this state at this instant — live, not cached   |
| `roundTripMs`    | how stale the answer already is by the time the caller sees it |
| `pageAgeSeconds` | an **upper** bound on the code's age and never a lower one     |

That last one is the honest half. A page loaded four seconds ago can only hold a four-second-old
code; a webmail tab open for six hours reports six hours, which correctly refuses to reassure.

**`low` confidence cannot occur on this lane.** The only route to it is `fromShortcode`, and a page
has no sender to corroborate with — so a digit run with no keyword near it yields nothing at all
rather than a weak match. That is a stricter tool than the Messages one, not a looser one.

**What the gate does NOT buy, and docs/passwords.md now carries the table.** It reads a code a
_website shows_. It does not reach Passwords.app, whose four lanes are all closed and stay closed,
and it never returns a password or a card number whatever it is set to.

### The version is the fourth cause of silence

Both halves of this lane ship inside one app bundle, so they are always the same build — except for
one window that Sparkle opens on every update. **Replacing the app swaps the appex immediately, but
an already-open tab keeps running the content script it loaded before.** That script is orphaned:
it cannot reach its own runtime, so it answers no poll and writes no capture. From the server it
looks exactly like "the extension is not allowed on this site", and the fix is completely different.

So everything the extension writes now carries `extensionVersion`, taken from
`browser.runtime.getManifest().version`. On a timeout the server looks for a capture of that URL; if
one exists stamped with a version that is not its own, it appends the real diagnosis — reload the
tab — to the three ordinary causes. With no capture it adds nothing, because a page that was never
allowed and a page whose capture aged out look identical from here, and a guess would send somebody
reloading tabs to fix a grant they never gave.

That only works because the manifest version tracks the app. **It did not.** `manifest.json` said
`1.0` while the appex around it said 1.6.0 — the bundle version comes from `MARKETING_VERSION` at
build time, so Safari and `pluginkit` always showed the right number and nothing ever surfaced the
stale one. `scripts/generate-version.mjs` owns the field now, with `make version-check` failing on
drift like every other copy. One wrinkle it has to handle that semver does not: MV3 allows only one
to four dot-separated integers, so a pre-release suffix is dropped rather than copied — `1.7.0-beta.1`
in the manifest would make Safari reject the whole thing.

### Duplicate copies are the fifth cause, and heartbeats tell the causes apart

Seen 2026-10-27/28. Nothing was captured on any site from 14:44 UTC until the next morning, every
`page_elements` timed out, and diagnostics said `"working": true` beside a newest capture 7.5 hours
old. Observed, from the unified log, `lsregister -dump` and Safari's Extensions pane:

- At 15:45 local the Debug app in `apps/apple/.build` ran Sparkle (its preferences had
  `SUEnableAutomaticChecks = 1`) and installed the 1.32.0 release over itself. That made a second
  notarized `Cupertino.app`, registering `io.mgcrea.cupertino.SafariExtension` a second time. The
  last capture was 70 seconds earlier.
- Safari then asked launchd about once a second for `io.mgcrea.cupertino.debug.SafariExtension`'s
  native service, which no longer existed (`No such process`). A Debug copy of the extension was
  loaded, polling, and could store nothing.
- Settings › Extensions showed two "Cupertino" rows, both ticked, both 1.32.0, the selected one
  allowed on all websites. So neither "switched off" nor "not allowed on this site", which is what
  every message said, was true.
- Quitting and reopening Safari alone fixed nothing: the new Safari never launched either native
  handler. What fixed it was unregistering every other copy (the Sparkle-converted Debug app, a
  `.build/Release` copy with a broken appex signature, an empty bundle left in `$TMPDIR`, and eleven
  stale Debug registrations) and then relaunching Safari. Which copy was decisive is not isolated.

Two changes came out of it. A Debug build no longer runs Sparkle at all (`UpdateController.start`),
and `make app` removes the standalone Debug appex as well as the one inside the app, then registers
the trimmed app again so LaunchServices stops listing its plugin.

The other is the reason `working` could lie. **Captures cannot tell a dead extension from an idle
one**: they are written when a page loads, so seven hours of silence reads the same whether the
extension is broken or nobody opened an allowed page. Every allowed page already polls the handler
for commands, so the handler now stamps a heartbeat on each poll, one file per origin under
`heartbeat/` beside `pages/`, rewritten at most every 5 s and pruned at the capture TTL. The origin
is the page's own `location.origin`, so it serializes exactly as the server's `new URL(url).origin`
does, and no full URL is kept.

Diagnostics now report `state`: `never-ran`, `never-captured`, `stale`, `capturing`, or `answering`
(a heartbeat in the last 30 s, which covers a hidden tab's 10 s poll). `working` is true only for
`answering`, or for `capturing` from an extension too old to write heartbeats. A timeout or a
`read_page` miss says which of three cases it is: no page polling anywhere (a stopped background
worker or an extension not running, so reload the tab first, then check for a second Cupertino row
and relaunch Safari), other sites polling but not this one (this site's
permission, or a tab not reloaded since it was allowed or since Cupertino was updated), or this
site polling but no page on this exact URL taking the command.

A timeout also knows when its command went out, and that matters for the first half minute after
a change. A heartbeat counts as answering for 30 s and a command waits 12, so the last heartbeat
written before a site was set to Deny, or before the extension was switched off, still looked live
to the next timeout. When the wait was long enough for every running page to poll (11 s: a hidden
tab's 10 s poll, plus slack; the handler always rewrites a heartbeat older than 5 s), only pages
that polled during it count. A site that stopped just before is named as having stopped ("its
permission for this site was just withdrawn"), and no page polling at all during the wait names
the three causes it cannot tell apart: a stopped background worker, the extension switched off, or
the tabs closed. The live read's 2.5 s wait is too short for that, so `read_page` misses keep the
plain reading.

Open pages can also go silent with the extension on. Measured 2026-11-20 in Safari's log: the
handler saw one poll every 10 s until 09:28, then requests only in bursts right after Safari
started the extension's service worker, each ending within 30 to 90 s at `disableWorkers`. From
09:39:50 nothing reached it, with the geneanet tab open and in front and swap nearly full. The
2026-11-07 stops looked the same, and the time limits added then keep a tab's loop running but
cannot wake a worker Safari has stopped. A reload brings it back for a while. Nothing on disk tells
this apart from the extension being switched off, so every no-poll timeout names the stopped worker
and says to reload the tab first. The one case it can name is a capture taken more than 15 s after
the last heartbeat of its own origin (a hidden tab's 10 s poll plus the 5 s heartbeat interval). A
capture travels the same worker to the same handler as a poll, and the page that sent it polls
straight after, so the extension is on and that page's polls are what got lost. That timeout says
"The extension is on" and sends no one to Settings. It is the capture's own origin, not the newest
poll anywhere, because a page whose `location.origin` is `"null"` (a `file:` page, or one served
with a CSP sandbox) captures but is never stamped, and against another site's old heartbeat it
would look like lost polls while it polls fine. A capture and a last poll from the same page load, as at 09:39:50,
are also what switching it off looks like, and get the general reading.

Measured live 2026-10-28, on a notarized build of `8b75ea9` installed in `/Applications`, with a
Bing tab in front and Hacker News behind it:

- Healthy: `state: answering`, `answeringOrigins` both sites, `page_elements` answered on HN.
- HN before it was reloaded: its tab still ran the extension from before the reinstall, wrote no
  heartbeat, and a timeout said "running — pages on www.bing.com are answering — but not on
  news.ycombinator.com". The capture-version check did not fire because the reinstall kept the
  version at 1.32.0; across a real update it names the stale tab first.
- Bing set to Deny in Settings › Websites, tab reloaded: the reload wrote no capture, and once the
  last heartbeat aged out the timeout said "running — pages on news.ycombinator.com are answering
  — but not on www.bing.com: it is not allowed on this site". The first timeout, inside the half
  minute, still said "running on www.bing.com right now, so it is allowed there", which is what
  the timing rule above fixes.
- Extension unticked in Settings › Extensions: `working: false`, `answering: false`, with `state`
  still `capturing` from four captures under 30 minutes old. The timeout said "No open page has
  polled the extension in the last 30 seconds, on any site". This is the 2026-10-27 shape, which
  used to read `working: true`.

What heartbeats still cannot tell, past that first half minute: an extension switched off from one
allowed on no open page. Neither writes anything, and whether it is enabled is a switch in Safari
that the server cannot read (the containing app could, through `SFSafariExtensionManager`; nothing
asks it yet).

Two page types were suspected and cleared, measured 2026-10-28 on Gallica with the extension
healthy. A Cloudflare challenge ("Just a moment...") replaced itself with the real page in a
background tab, and the stored capture was the real page, taken after it. Safari's viewer for raw
XML (`/SRU?…`) is an HTML page with a body: the content script runs there and a live read returns
the viewer's "This XML file does not appear to have any style information" banner followed by the
tree as text.

### The toolbar popover

Clicking Cupertino's icon in Safari's toolbar opens a popover about the tab in front (design:
`docs/superpowers/specs/2026-11-20-safari-popover-design.md`). It exists for the stall above: on
2026-11-20 the person looking at the geneanet tab had no way to see that it had stopped answering,
or that an agent had left a recording armed on it.

It asks the tab's own content script with `tabs.sendMessage`, which does not go through the
background worker, so it still answers when the worker is what stopped. The content script keeps,
per page load, when a poll last came back with the handler's reply, how many failed since, and when
its pump started. From that the popover shows one of five states:

- **Ready**: a successful poll within 15 s.
- **Connecting**: no successful poll yet, and the pump started less than 15 s ago, so the tab just
  reloaded and the worker may be starting cold.
- **Stalled**: neither, with how long since the last check-in, and Reload tab.
- **Not here**: the page did not answer within 1.5 s. Either the site is not allowed, or the tab
  was open from before the extension was turned on or updated (a content script from before this
  build has no listener), or Safari runs no extensions on the page. Reload tab.
- **No tab**: the window shows none.

Below that, it shows the tab's network recording, armed or stopped with records still held, with
Stop and Clear. Stop keeps what was recorded, and agents can still read it until the page reloads,
so a stopped recording with records stays shown, with Clear. Last comes "What agents did here", the
page's last ten commands as a time, a verb and an element's label. Cookie reads are listed too:
`background.js` answers them without the page, and leaves the page a note (`ran`: the command and
whether it worked) on the poll reply.

It never shows page text, HTML, a field's value, a cookie, or a request's URL, body or id, and the
list never holds what a fill typed. It answers only the extension's own popover: `sender.id` must be
the extension's and `sender.tab` absent, so nothing in a tab and no other extension can read the
list or stop a recording. It adds no permission. `activeTab` was considered and refused: in Safari
it makes the click that opens the popover a temporary grant of that tab, which would let the
extension onto a site the person never allowed, just by looking.

Unmeasured, to check on the first notarized build:

1. `tabs.query({ active: true, currentWindow: true })` returns the tab's `id` with the current
   permissions, and `tabs.sendMessage` reaches the content script while the background worker is
   stopped. Nothing known causes the stop on demand, so the stalled case stays open until a stall
   happens on its own.
2. `tabs.reload(id)` works with no `tabs` permission.
3. What clicking the icon does on a site the extension is not allowed on: Safari may show its own
   permission prompt instead of the popover.
4. What `sender` looks like for a message from the popover (`id` set, no `tab`).
5. Whether opening the popover wakes the background worker. Nothing relies on it.

### Not verified end to end

The server half is tested against a fake extension — 17 tests covering the command shape, the page's
own refusals, the timeout message, the command being taken back, and that `includeCodes` reaches the
wire from CONFIG rather than from anything a caller can pass.

**The extension half is no longer only `node --check`.** `test/content-script.test.ts` evaluates
`actions.js` in a `node:vm` against a hand-rolled DOM stub — 39 tests over field classification and
the code scan, including a negative control that serialises the whole payload and asserts no secret
fixture string appears anywhere in it. That is the assertion which survives someone adding a new
output field later. It is not jsdom: this package depends on the MCP SDK and zod and nothing else,
and a DOM implementation pulled in for one file would be a bad trade.

What still cannot be tested from here is everything that depends on a REAL DOM and a real Safari:
whether the `TreeWalker` filter skips what a live page actually nests, and what the scan costs on a
large single-page app.

**It cannot be more than that from here.** Safari will not list an extension whose container app is
not notarized and stapled, so exercising this needs a full `make build-release` and an Apple round
trip — and installing over a running Safari can crash it. The first real run is the one that says
whether a content script sharing an isolated world really does see `cupertinoRunCommand` across two
files, and whether one second is a poll rate anyone can live with.

## Network capture

What a page FETCHED, as a third thing the extension lane can answer next to what it contains
(`read_page`) and what can be done on it (`click`, `fill`). Design:
[the network capture spec](superpowers/specs/2026-10-20-safari-network-design.md). Three tools,
`apple_safari_network_record`, `_list` and `_get`, behind their own gate, `allowNetwork`
(`APPLE_SAFARI_ALLOW_NETWORK`, off by default).

### The lane

A recorder in the page's own JavaScript world wraps `fetch`, `XMLHttpRequest` and the console while
a tab is armed, and hands each record to `network.js` in the isolated world, which keeps a ring
buffer for that page load and answers three commands (`netRecord`, `netList`,
`netGet`) through the same command channel the click lane uses. Arming is opt-in per tab, is kept in
`sessionStorage` so it survives a reload, and carries an expiry (15 minutes by default, 120 at most)
so a forgotten recording does not wrap a page all day. Request ids are `<pageToken>-r<n>`, the
element-id rule again: an id names the page load that recorded it, and a stale one is an error
instead of another tab's record.

**How the recorder gets into the page.** Not through the manifest: Safari ignores `"world": "MAIN"`
on a `content_scripts` entry and on `scripting.registerContentScripts` alike, and runs both in the
isolated world (measured below). So `network-hook.js` is still a manifest content script, but only
as the source provider: in the isolated world it wraps nothing and leaves its recorder as a string,
and `network.js` injects that string into the page as an inline `<script>` element, then removes the
element. It does so only when the tab is armed, at load under a valid arm flag or on
`network_record start`, so an unarmed tab gets no script at all. An expired or unreadable flag is
deleted at load by `network.js` itself, since the hook that used to delete it is no longer in the
page to see one. If `<html>` does not exist yet at `document_start`, the injection waits for it
(a one-shot `MutationObserver` on the document) rather than appending to the document itself, and
`hook.injectionDetail` says it was deferred.

A page whose Content-Security-Policy refuses inline scripts is meant to get the same file by URL
instead (it is listed in `web_accessible_resources`). **That fallback is unmeasured**: no page with
a strict CSP was tried in Safari, so whether Safari lets a page load a `safari-web-extension://`
script past its `script-src` is not known. The unit tests cover what the extension does in each
case, not what Safari does. If it works, the load is asynchronous, so the page's first requests can
go out before the recorder is there, even after `reload: true`; if it does not, `hook.injection`
ends at `blocked`, or stays at `src` with no `"main"` in `hook.worlds`. `status` reports which
happened as `hook.injection`: `inline`, `src` (the fallback was asked for), `blocked` (the URL load
failed too), `unavailable` (no source), or null (nothing attempted). The background worker is a
plain relay again, and the extension no longer asks for the `scripting` permission.

A body is pulled in chunks (`APPLE_SAFARI_NETWORK_CHUNK_CHARS`, 262,144 by default) because one
native message cannot carry a multi-megabyte response. Only `jsonPath`, `decode` and `saveAs` need
the whole body; an inline read pulls the chunks covering its window.

### Why it is a gate of its own

It is a read, so it is not behind `allowWrites`, and it is not folded into `allowCodes` because a
signed-in page's traffic is session material rather than one short-lived string. Off, the tools do
not exist. `reload` (re-runs the page) and `saveAs` (writes a file) additionally need
`allowWrites`, and the client refuses them with a message naming `APPLE_SAFARI_ALLOW_WRITES`.

### Limits, stated plainly

- **Bodies are not redacted.** Headers are masked by name (`authorization`, `proxy-authorization`,
  `cookie`, `set-cookie`, anything containing `token`, `secret`, `api-key` or `apikey`), in the
  page and again in the server. A body has no names to match, so it comes back as the page saw it.
- **URLs are not redacted either.** They are returned in full, query strings included, so a
  signed link or a token passed as a parameter comes back as the page sent it.
- **Top frame only.** No subframes, no web or service workers, no WebSockets, and no bodies for
  `<img>`/`<script>`/`<link>` loads (resource timing lists their URLs and timing, never their bytes).
- **Page memory only.** Records live in the page and die with the load; nothing is written to disk
  except an explicit `saveAs`. The buffer holds 1,000 records and 50 MiB of bodies, bodies are
  evicted before records, and `dropped` says so.
- **A strict CSP costs the first requests, if it works at all.** On a page that forbids inline
  scripts the recorder is asked for by URL, which is unmeasured in Safari (see above). If it
  arrives, it arrives late, and what the page fetched before then is not recorded.
- **A page can arm itself** by writing the arm flag into its own `sessionStorage`. The expiry is
  clamped to the 120-minute maximum and the data leaves the tab only when an agent asks. Closing it
  needs a nonce the page cannot read; that is deferred, and recorded in the spec.

### Measurements

Measured 2026-10-21 on Safari 26 / macOS 26, against the notarized builds of 385bb73 (the first
row's negative), 1a82e34 and 5d33ea0, on localhost test pages and on the one production site this
feature was built for. Four of the spec's five "Measure first" probes are settled. The fifth, the
native-message ceiling, is measured only as "the default works". The CSP fallback, which the
injection change added after the spec, is not measured at all; its row is here so that stays
visible.

| Probe                                       | Result                                                                                                                                                                                       | What the build does about it                                                                                      |
| ------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------- |
| Getting the hook into the page              | **Inline `<script>` works**: `worlds: ["isolated","main"]`, `injection: "inline"`. Manifest `world: "MAIN"` and `registerContentScripts` MAIN are both **ignored**; both copies run isolated | `network.js` injects the hook as a page `<script>` on armed tabs; the registration and `scripting` are gone       |
| Native-messaging payload limit              | **262,144 chars per chunk works**: a 1.3 MB emoji-heavy body came back byte-identical in 5 chunks, about 1.1 s per chunk. **Ceiling not measured**                                           | the default stays at 262,144 (see below)                                                                          |
| `CustomEvent` string `detail` across worlds | **Yes**, both directions                                                                                                                                                                     | nothing: the hook sends strings, and this confirms the choice                                                     |
| `PerformanceResourceTiming.responseStatus`  | **Not supported**                                                                                                                                                                            | `resource` entries carry no status, and `failed` cannot see them                                                  |
| The target PDF site (`app.immo-sign.com`)   | **XHR**, JSON with the PDF as base64 at `data.signedFile`; **no CSP**, so inline injection works                                                                                             | the recipe works end to end: `jsonPath: "data.signedFile"`, `decode: "base64"`, `saveAs` gave a valid 11-page PDF |
| The CSP `src` fallback                      | **Unmeasured.** No page with a `script-src` that refuses inline scripts was tried; the target site has no CSP, so the fallback never ran live                                                | the fallback ships and is reported as `src`/`blocked`; docs and tool descriptions say it is unverified            |

**Injection, the negative first.** On 385bb73 `status.hook` came back `installed: false` with only
`"isolated"` among the worlds, across several reloads, while the background reported its
registration as made. A test page listening for the events itself saw, from the page's world, no
`window.__cupertinoNetHook` and a native `fetch` and `XMLHttpRequest.prototype.send`, yet received
`cupertino:net-ping` once and `cupertino:net-ready` twice. So the registered copy did run, in the
wrong world, and the events do cross between worlds. The inline injection that replaced it reported
`["isolated","main"]` and `inline`, and recorded localhost fetch, XHR and console correctly.

**Why the chunk ceiling is unmeasured.** Finding it means restarting the server with a larger
`APPLE_SAFARI_NETWORK_CHUNK_CHARS` until a chunk fails. The server the extension talks to is the one
the Cupertino app spawns, and its environment cannot be changed from a shell; a server launched from
a shell instead cannot reach the extension's container at all (macOS app-data protection refuses it
with `EPERM`). So the default is kept: it is measured to work, and at about a second per chunk a
10 MiB body is a few dozen round trips, which is slow but not broken.

**Why a chunk cost a second, when the spec expected one round trip.** The page does poll again at
once after running a command, but the server wrote the next chunk's command only after it had
collected the last answer, which it used to check for every 150 ms. By then that immediate poll had come
back empty, and the page was waiting out its one-second interval. So each chunk paid the interval,
not the channel. `networkGet` now keeps up to four chunk commands queued behind the first, which
the page drains back to back; when a slice comes back one unit short (the page will not split an
emoji), the queued ones start one unit late, so they are dropped and queued again from where the
body really is. The server now checks for results after successive waits of 20, 40 and 80 ms,
then every 150 ms. The new per-chunk cost is **unmeasured**: it needs a notarized build and the same
1.3 MB body.

**An XHR is reset between `load` and `loadend` on a real Angular app.** On the PDF site (Angular 18
`HttpClient` with zone.js) every XHR was first recorded as `status: 0, "Network error"` while the page
rendered all its data. Each request's trace read `["readystatechange 4/200","load 4/200","loadend
0/0"]`: something resets the request after DONE (an `abort()` or `open()` there sets status 0 and
drops the response without an event of its own) before `loadend` is dispatched. That is why the hook
snapshots status, headers and body at `readystatechange`/`load` and only finalises at `loadend`, and
why XHR entries carry `trace`. With that, every request on the site recorded as 200 with its body.

**Two refusals behave as designed.** A request id from before a reload is refused with the "since
gone" message, after the action timeout. A `saveAs` onto a name that already exists refuses without
`overwrite: true`.

## Reading cookies

`apple_safari_cookies` lists the cookies Safari would send to an open page, **HttpOnly ones
included**, and saves named ones to a file, so a signed-in session can be handed to a local tool
without the user copying it out of Safari by hand. The case that asked for it is
`mcp-yahoo-finance`, which needs `A3`, `T` and `Y` from a signed-in finance.yahoo.com tab. The brief
said all three were HttpOnly; measured, `A3` and `T` are and `Y` is not (see below). Two HttpOnly
logins are still two cookies nothing else here can reach.

### Why the extension, and why its background worker

Nothing else here can see an HttpOnly cookie. A page script cannot, by definition. The network
tools mask `cookie` and `set-cookie` and record only the page's own fetch and XHR calls, so the
cookies the browser attaches never pass through them. Safari's cookie store is a file behind Full
Disk Access. What does see them is `browser.cookies.getAll({url})` in the extension, which needs the
`cookies` permission and host access to the site.

That API exists only in the background worker, which is also the right place for it on its own
merits: an HttpOnly cookie is one the page's process is never handed, and a content script runs in
that process. So the command still travels the ordinary channel (the handler gives it to a page
polling on its URL, which ties the read to an open page on a site the user allowed), but
`background.js` takes it out of the poll's reply on the way back, reads the cookies itself, and
files the result with native. The page never sees the command. An extension older than this ships
it on to the page, whose runner answers "Unknown action", and the server turns that into "update,
check the extension is enabled, and reload the tab".

### Gated twice, and why the flag alone is too weak

`APPLE_SAFARI_ALLOW_COOKIES` decides whether the tool exists, like the other read gates, and is not
folded into `allowWrites` (it is a read) or `allowNetwork` (it reaches what that lane masks, the
session itself). But a login cookie is the login, so a flag alone would let any agent take any
signed-in session in the browser, the bank's as readily as the one the user meant.

So `APPLE_SAFARI_COOKIE_HOSTS` decides which sites: comma-separated registrable domains
(`yahoo.com`), each covering the domain and its subdomains on a label boundary, so `yahoo.com`
matches `finance.yahoo.com` and never `notyahoo.com`. Empty, the default, refuses every page. The
check runs in the server before any command is written, so a refused host costs the browser nothing
and tells it nothing, and the refusal names the setting. An entry with no dot is set aside and shown
as `ignoredHosts` in diagnostics, since `com` would open a whole TLD. **There is no public-suffix
list**, so `co.uk` is not caught; the setting is the user's, and the docs say not to list one.

Under both sits Safari's own per-site grant, since the read runs in the extension.

### No value inline, and the file a local tool reads

A tool result goes into the conversation, which is the wrong place for a session. A listing returns
name, domain, path, `secure`, `httpOnly`, `sameSite` and `expires` (null for a session cookie), and
asks the worker for no value at all, so none crosses the channel. The server also drops a `value`
the worker sent anyway.

To get values out, `names` plus `saveAs` sends the names as `valuesFor`, and the worker lets out a
value only for those. The server writes them through core's `writeConfinedFile` into
`APPLE_SAFARI_DOWNLOAD_DIR`: a bare filename, mode 0600, never over an existing file without
`overwrite: true`, and only with `allowWrites`. The result gives the path, the names and the byte
count. `saveAs` without `names` is refused, so the file holds the session asked for and not every
tracker the site set beside it, and a name the page lacks writes nothing and says which.

**The format is chosen for the consumer.** The file is the `Cookie` header's VALUE,
`A3=…; T=…; Y=…`, in the order asked for, with no `Cookie:` prefix and no trailing newline.
`mcp-yahoo-finance` takes `YAHOO_FINANCE_COOKIE` as exactly that string and splits it on `;\s*`, so
a prefix would make the first pair `Cookie: A3` and a newline would land in `Y`'s value. A value
holding `;` or a control character would break the line, so it is refused (naming the cookie, never
the value) rather than escaped. Two cookies with one name are both written, longest path first, as
a browser sends them.

**What the values cross on the way.** The worker's answer for `saveAs` is a result file in the
appex container, like every other answer: written by the handler, deleted by the server as it
collects it, and pruned after 60 s if nobody does. It holds only the named values. Values are never
logged, never in an error, never in diagnostics (which shows the flag and the host list), and the
tests use obviously fake ones.

### The permission change

The manifest asks for `cookies` beside `nativeMessaging`. There is still no `host_permissions` entry
and so no new `<all_urls>` grant: the read relies on the same per-site access the content scripts'
`matches` already ask for.

**This was expected to make Safari ask the user to approve the extension again. Measured, it did
not.** Installing the build that added it over 1.34.0 left Cupertino ticked in Settings ›
Extensions, with the same permissions text as before ("can read and alter webpages you visit and
see your browsing history on all websites"; nothing about cookies), no prompt anywhere, and
`browser.cookies` working on the first call.

That first install kept the version at 1.34.0, which is not what an update does, so it was measured
again the way users get it: the official 1.34.0 from GitHub reinstalled (extension asking for
`nativeMessaging` only), Safari opened on finance.yahoo.com and quit, then the notarized 1.35.0
release commit installed over it with the appex and manifest both at 1.35.0. **Safari kept
Cupertino ticked under the new version too.** The tool then answered through the app on the first
try (below). An in-place install is not Sparkle's replacement, which remains unmeasured; if a future
Safari does disable the extension, the worker has no `browser.cookies` and the tool says so.

### Measured

2026-10-30, Safari 26 on macOS 26, a notarized build of this branch installed over 1.34.0, the server
started from a terminal with Full Disk Access with `APPLE_SAFARI_COOKIE_HOSTS=yahoo.com` (the app
could not pass a host list then; see "In the app"), on a signed-in `https://finance.yahoo.com/` tab
in front. That build read Safari's default cookie store, which was right here only because the tab
was in the profile the default belongs to; see "The default store is one profile's, not the tab's".

| Check                                  | Result                                                                    |
| -------------------------------------- | ------------------------------------------------------------------------- |
| Listing                                | **17 cookies in 909 ms**, one round trip                                  |
| HttpOnly visible                       | **Yes**: `A3`, `T`, `A1`, `F`, `OTH`, `dflow` all `httpOnly: true`        |
| `Y`                                    | present, **`httpOnly: false`** (secure, `no_restriction`)                 |
| Host access                            | the per-site grant from the content scripts' `matches` was enough         |
| `www.google.com` (not listed)          | refused before any command, naming `APPLE_SAFARI_COOKIE_HOSTS`            |
| `saveAs` `A3`, `T`, `Y`                | 684 bytes, mode 0600, three pairs in order, no prefix, no newline         |
| Any value in anything the server wrote | **none**, checked by searching its whole stdout and stderr for each value |

**What Safari's `cookies` API does, set against Chrome's.** The shape matches Chrome's: `sameSite`
comes back as `no_restriction`, `lax` or `strict`, `expirationDate` in whole seconds, and `domain`
with a leading dot for a domain cookie (`.yahoo.com`) and without one for a host-only cookie
(`finance.yahoo.com`). The difference is host access: Chrome's MV3 `cookies.getAll` needs
`host_permissions` for the site, and content-script `matches` do not grant it. Safari treats the
site the user allowed for the content scripts as granted for this API too, which is what lets the
manifest add no host permission at all.

**Still unmeasured:** a session cookie's `expires: null` against a real one (all 17 here had an
expiry), and a Private Browsing tab.

### The default store is one profile's, not the tab's

**Shipped wrong in 1.35.0 and fixed after it.** The read passed no `storeId`, on the assumption
measured above that the default store was the page's. It was, for a tab in the profile the default
belongs to. Reported 2026-10-30: a Yahoo session saved from a signed-in tab was refused by Yahoo
(403, "Unable to authenticate user against member profile"), every login cookie carried an expiry
from a sign-in two weeks old, and after signing out and in again the saved file was byte-identical.

Measured the same day with a diagnostic that ships with the fix: `probe: "<name>"` on
`apple_safari_cookies` lists every copy of one cookie in every store the API names, which store
holds the tab that answered, and each value as the first 8 hex of its SHA-256, hashed in the worker.
Two tabs on `finance.yahoo.com/portfolios/`, one in the Personal profile and one in Maker:

| Read                          | Personal tab                                   | Maker tab                                      |
| ----------------------------- | ---------------------------------------------- | ---------------------------------------------- |
| `getAllCookieStores()`        | `persistent-2` (holds the tab), `persistent-1` | `persistent-3` (holds the tab), `persistent-1` |
| `getAll` with no `storeId`    | `persistent-1`: `T` `8be5fd0a`                 | `persistent-1`: **the same `T` `8be5fd0a`**    |
| `getAll` with the tab's store | `T` `8be5fd0a`                                 | **no `T`**, and an anonymous `A3` of its own   |

So `storeId` is honoured, each profile is its own store, and a read with no `storeId` answers from
`persistent-1` whichever profile asked (here it tracks Personal). A tab in any other profile got
Personal's session, and a sign-in there changed nothing the tool read. In the Personal tab itself
the view followed a sign-out and sign-in live: `T` went `b77826bb` → `8be5fd0a` and `A3`/`A1`
`aef0d73d` → `e2079e60`, each re-stamped with the sign-in second, while `Y`, Yahoo's long-lived
browser id, kept its value. Two other things the probe showed: `getAllCookieStores()` lists only the
asking tab's store and `persistent-1`, never every profile's, and there was one copy of each name,
on `.yahoo.com/`, with no partition key.

**The fix reads only from the store whose `tabIds` holds the tab that polled**, and refuses, naming
the profile as the cause, when no single store does or the browser cannot list them. It never falls
back to the default, which is another profile's session for every tab outside it. The result names
the store as `store`; one from an extension older than this is `null`, and the tool says those
cookies may be another profile's. Two tabs on one URL in two profiles are still answered by whichever
polls first, and `store` says which; the tool description tells the caller to keep the page open in
one profile.

### In the app

The live run above had to start the server from a terminal, because the app handed its servers
on/off gates only and had no way to pass a host list. It now has one: Safari's surface carries a
**Read cookies** gate (`allowCookies` in `surfaces.json`) with a **Sites** field under it. A gate
may declare a `value` (an env suffix, a label and a placeholder), stored beside its switch as
`gate.<surface>.<id>.value`, and `ServerLocator.gateValues` passes it as `APPLE_SAFARI_COOKIE_HOSTS`
**only while the switch is on**, trimmed, and not at all when empty. So switching the gate off is
the whole of switching the tool off, whatever is still typed. The field is disabled, not hidden,
while the switch is off. It is stored on Return or when the field is left. A site added reaches
servers started after that, as a gate switched on does. A site removed stops the servers that were
started with it, as a gate switched off does (`SpawnConfig.narrowing`); until 2026-12-26 they kept
it until they restarted. `make unit` and `make host-check` pin those rules.

Outside the app, a server an MCP client starts itself (npm, or `node packages/safari/dist/cli.js`)
takes both variables directly, but only from a process that can read the extension's container:
Full Disk Access, since a plain shell gets `EPERM` there.

**Measured through the app**, 2026-10-30, on the notarized 1.35.0 release commit, by speaking MCP to
the installed `cupertino-bridge --server=safari` with Read cookies ticked, `yahoo.com` in Sites and
writes on: the server (1.35.0) registered the tool, diagnostics showed `hosts: ["yahoo.com"]`,
`www.google.com` was refused naming the Sites field, the listing returned 17 cookies with `A3` and
`T` HttpOnly and no value, and `saveAs` wrote 684 bytes to `~/Downloads` at 0600, three pairs in
order, no value anywhere in what the bridge returned.

## Still open

- ~~**Reading List counts.**~~ Measured: 6 folders, 200 leaves, tree depth 2. The Reading List
  holds **164 items, 138 of them unread** and 154 carrying preview text. That 84% unread rate is
  the finding that justifies a Reading List tool at all — it is a queue people add to far faster
  than they drain, so "what have I saved and not read" is a real question with a large answer.
- ~~**The `visit_time` epoch.**~~ Confirmed **apple-seconds** (latest visit 2026) on the re-run, as
  expected. The probe bug that reported nanoseconds is fixed — see [calendar.md](calendar.md) for
  that account. `packages/safari` detects the epoch from the store at open time anyway rather than
  hardcoding this result, because the failure mode is a date that is well-formed and wrong by 31
  years, which nothing downstream can notice.
- **What the codes scan COSTS on a real page.** Unmeasured, and the poll budget is about a second.
  `probe-safari.mjs` is the wrong instrument — it measures the file lane. The cheap fix is to have
  `findCodes` return `scanMs` beside `scannedAt`, so the first notarized run reports it rather than
  the number being guessed at now.
- **`all_frames: false`** means a code inside a cross-origin iframe — common for hosted auth widgets
  — is invisible to both the field read and the text scan. Flipping it multiplies the poll rate by
  the frame count, which is a separate decision with a measurable cost, so it is recorded rather
  than made.
- **The extractor's false-positive rate over PAGE TEXT.** The table in `packages/core` is
  SMS-shaped: short machine-written notifications. A web page is a far richer source of digit runs,
  and the 400-character cap that did a lot of the work there is now partly substituted by
  excerpting. The heuristic is **reused, not re-validated**, and the first notarized run against
  real webmail is what would validate it.
- **Whether Safari AutoFill ever writes a code into page TEXT** rather than only into the field. If
  it does not, the AutoFill case is closed by construction as well as by policy.
- **`Downloads.plist`** — 9,431 bytes, still unexamined. `packages/safari` reports its presence in
  diagnostics and never parses it.
- **`CloudTabs.db`** — absent here, so tabs open on other devices are unmeasured.
- ~~**Writes.**~~ Built, for two verbs — see "Writes, built" above. What remains open is narrower
  and is listed there: the JXA idioms are reasoned rather than observed, and
  `scripts/probe-safari-write.mjs` is the instrument that closes that.
- ~~**No history schema fixture captured.**~~ Captured:
  `packages/safari/test/fixtures/safari-history.sql`, schema only, replayed by
  `packages/safari/test/store.test.ts`. Every open question it was meant to settle came back the
  way the code had guessed — the join column is `history_item`, the primary key is `id`, and
  `url TEXT NOT NULL UNIQUE` — and all three are now pinned by tests.

  Two things the guess had NOT anticipated. `history_items.id` is `AUTOINCREMENT`, so rowids are
  not reused and the reuse hazard `packages/messages` designed against does not exist here; the
  URL ref stands on the cross-lane identity argument alone, which is what it always rested on.
  And `history_visits` carries a **`synthesized`** flag, which Safari's own
  `history_visits__last_visit` index orders by. What it means is unmeasured, so nothing in
  `packages/safari` filters or ranks on it.

- **What `history_visits.synthesized` means.** Plausibly redirect intermediates or otherwise
  non-navigational rows. It is in Safari's own last-visit index, so it is load-bearing for Safari;
  until it is measured, treating it as either would change which visit counts as "the last one" on
  the strength of an assumption.
- **`history_items_to_tags` / `history_tags`** — two tables the probe writeup never mentioned and
  this server does not read.
