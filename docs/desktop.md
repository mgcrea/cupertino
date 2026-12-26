# Driving apps natively: what an Accessibility surface would cost

Phase-0 probe for the proposed `desktop` surface — a generic UI driver over the Accessibility API,
the macOS analogue of what WebDriverAgent gives `mcp-ios-device`. Measured on **macOS 26.6 (Darwin
25.6.0), Swift 6.3.3, 2026-09-05**, by [`scripts/probe-desktop.swift`](../scripts/probe-desktop.swift).

**Verdict: GO.** 27x cheaper per round trip than the lane this repo rejected, 86% of pressable
elements carry a stable name, and two of the three documents that closed this lane were measuring
something else.

The sentence above turns out to run both ways: [`simulator.md`](simulator.md) measures what this
surface reaches _inside_ an iOS Simulator window, which is an iOS app's own accessibility tree
bridged into the Mac's.

## The finding: every rejection measured the transport, not the API

This repo closed the Accessibility lane three times, on two different grounds:

| Where                         | Claim                                                         |
| ----------------------------- | ------------------------------------------------------------- |
| [`docs/safari.md`](safari.md) | "~206 elements at 33.6 ms a round trip, ~14 s, no bulk fetch" |
| [`docs/maps.md`](maps.md)     | "the Accessibility lane this replaced needed ~14 s"           |
| [`docs/safari.md`](safari.md) | "does not reach the page at all. Not slowly — **at all**"     |

Every one of those numbers came through `osascript` + JXA + System Events.
[`scripts/spike-maps-ax-write.mjs`](../scripts/spike-maps-ax-write.mjs) imports `osascript` from
`probe-kit.mjs` and drives `Application("System Events")`;
[`packages/mail/src/client/jxa/core.ts`](../packages/mail/src/client/jxa/core.ts) walks the composer
with `el.uiElements()` and `kids[i].role()` — one **Apple Event per call**, bounded at depth 6
purely to survive the cost.

So 33.6 ms is the price of an Apple Events IPC round trip, not the price of
`AXUIElementCopyAttributeValue`. "No bulk fetch" is a property of System Events. The lane was never
measured without that layer in the way.

## Measured

Every surface app that was running, one full-depth walk each, six round trips per node (role,
identifier, title, description, actions, children):

| Surface              | Nodes     | Walk        | Round trips | **ms / round trip** | Pressable | Anonymous | A role filter misses |
| -------------------- | --------- | ----------- | ----------- | ------------------- | --------- | --------- | -------------------- |
| safari               | 694       | 0.091 s     | 4164        | **0.022**           | 50        | 3         | 37 of 50             |
| mail                 | 510       | 0.327 s     | 3060        | **0.107**           | 61        | 12        | 14 of 61             |
| calendar             | 222       | 0.224 s     | 1332        | **0.169**           | 65        | 4         | 52 of 65             |
| maps _(card staged)_ | 160       | 0.177 s     | 960         | **0.185**           | 131       | 3         | 113 of 131           |
| reminders            | 203       | 0.673 s     | 1218        | **0.552**           | 53        | 11        | 26 of 53             |
| notes                | 9770      | 37.088 s    | 58620       | **0.633**           | 20        | 8         | 4 of 20              |
| contacts             | 2401      | 65.356 s    | 14406       | **4.537**           | 25        | 15        | 12 of 25             |
| **total**            | **13960** | **103.9 s** | **83760**   | **1.241**           | **405**   | **56**    | —                    |

**27x cheaper per round trip than System Events**, and 86% of pressable elements (349 of 405) carry
an identifier, title or description rather than needing coordinates.

### Cost is counted in round trips, and that is not a pedantic distinction

A per-node figure is not comparable to 33.6 ms and quietly rewards a walker that reads less. This
walker spends six round trips a node; the same walk reported per node reads 7.4 ms and looks like a
failure. Per round trip it is 1.2 ms. **Any future measurement here must state which it is.**

### Batched desktop traversal, 2026-12-14

The production walker now batches role, identifier, title, description and (below the depth
limit) children. It asks for actions separately and batches remaining attributes on retained
nodes. The six-call figure above describes the original probe.

Run `make desktop-check`, then `apps/apple/.build/desktop-check --benchmark com.apple.finder`
from a process with Accessibility access and a Finder window open. The benchmark discards one
warmup per mode. It prints counts and times without logging window contents.

| Finder workload    | Original (0ecc2f2a) | Batched |
| ------------------ | ------------------: | ------: |
| Missing identifier |             2247 ms |  665 ms |
| Interactive tree   |             2675 ms |  890 ms |
| All elements       |             3769 ms | 1051 ms |

These are median wall times for five whole walks per mode, including window discovery and
excluding response rendering. The builds ran sequentially against a live tree of 1137–1141
nodes. Both found 249 interactive elements. The byte limit allowed 142 and 141 of those
elements respectively. Other apps may have different AX implementations and costs.

### The Maps card is the like-for-like comparison

`docs/maps.md` priced a place card at **~14 s** through System Events. Staged the same way — the
combined `maps://?q=<name>&ll=<lat>,<lon>` form, because a coordinate positions the map and a _name_
selects a place — the same card walks natively in **0.177 s**, and finds **131 pressable elements of
which 128 are named**.

That is the whole argument for this surface in one row.

### The spread across apps is 206x, and it is the real design constraint

Safari answers at 0.022 ms a round trip; Contacts at 4.537 ms. Same API, same machine, same run.
Electron and WebKit answer from an in-process cache; a native AppKit app with a large list does not.

**So a node cap does not bound the time.** 2401 nodes cost Contacts 65 s while 9770 cost Notes 37 s —
the smaller tree took nearly twice as long. Only a wall-clock budget bounds a walk, and the driver
needs one alongside the depth and node caps.

Where a depth cap would have to sit to keep a default response near 500 nodes:

| notes   | contacts | safari  | mail     | calendar · reminders · maps |
| ------- | -------- | ------- | -------- | --------------------------- |
| depth 3 | depth 4  | depth 9 | depth 10 | whole tree is under 500     |

## Against osascript, measured head to head

The numbers above compare native AX against figures this repo recorded earlier. This section
compares it against `osascript` run **today, on the same machine, against the same Maps place card**,
because "27x" was inherited and the honest question is what an agent actually gains.

The task is the one an agent really performs: _find the Favorite control and be ready to press it._

| Approach                                                      | Time        | Outcome                               |
| ------------------------------------------------------------- | ----------- | ------------------------------------- |
| JXA + System Events, per-node walk                            | **91.2 s**  | 323 nodes, 164 pressable              |
| JXA + System Events, targeted search                          | **24.9 s**  | **returned `null` — did not find it** |
| JXA + System Events, `entireContents` then one attribute each | **15.6 s**  | found it, index 79 of 322             |
| **`apple_desktop_find_elements`**                             | **0.148 s** | found it, with handle and click point |

**~105x against the best osascript approach**, ~600x against the naive one. Two runs of each, within
1% of one another.

Normalised per attribute read, which is the transport-independent number:

|                                        | per read                                                    |
| -------------------------------------- | ----------------------------------------------------------- |
| System Events                          | **47.4 ms** (15.27 s over 322 reads, bulk fetch subtracted) |
| Native `AXUIElementCopyAttributeValue` | **0.202 ms** (140 nodes x 6 attributes in 0.170 s)          |

**234x**, and it independently corroborates the 33.6 ms this repo measured years earlier by a
different route.

### "No bulk fetch" was wrong, and it does not matter

`docs/safari.md` blamed the cost partly on there being "no bulk fetch". There is:
`entireContents()` returned 322 element references in **0.33 s**. What it does not do is return their
attributes — every `AXIdentifier` is still its own Apple Event, which is where 15 of those 15.6
seconds go. The conclusion held; the stated reason did not.

### The reliability difference is not a speed difference

The targeted script — the one an agent would actually write, walking down looking for an
`AXIdentifier` — spent 24.9 seconds and **found nothing**. System Events enumerates a different tree
from the raw API: 322 elements where the native walk sees 140, and the identifier the native walk
reads off 102 of them is not reachable the same way down that path. An agent on `osascript` does not
get a slower right answer here; it gets a confident wrong one, and then writes another script.

### Context cost, which for an agent may matter more than latency

`find_elements` returned **474 characters** — one element carrying its handle, identifier, name,
role, rect and precomputed click point. The osascript path costs the script the agent has to author
before it can ask, plus whatever the script prints back, plus a retry when the tree is not shaped the
way it guessed. The byte cap above bounds the worst case at ~55,000 characters; the common case is
this.

## What this overturns elsewhere

### `docs/safari.md` — the page IS reachable, and this is the bigger correction

That document's strongest claim is that Safari page content is "an absence rather than a price",
evidenced by a System Events census of **ten elements, max depth 3, `AXWebArea` count 0**.

Measured natively against the same Safari, one window:

```
AXWebArea               1        <- docs/safari.md measured 0
AXLink                  26
AXHeading               17
AXStaticText with text  343 nodes, 10735 chars
total nodes             694
max depth               12
```

The page is there — 69x more elements than System Events exposed, and ten kilobytes of readable
text. `docs/safari.md` was right that the content exists and reasoned to the wrong door:

> "VoiceOver reads web pages, so the content is in the accessibility API — just not through this
> door."

Correct, and the door is `AXUIElement` rather than `AXManualAccessibility`. **This is the same
mistake as the cost figure, in a stronger form**: an absence really cannot be engineered around, so
stating one is a much more expensive thing to get wrong than quoting a slow number. `docs/safari.md`
needs amending, and `packages/safari` may have a read lane it was told it could not have.

### `docs/maps.md` — the role trap is worse than recorded

`docs/maps.md` found that filtering by role saw 15 pressable elements where there were 236. Re-tested
natively across seven apps, that trap is not a Maps quirk — it is the norm:

| Maps    | Calendar | Safari | Reminders | Contacts | Mail | Notes |
| ------- | -------- | ------ | --------- | -------- | ---- | ----- |
| **86%** | 80%      | 74%    | 49%       | 48%      | 23%  | 20%   |

Share of pressable elements a `role == "AXButton"` filter would miss. Maps reports 94 of its 160
nodes as `AXGenericElement`. The rule stands exactly as written: **ask what has `AXPress`, never what
calls itself a button.**

Re-measured 2026-09-07 across the 21 regular apps running on one Mac, and the table above is the
Catalyst half of the story. Maps 77%, Messages 83%, Calendar 75%, System Settings 68%: the misses are
`AXGenericElement`, `AXStaticText` and `AXHeading`, and no role list recovers them. In AppKit and
plain SwiftUI apps — Finder 17%, Mail 26%, four in-house SwiftUI apps 15–27% — most controls do say
`AXButton`, and widening the filter to the whole button family (checkbox, radio, pop-up, disclosure,
link) leaves one or two stragglers per app; Xcode goes from 60% missed to none. So "it is the norm"
above is true of Catalyst and overstated elsewhere. The rule does not change, for the reason that
survives the re-measurement: the stragglers are a clickable heading or a list row, exactly the
elements a caller cannot predict, and `pressable` costs nothing to ask.

## Traps found

**Counting nodes instead of round trips produced a confident NO-GO.** The first instrumented run
reported 7.3 ms "per element" against System Events' 33.6 ms — a 4x win, marginal enough to argue
about. The walker was spending six round trips a node and the report was dividing by nodes. The real
figure is 27x. Nothing about the measurement changed except what it was divided by.

**The census reported a superset as a subset.** `withIdentifier` counts every node; it was printed
indented under `pressable`, so Notes read "pressable 20 / carrying AXIdentifier 7394". Nonsense on
its face, and it would have been quoted.

**`-25205` and `-25212` are not errors.** A healthy 13,960-node walk produced 19,903
`attributeUnsupported` and 12,893 `noValue` — an element without that attribute, a leaf without
children. They outnumber the nodes. A driver that surfaces them as failures makes every working tree
look broken. Only two codes are worth reporting to a caller:

| Code     | Meaning                        | Treatment                                              |
| -------- | ------------------------------ | ------------------------------------------------------ |
| `-25211` | `kAXErrorAPIDisabled`          | No grant. Real setup message.                          |
| `-25204` | `kAXErrorCannotComplete`       | Busy, hung, or the messaging timeout fired. Retryable. |
| `-25205` | `kAXErrorAttributeUnsupported` | Normal. Silent.                                        |
| `-25212` | `kAXErrorNoValue`              | Normal. Silent.                                        |

`kAXErrorFailure` (`-25200`) also appeared, 30 times in 83,760 round trips. Rare enough to log and
not to model.

**A probe must not provoke the prompt, and must not rearrange the machine either.** Without the grant
this stops rather than calling `AXIsProcessTrustedWithOptions`, for the reason
[`docs/alternatives.md`](alternatives.md) gives — the prompt is attributed to the responsible process,
and granting a terminal the right to drive every app is the misattribution the project exists to
avoid. Staging the Maps card is behind `--stage-maps` for the weaker version of the same rule.

**The grant is on the responsible GUI ancestor, not on anything this repo ships.** An unsigned
`main.swift` in `/var/folders` answered `AXIsProcessTrusted() == true` by inheriting the editor that
started the chain. Homebrew's `node` is ad-hoc signed (`flags=0x2(adhoc)`, no team identifier), so a
grant resting on it dies at the next upgrade. **This is why `desktop` cannot be an npm package**, the
same argument [`docs/screen.md`](screen.md) makes for `screen`, and it is why every number here is
about the identity that ran the probe rather than about `Cupertino.app`.

## The write lane, proven — and four things it falsified

`docs/maps.md:619` left "a write half is now plausible and unbuilt". It is built and it works: a
place was saved and deleted end to end, driven entirely through `AccessibilityDriver`, addressing
controls by identifier and by name. Favourites were 26 before and 26 after, and the store is back to
where it started.

What the run cost the plan is that **almost every assumption `docs/maps.md` recorded about this
control was wrong**, and none of it was visible from a read-only tree dump.

The run itself is [`scripts/spike-desktop-maps-write.swift`](../scripts/spike-desktop-maps-write.swift),
kept because this is the one question a read-only probe cannot answer: settling it meant changing
something.

### 1. `FavoriteButton` does not write a favourite

Pressing it opens a **"Name This Location" sheet** — a text field, Cancel and Save. Nothing is
written until Save. Then the place lands as an **unfiled saved place** (`p1:c:` in the maps
surface's refs), and `ZFAVORITEITEM` never changes: `apple_maps_list_favorites` returned 26 before
the press and 26 after.

So the write this repo planned — press `FavoriteButton`, check `ZFAVORITEITEM` gained a row — would
have pressed the right control, produced a real change, and then failed its own verification.

### 2. It is not a toggle, and the second press does not undo the first

|                        |                                                        |
| ---------------------- | ------------------------------------------------------ |
| Press 1, not saved     | naming sheet → Save → row created                      |
| Press 2, already saved | **no sheet**, row's `modified` bumped, row still there |

`docs/maps.md` called the toggle "the assumption the design is built to survive". It does not
survive. The removal path is `MoreButton` → the menu item whose identifier is `delete_from_places`,
which took `AddButton`'s name from "Added" back to "Add" and cleared the row.

### 3. The state bit exists — on the other button

`docs/maps.md:457` is headed "There is no favourite-state bit in the Accessibility tree", on the
strength of `FavoriteButton` reporting identical attributes for saved and unsaved places. That is
true of `FavoriteButton` and false of the card:

    AddButton   name = "Add"      place is not saved
    AddButton   name = "Added"    place is saved

Observed in both directions in one session. The finding was right about the control it examined and
wrong about the tree — which is the same shape of error as measuring AX through System Events, one
level down.

### 4. A modal sheet replaces the window list

While "Name This Location" was up, a full walk of `com.apple.Maps` returned **19 elements** — the
sheet, and nothing else. The place card behind it was not in the tree at all. A driver that had
cached "the window" would have been holding a window the app no longer offered.

And the sheet's `Save` button carries **no `AXIdentifier`** — the anonymous case, 14% of pressable
elements in the census above. Addressing had to fall back to the name. This is the concrete argument
for `find_elements` accepting `name` as well as `id`.

**There are two modal shapes, and they do not behave the same.** The naming sheet replaced the window
list entirely. The delete confirmation is an `AXSheet` _inside_ the window, with `SceneWindow` still
present — a 15-element tree rather than a 19-element one:

    AXSheet  id=_NS:87            name=alert
    AXButton id=action-button--998 name=Cancel
    AXButton id=action-button--999 name=Delete

Those identifiers are generated and positional; `action-button--999` is not something to match on
across releases. Name is the stable handle here, which is the second independent argument for
addressing by name as a first-class path rather than a fallback.

**And `delete_from_places` does not always confirm.** The first deletion took effect immediately; the
second raised the alert above. Same menu item, same place, same session. A driver cannot assume
either, which is the general form of the lesson: after any press, look at what is on screen rather
than at what the last run did.

### The trap that cost the most: the control must be polled for, not waited for

A single read four seconds after opening the URL found `FavoriteButton` on one run and not the next.
Both runs had the card: `PlaceCardViewController`, `CardButtonTypeShare` and `CardButtonTypeClose`
were all in the tree. What was missing was the card's _content_ — a screenshot showed the panel
rendered blank while its chrome already existed.

So the chrome appearing is not the card being ready, and no fixed settle time is correct. Poll for
the control, exactly as `findBodyArea` waits for Mail's composer in
`packages/mail/src/client/jxa/core.ts`. Cheap here: a whole Maps walk is ~0.2 s, and the successful
run waited 0.5 s.

### An aside the maps surface should look at

Maps' own Guides picker lists a **"Favorites" guide with 3 places**.
`apple_maps_list_collections` does not return it. Not this surface's bug, but this surface is how it
was found.

## Two switches: what it can do, and how far it reaches

`allowWrites` and `allowAnyApp` are orthogonal, and neither other in-process surface has a pair
shaped this way — Sound's two gates are both capability tiers, these are **capability and scope**.

|               | off (shipped)                                                                              | on                                                              |
| ------------- | ------------------------------------------------------------------------------------------ | --------------------------------------------------------------- |
| `allowWrites` | reads structure; the driving tools are not registered                                      | can press, type, click, hover, raise, focus, activate, launch   |
| `allowAnyApp` | reaches the 9 applications Cupertino brokers (Simulator.app since the `simulator` surface) | reaches any application but Cupertino itself, and can start one |

**Scope needs its own switch precisely because Accessibility does not scope.** The grant that reads a
Maps place card reads anything on the Mac, so the bound comes from the closed table or from nowhere —
the argument docs/screen.md makes for its own table, and it applies here with more force because this
surface can also press.

Three properties the check pins:

- **The gate changes what tools REACH, never which tools exist.** Unlike `allowWrites`, the tool list
  is identical either way. Scope is not a capability tier, and hiding tools would misreport a surface
  that works fine for the apps it is meant for.
- **The refusal names the switch.** `'com.microsoft.VSCode' is not one of the applications Cupertino
brokers … Switch on "Reach any application"`. A model that is merely refused retries; one that is
  told which switch to flip stops.
- **Scope binds to the HANDLE, not only to the call.** Every handle records the application it came
  from, and every verb re-checks it, so a handle minted while the gate was on stops working the
  moment it is switched off. Without that the gate would be a suggestion — the same reasoning
  `ServerHost` uses when it re-reads `isEnabled` per request rather than per session.

## Overlap with `screen`

Two surfaces now enumerate windows, and the question of whether that is duplication is worth
answering with numbers rather than by inspection.

**Where they overlap: window enumeration, and they agree.** `screen` counts through
`CGWindowListCopyWindowInfo` with the filter docs/screen.md derived; `desktop` reads
`kAXWindowsAttribute`. Measured the same minute:

|                          | notes | safari | maps | calendar | contacts | reminders |
| ------------------------ | ----- | ------ | ---- | -------- | -------- | --------- |
| `CGWindowList`, filtered | 1     | 2      | 1    | 1        | 1        | 1         |
| `kAXWindowsAttribute`    | 1     | 2      | 1    | 1        | 1        | 1         |

Which settles a question the plan got wrong. Carrying screen.md's filter into this surface looked
obviously right — "a raw enumeration is not a target list", Mail enumerating 16 windows and having 3
— and would have been a mistake. That noise is a property of `CGWindowListCopyWindowInfo`, which
returns shadows and helper layers. The AX window list is already curated by the application, so a
filter here could only drop real windows. There is none, and the reason is now in the code.

**And the six apps above were the wrong six.** Finder answers `kAXWindowsAttribute` with an EMPTY
array — `.success`, `__NSArray0`, not an error — while a standard window is open and on screen. Read
on 2026-09-14 against Finder pid 1458, one browser window open:

|                          | finder                                                |
| ------------------------ | ----------------------------------------------------- |
| `CGWindowList`, filtered | 1 — layer 0, 3008x831                                 |
| `kAXWindowsAttribute`    | 0                                                     |
| `kAXFocusedWindow`       | the window                                            |
| `kAXMainWindow`          | the window                                            |
| `kAXChildren`            | the window, `AXMenuBar`, `AXScrollArea` (the desktop) |

`osascript` agrees with the last three: System Events reports 1 window for that process, so it is
not reading `AXWindows` either. Every desktop call against Finder funnels through
`AccessibilityDriver.windows`, so `list_windows`, `ui_tree` and `find_elements` all failed with
"Finder is running but has no window this surface can address" whatever was open.

The list is now the UNION of `kAXWindows` and the app element's children whose role is `AXWindow`,
deduped with `CFEqual` — two `AXUIElement`s for one window are distinct objects that compare equal,
so identity would double-count every app that answers both. Checked against all 30 regular
applications running that minute: the union differs from `kAXWindows` on Finder alone, 0 -> 1, and
nothing double-counts. The role check is the one exception to the no-filter rule above, and it is a
role check rather than a geometry one precisely so it drops Finder's menu bar and desktop scroll
area without being able to drop a real window.

## A window can be resized, and the clamp is the reason it reads back, 2026-09-15

`list_windows` has always returned a `rect` that nothing could write back. The verb that closes
that is `apple_desktop_set_window_frame`, and it exists because the alternative was worse rather
than because the surface wanted another verb.

**The alternative was osascript, and it is the one route this surface must not take.** Narrowing a
window through System Events needs Accessibility granted to whatever is RESPONSIBLE for `osascript`
— the terminal or the editor — which is the misattribution `alternatives.md` names as the thing no
competitor solves, and the same reason `surfaces.ts` gives for shipping no npm package here. The
write belongs in the process that already holds the grant. Unlike the capture verb weighed above,
this needed **no second TCC grant**: it sits behind the two switches that were already there.

**AppKit clamps geometry silently, so the verb reports what the window did rather than what was
asked.** Measured against Silhouette 1.4.1, which declares `.frame(minWidth: 900)`:

    requested  [-1584, 420, 600, 900]
    actual     [-1584, 420, 900, 900]     confirmed: false

Every AX call in that sequence returned `.success`. A caller that believed its own request would
have gone on to measure a 600pt window it never had. This is the same honesty `set_value` and
`focus` already owe — the write was permitted and the application did not honour it in full, which
is a different fact from a refusal.

## The toolbar overflow menu, 2026-09-15

The check that verb was built for. Silhouette narrowed from 1440 to its 900pt floor drops
`Run Batch` out of the toolbar, and the entries ARE readable:

|                |                                                                        |
| -------------- | ---------------------------------------------------------------------- |
| the control    | `AXPopUpButton`, name `"more toolbar items"`, no `AXIdentifier`, 38x38 |
| the entry      | `AXMenuItem`, name `"Run Batch"`, pressable                            |
| appeared after | 130 ms                                                                 |

Two things a driver has to know, and both cut against advice this document gives elsewhere.

**The overflow control is an `AXPopUpButton`, not an `AXButton`.** A first pass filtered the
titlebar to `AXButton` and reported no overflow control on a window that visibly had one — the
role-filter trap this document already warns about, walked into while looking for the thing that
proves it.

**The entry's identifier is the selector, not the item.** `Run Batch` carries
`id=_simpleOverflowMenuItemClicked:`, which is AppKit's own action and is therefore THE SAME on
every overflow entry. The toolbar item's real identifier — `toolbar.batch`, set by the app — does
not survive into the menu. So in an overflow menu the `id` stops being a discriminator and the name
is the only way to tell one entry from another, exactly inverting "reach for the identifier first".
That also makes an overflow menu localised: `"more toolbar items"` and the entry names are both
strings that change with the Mac's language.

**Where they do not overlap, which is most of it:**

|                         | `screen`                    | `desktop`                            |
| ----------------------- | --------------------------- | ------------------------------------ |
| Grant                   | Screen Recording            | Accessibility                        |
| Reach                   | the 9 brokered surface apps | **any application**, and starts one  |
| Answers                 | pixels                      | structure, and it can act            |
| Sees an occluded window | yes, composited             | yes, irrelevant — no pixels involved |

They are two different questions about the same window: _what does it look like_ and _what is on it_.
No tool name collides, and `desktop` deliberately ships **no capture verb** — capture stays behind
one grant and one implementation in `ScreenCapture.swift`.

### The seam this leaves

`desktop` reaches every running application. `screen` reaches the nine the table brokers, and is
scoped at three levels rather than by convention:

1. `capture_surface`'s schema declares `surface` as an **enum of surface ids** — verified live:
   `['mail','notes','reminders','calendar','contacts','messages','safari','maps','simulator']`. The
   enum is built from `Surface.all` filtered to entries with a `bundleID`, so it grew by itself when
   `simulator` landed. An agent cannot express "capture Xcode".
2. `Surface.named(wanted)` resolves through the closed table; anything else is `unknownSurface`.
3. `targets()` walks `Surface.all` and skips every entry without a `bundleID`.

So **driving a non-surface application is blind**. There is no supported way to see what was just
clicked in Xcode or an editor, and `desktop` cannot close that itself: the Accessibility API yields
structure and never pixels. Any capture path — `SCScreenshotManager` or `CGWindowListCreateImage` —
needs **Screen Recording**, a second TCC grant this surface does not hold. Demonstrated by accident
while measuring: the Debug bundle holds Accessibility and `screen` still refused, because Screen
Recording is a separate grant on the same identity.

**CLOSED 2026-09-05, by the second option below.** `screen` gained the same `allowAnyApp` gate this
surface has: off by default, and when on, `capture_surface` accepts a bundle identifier and the
schema's enum comes off. So drive-and-see now works for any application, behind two deliberate
flips on two surfaces, and capture stays in one implementation behind one grant. docs/screen.md is
amended where its scoping claim is now conditional.

The two options as they were weighed:

|                                 | Code        | What it costs                                                                                                                                   |
| ------------------------------- | ----------- | ----------------------------------------------------------------------------------------------------------------------------------------------- |
| Widen `screen` to any bundle id | a few lines | **the argument docs/screen.md rests on.** Its claim is that scoping buys auditability over an all-or-nothing grant; an open table retracts that |
| Give `desktop` a capture verb   | moderate    | a **second grant** on the surface with the widest reach, plus a second capture implementation beside `ScreenCapture.swift`                      |

The first was taken, and the concern about it was met by making it a gate rather than a widening:
the auditability claim is not retracted, it is made conditional on a switch that ships off. What
made it the right one is that the alternative needed a **second TCC grant on the widest-reach
surface** and a second capture implementation, and `Surface` models one `storePermission` per
surface, so it was a structural change as well as a policy one.

## Driven for real, 2026-09-06: what a second session corrected

The write lane above was proven once. Driving it again end to end — save a place, read the state
bit, delete it, twice — corrected two things, found one defect, and produced one finding that was
wrong and had to be retracted by a second experiment. The retraction is kept in full below rather
than quietly deleted, because how it was got wrong is more useful than the answer.

**A menu does not survive the session that opened it**, and getting to that took retracting a wrong
answer first.

The first reading of this was **"a background application's menus do not open"** — `AXPress` on
`MoreButton` in the background found nothing, the same press with Maps activated found
`delete_from_places`, and that was written up as a finding. It is false. Re-run as a controlled
experiment, alternating six trials and recording the frontmost application at each press, the menu
opened **every time in both conditions**, in ~600 ms, with twelve items:

| trial | activated | frontmost at press | menu opened |
| ----- | --------- | ------------------ | ----------- |
| 1     | no        | Code               | yes, 12     |
| 1     | yes       | Maps               | yes, 12     |
| 2     | no        | Code               | yes, 12     |
| 2     | yes       | Maps               | yes, 12     |
| 3     | no        | Code               | yes, 12     |
| 3     | yes       | Maps               | yes, 12     |

The original comparison changed three things at once and credited the wrong one. What actually
governs it, isolated:

    same session, immediately        -> 12 menu items
    same session, after a full walk  -> 12 menu items
    NEW connection after the press   ->  0 menu items

So a full `ui_tree` walk does not disturb an open menu, and **closing the connection dismisses it**.
The first attempt pressed in one script and queried from a second; the "activated" attempt happened
to do both in one. The variable was the session boundary, and activation was along for the ride.

**The rule for a driver: open a menu and act on it within one session.** `apple_desktop_activate` is
still required for `type` and `key`, because a synthetic keystroke is posted to the session and
lands in whatever is frontmost — that argument is untouched and independent. It is not required to
open a menu.

Two things this cost are worth stating, because both are rules this document already had. **One
trial is not a measurement**: the claim came from a single A/B with no repetition and no control.
And **the query was conflated with the state** — the first probe searched for `delete_from_places`
specifically, which is only in this menu when the place is SAVED, so "the menu did not open" and
"the menu opened without that item" were indistinguishable. Measured directly, still in the
background:

    unsaved -> 12 items, ids include `add_to_places`,    no `delete_from_places`
    saved   -> 12 items, ids include `delete_from_places`, no `add_to_places`

**Menu contents are state-dependent, and that IS a real finding** — the same slot carries the
opposite verb. A driver must look at what the menu holds rather than assume an item is there.

**The naming sheet is on `AddButton` too.** This document attributes "Name This Location" to
`FavoriteButton`. Pressing `AddButton` raises the same sheet, the tree collapses from 138 elements
to **19** exactly as recorded, and `Save` still carries no `AXIdentifier` — so name remains the only
handle for it, which is the second independent confirmation of that argument.

**The delete did NOT alternate.** This document records the first deletion taking effect
immediately and the second raising an alert. Two full add-and-delete cycles in one session both
deleted immediately, with no `AXSheet` at any point. The alert shape is real and was observed once;
what is not supported is that it alternates, so a driver must handle both because either can happen
— not because they take turns.

The rest held exactly. `AddButton` reads `"Add"` before and `"Added"` after, the card walks in
0.172 s against the 0.177 s recorded here, and the store finished where it started.

### The defect that found: `matched` answered for the wrong set

`find_elements` walked the tree, filtered it, and then reported `matched` from the WALK:

    find_elements id=AddButton  ->  returned: 1, matched: 136

One control was found and the answer said 136 matched — which reads as a truncated result and is
precisely the confusion the field was added to prevent. The byte cap was wrong the same way,
measured against elements that were never going to be sent. `treeBody` now takes the elements being
answered rather than the tree, and `desktop-check` pins `matched == returned` for a filtered search.

## `AXFocused` is not the answer to "did the focus take", 2026-09-06

The verb `focus` existed for one caller: `packages/mail` sets focus on the composer's web area before
pressing command-V, because a raise orders a window forward while the keystroke goes wherever the
focus actually is. It set `AXFocused` and read `AXFocused` back, on the principle this file argues
everywhere — settable is a claim about the API, not about the app, so read it back.

**The read-back was wrong on the one control the verb was written for.** Measured on Mail's composer
web area, macOS 26.6:

| Read, after a `.success` set           | Answer                         |
| -------------------------------------- | ------------------------------ |
| the element's own `AXFocused`          | `false`, 24 samples over 1.2 s |
| the application's `AXFocusedUIElement` | that element, from +0 ms       |
| a command-V posted in that state       | lands in the composer          |

It never flips. This is not a settle time to poll through — the same element read `true` later in the
session, after text had been pasted into it, so the flag appears to track a caret rather than the
focus. Either way it is not the question being asked.

**What it cost.** `MailAxLane.paste` refuses to press command-V unless `focus` returns true, so every
native reply and forward returned `bodyVerified: false` — _"Nothing landed in it. It was left open
rather than discarded"_ — while declining to paste a body that would have gone in. Reproduced through
the shipped tool, then the same window driven by hand with only the guard removed:

    apple_mail_reply_to_message  ->  ok: false, "Nothing landed in it."
    focus + command-V by hand    ->  the text lands, above the quote

The failure survived a release because it is wrong in the safe direction: it under-reports a success
instead of inventing one, which is the bias every write path here is built to have.

**The fix, and why this read is authoritative.** `focus` now answers from the application's
`AXFocusedUIElement`, compared with `CFEqual` — two `AXUIElement`s naming one control are distinct
objects and `==` says no to a match. That attribute is the one the window server routes keystrokes
by, so it cannot disagree with where a keystroke will land, which is the only thing the caller wants
to know. The element's own flag is still consulted as a fallback, for when the application element
cannot be reached at all.

This is the same family as the trap recorded above — _reports itself settable and then does nothing_
— with a new member: **accepts the focus, holds it, takes the keystrokes, and still answers no.** The
general rule both cases point at is that an element's self-report is evidence about the element,
never about the system, and where the system holds the same fact it is the one to ask.

**The guard itself was right and stays.** Posting command-V without knowing where the focus is types
into whatever happens to be in front, which is the user's window.

### And a second one behind it: readable is not ready

Fixing the flag exposed the defect it had been hiding. `findComposer` polls until the composer window
and its web area can be READ, and `paste` then focuses **once**. Measured across three fresh
composers, driving the real driver:

| web area readable | first focus | focus takes |
| ----------------- | ----------- | ----------- |
| 395 ms            | false       | 560 ms      |
| 637 ms            | false       | 812 ms      |
| 640 ms            | false       | 805 ms      |

The body is readable about 140 ms before it will take the keyboard, and the first attempt failed on
every trial. Asking once made the whole lane a coin flip resting on how long the surrounding round
trips happened to take — `compose.ts` retries the paste once for an unrelated reason, and that retry
had been silently carrying this.

So `MailAxLane.paste` polls, and a unit test pins it by answering `focused: false` twice before true
(verified to fail when the poll is removed, which is the only reason to keep such a test). This is
the trap named at the top of this file arriving one level down: it was written about a window's
chrome appearing before its content, and here the content is there while the focus is not.

**And the check that would have caught it now runs.** `scripts/verify-mail-ax.mjs --compose` used to
print a three-line checklist for a person to carry out; it now forwards a real message to the user's
own address through the hosted mail server and asserts the body was read back out of the composer.
Run against the broken 1.16.0 it fails on exactly that line, which is how a check earns being
believed:

    FAIL the body was read back OUT of the composer and matched

## The indicator did not work, and the reason is `MenuBarExtra`, 2026-09-06

The driving indicator shipped in 1.16.0 as a 5pt orange dot on the menu bar mark. It has never once
appeared, and the cause is not the drawing:

**SwiftUI renders a `MenuBarExtra` label as a template image.** Three extras run side by side — a
plain templated `sun.max`, the same with `.foregroundStyle(.orange)`, and the same carrying that
exact badge — came back **pixel-identical white**, with the badge not drawn at all. Colour is
discarded and a small overlay is lost entirely.

This is not a property of the menu bar. An `NSStatusItem` holding a non-template `NSImage` renders
orange perfectly, checked the same way in the same menu bar. It is the SwiftUI label path
specifically, so "mark the asset differently" does not fix it. What DOES survive template rendering
is a change of **shape**, which is why the existing `MenuBarIcon` / `MenuBarIconActive` swap works
and a change of colour never could.

### How it was missed, which is the part worth keeping

It was recorded as verified on this evidence:

    before drive -> driving: "nothing"
    during drive -> driving: "com.apple.Notes"
    5s later     -> driving: "nothing"

Every line of that is true and none of it is about the menu bar. It proves the STATE, read back
through `apple_desktop_diagnostics`; the indicator is the VIEW, and nobody looked at it. The same
shape as the `AXFocused` defect above — verifying the layer below the one that matters — and it is
the second time in one day, which suggests the rule rather than the incident is what to write down:
**a fact reported by the thing under test is not a check of the thing the user sees.**

### The replacement: a window we own

`DrivingOverlay` is a non-activating `NSPanel`, and the focus rule is the entire design constraint.
The notice says _a synthetic keystroke may land at any moment_; a window that took the keyboard focus
would make that keystroke land in **itself**. Four things prevent it:

| Setting                                                      | Without it                                      |
| ------------------------------------------------------------ | ----------------------------------------------- |
| `.nonactivatingPanel` + `orderFrontRegardless()`             | the panel takes focus and eats the keystroke    |
| `.screenSaver` level                                         | it hides behind the app being driven            |
| `ignoresMouseEvents`                                         | it swallows clicks meant for what is underneath |
| `.canJoinAllSpaces` / `.stationary` / `.fullScreenAuxiliary` | it vanishes when the user changes Space         |

Measured with the shipping class linked into a harness, against a live frontmost application:

    frontmost unchanged: true (Safari)   this process active: false
    panel visible: true                  panel is key: false
    excluded from capture: true

It is placed on the display holding the driven application, found through `CGWindowListCopyWindowInfo`
rather than the Accessibility API — this runs on the path of a press and must not wait on a grant, a
handle, or an application answering an AX query. That list's known weakness, "shadows, toolbars and
helper layers", is harmless when the only question is which display, and taking the largest window
stops a helper layer winning.

**`sharingType = .none` keeps it out of captures**, so `apple_screen_capture_surface` and the screenshot
pipeline never see it: the `screen` surface exists to show a model what the USER can see, and a frame
with Cupertino's own banner across it is noise at best. The cost is real and worth stating — nobody
can screenshot the indicator, including whoever next tries to verify it. The verification above is
therefore the harness, not a picture.

## The notice is placeable, sizeable and optionally audible, 2026-09-21

Preferences in Settings → General, read through `NoticeStyle`: which of six places along the top or
bottom edge the card sits in, how far in from the edge, how large it is drawn, and which of the Mac's
alert sounds it makes arriving and leaving, at what volume.

All of it is appearance, and the line matters more than the controls. **None of it can stop the
card appearing, change what it says, or move it off the display holding the application being
driven.** This is the only warning the person at the keyboard gets, and the section above is a
record of what happens when it is absent — three failures blamed on the application that were
somebody at the keyboard, and two blamed on the keyboard that were bugs. A preference that could
silence it would put that back. The sound is the one addition that can only ADD a signal.

|                | Key                    | Default    | What it may not do                     |
| -------------- | ---------------------- | ---------- | -------------------------------------- |
| Position       | `notice.placement`     | `topRight` | leave the driven application's display |
| Distance       | `notice.margin`        | 20 pt      | leave 0–200, or the display            |
| Size           | `notice.size`          | `medium`   | reach zero, or the vertical middle     |
| Sound arriving | `notice.soundArriving` | none       | replace the card                       |
| Sound leaving  | `notice.soundLeaving`  | none       | replace the card                       |
| Volume         | `notice.soundVolume`   | 0.35       | exceed the Mac's own output            |

Six places rather than eight: the vertical middle is where the person is looking, which is the one
place a notice must not cover. Top right is the default because it is where the card shipped, and
`medium` is scale 1 exactly, so a Mac that never opens the setting sees no change at all.

The size is **a scale applied to every length** — the panel, the padding, the dot and both type
sizes — rather than `scaleEffect` on the hosting view. That shortcut looks identical in a screenshot
and wrong on the screen: it transforms a rasterised layer, so a 1.3× card would be a blown-up 1×
bitmap of the text. Measured across all three sizes and all five phases through the same harness the
focus rule was checked with, reading the panel frame back and rendering its content view:

    small-topLeft     frame 20,1591   272x51     large-topRight  frame 2572,1564  416x78
    small-bottomRight frame 2716,20   272x51     large-asking    frame 2442,20    546x78

The placement arithmetic lives in `NoticeStyle.frame` with no dependency beyond `CGRect`, and `make
unit` pins it, for the reason `DrivingPolicy` gives about its own: it is **silent when wrong**. A
card placed off the bottom of a display looks exactly like a card that never appeared — which is the
failure this whole class was written to fix, reintroduced by a sign error. AppKit's y grows upward,
so "top" is `maxY` and getting it backwards puts the card under the Dock.

The sounds are the Mac's own alert sounds, **listed from `/System/Library/Sounds` rather than
written out**, so the menu is whatever this macOS has rather than whatever the last one had;
`NoticeSounds.fallbackNames` covers a folder that cannot be listed, because an empty list would
leave a picker holding nothing but None with no reason visible for why. They are off by default and
silent under a capture run whatever is chosen — a run that beeps is a run somebody turns the volume
down for, which is how the next one gets taken with the volume down as well.

There is **no separate switch**, and "None" is a row in each menu. A switch beside two menus has a
fourth state — on, with both set to None — that says nothing the menus do not already say, and
somebody who picked a sound and heard nothing would have two places to look instead of one. The
volume slider is disabled rather than hidden while both are None, so the row does not appear and
disappear as the menus above it change.

A sound fires when the card ARRIVES and when it GOES, not on each phase change: an agent working
through a sequence shows one card, so it is twice a session rather than twice a keystroke. Measured
through the same harness, reading `NSSound.isPlaying` back rather than asking anybody to listen —
the middle line is the one that matters, and it is checked after silencing the first play so that
what it measures is a new sound and not the tail of the old one:

    arriving sound is playing: true
    a phase change on the same card is silent: true
    leaving sound is playing: true
    silent card plays nothing: true

Picking
one plays it, because a sound is chosen by ear, and the volume plays a sample when the slider is
LET GO rather than on every step — which would stack a few dozen restarts of one file into a buzz.
The default volume is a third of full, relative to the Mac's own output, where an alert sound reads
as a cue under what you are doing rather than as an alert.

The volume is the one number a launch argument or a `defaults write` can get wrong invisibly, in
either direction: `NSArgumentDomain` hands back strings, so `-notice.soundVolume 0` read through
`as? Double` would be nil and fall through to a default that is a third of full — the opposite of
what was asked for. It is parsed like `DrivingPolicy.seconds`, clamped to 0…1, and NaN falls back
rather than reaching `NSSound`.

`NoticeSounds` is where the names and the playing live, separate from `NoticeStyle` because it needs
AppKit and `NoticeStyle` is pinned by `make unit`. It is not the `sound` SURFACE, which records a
microphone; this plays fourteen files that come with the operating system.

Settings carries a **Preview** button, because the setting is otherwise unanswerable from the
window it is set in: the card only appears while an agent is working, so choosing a corner meant
choosing one and finding out later. A real notice outranks the sample in both directions.

The controls are in General rather than beside "Before driving" in the Desktop and Simulator panes,
where every other decision about driving lives. The split is on scope: that control governs what
happens before an agent takes the keyboard, which only those two surfaces do, and this governs a
card nine surfaces can light — Safari opening a page and Notes launching draw the same window in the
same corner.

## Hover is a ninth driving verb, and a click could never have done it

Driving a SwiftUI chart's hover readout found the gap: this surface could press, click, type and
read a tree, and could not make a tooltip appear. The reason is one line of `click` —

```swift
down.post(tap: .cghidEventTap)
up.post(tap: .cghidEventTap)
```

— a press and a release and **nothing in between**. A tracking area sees a button go down inside it
having never seen the pointer arrive, so `onContinuousHover`, `NSTrackingArea` and every tooltip in
AppKit stay silent. Nothing was broken; the events were simply never posted.

`apple_desktop_hover` posts them. Three properties it does not share with `click`:

- **It re-reads the point.** A point from `ui_tree` was true when the walk ran, and a window being
  driven moves. A stale coordinate makes a hover **miss in silence** — there is no control to fail
  to press and nothing to report, just a readout that never appears, which is a worse failure than a
  refusal and it cost real time to diagnose. The `handle` form reads the element's frame at call
  time; `x`/`y` remain for what carries no element.
- **It activates first, and refuses if that did not take.** Hover reaches only the frontmost
  application. `activateAndWait` rather than `activate`, because activation is asynchronous and a
  sweep posted in the same millisecond crosses whatever was in front before — the finding
  `docs/simulator.md` already recorded for a tap.
- **It is refused while somebody is using the Mac.** The only verb here gated on the person rather
  than on the grant, because it takes the physical pointer for as long as it sweeps.

### The guard could not be an idle check, and the reason generalises

The obvious form — `secondsSinceUserInput() < floor` — is wrong here, and wrong in a way that hides.
That function reads `.combinedSessionState` **on purpose**, so it counts synthetic events, including
the ones `hover` is about to post. The second hover in a sequence would find the counter reset by
the first and refuse itself. The guard would bite hardest when the agent is working alone, which is
the case it exists to permit.

`DriveActivity.current()` is the discriminator, and it already had the right shape: it names what
Cupertino is driving for `linger` seconds after any driving verb. So the test is _recent input AND
the indicator dark_, and `hoverIdleFloor` (2 s) sits under `DriveActivity.linger` (4 s) so a
sequence composes. `desktop-check` pins that ordering, because the two constants are in different
files and nothing else would notice them crossing.

What it cannot see: a person typing **inside** a sequence, masked by the lit indicator. That is the
same before/after ambiguity `apple_desktop_user_activity` already tells callers to settle by
comparing the seconds against how long their own sequence took — which is why `hover` returns the
reading rather than only acting on it.

_Retired 2026-09-16._ The guard and `hoverIdleFloor` are gone. Its refusal put nothing on screen,
which is exactly how hovering came to look like the one verb that never announced itself. Every
driving verb now passes the admission described in "Driving is a session" below, which warns the
person instead of refusing in silence.

## `click`, `type` and `key` name their target, 2026-09-10

The report: an agent opened an application, clicked into it, and the notice read _Cupertino is
driving com.microsoft.VSCode_ — the editor the person had switched to in the meantime.

**The notice was telling the truth.** These three verbs took no target. They post a `CGEvent` to the
session, the session hands it to whatever is frontmost, and `announceSessionInput` named that
application because it had nothing else to go on. The click really did land in the editor.

This had already been fixed three times, each for one caller: `hover` takes a `bundleId` and refuses
when `activateAndWait` does not take; `SimulatorServer.front` does the same for Simulator.app; and
Mail's send path raises the composer again before ⌘⇧D. The session verbs were the ones left.

**Now** `click` takes `bundleId`, and `type` and `key` take `bundleId` or `handle` — a handle wins,
because the store knows which application it came from. The application is brought to the front and
**waited for**, and when it does not come nothing is posted. The name goes to the notice, so it names
the application meant rather than a frontmost read. Optional: leaving it out posts to the
frontmost application, which is scope-checked since 2026-10-02 (below).

**A scope hole closed on the way.** `activateAndWait` returned early when the application was already
in front, and its scope check lived inside `activate`, below that return. An application outside this
surface's reach therefore passed unrefused whenever it happened to be frontmost — `hover` has had that
since it shipped. The guard now comes first. `desktop-check` does not pin the ordering: without a grant
`frontmostBundleId()` is nil and the early return never fires, and with one the outcome depends on
what is in front.

What it does not do:

- **A handle names the application, not the element.** The keystroke still goes wherever the focus is
  inside it. Whether that is still the field is the `AXFocusedUIElement` question above, which has a
  known false negative, so it is not checked here.
- **Activation is not gated on the person**, unlike `hover`. Bringing an application forward while
  somebody types takes their focus. That is deliberate: the alternative was the keystroke landing in
  their window. _Superseded 2026-09-16: activation now waits for the admission described below._
- **The borrowers pass nothing yet.** `packages/mail` and `packages/maps` call `key` and `type` without
  a target; Mail raises its own composer. _Since superseded: both pass a handle or `bundleId` now, and
  the one untargeted call left, Mail's `selectAll`, has no caller._
- **A call with no target** still names the frontmost application through `NSWorkspace`, which lags an
  activation. _Superseded 2026-10-02: it reads the window server, and refuses what is out of reach._

## Driving is a session, and the explicit end came back, 2026-09-16

The report came in three parts. An agent's first click landed while the person was halfway through
something, and the notice appeared in the same instant, so there was no time to react. Hovering
never showed a notice at all. And when the agent stopped, the driven application stayed in front
with no sign of whether it was finished, so the person could not tell whether it was safe to switch
back to their own work.

**The first two had one cause: nothing asked about the person before acting.** Only `hover` looked,
and it looked by refusing, which put nothing on screen.

**The third was a decision this document had recorded as correct.** `DriveActivity` held a deadline
rather than a session because "an explicit end would leave the indicator lit forever the first time
a client disconnected mid-sequence". The disconnect turned out to be visible: `ServerHost.serveInProcess`
runs one thread per connection, and its `defer` fires when the connection ends. So the end came
back. A session now ends in any of these ways, and none of them can strand the card:

| Exit                                               | When                                           |
| -------------------------------------------------- | ---------------------------------------------- |
| `apple_desktop_release`, `apple_simulator_release` | the agent says it is done                      |
| `apple_desktop_run` with `releaseAfter`            | every step of the run completed                |
| `apple_desktop_mail_release` (Mail scope only)     | the Mail server saved a draft; see below       |
| Stop: the card's cross, or the menu bar            | the person says stop; 30 s cooldown follows    |
| idle                                               | no call of any kind for 45 s (15 to 300)       |
| disconnected                                       | 4 s after the last connection that drove in it |

**While a session is open the display stays awake**, under the assertion `caffeinate -d` takes
(`PreventUserIdleDisplaySleep`, named "An agent is driving the screen" in `pmset -g assertions`). A
press through the accessibility API is not input, so the idle timer runs on through a session as if
nobody were there; on a Mac that asks for its password after the screen sleeps, the agent was then
driving a locked screen, where presses fail and every capture is of the lock screen. The assertion
starts and ends with the session, so every exit above lets it go, and `desktop-check` reads it back
from IOKit on both edges.

### Admission

`DrivingSession.admit` runs inside every driving verb in `AccessibilityDriver`, **after the verb's
own checks and before it acts**. After, so a refused verb (no grant, out of reach, a stale handle,
an application that is not running) opens no session and shows no card. Before, so a "no" means
nothing was posted. `activateAndWait` admits before its already-frontmost early return, because the
target being in front does not mean nobody is typing into it. A verb that names no target admits
whatever is frontmost, which is also where its event lands, once scope has admitted it: see "An
untargeted verb was not scope-checked" below.

When no session is open, `DrivingPolicy.decide` settles what happens:

| Last input from the person    | Count down (default)             | Ask first                        | Nothing |
| ----------------------------- | -------------------------------- | -------------------------------- | ------- |
| within 20 s                   | 3 s card with Cancel (2 to 10 s) | Allow or Don't; 25 s silence: no | open    |
| 20 s or more ago              | open                             | open                             | open    |
| they said no in the last 30 s | refused, no card                 | refused, no card                 | refused |

Four choices behind those numbers:

- **"Active" counts Cupertino's own input.** The idle reading is `.combinedSessionState` for the
  reason recorded above, so for 20 s after a session that typed, the Mac looks busy. That errs
  toward warning, which is the cheap mistake.
- **A no leaves a 30 s cooldown**, and it outranks the setting and an idle Mac. Without it an agent
  that retries on refusal puts the same card back in front of the person who just dismissed it.
  Silence on a question is not a no, so it leaves none.
- **The question gives up at 25 s**, under the 30 s a lent channel allows a call
  (`CALL_TIMEOUT_MS`), so a Mail reply waiting on the person hears "nobody answered" rather than a
  socket timeout.
- **The wait blocks the caller's own session thread**, the arrangement `InProcessRPC.blocking`
  already relies on. The main thread never waits: only a check calls from there, and a main thread
  blocked on a card it is meant to draw would hang.

### The card

The orange card now stays up for as long as the session is open, instead of lapsing four seconds
after each verb while the model thinks. When the session ends, a green card says the keyboard and
mouse are the person's again, and names the application that came back.

The countdown and the question have buttons, so while one is up the panel takes clicks. The focus
rule still holds, for two reasons. Nothing is posted while they are up, since every driving verb is
waiting on the answer, so no synthetic click can land on them. And a click on a non-activating panel
that never becomes key does not activate Cupertino or take the keyboard, so the person can press
Cancel and keep typing. `FirstClickHostingView` accepts that first click, which a window that is
not key would otherwise spend on nothing.

The driving card carries a cross that stops the session, while one is open. This document used to
say it could not: the card has to let the mouse through while input is being posted, or an agent's
click aimed at its corner of the screen would land on it. That is true only while input is being
posted, and a session is mostly the gaps between calls while a model thinks. So
`DrivingOverlay.postingPointer` wraps every synthetic pointer event from `click`, `drag` and
`hover`: it takes the card's clicks away on the main thread before the first event goes out, and
gives them back 250 ms after the last. Keystrokes and AX actions are not aimed at a point and need
none of it. Should one of our own clicks reach the card anyway, `FirstClickHostingView` drops any
event whose source pid is Cupertino's, so an agent cannot press its own Stop. A `.notice(.driving)`
lit by a Node tool, with no session behind it, has no cross: there is nothing for it to stop. The
menu bar popover keeps its Stop driving button, which does the same thing.

**Stop is a no, not only an end.** Releasing the session used to be all Stop did, and the agent's
next verb found no session open and started another: behind a countdown by default, and with no
warning under a policy of "Nothing". Now a release by the person leaves the same 30 s cooldown a
cancelled countdown does, and the refusal says the person stopped the agent mid-session, so what it
did before may be half done. A verb that posts in several steps, `type` and `hover`, checks between
steps and refuses the rest. `drag` does not, because leaving between its down and its up would
leave the button held, and it is over in well under a second.

### Handing back

When the session opens, the application in front is recorded. When it ends, that application is
brought back **only if a driven application is still in front**. If the person has switched to
something themselves, pulling their previous app forward would undo a choice they just made.

Every exit in the table hands back, the idle one included, 45 s after the last verb, whatever the
person is doing in the driven application by then. That is why a Mail draft used to vanish mid-read.
The Mail server now ends its own session as soon as a draft is saved, with
`apple_desktop_mail_release`. The verb hands back only under Mail's "Return to the previous app after
a draft" gate (`handBack`), and does nothing when the session also drove another application
(`DrivingSession.release(drivenOnly:)`). The reasons are in
[mail-compose.md](mail-compose.md), "A draft stays in front".

`AccessibilityDriver.handBack(to:)` takes the same two routes `activate` does, with no admission,
no notice, and **no scope check**. Scope bounds what an agent may reach, and no agent chose this
application: Cupertino read it off the window server, and it is very often an editor outside the
brokered set.

### `apple_desktop_run`

A sequence of steps in one call, each `{"tool": <verb>, ...its arguments}`, stopping at the first
that fails. Two properties matter:

- **Every step goes through `call`**, so it passes the same write gate, argument checks and driver
  path as the tool it names. The cost is decoding the JSON each step just encoded, which is nothing
  next to an Accessibility round trip.
- **The whole run is validated before the first step runs**: known steps, at most 25 of them, a
  `wait` of at most 5 s, and each step's arguments checked by `argumentProblem`, the check the tool
  itself makes before it does anything, so a `press_menu` path of one title, a numeric `set_value`
  or a key the layout has no key for is refused with nothing run. Stopping at the first failure is
  only half a promise without it, because a malformed step 5 would otherwise leave a form half
  filled in by the time the caller hears about it. The first version checked only that each
  schema's required keys were present, and those three ran the steps before them. A key bound for
  one of our Debug builds' channels is not checked against the layout, since the channel takes any
  single character. What only the screen can answer, whether a handle still exists or an
  application is running, is still found when its step runs.

A step cannot use a handle found by another step in the same run. `ui_tree` and `expand` are not
steps, because their answers would swamp the run's own.

### What it does not do

- **Mail's System Events compose path passes no admission.** It lights the orange card through
  `VisibleTools` from the tool name, and never goes through the driver. Only the native lane Mail
  borrows the driver for gets the countdown.
- **One session for the whole Mac.** Two agents driving at once share it, and the first to release
  ends it for both. There is one person at the keyboard, so this is the honest shape, but it is not
  per agent.
- **Not seen working by hand yet.** The overlay is excluded from capture, and the agent's shell
  cannot run a hands-off leg while somebody is at the keyboard. `desktop-check` pins the state
  machine without posting anything: a session opens, renames, releases, goes idle, outlives a
  disconnect for the grace and survives a reconnect; a countdown that runs out lets the verb
  through, Allow lets it through, and Cancel refuses it and leaves the cooldown; a Stop mid-session
  refuses the next verb as a stop. Whether the Cancel button and the cross take a first click in a
  panel that is never key, whether a synthetic click near the cross goes through to the application
  underneath, and whether the hand-back lands, still need a person to watch them.

## An untargeted verb was not scope-checked, 2026-10-02

The finding: with the default reach, `apple_desktop_type {"text": "rm -rf ~\n"}` went into Terminal
whenever Terminal was in front. Scope was checked in `activateAndWait`, which a session verb reached
only by naming a target. Named or not, the event was posted, and `announceSessionInput` admitted
whatever `NSWorkspace` reported as frontmost. The lent channel had the same hole under its one-app
scope, and `click` and `hover` at a bare point had it too.

**Now `announceSessionInput` takes the scope, and every session verb passes it.** `click`, `drag`,
`hover`, `type`, `key` and the simulator's `typeByKeyCodes` cannot post without going through it,
which is the point of putting it there. With no target, the frontmost application is read off the
window server, where the event is about to land, and refused unless the scope admits it. The
refusal names it and says to pass `bundleId` or `handle`. It comes before admission, so a card never
names an application this surface may not touch. A second read comes after it: a countdown is
exactly when the person is at the keyboard and may switch, so the application admitted has to still
be in front when the event goes out.

Three more on the way:

- **A point is checked against the windows under it.** A click goes to whichever window is on top
  at the point, not to the frontmost application, so `click` and `hover` at `x`/`y` refuse unless
  the point is on one of the named application's windows (the frontmost one when none is named).
  The check walks `CGWindowListCopyWindowInfo` front to back. A normal window of another application
  above the point refuses, and a higher layer such as the menu bar, the Dock or a notice is stepped
  over, because the list cannot say whether it takes clicks. A click on the menu bar is therefore
  refused. Menus are for `press_menu`, below. When this was written, they were for nothing: `press`
  needed a handle, and no read ever minted one for the menu bar.
- **No reach includes Cupertino.** `.any` admitted everything, Cupertino included, so an agent
  allowed to reach any application could open Cupertino's Settings and switch on the writes it had
  been refused. `Scope.admits` now excludes this bundle id, the release one and the debug one, so a
  dev build cannot drive the installed copy either, and the exclusion covers every verb and handle.
- **A handle that vanished before admission is refused.** `announce` looked the handle up again
  and returned without admitting when it was gone. That was failing open on the one check that asks
  the person.

`desktop-check` pins the refusals on the pure half, `sessionReach`, with the frontmost application
passed in. A live call would post into whatever is in front of the machine running it. It also pins
the Cupertino exclusion under every reach, and a point off every display. What has not been watched
by hand is the window walk against a real overlap, and the second frontmost read after a countdown.

## The menu bar, 2026-10-04

The report came from an agent driving Parcelle: `find_elements` could not see View ▸ Show
Cadastre, nor the items of an open menu, so it clicked at screen points and fell back to
`osascript`. Both took the focus from the person at the keyboard, which is most of what made the
session feel slow.

**The menu bar was out of reach of every verb.** `windows` keeps the application element's
`AXWindow` children, so the `AXMenuBar` beside them never reached a tree, a search or a handle,
and the click guard above refuses a point on the menu bar. The refusal said "menus are for press",
and press had nothing to press.

The bar is the application element's `kAXMenuBarAttribute`, and a CLOSED menu's items are
readable beneath it: bar item, then its `AXMenu`, then the items. Measured on six running
applications, all in the background, with nothing opened:

|                          |                                          |
| ------------------------ | ---------------------------------------- |
| whole bar, every menu    | 42-60 ms                                 |
| frontmost application    | unchanged throughout (the editor)        |
| `AXPress` on a menu item | `.success`, and it acts, in SwiftUI apps |

So there are two verbs. `apple_desktop_menu` reads one menu by title path, `[]` being the bar
itself, and reports each item's enabled state, checkmark, shortcut and whether it opens a submenu.
`apple_desktop_press_menu` presses an item by title path. Both are `run` steps, so "choose the
menu item, wait, read it back" is one call.

**A disabled item answers `.success` and does nothing.** Finder in the background, View ▸ Hide
Path Bar reporting `AXEnabled = false`: the press returned success and `ShowPathbar` stayed 1.
So `press_menu` refuses a disabled item rather than reporting a press that did not happen.

**And in AppKit, background is exactly when items read disabled.** AppKit validates a menu
against the key window, and a background application has none: 18 of Finder's 21 View items read
disabled, and none carried the checkmark "as Icons" has in front. Opening the menu with `AXPress`
on its title did not revalidate it either. SwiftUI keeps command state current. Pupitre's View
menu read with live checkmarks and real enabled states in the background, and pressing Rainbow
Notes there turned it off and the next press turned it back on, with the editor in front the
whole time. The refusal therefore says to `activate` the application and read the menu again.
Whether an AppKit item then reads enabled with its menu still closed has **not been measured**:
it needs the application in front, which is a hands-off leg.

**A submenu is a child `AXMenu`, not a count of items.** File ▸ Open Recent in Pupitre carries an
empty `AXMenu` until it has something to list. The first version counted items, called it a
leaf, and pressed it. It is found by the menu's role now.

**A checkmark moves late, and not by a fixed amount.** Read back in the same process after a
press, the mark flipped after 0.1 s once and 1.0 s another time. A first probe read it at 0.5 s,
saw no change, and looked like an in-process cache. It was the application still updating. So
`press_menu` does not poll for a change: an unchecked toggle looks exactly like a plain command,
and every ordinary press would wait out the timeout. It returns `wasChecked`, and the caller reads
the menu again after a beat.

`capture_surface`'s description had the same kind of hole, on the `screen` surface. With "Reach
any application" on, it still said "never an arbitrary app". The agent believed it, captured with
`screencapture`, which sees only the front window, and so activated Parcelle for every look. The
description follows the gate now, `screen-check` pins both wordings, and this surface's guide
points at it under "Seeing what you did".

## Right-click and drag, 2026-10-12

The report came from an agent checking a Calque plan, "Perron check": it could not right-click a
wall for its menu, nor drag one, because the surface had neither verb. `drag` existed, written for
the simulator's `swipe`, and nothing on this surface called it. Calque's canvas is the hard case
for both. It is one `NSView` that is not an accessibility element, so walls and dimensions have no
handle, and its menu comes from `PlanCanvasView.menu(for:)`, offered only over a wall or a
dimension. A right-click on bare canvas correctly opens nothing.

So there are two ways to open a context menu and one way to read it. Measured on a scratch TextEdit
document, then on Calque's sidebar:

|                                      |                                                                   |
| ------------------------------------ | ----------------------------------------------------------------- |
| `AXShowMenu` on the text area        | `.success` in under 1 ms: it does not wait for the menu           |
| the same with TextEdit in background | the menu opens over the editor, frontmost app unchanged           |
| right button posted at a point       | the same menu                                                     |
| where the menu lands                 | `AXMenu` child of the element: `AXTextArea`, Calque's `AXOutline` |
| hit-testing inside the menu's window | `AXMenuItem` → parent `AXMenu`, at every point tried              |
| `AXPress` on an item                 | `.success` in 1.5 ms, it acts, the menu closes                    |
| activate, then Escape                | the menu stays open through the activation, Escape closes it      |

**`show_menu` is `AXShowMenu` on a handle**, and like `press` it moves nothing and brings nothing
forward. **`click` takes `button: "right"`** for a view with nothing to ask, which is the canvas.

**An open menu is found through the window server, not the walk.** Where it hangs is the
application's choice, and a view that is not an element has nowhere to hang it, so a walk from the
windows cannot be trusted to reach it. Every open menu is a window of its own on the pop-up menu
layer, owned by the application, so `ui_tree` and `find_elements` hit-test inside each one and walk
up to its `AXMenu`, as `orphans(of:)` does for the Simulator's tab bar. The menus walk first, ahead of
every window and whichever window was asked for, because a menu is modal and the byte cap should
cut a window short rather than the menu. Where the walk reaches the same menu again from below, it
skips it, so no item carries two handles. The answer says `openMenus` and how to close one.

**`showsMenu` marks what `show_menu` can open, and `interactive` did not widen to include it.**
Every element the Simulator bridges from iOS offers `AXShowMenu`, containers included (the tab bar
in [simulator.md](simulator.md)), so the default tree would have filled with groups nobody can press.

**`drag` needed no change to post on a Mac app.** Its press, interpolated drags at ~60 Hz, and
release selected exactly the dragged range of TextEdit text, with no pause after the press. So
there is no `holdMs`. The desktop verb adds what the simulator's did not need. Each end is a handle,
re-read at call time as `hover`'s is, or a point. The application is brought forward and the press
point checked as a click's is. The release point is held to the same reach, because a drop is a
write into whatever is under it: on the application's own windows, or on the in-reach application
named in `to.bundleId`.

**Then on the canvas itself.** A right-click on an exterior wall of "Maison Essique (perron)",
through `click` with the right button and the real server path, opened Calque's wall menu. `ui_tree`
answered `openMenus: 1` and led with `Anchor Corners` and `Detach This End` at depth 1, under the
menu the hit-test found, each once. The menu selects the wall it was opened on, as a right-click by
hand does.

**The first try was refused, and the refusal was wrong.** "(432, 593) is not on a window of
io.mgcrea.Calque", with Calque's window filling the screen. `bringForward` returns when
Accessibility reports the application focused, and the window list can still have the previous
application's window on top for a moment. Raising Calque from behind VS Code by `AXFrontmost`, polled
every 20 ms: focus moved at 130 ms and the window at the point at 156 ms. `click` and `hover` had
the same race, hidden because every earlier test clicked an application that was already in front.
The point check now re-reads the window list for up to half a second before refusing.

## Selecting a row, 2026-10-25

The report came from driving Xcode 27's Device Hub, which replaced Simulator.app, to unfold an
iPhone Duo simulator for screenshots. The pose buttons (Closed, Partially Open, Open) are ordinary
`AXButton`s and pressed fine. Getting to them meant choosing the simulator in the sidebar first,
and that took a click. The sidebar is a SwiftUI `AXOutline`, and its rows:

|                                          |                                                        |
| ---------------------------------------- | ------------------------------------------------------ |
| actions on an `AXRow`                    | `AXShowDefaultUI`, `AXShowAlternateUI`: no `AXPress`   |
| the row's own name or identifier         | none; both sit on the `AXStaticText` children          |
| `press` on that label                    | `.success`, and nothing selected                       |
| in `ui_tree` with `interactive`          | absent, because the filter was "has `AXPress`"         |
| `AXSelected` settable on the row         | yes                                                    |
| `AXSelectedRows` settable on the outline | yes                                                    |
| setting either                           | the window retitles to the device; three of three each |
| `AXSelected` read straight back          | `true`, with no wait                                   |
| frontmost application, before and after  | VS Code both times                                     |

**`select` sets `AXSelected` on the row, falling back to the list's `AXSelectedRows`.** `AXSelected`
names the row alone; `AXSelectedRows` replaces the whole selection, which a click does too. Either
way nothing moves and nothing comes forward. It takes the row or anything up to four parents inside
it, because the label is what `find_elements` finds by name, and answers with the row's own handle
and whether it read back selected.

**The press on the label was the trap.** It returned success and did nothing, so it looked like a
press that worked. `press` cannot know that from the outside, but it can say what to try when an
element has no `AXPress` at all and sits in a row, so it now points at `select` there instead of at
`click`.

**`interactive` widened to selectable rows, which `showsMenu` was refused.** A row is something to
choose, unlike the Simulator's containers that all offer `AXShowMenu`. The question is asked of
`AXRow`s only, one `AXUIElementIsAttributeSettable` each. Device Hub's default tree went from 31
elements to 52, all 21 rows `selectable`. Five walks each on main and on the branch, twice: 1.19 s
against 1.17 s on average, inside the run-to-run spread of 0.67 to 1.77 s.

## Waiting, step selectors, and the write SwiftUI never heard, 2026-10-30

A session testing Drakar's rewind sheet spent most of its time working around this surface: menus
that closed between calls and took their handles with them, `wait` capped at 5 s so every "until
the turn ends" was a loop of reads, a `set_value` that answered `confirmed` for a prompt Drakar
never received, and a crash reported as "the app may be busy". The design is
`docs/superpowers/specs/2026-10-30-desktop-waits-design.md`. Measured in a scratch SwiftUI app
(`NSHostingView`, accessory policy, never in front), from the agent shell, which inherits
Accessibility:

|                                                                                                 |                                                             |
| ----------------------------------------------------------------------------------------------- | ----------------------------------------------------------- |
| `AXValue` written to an unfocused `TextField`, read back                                        | as written, at once                                         |
| a `Text` bound to the same `@State`, at 0 ms, 100 ms, 1.1 s                                     | empty every time                                            |
| the same write after `AXFocused = true`, no settle between the two                              | the binding updates, 6 of 6, one-line and `axis: .vertical` |
| frontmost application during either                                                             | unchanged                                                   |
| notifications in 3 s of a `Text` changing six times and a `Button` coming and going three times | six `AXRowCountChanged` from a `List`, nothing else         |
| a read, a press and a write on a SIGKILLed app's element                                        | `kAXErrorCannotComplete` (-25204), at once                  |
| `AXUIElementGetPid` on that element                                                             | still answers; `kill(pid, 0)` says `ESRCH`                  |

**The read-back proved the field, not the app.** SwiftUI's binding follows the field editor, and an
unfocused field has none, so the write lands in the cell and nowhere else. Waiting does not help.
Focusing first installs the field editor, and the write then goes through it. `set_value` does
that for `AXTextField`, `AXTextArea` and `AXComboBox`, and answers `focused`.

**`wait_for` re-reads; notifications only wake it early.** A wait that slept until notified would
never wake on a SwiftUI app. So the loop walks every 0.25 s, with the match inside the walk as
`find_elements` has it, and an `AXObserver` on the waiting thread's run loop ends the sleep early
when an AppKit app posts. The observer is installed only after the first miss. Walks are at least 0.1 s apart however often the app posts. `absent` holds
only on a walk not cut short by its node or time bound, because a truncated walk that found
nothing has not shown absence. The call registers with `InProcessCalls`, so Esc ends it at the next
re-check.

**A `match` in a `run` step goes through the same loop**, with `waitMs` (2 s by default) for the
element to appear, so a step finds the item of a menu the step before opened: open menus already
lead every walk. Several matches are a refusal unless `index` picks one, because pressing the first
of two is a wrong press half the time with nothing saying so. A lone match also fails if
time or node limits interrupted the search. An explicit index allows the walk to stop once
it reaches that match. Cancellation is checked between steps, during fixed waits and after
resolving a match.

**A dead app is checked before every handle verb**, in `resolveEntry`: two system calls. The answer
names the newest `<executable>-<date>.ips` from the last ten minutes, and says when there is none
yet, since ReportCrash writes it a few seconds after the crash. A death between that check and the
action still reads `busy`; the next call names it.

Checked live on 2026-10-30 against the scratch app through `DesktopServer.handle`: `wait_for`
found a static text by value, `set_value` through a `match` reached both fields' bindings, two
matches refused and `index` picked one, `absent` held 0.38 s after the button went, a 600 ms
timeout answered at 0.61 s, a cancel after 0.5 s ended the wait at 0.57 s, a SIGKILL 0.5 s into a
wait ended it at 0.55 s naming the quit, and a handle used afterwards said quit rather than busy.
Not yet driven against Drakar itself.

To run such a check again without the installed app: compile the `desktop-check` source list from
the `Makefile` with a `main.swift` that sends JSON-RPC lines to
`DesktopServer.handle(line, surface: Surface.named("desktop")!, writesAllowed: true, scope: .any)`.
That list leaves out `DemoSeed`, so the harness declares
`enum DemoSeed { static let isEnabled = false; static let version = "0.0.0" }`. Run the checks off
the main thread while the main thread runs `NSApplication.shared.run()` as `.accessory`, since the
driving notice needs that loop, and pass `-driving.before none` so admission does not wait for the
notice. The target has to be a real `.app` with its own `CFBundleIdentifier` (`LSUIElement` keeps
it out of the Dock), because every tool finds its app by `bundleId`.

## Starting an application, 2026-10-30

An agent asked to work in an application that was not running had two answers: "Safari is not
running." from every verb here, or `open -a` through the Shell surface, which costs the person a
decision per run, checks no reach, and leaves an application that no stop can reach
([shell.md](shell.md), "What a stop cannot reach"). `apple_desktop_launch` is the third.

**It starts the application behind whatever is in front, and that is the whole verb.**
`NSWorkspace.openApplication` with `activates = false`, `addsToRecentItems = false` and
`promptsUserIfNeeded = false`, given a bundle identifier and nothing else: no arguments, documents or
URLs, since opening one is whatever the application's handler does with it. Bringing it forward
afterwards is `activate`, which admits as it always has. Keeping the two apart is what keeps
admission where it was: an `activate` that also launched would need a new order of lookup,
admission and launch, and the last time that order moved it opened a scope hole (above).

- **Write-gated and scoped like every driving verb.** Not registered with writes off. Reach is checked
  first, before LaunchServices is asked anything, so an application out of reach is refused without
  learning whether it is installed. With "Reach any application" on, that is any installed
  application but Cupertino; the switch's description now says "start".
- **No admission and no session.** Nothing is typed or clicked. The notice is the `.launching` one a
  Notes write lights when it starts Notes ("Cupertino opened Contacts. It was not running. You can
  keep working."), lit once the open has succeeded, so a refusal shows nothing.
- **Already running is a no-op**, answering `launched: false`, so the verb is as safe to repeat as
  `activate`.
- **Ready means it answers.** The open's completion fires when the application registers, which is
  before it can be read, so the verb polls until it has finished launching and its application
  element answers a windows read, up to 10 s. One that answers with no window is given two more
  seconds to open one, since most do a moment later and some never do.
- **One that takes the front anyway is sent back.** The frontmost application is read before the
  launch, and if the launched one is in front afterwards, `handBack` returns the front to it and the
  answer carries `tookFront` and `handedBack`.
- **A never-opened application is refused.** Starting one stops at Gatekeeper's "downloaded from the
  Internet" dialog, in front of the person, about something they never opened. The quarantine
  attribute's presence alone does not say that, because approval keeps it: of 19 applications in
  /Applications carrying it on 2026-10-30, 18 had the approved flag, 0x0040 (`01c1`, `01c3`, `03c1`),
  and only the one never opened lacked it (`0181`). So the refusal reads the flag, and an unreadable
  value counts as unapproved.
- **"Not running" points at it.** A verb refused for an application that is not running says
  `apple_desktop_launch starts it`, with writes on and outside the channel lent to Mail's composer.

**Measured on 2026-10-30**, the real `AccessibilityDriver.launch` compiled into a scratch probe and
run from the agent shell, which inherits Accessibility, with VS Code in front: Contacts, not
running, was ready with one window in 0.66 s, VS Code stayed in front, and a second call answered
`launched: false`. The same probe without a main run loop never saw Contacts start and timed out at
10 s: `NSWorkspace.runningApplications` changes only when the main run loop runs, which it always
does in the app, but a probe of this verb has to run one. The first window-server read of the
frontmost application in that fresh process came back nil, so `launch` falls back to
`NSWorkspace.frontmostApplication` for the application to hand back to.

**Not measured:** which applications take the front despite `activates = false`. The hand-back is
written for them and has not met one.

## A write that times out may have landed, 2026-11-01

Every AX error this surface turns into an answer went through one table, and `kAXErrorCannotComplete`
came out as "did not answer in time. The app may be busy; retry." for a read and a press alike.
For a press that is the wrong advice. An application answers an `AXPress` when the action
returns, and an action that runs `NSAlert.runModal()` returns when the alert closes, so the press
lands and the 2 s messaging timeout still fires. Comparing with
[vercel-labs/agent-desktop](https://github.com/vercel-labs/agent-desktop), which stamps every
error with whether the input may have been delivered and whether a retry is safe, is what
prompted the measurement.

Measured in a scratch AppKit app, an accessory with its window off screen and never in front,
whose button counts each press and then holds the main thread for 4 s, as a modal alert does:

|                                                                  |                                  |
| ---------------------------------------------------------------- | -------------------------------- |
| `AXPress`, 2 s messaging timeout                                 | `-25204` at 2.01 s               |
| presses counted when it answered                                 | 1                                |
| a second `AXPress` sent at once, the retry the message asked for | `-25204` at 2.00 s               |
| presses counted 10 s later                                       | 2                                |
| `AccessibilityDriver.press` on the same button, after the fix    | `unconfirmed` at 2.03 s, 1 press |

The retry waits behind the first action and then runs, so following the old message pressed twice.

`failure(for:doing:wrote:)` now keeps the two apart. The eight writes (press, a menu item's press,
select, show_menu, set_value, the window frame, raise and focus) map a timeout to `unconfirmed`,
which says the action may already have happened and asks for a read before repeating it. Reads
still answer `busy` and still say retry. `run` needed nothing, since a stopped run already says to
read the screen before retrying. Raise, focus, select and a value write are harmless to repeat, but
one rule is easier to follow than a list of exceptions, and reading first costs one call.

**Not measured:** a real `runModal` alert. Its modal session would have activated the scratch app
while the Mac was in use, so the probe reproduced only the part that matters, an action that holds
the main thread past the timeout.

## Typing without the front, 2026-11-11

The iOS lane in mgcrea-ai drives a Simulator through WebDriverAgent without ever taking the Mac's
focus, because its events go into the simulated device's own event system. The Mac has one per
login session, with one cursor, one key window and one frontmost application. So every verb here
that posts to the session competes with the person at the keyboard, and the countdown, the card and
the hand-back all exist to manage that. The question was which verbs need the session at all.

`scripts/spike-background-input.swift` measured it against a throwaway app (AppKit field, text view
and button, SwiftUI field and button), with its window in front and again behind other windows.
`textedit-probe` then checked a third-party app. In 32 cases the target never became active and its
window was never key.

| How                                                                  | Inactive app, window in front or covered   |
| -------------------------------------------------------------------- | ------------------------------------------ |
| Keys posted from another process (`postToPid`), field focused via AX | **land**: AppKit, SwiftUI, TextEdit        |
| A shortcut (Cmd-A, the Mail spike's Cmd-V) posted the same way       | ignored: the menu bar is not in use        |
| Clicks posted the same way, with or without the window fields set    | arrive (the monitor sees them), do nothing |
| `AXPress`                                                            | works, as it always has                    |
| In process: `NSWindow.sendEvent` keys, clicks, click-then-type       | **land**                                   |

So `apple_desktop_type` with a handle now tries the background first
(`AccessibilityDriver.typeInBackground`):

1. **Only a field that can be read back.** It needs a string `AXValue`, and must not be an
   `AXSecureTextField`, whose value reads empty whatever it holds (`BackgroundTyping.eligible`).
   Anything else goes the old way.
2. **Admitted as background, and only behind the person's app.** Into the app in front, a posted
   key still moves their caret and mixes with their own keys, so `DrivingPolicy.isBackground`
   sends that case the old way, with its countdown. Behind, `DrivingPolicy.decide(background:
true)` opens the session without a countdown or a question. A recent no still refuses it. The
   session is **quiet** (`DrivingSession.Open.quiet`):
   - The first verb in it that takes the front is still put to the decision. Without that, a
     background type that fell back to the front would have skipped the countdown the fallback
     needs.
   - A no to that verb ends the quiet session, and its background verbs stop with it.
   - Who it hands back to is read when it first takes the front, not when it opened.
3. **Focused through AX, then posted to the pid** in the same 20-character unicode chunks `type`
   uses.
4. **Read back** every 25 ms for up to 500 ms (`BackgroundTyping.verdict`). Each of these counts
   as landed and is never typed again:
   - a field that changed at all;
   - a field whose selection moved: focusing an NSTextField selects all of it, so the same text
     typed over itself changes nothing else;
   - a value that could not be read: unknown is not nothing.

   `verified` says whether the field now holds one more copy of the text than before. A field
   that took part of the text is not typed again, or that part would arrive twice. An unchanged
   field falls back to the front, and is read once more just before the front types. That catches
   keys the app handled after the read-back gave up.

`make background-type-live` runs this checkout's desktop server against a TextEdit started behind.
It passed 2026-11-11 while Olivier worked in VS Code: `typed behind, é ✓` landed `verified`,
TextEdit never became active, and the app in front stayed in front. It is not a gate, because it
posts input. AppleScript's `quit` did not end a TextEdit started that way, so the check terminates
it once its document is closed.

Not measured: Return, Tab and Escape posted to a pid (plain keyDowns, so probably like letters,
though a field's action on Return may differ), Chromium and Electron fields, WebKit content, and
input methods. For a field that takes nothing, the read-back sends it forward as before. A field
that takes the keys more than 500 ms late, and also after the front came, would still get the
text twice. The re-read narrows that window but has not been measured against such an app.

## A channel into our own apps, 2026-11-11

Typing is the only verb that works from outside without the front. A click posted to a pid
arrives and does nothing, and a shortcut is ignored, so for our own apps the input goes in from
the inside instead. swift-support-kit's `SupportKitDriving` opens a channel in a Debug build
launched with `-DrivingChannel YES`. The channel is a directory in the app's own temporary
directory, holding a commands file Cupertino appends to and an events file the app answers in.
The app delivers each command to its own windows with `NSWindow.sendEvent`. It is compiled only
in DEBUG (a Release object holds no channel symbol) because it bypasses the Accessibility
permission. Cupertino never links it: the Shell window takes only a hardware click, and an input
channel inside Cupertino would be a way round that.

`apple_desktop_launch` with `channel: true` passes the argument and says whether a channel
opened. **Only a process launched that way has a channel** (`AppChannel.register`), matched by pid
and launch date. A channel is a directory, and the per-user temporary directory is shared by every
unsandboxed process the user runs. The first version believed any directory whose `ready` named
a live pid. Review found what that meant: a process with no grant at all could plant one for
Safari and read off it what the agent typed. That includes a password, because a secure field is
exactly what the background lane hands on. `channel-check` now plants one for Finder and checks
that it is ignored. The same rule leaves out a crashed app's stale directory and a reused pid.
After Cupertino or the app restarts, launch it again with `channel: true`.

**Launch the Debug build by `path`.** An App Store app's Debug build shares its bundle id with
the installed copy, so `apple_desktop_launch` by bundle id can start the installed one, which has
no channel. Starting the Debug build any other way (`make run`, Xcode, `open`) gives a channel
Cupertino does not trust. `path` starts that exact `.app`, and its bundle id is still
checked against the reach. Measured by `channel-check`, which launches its fixture that way.
Without `channel: true`, nothing is started while any copy with that bundle id is running, and
the answer says where that copy lives. With it, since 2026-11-16, the copy starts beside the
other one and is named by its `pid` afterwards (below, "One copy by pid").

The already-running check asks Launch Services
(`NSRunningApplication.runningApplications(withBundleIdentifier:)`), not
`NSWorkspace.runningApplications`. That list is kept current by the main run loop, and a
process without one missed a copy started a moment earlier and launched it a second time.

Click (left only, a double or triple by `count`), drag (within the app), hover, scroll, key (when
every modifier has a menu meaning) and type with that `bundleId`, or its `pid`, then go through
the channel. A `type` or `key` whose handle is in a window the app does not draw, an open or save
panel, does not: it goes by Accessibility (below, "What Maquette's check found"). They answer
`lane: "channel"` with the `pid` they reached, what the app hit, what holds its focus, and the
app's own `note` when it has one. Nothing is brought forward or checked against the window
server's stacking: the app hit-tests its own windows, so a covered window still takes the click.
Behind the person's app they are admitted as background, with no countdown; in front they get
the countdown. An application without a channel is driven exactly as before.

A right-click is refused, with a pointer to `apple_desktop_show_menu`. The context menu is a window
of its own, drawn over the person's work even when the app's window is covered. Its tracking loop
reads no key sent to the app's window, so nothing sent through the channel could close it. A
shortcut honours an item the app disabled: in a menu that does not enable its items
automatically, as SwiftUI command menus do not, `isEnabled` decides.

`make channel-check` builds a fixture app from swift-support-kit's sources and registers it with
Launch Services, so `apple_desktop_launch` can start it by bundle id. It then drives the fixture
through both `AppChannel` and the server's verbs. 22/22 passed on 2026-11-11 while Olivier
worked. The fixture never became active, and the app in front stayed in front. The check found
two defects, both fixed in swift-support-kit before this was written:

- **The ack came before a SwiftUI button had acted.** A click queues its up, and a SwiftUI button
  acts on the up, which the app's event loop reaches after a plain `DispatchQueue.main.async`.
  So a button whose action held the main thread for 3 s was acknowledged at once. The ack now
  waits for a marker event queued behind the up, and the stall is reported as "did not answer
  the click within 2 s".
- **Cmd-A selected nothing.** An inactive app has no key window, so the menu's own validation
  finds no target and disables Select All. The item is now found whatever the validation says,
  then validated against the window's first responder.

`channel-check` is not a gate, because CI has no swift-support-kit checkout. Set `SUPPORT_KIT` to
one (it defaults to `~/Projects/swift-support-kit`). Since swift-support-kit 1.25.1 the channel
imports `SupportKitDrivingCatch`, an Objective-C target that stops an `NSException` a command
raised. The recipe compiles it with `clang`, with `DEBUG` for the fixture with a channel, and
gives its header a module map. Against 1.25.1, before 2026-11-16, the fixture did not build at
all.

**A sandboxed app's channel is in its container, which macOS guards.** The fleet's bootstrap
template is sandboxed, and so are most App Store apps. Their `NSTemporaryDirectory()` is
`~/Library/Containers/<bundle id>/Data/tmp/`. On 2026-11-11 a bootstrapped probe ran with its
channel open, and the agent's shell, which has no Full Disk Access, was refused that directory
("Operation not permitted"). So Cupertino needs Full Disk Access to drive one: without it,
`AppChannel.find` reads nothing and the launch answers `channel: false`, and since 2026-11-16
says that Full Disk Access is the reason (below, "What Maquette's check found"). A Cupertino
_with_ the grant reads the container: on 2026-11-16 Cupertino 1.40.0 launched Maquette's
sandboxed Debug build by path with `channel: true` (pids 74198 and 73110 among others) and drove
it through `~/Library/Containers/io.mgcrea.Maquette/Data/tmp/SupportKitDriving/<pid>/`, beside
Olivier's own copy of the same bundle id (Maquette's `docs/driving.md`). An unsandboxed app
(armada, bastion) uses the per-user temporary directory and needs no grant. Armada's Debug build
was driven that way on 2026-11-11, never frontmost.

Not measured: hover (whether a `mouseMoved` delivered this way fires a tracking area or
`onContinuousHover`), a scroll in SwiftUI, and right-click menus (refused, above). A scroll in a
real app is measured: Maquette's Metal viewport zoomed by exactly 1.1 a line on 2026-11-16. Since
that day a drag can be paced, its steps sent over its duration, and a scroll reaching an `NSView`
is measured (below).

Known gaps, found in review on 2026-11-11. The first three were closed on 2026-11-16:

- ~~`AppChannel.send` appends with seek-then-write, not `O_APPEND` under its lock.~~ It
  appends with `O_APPEND`, in one write, under the lock, so two connections never interleave a
  line. And one command is in flight per channel: a second connection waits for the first
  command's answer before it writes.
- ~~The `seq` base is wall-clock milliseconds mod 10⁹.~~ It is random over 52 bits at process
  start, so a Debug and an installed Cupertino do not count from one base, and it stays below
  2^53, where a JSON reader still holds a whole number exactly.
- ~~`send` re-reads the whole `events.jsonl` every 10 ms.~~ It reads from where its last read
  ended, one offset per channel directory, and reads the file whole again when it shrank or was
  replaced, which is a new process in a reused directory. Finding a channel reads only the
  first line, `ready`.
- A channel directory outlives a process that is killed rather than quit
  (`willTerminateNotification` never fires). Pid and launch-date matching keep a stale one
  from being believed, but the directories pile up.
- Keys posted to a pid come from a `.hidSystemState` source with no explicit `flags = []`.
  Whether a modifier the person is holding carries into a posted key is not measured.
- Nothing fails a build if Cupertino's project ever links `SupportKitDriving`. Today only
  `fleet-apple-conventions`' `survey.sh` and `fleet.sh` flag it.

## One copy by pid, and the channel's version 2, 2026-11-16

A check by eye of one of our apps runs the worktree's Debug build while Olivier's own Debug
build, from the main checkout, is open beside it, under the same bundle id. That failed four
ways: `launch` refused the second copy, every verb named its app by bundle id and two lookups
took the first copy (`AccessibilityDriver.app(forBundleId:)` and `AppChannel.find(bundleId:)`),
nothing could send the channel's version 2, and the channel's known gaps (above). This was the
third of three cycles approved on 2026-11-15; the first was swift-support-kit 1.25.0, the
channel's version 2. Spec: `docs/superpowers/specs/2026-11-16-channel-pid-design.md`.

**One copy by pid.**

- **Every verb that takes `bundleId` takes `pid`**, `run`'s steps and a drag end's
  `{x, y, bundleId}` included. A pid reaches that process and no other, and `bundleId` may then
  be left out; given both, they must agree, or nothing is done. The reach is checked against
  the bundle id the process runs. A pid that is not running, or one with no bundle id to check
  the reach against, is refused. The schemas no longer require `bundleId`; the argument check
  asks for one of the two.
- **A pid out of reach names nothing.** The reach is checked when the pid is resolved, and a pid
  whose application is out of reach, one with no bundle id and one nothing runs as all get one
  refusal: "No application in reach is running as pid N". The first version named the
  process's bundle id in its refusals before any scope check, so an agent scoped to the
  brokered applications, or lent one, could walk the pids and list every running application
  `list_apps` withholds (found in review, fixed before landing).
- **A `pid` beside a `handle` must be the handle's process**, as a `bundleId` beside a `pid`
  must agree with it; otherwise nothing is done.
- **A bundle id alone, while several copies run, is refused, never guessed.** The refusal lists
  each copy's pid, its bundle's path, and whether this Cupertino launched it with a driving
  channel, and says to pass `pid`. With one copy running nothing changes. Copies are asked of
  Launch Services (`runningApplications(withBundleIdentifier:)`), for the reason the launch
  check gives above: a process without a main run loop missed a copy started a moment
  earlier.
- **A handle reaches the process its element belongs to** (`AXUIElementGetPid`), the channel
  lookup included. A `ui_tree` or `find_elements` by pid hands back that copy's handles.
- **`list_apps` gives each app's `path`** beside its pid.
- **`launch` by `path` with `channel: true` starts a copy beside a running one**
  (`createsNewApplicationInstance`), and every launch that started something answers its `pid`.
  A copy already running from that same path answers `launched: false`, so the verb stays safe
  to repeat. A copy started beside another that opens no channel within the wait is quit again
  and the launch refused: it would be the plain second copy the spec says has no use worth the
  ambiguity. It is quit, and its channel believed, only once it is known to be the process this
  launch started (`startedByLaunch`): not one of the copies running before, started no earlier
  than the launch by the kernel's clock, from the bundle opened. Otherwise nothing is quit and
  the refusal says a copy runs without a channel. A `launched: false` answer names the running
  copy's pid only when one runs. Without `channel: true` the old refusal stands, and a launch by
  bundle id alone never starts a second copy.
- **The channel registry was already keyed by pid**; `AppChannel.find(bundleId:pid:)` takes
  one. Without it, the one running copy's channel, after the several-copies refusal.
- **Input posted to the session is refused for one of several copies.** The front checks that
  guard a posted click, key or hover read a bundle id, which both copies share, so the copy in
  front would take input meant for the other and pass every check. A copy with a channel is
  driven by its pid alone; otherwise the refusal says to launch one with a channel, or to quit
  the other. `activate` by pid reads the front back by process, so it is meant to bring that
  copy forward; that is not measured with two copies. Whether a verb is background is now
  decided by process too, for the channel lane and the background type: the worktree's copy
  behind Olivier's copy of the same app is behind, with no countdown. A driving session
  remembers which copy was in front, so it hands back to that one.

**The channel's version 2.**

- `AppChannel` reads `version` from `ready`, 1 when absent. A version-1 app ignores fields it
  does not know, so a middle-button drag would arrive as a left drag with nothing to say so.
  Sending a version-2 field to one is refused, naming the version and saying to rebuild against
  swift-support-kit 1.25.0 or later. A field at its version-1 value (a left button, no
  modifiers, unpaced, line units) is not sent at all, so a version-1 app is driven as before.
- `drag` takes `button` (`left`, or `middle`, sent as the channel's `other`), `modifiers` (the
  names `key` takes but `function`, which has no meaning to an app's own events) and `paced` (a
  JSON boolean; a number is refused). All three are channel-only: to an app without a channel,
  a value other than the default is refused with the reason rather than dropped. A paced drag's
  ack is waited on for `ackTimeout + durationMs / 1000 + 1` seconds, the extra second being the
  channel's patience.
- `hover` takes `from: {x, y}`, channel-only, and the sweep runs from it.
- `apple_desktop_scroll` is new, channel-only for now: `x`, `y`, `dx` and `dy` (0 by default,
  one of them not 0), `units` `line` (default) or `pixel`, `bundleId` or `pid`. An app without
  a channel is refused with the reason. It is a write and a `run` step.
- An ack's `note` reaches the caller as the app wrote it.
- A point past ±1,000,000 on either axis is refused before it is sent: 1.25.0 refuses it too,
  and an app built before then could trap making it a whole number. That check and the version
  gate run before the session is admitted, so a refused command puts no card on screen.

**What `channel-check` measured, 51/51 on 2026-11-16 and 55/55 after review, while Olivier
worked** (68/68 since the section after this one added its legs). Against the
fixture, built from swift-support-kit 1.25.0, which now has a probe view logging the button,
the modifiers and the summed deltas of a drag, and the units and deltas of a scroll:

- a middle-button drag holding Option, from 160 points left of and 24 above its end: the probe
  read `middle steps 16 option true delta 160,24`, queued, in 0 ms;
- a paced left drag of 200 points over 400 ms: read back as taking 407 ms, `option false`,
  `delta 200,0`, and the verb answered after 0.42 s;
- a pixel scroll of -30: `precise true dy -30`; a line scroll of 3: `precise false`;
- a hover with a `from`: acknowledged, with the app's note "hover is not yet measured" passed on;
- a version-1 `ready` planted in a scratch directory: a middle-button drag refused, naming
  version 1 and 1.25.0, and nothing written to `commands.jsonl`;
- a second copy of the fixture, copied to a second path: refused without `channel: true`, then
  started beside the first with it, answering its pid. `list_apps` told the two apart by path.
  A click and a `list_windows` by bundle id alone were refused, listing both pids. The two
  windows sit at one screen point, one over the other: a click by the second's pid pressed the
  second's button and not the first's, and one by the first's pid and bundle id the first's. A
  pid and a bundle id that disagree pressed nothing. `find_elements` by the second's pid found
  its button, and a hover by that handle went through the second's channel. A pixel scroll by
  pid reached only that copy. That handle with the first copy's pid was refused, naming both
  pids. A middle-button drag from the second copy onto the first was refused, blaming the drop.
  The same fixture built without DEBUG, launched beside both with `channel: true`, opened no
  channel and was quit again, leaving two copies;
- the counts that say which copy a click reached read back on the first Accessibility read
  after the ack, in 0 to 1 ms, on each of six runs; the count that must not change was watched
  for a second after each click and did not;
- neither copy became active, and the app in front stayed in front.

The no-app assertions are in `desktop-check` (argument shapes and refusals, the pid check
against a stand-in lookup, the several-copies refusal, the version gate, a planted version-1
channel, the point bound, the `seq` base, the incremental read) and `unit` (background by
process).

**Not measured here.** Cupertino with Full Disk Access reading a sandboxed app's container
channel, which Maquette's cycle measured since (above). A session-lane scroll, and
session-lane modifiers or middle button on a drag. A paced drag against an app that does not
take a step in time, where the channel's patience decides. Two Cupertinos driving one channel, and two connections of one
Cupertino contending for it: one command in flight per channel holds within a Cupertino only,
and the wait it makes is not cancellable. `activate` by pid with two copies running. A copy
whose pid `startedByLaunch` does not vouch for, which is refused and left running. A launched
copy that takes the front from the person's own copy of the same app, which `launch` hands back
by process. A session handing back to one of two copies of the person's app.

## What Maquette's check found, 2026-11-16

Maquette's driving cycle checked its worktree's Debug build by eye, launched by
`apple_desktop_launch` (path, `channel: true`) beside Olivier's own copy under the same bundle id,
with Cupertino 1.40.0 (Maquette's `docs/driving.md`, and its cycle's `task-1-report.md` and
`task-5-check.md`). Everything was driven through the channel, by pid, with nothing brought
forward. Five gaps were left on Cupertino's side, all closed here, most useful first.

1. **A capture can name one of two copies.** `apple_screen_list_targets` listed Maquette twice,
   both `surface: "io.mgcrea.Maquette"`, and `apple_screen_capture_surface` captured the larger
   window of the two, whichever copy drew it, so the check took no capture at all. Now
   `capture_surface` takes `pid`, and `list_targets` lists each application once, with each
   running copy's `pid` and window count in `copies`. With several copies running and no `pid`,
   nothing is captured: the refusal lists the pids. A pid that is none of the copies is refused.
   The copy is chosen from Launch Services before the window list is read, and the windows are
   filtered by the owning process, so the other copy's window is never a candidate. When Launch
   Services lists no copy and the window server lists windows of more than one process, a copy
   started between the two reads, that is refused too. A capture by
   pid carries it in its file name and its answer. `channel-check` captures each of two fixture
   copies by pid; the second copy's window is 40 points taller, and each picture is that copy's
   own height (744 and 664 pixels).
2. **`apple_desktop_click` takes `count`, 1 to 3.** The channel has taken `count` since its first
   version, and the tool did not, so a double click was two click steps in one `run`, and a
   step's `"count": 2` was dropped without a word. It is now in the schema and in the argument
   check, a step's included. A count is the left button's: a right double click is refused. On
   the session lane the click posts `count` presses and releases, each pair carrying its place
   as `mouseEventClickState`, which is what an app reads as `NSEvent.clickCount`.
   `channel-check` reads `clickCount 2` and `3` back from the fixture's probe.
3. **A key that quits the app says so.** A ⌘Q through the channel ends the process before it
   can answer, and that was reported as "did not answer the key within 2 s. It may be busy on
   its main thread". `AppChannel.send` now watches the pid while it waits, and a second past the
   deadline (an answer arriving in that second still counts, so a slow app's command is not
   reported undone and retried), and a process that ended is the answer: `quit: true`, with the
   note "The application quit before it answered the key: pid N is no longer running." It is
   not an error. A crash on the command reads the same; `quit` says only that the process is
   gone. `channel-check` quits the second fixture copy with ⌘Q, answered in 0.03 s.
4. **A field in a window the app does not draw goes by Accessibility.** A sandboxed app's open or
   save panel is drawn by `com.apple.appkit.xpc.openAndSavePanelService`. Measured on TextEdit's
   Open panel: the panel's elements answer TextEdit's pid, but `_AXUIElementGetWindow` names a
   window owned by "Open and Save Panel Service" (its own pid), and they have no `AXWindow`.
   The channel delivers to the app's own windows, so `type` with the Search field's handle was
   refused ("this app has no visible window to type into"). And keys posted to the app's pid,
   the background type, go to the app's own first responder: with a document window open beside
   the panel, they could land in another field. So a handle whose window another process owns
   (`DrivingPolicy.inForeignWindow`, by the window server's owner) is never typed by keys or by
   the channel. `type` focuses the field, writes the text where typing would put it (over the
   selection, or at the caret: `BackgroundTyping.inserting`), puts the caret after it and reads
   it back, answering `lane: "accessibility"` with `verified`. `key` does what the key stands
   for there, return as `AXConfirm` and escape as `AXCancel` when the field offers it, and
   refuses anything else, naming what the field offers. Should the window list miss one, the
   channel's own "no visible window to type into" sends a handle's `type` or `key` the same way,
   unless keys the background type posted have landed since, which would double the text. That
   backstop covers only an app with no window of its own on screen: with a document window open
   beside a panel whose window owner cannot be read, the channel types into the document. The
   owner was read on every panel element measured.
   This holds with or without a channel. Measured on TextEdit's real Open panel, launched behind
   with nothing posted to the session: `type` "zzqx" with the Search field's handle landed, the
   field read `zzqx`, and TextEdit never came forward. Its Search field offers `AXShowMenu` and
   `AXConfirm` only, so escape was refused, naming both. An empty field answers no value at all,
   which the first version refused; a text role is enough, and no value reads as empty.
5. **The review's minors from the channel-pid cycle.**
   - _N2, N6._ A launch with `channel: true` that found no channel said "Only a Debug build that
     links SupportKitDriving … has one" whatever the cause. It now names the cause
     (`noChannelReason`): Cupertino could not confirm the pid is the process the launch started,
     so its channel is not believed; or the app is sandboxed and its container may not be read
     without Full Disk Access (`AppChannel.containerAccess`, asked only after the lookup failed,
     of the directory it tried, and only for a process whose signature carries the sandbox
     entitlement, `AppChannel.isSandboxed`: an unsandboxed Debug build beside an installed
     sandboxed copy finds that copy's container refused); or, only otherwise, a build without
     the channel.
   - _N5._ `quitLaunched` takes what `launch` answered and asks `startedByLaunch` again just
     before it asks the copy to quit, and again before it forces it, not only when the launch
     answered: the channel's two-second wait comes between. One it cannot vouch for is left
     alone (`.notConfirmed`), and the refusal says nothing was quit.
   - This document: a container read and a real app's scroll were still "not measured", the
     process of an element in an open panel was still open, and `apple_desktop_launch`'s
     description left `scroll` and `pid` out of the channel's verbs.

The no-app assertions are in `unit` (the foreign-window rule, the insertion at a selection),
`desktop-check` (`count`'s schema, refusals and step check, the click state of the events
built, the quit answer against a channel planted for a short-lived process and the timeout of
one that stays silent, the key actions, the three launch causes, the container read against a
scratch directory, the re-check before a quit) and `screen-check` (`pid`'s schema and refusals,
naming an application nothing runs as so that none can take a picture, and the choice of copy).
Each failed against the code before its fix; the first `screen-check` run of that kind, against a
stub, named Maps and captured it twice, which is why it names nothing that runs.

**Not measured here.** A double click on the session lane against a real app. The foreign-window
lane in a channel-launched app's own open panel, which is Maquette's next check: the fixture is
unsandboxed, so its panels are its own. A save panel. A capture of a copy whose window is on
another Space.

## The card follows the lane, not the verb, 2026-11-17

A Filiation session drove a Debug build for about 86 s: launched by path with `channel: true`,
then `press` on toolbar buttons, `click`, `scroll`, `find_elements`, `get_attribute`,
`press_menu` ["Filiation", "Quit Filiation"] and `release`. Every click and scroll answered
`lane: "channel"`, the person's own copy stayed in front, and the driven copy never came
forward. All that time the person saw the orange card asking for hands off the keyboard and
mouse, and asked whether that was true. It was not: nothing in that session could reach their
keyboard or cursor, and nothing they typed could reach the driven copy.

The card was lit by `DriveActivity.record`, which every driving verb calls and which only knew
orange. A quiet session (above, "Typing without the front") already skipped the countdown for a
channel verb behind the person's app, then showed the same card as a session that clicked in
front.

**What decides it now** is `DrivingPolicy.Tier`, held on the session (`DrivingSession.Open.tier`)
and apart from `quiet`, which stays about admission:

| Lane (`DrivingPolicy.Lane`)                                                                                      | Behind the person's app | In front |
| ---------------------------------------------------------------------------------------------------------------- | ----------------------- | -------- |
| `channel`: click, drag, hover, scroll, key, type through a channel                                               | blue                    | orange   |
| `accessibility`: `press`, `press_menu`, `select`, `set_value`, `focus`                                           | blue                    | orange   |
| `processKeys`: `type` with a handle, posted to the pid (`lane: background`)                                      | orange                  | orange   |
| `session`: anything else, a click without a channel, `activate`, `show_menu`, `raise_window`, `set_window_frame` | orange                  | orange   |

- **Behind is by process** (`DrivingPolicy.isBackground` on pids), so the driven copy behind
  the person's own copy of the same app is behind.
- **Sticky.** One orange call and the card is orange until the session ends
  (`DrivingPolicy.tier`). A card that went blue again would tell somebody they can carry on
  while the agent may still post into the session.
- **Coming in front.** While blue, the session's one-second sweep reads the frontmost pid. A
  process the session reached being there, whether the app brought itself forward after a press
  or the person switched to it, turns the card orange, and so does an unreadable front. A blue
  card is stale by a second at most.
- **No fallback stays blue.** A verb with no channel takes the session lane, and every such verb
  reaches `record` without `leavesInputAlone`. `record` itself turns an open session orange, so a
  lane that lights the orange card without passing admission, Mail's System Events compose path,
  cannot be shown under a blue card either. A channel that goes away refuses the verb rather than
  falling back.
- **Background typing is orange though it skips the countdown.** Its keys never reach the
  person's app, but they are `CGEvent`s from the HID state source, which can carry modifiers the
  person is holding.
- **An open or save panel's field stays orange.** 1.41.0's `type` into one by value write
  (`lane: "accessibility"`), and its return and escape as `AXConfirm` and `AXCancel`, are
  admitted as background behind the person's app but recorded on the session lane. The panel is
  drawn by another process, and whether it then takes their keys has not been weighed.
- **Reads light nothing**, as before: `ui_tree`, `find_elements`, `get_attribute`, `menu`,
  `wait_for` and `list_windows` only renew an open session (`DrivingSession.during`).

**The countdown and the question.** A call that leaves the person's input alone is admitted as
background, so it is neither counted down nor asked about, under any preference. The countdown
exists so they can take their hands off, which such a call does not need. The question is a
policy call, and the answer is the same: `DrivingPolicy.decide` only puts it to somebody who used
the Mac in the last 20 s, never on an idle Mac, so it is about contending with them rather than a
consent gate on driving at all, and it says "It will use the keyboard and mouse", which these
calls do not. What still holds: a recent no or Stop refuses them, the blue card carries the same
Stop cross, and the first call that may take the front in that session is still put to the
decision. New since this change: an Accessibility press, select, value write or focus into an app
behind the person's used to get the countdown, and no longer does.

**What the card says.** Blue: "Cupertino is using Filiation" / "Behind your apps. You can keep
working." Orange as before. Both are written out in `DrivingCard`, not taken from a table. The
popover row and the menu bar's accessibility label say the same, `diagnostics` reports
`driving.notice` as `keepWorking` or `handsOff`, and the "done" card after a blue session says "It
stayed behind your apps." rather than "The keyboard and mouse are yours again."

**Release does take it down.** Measured below: `apple_desktop_release` ends the session at once,
the done card stays for `DrivingSession.handBackLinger` (3 s), and nothing is lit 4.3 s later.
That done card is the most likely thing the person saw after the release on 2026-11-17.

**Measured 2026-11-17**, with Cupertino's Debug build from this change and VS Code in front, a
copy of Filiation's Debug build launched by path with `channel: true` (pid 64499) behind the
person's Filiation, and the card's text read through Accessibility from Cupertino's own windows
(it is hidden from capture):

| Session                                                                              | Card                                                                |
| ------------------------------------------------------------------------------------ | ------------------------------------------------------------------- |
| `press` Inspector, channel `click` and `scroll`, `press` again                       | blue, `notice: keepWorking` throughout, 1.5 s past a sweep included |
| `press_menu` ["Filiation", "Quit Filiation"]                                         | blue                                                                |
| then `release`                                                                       | "done … It stayed behind your apps." at 0.3 s, nothing at 4.3 s     |
| channel `click` into Filiation, then `type` by handle into a TextEdit started behind | blue, then orange: "Cupertino is driving TextEdit"                  |
| then another channel `click` into Filiation                                          | orange still: "Cupertino is driving Filiation"                      |
| a TextEdit `type` alone                                                              | orange from the first call                                          |

VS Code stayed in front throughout. `make unit` pins the tier rule on its own and `desktop-check`
the session: a channel call opens a blue session, a session-lane call after it turns it orange
and a channel call after that leaves it orange, a `record` from elsewhere and the driven pid in
front each turn it orange, and a blue session's release leaves nothing lit.

**Not measured.** A session-lane click on a plain app, which takes the front and so needs a
hands-off window; it goes through the same `record` the background type does. An AX press that
makes its app activate itself, which the sweep is there to catch. The Simulator's `press`
behind the person's app, which takes the same path and is blue now.

## Still open

- ~~**The process of an element hosted by a service.**~~ **Answered 2026-11-16**, on TextEdit's
  Open panel: an element inside a sandboxed app's open or save panel answers the **app's** pid,
  not the panel service's, so a handle reaches the right copy. What it does not have is a window
  of the app's: `_AXUIElementGetWindow` names a window the panel service owns, and it has no
  `AXWindow`. That is what refused `type` in Maquette's check, closed above ("What Maquette's
  check found", item 4). A hover, click or drag by such a handle into a channel-launched app
  still goes through the channel, to a point over the panel; what the app does with it is not
  measured.

- **An application that takes the front when launched behind.** `launch` hands the front back when
  one does, and none has been seen to yet. The measurement is a launch of a few third-party
  applications, Electron ones first, during a hands-off window.
- **A drop onto another application.** `to.bundleId` is checked for reach and window, and no drop
  across applications has been posted. Whether a Finder file dragged into Mail needs a pause after
  the press, as some drag sources do before starting a drag session, is not known.
- **Leads from [vercel-labs/agent-desktop](https://github.com/vercel-labs/agent-desktop),
  read 2026-11-01 at `9eb9b29`, none measured here.** Its retry-safety idea became the section
  above. The rest:
  - **Chromium and Electron trees.** Unlike WebKit, which needs nothing (above), a Chromium
    renderer exposes little until `AXManualAccessibility` (Electron's switch) or
    `AXEnhancedUserInterface` is set on its application element. This surface sets neither.
    `crates/macos/src/tree/renderer_probe.rs` prefers the manual switch, since the enhanced one is
    known to disturb window animation and placement in some apps.
  - **Say what an action opened.** After every action it lists the menus, sheets, alerts and
    popovers now open, so the next call targets the overlay rather than the window behind it.
  - **Read back more writes.** Toggle, check, expand and collapse are read back, and a state that
    contradicts the request is an error. Here only `set_value` and `select` answer `confirmed`,
    though `press_menu` already reads `wasChecked`.
  - **Smaller ones.** A `children_count` on each container a depth cap cut off, refusing `cmd+q`
    and the other quit chords unless forced, and a test that a secure field's value never comes
    back.

- **Whether the sweep needs to be a sweep.** `hover` walks the pointer over `durationMs` (default 600) because that is the shape proven by hand against a SwiftUI chart — 24 steps 25 ms apart.
  Whether a single `mouseMoved` would have fired `onContinuousHover` just as well was **never
  tried**, so the default reproduces what worked rather than what is known to be necessary. The
  measurement is one call at `durationMs: 0` against a hover-sensitive view.
- **Whether `CGWarpMouseCursorPosition` is needed alongside the posted events.** The throwaway
  script that proved the lane warped the cursor _and_ posted, to `.cgSessionEventTap`. The verb
  posts only, to `.cghidEventTap`, on the theory that a HID-tap event carries its own cursor
  position — which is what `click` and `drag` have always relied on. If a sweep is ever seen to move
  the hover state without moving the visible cursor, that theory is wrong and the warp goes back in.
- ~~**The hosted case.**~~ **CLOSED 2026-09-05.** Accessibility was granted to
  `io.mgcrea.cupertino.debug` and the surface was re-measured through the bridge, as the app:

  ```
  accessibility : granted
  windowRead    : read 2 window(s) from Bastion
  ```

  Both answers agree, which is what `diagnostics` exists to check. Hosted walks land in the same
  place as the terminal ones — Notes 9770 nodes in 66 s, Contacts 2401 in 59 s, Safari 897 in
  0.237 s, Calendar 222 in 0.177 s — so nothing about being served in-process changes the cost.

  **Notarization is not required and was never the question.** The Debug bundle is signed
  `Apple Development: Olivier Louvignes` with the hardened runtime; TCC keys on the designated
  requirement — identifier plus certificate — while notarization governs Gatekeeper. A stable
  certificate is what makes a grant survive rebuilds, and an ad-hoc binary is the case that does not:
  Homebrew's `node` reports `flags=0x2(adhoc)` with no team identifier. `spctl` does reject the Debug
  bundle, but for the Safari extension the `app:` target deliberately deletes, which is a Gatekeeper
  assessment and not what TCC consults.

  Two identities now hold the grant, `io.mgcrea.cupertino` and `io.mgcrea.cupertino.debug`. That is
  correct and is not the duplicate-row trap — that trap is several rows for ONE identifier.

### The cap that was missing, and the cap that did not cap

Closing the hosted case exposed a real defect. The walk carried three bounds — depth, nodes,
seconds — and **none of them bounds the ANSWER**. A caller raising `maxNodes` got every element
serialised: one `ui_tree` of Notes returned **9770 elements**, megabytes of JSON, for a question
about one button. `mcp-ios-core/src/ui-tree.ts` carries a byte cap for exactly this and the port took
its shape without it.

The first fix was also wrong, and in an instructive way. Budgeting 60,000 bytes of _compact_ JSON
emitted **129,420 characters** on the wire, because `InProcessRPC.jsonText` writes `.prettyPrinted`
and puts every element of `rect` and `point` on its own line. A budget measured against a
serialisation nobody sends is not a budget. Measured against what is actually emitted:

|                       | elements returned | characters |
| --------------------- | ----------------- | ---------- |
| no cap                | 9770              | ~megabytes |
| 60,000 compact        | 506               | 129,420    |
| **40,000 as emitted** | **214**           | **54,815** |

`matched` reports the full count beside `returned`, and `truncated` says that raising `maxNodes`
will not return more — the fix is `find_elements` or `expand`, not a bigger walk.

### A test artefact worth writing down, because it looked exactly like a bug

Piping a fixed string into `cupertino-bridge` makes fast calls succeed and slow ones fail with
`app->stdout: read failed: Bad file descriptor` at **2.014 s**. That is not a timeout in this surface
and not the AX messaging timeout it coincidentally matches. It is the bridge's own shutdown grace:

    hostGone.wait()                        // stdin hit EOF
    _ = appGone.wait(timeout: .now() + 2)  // then two seconds for the app

`printf | bridge` closes stdin immediately, so any call slower than two seconds is cut off. Safari
and Maps beat it; Notes and Contacts do not. A real client holds stdin open. Anything measuring a
slow tool through the bridge has to as well — the number to suspect first is 2.0 s, not the app.

- **The earlier half-answer, kept for the record.** Every number above was taken from a terminal. The surface has
  since been built and handshaken through the bridge from the Debug bundle, which confirmed the part
  that needs no grant: `apple_desktop_list_apps` returned all 23 running applications and
  `apple_desktop_diagnostics` reported `accessibility: not granted` rather than failing blank. That
  is the observe-half claim proven in the hosted case.

  What is still unmeasured is a hosted AX **read**, because `io.mgcrea.cupertino.debug` is a TCC
  identity of its own and nobody has granted it. Granting it is a System Settings toggle, and the
  measurement it unlocks is the walk timings above taken as the app rather than as a terminal.

  That separate identity also produced the first real bug this surface shipped and fixed: the
  diagnostics note hardcoded `io.mgcrea.cupertino`, so a Debug build told you to reset a grant that
  was not the one failing. It reads `Bundle.main.bundleIdentifier` now. Same family of mistake as
  granting again on top, which is what the note exists to prevent.

- **Whether a reported-settable value actually lands.** `AXUIElementIsAttributeSettable(kAXValue)`
  returned `true` on the first text field of all seven apps, which proves the write path is permitted
  and not that any app honours it — `jxa/core.ts:299` documents a value that reports itself settable
  and then does nothing. That needs a controlled write, which is a check and not a probe.
- **Why Contacts costs 4.5 ms a round trip.** 420 of its 2401 nodes are `AXUnknown`. Unexplained.
- **Nothing has been pressed.** The first controlled write should be the Maps `FavoriteButton`, whose
  `AXIdentifier` is unlocalised and whose state must be read from the file lane first — `docs/maps.md`
  found no favourite-state bit anywhere in the tree, so a blind press on an already-saved place would
  silently delete it.
