// What a page can be asked to DO, as opposed to what it can be asked to say.
//
// ## Why this lane and not `do JavaScript`
//
// Safari offers exactly one Apple Event that reaches inside a page, and it
// needs "Allow JavaScript from Apple Events" — a developer-menu toggle that is
// global, permanent, unscoped, and whose state cannot be read. Turning it on to
// click one button leaves every tab in the browser scriptable forever.
//
// A content script is the opposite of that in every respect: Safari grants it
// one website at a time, the user can see and revoke the grant, and it reaches
// nothing on a site they have not allowed. Same capability, consented at the
// granularity a person actually thinks in.
//
// ## Elements are addressed by ID, never by selector
//
// The obvious design is `click(selector)`, and it is wrong here. It requires
// whatever is driving to already know the DOM, which means shipping it the
// page's HTML — tens to hundreds of KB — and hoping the selector it writes
// still matches by the time it arrives. A stale or over-broad selector does not
// fail; it clicks the wrong thing.
//
// So the page hands out the list: `elements` returns the interactive nodes with
// a short id apiece, and `click`/`fill` take one of those ids. An id that no
// longer resolves is an error rather than a different element, which is the
// property that matters — the failure mode of the selector design is silent and
// the failure mode of this one is loud.
//
// IDs live only as long as the page. They die with a navigation, which is
// correct: an id that survived a page change would be an id that could act on
// a page nobody asked about.
//
// Within the page, an id lives as long as its element. Enumerating again hands
// the same element the same id, and does not void the ids of the last list.
// The first version cleared every handle on each enumeration, and a filtered
// list made that bite: on Bing Webmaster Tools a caller listed "Sitemap URL",
// filled it, listed "Submit" to find the button — and the field's id was dead
// for the submit, with an error blaming a navigation that never happened.
//
// ## An id names its page load, not just its element
//
// The first ids were `e1`, `e2`, … counted from 1 in every content script, and
// a command found its tab by URL. Two tabs on the same URL therefore both had
// an `e12`, and a click minted from tab A's enumeration went to whichever tab
// polled first — tab B's `e12` was clicked, irreversibly, and the result said
// nothing about which tab had acted.
//
// So every instance of this script draws a random PAGE token at load and puts
// it in every id it hands out: `3f9a2c1d-e12`. The native handler gives a
// command carrying a token only to the tab that polls with that token, and this
// script refuses one whose token is not its own anyway — so a misrouted
// command, however it got here, is an error and never a click.

(function () {
  /**
   * This page load's token, and the prefix of every id it hands out.
   *
   * 32 random bits. The space only has to keep apart the content scripts alive
   * at one moment — tens, not millions — and the token is paid for once per id
   * in every enumeration, so a longer one costs every caller on every call to
   * guard against a collision that is already one in millions with fifty
   * allowed tabs open.
   *
   * Not a secret and not a defence against the page: page scripts cannot see
   * this world, and the token is only ever a routing label.
   *
   * Reused when one is already there. `network.js` shares this isolated world
   * and loads first, at `document_start`, and mints the token itself so its
   * request ids carry it from the page's first request. Minting a second one
   * here would leave the page with two names: `-r` ids under one, `-e` ids and
   * the poll under the other, and every request id refused as another load's.
   */
  const PAGE =
    typeof window.cupertinoPageToken === "string" && /^[0-9a-f]{8}$/.test(window.cupertinoPageToken)
      ? window.cupertinoPageToken
      : Array.from(crypto.getRandomValues(new Uint8Array(4)), (b) =>
          b.toString(16).padStart(2, "0"),
        ).join("");

  /** Read by `content.js`, which polls with it so the handler can route by it. */
  window.cupertinoPageToken = PAGE;

  /** `<page>-e<n>`, and nothing looser. */
  const ID_SHAPE = /^([0-9a-f]{8})-e\d+$/;

  /** Every element handed out this page-lifetime and still in it, by id. */
  const handles = new Map();
  /** The other way round, so the same element keeps its id across enumerations. */
  const idOf = new WeakMap();
  /**
   * Ids whose element left the page, dropped from `handles` so it does not hold
   * detached nodes alive. Kept only to say "removed" rather than "never handed
   * out" when one comes back.
   */
  const retired = new Set();
  let nextId = 1;

  /**
   * Is this something a person could actually interact with?
   *
   * Visibility is checked geometrically rather than by CSS, because the
   * interesting negatives — a modal's hidden backdrop, an off-screen menu, a
   * zero-height collapsed row — are all laid out and none of them are
   * `display: none`. An element nobody can see must not be offered as clickable.
   */
  function visible(el) {
    const rect = el.getBoundingClientRect();
    if (rect.width === 0 || rect.height === 0) return false;
    const style = getComputedStyle(el);
    if (style.visibility === "hidden" || style.display === "none" || style.opacity === "0") {
      return false;
    }
    if (el.getAttribute("aria-hidden") === "true") return false;
    return true;
  }

  function interactive(el) {
    return visible(el) && !isDisabled(el);
  }

  /**
   * Greyed out, but still on screen and still part of the form.
   *
   * `enumerate` used to drop these with the invisible ones, and that lost the
   * answer to a real question. On a Shopify listing form, "Shopify Online
   * Store" and "Shopify POS" are checkboxes disabled by the radio above them;
   * the enumeration showed their label links and not the boxes, so the form
   * could not be read without falling back to Accessibility. A disabled control
   * is reported and marked instead.
   */
  function isDisabled(el) {
    return isInert(el) || el.getAttribute("aria-disabled") === "true";
  }

  /**
   * Disabled as the browser means it, so that a click on it does nothing: by its
   * own attribute, or by a fieldset around it, which only `:disabled` reports.
   * `aria-disabled` is not that. It is the page's word, and the click still lands.
   */
  function isInert(el) {
    return el.disabled === true || el.matches?.(":disabled") === true;
  }

  /**
   * What to call this element, in the words a person would use.
   *
   * Ordered by how much the page MEANT it: an explicit accessible name beats
   * visible text, which beats a placeholder, which beats the raw value. Falling
   * through to `tagName` is deliberate — an unnamed control is still reportable,
   * and reporting it as "button" is honest where inventing a name would not be.
   */
  function label(el) {
    const aria = tidy(el.getAttribute("aria-label"));
    if (aria) return aria;
    const labelledBy = el.getAttribute("aria-labelledby");
    if (labelledBy) {
      const target = tidy(document.getElementById(labelledBy)?.innerText);
      if (target) return target.slice(0, 120);
    }
    const labelText = tidy(el.labels?.[0]?.innerText);
    if (labelText) return labelText.slice(0, 120);
    // `value` is the visible caption on a submit/button/reset input and NOTHING
    // else. Everywhere else it is what the user typed, which is a second door to
    // the same string `enumerate` is careful about below — a password field
    // whose value leaked out as its "label" would be redacted in name only.
    const caption = CAPTION_VALUE_TYPES.has(inputType(el)) ? el.value : "";
    const text = tidy(el.innerText || caption);
    if (text) return text.slice(0, 120);
    const placeholder = tidy(el.getAttribute("placeholder"));
    if (placeholder) return placeholder.slice(0, 120);
    const title = tidy(el.getAttribute("title"));
    if (title) return title.slice(0, 120);
    return el.tagName.toLowerCase();
  }

  /**
   * A file input's name, from its drop zone when it has none of its own.
   *
   * An input with no label would otherwise be listed as "input", and a form of
   * three drop zones as three identical lines. The zone's text ("Drag your
   * document here or browse") is the next best thing a person reads.
   */
  function fileLabel(el, host) {
    const own = label(el);
    if (own !== "input" || host === el) return own;
    const zone = label(host);
    return zone === host.tagName.toLowerCase() ? own : zone;
  }

  /**
   * A label on one line, without icon glyphs.
   *
   * Icon fonts draw with Private Use Area characters, which `trim` does not
   * treat as whitespace: Bing Webmaster Tools' sidebar links came back as
   * "\nHome" and "\nAI Performance\nBETA", the glyph invisible before the
   * newline. A label is something to match a query against and read, and
   * neither wants the glyph or the line breaks.
   */
  function tidy(text) {
    return String(text || "")
      .replace(/[-\u{F0000}-\u{10FFFF}]/gu, "")
      .replace(/\s+/g, " ")
      .trim();
  }

  /** Where `value` really is the caption a person reads, not what they typed. */
  const CAPTION_VALUE_TYPES = new Set(["submit", "button", "reset"]);

  function inputType(el) {
    if (el.tagName.toLowerCase() !== "input") return "";
    return (el.getAttribute("type") || "text").toLowerCase();
  }

  /** `autocomplete` is a token LIST — "section-a billing cc-number" is a match. */
  function autocompleteTokens(el) {
    return (el.getAttribute("autocomplete") || "").toLowerCase().trim().split(/\s+/);
  }

  const CREDENTIAL_TOKENS = new Set([
    "current-password",
    "new-password",
    "cc-number",
    "cc-csc",
    "cc-exp",
    "cc-exp-month",
    "cc-exp-year",
    "cc-name",
  ]);

  /**
   * Every word the page uses to name a field, in one string to match against.
   *
   * The visible `<label>` is included because plenty of forms name the input
   * `input-2` and put the only human word on the label beside it.
   */
  function fieldWords(el) {
    const parts = [
      el.getAttribute("name"),
      el.getAttribute("id"),
      el.getAttribute("placeholder"),
      el.getAttribute("aria-label"),
      el.labels?.length ? el.labels[0].innerText : "",
    ];
    return parts.filter(Boolean).join(" ").toLowerCase();
  }

  const CODE_WORDS =
    /otp|one[-_ ]?time|2fa|mfa|totp|pass ?code|security ?code|verification ?code|auth(?:entication)? ?code|code ?de ?v[eé]rification/;

  /**
   * Is this field holding something that should not be handed out by default?
   *
   * Two classes, and the difference is the whole opt-in.
   *
   * A CREDENTIAL — a password, a card number — is never returned, whatever any
   * setting says. No tool in this server has a use for one, and the flag below
   * is named for codes; widening it to credentials would make it claim more than
   * its own label does.
   *
   * A CODE is returned only when the caller asked, which is the
   * "Read one-time codes" setting the user turned on by hand.
   *
   * The last rung — a short numeric field — will also catch postal codes,
   * quantities, PINs and years. That is the intended trade and not a bug to fix:
   * with the setting ON the value comes back anyway, and with it OFF a redacted
   * quantity costs the caller one more look at the page, while a leaked one-time
   * code costs an account.
   */
  function classifyField(el) {
    if (inputType(el) === "password") return "credential";
    const tokens = autocompleteTokens(el);
    if (tokens.some((t) => CREDENTIAL_TOKENS.has(t))) return "credential";
    if (tokens.includes("one-time-code")) return "code";

    const words = fieldWords(el);
    if (words && CODE_WORDS.test(words)) return "code";

    const maxLength = Number(el.getAttribute("maxlength"));
    if (maxLength >= 4 && maxLength <= 8) {
      const mode = (el.getAttribute("inputmode") || "").toLowerCase();
      const pattern = el.getAttribute("pattern") || "";
      if (mode === "numeric" || mode === "tel" || /\\d|\[0-9\]/.test(pattern)) return "code";
    }
    return null;
  }

  /** A coarse kind, so a caller can tell a link from a text field without a selector. */
  function kind(el) {
    const tag = el.tagName.toLowerCase();
    if (
      el.getAttribute("role") === "option" &&
      tag !== "option" &&
      tag !== "input" &&
      tag !== "textarea" &&
      tag !== "select"
    )
      return "option";
    if (tag === "a") return "link";
    if (tag === "select") return "select";
    if (tag === "textarea") return "textfield";
    if (tag === "input") {
      const type = (el.getAttribute("type") || "text").toLowerCase();
      if (["button", "submit", "reset", "image"].includes(type)) return "button";
      // Told apart because the question differs: a radio is one answer out
      // of a group, and reading it as an independent checkbox gets the form
      // wrong.
      if (type === "checkbox") return "checkbox";
      if (type === "radio") return "radio";
      // Set with files, never with text: the browser refuses a `value` write
      // on one, and calling it a text field sent agents to type a path into it.
      if (type === "file") return "file";
      return "textfield";
    }
    if (tag === "button") return "button";
    const role = el.getAttribute("role");
    if (role === "button") return "button";
    if (role === "checkbox" || role === "switch") return "checkbox";
    if (role === "radio") return "radio";
    if (el.isContentEditable) return "textfield";
    return "control";
  }

  const SELECTOR = [
    "a[href]",
    "button",
    "input:not([type=hidden])",
    "select",
    "textarea",
    "[role=button]",
    "[role=link]",
    "[role=checkbox]",
    "[role=radio]",
    "[role=option]:not(option)",
    "[role=switch]",
    "[role=tab]",
    "[contenteditable=true]",
    "[onclick]",
  ].join(",");

  /**
   * What to say about a field's contents.
   *
   * `hasValue` is a boolean and never a length. "Is this already filled" is the
   * only question a caller legitimately has about a withheld field, and a
   * password's length is a weak leak bought for nothing.
   */
  function describeValue(el, includeCodes, maxValueChars) {
    const k = kind(el);
    if (k === "checkbox" || k === "radio") return { value: null, checked: isChecked(el) };
    if (k === "file") return describeFiles(el);
    if (k !== "textfield" && k !== "select") return { value: null };
    // A select goes through the same classification as an input:
    // `<select autocomplete="cc-exp-month">` is how most checkouts ask for a
    // card's expiry, and reporting its choice would be a card field leaking
    // through the one element kind the redaction never looked at.
    const held = k === "select" ? selectedText(el) : el.value || "";
    const secrecy = classifyField(el);
    if (secrecy === "credential" || (secrecy === "code" && !includeCodes)) {
      return { value: null, redacted: secrecy, hasValue: held.length > 0 };
    }
    if (held.length <= maxValueChars) return { value: held };
    // Said rather than left to be inferred. A value cut at exactly the cap is
    // otherwise indistinguishable from a field whose own maxlength stopped it,
    // and "is this the page's limit or ours" is exactly the question a caller
    // reviewing a form needs answered.
    return { value: held.slice(0, maxValueChars), valueTruncated: true, valueLength: held.length };
  }

  /**
   * A file field: what it takes, and the names of what it holds.
   *
   * Names only. The bytes are the person's document, and "is something already
   * attached, and is it the right one" is answered by the name.
   */
  function describeFiles(el) {
    const names = Array.from(el.files || []).map((f) => f.name);
    const accept = tidy(el.getAttribute("accept"));
    return {
      value: null,
      ...(names.length > 0 ? { files: names } : {}),
      ...(accept ? { accept } : {}),
      ...(el.multiple === true ? { multiple: true } : {}),
    };
  }

  /**
   * Where a file input is on screen, when it is not on screen itself.
   *
   * Nearly every upload control hides its input — `display: none` inside a
   * styled drop zone, as react-dropzone builds them — and draws the zone
   * instead. The zone is what a person sees and what `inView` is about; the
   * input is what takes the files. The nearest visible ancestor stands in for
   * it, short of `body`: an input with no visible box around it is one nobody
   * could drop onto either.
   */
  function fileHost(el) {
    if (visible(el)) return el;
    for (let up = el.parentElement; up; up = up.parentElement) {
      const tag = up.tagName.toLowerCase();
      if (tag === "body" || tag === "html") return null;
      if (visible(up)) return up;
    }
    return null;
  }

  // Workday paints a radio beside an invisible native input. Only its own
  // visible label can stand in for it. Keep the handle on the input so
  // checked, disabled and activation all refer to the same control.
  function controlHost(el, k) {
    if (k === "file") return fileHost(el);
    if (visible(el)) return el;
    if (
      (k === "radio" || k === "checkbox") &&
      el.tagName === "INPUT" &&
      el.getAttribute("aria-hidden") !== "true" &&
      !el.hidden
    ) {
      return Array.from(el.labels || []).find(visible) || null;
    }
    return null;
  }

  /**
   * Ticked or not. `"mixed"` for a tri-state box, because rounding it to either
   * boolean would misreport a "select all" that is partly selected.
   */
  function isChecked(el) {
    if (el.tagName.toLowerCase() === "input") {
      if (el.indeterminate === true) return "mixed";
      return el.checked === true;
    }
    const aria = el.getAttribute("aria-checked");
    return aria === "mixed" ? "mixed" : aria === "true";
  }

  /** The option text a person sees, not the `value` attribute behind it. */
  function selectedText(el) {
    const options = Array.from(el.selectedOptions || []);
    return options.map(optionText).join(", ");
  }

  /** One option's text as a person reads it. */
  function optionText(o) {
    return (o.label || o.text || "").trim();
  }

  /** What `elements` returns of a field's value when the caller names no cap. */
  const DEFAULT_VALUE_CHARS = 200;
  /** And the most it will return when one does. */
  const MAX_VALUE_CHARS = 20000;

  /**
   * Enumerate what can be acted on.
   *
   * An element listed before keeps its id, so a caller can list a field, then
   * list again to find the button, and still use both. Ids whose element has
   * left the page are retired here, which is the only bookkeeping they need.
   *
   * Capped, and the cap is not a performance guard — it is the same argument the
   * page-capture store makes about size. A search results page has hundreds of
   * links and a caller that receives all of them cannot reason about any of
   * them; a bounded list with a `truncated` flag is more useful than a complete
   * one nobody reads.
   */
  function enumerate(limit, includeCodes, maxValueChars, filter = {}) {
    for (const [id, el] of handles) {
      if (el.isConnected) continue;
      handles.delete(id);
      retired.add(id);
    }
    const found = [];
    const all = document.querySelectorAll(SELECTOR);
    // Applied HERE, before the cap, rather than by the caller afterwards: on a
    // form of 183 fields the one wanted is rarely in the first sixty, and a
    // filter run over a capped list cannot find what the cap dropped. Matched
    // on the label and a link's address, never on a value, so a filter cannot
    // be used to probe what a withheld field holds.
    const query = typeof filter.query === "string" ? filter.query.toLowerCase() : "";
    const wantKind = typeof filter.kind === "string" ? filter.kind : "";
    const inViewOnly = filter.inViewOnly === true;
    const filtered = Boolean(query || wantKind || inViewOnly);
    // Whether anything that qualifies was left out by the cap. Found by
    // carrying on to the NEXT qualifying element, rather than by comparing
    // against every node the selector matched, which counted invisible and
    // filtered-out nodes as "more" and called a one-match filter truncated.
    let truncated = false;
    for (const el of all) {
      const k = kind(el);
      const shown = controlHost(el, k);
      if (!shown) continue;
      if (wantKind && k !== wantKind) continue;
      const text = k === "file" ? fileLabel(el, shown) : label(el);
      const href = el.tagName.toLowerCase() === "a" ? el.href || null : null;
      if (
        query &&
        !text.toLowerCase().includes(query) &&
        !(href && href.toLowerCase().includes(query))
      ) {
        continue;
      }
      const rect = shown.getBoundingClientRect();
      // Whether it is on screen RIGHT NOW, which is different from existing.
      // A caller choosing between two plausible matches should prefer the one
      // the user can see.
      const inView =
        rect.top >= 0 &&
        rect.left >= 0 &&
        rect.bottom <= (window.innerHeight || 0) &&
        rect.right <= (window.innerWidth || 0);
      if (inViewOnly && !inView) continue;
      if (found.length >= limit) {
        truncated = true;
        break;
      }
      const id = handleFor(el);
      found.push({
        id,
        kind: k,
        label: text,
        inView,
        href,
        ...describeValue(el, includeCodes, maxValueChars),
        // Only when true, so the ordinary element carries no extra key.
        ...(isDisabled(el) ? { disabled: true } : {}),
      });
    }
    return {
      // Said once as well as in every id, so the answer names which page load
      // it came from without the caller having to parse one.
      page: PAGE,
      elements: found,
      truncated,
      // Said by the page, so the server can tell a filtered list from one an
      // older content script returned whole, ignoring a filter it never knew.
      ...(filtered ? { filtered: true } : {}),
    };
  }

  /**
   * The id this element answers to, minted on first sight.
   *
   * Set in `handles` every time, not only when minted: an element the page took
   * out and put back (a framework moving a node) was retired, and is live again.
   */
  function handleFor(el) {
    let id = idOf.get(el);
    if (!id) {
      id = PAGE + "-e" + nextId++;
      idOf.set(el, id);
    }
    handles.set(id, el);
    retired.delete(id);
    return id;
  }

  function resolve(id) {
    const owner = ID_SHAPE.exec(String(id))?.[1];
    if (!owner) {
      throw new Error(
        '"' +
          id +
          '" is not an element id. IDs look like "' +
          PAGE +
          '-e12" and come only from an "elements" call — enumerate and use one as given.',
      );
    }
    // The check that makes a misrouted command harmless. The handler should
    // never deliver one, but an id from another page load must not reach the
    // lookup below, where this page's own element of the same number would
    // answer to it.
    if (owner !== PAGE) {
      throw new Error(
        'Element "' +
          id +
          '" was handed out by a different page load, not this one, so this tab will not act ' +
          "on it. Its page may have reloaded or navigated; enumerate again.",
      );
    }
    const el = handles.get(id);
    if (!el && !retired.has(id)) {
      throw new Error(
        'No element "' +
          id +
          '" on this page: this page load never handed that id out. Use an id exactly as ' +
          'an "elements" call returned it.',
      );
    }
    if (!el || !el.isConnected) {
      throw new Error(
        'Element "' +
          id +
          '" is no longer in the page. It was removed after it was enumerated; enumerate again.',
      );
    }
    return el;
  }

  /**
   * Click, the way a person does.
   *
   * `el.click()` rather than a synthesised MouseEvent: it is what the DOM offers
   * for exactly this, it runs the element's default action, and it does not
   * pretend to coordinates that were never real. Scrolled into view first
   * because a click on an off-screen element is legitimate but invisible, and a
   * user watching their own browser should see what was done to it.
   */
  function click(id) {
    const el = resolve(id);
    // Named BEFORE the click, so the result names the button that was clicked
    // and not the state it went to ("Submit", not "Submitting"). The new label,
    // when there is one, is worth saying too: it is the page answering.
    const before = label(el);
    const k = kind(el);
    if (isInert(el)) {
      throw new Error(
        'Element "' +
          id +
          '" is disabled on the page, so it was not clicked: the browser ' +
          "ignores a click on it. Something else on the page has to enable it first.",
      );
    }
    let shown = el;
    if (k === "radio" || k === "checkbox" || k === "option") {
      shown = controlHost(el, k);
      if (!shown || isDisabled(el)) throw new Error("This choice is hidden or disabled.");
    }
    // Read before the click, which can be what clears it.
    const marked = isDisabled(el);
    shown.scrollIntoView({ block: "center", behavior: "instant" });
    el.click();
    const after = el.isConnected ? label(el) : before;
    return {
      clicked: id,
      label: before,
      kind: kind(el),
      ...(after !== before ? { labelAfter: after } : {}),
      ...(marked ? { markedDisabled: true } : {}),
    };
  }

  /**
   * A form's own property or method, past a field that shadows it.
   *
   * A form's named fields are properties of the form, ahead of its own: with
   * `<input name="action">`, as WordPress, phpBB and MediaWiki forms have,
   * `form.action` IS that input. So the form's own getter is called from the
   * prototype, and where there is no prototype to ask, the attribute is read.
   */
  function formOwn(form, name) {
    const proto = typeof HTMLFormElement === "function" ? HTMLFormElement.prototype : null;
    const descriptor = proto ? Object.getOwnPropertyDescriptor(proto, name) : undefined;
    if (descriptor?.get) return descriptor.get.call(form);
    if (descriptor && typeof descriptor.value === "function") {
      return descriptor.value.bind(form);
    }
    const own = form[name];
    if (typeof own === "function") return own.bind(form);
    if (typeof own !== "string" && typeof form.getAttribute === "function") {
      const attr = form.getAttribute(name);
      if (attr !== null) return attr;
    }
    return own;
  }

  function isSubmitButton(el) {
    const tag = String(el.tagName || "").toLowerCase();
    const type = (el.getAttribute?.("type") || "").toLowerCase();
    if (tag === "button") return type === "" || type === "submit";
    return tag === "input" && (type === "submit" || type === "image");
  }

  /**
   * Submit the form an element belongs to, as pressing Enter in it would.
   *
   * Not a synthetic Enter key: a content script's KeyboardEvent arrives with
   * `isTrusted: false`, and the browser runs no default action for it, so the
   * form would not submit and nothing would say so. What Enter actually does
   * is CLICK the form's default button, its first submit button, and so this
   * does: a page that does its work in that button's click handler (prevent
   * the default, send with fetch) gets that, rather than a native submission
   * that would put the fields in the URL. The button's `name=value`,
   * `formaction` and `formmethod` come along as they would. With no default
   * button, `requestSubmit()` is the DOM's own "submit as a person would": it
   * fires `submit`, where a React or Vue form does its work. `form.submit()`
   * would skip that and post what the DOM holds behind the framework's back.
   * And a disabled default button means Enter does nothing, so this does
   * nothing too and says why.
   *
   * A form that fails its own validation is NOT submitted, and the answer
   * names the fields and the browser's own message for each, which is what a
   * person would have been shown, unless the form or the button says
   * `novalidate`, in which case the browser would not have checked either.
   */
  function submit(id) {
    const el = resolve(id);
    const form = el.form || (typeof el.closest === "function" ? el.closest("form") : null);
    if (!form) {
      throw new Error(
        'Element "' +
          id +
          '" is not inside a form, so there is nothing to submit. If the page sends it with a ' +
          "button, use apple_safari_click on that button.",
      );
    }
    const fields = Array.from(formOwn(form, "elements") || []);
    const submitter = isSubmitButton(el) ? el : fields.find(isSubmitButton) || null;
    if (submitter && isDisabled(submitter)) {
      throw new Error(
        "The form's submit button (\"" +
          label(submitter) +
          '") is disabled, so pressing Enter would do nothing here, and nothing was done. ' +
          "Pages usually enable it once the form is complete.",
      );
    }
    const novalidate = formOwn(form, "noValidate") === true || submitter?.formNoValidate === true;
    const checkValidity = formOwn(form, "checkValidity");
    if (!novalidate && typeof checkValidity === "function" && !checkValidity()) {
      const invalid = [];
      for (const field of fields) {
        if (field.validity && field.validity.valid === false) {
          invalid.push(label(field) + ": " + (field.validationMessage || "invalid"));
        }
      }
      throw new Error(
        "The form was not submitted: it fails its own validation" +
          (invalid.length ? " (" + invalid.join("; ") + ")" : "") +
          ". Fill those fields and submit again.",
      );
    }
    const requestSubmit = formOwn(form, "requestSubmit");
    if (!submitter && typeof requestSubmit !== "function") {
      throw new Error(
        "This page's form cannot be submitted the way a person would (no requestSubmit). Use " +
          "apple_safari_click on its submit button.",
      );
    }
    el.scrollIntoView?.({ block: "center", behavior: "instant" });
    if (submitter) submitter.click();
    else requestSubmit();
    const action = formOwn(form, "action");
    const method = formOwn(form, "method");
    return {
      submitted: id,
      via: submitter ? "button" : "form",
      ...(submitter ? { button: label(submitter) } : {}),
      action: typeof action === "string" && action ? action : null,
      method: (typeof method === "string" && method ? method : "get").toLowerCase(),
    };
  }

  /**
   * Type into a field, or choose an option in a select.
   *
   * ## The value goes through the PROTOTYPE's setter, not `el.value =`
   *
   * The first version assigned `el.value` and fired `input` and `change`, on
   * the theory that the events are what make a framework notice. For React —
   * Shopify, and most of the forms anyone asks to have filled — that is
   * silently wrong. React installs its own `value` accessor on each input
   * INSTANCE and records every value written through it; when `input` fires,
   * it compares that record against the DOM and calls `onChange` only if they
   * differ. An `el.value =` writes the record too, so they never differ: the
   * text appears in the box, React's state keeps the old value, and a Save
   * sends the old one.
   *
   * The setter on the element's prototype (`HTMLInputElement.prototype`,
   * `HTMLTextAreaElement.prototype`) changes the DOM without touching the
   * record, which is exactly what a person's keystroke does. Frameworks with
   * no such tracking see the same write, so nothing is lost for them.
   *
   * ## The events are still the point
   *
   * `input` and `change`, bubbling, are what make a page believe a person
   * typed. React reads `input`; plenty of hand-written forms only read
   * `change`.
   */
  function fill(id, text, files) {
    const el = resolve(id);
    const k = kind(el);
    if (files !== undefined) return attach(id, el, k, files);
    if (k === "file") {
      throw new Error(
        'Element "' +
          id +
          '" is a file field, which takes files, not text. Pass `files` with the paths of the ' +
          "documents to attach.",
      );
    }
    // Refused rather than approximated: "fill" a checkbox with "true" has no
    // meaning a caller could rely on, and clicking is already the exact verb.
    if (k === "checkbox" || k === "radio") {
      throw new Error(
        'Element "' +
          id +
          '" is a ' +
          k +
          ", which is set by clicking, not by typing. Read its `checked` from page_elements, " +
          "then click it only if it is not already what you want — a click toggles.",
      );
    }
    // Refused for the opposite reason: here the write WOULD succeed. A link, a
    // button or a clickable div takes `el.value = text` without complaint, it
    // changes nothing anyone can see, and the old answer — `{filled}` — told the
    // caller it had typed into a field that does not exist.
    if (k !== "textfield" && k !== "select") {
      throw new Error(
        'Element "' +
          id +
          '" is a ' +
          k +
          ", not a field, so there is nothing in it to type into. Fill takes a text field, a " +
          "textarea, an editable region, a select or, with `files`, a file field; to act on a " +
          k +
          ", click it.",
      );
    }
    if (isInert(el)) {
      throw new Error(
        'Element "' + id + '" is disabled on the page; a person could not type in it either.',
      );
    }
    el.scrollIntoView({ block: "center", behavior: "instant" });
    el.focus();
    let chose;
    if (k === "select") {
      chose = choose(el, text);
    } else if (el.isContentEditable) {
      el.textContent = text;
    } else {
      const before = el.value;
      setValue(el, text);
      // A date, time or number input keeps "" in place of a value it cannot
      // parse, without a word: the answer would be `{filled}` over a field this
      // had just emptied. A colour or a slider keeps a value of its own instead.
      const type = String(el.type || "").toLowerCase();
      if (!tookValue(el, type, text)) {
        setValue(el, before);
        throw new Error(
          'Element "' +
            id +
            '" did not take "' +
            text +
            '": ' +
            (type === "range"
              ? "a slider here takes a number from " +
                (el.min || "0") +
                " to " +
                (el.max || "100") +
                ", in steps of " +
                (el.step || "1") +
                "."
              : VALUE_FORMATS[type]
                ? "a " + type + " field takes " + VALUE_FORMATS[type] + "."
                : "the browser discarded it as not a valid value for this field.") +
            " What it held is unchanged.",
        );
      }
    }
    el.dispatchEvent(new Event("input", { bubbles: true }));
    el.dispatchEvent(new Event("change", { bubbles: true }));
    return chose === undefined
      ? { filled: id, label: label(el) }
      : { filled: id, label: label(el), chose };
  }

  /**
   * Whether the field now holds `text`, as far as the browser lets a script tell.
   *
   * A slider is compared as a number, since the browser writes `7.0` back as
   * `7`. A colour is only known to be refused by the black it falls back to:
   * browsers differ in the spellings they take, and rewrite the ones they do.
   */
  function tookValue(el, type, text) {
    if (type === "range") return text.trim() !== "" && Number(text) === Number(el.value);
    if (type === "color") {
      return el.value !== "#000000" || /^(#000|#000000|black)$/i.test(text.trim());
    }
    return text === "" || el.value !== "";
  }

  /** What the inputs that parse their value take, whatever format they show it in. */
  const VALUE_FORMATS = {
    date: "YYYY-MM-DD",
    time: "HH:MM, on a 24-hour clock",
    "datetime-local": "YYYY-MM-DDTHH:MM",
    month: "YYYY-MM",
    week: "YYYY-Www, such as 2026-W05",
    number: "a plain number, such as 1234.5",
    color: "#rrggbb, such as #336699",
  };

  /**
   * Put files into a file field, as choosing them in the file picker does.
   *
   * ## How a page that cannot read the disk gets a file
   *
   * It does not read it: the server does, and the bytes come with the command,
   * base64 in `files[].data`. Here they become `File` objects in a
   * `DataTransfer`, whose `files` list is the one kind of `FileList` a script
   * can make, and that list is assigned to the input. Then `input` and
   * `change`, bubbling, as the picker fires them. React reads a file input
   * through the native `change` event (react-dropzone's `onChange` on the
   * hidden input is exactly that), and it keeps no record of `files` to
   * compare against, so the plain assignment is enough here, unlike `value`.
   *
   * ## What it refuses, and why before rather than after
   *
   * A file outside `accept`, or a second file in a single-file field, is
   * refused here, naming the rule. The page would refuse it too, but quietly:
   * react-dropzone sends it to `onDropRejected`, and the caller, told
   * `{filled}`, would believe a document was attached that never was.
   */
  function attach(id, el, k, files) {
    if (k !== "file") {
      throw new Error(
        'Element "' +
          id +
          '" is a ' +
          k +
          ", not a file field. A drop zone takes its files through the file input inside it: " +
          'list the page with kind "file" and use that id.',
      );
    }
    if (!Array.isArray(files) || files.length === 0) {
      throw new Error("No files to attach.");
    }
    if (isInert(el)) {
      throw new Error(
        'Element "' + id + '" is disabled on the page; a person could not attach to it either.',
      );
    }
    if (files.length > 1 && el.multiple !== true) {
      throw new Error(
        'Element "' +
          id +
          '" takes one file, and ' +
          files.length +
          " were given. Attach one, or find the field each document belongs in.",
      );
    }
    const accept = tidy(el.getAttribute("accept"));
    const refused = files.filter((f) => !accepts(accept, f));
    if (refused.length > 0) {
      throw new Error(
        "This field accepts " +
          accept +
          ", and " +
          refused.map((f) => '"' + f.name + '"' + (f.type ? " (" + f.type + ")" : "")).join(", ") +
          (refused.length > 1 ? " are" : " is") +
          " not that. Nothing was attached.",
      );
    }
    if (typeof DataTransfer !== "function" || typeof File !== "function") {
      throw new Error("This Safari cannot build a file list for a page (no DataTransfer).");
    }
    const list = new DataTransfer();
    for (const f of files) list.items.add(toFile(f));
    (fileHost(el) || el).scrollIntoView({ block: "center", behavior: "instant" });
    el.files = list.files;
    el.dispatchEvent(new Event("input", { bubbles: true }));
    el.dispatchEvent(new Event("change", { bubbles: true }));
    return {
      filled: id,
      label: fileLabel(el, fileHost(el) || el),
      attached: files.map((f) => f.name),
    };
  }

  /**
   * Whether `accept` lets a file in, read the way the picker reads it: a
   * `.ext` token by name, `type/*` by family, anything else as a whole type.
   * No `accept` takes anything. So does a wildcard for every type, which is not
   * a type but which pages write, and the picker reads as no restriction.
   */
  function accepts(accept, file) {
    if (!accept) return true;
    const name = String(file.name || "").toLowerCase();
    const type = String(file.type || "").toLowerCase();
    return accept
      .toLowerCase()
      .split(",")
      .map((t) => t.trim())
      .filter(Boolean)
      .some((token) => {
        if (token === "*" || token === "*/*") return true;
        if (token.startsWith(".")) return name.endsWith(token);
        if (token.endsWith("/*")) return type.startsWith(token.slice(0, -1));
        return type === (TYPE_ALIASES[token] || token);
      });
  }

  /** Types pages ask for by a name other than the one the file carries. */
  const TYPE_ALIASES = {
    "image/jpg": "image/jpeg",
    "application/x-zip-compressed": "application/zip",
  };

  /** One `{name, type, lastModified, data}` from the server, as a `File`. */
  function toFile(f) {
    const binary = atob(String(f.data || ""));
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
    return new File([bytes], String(f.name), {
      type: String(f.type || ""),
      lastModified: typeof f.lastModified === "number" ? f.lastModified : Date.now(),
    });
  }

  /**
   * Write `value` the way the browser does, past any accessor a framework has
   * put on the instance. See `fill`.
   *
   * The nearest setter up the prototype chain rather than a named prototype,
   * so a custom element that subclasses an input still reaches the native one.
   */
  function setValue(el, text) {
    for (let proto = Object.getPrototypeOf(el); proto; proto = Object.getPrototypeOf(proto)) {
      const setter = Object.getOwnPropertyDescriptor(proto, "value")?.set;
      if (setter) {
        setter.call(el, text);
        return;
      }
    }
    el.value = text;
  }

  /**
   * Pick the option a person would pick: by the words they see.
   *
   * `page_elements` reports a select's value as its option TEXT, so that is
   * what a caller has to hand back. The hidden `value` attribute is accepted
   * too, and a case-insensitive match last, but nothing looser — a near-miss
   * that chose the wrong option would be a wrong answer submitted with
   * confidence, where an error listing the real options costs one more call.
   */
  function choose(el, text) {
    const options = Array.from(el.options || []);
    const wanted = text.trim();
    const match =
      options.find((o) => optionText(o) === wanted) ||
      options.find((o) => o.value === text) ||
      options.find((o) => optionText(o).toLowerCase() === wanted.toLowerCase());
    if (!match) {
      const offered = options.slice(0, 25).map((o) => '"' + optionText(o) + '"');
      throw new Error(
        'No option "' +
          text +
          '" in this select. It offers ' +
          offered.join(", ") +
          (options.length > 25 ? ", and " + (options.length - 25) + " more." : "."),
      );
    }
    if (match.disabled) {
      throw new Error('The option "' + optionText(match) + '" is disabled on the page.');
    }
    // By index, so two options sharing a `value` still choose the one named.
    el.selectedIndex = options.indexOf(match);
    return optionText(match);
  }

  /**
   * The keys `key` can press, with the legacy `keyCode` old handlers still read.
   *
   * Navigation keys only. A content script's KeyboardEvent arrives with
   * `isTrusted: false`, so the browser runs no default action for it: no
   * character is typed, no Backspace deletes, no Space clicks. What a page does
   * in its OWN key handlers does run — a menu that opens on ArrowDown, a
   * dialog that closes on Escape, a chat box that sends on Enter — and that is
   * what these are for. Text is typed with `fill`, a form sent with `submit`.
   */
  const KEYS = {
    Tab: { code: "Tab", keyCode: 9 },
    Enter: { code: "Enter", keyCode: 13 },
    Escape: { code: "Escape", keyCode: 27 },
    ArrowUp: { code: "ArrowUp", keyCode: 38 },
    ArrowDown: { code: "ArrowDown", keyCode: 40 },
    ArrowLeft: { code: "ArrowLeft", keyCode: 37 },
    ArrowRight: { code: "ArrowRight", keyCode: 39 },
    Home: { code: "Home", keyCode: 36 },
    End: { code: "End", keyCode: 35 },
    PageUp: { code: "PageUp", keyCode: 33 },
    PageDown: { code: "PageDown", keyCode: 34 },
  };

  /** What can take focus from the keyboard, before tabindex and visibility. */
  const FOCUSABLE = [
    "a[href]",
    "area[href]",
    "button",
    "input:not([type=hidden])",
    "select",
    "textarea",
    "iframe",
    "summary",
    "[tabindex]",
    "[contenteditable]",
  ].join(",");

  function tabIndexOf(el) {
    return typeof el.tabIndex === "number" ? el.tabIndex : 0;
  }

  /**
   * The page's Tab order, as the HTML standard lays it out: positive
   * `tabindex` first, by value and then document order, then everything at 0
   * in document order. A radio group is one stop, at its checked radio or, with
   * none checked, its first. Shadow roots and frames are not entered.
   *
   * The standard's order, not Safari's default one: Safari skips links and
   * buttons unless "Press Tab to highlight each item" is on, and an order that
   * changed with a setting nobody can read would make the answer unpredictable.
   * The result says where focus landed, which settles it either way.
   */
  function tabOrder() {
    const candidates = Array.from(document.querySelectorAll(FOCUSABLE)).filter((el) => {
      if (isInert(el)) return false;
      if (typeof el.tabIndex === "number" && el.tabIndex < 0) return false;
      if (el.getAttribute?.("contenteditable") === "false") return false;
      return visible(el);
    });
    const kept = candidates.filter((el) => {
      if (String(el.tagName).toLowerCase() !== "input") return true;
      if ((el.getAttribute("type") || "").toLowerCase() !== "radio") return true;
      const name = el.getAttribute("name");
      if (!name) return true;
      const group = candidates.filter(
        (o) =>
          String(o.tagName).toLowerCase() === "input" &&
          (o.getAttribute("type") || "").toLowerCase() === "radio" &&
          o.getAttribute("name") === name &&
          (o.form || null) === (el.form || null),
      );
      const checked = group.find((o) => o.checked === true);
      return checked ? checked === el : group[0] === el;
    });
    const positive = kept
      .filter((el) => tabIndexOf(el) > 0)
      .map((el, i) => [el, i])
      .toSorted((a, b) => tabIndexOf(a[0]) - tabIndexOf(b[0]) || a[1] - b[1])
      .map(([el]) => el);
    return positive.concat(kept.filter((el) => tabIndexOf(el) <= 0));
  }

  /**
   * Where Tab (or Shift-Tab) takes focus from `from`.
   *
   * An element outside the order — the body, a div a click focused, a field
   * with `tabindex=-1` — moves to the first stop after it in the document, as
   * a browser does, so Tab from "nothing focused" lands on the first field.
   */
  function nextInTabOrder(from, backwards) {
    const order = tabOrder();
    if (order.length === 0) return null;
    let at = order.indexOf(from);
    if (at === -1) {
      if (!from || from === document.body || from === document.documentElement) {
        return backwards ? order[order.length - 1] : order[0];
      }
      // FOLLOWING (4), which a descendant also is: Tab from a focused dialog
      // goes into it.
      const after = (el) =>
        typeof from.compareDocumentPosition === "function" &&
        (from.compareDocumentPosition(el) & 4) !== 0;
      const firstAfter = order.findIndex(after);
      if (backwards) {
        return firstAfter === -1 ? order[order.length - 1] : order[firstAfter - 1] || null;
      }
      return firstAfter === -1 ? null : order[firstAfter];
    }
    at += backwards ? -1 : 1;
    return order[at] || null;
  }

  function keyEvent(type, name, spec, shift) {
    const event = new KeyboardEvent(type, {
      key: name,
      code: spec.code,
      shiftKey: shift,
      bubbles: true,
      cancelable: true,
      composed: true,
    });
    // `keyCode` and `which` are not in the init dictionary, and handlers older
    // than `key` still read nothing else, so an Escape they cannot recognise
    // would close nothing.
    for (const prop of ["keyCode", "which"]) {
      try {
        Object.defineProperty(event, prop, { get: () => spec.keyCode });
      } catch {
        // A browser that will not let it be shadowed still delivers `key`.
      }
    }
    return event;
  }

  /** The element as the answer names it: its id, so the caller can act on it next. */
  function describeFocus(el) {
    if (!el || el === document.body || el === document.documentElement) return null;
    return { id: handleFor(el), kind: kind(el), label: label(el) };
  }

  /**
   * Press a key, on an element or on whatever has focus.
   *
   * keydown, then (for Enter) keypress, then keyup, the order a person's press
   * makes, each bubbling and cancelable. The page's own handlers run; the
   * browser's default action does not, because the events are untrusted —
   * except for Tab, whose default this performs itself: when the page did not
   * cancel the keydown, focus moves to the next stop in the Tab order (the
   * previous with `shift`), which fires the blur and focus events a framework
   * validates on. keyup goes where focus ended, as it does for a person.
   *
   * With an element, it is focused first, as a click into it would.
   */
  function key(id, name, shift) {
    const spec = Object.prototype.hasOwnProperty.call(KEYS, name) ? KEYS[name] : null;
    if (!spec) {
      throw new Error('No key "' + name + '". This presses ' + Object.keys(KEYS).join(", ") + ".");
    }
    let target;
    if (id != null) {
      target = resolve(id);
      if (isDisabled(target)) {
        throw new Error(
          'Element "' + id + '" is disabled on the page; a person could not press a key in it.',
        );
      }
      target.scrollIntoView?.({ block: "center", behavior: "instant" });
      target.focus?.();
    } else {
      target = document.activeElement || document.body;
    }
    const shiftKey = shift === true;
    const sentTo = describeFocus(target);
    const proceeded = target.dispatchEvent(keyEvent("keydown", name, spec, shiftKey));
    if (name === "Enter" && proceeded) {
      target.dispatchEvent(keyEvent("keypress", name, spec, shiftKey));
    }
    let moved = false;
    if (name === "Tab" && proceeded) {
      const next = nextInTabOrder(target, shiftKey);
      if (next) {
        next.focus();
        next.scrollIntoView?.({ block: "nearest", behavior: "instant" });
      } else {
        target.blur?.();
      }
      moved = true;
    }
    const now = document.activeElement || document.body;
    now.dispatchEvent(keyEvent("keyup", name, spec, shiftKey));
    return {
      pressed: (shiftKey ? "Shift+" : "") + name,
      sentTo,
      // The page cancelled the keydown: its handler took the key, and for Tab
      // that means focus was left where the page put it.
      ...(proceeded ? {} : { prevented: true }),
      ...(name === "Tab" ? { focusMoved: moved } : {}),
      focused: describeFocus(document.activeElement),
    };
  }

  function scroll(direction) {
    const by = direction === "up" ? -window.innerHeight * 0.8 : window.innerHeight * 0.8;
    window.scrollBy({ top: by, behavior: "instant" });
    return { scrolledTo: Math.round(window.scrollY) };
  }

  /** Half-width of the excerpt handed back around a digit run. */
  const EXCERPT_PAD = 120;
  /** How far a boundary may creep outward to avoid cutting a number in half. */
  const EXCERPT_CREEP = 32;
  /** Characters that mean "this number is still going". */
  const NUMBERISH = /[\d.,\s()+-]/;

  /**
   * Find the digit runs a page is SHOWING, with enough text around each one for
   * the server to judge them.
   *
   * ## Why this exists next to `elements`
   *
   * `enumerate` returns things you can click or type into. The ordinary 2FA
   * case is neither: the code arrives as TEXT — "Your verification code is
   * 123456" in a webmail message, an issuer dashboard, a bank's confirmation
   * panel. There is no input to enumerate, so no setting makes `elements` see
   * it.
   *
   * The capture store cannot answer it either. A capture is taken at
   * `document_idle` and again after a route change; a code that arrives by XHR
   * into an already-loaded tab was never captured. This runs at command time
   * against the live DOM, which is the only thing that sees it.
   *
   * ## Why excerpts rather than the code itself
   *
   * The judgement lives in one tested place on the server, and duplicating it
   * here would be a second copy that drifts. So this returns bounded text and
   * decides nothing: no scoring, no keyword list, no "this looks like an OTP".
   *
   * ## The boundary creep is not cosmetic
   *
   * Slicing a fixed window out of "4111 1111 1111 1111" hands the server a
   * fragment that its own card-number disqualification would have caught in
   * full. So each boundary creeps outward while it is still sitting inside a
   * number, and a card number arrives whole and is rejected whole.
   */
  function findCodes(limit) {
    // An XML document or a frameset has no body, and a null root makes
    // createTreeWalker throw. "No codes here" is the honest answer for those,
    // not an error the caller has to interpret.
    if (!document.body) {
      return {
        excerpts: [],
        truncated: false,
        scannedAt: new Date().toISOString(),
        pageAgeSeconds: Math.round(performance.now() / 1000),
      };
    }
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
      acceptNode(node) {
        const parent = node.parentElement;
        if (!parent) return NodeFilter.FILTER_REJECT;
        const tag = parent.tagName.toLowerCase();
        if (tag === "script" || tag === "style" || tag === "noscript" || tag === "template") {
          return NodeFilter.FILTER_REJECT;
        }
        // A compose box holds what the USER is typing. Reading it back is the
        // same act as reading a field's value, which this lane withholds.
        if (parent.closest("[contenteditable=true]")) return NodeFilter.FILTER_REJECT;
        if (parent.closest('[aria-hidden="true"]')) return NodeFilter.FILTER_REJECT;
        if (!interactive(parent)) return NodeFilter.FILTER_REJECT;
        return NodeFilter.FILTER_ACCEPT;
      },
    });

    const excerpts = [];
    let truncated = false;
    let node;
    while ((node = walker.nextNode())) {
      const text = node.nodeValue || "";
      if (!/\d{4,8}/.test(text)) continue;
      if (excerpts.length >= limit) {
        truncated = true;
        break;
      }
      let start = 0;
      let end = text.length;
      if (text.length > EXCERPT_PAD * 2) {
        const hit = text.search(/\d{4,8}/);
        start = Math.max(0, hit - EXCERPT_PAD);
        end = Math.min(text.length, hit + EXCERPT_PAD);
        let creep = 0;
        while (start > 0 && creep < EXCERPT_CREEP && NUMBERISH.test(text[start - 1])) {
          start--;
          creep++;
        }
        creep = 0;
        while (end < text.length && creep < EXCERPT_CREEP && NUMBERISH.test(text[end])) {
          end++;
          creep++;
        }
      }
      const rect = node.parentElement.getBoundingClientRect();
      excerpts.push({
        text: text.slice(start, end).trim(),
        inView: rect.top >= 0 && rect.bottom <= (window.innerHeight || 0),
      });
    }

    return {
      excerpts,
      truncated,
      scannedAt: new Date().toISOString(),
      // Time since navigation start. An UPPER bound on how old anything on this
      // page can be, and never a lower one — see the tool description.
      pageAgeSeconds: Math.round(performance.now() / 1000),
    };
  }

  /**
   * The page's readable text, as laid out, whitespace collapsed.
   *
   * Shared with `content.js`, which stores the same extraction as a capture —
   * the manifest loads this file first, so it can. One implementation, so a
   * live read and a capture of the same page can never disagree about what
   * "the text" is.
   *
   * `innerText` of the LIVE body. The first version read it on a detached
   * clone, to strip script and style without touching the page — but a node
   * that is not rendered answers `innerText` with its `textContent`, so the
   * clone had no line breaks and kept every CSS-hidden label. Bing Webmaster
   * Tools read as "HomeHomeSearch PerformanceSearch Performance…", its table
   * as "Sitemap URLLast submitLast crawl". The rendered body already leaves out
   * script, style, noscript and template, since none of them display, and
   * reading it changes nothing.
   */
  function readableText() {
    return (document.body?.innerText || "")
      .replace(/[ \t\u00a0]+/g, " ")
      .replace(/\n{3,}/g, "\n\n")
      .trim();
  }

  window.cupertinoReadableText = readableText;

  /** The ceiling on a live read, whatever the server asks for — the capture's own html cap. */
  const READ_HARD_CAP = 1024 * 1024;

  /**
   * The page as it is NOW, for `read_page`.
   *
   * ## Why the capture was not enough
   *
   * A capture is taken at load and again once the DOM settles, and then never
   * again until the route changes. Shopify's app-submission form showed what
   * that misses: the React shell rendered, went quiet while it fetched the
   * form, the settle watcher took the quiet for "done" — and the stored page was
   * "Skip to content" for as long as the tab stayed open, while this very lane
   * could enumerate every field on it.
   *
   * So a read asks the page directly when the page is there to ask, and the
   * capture becomes what it should have been all along: the answer for a tab
   * that cannot answer.
   *
   * Clipped HERE rather than on the server so a 300 KB page does not cross the
   * native boundary for a caller that asked for 32 K of it.
   */
  function read(format, maxChars) {
    const html = format === "html";
    const body = html ? document.documentElement?.outerHTML || "" : readableText();
    const cap = Math.min(Math.max(1, Number(maxChars) || READ_HARD_CAP), READ_HARD_CAP);
    const cut = body.length > cap;
    return {
      url: location.href,
      title: document.title || "",
      format: html ? "html" : "text",
      content: cut ? body.slice(0, cap) : body,
      totalChars: body.length,
      truncated: cut,
      readAt: new Date().toISOString(),
    };
  }

  /**
   * Whether some text is on the page now, for `wait_for`.
   *
   * The same text `read` returns, so a wait and a read cannot disagree about
   * what the page says, but only a short passage around the first match
   * crosses the boundary: the server asks this about once a second while it
   * waits, and the whole page each time would be hundreds of kilobytes.
   * Case-insensitive, because a caller waiting for "Order confirmed" means
   * the words, not the CSS that may have upper-cased them.
   */
  function find(text) {
    const wanted = String(text ?? "").trim();
    if (!wanted) throw new Error("Nothing to look for: text is empty.");
    const body = readableText();
    // Matched on the text as it is, with a case-insensitive pattern, rather
    // than on a lower-cased copy: lower-casing can change a string's length
    // ("İ" becomes two units), and an index from the copy would then cut the
    // excerpt from the wrong place in the original. Any run of whitespace in
    // the wanted text matches any run on the page, line breaks included: a
    // button and its caption sit on separate lines in laid-out text, and a
    // caller waiting for "Submit sitemap" means the words, not the layout.
    const pattern = new RegExp(
      wanted.replace(/[.*+?^${}()|[\]\\]/g, "\\$&").replace(/\s+/g, "\\s+"),
      "i",
    );
    const match = pattern.exec(body);
    return {
      url: location.href,
      title: document.title || "",
      found: match !== null,
      ...(match === null
        ? {}
        : {
            excerpt: body
              .slice(Math.max(0, match.index - 80), match.index + match[0].length + 80)
              .replace(/\s+/g, " ")
              .trim(),
          }),
      checkedAt: new Date().toISOString(),
    };
  }

  /**
   * Run one command and describe what happened.
   *
   * Never throws into the caller: a command that fails comes back as
   * `{ok: false, error}` and is reported, because the server is polling for a
   * result and an exception here would leave it waiting for one that never
   * arrives. A timeout that means "the page refused" and a timeout that means
   * "nothing was listening" are indistinguishable, and only one of them is
   * actionable.
   */
  // ── What agents did here ───────────────────────────────────────────────────
  //
  // The last commands run on this page load, for the toolbar popover's "What
  // agents did here". A verb and an element's label, never what was typed, a
  // value, a URL, a query or a request id: a fill's text is the one thing on
  // this list that could be a secret. In memory, so it dies with the page load,
  // as the element ids it describes do.
  const RECENT_MAX = 10;
  const RECENT_LABEL_MAX = 60;
  const recent = [];

  function oneLine(text) {
    return String(text).replace(/\s+/g, " ").trim();
  }

  function note(entry) {
    const kept = { at: Date.now(), action: String(entry.action), ok: entry.ok === true };
    if (typeof entry.op === "string") kept.op = entry.op;
    if (typeof entry.label === "string") {
      const line = oneLine(entry.label).slice(0, RECENT_LABEL_MAX);
      if (line) kept.label = line;
    }
    // A run of the same command is one entry with a count: `wait_for` checks
    // the page every 500 ms, and ten of those would push the click before them
    // off the list.
    const last = recent[0];
    if (
      last &&
      last.action === kept.action &&
      last.op === kept.op &&
      last.label === kept.label &&
      last.ok === kept.ok
    ) {
      last.at = kept.at;
      last.times = (last.times || 1) + 1;
      return;
    }
    recent.unshift(kept);
    if (recent.length > RECENT_MAX) recent.length = RECENT_MAX;
  }

  /** The label a result names, for the three verbs that act on an element. */
  function labelOf(command, result) {
    if (!result || result.ok !== true || !result.data) return undefined;
    if (command.action === "click") return result.data.label;
    if (command.action === "fill") {
      // A field with no label of its own is named by its text, and after a
      // fill that is what was typed. A label the typed text starts with is
      // dropped rather than risk listing it.
      const named = typeof result.data.label === "string" ? oneLine(result.data.label) : "";
      const typed = oneLine(command.text ?? "");
      return named && typed && typed.startsWith(named) ? undefined : result.data.label;
    }
    if (command.action === "submit") return result.data.button;
    if (command.action === "key") return result.data.pressed;
    return undefined;
  }

  /** For `content.js`: a command the background answered without the page. */
  window.cupertinoNoteCommand = function (entry) {
    if (entry && typeof entry.action === "string") note(entry);
  };

  window.cupertinoRecentCommands = function () {
    return recent.map((entry) => ({ ...entry }));
  };

  window.cupertinoRunCommand = function (command) {
    const result = runCommand(command);
    note({
      action: command?.action,
      op: command?.action === "netRecord" ? command.op : undefined,
      ok: result?.ok === true,
      label: labelOf(command, result),
    });
    return result;
  };

  function runCommand(command) {
    try {
      // A command addressed to a page load is for that load alone. The handler
      // only hands one to the tab that polled with its token; this is the same
      // rule enforced where the click would happen, so no routing mistake
      // upstream can turn into an action here.
      if (command.page != null && command.page !== PAGE) {
        // The network commands name a RECORD, not an element, and the usual
        // reason one lands on the wrong load is that its own load is over: the
        // tab reloaded or navigated, and the buffer went with it. Say that, and
        // what to do about it. (The handler normally never delivers such a
        // command at all, so the server words its timeout the same way; this
        // is the same rule enforced where the record would be read.)
        if (typeof command.action === "string" && command.action.startsWith("net")) {
          return {
            ok: false,
            error:
              (command.requestId || command.id
                ? "Request " + (command.requestId || command.id) + " was"
                : "That was") +
              " recorded by a page load that has since gone (reloaded, navigated or closed); list again.",
          };
        }
        return {
          ok: false,
          error:
            "This command was for a different page load (" +
            command.page +
            "), not this one, and was not run. Enumerate the page again.",
        };
      }
      // The token pins the tab; the URL is what the caller BELIEVES that tab
      // shows. When they disagree the caller is confused about something, and
      // the click is the wrong place to find out what — a single-page app that
      // has moved on since the enumeration lands here too, and says so.
      if (
        (command.action === "click" ||
          command.action === "fill" ||
          command.action === "submit" ||
          (command.action === "key" && command.elementId != null)) &&
        typeof command.url === "string" &&
        command.url !== location.href
      ) {
        return {
          ok: false,
          error:
            "The page that handed out this id is now at " +
            location.href +
            ", not " +
            command.url +
            ". Nothing was done. Enumerate it again before acting on it.",
        };
      }
      switch (command.action) {
        case "elements":
          return {
            ok: true,
            data: enumerate(
              Math.min(command.limit || 60, 200),
              command.includeCodes === true,
              Math.min(Math.max(1, command.maxValueChars || DEFAULT_VALUE_CHARS), MAX_VALUE_CHARS),
              { query: command.query, kind: command.kind, inViewOnly: command.inViewOnly },
            ),
          };
        case "read":
          return { ok: true, data: read(command.format, command.maxChars) };
        case "click":
          return { ok: true, data: click(command.elementId) };
        case "fill":
          return {
            ok: true,
            data: fill(command.elementId, command.text ?? "", command.files),
          };
        case "scroll":
          return { ok: true, data: scroll(command.direction) };
        case "key":
          return { ok: true, data: key(command.elementId, command.key, command.shift) };
        case "submit":
          return { ok: true, data: submit(command.elementId) };
        case "find":
          return { ok: true, data: find(command.text) };
        case "codes":
          return { ok: true, data: findCodes(Math.min(command.limit || 10, 40)) };
        // Answered by `network.js`, which owns the buffer. It loads from its own
        // manifest entry, so it can be missing where this is not — an older
        // manifest, or a page Safari would not inject it into — and that is
        // worth saying in so many words rather than as an unknown action.
        case "netRecord":
        case "netList":
        case "netGet":
          return window.cupertinoNetwork && typeof window.cupertinoNetwork.run === "function"
            ? window.cupertinoNetwork.run(command)
            : { ok: false, error: "The network recorder did not load on this page." };
        default:
          return { ok: false, error: `Unknown action "${command.action}".` };
      }
    } catch (error) {
      return { ok: false, error: String(error?.message || error) };
    }
  }
})();
