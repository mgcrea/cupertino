// Runs in the page, and only on sites the user has allowed the extension on.
//
// `<all_urls>` in the manifest is a REQUEST, not a grant: Safari still gates
// this per website and grants nothing until asked. That gating is the whole
// reason this lane exists rather than "Allow JavaScript from Apple Events",
// which is global, permanent, unscoped and unreadable — see docs/safari.md.

(function () {
  /**
   * This build's version, straight from the manifest that shipped with the
   * running code. `make version` keeps it equal to the app's, so the server can
   * compare it against its own and know whether the two halves are the same
   * build — they ship inside one bundle, so any difference means a tab is
   * running code from before an update.
   */
  function version() {
    try {
      return browser.runtime.getManifest().version || null;
    } catch {
      // An orphaned content script cannot reach its own runtime. Null is the
      // honest answer and is itself evidence of exactly that.
      return null;
    }
  }

  // Two shapes, because the tool offers both and they cost very different
  // amounts of context: a Reddit thread is tens of KB of text and hundreds of
  // KB of markup. Extracting here rather than in the server keeps the large
  // one from crossing the boundary when nobody asked for it.
  //
  // The extraction itself lives in actions.js, which the manifest loads first,
  // so a capture and a live read of the same page agree on what its text is.
  function readableText() {
    return window.cupertinoReadableText ? window.cupertinoReadableText() : "";
  }

  /**
   * How long the DOM must hold still before a second capture, and how long to
   * wait for a stillness that may never come.
   *
   * `document_idle` is before a single-page app has rendered anything. The only
   * capture of x.com was therefore its pre-boot shell — an empty `<title>`, a
   * loading placeholder, and the static "Something went wrong ... privacy
   * related extensions" block X ships in every response — and because the store
   * is keyed by URL, that snapshot was the permanent answer for the page.
   * Waiting before `read_page` could not fix it: nothing captured a second
   * time. See docs/safari.md.
   *
   * The deadline is not a safety net, it is the common case. A live timeline —
   * video, ads, ticking timestamps — never goes quiet, so a debounce on its own
   * would wait forever on exactly the pages this exists for.
   *
   * A quiet moment is NOT the end. The first version stopped watching at the
   * first 500 ms of stillness, and a single-page app is still during its data
   * fetch: Shopify's app-submission form rendered its frame, went quiet while
   * it loaded, and the frame — "Skip to content" and nothing else — was the
   * stored page for as long as the tab stayed open. So each quiet moment
   * captures and the watch goes on to the deadline; a capture identical to the
   * last one costs no round trip, so a page that has finished costs one
   * extraction per quiet moment and nothing more.
   */
  const SETTLE_QUIET_MS = 500;
  const SETTLE_DEADLINE_MS = 10000;

  /**
   * The native store's per-capture caps, in UTF-8 bytes. Same numbers as
   * `maxTextBytes` and `maxHTMLBytes` in SafariWebExtensionHandler.swift.
   *
   * The handler clamps too, but only after the whole string has crossed two
   * IPC hops (page → worker → native) and been serialized at each. A page with
   * megabytes of markup paid for all of it on every quiet moment, only for the
   * handler to keep the first MiB. Cutting here, to the same byte budget, keeps
   * what is stored identical and the round trip bounded. The flags say it was
   * cut, so the handler records truncation it can no longer see for itself.
   */
  const MAX_TEXT_BYTES = 256 * 1024;
  const MAX_HTML_BYTES = 1024 * 1024;

  /** One scratch buffer per cap, reused: a capture can run every half second. */
  const scratch = new Map();

  /**
   * `value` cut to at most `limit` UTF-8 bytes without splitting a character,
   * as the handler's `clamp` does.
   *
   * `encodeInto` stops at the last whole character that fits, and `read` is how
   * many UTF-16 units that was, so the slice never ends inside a surrogate
   * pair. Without `TextEncoder` the value goes as it is, and the handler's own
   * clamp still bounds what is stored.
   */
  function clampUtf8(value, limit) {
    // No UTF-16 unit takes more than three bytes, so a short string cannot be
    // over and needs no encoding at all. Most pages' text takes this path.
    if (value.length * 3 <= limit) return { value, truncated: false };
    if (typeof TextEncoder !== "function") return { value, truncated: false };
    let buffer = scratch.get(limit);
    if (!buffer) {
      buffer = new Uint8Array(limit);
      scratch.set(limit, buffer);
    }
    const { read } = new TextEncoder().encodeInto(value, buffer);
    return read >= value.length
      ? { value, truncated: false }
      : { value: value.slice(0, read), truncated: true };
  }

  /**
   * The text the store has confirmed for this page, or null.
   *
   * A settle capture identical to the stored one is a native round trip that
   * overwrites an entry with itself, and most pages settle without having
   * changed. Compared on the text rather than a cheaper fingerprint because the
   * text is being computed anyway to send.
   *
   * Set only from the handler's `{ stored: true }`. `sendMessage` is
   * asynchronous: it does not throw when the worker is asleep or the native
   * write fails, it answers `undefined` or `{ stored: false }` later, or never.
   * Recording the text as sent when the message left suppressed every retry of
   * a capture that was never stored, so the store kept the pre-render shell
   * for as long as the page did not change.
   */
  let sent = null;
  // Sends are numbered so an answer applies only if no later send has been
  // answered first, and a route change can disown the previous route's.
  let sendSeq = 0;
  let answeredSeq = 0;

  function capture() {
    try {
      const text = readableText();
      if (text === sent && answeredSeq === sendSeq) return;
      const body = clampUtf8(text, MAX_TEXT_BYTES);
      const html = clampUtf8(document.documentElement?.outerHTML || "", MAX_HTML_BYTES);
      const mine = ++sendSeq;
      const reply = browser.runtime.sendMessage({
        kind: "capture",
        url: location.href,
        title: document.title || "",
        text: body.value,
        html: html.value,
        textTruncated: body.truncated,
        htmlTruncated: html.truncated,
        // Which build wrote this. An update leaves already-open tabs running
        // the PREVIOUS content script — orphaned, unable to reach the
        // background worker at all — so a capture stamped with an older
        // version beside a page that answers nothing is the one signal that
        // separates "reload the tab" from "the extension is not allowed here".
        extensionVersion: version(),
      });
      const settle = (answer) => {
        if (mine <= answeredSeq) return;
        answeredSeq = mine;
        sent = answer?.stored === true ? text : null;
      };
      Promise.resolve(reply).then(settle, () => settle(undefined));
    } catch {
      // The background worker may be asleep or the page may be closing. A lost
      // capture is a stale entry, never a broken page — never throw into a site
      // the user is reading.
    }
  }

  let observer = null;
  let quietTimer = null;
  let deadlineTimer = null;

  function stopSettling() {
    if (observer) observer.disconnect();
    observer = null;
    clearTimeout(quietTimer);
    clearTimeout(deadlineTimer);
    quietTimer = null;
    deadlineTimer = null;
  }

  /**
   * Capture again every time the page stops changing, until it has had long
   * enough.
   *
   * Only one watcher runs at a time: a route change replaces the one in flight
   * rather than racing it, so a capture can never be attributed to the route
   * the user has already left.
   */
  function captureWhenSettled() {
    stopSettling();
    const done = () => {
      stopSettling();
      capture();
      scratch.clear();
    };
    const restart = () => {
      clearTimeout(quietTimer);
      quietTimer = setTimeout(capture, SETTLE_QUIET_MS);
    };
    try {
      observer = new MutationObserver(restart);
      // `documentElement` rather than `body`, so the `<title>` a framework sets
      // on boot counts as movement. It is usually the first thing to change.
      observer.observe(document.documentElement, {
        subtree: true,
        childList: true,
        characterData: true,
      });
    } catch {
      // Nothing observable. The timers below still run, so a page that renders
      // late is still captured — just not as promptly.
    }
    quietTimer = setTimeout(capture, SETTLE_QUIET_MS);
    deadlineTimer = setTimeout(done, SETTLE_DEADLINE_MS);
  }

  // Immediately, so a server-rendered page needs no wait at all and a tab
  // closed in the next second still leaves something behind. Then again when
  // the page has actually rendered, which overwrites this one.
  capture();
  captureWhenSettled();

  // Single-page apps replace the document without a navigation, so the first
  // capture would describe a route the user has already left. This is also why
  // the history join misses so often — see "Why the match rate collapsed".
  let last = location.href;
  const onRouteChange = () => {
    if (location.href === last) return;
    last = location.href;
    // A new URL is a new entry in the store, so the previous route's text says
    // nothing about whether this one is worth sending, and an answer still on
    // its way is about the previous URL's entry.
    sent = null;
    answeredSeq = sendSeq;
    captureWhenSettled();
  };
  addEventListener("popstate", onRouteChange);
  const push = history.pushState;
  history.pushState = function (...args) {
    push.apply(this, args);
    onRouteChange();
  };
  addEventListener("pagehide", () => {
    stopSettling();
    scratch.clear();
  });
})();

// ── Commands ────────────────────────────────────────────────────────────────
//
// The other direction: the page ASKS whether anything has been requested of it,
// runs it, and reports back. See `actions.js` for what it can run.
//
// ## Why the page polls instead of being pushed to
//
// Nothing outside Safari can wake a content script. The routes that exist are
// an Apple Event (`dispatch message to extension`) — which was measured to
// accept an empty dictionary and a bogus extension id without complaint, so a
// misdelivered message is indistinguishable from a delivered one — and
// `SFSafariApplication.dispatchMessage` from the containing app, which reports
// errors properly but needs the app in the path.
//
// A poll needs neither. It is the only route with no Apple Event anywhere in
// it, which is the whole point of this lane, and it fails visibly: if the
// native side is unreachable the loop keeps running and nothing is silently
// lost. `runCommandsNow` below is the seam for a push to arrive later without
// another notarized build.
//
// ## What it costs, and why the rate is what it is
//
// One native round trip per interval per allowed page. A hidden tab drops to a
// tenth of the rate rather than stopping: a background tab is still a
// legitimate target, and a loop that stopped would make "the tab was not in
// front" look exactly like "the extension is not installed".
(function () {
  /** Same as the capture block's, and separate because each IIFE is its own scope. */
  function manifestVersion() {
    try {
      return browser.runtime.getManifest().version || null;
    } catch {
      return null;
    }
  }

  const VISIBLE_MS = 1000;
  const HIDDEN_MS = 10000;
  // For a short while after a command ran, poll faster than the interval. A
  // command is usually one step of a sequence, and the next step is queued only
  // once the server has collected this one's result, a few hundred milliseconds
  // after the poll that carried it already came back empty. Bounded by time,
  // not by count: at most FAST_WINDOW_MS / FAST_MS extra polls after the last
  // command, then the idle cadence as before.
  const FAST_MS = 200;
  const FAST_WINDOW_MS = 2000;
  // How long one message to the background may take before it counts as lost.
  // Safari can drop a content script's message when the worker is terminated
  // or still starting, and the promise then never settles: measured
  // 2026-11-07, a tab stopped polling for 1 h 43 min, visible the whole time,
  // until Safari happened to restart the worker. A native round trip takes
  // about a millisecond, so this only has to outlast a cold start, and it is
  // longer than the background's own limit on the native call, so the worker
  // gives its answer before the page gives up on it.
  const WAIT_MS = 10000;
  let stopped = false;
  // Whether a poll is in flight or scheduled. A stopped pump's last timer can
  // still fire after the page comes back from the back/forward cache, so a
  // restart checks this rather than start a second loop beside it.
  let alive = false;
  // Single flight: a poll on its way out. A wake while one is in flight does
  // nothing, because that poll reschedules from the state it finds on return.
  let inFlight = false;
  // The pending reschedule and the delay it was set with, so a wake can cancel
  // the hidden tab's ten-second wait rather than race it.
  let nextPoll = null;
  let timerDelay = null;
  // When the last poll that carried commands came back, for the fast window.
  let lastWorkAt = null;
  // For the toolbar popover: is this page getting through? A poll counts only
  // when the handler's reply came back. The background answers `undefined`
  // when its native call failed, and a lost message rejects after `WAIT_MS`;
  // neither is a check-in. `startedAt` lets a page whose first reply is still
  // on its way read as connecting rather than stalled.
  let startedAt = null;
  let lastPollOkAt = null;
  let failedPolls = 0;

  /**
   * `browser.runtime.sendMessage`, given up on after `WAIT_MS`.
   *
   * Rejects when the wait runs out, so the caller treats it like any failed
   * send. A reply that turns up later is dropped with the race: the commands of
   * a poll the pump has already given up on are never run, because a click
   * running long after its caller timed out is worse than one that never ran.
   */
  function send(message) {
    let timer;
    return Promise.race([
      browser.runtime.sendMessage(message),
      new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error("no answer from the background")), WAIT_MS);
      }),
    ]).finally(() => clearTimeout(timer));
  }

  /** How long to wait before the next poll, given what the last one found. */
  function nextDelay(gotWork) {
    if (gotWork) return 0;
    if (lastWorkAt !== null && Date.now() - lastWorkAt < FAST_WINDOW_MS) return FAST_MS;
    return document.hidden ? HIDDEN_MS : VISIBLE_MS;
  }

  function schedule(delay) {
    clearTimeout(nextPoll);
    timerDelay = delay;
    nextPoll = setTimeout(pump, delay);
  }

  async function pump() {
    if (stopped) {
      alive = false;
      return;
    }
    // A timer or wake that lands while a poll is out would start a second loop
    // beside it. The poll in flight reschedules when it returns.
    if (inFlight) return;
    inFlight = true;
    alive = true;
    // Whichever call got here first, the other pending start is now redundant.
    clearTimeout(nextPoll);
    nextPoll = null;
    timerDelay = null;
    if (startedAt === null) startedAt = Date.now();
    // Whether this poll handed us work. A command is usually one step of a
    // sequence (click, then read), so the next one is probably already queued.
    let gotWork = false;
    try {
      const response = await send({
        kind: "poll",
        url: location.href,
        // The handler stamps a heartbeat per origin from this, which is how the
        // server tells "running here", "running elsewhere" and "running
        // nowhere" apart. The browser's own serialization, so it matches what
        // the server gets from `new URL(url).origin` without either side
        // reimplementing it.
        origin: location.origin,
        // Which page load is asking. A click or fill names the load that
        // handed out its element id, and the handler gives it to that load
        // and no other — two tabs on one URL each have an `e12`, and routing
        // by URL alone once clicked the wrong one. `actions.js` mints it.
        page: window.cupertinoPageToken ?? null,
        extensionVersion: manifestVersion(),
      });
      if (response !== null && typeof response === "object") {
        lastPollOkAt = Date.now();
        failedPolls = 0;
      } else {
        failedPolls += 1;
      }
      // Cookie commands the background answered without us, for the list of
      // what agents did here. A note: which command and whether it worked.
      if (Array.isArray(response?.ran)) {
        for (const entry of response.ran) window.cupertinoNoteCommand?.(entry);
      }
      const commands = response?.commands ?? [];
      gotWork = commands.length > 0;
      for (const command of commands) {
        // Never let one command's failure strand the next: each is reported on
        // its own, and `cupertinoRunCommand` is written never to throw.
        const result = window.cupertinoRunCommand
          ? window.cupertinoRunCommand(command)
          : { ok: false, error: "The action runner did not load on this page." };
        try {
          await send({
            kind: "result",
            id: command.id,
            extensionVersion: manifestVersion(),
            ...result,
          });
        } catch {
          // A result that could not be filed times out on the server, which
          // says nothing answered. The next command still runs.
        }
      }
      // From the last result filed, which is when the server can queue the
      // next step, not from when the poll came back.
      if (gotWork) lastWorkAt = Date.now();
    } catch {
      // The background worker may be asleep, restarting, or gone. A failed poll
      // is a poll that did not happen, never a broken page.
      failedPolls += 1;
    }
    inFlight = false;
    // Left while the poll was out: pagehide's timer must not be replaced by a
    // live one, or a page in the back/forward cache would keep a loop going.
    if (stopped) {
      alive = false;
      return;
    }
    // After a poll that carried work, poll again at once instead of waiting out
    // the interval: a multi-step flow would otherwise pay a full second (ten
    // when hidden) between every step. It cannot spin, because the next poll
    // is a real round trip that returns nothing as soon as the queue is empty,
    // and an empty answer goes to the short fast window, then the interval.
    schedule(nextDelay(gotWork));
  }

  // The seam a push would use: a wake can call this to collapse the latency to
  // the next poll without changing anything else here. Single-flight, so a
  // wake during a poll is absorbed by it.
  window.cupertinoPumpNow = pump;

  // A hidden tab polls every ten seconds. When it comes to the front, the
  // person (or an agent that just activated it) is about to use it, and a
  // command queued meanwhile would otherwise wait out the rest of that wait.
  // Only the hidden wait is cut short: a visible cadence is a second at most
  // already, and a poll in flight reschedules from the visible state itself.
  function onVisibilityChange() {
    if (document.hidden || stopped || inFlight) return;
    if (timerDelay !== null && timerDelay <= VISIBLE_MS) return;
    pump();
  }
  try {
    document.addEventListener("visibilitychange", onVisibilityChange);
  } catch {
    // No document events to listen to: the interval still runs.
  }

  // ── The toolbar popover ────────────────────────────────────────────────────
  //
  // The popover asks this page directly, with `tabs.sendMessage`, which does
  // not go through the background worker: it has to work on the tab whose
  // polls stopped getting through because that worker stopped (2026-11-20).
  // It answers the extension's own popover and nothing else — an extension
  // page has no `sender.tab` — so nothing in a tab, and no other extension,
  // can stop a recording or read the list. Any other message gets no answer,
  // so this never claims a reply meant for someone else.

  /** The recorder's own state, or null when `network.js` did not load. */
  function recorderState(op) {
    const run = window.cupertinoNetwork?.run;
    if (typeof run !== "function") return null;
    const out = run({ action: "netRecord", op });
    return out?.ok ? out.data : null;
  }

  function answerPopover(message) {
    if (message.kind === "popupStatus") {
      return {
        ok: true,
        host: location.host,
        page: window.cupertinoPageToken ?? null,
        extensionVersion: manifestVersion(),
        startedAt,
        lastPollOkAt,
        failedPolls,
        network: recorderState("status"),
        recent: window.cupertinoRecentCommands?.() ?? [],
      };
    }
    // Stop and clear only: arming is an agent's, and goes through the server.
    if (message.op !== "stop" && message.op !== "clear") {
      return { ok: false, error: "The popover can only stop or clear a recording." };
    }
    if (typeof window.cupertinoNetwork?.run !== "function") {
      return { ok: false, error: "The network recorder did not load on this page." };
    }
    const network = recorderState(message.op);
    return network === null
      ? { ok: false, error: "The recorder did not answer." }
      : { ok: true, network };
  }

  browser.runtime.onMessage?.addListener((message, sender) => {
    if (message?.kind !== "popupStatus" && message?.kind !== "popupNetwork") return undefined;
    if (sender?.id !== browser.runtime.id || sender?.tab) return undefined;
    try {
      return Promise.resolve(answerPopover(message));
    } catch (error) {
      return Promise.resolve({ ok: false, error: String(error?.message || error) });
    }
  });

  addEventListener("pagehide", () => {
    stopped = true;
  });

  // Back from the back/forward cache: the same page, script state and all, so
  // the pump `pagehide` stopped would stay stopped, and every command to the
  // tab would time out as if the page had gone. A first load's pageshow is not
  // `persisted`, and finds the pump already running.
  addEventListener("pageshow", (event) => {
    if (!event.persisted || !stopped) return;
    stopped = false;
    // The same page, back: its first poll may wait on a cold worker, and until
    // it comes back the popover should say connecting, not stalled since
    // before the person left.
    startedAt = Date.now();
    lastPollOkAt = null;
    failedPolls = 0;
    if (!alive) pump();
  });

  pump();
})();
