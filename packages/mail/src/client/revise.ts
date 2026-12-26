import { squash, type MailAxLane, type NativeComposer } from "./ax.js";

/**
 * Rewrite a draft by editing its open composer, instead of rebuilding it.
 *
 * Mail's scripting interface offers no way to edit a saved draft, so one whose
 * window is closed is rebuilt (`rebuild.ts`): a new draft is made and the old
 * one deleted. A composer's body can however be rewritten in place: the save
 * lands on the same draft, and threading, attachments and the quoted original
 * are all still there afterwards because nothing was ever remade.
 *
 * The editing itself now happens in the app, in one verified native step
 * (`mail_composer_edit`): it selects, replaces, reads the result back and saves
 * only what it could verify. What is left here is the half only this side can do,
 * which is knowing WHICH composer is this draft:
 *
 *   * The window is matched to the draft by CONTENT, not only by subject. Two
 *     replies in one thread carry the same title.
 *   * The stored text's opening goes along as `expectHead`, so the app checks
 *     the same thing again against the window it actually edits: the first 120
 *     characters for a reply, and for any other draft its stored text whole (up
 *     to 400 characters) with `expectWhole`, since below the cap its window must
 *     hold exactly that text.
 *   * Every refusal the app makes is returned exactly as it answered.
 */

/**
 * How much of the draft's stored text has to match the window's.
 *
 * The question is only ever "is this window this draft", and the opening of a
 * body answers it. What goes wrong is a leftover composer from another thread,
 * and it disagrees immediately.
 */
const IDENTITY_CHARS = 120;

/** What a text reading puts where a file is. */
const FILE_CHAR = "￼";

/** What the Apple Events half has to say about the draft before this can start. */
export type DraftFacts = {
  subject: string;
  isReply: boolean;
  attachments: number;
  recipientCount: number;
  /** The opening of what the draft actually holds, for matching a window to it. */
  contentHead: string;
  draftsMailbox: string;
  /**
   * Row ids already in Drafts under the subject a rebuild will save under (the
   * new one when it changes), the draft's own included, so that none of them
   * can be taken for the rebuilt draft. See `COMMIT_REPLACEMENT`.
   */
  siblings?: number[];
};

export type ReviseOptions = {
  /** The windows this draft may be in, when the client keeps some out. Omitted, every one. */
  composers?: (() => Promise<NativeComposer[]>) | undefined;
  /** The new body. Omitted, the sender's text is left exactly as it is. */
  body?: string | undefined;
  /** Absolute paths, already resolved and gated by the client. */
  attachments?: string[] | undefined;
  /** Edits applied to the composer's own text, in place of a whole `body`. */
  edits?: { find: string; replace: string }[] | undefined;
  /** Edit this composer handle, skipping the match by content. */
  composer?: string | undefined;
};

/** A refusal, shaped like `UPDATE_DRAFT`'s so a caller reads one thing. */
const refuse = (
  capability: string,
  facts: DraftFacts,
  reason: string,
  hint: string,
  extra: Record<string, unknown> = {},
): Record<string, unknown> => ({
  replaced: false,
  degraded: true,
  method: "inPlace",
  capability,
  draft: {
    subject: facts.subject,
    isReply: facts.isReply,
    attachments: facts.attachments,
    recipientCount: facts.recipientCount,
  },
  reason,
  hint,
  ...extra,
});

/**
 * Is this window showing this draft?
 *
 * Compared on the opening of both, squashed, because the two readings come from
 * different places — one is Mail's plain-text rendering of the stored message,
 * the other is what an accessibility client sees a WebKit view display — and
 * they agree on the words while disagreeing about every line break.
 */
const sameDraft = (stored: string, shown: string, whole: boolean): boolean => {
  // A file is an element with no value in the window, and plain text renders
  // one as an object replacement character (unmeasured for a stored draft), so
  // neither side's reading of one is compared with the other's.
  const a = squash(stored.replaceAll(FILE_CHAR, ""));
  const b = squash(shown.replaceAll(FILE_CHAR, ""));
  // Both empty is a match: a reply whose body was never written has nothing to
  // compare, and pasting into it destroys nothing either way.
  if (a.length === 0 || b.length === 0) return a.length === b.length;
  const chars = Math.min(a.length, b.length, IDENTITY_CHARS);
  if (a.slice(0, chars) !== b.slice(0, chars)) return false;
  // `whole`: the stored text is the draft's own and nothing else, so below the
  // cap one text that merely begins the other is a different message that has
  // not got as far: an open "Hi Dave," is not the closed "Hi Dave, the VMs are
  // up". A reply's stored text runs on into its quote, which the window lists
  // apart, so for a reply the prefix is all there is to compare.
  return !whole || chars === IDENTITY_CHARS || a.length === b.length;
};

/** A composer whose text the listing could not read: a background tab, or a body not loaded. */
const isHidden = (c: NativeComposer): boolean => c.tab === "background" || c.text === null;

/**
 * Edit a draft in its open composer, or add files to it, or both.
 *
 * Null — and only null — means there is no composer for this draft, which is the
 * caller's signal to fall back to rebuilding it. Every other outcome, including
 * every refusal the app makes, is a result the caller returns as it stands.
 */
export const reviseDraftInPlace = async (
  lane: MailAxLane,
  facts: DraftFacts,
  opts: ReviseOptions,
): Promise<Record<string, unknown> | null> => {
  const reach = await lane.reach();
  // Not a refusal here: the rebuild that follows asks the same question and
  // refuses with the grant to fix.
  if (!reach.ok) return null;

  let handle = opts.composer;
  // Matched by content below, rather than named: the head goes along as
  // `expectHead` even when it is empty, so the app checks the same thing
  // against the window it edits. That holds for a tab Mail is not showing,
  // which has no text to match here (the app selects it and checks the head
  // against what its window then shows), and for a handle Mail's tab rebuild
  // re-bound, which the app refuses without a head to check.
  const matched = handle === undefined;
  if (handle === undefined) {
    const listed = await (opts.composers ?? (() => lane.composers()))();
    const sameSubject = listed.filter((c) => c.subject === facts.subject);
    // Null only when nothing is open under this subject at all.
    if (sameSubject.length === 0) return null;
    const hidden = sameSubject.filter(isHidden);
    const read = sameSubject.filter((c) => !isHidden(c));
    const matches = read.filter((c) => sameDraft(facts.contentHead, c.text ?? "", !facts.isReply));
    if (matches.length === 0 && hidden.length === 0) {
      return refuse(
        "identity",
        facts,
        `A composer titled "${facts.subject}" is open, but what it holds is not what this draft ` +
          `holds — most likely a different message under the same subject, such as another reply ` +
          `in the thread. Rewriting it would destroy text belonging to something else, so nothing ` +
          `was touched.`,
        "Check which windows are open in Mail, or edit the draft there directly.",
        {
          composerText: (read[0]?.text ?? "").slice(0, 200),
          draftText: facts.contentHead.slice(0, 200),
        },
      );
    }
    if (matches.length > 1) {
      return refuse(
        "identity",
        facts,
        `Several windows hold this draft's text: ${matches.length} composers titled ` +
          `"${facts.subject}" open with what the draft holds, and nothing here can tell which of ` +
          `them is it. Rewriting the wrong one would destroy what is in it, so nothing was touched.`,
        "Close or finish all but one of those windows in Mail, then try again.",
      );
    }
    // A background tab could hold this draft as well as any window that
    // matches, and its text cannot be read without switching to it.
    if (matches.length + hidden.length > 1) {
      return refuse(
        "identity",
        facts,
        `${matches.length + hidden.length} composers titled "${facts.subject}" could hold this ` +
          `draft, ${hidden.length} of them ${hidden.length === 1 ? "a tab" : "tabs"} Mail is not ` +
          `showing, whose text cannot be read without switching to it, so nothing here can tell ` +
          `which is it. Nothing was touched.`,
        "Select the draft's tab in Mail, or close the other composers under this subject, then " +
          "try again.",
        { composers: sameSubject.map((c) => ({ composer: c.composer, tab: c.tab ?? null })) },
      );
    }
    const chosen = (matches[0] ?? hidden[0]) as { composer: string };
    handle = chosen.composer;
  }

  const files = opts.attachments ?? [];
  const whole = !facts.isReply;
  const head = whole ? facts.contentHead : facts.contentHead.slice(0, IDENTITY_CHARS);
  const answer = await lane.editComposer({
    composer: handle,
    ...(opts.edits !== undefined ? { edits: opts.edits } : {}),
    ...(opts.body !== undefined ? { body: opts.body } : {}),
    ...(files.length > 0 ? { attachments: files } : {}),
    ...(matched || head.length > 0
      ? { expectHead: head, ...(whole ? { expectWhole: true } : {}) }
      : {}),
  });
  if (answer.replaced !== true) return answer;

  return {
    subject: facts.subject,
    // The assigning route (`UPDATE_DRAFT`) reports a count, this one names the
    // files; both are here so a caller reads one field whichever route ran.
    attachmentsAdded: Array.isArray(answer.filesAdded) ? answer.filesAdded.length : 0,
    ...(opts.body !== undefined ? { bodyLength: opts.body.length } : {}),
    threadingKept: facts.isReply,
    attachmentsKept: facts.attachments,
    recipientCount: facts.recipientCount,
    draftsMailbox: facts.draftsMailbox,
    ...answer,
  };
};
