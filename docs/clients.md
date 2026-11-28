# Clients

`docs/surfaces.md` describes what Cupertino serves and `docs/distribution.md` why it ships signed
rather than sandboxed. This describes the other end: the eight MCP clients Cupertino knows how to
wire, how each one's config is written rather than pasted, and what the client pane can and cannot
tell you about a file it does not own.

## The eight clients

| Client             | Config                                                            | Root key      | Format | Transport |
| ------------------ | ----------------------------------------------------------------- | ------------- | ------ | --------- |
| Claude Code        | `~/.claude.json`                                                  | `mcpServers`  | JSON   | HTTP      |
| Claude Desktop     | `~/Library/Application Support/Claude/claude_desktop_config.json` | `mcpServers`  | JSON   | bridge    |
| Cursor             | `~/.cursor/mcp.json`                                              | `mcpServers`  | JSON   | HTTP      |
| LM Studio          | `~/.lmstudio/mcp.json`                                            | `mcpServers`  | JSON   | bridge    |
| Windsurf           | `~/.codeium/windsurf/mcp_config.json`                             | `mcpServers`  | JSON   | bridge    |
| Visual Studio Code | `~/Library/Application Support/Code/User/mcp.json`                | `servers`     | JSON   | HTTP      |
| ChatGPT & Codex    | `~/.codex/config.toml`                                            | `mcp_servers` | TOML   | HTTP      |
| Antigravity CLI    | `~/.gemini/config/mcp_config.json`                                | `mcpServers`  | JSON   | HTTP      |

**Transport** is what a fresh wire writes and what _Switch to HTTP_ moves a client to. A bridge
client is wired with a `command` that starts `cupertino-bridge`, which reaches the app over its unix
socket and launches it when it is not running. An HTTP client is wired with a `url` on Cupertino's
loopback listener and needs the app running; see [HTTP entries](#http-entries).
`ClientWiring.Client.transport` holds the column, and a client already wired keeps the transport
its entries are in until somebody presses the button.

Every one of them is written by the app. Three disagreements shape the design and none is
Cupertino's to fix: clients disagree about **where servers live** in the file — `mcpServers` here,
`servers` there, `mcp_servers` in a third — about **what the file is written in**, and about
whether the app may rewrite it wholesale.

`ClientWiring.clients` is the authority; `apps/website/src/config.ts` keeps a copy for the
marketing page, and the two are kept in step by hand.

Seven are strict JSON holding nothing but data, so they are serialised from a dictionary. The eighth
is not, and swift-mcp-kit's `WiringTOML` is the answer: it locates the lines that hold MCP servers, replaces
those, and quotes every other byte of the file verbatim. A wire against the real config produces a
`diff` with one hunk in it, and that hunk is a pure addition.

**Two of these rows used to be a shell line to paste**, and both corrections are worth recording
because one was a mistake and the other was only expensive.

VS Code was refused on the grounds that its config is JSONC. It is not: `settings.json` is JSONC,
and `User/mcp.json` — a different file, which is where VS Code actually keeps MCP servers — is
strict JSON with servers under `servers`, written by VS Code itself. The residual worry, that VS
Code might tolerate a comment somebody adds later, does not survive looking at what would happen:
every write begins with a read, and `JSONSerialization` throws on a comment, so such a file reads as
`unreadable` and the write refuses. It fails closed. It cannot strip a comment it cannot parse.

Codex was refused for a real reason — it is TOML, and no serialiser can round-trip it safely — and
the answer was a paste for as long as nobody had written a splicer. Bastion had; see
[the TOML client](#the-one-toml-client).

The ChatGPT & Codex row is one client rather than three. The ChatGPT desktop app, the Codex CLI and the Codex
IDE extension all read that same file — the ChatGPT app even bundles the Codex binary, at
`/Applications/ChatGPT.app/Contents/Resources/codex`, and names it in `CODEX_CLI_PATH`. Three rows
would write the same keys to the same path three times, and removing any one of them would take the
other two out.

It is worth stating what that row is **not** absent for, because the code said so for a while and it
was wrong: ChatGPT does not "take remote HTTP connectors only". Connectors are remote-only; the
Codex lane inside the same app runs local stdio servers, and ships three of its own in that file —
`node_repl`, `computer-use` and `cua_repl`, every one a `command` pointing into
`/Applications/ChatGPT.app`.

**Antigravity CLI** (`agy`) keeps its servers in `~/.gemini/config/mcp_config.json` under
`mcpServers`. Its own `agy mcp add` writes a remote server the Windsurf way, a `serverUrl` and
`headers` with no `type`, but it reads `type`/`url`/`headers` too: against agy 1.5.18, a probe
server on loopback saw `Authorization: Bearer …` on `server/discover`, `initialize` and `tools/list`
from an entry of either shape. So it gets `.http`. Its own edits keep the entry as written:
`agy mcp disable` adds `disabled: true` beside Cupertino's keys, which an automatic rewire then
leaves alone. Two things it does that the other rows do not:

- **It rewrites the file `0644`.** Any `agy mcp add`, `enable` or `disable` replaces the `0600` file
  Cupertino wrote with a world-readable one, token included, and nothing puts it back until
  Cupertino next writes it.
- **The row is the CLI only.** The Antigravity IDE is a separate application, and nothing has yet
  shown it reading `~/.gemini/config/mcp_config.json`, so the row has no bundle id and draws the
  terminal glyph.

**Zed** and **Goose** are absent for now rather than on principle: Zed wants a `context_servers` entry whose
shape has moved between versions, Goose a YAML `extensions:` block, and neither has a CLI to hide
behind. `.command` accommodates them the day somebody asks.

## The one TOML client

`~/.codex/config.toml` is not like the other seven. On the machine this was ported against it carries
twenty-nine `[projects."…"]` tables, a `[features]` block, a `[shell_environment_policy.set]` table
and a multi-line string full of markdown — hand-written structure and prose, with the MCP servers a
small part of it. So there is no TOML library here, and that is the same objection that keeps VS
Code on `mcp.json` rather than `settings.json`: **round-tripping somebody's hand-written file
through any serialiser reformats it and deletes its comments.**

### The invariant

> The scanner may fail to **describe** a server. It must never fail to **name** one.

A server it could see but not parse still appears in the servers dictionary, which makes `isOurs`
false, which makes `collisions` refuse to write over it. If it were dropped instead, `collisions`
would see nothing in the way, a wire would append a second `[mcp_servers.<name>]`, and **a duplicate
key does not cost one entry — it makes the whole file fail to parse**, taking every server and every
project trust level with it. That is a read bug with a catastrophic write consequence, and it is why
extents and values are two different jobs: the lexer decides where a table starts and stops and may
refuse, and the value parser is best effort and never refuses.

### What a span is

A server's lines run from its `[mcp_servers.<name>]` header to the last line under it that says
something, **not** to the next header. The blank line and the comment above the next table belong to
the next table, which is what stops an unwire eating somebody's section separator. A server can own
more than one span — `[mcp_servers.node_repl.env]` is a second one — and removing the server takes
both. New blocks land just past the last `mcp_servers` span in the file, counting the ones about to
be deleted, which is what puts a second wire in the same place as the first.

One case cannot round-trip exactly, and it is worth stating rather than glossing: a file with **no
final newline** has to gain one before anything can be appended, and an unwire has no way to know
that newline was Cupertino's.

### What the ChatGPT app does to this file

It **rewrites `config.toml` on launch**, and is reported to set `enabled = false` on a server it did
not expect ([openai/codex#34807](https://github.com/openai/codex/issues/34807)). Three consequences,
none fatal. Formatting: Cupertino's guarantee is one-directional — _Cupertino_ does not reformat
this file, and if the ChatGPT app serialises and rewrites it, that is not Cupertino's doing, though
`config.toml.cupertino-backup` is then a stale snapshot. Spans moving: harmless, every read
rescans. And `enabled = false` landing on one of ours: the entry still points where it should, so
the audit says `configured` while Codex runs none of it — the Claude Desktop blind spot below,
**except detectable**, because the fact is a key in the file rather than something done quietly at
load. The row says so, and Configure re-renders the block without it.

### Per-project `.codex/config.toml` is deferred

Codex also reads a `.codex/config.toml` inside a repository, above the global file. Cupertino does
not touch it. Its `[projects."…"]` tables carry `trust_level`, **not servers**, so reading them as
an MCP project scope would be a straightforward lie — which is why the pane renders no project card
for this client rather than an empty one — and finding the per-repo files would mean crawling the
filesystem for them.

## Why Claude Code is written rather than pasted

The objection was that
`~/.claude.json` holds credentials and that running sessions write to it concurrently. Neither
survived being checked: the file mode is preserved across the swap, so a 0600 file stays 0600, and
the concurrency is the same read-modify-write `claude mcp add` performs from a second process — so
handing over the command relocated the race rather than avoiding it, while giving up the one
advantage this app has, which is that it already reads that file and can say when a write has been
clobbered.

## What goes in the file, and what never does

A bridge entry:

```json
{
  "cupertino-mail": {
    "command": "/Applications/Cupertino.app/Contents/Helpers/cupertino-bridge",
    "args": ["--server=mail"]
  }
}
```

A path and a surface name. **No credential, no token, no permission and no `env` block.** An HTTP
entry adds exactly one thing to that, a token naming the client (below). The grants are the app's, held once by a notarized binary and revocable in System Settings, which is the
whole argument of `docs/distribution.md` stated in one entry. Writes used to be a client-side
environment variable and are now the app's own toggle, so a client cannot carry a stale copy of a
decision made somewhere else.

The bridge path is read from `Bundle.main` and never hardcoded: whichever copy of Cupertino is doing
the configuring is the copy the client should talk to, and it keeps working when the app moves to
`/Applications`.

The key is `cupertino-<surface>`. It lands in a file the user owns, next to entries this app knows
nothing about, and `configure` writes it unconditionally — so it has to be a name that cannot
collide by accident. `apple-mail` was the old spelling and is a name several public MCP servers
already use, which is why a config written before the rename is migrated rather than duplicated. The
npm packages deliberately did **not** follow: they are MIT, they run standalone with no app at all,
and naming them after the app would misdescribe them.

## HTTP entries

Cupertino also serves every surface at `http://127.0.0.1:<port>/s/<surface>`, as Streamable HTTP.
Claude Code, Cursor, VS Code and Antigravity CLI take it in their JSON shape:

```json
{
  "cupertino-mail": {
    "type": "http",
    "url": "http://127.0.0.1:8830/s/mail",
    "headers": { "Authorization": "Bearer <token>" }
  }
}
```

Codex spells it without a `type`, since a `url` is what makes an entry streamable HTTP there, and
with `http_headers`:

```toml
[mcp_servers.cupertino-mail]
url = "http://127.0.0.1:8830/s/mail"
http_headers = { Authorization = "Bearer <token>" }
```

**The version header.** A request in a session may carry `MCP-Protocol-Version`, and one that does
must name `2025-03-26`, `2025-06-18` or `2025-11-25`; any other value is refused with 400 and
logged. One without it is served as `2025-03-26`, which is what the 2025-06-18 transport tells a
server to assume.

**The port** is 8830 for a release build and 8831 for a Debug one, so the two never take each
other's. It is set in Settings › General › HTTP endpoint, from 1024 to 65535. Applying a new one
binds a listener there first and only then stops the old one, ending the HTTP sessions open on it; a
port another process holds is refused with nothing changed, no session ended, the old one still
served and stored, and the field says why. Where the automatic rewire runs, a move that took also
rewrites every HTTP client's entries with the new port at once. While the listener is not serving
at all (its port taken at launch), an HTTP client whose entries are right reads the main window's
HTTP warning in orange, never a green _configured_. Only `127.0.0.1` is bound, never a name or another interface, so nothing off this Mac can
connect.

**Tokens.** Each HTTP client has one token, minted the first time it is wired over HTTP and kept in
Cupertino's Keychain. It says which client is asking, which the bridge's `--client=` only claimed,
and it reaches nothing a bridge entry does not. Because the token is a literal in the file, **every
file holding one is 0600**: created that way, a 0644 file made 0600 before the swap rather than
after, and the `.cupertino-backup` beside it too. A file with no token keeps the mode it had.

**Reset token** in an HTTP client's pane signs that client out and back in at once: the token is
revoked, and the entries are rewritten with a fresh one through the same write _Switch to HTTP_
makes, Claude Code's folder blocks included, since they carry the same token. The pane then says "A
new token is written; the old one no longer works." It is a reset rather than a revoke because the
automatic rewire finds an entry with a revoked token stale and mints the client a new one, so a
bare revoke would be undone without a word. _Remove Cupertino's entries_ is what signs a client out
for good: it revokes the token once the entries are out, unless a Claude Code folder still carries
it, and ends that client's open HTTP sessions, as Reset does. The button shows only for a client whose entries are HTTP; one still on the bridge has no token.

**Launch at login.** An HTTP entry reaches nobody while Cupertino is not running, and unlike the
bridge it cannot start the app. So a write that moves a client onto HTTP (a first wire, _Switch to HTTP_, a
folder's first HTTP wire) turns on launch at login, from a copy in an Applications folder, and the
pane says HTTP clients need Cupertino running. An Update of a client already on HTTP does not ask
again, so somebody who turned it off in General keeps it off. A refusal is logged and the write
stands.

**Migration: nothing silent.** A client wired with bridge entries where HTTP is its transport reads
_Wired the old way_, with a _Switch to HTTP_ button beside Update. Update keeps the bridge, for
somebody who wants a new surface without the new transport. The automatic rewire never switches a
client either way: bridge entries are kept bridge entries and HTTP entries HTTP ones. That holds
when a row of the table moves to the bridge too: a client already wired over HTTP is left as it is,
entries and token, and reads _stale_ until its Update rewrites it with the bridge, which then
revokes the token as _Remove Cupertino's entries_ would. An HTTP entry
naming a port Cupertino has moved off, or a token that is not the client's, reads _stale_. Update
rewrites it, and so does the automatic rewire (see [Keeping configs current](#keeping-configs-current)),
right after a port change, at the next launch or the next time a surface is switched: a client
somebody already switched is kept working on the new port with its own token, and its transport
never changes. Where the automatic rewire does not run, a port change leaves HTTP clients stale
until each one's Update is pressed.

**Folders.** A repository's `.mcp.json` (`project` scope) stays on the bridge: that file is meant to
be committed and must never carry a token. A folder's block in `~/.claude.json` (`local` scope) is
written over HTTP with Claude Code's token, since it lives in the same 0600 file as the client row.

## Recognising Cupertino's own entries

`ClientWiringMerge.isOurs` is the load-bearing predicate. It decides what _Remove Cupertino's
entries_ takes out, what a surface being switched off prunes, and what the app refuses to touch. It
is two tests: a `command` ending in `/Contents/Helpers/cupertino-bridge`, or a `url` that is exactly
`http://127.0.0.1:<port>/s/<surface>` for a surface Cupertino serves, on any port. Nothing looser:
Bastion's `http://127.0.0.1:8720/s/prod/stripe` has two segments after `/s/`, and `localhost`,
https and every other host are somebody else's.

Deliberately **not** compared against the current bridge path or port. An entry left by a copy of
the app that has since moved, or on a port it has moved off, is still ours, and it is also the entry most worth cleaning up — refusing to
recognise it would leave a dead entry in somebody's config forever. One accepted consequence,
asserted in `wiring-check` since before this could delete anything: an entry pointing at a
_different_ copy of Cupertino, a beta in `~/Downloads` say, counts as ours and will be rewritten or
removed.

Everything else in the file is somebody else's, permanently.

`state(of:key:expectedCommand:)` is the finer partition the pane needs, and it asks a different
question first: an entry already reaching the exact command we would write is `.matches` whatever
its suffix, because `isOurs` exists to recognise entries from a bundle that has _moved_ and there is
nothing to infer about one that has not. Only then does the suffix decide between "ours, pointing
elsewhere" and "somebody else's".

Note what neither reads: `args`. Checking the `--server=<id>` too would catch a hand-edited
`cupertino-mail` reaching `--server=notes`, and it is left out because the key is derived from the
surface id rather than chosen by anybody — no path through the app produces that pair, and the check
has no remedy to offer that Configure does not already offer.

## The guarantees on somebody else's file

Every write goes through `ClientWiring.mergeWrite`, so the read a merge is computed from and the
swap that lands it are never separated by anything else. Four properties, the first three asserted
by `make wiring-check`:

1. **Everything that is not ours survives.** Held by `isOurs`, which is a weaker guarantee than the
   original "nothing is ever removed" and worth saying out loud.
2. **The previous contents are recoverable** — `<name>.cupertino-backup`, written before the swap.
3. **A crash mid-write cannot leave a truncated config.** Written to a temp file beside the target
   and swapped with `replaceItemAt`.
4. **A change made between the read and the write is not silently dropped.** A `Stamp` — size and
   modification date — is taken before the read and checked before the swap, and a mismatch is
   retried once from the new bytes.

The fourth narrows a risk without closing it, and the limit is worth naming: nothing here can win
against a process holding its own snapshot of the whole file. Claude Code keeps one for the length
of a session and writes it back on its own schedule, and `claude mcp add` takes no lock either. It
is a narrower window, not a closed one — which is why the audit that _notices_ a clobbered write
matters more than the stamp does.

A config we create is 0600; one we replace keeps its own mode, unless it now holds a token, which
makes it 0600 (see [HTTP entries](#http-entries)). A repo's `.mcp.json` is the exception and is
created with the default mode, because it is an ordinary project file the user may well commit, and
it never holds a token.

## The three writes, and why they cannot do each other's job

- **Configure** — `merged`. In the transport the client's entries are already in (HTTP for one
  with nothing of ours yet), upserts an entry per switched-on surface, migrates a legacy `apple-*`
  key that is ours, and prunes the key of a surface that has been switched off. Removal is gated
  twice: never a key just written, and never one `isOurs` disclaims.
- **Remove Cupertino's entries** — `unmerged`. Takes out every entry `isOurs` claims and nothing
  else. User scope only: the per-folder blocks are a different scope with a different button, and a
  Remove on a client row that silently emptied ninety-eight folders would be doing far more than it
  says.
- **Switch to HTTP** and **Reset token** are Configure's write over HTTP: the first moves a
  bridge-wired HTTP client across, the second re-mints its token first.
- **Remove…** on one foreign entry — `removing`. Takes out exactly one key, and **refuses a key
  `isOurs` claims**. This is the last step of moving a hand-configured server over: it is running
  through Cupertino now, and the entry that starts its own copy is still there.

## Keeping configs current

Configure used to be the only write, so a surface switched on reached no client until somebody
visited up to eight panes, and a surface that ships switched on in an update reached none at all.
Now `ClientWiring.rewireAll` runs at every launch and half a second after the set of surfaces
switched on changes. A pass over a config that is already current only reads it, so running it
every time costs nothing. The switches are watched through `UserDefaults` rather than hooked, so
the detail pane, the Settings row and the sidebar's context menu cannot disagree.

It is the same idea as Bastion's rewire, and the limits are what make it safe in a file somebody
else owns. `ClientWiringMerge.rewirePlan` decides, and `make wiring-check` exercises it:

- **A client with no entry of ours is left alone.** Wiring a client is somebody's decision.
- **A client wired to another copy that is still installed is left alone**, the whole file. A beta
  in `~/Downloads` launched once must not take over every client. A copy that is _gone_ is
  different: its entries are broken, and the copy doing the rewiring is the one that exists, so
  they are pointed at it.
- **Only what is wrong is written.** Missing keys are added, and keys of ours for a surface
  switched off or from before the rename are removed. An entry already reaching this bundle is left
  byte for byte, including Codex's `enabled = false`, which Configure re-renders and this does not.
  A key held by somebody else's entry is skipped, since there is nobody to ask.
- **With every surface off it does nothing.** Removing the last entry would make the client read
  as never wired, and switching a surface back on would then reach nobody. The host already
  refuses a surface that is off.
- **User scope only.** A folder's `.mcp.json` sits in a working tree, and the per-folder blocks
  follow the folder card.
- **A failure is logged, not raised.** The switch is the user's decision and the config a copy
  of it. The pane goes on reporting what the file holds.

**Who may run it.** A Debug build never does: it keeps its own preferences under
`io.mgcrea.cupertino.debug` but shares every client config with the installed app, so its pass
would rewrite the real `~/.claude.json` from somebody else's surface set, pointing into a build
directory. Neither does a copy outside an Applications folder, whose bridge path breaks when the
folder is cleaned, a translocated one, or a capture. `autoWireClients` set either way wins over
the build and the location, never over translocation or a capture: `-autoWireClients YES` for a
developer exercising the path, `defaults write io.mgcrea.cupertino autoWireClients -bool NO` for
somebody who wants only the button.

## The refusal

`configure` used to write `servers[key] = entry` unconditionally, on the grounds that the
`cupertino-` namespace cannot collide by accident. That was true and it was not the whole story: for
as long as nothing checked, the accident that could not happen was also the one that would be
silently overwritten. `collisions(of:)` names the keys a foreign entry is sitting under, and
Configure refuses rather than replacing them. The asymmetry is what makes it worth an alert:
overwriting costs somebody a server, refusing costs a second press.

The alert offers _Overwrite anyway_, which skips that check and no other — the stamp, the backup,
the atomic swap and `isOurs` all still apply.

## What the client pane reports

The pane re-reads the config on **every redraw** and caches nothing. The file belongs to another
application that may have rewritten it a second ago, so a remembered status is a claim about a file
this app did not watch. It is one read per pass, though, feeding the header sentence, the per-entry
badges, the other-servers list and "is there anything of ours to remove" — four questions about one
file, which as four separate reads were four answers free to disagree.

Two things nothing in SwiftUI notices on its own, and both are subscribed to deliberately:
`ClientConfigRevision` is bumped after every write this app makes to a client config, and
`StatusModel.clients` stands in for the app's own inputs changing — what gets written is
`SurfaceSettings.enabledSurfaces`, which is a `UserDefaults` read and does not publish. Neither
value is used for its answer; the status is always computed from the file.

### Per entry

| Badge              | Means                                                             |
| ------------------ | ----------------------------------------------------------------- |
| `configured`       | ours, reaching the bridge in this bundle                          |
| `not written`      | no entry under that key                                           |
| `points elsewhere` | ours, reaching another copy of the app — Update fixes it          |
| `taken`            | somebody else's entry under a key Configure wants                 |
| `surface off`      | in the file, correct, and the server behind it is stopped         |
| `not in allowlist` | Claude Code only: correct, and refused by its `allowedMcpServers` |
| `denied`           | Claude Code only: correct, and named by its `deniedMcpServers`    |

For an HTTP entry, `configured` also means its port is the one Cupertino listens on and its token
is the client's; either one wrong reads `points elsewhere`, and Update fixes it.

Plus one line no badge covers, on Codex only: `enabled = false`, which the client honours and no
JSON client has.

### Claude Code's allowlist

Claude Code filters servers through `allowedMcpServers` and `deniedMcpServers` in its settings,
and a server either list refuses is **hidden**: missing from `/mcp` and `claude mcp list`, with no
error. So an entry that audits as `configured` can be absent from every session. The usual author
is Bastion, whose _Only Bastion_ switch writes an allowlist built from `~/.claude.json`; a surface
switched on in Cupertino after that list was built is refused until Bastion brings it current.
Bastion 1.36.1 and earlier do that only on their next launch; later builds watch the file and do it
within a second or so.

`ClientAllowlist` predicts the verdict from `~/.claude/settings.json` and managed settings, with
Claude Code's rules: the scopes merge into one list, an unset list allows everything and `[]`
nothing, `allowManagedMcpServersOnly` drops the user's allowlist but not its denylist, a stdio
server passes on a `serverCommand` equal to its command and args in order (`env` ignored), a
`serverName` counts only while the merged list holds no `serverCommand`, and a denylist match
wins. An HTTP entry is a remote server to Claude Code and is judged by its `url` the same way: once
the merged list holds any `serverUrl`, it passes only on a pattern its URL matches (`*` matches any
run of characters, the rest only itself) and its `serverName` no longer counts; without one, it is
matched by name. A `serverCommand` never admits an HTTP entry, and a `serverUrl` never admits a
bridge one. So a list that matches by `serverCommand` refuses a client switched to HTTP until it
gains the URLs (or, with no `serverUrl` in it, the names), and one that matches by `serverUrl`
refuses it until its patterns cover the new URLs. A list of `serverName` rules alone admits the HTTP
entry by name, as it did the bridge one. The entry is judged as written in the file, so a list built for another copy of the app
refuses it too.

Only `configured` entries are judged: a `taken` key is somebody else's server, and a rule for a
`points elsewhere` entry would stop matching once Update rewrites it. When anything is refused, the
pane shows a card naming the surfaces. If the list holds Bastion's `http://127.0.0.1:<port>/s/*`
wildcard, the card points at Bastion's _Update_. If managed settings set
`allowManagedMcpServersOnly`, or a managed denylist names the surface, it says only whoever manages
the Mac can change it. Otherwise it gives the entries to add, ready to paste into the existing array,
in the kind the list already uses: `serverCommand` if it holds one, `serverName` if not, because the
first `serverCommand` added to a list of names stops every stdio server it allows by name. An HTTP
entry gets its exact URL under a list that matches by URL, never a `/s/*` wildcard, which would
read as Bastion's. A
repository's own settings merge into the same lists, so inside one the verdict can differ; the card
says so.

### The whole file

`configured`, `not configured`, `stale` (pointing at another copy, or for HTTP a port Cupertino has
moved off or a token that is not the client's), `incomplete` (wired before a surface shipped),
`extra` (still wired for a surface since switched off), `old transport` (an HTTP client still wired
with the bridge: nothing is broken, and _Switch to HTTP_ finishes it) and `unreadable`. There used to be an `unknown`, for
the clients whose config the app would only paste a line for; there are none. `extra` is amber rather than green: nothing is broken, and the
entry only costs an assistant definitions it will never use — but it is a state a button can finish,
and grey would file it with "nothing to do here".

### What it cannot see

- **A client that has silently dropped the config it just read.** Newer Claude Desktop builds are
  reported to respond to a config that fails validation by dropping the whole `mcpServers` map on
  load. Cupertino only ever writes valid stdio entries and so cannot cause it, and it also cannot
  _detect_ it: the file audits as configured while the client runs none of it. If a client shows no
  Cupertino tools against a green pane, this is the first thing to check, and the
  `.cupertino-backup` beside the file is the recovery path.
- **Whether a server the client starts itself works.** The other-servers card says those go around
  Cupertino, which is a fact about wiring, not a health check.
- **Whether a client has actually reloaded.** Every write ends with "restart it to pick this up",
  and nothing here can tell whether that happened.

## Project folders

Every client above is wired once per user, which is right for an app on this Mac and wrong for a CLI
run in 93 directories. Measured on a real install: 12 of them had ever called a Cupertino tool, so
87% of sessions were carrying ~73 tool definitions they never used. Wiring a folder is how somebody
opts the other 81 out without giving up the 12.

Two files, one merge, and the choice is per folder rather than a setting:

- **`local`** writes `projects[<dir>].mcpServers` inside `~/.claude.json` — the same file the client
  row writes, a different key inside it, and where `claude mcp add --scope local` would have put it.
  Over HTTP, with Claude Code's token.
- **`project`** writes `<dir>/.mcp.json`, which any Claude Code session opened there picks up.
  Always bridge entries, never a token.

The scope is a radio beside the button, not a preference, and `project` scope is why: it writes a
file into somebody's git working tree, and a preference set once and applied silently months later
is the worst possible way to make that decision. Whether that file is committed, gitignored, or
never in a repository at all is the user's call, taken after this one and somewhere else.

The card lives in Claude Code's pane because both files it writes are Claude Code's. _Forget_ drops
a folder from the list; _Unwire_ takes the entries out of the file. Those were one button for a
while, and the consequence was that a folder "removed" from the list went on giving every session
opened there a tool list nobody had asked for.

Codex also reads a `.codex/config.toml` inside a repository. Cupertino does not touch it, and the
decisive reason is not the TOML: that file lives inside a working tree, and the only entries worth
writing there would name an absolute path into an app bundle that differs per machine.

## Tests

`make wiring-check` compiles `ClientWiringMerge.swift` and `ClientWiring.swift` beside
`scripts/wiring-check.swift` with one `swiftc` invocation and runs the result. The TOML splice and
the file I/O beneath them are swift-mcp-kit's `MCPKitWiring`, which `make kit-wiring-module` builds
first, at the version `Package.resolved` pins and with testing on, so the check can read the
splice's spans and watch a file's mode at the swap. `make wiring-check-real` runs the same binary over the real configs on this Mac,
read-only, and asserts the same guarantees against shapes nobody thought to fixture: 77 unrelated
top-level keys, 101 project blocks, an entry that is a bare string, and a 248-line `config.toml`
that a wire and an unwire have to give back byte-for-byte. A file that is not on this Mac is
skipped rather than failed, so it is a developer target and not a CI one.

`ClientWiringMerge` imports nothing but Foundation and `MCPKitWiring` and reads only `Surface`'s table of ids, so the
half that touches somebody else's file is testable in a project with no test target.
`ClientWiring`, the policy on top of it (which client gets which transport, when a token is written
and when it is revoked), is compiled against the stand-ins in `scripts/wiring-check-app.swift`:
`ClientWiring.home` points every client path at a scratch directory, `ClientWiring.tokens` holds
its tokens in memory, and no preference, login item, Keychain item or real config is touched. The
check refuses to start if any client path still resolves outside the scratch directory.
