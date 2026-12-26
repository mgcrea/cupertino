import Foundation

/// The MCP server for the `desktop` surface, served by the app itself.
///
/// Same shape as `ScreenServer`, and served in-process for two reasons rather
/// than one. The first is `screen`'s: the grant lives in the app, so a published
/// package could do nothing — Accessibility attaches to the RESPONSIBLE GUI
/// ANCESTOR, and an npm package would be asking a person to grant their editor
/// the right to drive every application on the Mac.
///
/// The second is new here and is about cost. Resolving an element is what an
/// Accessibility walk pays for; reading attributes off one already held is
/// nearly free — 0.015 ms against 0.6-4.5 ms. A long-lived process can hand back
/// handles and keep them. A fork-per-call helper cannot, and would pay ~0.3 s of
/// Swift-with-Cocoa startup on every tool call besides. See docs/desktop.md.
///
/// Hand-rolled rather than built on the MCP SDK for the reason `ScreenServer`
/// gives: there is no Swift SDK in this project and the surface needs six
/// methods. The shape is pinned by `make desktop-check`.
nonisolated enum DesktopServer {

  /// Shared with every other in-process surface — see `InProcessRPC`.
  static let protocolVersion = InProcessRPC.protocolVersion

  // ─── dispatch ──────────────────────────────────────────────────────────────

  static func handle(
    _ line: String, surface: Surface, writesAllowed: Bool, scope: AccessibilityDriver.Scope
  ) -> String? {
    InProcessRPC.dispatch(
      line,
      name: "cupertino-desktop",
      instructions: instructions(writesAllowed),
      tools: { tools(writesAllowed: writesAllowed, scope: scope) },
      resources: { resources() },
      read: { uri, id in
        readResource(uri, id: id, surface: surface, writesAllowed: writesAllowed, scope: scope)
      },
      call: { name, args, id in
        // Any call keeps an open session alive, reads included: an agent reading
        // the tree between two presses is still driving. See `DrivingSession`.
        DrivingSession.during {
          cancellable(name, id: id) {
            call(
              name, args: args, id: id, surface: surface, writesAllowed: writesAllowed,
              scope: scope)
          }
        }
      })
  }

  // ─── tools ─────────────────────────────────────────────────────────────────

  /// The tool list is a pure function of the gate.
  ///
  /// The split is OBSERVE versus DRIVE. Observing is always registered, and
  /// deliberately including when nothing is reachable: a surface that answers
  /// "here is what is running and here is why I cannot read it" is worth more
  /// than one whose tools vanished. Driving is registered only when writes are
  /// on, and then it is not merely refused but ABSENT from tools/list — a
  /// refusal still lets a model try, retry and reason about a way around it.
  private static func tools(writesAllowed: Bool, scope: AccessibilityDriver.Scope)
    -> [[String: Any]]
  {
    let empty: [String: Any] = [
      "type": "object", "properties": [String: Any](), "required": [Any](),
    ]

    // Stated in the schema rather than left to a refusal. A model that reads
    // "any running application" and gets refused will retry; one that is told
    // the surface is scoped asks for something else, or tells the user which
    // switch to flip.
    let bundleIdDescription: String
    switch scope {
    case .any:
      bundleIdDescription =
        "Bundle identifier of any running application, from apple_desktop_list_apps."
    case .brokered:
      bundleIdDescription =
        "Bundle identifier of one of the Apple applications Cupertino brokers, from "
        + "apple_desktop_list_apps. This surface is scoped to those; \"Reach any application\" "
        + "in Cupertino widens it."
    case .only(let ids):
      // The internal channel. Naming the one app it may address is not a
      // nicety: this driver was lent to a surface for ITS app, and a
      // description promising the brokered set would be an invitation to try
      // the others and collect a refusal each time.
      bundleIdDescription =
        "Bundle identifier of \(ids.sorted().joined(separator: " or ")). This driver was lent "
        + "for that application alone and reaches nothing else."
    }
    let bundleIdProperty: [String: Any] = [
      "type": "string",
      "description": bundleIdDescription,
    ]
    // Two copies of one application share a bundle id: a worktree's Debug build
    // beside the one from the main checkout. A verb named by the bundle id alone
    // while both run is refused, listing them.
    let pidProperty: [String: Any] = [
      "type": "integer",
      "description":
        "Process id of one running copy, from apple_desktop_list_apps or apple_desktop_launch. "
        + "Names that copy when several share a bundle identifier, which a bundleId alone then "
        + "cannot; 'bundleId' may be left out, and must agree when given.",
    ]
    // Not from list_apps, which lists only what is running: the point of the
    // verb is an application that is not.
    let launchBundleIdProperty: [String: Any] = [
      "type": "string",
      "description": {
        switch scope {
        case .any:
          return "Bundle identifier of any installed application, e.g. com.apple.Safari."
        case .brokered:
          return
            "Bundle identifier of one of the Apple applications Cupertino brokers, e.g. "
            + "com.apple.Notes. This surface is scoped to those; \"Reach any application\" in "
            + "Cupertino widens it."
        case .only:
          return bundleIdDescription
        }
      }() as String,
    ]
    // `type` and `key` accept a handle for the application it names, not for the
    // element: a keystroke still goes wherever the focus is. Said here, because a
    // caller reading "handle" on a typing verb would reasonably expect the text
    // to be put into that field.
    let sessionHandleProperty: [String: Any] = [
      "type": "string",
      "description": "The field you focused, from apple_desktop_find_elements or "
        + "apple_desktop_ui_tree. Its application is brought to the front first; the keystroke "
        + "still goes wherever the focus is, so focus the field with apple_desktop_focus. "
        + "Preferred over 'bundleId', since a handle already knows which application it belongs to.",
    ]
    // One definition, because both the walk and the search honour it. Declaring
    // it on one and not the other is how a caller learns an argument exists by
    // having it silently ignored.
    let windowProperty: [String: Any] = [
      "type": "integer",
      "description": "Index from apple_desktop_list_windows. Omitted means every window, "
        + "which is usually what you want: a popover is its own window.",
    ]
    let detailProperty: [String: Any] = [
      "type": "string",
      "enum": ["interactive", "labelled", "all"],
      "description":
        "interactive (default) returns only what a press or a select can land on; labelled "
        + "returns anything carrying an identifier, title or description; all returns everything.",
    ]
    let menuPathProperty: [String: Any] = [
      "type": "array",
      "items": ["type": "string"],
      "description":
        "Menu titles from the menu bar down, as the menu shows them: [\"View\"] for a menu, "
        + "[\"View\", \"Show Sidebar\"] for an item in it. The Apple menu is \"Apple\".",
    ]
    let dragEndProperty: [String: Any] = [
      "type": "object",
      "properties": [
        "handle": ["type": "string"], "x": ["type": "number"], "y": ["type": "number"],
        "bundleId": ["type": "string"], "pid": ["type": "integer"],
      ],
      "description": "Where the button goes down: {\"handle\"} or {\"x\", \"y\"}.",
    ]
    // Shared by find_elements, wait_for and a run step's `match`, so the three
    // cannot come to disagree about what a match is.
    let matchProperties: [String: Any] = [
      "id": ["type": "string", "description": "Exact AXIdentifier to match."],
      "role": ["type": "string", "description": "Exact role, e.g. AXButton."],
      "name": ["type": "string", "description": "Substring of the title or description."],
      "value": [
        "type": "string",
        "description": "Substring of the value — what a static text says, or a field holds.",
      ],
    ]
    let boundsProperties: [String: Any] = [
      "maxDepth": [
        "type": "integer",
        "description": "How deep to walk. Default 12.",
      ],
      "maxNodes": [
        "type": "integer",
        "description": "How many elements to visit. Default 4000, at most 50000.",
      ],
      "budgetSeconds": [
        "type": "number",
        "description":
          "Wall-clock budget for the walk. Default 5, at most 60. This is the bound that actually "
          + "protects you: cost per element varies 200x between applications, so a node count "
          + "does not predict how long a walk takes.",
      ],
    ]

    var list: [[String: Any]] = [
      [
        "name": "apple_desktop_list_apps",
        "description":
          "List the applications in reach that are running now — \(scope.described) — with their "
          + "bundle identifiers, process ids and paths: two copies of one application share a "
          + "bundle identifier, and their path tells them apart. Works with no Accessibility grant "
          + "at all.",
        "inputSchema": empty,
        "annotations": ["readOnlyHint": true],
      ],
      [
        "name": "apple_desktop_list_windows",
        "description":
          "List an application's addressable windows. Titles are withheld unless includeTitles "
          + "is set, because a window title can be a mail subject or a document name.",
        "inputSchema": [
          "type": "object",
          "properties": [
            "bundleId": bundleIdProperty,
            "pid": pidProperty,
            "includeTitles": [
              "type": "boolean",
              "description": "Return window titles. Defaults to false.",
            ],
          ],
        ],
        "annotations": ["readOnlyHint": true],
      ],
      [
        "name": "apple_desktop_ui_tree",
        "description":
          "Read an application's accessibility tree, flattened to addressable elements with a "
          + "click point already computed. Each element carries an opaque handle that "
          + "apple_desktop_press and the other verbs take. Prefer addressing by the element's "
          + "id or name over its point. The answer says which bound stopped the walk.",
        "inputSchema": [
          "type": "object",
          "properties": [
            "bundleId": bundleIdProperty,
            "pid": pidProperty,
            "window": windowProperty,
            "detail": detailProperty,
          ].merging(boundsProperties) { current, _ in current },
        ],
        "annotations": ["readOnlyHint": true],
      ],
      [
        "name": "apple_desktop_expand",
        "description":
          "Read the children of one element already returned by apple_desktop_ui_tree. This is "
          + "how to reach into a large window: the default tree is bounded on purpose, and a "
          + "content-heavy application can hold ten thousand elements.",
        "inputSchema": [
          "type": "object",
          "properties": [
            "handle": [
              "type": "string",
              "description": "An element handle from a previous tree or expand call.",
            ],
            "detail": detailProperty,
          ].merging(boundsProperties) { current, _ in current },
          "required": ["handle"],
        ],
        "annotations": ["readOnlyHint": true],
      ],
      [
        "name": "apple_desktop_find_elements",
        "description":
          "Search an application's tree for elements matching an identifier, role, name or "
          + "value, without reading the whole tree first. Matching is case-insensitive and by "
          + "substring for name and value, exact for id and role.",
        "inputSchema": [
          "type": "object",
          "properties": matchProperties.merging([
            "bundleId": bundleIdProperty,
            "pid": pidProperty,
            "pressableOnly": [
              "type": "boolean",
              "description": "Only return elements that can be pressed. Defaults to false.",
            ],
            "window": windowProperty,
          ]) { _, new in new }.merging(boundsProperties) { current, _ in current },
        ],
        "annotations": ["readOnlyHint": true],
      ],
      [
        "name": "apple_desktop_wait_for",
        "description":
          "Wait until an element matching id, role, name or value appears (state \"present\", "
          + "the default) or is gone (\"absent\"), then answer with the matches and their "
          + "handles. One call in place of a loop of reads: it re-reads the tree every 0.25 s "
          + "and sooner when the application posts a change. A timeout, or the application "
          + "quitting, is an error naming what the last read saw, so a run stops there. Absence "
          + "is only reported from a read that was not cut short by its bounds.",
        "inputSchema": [
          "type": "object",
          "properties": matchProperties.merging([
            "bundleId": bundleIdProperty,
            "pid": pidProperty,
            "state": [
              "type": "string", "enum": AccessibilityDriver.WaitState.allCases.map(\.rawValue),
              "description": "present (default) or absent.",
            ],
            "timeoutMs": [
              "type": "integer",
              "description":
                "How long to wait. Default \(waitForDefaultMs), at most \(waitForCeilingMs).",
            ],
            "window": windowProperty,
          ]) { _, new in new }.merging(boundsProperties) { current, _ in current },
        ],
        "annotations": ["readOnlyHint": true],
      ],
      [
        "name": "apple_desktop_get_attribute",
        "description":
          "Read one named Accessibility attribute off an element — AXBlockQuoteLevel, "
          + "AXFocused, anything the application publishes. The tree carries a fixed field set "
          + "chosen for addressing controls; this is how you verify a write that changed "
          + "something else. An element that does not carry the attribute answers null, which "
          + "is an answer rather than a failure.",
        "inputSchema": [
          "type": "object",
          "properties": [
            "handle": ["type": "string"],
            "attribute": [
              "type": "string",
              "description": "The attribute name, e.g. AXBlockQuoteLevel.",
            ],
          ],
          "required": ["handle", "attribute"],
        ],
        "annotations": ["readOnlyHint": true],
      ],
      [
        "name": "apple_desktop_menu",
        "description":
          "List one of an application's menu-bar menus by title path, e.g. [\"View\"] or "
          + "[\"File\", \"Open Recent\"]; an empty path lists the menu bar itself. The menu bar "
          + "is not a window, so apple_desktop_ui_tree and apple_desktop_find_elements never "
          + "see it. Nothing is opened and the application is not brought forward. Each item "
          + "says whether it is enabled, checked, has a shortcut or opens a submenu. An AppKit "
          + "application in the background reports many items disabled, because it validates "
          + "its menus against a key window it does not have.",
        "inputSchema": [
          "type": "object",
          "properties": [
            "bundleId": bundleIdProperty,
            "pid": pidProperty,
            "path": menuPathProperty,
          ],
        ],
        "annotations": ["readOnlyHint": true],
      ],
      [
        "name": "apple_desktop_user_activity",
        "description":
          "Seconds since a person last touched this machine — keyboard, mouse, trackpad or "
          + "scroll. Reports WHEN, never what: no key, no position, no content. Driving an "
          + "interface competes with whoever is using it, because a keystroke goes to whatever "
          + "is frontmost, so read this before and after a sequence: if the seconds since input "
          + "are LESS than the time your sequence took, somebody typed into the middle of it and "
          + "the result cannot be trusted. The reading counts Cupertino's own synthetic input too: "
          + "secondsSinceOwnInput says when the last of that was posted (null if none), and input "
          + "no more recent than it is most likely your own.",
        "inputSchema": empty,
        "annotations": ["readOnlyHint": true],
      ],
      [
        "name": "apple_desktop_diagnostics",
        "description":
          "Report whether Accessibility is granted, whether a real window can actually be read, "
          + "and whether the driving tools are registered.",
        "inputSchema": empty,
        "annotations": ["readOnlyHint": true],
      ],
    ]

    guard writesAllowed else { return list }

    list.append(contentsOf: [
      [
        "name": "apple_desktop_press",
        "description":
          "Press an element by its handle. This is the verb to reach for: it addresses a control "
          + "rather than a coordinate, so it survives the window moving or the layout changing.",
        "inputSchema": [
          "type": "object",
          "properties": ["handle": ["type": "string"]],
          "required": ["handle"],
        ],
        "annotations": ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": false],
      ],
      [
        "name": "apple_desktop_press_menu",
        "description":
          "Choose a menu-bar item by its title path, e.g. [\"View\", \"Show Sidebar\"] — "
          + "what clicking through the menu bar does, without opening a menu, moving the pointer "
          + "or bringing the application forward. Titles match exactly, then ignoring case and a "
          + "trailing ellipsis. A disabled item is refused rather than pressed, since the "
          + "application would ignore it; apple_desktop_menu shows which items are enabled. "
          + "'wasChecked' says whether a toggle was on before the press; its checkmark can take "
          + "a second to move, so wait before reading the menu again to confirm it.",
        "inputSchema": [
          "type": "object",
          "properties": [
            "bundleId": bundleIdProperty,
            "pid": pidProperty,
            "path": menuPathProperty.merging(["minItems": 2]) { _, new in new },
          ],
          "required": ["path"],
        ],
        "annotations": ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": false],
      ],
      [
        "name": "apple_desktop_set_value",
        "description":
          "Set an element's value — a text field, a slider. A text field is focused first, "
          + "without bringing the application forward, because an application built on SwiftUI "
          + "only hears a write into a focused field. Reads the value back and reports whether "
          + "it actually took: some applications report a value as settable and then drop the "
          + "write.",
        "inputSchema": [
          "type": "object",
          "properties": ["handle": ["type": "string"], "value": ["type": "string"]],
          "required": ["handle", "value"],
        ],
        "annotations": ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": true],
      ],
      [
        "name": "apple_desktop_click",
        "description":
          "Click at a screen point. The fallback for a control that offers no press action — "
          + "prefer apple_desktop_press whenever the element has one. Pass 'bundleId' for the "
          + "application the point belongs to: it is brought to the front first, and nothing is "
          + "clicked if it does not come. Without it the frontmost application stands in, and is "
          + "refused when it is out of reach. Either way nothing is clicked unless the point is on "
          + "one of that application's windows. 'button': \"right\" opens a context menu where "
          + "no element offers one to apple_desktop_show_menu, such as a drawing canvas. "
          + "'count': 2 is a double click, 3 a triple.",
        "inputSchema": [
          "type": "object",
          "properties": [
            "x": ["type": "number"], "y": ["type": "number"], "bundleId": bundleIdProperty,
            "pid": pidProperty,
            "button": [
              "type": "string", "enum": AccessibilityDriver.MouseButton.allCases.map(\.rawValue),
              "description": "Default left.",
            ],
            "count": [
              "type": "integer", "minimum": 1, "maximum": 3,
              "description": "Clicks in a row, the left button's: 2 is a double click, 3 a "
                + "triple. Default 1.",
            ],
          ],
          "required": ["x", "y"],
        ],
        "annotations": ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": false],
      ],
      [
        "name": "apple_desktop_hover",
        "description":
          "Move the pointer onto something and leave it there, posting real mouse-moved events "
          + "along the way. The verb for anything that only exists under the cursor — a tooltip, "
          + "a hover readout, a SwiftUI onContinuousHover. A click will not do it: a click posts "
          + "a press and a release and no movement at all, so a tracking area never sees the "
          + "pointer arrive. Prefer 'handle' over 'x'/'y' — the point is re-read from the element "
          + "at call time, so a window that has moved since the tree was taken cannot make the "
          + "hover miss in silence. Brings the target application to the front first, because a "
          + "hover is only delivered to the frontmost one.",
        "inputSchema": [
          "type": "object",
          "properties": [
            "handle": [
              "type": "string",
              "description": "Element to hover, from apple_desktop_find_elements or "
                + "apple_desktop_ui_tree. Preferred over a coordinate.",
            ],
            "x": ["type": "number", "description": "Screen point, when no element carries one."],
            "y": ["type": "number"],
            "bundleId": bundleIdProperty,
            "pid": pidProperty,
            "from": [
              "type": "object",
              "properties": ["x": ["type": "number"], "y": ["type": "number"]],
              "description":
                "Where the sweep starts, {\"x\", \"y\"}: the moves then carry their movement "
                + "from it to the target, which a canvas or a 3D view reads. Only into an app "
                + "launched with channel: true.",
            ],
            "durationMs": [
              "type": "integer",
              "description": "How long the pointer takes to travel, default 600. The pointer is "
                + "walked rather than teleported because a tracking area wants motion.",
            ],
            "settleMs": [
              "type": "integer",
              "description": "Wait this long after arriving, default 0. The hover state is drawn "
                + "by the other application, so a tree read immediately after a move can be "
                + "taken from before the redraw.",
            ],
          ],
        ],
        "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true],
      ],
      [
        "name": "apple_desktop_show_menu",
        "description":
          "Open an element's context menu by its handle — a right-click without moving the "
          + "pointer or bringing the application forward. The element must offer one: the tree "
          + "marks it 'showsMenu'. The open menu's items then lead apple_desktop_ui_tree and "
          + "apple_desktop_find_elements, pressable with apple_desktop_press; key escape, with "
          + "the 'bundleId', closes it without choosing.",
        "inputSchema": [
          "type": "object",
          "properties": ["handle": ["type": "string"]],
          "required": ["handle"],
        ],
        "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true],
      ],
      [
        "name": "apple_desktop_select",
        "description":
          "Select a list row — a sidebar entry, a table or outline row — by its handle, or by the "
          + "handle of anything inside it, such as the label apple_desktop_find_elements finds "
          + "by name. What clicking the row does, without moving the pointer or bringing the "
          + "application forward. The tree marks such rows 'selectable'; they usually have no "
          + "AXPress, so press refuses them. Replaces the current selection. 'selected' is the "
          + "row's own handle and 'confirmed' whether it read back selected.",
        "inputSchema": [
          "type": "object",
          "properties": ["handle": ["type": "string"]],
          "required": ["handle"],
        ],
        "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true],
      ],
      [
        "name": "apple_desktop_drag",
        "description":
          "Press, move and release the left button — moving something on a canvas, a slider "
          + "thumb, a selection, a splitter. 'from' and 'to' are each {\"handle\"} or "
          + "{\"x\", \"y\"}; a handle's point is re-read at call time, as for hover. The "
          + "application is brought to the front first, and nothing is posted unless both ends "
          + "are on its windows. A drop on another application's window names that one in "
          + "'to.bundleId', which is brought to no front but must be in reach. Into an app "
          + "launched with channel: true, 'button': \"middle\", 'modifiers' and 'paced' orbit "
          + "or pan a canvas or a 3D view; anywhere else they are refused.",
        "inputSchema": [
          "type": "object",
          "properties": [
            "from": dragEndProperty,
            "to": dragEndProperty.merging([
              "description":
                "Where the button is released: {\"handle\"} or {\"x\", \"y\"}, plus "
                + "'bundleId' for a drop on another application's window."
            ]) { _, new in new },
            "bundleId": bundleIdProperty,
            "pid": pidProperty,
            "durationMs": [
              "type": "integer",
              "description": "How long the move takes, default 400. The pointer is walked at "
                + "about 60 steps a second, so what is under it sees a drag with a velocity.",
            ],
            "button": [
              "type": "string", "enum": ["left", "middle"],
              "description": "Default left. middle only into an app launched with channel: true.",
            ],
            "modifiers": [
              "type": "array", "items": ["type": "string"],
              "description":
                "Held for the whole drag: command, shift, option, control. Only into an app "
                + "launched with channel: true.",
            ],
            "paced": [
              "type": "boolean",
              "description":
                "Send each step at its time over durationMs, once the app has taken the one "
                + "before, for a view that animates or throttles between events. Default false, "
                + "which queues the whole drag at once. Only into an app launched with channel: "
                + "true.",
            ],
          ],
          "required": ["from", "to"],
        ],
        "annotations": ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": false],
      ],
      [
        "name": "apple_desktop_scroll",
        "description":
          "Scroll the view under a screen point, in an app launched with channel: true: its own "
          + "window takes the scroll where it is, covered or behind, and nothing comes forward. "
          + "'dy' scrolls vertically and 'dx' horizontally, in 'units' line (a mouse wheel's "
          + "notches, the default) or pixel (a trackpad's points). Refused for any other app: a "
          + "scroll posted to the session is not measured yet.",
        "inputSchema": [
          "type": "object",
          "properties": [
            "x": ["type": "number"], "y": ["type": "number"],
            "dx": ["type": "number", "description": "Horizontal, default 0."],
            "dy": ["type": "number", "description": "Vertical, default 0."],
            "units": [
              "type": "string", "enum": ["line", "pixel"], "description": "Default line.",
            ],
            "bundleId": bundleIdProperty,
            "pid": pidProperty,
          ],
          "required": ["x", "y"],
        ],
        "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false],
      ],
      [
        "name": "apple_desktop_type",
        "description":
          "Type text. Sent as unicode, so accented and non-Latin characters arrive intact. Pass "
          + "'handle' (a text field or area) to type into that field WITHOUT bringing its "
          + "application forward: it is focused, typed into and read back (lane: background, "
          + "verified). Only a field that did not change, or one that cannot be read back such "
          + "as a password field, is typed again with its application brought to the front "
          + "(lane: foreground). A field in a window its application does not draw, an open or "
          + "save panel, is written by value where typing would put it and read back (lane: "
          + "accessibility). With 'bundleId' alone, that application is brought to the front "
          + "and the text goes to its focused field; nothing is typed if it does not come. "
          + "Without either, the text goes to the frontmost application, and is refused when "
          + "that application is out of reach.",
        "inputSchema": [
          "type": "object",
          "properties": [
            "text": ["type": "string"],
            "handle": sessionHandleProperty,
            "bundleId": bundleIdProperty,
            "pid": pidProperty,
          ],
          "required": ["text"],
        ],
        "annotations": ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": false],
      ],
      [
        "name": "apple_desktop_key",
        "description":
          "Send one named key with optional modifiers — return, tab, escape, an arrow, a "
          + "function key. Anything typeable should go through apple_desktop_type instead. Pass "
          + "'handle' or 'bundleId': that application is brought to the front first, and no key "
          + "is sent if it does not come. Unlike apple_desktop_type, a key always needs the front, "
          + "except into an app launched with channel: true. With the 'handle' of a field in a "
          + "window its application does not draw, an open or save panel, only return and escape "
          + "are done, as the field's confirm and cancel actions (lane: accessibility). After a "
          + "background type, name the application again here, or the key goes to whatever is in "
          + "front.",
        "inputSchema": [
          "type": "object",
          "properties": [
            "key": ["type": "string", "description": "return, tab, escape, up, down, f1 …"],
            "modifiers": [
              "type": "array", "items": ["type": "string"],
              "description": "command, shift, option, control, function.",
            ],
            "handle": sessionHandleProperty,
            "bundleId": bundleIdProperty,
            "pid": pidProperty,
          ],
          "required": ["key"],
        ],
        "annotations": ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": false],
      ],
      [
        "name": "apple_desktop_focus",
        "description":
          "Give an element the keyboard focus, and report whether it took. Raising a window is "
          + "NOT this: a raise orders a window forward inside its application, while a "
          + "keystroke goes wherever the focus actually is. Focus the field before you type "
          + "into it.",
        "inputSchema": [
          "type": "object",
          "properties": ["handle": ["type": "string"]],
          "required": ["handle"],
        ],
        "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true],
      ],
      [
        "name": "apple_desktop_activate",
        "description":
          "Bring an application to the front. Synthetic keystrokes land in whatever is "
          + "frontmost. apple_desktop_click, apple_desktop_type and apple_desktop_key take a "
          + "'bundleId' that does this for them and refuses when it did not take — prefer that to "
          + "a separate call here, which the person at the keyboard can undo before the next one.",
        "inputSchema": [
          "type": "object",
          "properties": ["bundleId": bundleIdProperty, "pid": pidProperty],
        ],
        "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true],
      ],
      [
        "name": "apple_desktop_launch",
        "description":
          "Start an application that is not running, BEHIND whatever is in front: the person "
          + "keeps their keyboard, and ui_tree, press and the other element verbs reach it there. "
          + "Waits until it answers, up to 10 s. An application already running is left alone "
          + "and answers launched: false. Takes a bundle identifier and nothing else: no "
          + "documents or URLs. To bring it forward afterwards, apple_desktop_activate. With "
          + "channel: true, a Debug build of an app that links swift-support-kit's "
          + "SupportKitDriving opens a driving channel: click, drag, hover, scroll, key and type "
          + "with its bundleId or pid then reach its own windows without bringing it forward "
          + "(lane: channel), shortcuts included. Any other app ignores it and answers channel: "
          + "false. Pass "
          + "'path' (with or instead of bundleId) to start one exact .app, the Debug build of an "
          + "App Store app that shares its bundle id with the installed copy. 'path' with "
          + "channel: true starts that copy beside one already running; name it afterwards by "
          + "the 'pid' the answer carries.",
        "inputSchema": [
          "type": "object",
          "properties": [
            "bundleId": launchBundleIdProperty,
            "path": [
              "type": "string",
              "description":
                "An .app to start instead of the copy Launch Services picks: a Debug build that "
                + "shares its bundle id with the installed one. While another copy with that "
                + "bundle id runs, started only with channel: true.",
            ],
            "channel": [
              "type": "boolean",
              "description":
                "Open a SupportKitDriving channel in a Debug build of one of our apps.",
            ],
          ],

        ],
        "annotations": [
          "readOnlyHint": false, "destructiveHint": false, "idempotentHint": true,
          "openWorldHint": true,
        ],
      ],
      [
        "name": "apple_desktop_raise_window",
        "description": "Bring a window to the front by its handle.",
        "inputSchema": [
          "type": "object",
          "properties": ["handle": ["type": "string"]],
          "required": ["handle"],
        ],
        "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true],
      ],
      [
        "name": "apple_desktop_set_window_frame",
        "description":
          "Move or resize a window by its handle — the rect apple_desktop_list_windows returns, "
          + "written back. Every component is optional: pass 'width' alone to narrow a window "
          + "without moving it. Screen points, top-left origin, the same space as every rect and "
          + "point here. Reads the frame back and reports it, because a window's own minimum "
          + "size clamps the request silently: ask a 900-point-wide minimum for 600 and it lands "
          + "at 900 with no error anywhere. Compare 'actual' against 'requested' before "
          + "measuring anything.",
        "inputSchema": [
          "type": "object",
          "properties": [
            "handle": ["type": "string", "description": "Window handle from list_windows."],
            "x": ["type": "number"],
            "y": ["type": "number"],
            "width": ["type": "number"],
            "height": ["type": "number"],
          ],
          "required": ["handle"],
        ],
        "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true],
      ],
      [
        "name": "apple_desktop_run",
        "description":
          "Run a sequence of steps in one call, in order, stopping at the first that fails. Each "
          + "step is {\"tool\": <verb>, ...that verb's arguments}, the verb being a desktop tool "
          + "without its apple_desktop_ prefix: \(runSteps.joined(separator: ", ")). 'wait' takes "
          + "'ms'. Every step's arguments are checked before the first runs, so a malformed step "
          + "5 leaves steps 1 to 4 undone rather than half a form filled. What only the screen "
          + "can tell, whether a handle still exists or an application is running, is found when "
          + "that step runs. A step that takes a 'handle' can name its element instead with "
          + "'match' ({\"id\", \"role\", \"name\", \"value\", "
          + "\"window\"}, as find_elements matches) and 'bundleId' or 'pid': it is found when the step "
          + "runs, waiting up to 'waitMs' (default \(matchWaitDefaultMs), at most "
          + "\(matchWaitCeilingMs)) for it to appear, so a step can press an item in a menu the "
          + "step before it opened. More than one match fails the step unless 'index' picks one. "
          + "A wait_for step stops the run until something appears or goes. The answer carries "
          + "each step's result and, on failure, which step stopped it — the steps before it did "
          + "happen. Pass 'releaseAfter' to hand the Mac back once every step completed.",
        "inputSchema": [
          "type": "object",
          "properties": [
            "steps": [
              "type": "array",
              "maxItems": runStepCeiling,
              "items": [
                "type": "object",
                "properties": ["tool": ["type": "string", "enum": runSteps]],
                "required": ["tool"],
              ],
            ],
            "releaseAfter": [
              "type": "boolean",
              "description": "Call apple_desktop_release when every step completed. Default false.",
            ],
          ],
          "required": ["steps"],
        ],
        "annotations": ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": false],
      ],
      [
        "name": "apple_desktop_release",
        "description":
          "Hand the Mac back when you have finished driving. Ends the driving session, takes "
          + "Cupertino's notice off the screen, and brings back the application the person was "
          + "using before it began, unless they have already switched away themselves. Call it as "
          + "soon as a sequence is done: until then the notice stays up and they cannot tell a "
          + "pause from the end. It asks them not to use the keyboard or mouse once any call has "
          + "posted to the session or brought an application forward, and otherwise tells them "
          + "they can keep working. Safe to call when nothing is being driven.",
        "inputSchema": empty,
        "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true],
      ],
    ])
    return list
  }

  // ─── calls ─────────────────────────────────────────────────────────────────

  /// The ceilings exist because a session thread serves one caller at a time.
  /// `budgetSeconds: 3600` is not a bigger answer, it is an hour in which this
  /// surface answers nothing else — and the guide already says the way to reach
  /// further is apple_desktop_expand rather than a raised bound. Depth needs no
  /// ceiling: the walk is bounded by the real tree, which ends.
  static let maxNodesCeiling = 50_000
  static let maxSecondsCeiling = 60.0

  /// What `list_windows` answers: the driver's windows, and an EMPTY list where
  /// the driver says there are none.
  ///
  /// `AccessibilityDriver.windows` throws `noWindows` because every other verb
  /// needs a window to act on. A listing does not, and an app with nothing open
  /// — Mail closed down to the menu bar — has a true answer here, which is none.
  /// Refusing instead cost a reply on 2026-10-17: the Mail lane reads any refusal
  /// as the Accessibility grant, so a granted app was sent to System Settings.
  static func windowListing(
    _ read: () throws -> [AccessibilityDriver.WindowRef]
  ) throws -> [AccessibilityDriver.WindowRef] {
    do {
      return try read()
    } catch AccessibilityDriver.Failure.noWindows {
      return []
    }
  }

  static func bounds(_ args: [String: Any]) -> AccessibilityDriver.Bounds {
    var out = AccessibilityDriver.Bounds()
    if let depth = args["maxDepth"] as? Int { out.depth = max(1, depth) }
    if let nodes = args["maxNodes"] as? Int { out.nodes = min(max(1, nodes), maxNodesCeiling) }
    if let seconds = args["budgetSeconds"] as? Double {
      out.seconds = min(max(0.1, seconds), maxSecondsCeiling)
    }
    return out
  }

  static func detail(_ args: [String: Any]) -> AccessibilityDriver.Detail {
    AccessibilityDriver.Detail(rawValue: args["detail"] as? String ?? "") ?? .interactive
  }

  /// The context-window bound, and the reason it is separate from the three
  /// walk bounds.
  ///
  /// Depth, nodes and seconds bound the WALK. None of them bounds the ANSWER: a
  /// caller that raises maxNodes gets every element serialised, and a real
  /// measurement of Notes returned 9770 elements from one window. That is
  /// megabytes of JSON into a model's context for a question about one button.
  ///
  /// `mcp-ios-core/src/ui-tree.ts` carries the same cap for the same reason and
  /// states it plainly: passing a raw tree through "would not merely cost tokens
  /// — it would make the model walk a tree to find a tappable rect".
  ///
  /// MEASURED AGAINST WHAT IS EMITTED, not against compact JSON, and the first
  /// version of this got that wrong. `InProcessRPC.jsonText` writes
  /// `.prettyPrinted`, which puts every element of `rect` and `point` on its own
  /// line — a 60,000-byte compact budget produced **129,420 characters** on the
  /// wire, 2.2x over. Budgeting against a serialisation nobody sends is a cap
  /// that does not cap.
  static let maxBytes = 40_000

  /// `matched` counts what the walk kept, which for `find_elements` is what
  /// matched rather than everything visited: the filter runs inside the walk.
  /// It once counted the whole tree, so a search that found ONE control
  /// reported `returned: 1, matched: 136`, which reads exactly like a truncated
  /// answer and is the confusion this field exists to prevent.
  ///
  /// `render` and `coordinateSpace` exist for the simulator surface, which
  /// answers the same walk in iOS points: the byte cap and the `matched` /
  /// `returned` / `truncated` contract are one implementation here rather
  /// than a copy that would drift. `extra` is the rest of that surface's
  /// answer — the device and its screen — passed in rather than added after,
  /// so it is inside the text the cap measures.
  static func treeBody(
    _ tree: AccessibilityDriver.Tree,
    render: ((AccessibilityDriver.Element) -> [String: Any])? = nil,
    coordinateSpace: String = "screen points, top-left origin",
    extra: [String: Any] = [:]
  ) -> [String: Any] {
    encodeTree(tree, render: render, coordinateSpace: coordinateSpace, extra: extra).body
  }

  // Reuse the exact serialization checked against maxBytes.
  private static func treeReply(
    _ id: Any?, _ tree: AccessibilityDriver.Tree, extra: [String: Any] = [:], failed: Bool = false
  ) -> String {
    let text = encodeTree(tree, extra: extra).text
    var reply: [String: Any] = ["content": [["type": "text", "text": text]]]
    if failed { reply["isError"] = true }
    return result(id, reply)
  }

  /// What a text keeps when its element would not fit in an answer: enough to
  /// tell what it is. `apple_desktop_get_attribute` gives the whole of it.
  private static let cutTextBytes = 4000

  /// `json` with a `name` or `value` over `cutTextBytes` cut there, on a
  /// character, and its real length beside it.
  private static func withLongTextsCut(_ json: [String: Any]) -> [String: Any] {
    var out = json
    for key in ["name", "value"] {
      guard let text = json[key] as? String, text.utf8.count > cutTextBytes else { continue }
      var kept = ""
      var bytes = 0
      for character in text {
        bytes += character.utf8.count
        if bytes > cutTextBytes { break }
        kept.append(character)
      }
      out[key] = kept + "…"
      out["\(key)Length"] = text.count
    }
    return out
  }

  private static func encodeTree(
    _ tree: AccessibilityDriver.Tree,
    render: ((AccessibilityDriver.Element) -> [String: Any])? = nil,
    coordinateSpace: String = "screen points, top-left origin",
    extra: [String: Any] = [:]
  ) -> (body: [String: Any], text: String) {
    let answering = tree.elements

    func compose(_ kept: [[String: Any]]) -> [String: Any] {
      var body: [String: Any] = [
        "elements": kept,
        "returned": kept.count,
        // What MATCHED, so a truncated answer is obviously partial rather than
        // looking like a small window.
        "matched": answering.count,
        "visited": tree.visited,
        "seconds": (tree.seconds * 1000).rounded() / 1000,
        "coordinateSpace": coordinateSpace,
      ]
      // Present only when it happened: elements that arrived by hit-testing a
      // container whose children link was empty (the Simulator's tab bar). A
      // caller who sees it knows those nodes exist because they are on screen,
      // and that a scrolled-away sibling would not have been found the same way.
      if tree.recovered > 0 { body["recovered"] = tree.recovered }
      // Present only when one is: an open menu is modal, so a caller that reads
      // past it and presses something in the window underneath is pressing into
      // a window that will not take it until the menu closes.
      if tree.menus > 0 {
        body["openMenus"] = tree.menus
        body["menuNote"] =
          "A menu is open and its items come first. Press one, or key escape with the bundleId "
          + "to close it."
      }

      // Named rather than implied. A truncated answer that does not say so is
      // worse than a slow one, and which bound stopped it tells the caller what
      // to raise — or, for this one, that raising a bound is not the answer.
      var stops: [String] = []
      if let stoppedBy = tree.stoppedBy { stops.append(stoppedBy) }
      if kept.count < answering.count {
        stops.append("bytes(\(maxBytes))")
        body["truncated"] =
          "Returned \(kept.count) of \(answering.count) matching elements. Narrow the query "
          + "with find_elements, or walk down with expand — raising maxNodes will not return more."
      }
      if !stops.isEmpty { body["stoppedBy"] = stops.joined(separator: ",") }
      if kept.contains(where: { $0["valueLength"] != nil || $0["nameLength"] != nil }) {
        body["cutNote"] =
          "A text too long for one answer is cut and ends in …; its valueLength (or nameLength) "
          + "is how long it is."
      }
      body.merge(extra) { _, new in new }
      return body
    }

    // Measured rather than estimated: an element with a long name and a rect
    // is several times the size of a bare button, so a per-element budget
    // would be wrong in both directions. Serialised with the SAME options
    // `InProcessRPC.jsonText` will use — but on its own, at the top level,
    // while it is emitted two levels deep inside `"elements": [ ]`, where
    // every line carries four more spaces and a `,\n` follows it. Counting
    // the bare serialisation let a 40,000 cap emit 52,130 bytes.
    func emittedSize(_ json: [String: Any]) -> Int? {
      guard
        let data = try? JSONSerialization.data(
          withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
      else { return nil }
      let lines = data.reduce(1) { $1 == UInt8(ascii: "\n") ? $0 + 1 : $0 }
      return data.count + 4 * lines + 2
    }

    // Everything but the elements, at its largest — truncated, which is the
    // case where the room runs out — is room the elements cannot have.
    var room = maxBytes - InProcessRPC.jsonText(compose([])).utf8.count
    let wholeRoom = room
    var kept: [[String: Any]] = []
    for element in answering {
      var json = render?(element) ?? element.json
      guard var size = emittedSize(json) else { break }
      // One that no answer could hold, even alone: a text area with a long
      // document in it. Left whole it ended the list where it stood, and
      // narrowing the query down to it returned nothing at all.
      if size > wholeRoom {
        json = withLongTextsCut(json)
        guard let cut = emittedSize(json) else { break }
        size = cut
      }
      if size > room { break }
      room -= size
      kept.append(json)
    }

    // The estimate is close, not exact — `returned` and the truncation note
    // change length with the count — so the text actually sent has the last
    // word. That is one more serialisation when the estimate held.
    var body = compose(kept)
    var text = InProcessRPC.jsonText(body)
    while !kept.isEmpty, text.utf8.count > maxBytes {
      kept.removeLast()
      body = compose(kept)
      text = InProcessRPC.jsonText(body)
    }
    return (body, text)
  }

  private static func call(
    _ name: String, args: [String: Any], id: Any?, surface: Surface, writesAllowed: Bool,
    scope: AccessibilityDriver.Scope
  ) -> String {
    // The Mail composer verbs do not exist anywhere but the channel lent to
    // Mail, and that includes the writes-off refusal below: answering "switched
    // off" would name a verb a public Desktop client has no business knowing.
    if name.hasPrefix("apple_desktop_mail_") && scope != AXComposerWindow.scope {
      return failure(id, "unknown tool '\(name)'")
    }
    // Nor does the lent release anywhere but a channel lent to one application.
    if name == "apple_desktop_lent_release" && lentBundle(scope) == nil {
      return failure(id, "unknown tool '\(name)'")
    }

    // Every driving tool goes through here. Unreachable through a compliant
    // client, since none of them is listed with writes off — but a server must
    // not rely on its caller being compliant to stay read-only.
    let driving = [
      "apple_desktop_press", "apple_desktop_set_value", "apple_desktop_click",
      "apple_desktop_type", "apple_desktop_key", "apple_desktop_raise_window",
      "apple_desktop_focus", "apple_desktop_activate", "apple_desktop_launch",
      "apple_desktop_hover", "apple_desktop_set_window_frame", "apple_desktop_run",
      "apple_desktop_release",
      "apple_desktop_press_menu", "apple_desktop_show_menu", "apple_desktop_drag",
      "apple_desktop_select", "apple_desktop_mail_composer_edit", "apple_desktop_mail_release",
      "apple_desktop_mail_bring_forward", "apple_desktop_lent_release", "apple_desktop_scroll",
    ]
    if driving.contains(name) && !writesAllowed {
      return failure(
        id,
        "Driving \(surface.displayName) is switched off. Turn on writes for this surface in "
          + "Cupertino.")
    }

    // The check `run` makes of every step before the first runs, made here of
    // the verb itself, so a step is malformed exactly when its tool says so.
    let verb = String(name.dropFirst("apple_desktop_".count))
    if name.hasPrefix("apple_desktop_"), runSteps.contains(verb),
      let problem = argumentProblem(verb, args)
    {
      return failure(id, problem)
    }
    // A `pid` names one copy, and the bundle id it runs stands in for a
    // `bundleId` left out: from here every verb reads `bundleId` as before.
    var args = args
    if pinnedVerbs.contains(verb) {
      do {
        args = try pinned(args, scope: scope)
      } catch {
        return failed(id, error)
      }
      // The reach, read here before the driver is reached. The driver asks for
      // the Accessibility grant before it reads the reach, so without a grant an
      // application out of reach was refused for the grant: true, but it sent
      // people to System Settings for something no grant allows, and the answer
      // depended on the machine. The driver keeps both of its checks in their
      // order, so this only ever refuses sooner, never admits more.
      if let bundleId = args["bundleId"] as? String, !scope.admits(bundleId) {
        return failed(id, AccessibilityDriver.Failure.outOfScope(bundleId))
      }
    }

    do {
      switch name {
      case "apple_desktop_list_apps":
        let apps = AccessibilityDriver.runningApps(scope: scope)
        return ok(
          id,
          [
            "apps": apps.map { app -> [String: Any] in
              var listed: [String: Any] = [
                "name": app.name, "bundleId": app.bundleId, "pid": Int(app.pid),
                "active": app.active,
              ]
              if let path = app.path { listed["path"] = path }
              return listed
            },
            "accessibility": AccessibilityDriver.isTrusted() ? "granted" : "not granted",
          ])

      case "apple_desktop_list_windows":
        guard let bundleId = args["bundleId"] as? String else {
          return failure(id, unnamedApplication)
        }
        let includeTitles = args["includeTitles"] as? Bool ?? false
        let windows = try windowListing {
          try AccessibilityDriver.windows(bundleId: bundleId, pid: pinnedPid(args), scope: scope)
        }
        return ok(
          id,
          [
            "windows": windows.map { window -> [String: Any] in
              var out: [String: Any] = [
                "handle": window.handle, "index": window.index, "role": window.role,
                "main": window.main, "titled": window.title != nil,
              ]
              if let rect = window.rect { out["rect"] = rect }
              if includeTitles, let title = window.title { out["title"] = title }
              return out
            },
            "note": includeTitles
              ? "Titles included at your request."
              : "Titles withheld — pass includeTitles to read them.",
          ])

      case "apple_desktop_ui_tree":
        guard let bundleId = args["bundleId"] as? String else {
          return failure(id, unnamedApplication)
        }
        let tree = try AccessibilityDriver.tree(
          bundleId: bundleId, pid: pinnedPid(args), windowIndex: args["window"] as? Int,
          detail: detail(args), bounds: bounds(args), scope: scope)
        return treeReply(id, tree)

      case "apple_desktop_expand":
        guard let handle = args["handle"] as? String else {
          return failure(id, "The 'handle' argument is required.")
        }
        let tree = try AccessibilityDriver.expand(
          handle: handle, detail: detail(args), bounds: bounds(args), scope: scope)
        return treeReply(id, tree)

      case "apple_desktop_find_elements":
        guard let bundleId = args["bundleId"] as? String else {
          return failure(id, unnamedApplication)
        }
        var matcher = matching(args)
        matcher.pressableOnly = args["pressableOnly"] as? Bool ?? false
        if matcher.isEmpty {
          return failure(id, "Give at least one of id, role, name, value or pressableOnly.")
        }
        // Searched over `all` regardless of what the caller wants back: a
        // control that carries no name is still findable by role, and filtering
        // before matching would hide it.
        //
        // The test goes INTO the walk rather than over its result, because a
        // handle is minted for every element the walk keeps. Filtering
        // afterwards spent 4000 handles to return three, which is how a busy
        // session used to evict handles the caller was still holding.
        let tree = try AccessibilityDriver.tree(
          bundleId: bundleId, pid: pinnedPid(args), windowIndex: args["window"] as? Int,
          detail: .all, bounds: bounds(args), scope: scope,
          match: matcher.accepts, readValue: matcher.value != nil)
        return treeReply(id, tree)

      case "apple_desktop_wait_for":
        guard let bundleId = args["bundleId"] as? String else {
          return failure(id, unnamedApplication)
        }
        let matcher = matching(args)
        guard !matcher.isEmpty else {
          return failure(id, "Give at least one of id, role, name or value.")
        }
        let state: AccessibilityDriver.WaitState
        if let named = args["state"] {
          guard let name = named as? String,
            let known = AccessibilityDriver.WaitState(rawValue: name)
          else { return failure(id, "The 'state' argument is \"present\" or \"absent\".") }
          state = known
        } else {
          state = .present
        }
        let timeoutMs = min(waitForCeilingMs, max(0, args["timeoutMs"] as? Int ?? waitForDefaultMs))
        let outcome = try AccessibilityDriver.waitFor(
          bundleId: bundleId, pid: pinnedPid(args), windowIndex: args["window"] as? Int,
          matcher: matcher, state: state,
          timeout: Double(timeoutMs) / 1000, bounds: bounds(args), scope: scope,
          cancelled: { isCancelled })
        // Handed to treeBody rather than added to its answer, so the byte cap
        // measures them along with the elements.
        var extra: [String: Any] = [
          "state": state.rawValue,
          "held": outcome.satisfied,
          "walks": outcome.walks,
          "waitedSeconds": (outcome.seconds * 100).rounded() / 100,
        ]
        if outcome.satisfied { return treeReply(id, outcome.tree, extra: extra) }
        if let lastError = outcome.lastError { extra["lastError"] = lastError }
        extra["note"] =
          outcome.cancelled
          ? "Called off before it held."
          : state == .present
            ? "Nothing matched within \(timeoutMs) ms."
            : outcome.tree.elements.isEmpty
              ? "The last read found nothing but was cut short by its bounds, so absence is not "
                + "shown. Narrow it with 'window', or raise budgetSeconds or maxNodes."
              : "Still there after \(timeoutMs) ms: 'elements' is what the last read found."
        return treeReply(id, outcome.tree, extra: extra, failed: true)

      case "apple_desktop_user_activity":
        // Not gated on `isTrusted`: this is CoreGraphics rather than
        // Accessibility, and refusing it for want of a grant it does not use
        // would be a lie — the same reasoning `activate` carries.
        // The idle reading counts Cupertino's own posted events, so the answer
        // also says when the last of those went out: a caller can then tell its
        // own keystroke from a person's. Null when nothing was posted this launch.
        let own = DriveActivity.secondsSincePostedInput()
        return ok(
          id,
          [
            "secondsSinceInput": (AccessibilityDriver.secondsSinceUserInput() * 1000).rounded()
              / 1000,
            "secondsSinceOwnInput": own.map { ($0 * 1000).rounded() / 1000 } ?? NSNull(),
          ])

      case "apple_desktop_diagnostics":
        return ok(
          id,
          diagnostics(
            surface: surface, writesAllowed: writesAllowed, scope: scope))

      case "apple_desktop_press":
        guard let handle = args["handle"] as? String else {
          return failure(id, "The 'handle' argument is required.")
        }
        try AccessibilityDriver.press(handle: handle, scope: scope)
        return ok(id, ["pressed": handle])

      case "apple_desktop_menu":
        guard let bundleId = args["bundleId"] as? String else {
          return failure(id, unnamedApplication)
        }
        guard let path = menuPath(args["path"] ?? [String]()) else {
          return failure(id, "'path' is an array of menu titles, none of them empty.")
        }
        let menu = try AccessibilityDriver.menu(
          bundleId: bundleId, pid: pinnedPid(args), path: path, scope: scope)
        return ok(id, ["path": menu.path, "items": menu.entries.map(\.json)])

      case "apple_desktop_press_menu":
        guard let bundleId = args["bundleId"] as? String else {
          return failure(id, unnamedApplication)
        }
        guard let path = args["path"].flatMap(menuPath), path.count >= 2 else {
          return failure(
            id,
            "'path' names a menu and then an item in it, e.g. [\"View\", \"Show Sidebar\"]: at "
              + "least two titles, none of them empty.")
        }
        let pressed = try AccessibilityDriver.pressMenuItem(
          bundleId: bundleId, pid: pinnedPid(args), path: path, scope: scope)
        return ok(id, ["pressed": pressed.path, "wasChecked": pressed.wasChecked])

      case "apple_desktop_set_value":
        guard let handle = args["handle"] as? String, let value = args["value"] as? String else {
          return failure(id, "Both 'handle' and 'value' are required.")
        }
        let written = try AccessibilityDriver.setValue(
          handle: handle, value: value, scope: scope)
        // `actual` is what was read back, so a caller told it did not land can
        // see what is there — the value it replaced, or the application's own
        // rewrite of it — rather than being told only that it differs.
        let shown: String
        switch written.actual {
        case nil: shown = "no value"
        case let text as String: shown = "\"\(text)\""
        case let other?: shown = "\(other)"
        }
        var answer: [String: Any] = [
          "handle": handle, "confirmed": written.confirmed,
          "actual": written.actual ?? NSNull(),
          "note": !written.confirmed
            ? "The application accepted the write and the value read back as \(shown), not as "
              + "written. It reported itself settable and dropped or changed it; try focusing "
              + "the field and typing instead."
            : written.focused == false
              ? "The field shows the value, but it would not take the focus, and an application "
                + "built on SwiftUI only hears a write into a focused field. If the application "
                + "has to act on it, focus the field and type instead."
              : "The value read back as written.",
        ]
        if let focused = written.focused { answer["focused"] = focused }
        return ok(id, answer)

      case "apple_desktop_click":
        guard let x = args["x"] as? Double, let y = args["y"] as? Double else {
          return failure(id, "Both 'x' and 'y' are required.")
        }
        // Absent is the left button; present and unknown is a mistake, and a
        // left click in place of the menu it asked for would act on the canvas.
        guard let button = mouseButton(args) else {
          return failure(id, "The 'button' argument is \"left\" or \"right\".")
        }
        // `argumentProblem` refused anything else already.
        let count = clickCount(args) ?? 1
        // One of our Debug builds with a channel takes the click in its own
        // window, wherever that window is: nothing is brought forward.
        let named = args["bundleId"] as? String
        if let named, let channel = try channel(for: named, pid: pinnedPid(args), scope: scope) {
          var command: [String: Any] = ["verb": "click", "x": x, "y": y, "button": button.rawValue]
          // The channel has taken a count since its first version.
          if count > 1 { command["count"] = count }
          let ack = try throughChannel(channel, owner: named, command, scope: scope)
          var clicked = channelFields(ack, channel)
          clicked["clicked"] = [x, y]
          clicked["target"] = named
          if button != .left { clicked["button"] = button.rawValue }
          if count > 1 { clicked["count"] = count }
          return ok(id, clicked)
        }
        if let named { try requireOneCopy(named, pid: pinnedPid(args), verb: "click") }
        // A point has no owner, so the caller names one. Brought forward first
        // because a click lands on whatever window is on top at that point, and
        // the person at the keyboard may have put their own there since.
        let owner = try pointOwner(
          args, at: CGPoint(x: x, y: y), verb: "click", scope: scope)
        try AccessibilityDriver.click(
          x: x, y: y, button: button, count: count, scope: scope, announcing: owner)
        var clicked: [String: Any] = ["clicked": [x, y], "target": owner]
        if button != .left { clicked["button"] = button.rawValue }
        if count > 1 { clicked["count"] = count }
        return ok(id, clicked)

      case "apple_desktop_show_menu":
        guard let handle = args["handle"] as? String else {
          return failure(id, "The 'handle' argument is required.")
        }
        try AccessibilityDriver.showMenu(handle: handle, scope: scope)
        return ok(
          id,
          [
            "shown": handle,
            "note": "Read the menu with ui_tree or find_elements, where its items come first. "
              + "Press one to choose it, or key escape with the bundleId to close it.",
          ])

      case "apple_desktop_select":
        guard let handle = args["handle"] as? String else {
          return failure(id, "The 'handle' argument is required.")
        }
        let selected = try AccessibilityDriver.select(handle: handle, scope: scope)
        var answer: [String: Any] = ["selected": selected.row, "confirmed": selected.confirmed]
        if !selected.confirmed {
          answer["note"] =
            "The application accepted the selection and the row does not read back selected. "
            + "Read the tree again before relying on it."
        }
        return ok(id, answer)

      case "apple_desktop_drag":
        guard let fromSpec = args["from"] as? [String: Any],
          let toSpec = args["to"] as? [String: Any],
          let start = try dragEnd(fromSpec, scope: scope),
          let end = try dragEnd(toSpec, scope: scope)
        else {
          return failure(
            id,
            "Both 'from' and 'to' are required, each {\"handle\"} or {\"x\", \"y\"}. Prefer a "
              + "handle: its point is re-read at call time.")
        }
        let durationMs = min(5000, max(16, (args["durationMs"] as? Int) ?? 400))
        let options = dragOptions(args)
        // A drag inside one of our Debug builds with a channel. A drop on
        // another application needs the window server's drag session, so that
        // goes the old way, and so does a drop on another copy.
        if fromSpec["handle"] is String {
          try requireHandleAgrees(handlePid: start.pid, pid: pinnedPid(args))
        }
        let press: (owner: String, pid: pid_t?)? =
          start.owner.map { ($0, start.pid) }
          ?? (args["bundleId"] as? String).map { ($0, pinnedPid(args)) }
        let pressChannel = try press.flatMap {
          try channel(for: $0.owner, pid: $0.pid, scope: scope)
        }
        let oneCopy =
          (end.owner == nil || end.owner == press?.owner)
          && (end.pid == nil || end.pid == pressChannel?.pid)
        if let press, let channel = pressChannel, oneCopy {
          var command: [String: Any] = [
            "verb": "drag", "from": [start.point.x, start.point.y],
            "to": [end.point.x, end.point.y], "durationMs": durationMs,
          ]
          // Sent only when they differ from what version 1 did, so a drag
          // without them reaches a version 1 app as it always has.
          if options.middle { command["button"] = "other" }
          if !options.modifiers.isEmpty { command["modifiers"] = options.modifiers }
          if options.paced { command["paced"] = true }
          // A paced drag takes its time, and the channel gives an app that does
          // not take a step a second's patience before it sends the next.
          let timeout =
            options.paced
            ? AppChannel.ackTimeout + Double(durationMs) / 1000 + 1 : AppChannel.ackTimeout
          let ack = try throughChannel(
            channel, owner: press.owner, command, scope: scope, timeout: timeout)
          var dragged = channelFields(ack, channel)
          dragged["dragged"] = [
            "from": [start.point.x, start.point.y], "to": [end.point.x, end.point.y],
          ]
          dragged["durationMs"] = durationMs
          dragged["target"] = press.owner
          if options.middle { dragged["button"] = "middle" }
          if !options.modifiers.isEmpty { dragged["modifiers"] = options.modifiers }
          if options.paced { dragged["paced"] = true }
          return ok(id, dragged)
        }
        // Refused rather than dropped: a left drag in place of the middle one
        // asked for is a different edit, made without a word.
        let channelOnly =
          (options.middle ? ["'button': \"middle\""] : [])
          + (options.modifiers.isEmpty ? [] : ["'modifiers'"]) + (options.paced ? ["'paced'"] : [])
        if !channelOnly.isEmpty {
          // The press's app has a channel, and the drop is the reason.
          if pressChannel != nil {
            throw AccessibilityDriver.Failure.refused(
              "A drag's \(channelOnly.joined(separator: " and ")) "
                + "\(channelOnly.count == 1 ? "goes" : "go") only through a driving channel, which "
                + "reaches only the copy that opened it, and this drag ends on another application "
                + "or another copy, so nothing was posted. Keep both ends on the windows of the "
                + "copy the press is in, or leave \(channelOnly.count == 1 ? "it" : "them") out.")
          }
          throw channelOnlyRefusal(channelOnly, verb: "drag", owner: press?.owner)
        }
        if let press { try requireOneCopy(press.owner, pid: press.pid, verb: "drag") }
        if let dropOwner = end.owner {
          try requireOneCopy(dropOwner, pid: end.pid, verb: "drop")
        }
        // The press decides which application is driven: a handle names its own,
        // as for hover, and a point is checked as a click's is.
        let owner: String
        if let named = start.owner {
          try bringForward(named, verb: "drag", scope: scope)
          try requireOnWindow(of: named, at: start.point, verb: "drag")
          owner = named
        } else {
          owner = try pointOwner(args, at: start.point, verb: "drag", scope: scope)
        }
        // The release lands on whatever is on top THERE, and a drop is a write
        // into that application, so it is held to the same reach as the press.
        let dropOwner = end.owner ?? owner
        guard scope.admits(dropOwner) else {
          throw AccessibilityDriver.Failure.outOfScope(dropOwner)
        }
        try requireOnWindow(of: dropOwner, at: end.point, verb: "drop")
        try AccessibilityDriver.drag(
          from: start.point, to: end.point, durationMs: durationMs, scope: scope,
          announcing: owner)
        var dragged: [String: Any] = [
          "dragged": ["from": [start.point.x, start.point.y], "to": [end.point.x, end.point.y]],
          "durationMs": durationMs, "target": owner,
        ]
        if dropOwner != owner { dragged["droppedOn"] = dropOwner }
        return ok(id, dragged)

      case "apple_desktop_hover":
        let durationMs = min(5000, max(0, (args["durationMs"] as? Int) ?? 600))
        let settleMs = min(5000, max(0, (args["settleMs"] as? Int) ?? 0))
        let target: CGPoint
        let owner: String
        // Where the sweep starts, which only a channel takes.
        let from = (args["from"] as? [String: Any]).flatMap { spec -> CGPoint? in
          guard let x = spec["x"] as? Double, let y = spec["y"] as? Double else { return nil }
          return CGPoint(x: x, y: y)
        }
        if let handle = args["handle"] as? String {
          // Re-read rather than trusting the point the tree reported, and take
          // the owner from the handle rather than from the arguments: the store
          // knows which application it came from and the caller can be wrong.
          let live = try AccessibilityDriver.hoverPoint(handle: handle, scope: scope)
          try requireHandleAgrees(handlePid: live.pid, pid: pinnedPid(args))
          target = live.point
          owner = live.bundleId
          if let channel = try channel(for: owner, pid: live.pid, scope: scope) {
            return try hoverThroughChannel(
              channel, owner: owner, at: target, from: from, durationMs: durationMs, id: id,
              scope: scope)
          }
          if from != nil { throw channelOnlyRefusal(["'from'"], verb: "hover", owner: owner) }
          try requireOneCopy(owner, pid: live.pid, verb: "hover")
          // A hover reaches only the frontmost application, so posting into an
          // app that is behind sweeps the pointer across somebody else's window
          // and reports a success that never happened. Refused rather than
          // posted, as the simulator surface refuses for the same reason.
          try bringForward(owner, verb: "hover", scope: scope)
        } else if let x = args["x"] as? Double, let y = args["y"] as? Double {
          target = CGPoint(x: x, y: y)
          let named = args["bundleId"] as? String
          if let named, let channel = try channel(for: named, pid: pinnedPid(args), scope: scope) {
            return try hoverThroughChannel(
              channel, owner: named, at: target, from: from, durationMs: durationMs, id: id,
              scope: scope)
          }
          if from != nil { throw channelOnlyRefusal(["'from'"], verb: "hover", owner: named) }
          if let named { try requireOneCopy(named, pid: pinnedPid(args), verb: "hover") }
          owner = try pointOwner(args, at: target, verb: "hover", scope: scope)
        } else {
          return failure(
            id,
            "Either 'handle', or both 'x' and 'y', are required. Prefer 'handle': its point is "
              + "re-read at call time, so a window that has moved cannot make the hover miss.")
        }
        // Read BEFORE the sweep: afterwards it reports our own mouse-moved
        // events. The caller compares it against how long its sequence took, the
        // comparison apple_desktop_user_activity describes.
        let idle = (AccessibilityDriver.secondsSinceUserInput() * 1000).rounded() / 1000
        try AccessibilityDriver.hover(
          to: target, durationMs: durationMs, settleMs: settleMs, scope: scope, announcing: owner)
        return ok(
          id,
          [
            "hovered": [target.x, target.y],
            "durationMs": durationMs,
            "secondsSinceInput": idle,
          ])

      case "apple_desktop_type":
        guard let text = args["text"] as? String else {
          return failure(id, "The 'text' argument is required.")
        }
        let target = try sessionTarget(args, scope: scope)
        let owner = target?.bundleId
        // A field in a window its application does not draw, a sandboxed app's
        // open or save panel, is written by value: keys posted to the app's
        // pid would go to its own first responder, another field, and its
        // driving channel reaches only its own windows.
        func byValue(_ handle: String, found: String) throws -> String {
          let written = try AccessibilityDriver.typeByValue(
            text: text, handle: handle, scope: scope)
          var typed: [String: Any] = [
            "typed": text.count, "lane": "accessibility", "verified": written.verified,
            "note": found + " so its value was written by Accessibility, where typing would put "
              + "it."
              + (written.verified ? "" : " It does not read back as written: read its value."),
          ]
          if let owner { typed["target"] = owner }
          if let pid = target?.pid { typed["pid"] = Int(pid) }
          return ok(id, typed)
        }
        if let handle = args["handle"] as? String,
          try AccessibilityDriver.inForeignWindow(handle: handle, scope: scope)
        {
          return try byValue(handle, found: foreignWindowFound)
        }
        // A handle names the field, so it can be typed into where it is, with
        // its application left behind the person's. Only a field that did not
        // change is typed again in front; one that took part of the text is
        // not, or the part it took would arrive twice.
        var background: String?
        func landedInBackground(_ verified: Bool, late: Bool = false) -> String {
          var typed: [String: Any] = [
            "typed": text.count, "lane": "background", "verified": verified,
          ]
          if let owner { typed["target"] = owner }
          if late {
            typed["note"] =
              "The field changed after the read-back gave up, so it was not typed again. Read "
              + "its value to see what it holds."
          } else if !verified {
            typed["note"] =
              "The field changed but does not read back the whole text, so it was not typed "
              + "again. Read its value to see what it holds."
          }
          return ok(id, typed)
        }
        // Keys the app had not handled when the read-back gave up arrive
        // later; a field that has changed since is not typed into again.
        var landedLate: () -> Bool = { false }
        if let handle = args["handle"] as? String {
          switch try AccessibilityDriver.typeInBackground(
            text: text, handle: handle, scope: scope)
          {
          case let attempt? where attempt.verdict != .nothingLanded:
            if case .landed(let verified) = attempt.verdict { return landedInBackground(verified) }
          case let attempt?:
            background = "nothing landed, so it was typed again"
            landedLate = {
              AccessibilityDriver.stringValue(handle: handle, scope: scope)
                .map { $0 != attempt.before } ?? true
            }
          case nil:
            background =
              "not typed in the background: the field cannot be read back, would not take the "
              + "focus, or its application is the one in front"
          }
        }
        // One of our Debug builds with a channel types into its own focused
        // field. Reached with a handle only when the background type did not
        // land, and then the field was focused above.
        if let target,
          let channel = try channel(for: target.bundleId, pid: target.pid, scope: scope)
        {
          if landedLate() { return landedInBackground(false, late: true) }
          let ack: [String: Any]
          do {
            ack = try throughChannel(
              channel, owner: target.bundleId, ["verb": "type", "text": text], scope: scope)
          } catch let refusal where Self.hasNoWindowOfItsOwn(refusal) {
            // The app has no window of its own on screen, so the field the
            // handle names is in one it does not draw, which the window list
            // did not say. Nothing was typed through the channel.
            guard let handle = args["handle"] as? String else { throw refusal }
            // Keys the background type posted can have landed since the
            // read above: writing the text by value as well would double it.
            if landedLate() { return landedInBackground(false, late: true) }
            return try byValue(handle, found: noWindowFound)
          }
          var typed = channelFields(ack, channel)
          typed["typed"] = text.count
          typed["target"] = target.bundleId
          return ok(id, typed)
        }
        if let target {
          try requireOneCopy(target.bundleId, pid: target.pid, verb: "text")
          try bringForward(target.bundleId, verb: "text", scope: scope)
        }
        // Read again after the front came, the longest the app has had.
        if landedLate() { return landedInBackground(false, late: true) }
        try AccessibilityDriver.type(text: text, scope: scope, announcing: owner)
        var typed: [String: Any] = ["typed": text.count, "lane": "foreground"]
        if let owner { typed["target"] = owner }
        if let background { typed["background"] = background }
        return ok(id, typed)

      case "apple_desktop_key":
        guard let key = args["key"] as? String else {
          return failure(id, "The 'key' argument is required.")
        }
        // Absent is no modifiers; present and not a list of names is a mistake,
        // and dropping it would send the bare key in place of the shortcut.
        guard let modifiers = keyModifiers(args) else {
          return failure(
            id,
            "The 'modifiers' argument is a list of names: command, shift, option, control, "
              + "function.")
        }
        let target = try sessionTarget(args, scope: scope)
        let owner = target?.bundleId
        // A field in a window its application does not draw takes no key, by
        // channel or posted: only the action a key stands for, by
        // Accessibility.
        func byAction(_ handle: String, found: String) throws -> String {
          guard let action = foreignKeyAction(key: key, modifiers: modifiers) else {
            throw AccessibilityDriver.Failure.refused(
              found + " which no driving channel or posted key reaches, so nothing was sent. "
                + "Only return (its confirm action) and escape (its cancel action) are done "
                + "there, without modifiers. Press the panel's own button by handle, or type "
                + "into the field with apple_desktop_type.")
          }
          try AccessibilityDriver.performKeyAction(action, key: key, handle: handle, scope: scope)
          var sent: [String: Any] = [
            "key": key, "modifiers": modifiers, "lane": "accessibility", "action": action,
            "note": found + " so the key was done as its \(action) action by Accessibility.",
          ]
          if let owner { sent["target"] = owner }
          if let pid = target?.pid { sent["pid"] = Int(pid) }
          return ok(id, sent)
        }
        if let handle = args["handle"] as? String,
          try AccessibilityDriver.inForeignWindow(handle: handle, scope: scope)
        {
          return try byAction(handle, found: foreignWindowFound)
        }
        // Through a channel the app matches a shortcut against its own menu,
        // which is what an app in the background cannot do with a posted key.
        // The channel's names are command, shift, option and control; fn has no
        // menu meaning and goes the old way.
        if let target, let channelModifiers = channelModifiers(modifiers),
          let channel = try channel(for: target.bundleId, pid: target.pid, scope: scope)
        {
          let ack: [String: Any]
          do {
            ack = try throughChannel(
              channel, owner: target.bundleId,
              ["verb": "key", "key": key, "modifiers": channelModifiers], scope: scope)
          } catch let refusal where Self.hasNoWindowOfItsOwn(refusal) {
            guard let handle = args["handle"] as? String else { throw refusal }
            return try byAction(handle, found: noWindowFound)
          }
          var sent = channelFields(ack, channel)
          sent["key"] = key
          sent["modifiers"] = modifiers
          sent["target"] = target.bundleId
          return ok(id, sent)
        }
        // The key is checked before anything is brought forward for it, with the
        // lookup `key` itself makes. `argumentProblem` made it already unless it
        // expected a channel, which may have closed since.
        _ = try AccessibilityDriver.keyStroke(key, modifiers: modifiers)
        if let target {
          try requireOneCopy(target.bundleId, pid: target.pid, verb: "key")
          try bringForward(target.bundleId, verb: "key", scope: scope)
        }
        try AccessibilityDriver.key(key, modifiers: modifiers, scope: scope, announcing: owner)
        var sent: [String: Any] = ["key": key, "modifiers": modifiers]
        if let owner { sent["target"] = owner }
        return ok(id, sent)

      case "apple_desktop_raise_window":
        guard let handle = args["handle"] as? String else {
          return failure(id, "The 'handle' argument is required.")
        }
        try AccessibilityDriver.raise(handle: handle, scope: scope)
        return ok(id, ["raised": handle])

      case "apple_desktop_set_window_frame":
        guard let handle = args["handle"] as? String else {
          return failure(id, "The 'handle' argument is required.")
        }
        let x = args["x"] as? Double
        let y = args["y"] as? Double
        let width = args["width"] as? Double
        let height = args["height"] as? Double
        guard x != nil || y != nil || width != nil || height != nil else {
          return failure(id, "Pass at least one of 'x', 'y', 'width' or 'height'.")
        }
        let moved = try AccessibilityDriver.setFrame(
          handle: handle, x: x, y: y, width: width, height: height, scope: scope)
        // Reported rather than thrown, exactly as set_value and focus do: a
        // window's own minimum size clamps the write with no error anywhere, and
        // a caller that cannot see the clamp goes on to measure a window it
        // never got.
        let landed = moved.requested == moved.actual
        return ok(
          id,
          [
            "handle": handle, "requested": moved.requested, "actual": moved.actual,
            "confirmed": landed,
            "note": landed
              ? "The frame read back as written."
              : "The window did not take the whole request. Its own minimum or maximum size "
                + "clamped it, silently and with no error — 'actual' is where it really is.",
          ])

      case "apple_desktop_focus":
        guard let handle = args["handle"] as? String else {
          return failure(id, "The 'handle' argument is required.")
        }
        let took = try AccessibilityDriver.focus(handle: handle, scope: scope)
        // Reported rather than thrown, exactly as set_value does: the write was
        // permitted and the application did not honour it, which is a different
        // fact from a refusal and the caller has to be able to tell them apart.
        return ok(id, ["handle": handle, "focused": took])

      case "apple_desktop_activate":
        guard let bundleId = args["bundleId"] as? String else {
          return failure(id, unnamedApplication)
        }
        try AccessibilityDriver.activate(bundleId: bundleId, pid: pinnedPid(args), scope: scope)
        var activated: [String: Any] = ["activated": bundleId]
        if let pid = pinnedPid(args) { activated["pid"] = Int(pid) }
        return ok(id, activated)

      case "apple_desktop_scroll":
        guard let x = args["x"] as? Double, let y = args["y"] as? Double else {
          return failure(id, "Both 'x' and 'y' are required.")
        }
        guard let bundleId = args["bundleId"] as? String else {
          return failure(id, unnamedApplication)
        }
        guard scope.admits(bundleId) else {
          throw AccessibilityDriver.Failure.outOfScope(bundleId)
        }
        let pid = pinnedPid(args)
        if pid == nil, AccessibilityDriver.copies(of: bundleId).isEmpty {
          throw AccessibilityDriver.Failure.appNotRunning(bundleId)
        }
        // Channel-only for now: a scroll posted to the session goes to the
        // window under the pointer, in front or not, and that lane is not
        // measured.
        guard let channel = try channel(for: bundleId, pid: pid, scope: scope) else {
          return failure(
            id,
            "\(bundleId) has no driving channel, and a scroll goes only through one, so nothing "
              + "was sent. Start a Debug build of it with apple_desktop_launch and channel: true; "
              + "a scroll posted to the session is not measured yet.")
        }
        let dx = (args["dx"] as? NSNumber)?.doubleValue ?? 0
        let dy = (args["dy"] as? NSNumber)?.doubleValue ?? 0
        let units = args["units"] as? String ?? "line"
        var command: [String: Any] = ["verb": "scroll", "x": x, "y": y, "dx": dx, "dy": dy]
        if units != "line" { command["units"] = units }
        let ack = try throughChannel(channel, owner: bundleId, command, scope: scope)
        var scrolled = channelFields(ack, channel)
        scrolled["scrolled"] = [x, y]
        scrolled["dx"] = dx
        scrolled["dy"] = dy
        scrolled["units"] = units
        scrolled["target"] = bundleId
        return ok(id, scrolled)

      case "apple_desktop_launch":
        // A path names the copy, a Debug build beside the installed one; its
        // bundle id is what the reach is checked against.
        let path = args["path"] as? String
        let named = args["bundleId"] as? String
        let bundleId: String
        if let path {
          let atPath = try AccessibilityDriver.bundleId(atPath: path)
          if let named, named != atPath {
            return failure(id, "\(path) is \(atPath), not \(named), so nothing was started.")
          }
          bundleId = atPath
        } else if let named {
          bundleId = named
        } else {
          return failure(id, "Either 'bundleId' or 'path' is required.")
        }
        let wantsChannel = args["channel"] as? Bool ?? false
        // A copy by path with a channel starts beside one already running: the
        // worktree's Debug build beside the person's own, each named by its pid
        // afterwards. A plain second copy has no use worth the ambiguity, and a
        // launch by bundle id alone cannot say which copy it means.
        let beside = path != nil && wantsChannel
        let launched = try AccessibilityDriver.launch(
          bundleId: bundleId, path: path, scope: scope,
          arguments: wantsChannel ? ["-DrivingChannel", "YES"] : [], beside: beside)
        guard launched.launched else {
          var note = "Already running."
          let at = launched.runningAt.map { ", at \($0)," } ?? ""
          let opened =
            wantsChannel
            && (try? channel(for: bundleId, pid: launched.runningPid, scope: scope)) != nil
          if beside {
            note =
              "This copy of \(bundleId) is already running\(at) so no second one was started."
              + (opened
                ? " It already has a driving channel."
                : " A channel opens only at launch: ask the person to quit it, then launch it "
                  + "again with channel: true.")
          } else if path != nil {
            let copies =
              launched.runningCopies > 1
              ? "\(launched.runningCopies) copies of \(bundleId) are" : "A copy of \(bundleId) is"
            note =
              "\(copies) already running\(at) so no second one was started: a "
              + "copy is started beside another only with channel: true, and is named by its pid "
              + "afterwards. Ask the person to quit it, or launch this one with channel: true."
          } else if launched.runningCopies > 1 {
            note =
              "\(launched.runningCopies) copies are already running; apple_desktop_list_apps "
              + "lists each with its pid."
          } else if wantsChannel {
            note +=
              opened
              ? " It already has a driving channel."
              : " A channel opens only at launch: quit it and launch it again with channel: "
                + "true, or start a Debug build beside it by 'path' with channel: true."
          }
          var answer: [String: Any] = ["bundleId": bundleId, "launched": false, "note": note]
          // Only when one copy runs: with several, naming one would be a guess.
          if let pid = launched.runningPid { answer["pid"] = Int(pid) }
          return ok(id, answer)
        }
        var body: [String: Any] = [
          "bundleId": bundleId, "launched": true, "ready": launched.ready,
        ]
        if let pid = launched.pid { body["pid"] = Int(pid) }
        if wantsChannel {
          // Only a process launched here with the argument is believed to have
          // a channel: see `AppChannel.find(bundleId:pid:)`. And only once it
          // is known to be the process this launch started, not merely the
          // pid Launch Services answered with.
          let ours = AccessibilityDriver.startedByLaunch(launched)
          if ours, let pid = launched.pid { AppChannel.register(pid: pid, bundleId: bundleId) }
          // The app opens its channel from its own launch code, which can trail
          // the window that made `ready` true. Looked up by the pid it started,
          // since beside another copy the bundle id names neither.
          let find = { (try? channel(for: bundleId, pid: launched.pid, scope: scope)) != nil }
          var opened = find()
          let deadline = Date().addingTimeInterval(2)
          while !opened && Date() < deadline {
            usleep(50_000)
            opened = find()
          }
          body["channel"] = opened
          // Why not, in the words of its real cause: the copy is not the one
          // this launch is known to have started, its container is closed to
          // Cupertino, or it is a build without a channel.
          let why =
            opened
            ? ""
            : noChannelReason(
              bundleId: bundleId, pid: launched.pid, confirmed: ours,
              container: AppChannel.containerAccess(bundleId: bundleId),
              sandboxed: launched.pid.flatMap(AppChannel.isSandboxed))
          // Started beside another copy and opened no channel: the plain second
          // copy a launch by path without a channel refuses to start. It would
          // leave every bundleId verb refused and the session lane unable to
          // tell the two apart, so the copy started seconds ago is quit again.
          if !opened, launched.besideOthers, let pid = launched.pid {
            // Quit only what this launch is known to have started: a wrong
            // quit would be of something the person owns. Vouched for again
            // just before it is asked to, since the wait above came between.
            let quit = ours ? AccessibilityDriver.quitLaunched(launched) : .notConfirmed
            if quit == .notConfirmed {
              return failure(
                id,
                "A copy of \(bundleId) is running beside another without a driving channel, and "
                  + "Cupertino could not confirm pid \(pid) is the one this launch started, so "
                  + "nothing was quit. Ask the person to quit the copy that has no channel.")
            }
            return failure(
              id,
              "\(path ?? bundleId) started beside another copy of it but opened no "
                + "driving channel, so it was "
                + "\(quit == .quit ? "quit again" : "asked to quit and is still running")"
                + ": a second copy is only worth having driven through its channel. " + why)
          }
          if !opened {
            body["channelNote"] = why + " It is driven as an application without one."
          }
        }
        if let windows = launched.windows { body["windows"] = windows }
        if launched.tookFront {
          body["tookFront"] = true
          body["handedBack"] = launched.handedBack
        }
        return ok(id, body)

      case "apple_desktop_release":
        return ok(id, DrivingSession.answer(DrivingSession.release(.agent)))

      case "apple_desktop_run":
        return run(args, id: id, surface: surface, writesAllowed: writesAllowed, scope: scope)

      case "apple_desktop_get_attribute":
        guard let handle = args["handle"] as? String,
          let attribute = args["attribute"] as? String
        else {
          return failure(id, "Both 'handle' and 'attribute' are required.")
        }
        let value = try AccessibilityDriver.attribute(
          handle: handle, name: attribute, scope: scope)
        return ok(
          id,
          [
            "handle": handle, "attribute": attribute,
            // NSNull rather than omitting the key: absent and null are the same
            // in JSON only if the reader is careful, and "this element does not
            // carry that attribute" is an answer worth stating.
            "value": value ?? NSNull(),
          ])

      // The Mail composer verbs. Never in `tools/list`, and answered only on the
      // channel `ServerHost` lends to Mail: anywhere else they fall through to
      // the unknown-tool answer below, as if they did not exist.
      case "apple_desktop_mail_composers" where scope == AXComposerWindow.scope:
        guard AccessibilityDriver.isTrusted() else {
          return failure(id, "Accessibility is not granted to Cupertino.")
        }
        let quoteChars = (args["quoteChars"] as? NSNumber)?.intValue ?? 2000
        return ok(
          id,
          [
            "composers": MailComposer.listing(
              try AXComposerWindow.all(scope: scope), quoteChars: quoteChars)
          ])

      // One verified edit of one compose window: every check before anything
      // destructive, and a refusal answered as a result (not an error) in the
      // shape revise.ts refuses with, so the Mail server passes it through.
      case "apple_desktop_mail_composer_edit" where scope == AXComposerWindow.scope:
        guard let handle = args["composer"] as? String else {
          return failure(id, "The 'composer' argument is required.")
        }
        let request = try MailComposer.request(from: args)
        guard let window = MailComposer.resolve(handle) else {
          return ok(id, MailComposer.gone(handle))
        }
        guard AccessibilityDriver.isTrusted() else {
          return failure(id, "Accessibility is not granted to Cupertino.")
        }
        return ok(
          id,
          MailComposer.edit(
            window, request: request, board: LivePasteboard(),
            front: LiveFront(driven: AXComposerWindow.bundleId),
            // By handle: one re-bound to a tab that may be another draft (the
            // registry's mark) is refused without `expectHead`, and a
            // verified edit is recorded as the handle's sighting.
            handle: handle))

      // The end of a draft: the session Mail's lane opened ends now rather than
      // on idle release 45 seconds later, which handed the front back while the
      // person was reading the draft. `handBack` is the Mail setting; a session
      // that also drove anything else is left to whoever else is driving.
      //
      // `lent_release` is the same end for any lane lent to one application:
      // Safari's, once it brought Safari forward because it was asked to,
      // ends with `handBack` false so the idle release does not take the front
      // away again. Mail's verb is kept under its own name for the Mail server.
      case "apple_desktop_mail_release" where scope == AXComposerWindow.scope,
        "apple_desktop_lent_release":
        guard let only = lentBundle(scope) else { return failure(id, "unknown tool '\(name)'") }
        if let handBack = args["handBack"], !(handBack is Bool) {
          return failure(id, "'handBack' is a boolean.")
        }
        let released = DrivingSession.release(
          .agent, handBack: args["handBack"] as? Bool ?? true, drivenOnly: only)
        return ok(id, DrivingSession.answer(released))

      // A composer on another desktop (a Space, or Mail full screen) is brought
      // onto the one shown before it is edited: `mail_composer_edit` refuses it
      // with its windowId until then. `broughtForward` false is not an error:
      // the edit's refusal then stands, and says which window.
      case "apple_desktop_mail_bring_forward" where scope == AXComposerWindow.scope:
        guard let number = args["windowId"] as? NSNumber, !CFNumberIsFloatType(number),
          number.intValue > 0
        else { return failure(id, "'windowId' is a positive window number.") }
        guard AccessibilityDriver.isTrusted() else {
          return failure(id, "Accessibility is not granted to Cupertino.")
        }
        return ok(
          id,
          [
            "broughtForward": try AXComposerWindow.bringForward(
              windowNumber: number.intValue, scope: scope)
          ])

      default:
        return failure(id, "unknown tool '\(name)'")
      }
    } catch AccessibilityDriver.Failure.appNotRunning(let app)
      where launchable(writesAllowed, scope)
    {
      // A model told only "not running" goes looking for a way to start it, and
      // the shell's `open` is the way it finds.
      return failure(id, "\(app) is not running. apple_desktop_launch starts it.")
    } catch {
      return failed(id, error)
    }
  }

  /// Whether `apple_desktop_launch` is there to point to: it is a driving verb,
  /// and the channel lent to Mail's composer is not the place to suggest it.
  private static func launchable(_ writesAllowed: Bool, _ scope: AccessibilityDriver.Scope)
    -> Bool
  {
    if case .only = scope { return false }
    return writesAllowed
  }

  /// The one application a lent channel reaches; nil for every other scope.
  /// Only a lend passes `.only` here (`ServerHost.serveInProcess`).
  private static func lentBundle(_ scope: AccessibilityDriver.Scope) -> String? {
    guard case .only(let ids) = scope, ids.count == 1 else { return nil }
    return ids.first
  }

  // ─── run: several steps in one call ────────────────────────────────────────

  /// What a step may be. The driving verbs, the reads a sequence needs to check
  /// its own progress, and `wait`. Not `ui_tree` or `expand`, whose answers are
  /// large enough to swamp the one this builds; not `run` or `release`, which are
  /// not steps of a sequence.
  static let runSteps = [
    "press", "press_menu", "show_menu", "select", "set_value", "click", "hover", "drag", "scroll",
    "type", "key", "focus", "activate", "launch", "raise_window", "set_window_frame",
    "find_elements", "get_attribute", "list_windows", "menu", "user_activity", "wait", "wait_for",
  ]
  static let runStepCeiling = 25
  static let runWaitCeilingMs = 5000

  /// The steps that may name their element with `match` instead of a `handle`:
  /// every step whose tool takes one, but `drag`, whose two ends are objects of
  /// their own.
  static let matchSteps: Set<String> = [
    "press", "show_menu", "select", "set_value", "focus", "raise_window", "get_attribute",
    "hover", "type", "key",
  ]
  static let matchWaitDefaultMs = 2000
  static let matchWaitCeilingMs = 10_000
  static let waitForDefaultMs = 10_000
  static let waitForCeilingMs = 60_000

  /// A matcher from `id`, `role`, `name` and `value` — a tool's own arguments,
  /// or a step's `match` object. Empty when none is given.
  static func matching(_ args: [String: Any]) -> AccessibilityDriver.Matcher {
    AccessibilityDriver.Matcher(
      identifier: args["id"] as? String, role: args["role"] as? String,
      name: args["name"] as? String, value: args["value"] as? String)
  }

  /// What is wrong with a step verb's arguments, in the words the tool uses, or
  /// nil when nothing is. `call` asks it before it runs any step verb, and
  /// `run` asks it of every step before the first runs, so the two cannot
  /// disagree about what a malformed step is.
  ///
  /// It replaced a pre-pass that checked only that each schema's required
  /// keys were present, while the verb checked its arguments again, in full,
  /// when it ran — so a `press_menu` path of one title, a `set_value` given
  /// the number 5, a `find_elements` with no criteria and a `set_window_frame`
  /// with no component all passed, ran the steps before them, and failed part
  /// way. A run promises nothing happens when a step is malformed.
  ///
  /// Pure, apart from a key name, which is looked up in the layout cache: a
  /// key the layout has no key for is a malformed `key` as surely as a missing
  /// one, and it used to be found only after the application had been brought
  /// to the front for it. Not for a key that goes through one of our Debug
  /// builds' channels, which take any single character. What only the screen
  /// can answer — whether a handle still exists, whether an application is
  /// running — is left to the step.
  static func argumentProblem(_ tool: String, _ args: [String: Any]) -> String? {
    func missing(_ keys: String...) -> Bool { keys.contains { !(args[$0] is String) } }
    // Either names the application; a pid alone is resolved when the verb runs.
    let unnamed = !(args["bundleId"] is String) && args["pid"] == nil
    if pinnedVerbs.contains(tool), let pid = args["pid"], processId(pid) == nil {
      return pidShape
    }
    if ["click", "hover", "drag", "scroll"].contains(tool), let far = pointPastAnyDisplay(args) {
      return far
    }
    switch tool {
    case "press", "show_menu", "select", "focus", "raise_window":
      return missing("handle") ? "The 'handle' argument is required." : nil
    case "activate", "list_windows":
      return unnamed ? unnamedApplication : nil
    case "menu":
      if unnamed { return unnamedApplication }
      return menuPath(args["path"] ?? [String]()) == nil
        ? "'path' is an array of menu titles, none of them empty." : nil
    case "press_menu":
      if unnamed { return unnamedApplication }
      guard let path = args["path"].flatMap(menuPath), path.count >= 2 else {
        return
          "'path' names a menu and then an item in it, e.g. [\"View\", \"Show Sidebar\"]: at "
          + "least two titles, none of them empty."
      }
      return nil
    case "set_value":
      return missing("handle", "value")
        ? "Both 'handle' and 'value' are required, and 'value' is a string." : nil
    case "get_attribute":
      return missing("handle", "attribute")
        ? "Both 'handle' and 'attribute' are required." : nil
    case "click":
      guard args["x"] is Double, args["y"] is Double else {
        return "Both 'x' and 'y' are required."
      }
      guard let button = mouseButton(args) else {
        return "The 'button' argument is \"left\" or \"right\"."
      }
      guard let count = clickCount(args) else {
        return "'count' is how many clicks in a row: 1, 2 or 3."
      }
      return count > 1 && button != .left
        ? "'count' is the left button's: a right click opens a menu, and a second one would "
          + "close it. Leave 'count' out, or click with the left button."
        : nil
    case "hover":
      guard args["handle"] is String || (args["x"] is Double && args["y"] is Double) else {
        return
          "Either 'handle', or both 'x' and 'y', are required. Prefer 'handle': its point is "
          + "re-read at call time, so a window that has moved cannot make the hover miss."
      }
      if let from = args["from"] {
        guard let spec = from as? [String: Any], spec["x"] is Double, spec["y"] is Double else {
          return "'from' is where the sweep starts, {\"x\", \"y\"}."
        }
      }
      return nil
    case "drag":
      func end(_ key: String) -> Bool {
        guard let spec = args[key] as? [String: Any] else { return false }
        return spec["handle"] is String || (spec["x"] is Double && spec["y"] is Double)
      }
      guard end("from"), end("to") else {
        return
          "Both 'from' and 'to' are required, each {\"handle\"} or {\"x\", \"y\"}. Prefer a "
          + "handle: its point is re-read at call time."
      }
      for key in ["from", "to"] {
        if let pid = (args[key] as? [String: Any])?["pid"], processId(pid) == nil {
          return "'\(key).pid' is a process id, a whole number above 0."
        }
      }
      if let button = args["button"] {
        guard let name = button as? String, ["left", "middle"].contains(name) else {
          return "The 'button' argument is \"left\" or \"middle\"."
        }
      }
      if let paced = args["paced"] {
        // A JSON boolean only: a number bridges to one, and 1 is not an answer.
        guard CFGetTypeID(paced as CFTypeRef) == CFBooleanGetTypeID() else {
          return "'paced' is true or false."
        }
      }
      guard let modifiers = keyModifiers(args) else {
        return "The 'modifiers' argument is a list of names: command, shift, option, control."
      }
      if channelModifiers(modifiers) == nil {
        return
          "A drag's 'modifiers' are command, shift, option and control: "
          + "\(modifiers.joined(separator: ", ")) has no meaning to an application's own events."
      }
      return nil
    case "scroll":
      guard args["x"] is Double, args["y"] is Double else {
        return "Both 'x' and 'y' are required."
      }
      for key in ["dx", "dy"] where args[key] != nil && !(args[key] is Double) {
        return "'\(key)' is a number."
      }
      if let units = args["units"] {
        guard let name = units as? String, ["line", "pixel"].contains(name) else {
          return "The 'units' argument is \"line\" or \"pixel\"."
        }
      }
      if (args["dx"] as? Double ?? 0) == 0 && (args["dy"] as? Double ?? 0) == 0 {
        return "Give 'dy' to scroll vertically, 'dx' horizontally, or both: nothing to scroll."
      }
      return unnamed ? unnamedApplication : nil
    case "type":
      return missing("text") ? "The 'text' argument is required." : nil
    case "key":
      guard let key = args["key"] as? String else { return "The 'key' argument is required." }
      guard let modifiers = keyModifiers(args) else {
        return
          "The 'modifiers' argument is a list of names: command, shift, option, control, "
          + "function."
      }
      // The owner the tool will drive, as `sessionTarget` finds it: a handle's
      // own application and process, else the one named.
      let handle = args["handle"] as? String
      let pid =
        handle.flatMap(AccessibilityDriver.process(ofHandle:)) ?? args["pid"].flatMap(processId)
      let owner =
        handle.flatMap { AccessibilityDriver.handles.get($0)?.bundleId }
        ?? args["bundleId"] as? String
        ?? pid.flatMap { AccessibilityDriver.runningProcess($0)?.bundleId }
      // The reach is the verb's to check; here it only decides the lane.
      if let owner, channelModifiers(modifiers) != nil,
        (try? channel(for: owner, pid: pid, scope: .any)) != nil
      {
        return nil
      }
      do {
        _ = try AccessibilityDriver.keyStroke(key, modifiers: modifiers)
      } catch {
        return error.localizedDescription
      }
      return nil
    case "set_window_frame":
      if missing("handle") { return "The 'handle' argument is required." }
      return ["x", "y", "width", "height"].contains(where: { args[$0] is Double })
        ? nil : "Pass at least one of 'x', 'y', 'width' or 'height'."
    case "find_elements":
      if unnamed { return unnamedApplication }
      var matcher = matching(args)
      matcher.pressableOnly = args["pressableOnly"] as? Bool ?? false
      return matcher.isEmpty ? "Give at least one of id, role, name, value or pressableOnly." : nil
    case "wait_for":
      if unnamed { return unnamedApplication }
      if matching(args).isEmpty { return "Give at least one of id, role, name or value." }
      if let named = args["state"],
        (named as? String).flatMap(AccessibilityDriver.WaitState.init(rawValue:)) == nil
      {
        return "The 'state' argument is \"present\" or \"absent\"."
      }
      return nil
    case "launch":
      return args["bundleId"] is String || args["path"] is String
        ? nil : "Either 'bundleId' or 'path' is required."
    default:
      return nil
    }
  }

  /// The button a click names: left when absent, nil when present and not
  /// one this knows — a left click in place of the menu it asked for would act
  /// on the canvas.
  static func mouseButton(_ args: [String: Any]) -> AccessibilityDriver.MouseButton? {
    guard let named = args["button"] else { return .left }
    return (named as? String).flatMap(AccessibilityDriver.MouseButton.init(rawValue:))
  }

  /// How many clicks in a row: 1 when absent, nil when present and not a
  /// whole number from 1 to 3. A boolean bridges to a number, and true is not
  /// a count.
  static func clickCount(_ args: [String: Any]) -> Int? {
    guard let raw = args["count"] else { return 1 }
    guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
      !CFNumberIsFloatType(number), (1...3).contains(number.int64Value)
    else { return nil }
    return Int(number.int64Value)
  }

  /// A key's modifier names: none when absent, nil when present and not a
  /// list of names — dropping it would send the bare key in place of the
  /// shortcut.
  static func keyModifiers(_ args: [String: Any]) -> [String]? {
    guard let given = args["modifiers"] else { return [] }
    return given as? [String]
  }

  /// The modifiers as a channel names them, or nil when one of them has no
  /// channel name (fn has no menu meaning), which sends the key the old way.
  static func channelModifiers(_ modifiers: [String]) -> [String]? {
    let named = modifiers.compactMap { name -> String? in
      switch name.lowercased() {
      case "command", "cmd": "command"
      case "shift": "shift"
      case "option", "alt": "option"
      case "control", "ctrl": "control"
      default: nil
      }
    }
    return named.count == modifiers.count ? named : nil
  }

  /// Find the one element a step's `match` names, waiting up to its `waitMs`
  /// for it to appear. Several matches are a refusal unless `index` picks one:
  /// pressing the first of two "Delete" buttons is the wrong press half the
  /// time, and nothing would say so.
  private static func resolveMatch(
    _ step: [String: Any], scope: AccessibilityDriver.Scope
  ) throws -> String {
    let spec = step["match"] as? [String: Any] ?? [:]
    let step = try pinned(step, scope: scope)
    let bundleId = step["bundleId"] as? String ?? ""
    let waitMs = step["waitMs"] as? Int ?? matchWaitDefaultMs
    let outcome = try AccessibilityDriver.waitFor(
      bundleId: bundleId, pid: pinnedPid(step), windowIndex: spec["window"] as? Int,
      matcher: matching(spec),
      state: .present, timeout: Double(waitMs) / 1000, bounds: AccessibilityDriver.Bounds(),
      scope: scope, cancelled: { isCancelled }, matchIndex: step["index"] as? Int)
    let found = outcome.tree.elements
    guard outcome.satisfied, !found.isEmpty else {
      throw AccessibilityDriver.Failure.refused(
        outcome.cancelled
          ? "Called off while looking for \(InProcessRPC.jsonText(spec))."
          : "Nothing matched \(InProcessRPC.jsonText(spec)) within \(waitMs) ms"
            + (outcome.tree.stoppedBy.map { ", and the read was cut short by \($0)" } ?? "")
            + ".")
    }
    switch pickMatch(
      count: found.count, index: step["index"] as? Int, stoppedBy: outcome.tree.stoppedBy)
    {
    case .element(let picked):
      return found[picked].handle
    case .pastEnd:
      throw AccessibilityDriver.Failure.refused(
        "'index' \(step["index"] as? Int ?? 0) is past the \(found.count) elements that matched.")
    case .cutShort(let bound):
      throw AccessibilityDriver.Failure.refused(
        "One element matched \(InProcessRPC.jsonText(spec)), but the read was cut short by "
          + "\(bound) before it had seen the whole window, so others it never reached may match "
          + "too, and nothing was done. Narrow 'match' with 'window', or say this is the one "
          + "with 'index': 0.")
    case .ambiguous:
      let listed = found.prefix(10).map { element -> [String: Any] in
        var summary = element.json
        summary.removeValue(forKey: "rect")
        summary.removeValue(forKey: "depth")
        return summary
      }
      throw AccessibilityDriver.Failure.refused(
        "\(found.count) elements matched \(InProcessRPC.jsonText(spec)); narrow 'match' or pick "
          + "one with 'index'. The first of them: \(InProcessRPC.jsonText(["elements": listed])).")
    }
  }

  /// Which of a match's elements a step acts on, or why none.
  enum MatchPick: Equatable {
    case element(Int)
    case pastEnd
    case ambiguous
    /// One element matched, but the walk stopped at its node or time bound, so
    /// it is the only match SEEN, not the only one there.
    case cutShort(String)
  }

  /// The choice `resolveMatch` makes of `count` (at least one) matches.
  ///
  /// **A lone match is unique only on a whole read.** `waitFor` answers
  /// `present` on the first walk that finds anything, cut short or not, so one
  /// element from a walk that stopped at `nodes(…)` or `seconds(…)` may be the
  /// first of two "Delete" buttons. Acting on it would be the wrong press the
  /// ambiguity refusal exists to stop, with nothing to say so. The depth cap is
  /// not a truncation here, as it is not anywhere else (see `waitFor`). An
  /// explicit `index` still picks: the walk keeps tree order, so the element
  /// at an index of a cut-short walk is the one at that index of a whole one.
  static func pickMatch(count: Int, index: Int?, stoppedBy: String?) -> MatchPick {
    if let index { return index < count ? .element(index) : .pastEnd }
    guard count == 1 else { return .ambiguous }
    if let stoppedBy, !stoppedBy.hasPrefix("depth") { return .cutShort(stoppedBy) }
    return .element(0)
  }

  /// Sleeps `seconds` in short slices, answering false as soon as the call is
  /// called off, so a cancelled run does not sit out its wait before stopping.
  static func sleepUnlessCancelled(_ seconds: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while true {
      if isCancelled { return false }
      let left = deadline.timeIntervalSinceNow
      if left <= 0 { return true }
      Thread.sleep(forTimeInterval: min(cancelRecheck, left))
    }
  }
  static let cancelRecheck: TimeInterval = 0.05

  /// Check every step, then run them in order through `call`, stopping at the
  /// first failure.
  ///
  /// **Through `call`, not beside it.** Each step goes through the same write
  /// gate, the same argument checks and the same driver path as the tool it
  /// names, so a step cannot do anything its tool could not. The price is
  /// decoding the JSON each step just encoded, which is nothing next to an
  /// Accessibility round trip.
  ///
  /// **Validated before the first step runs**, because stopping at the first
  /// failure is only half a promise on its own: a missing argument in step 5
  /// would otherwise leave steps 1 to 4 done, which for a form is a form half
  /// filled in by the time the caller hears about it.
  ///
  /// **Called off between steps, not only inside a wait.** Esc raises the flag
  /// `cancellable` installs; the run reads it before every step, through a
  /// `wait` step's sleep, and again once a `match` is resolved, since the
  /// resolution may have waited seconds for its element. A run called off
  /// stops where it is and posts nothing more. `resolve` is a seam for the
  /// check script, which has no Accessibility grant to resolve with.
  static func run(
    _ args: [String: Any], id: Any?, surface: Surface, writesAllowed: Bool,
    scope: AccessibilityDriver.Scope,
    resolve: (([String: Any]) throws -> String)? = nil
  ) -> String {
    guard let steps = args["steps"] as? [[String: Any]], !steps.isEmpty else {
      return failure(
        id, "'steps' is required: a non-empty array of {\"tool\": <verb>, ...its arguments}.")
    }
    guard steps.count <= runStepCeiling else {
      return failure(
        id,
        "At most \(runStepCeiling) steps in one run, and this had \(steps.count). Split it, and "
          + "read the screen between the halves. Nothing was run.")
    }

    let schemas = tools(writesAllowed: writesAllowed, scope: scope)
      .reduce(into: [String: [String: Any]]()) { out, tool in
        if let name = tool["name"] as? String, let schema = tool["inputSchema"] as? [String: Any] {
          out[name] = schema
        }
      }
    for (index, step) in steps.enumerated() {
      let number = index + 1
      guard let tool = step["tool"] as? String else {
        return failure(id, "Step \(number) names no 'tool'. Nothing was run.")
      }
      guard runSteps.contains(tool) else {
        return failure(
          id,
          "Step \(number): '\(tool)' cannot be a step. A step is one of "
            + "\(runSteps.joined(separator: ", ")). Nothing was run.")
      }
      if tool == "wait" {
        guard let ms = step["ms"] as? Int, (0...runWaitCeilingMs).contains(ms) else {
          return failure(
            id,
            "Step \(number): wait takes 'ms', a whole number from 0 to \(runWaitCeilingMs). "
              + "Nothing was run.")
        }
        continue
      }
      guard let schema = schemas["apple_desktop_\(tool)"] else {
        return failure(
          id,
          "Step \(number): apple_desktop_\(tool) is not available, because driving is switched "
            + "off for this surface. Nothing was run.")
      }
      let matched = step["match"] != nil
      if matched {
        guard matchSteps.contains(tool) else {
          return failure(
            id,
            "Step \(number) (\(tool)) cannot take 'match'; only a step that takes a 'handle' can: "
              + "\(matchSteps.sorted().joined(separator: ", ")). Nothing was run.")
        }
        guard let spec = step["match"] as? [String: Any], !matching(spec).isEmpty else {
          return failure(
            id,
            "Step \(number) (\(tool)): 'match' is an object with at least one of id, role, name "
              + "or value. Nothing was run.")
        }
        guard step["bundleId"] is String || step["pid"] != nil else {
          return failure(
            id,
            "Step \(number) (\(tool)): 'match' needs 'bundleId' or 'pid', the application to look "
              + "in. Nothing was run.")
        }
        if let pid = step["pid"], processId(pid) == nil {
          return failure(id, "Step \(number) (\(tool)): \(pidShape) Nothing was run.")
        }
        if let waitMs = step["waitMs"],
          !((waitMs as? Int).map { (0...matchWaitCeilingMs).contains($0) } ?? false)
        {
          return failure(
            id,
            "Step \(number) (\(tool)): 'waitMs' is a whole number from 0 to \(matchWaitCeilingMs). "
              + "Nothing was run.")
        }
        if let index = step["index"], !((index as? Int).map { $0 >= 0 } ?? false) {
          return failure(
            id,
            "Step \(number) (\(tool)): 'index' is a whole number from 0. Nothing was run.")
        }
      }
      let missing = (schema["required"] as? [String] ?? [])
        .filter { step[$0] == nil && !(matched && $0 == "handle") }
      guard missing.isEmpty else {
        return failure(
          id,
          "Step \(number) (\(tool)) is missing \(missing.map { "'\($0)'" }.joined(separator: " and ")). "
            + "Nothing was run.")
      }
      // The schema cannot say "one of the two", so launch says it here.
      if tool == "launch", step["bundleId"] == nil, step["path"] == nil {
        return failure(
          id, "Step \(number) (launch) is missing 'bundleId' or 'path'. Nothing was run.")
      }
      if tool == "wait_for", matching(step).isEmpty {
        return failure(
          id,
          "Step \(number) (wait_for) needs at least one of id, role, name or value. Nothing was "
            + "run.")
      }
      if tool == "hover", !matched, step["handle"] == nil, step["x"] == nil || step["y"] == nil {
        return failure(
          id, "Step \(number) (hover) needs 'handle', or both 'x' and 'y'. Nothing was run.")
      }
      if tool == "drag" {
        let ends = [step["from"], step["to"]].map { $0 as? [String: Any] ?? [:] }
        guard
          ends.allSatisfy({ $0["handle"] is String || ($0["x"] is Double && $0["y"] is Double) })
        else {
          return failure(
            id,
            "Step \(number) (drag) needs 'from' and 'to', each {\"handle\"} or {\"x\", \"y\"}. "
              + "Nothing was run.")
        }
      }
      // Then everything else the tool itself would refuse, by the check it
      // makes. A step that names its element by `match` is given its handle
      // when it runs, so a placeholder stands in for it here, one no handle
      // can be, so it reaches nothing.
      var probe = step
      if matched { probe["handle"] = "(match)" }
      if let problem = argumentProblem(tool, probe) {
        return failure(id, "Step \(number) (\(tool)): \(problem) Nothing was run.")
      }
    }

    let started = Date()
    var results: [[String: Any]] = []
    for (index, step) in steps.enumerated() {
      let number = index + 1
      let tool = step["tool"] as? String ?? ""
      func stopped(_ error: String) -> String {
        failure(
          id,
          body: [
            "completed": index, "total": steps.count, "results": results,
            "failed": [
              "step": number, "tool": tool, "error": jsonObject(error).map { $0 as Any } ?? error,
            ],
            "note":
              "Stopped at step \(number), so the steps after it did not run. The steps before it "
              + "did, so read the screen before retrying rather than running the whole sequence "
              + "again.",
          ])
      }
      if isCancelled {
        return stopped("Called off before step \(number) ran.")
      }
      if tool == "wait" {
        let ms = step["ms"] as? Int ?? 0
        guard sleepUnlessCancelled(Double(ms) / 1000) else {
          return stopped("Called off during step \(number)'s wait.")
        }
        results.append(["step": number, "tool": tool, "waitedMs": ms])
        continue
      }
      var arguments = step
      arguments.removeValue(forKey: "tool")
      var resolved: String?
      if step["match"] != nil {
        do {
          resolved = try resolve.map { try $0(step) } ?? resolveMatch(step, scope: scope)
        } catch {
          return stopped(error.localizedDescription)
        }
        guard !isCancelled else {
          return stopped(
            "Called off once step \(number) had found its element, before it acted on it.")
        }
        arguments["handle"] = resolved
        for key in ["match", "waitMs", "index"] { arguments.removeValue(forKey: key) }
      }
      let reply = call(
        "apple_desktop_\(tool)", args: arguments, id: nil, surface: surface,
        writesAllowed: writesAllowed, scope: scope)
      let (text, isError) = toolText(reply)
      guard !isError else { return stopped(text) }
      var result: [String: Any] = [
        "step": number, "tool": tool, "result": jsonObject(text) ?? text,
      ]
      if let resolved { result["resolved"] = resolved }
      results.append(result)
    }

    var body: [String: Any] = [
      "completed": steps.count, "total": steps.count, "results": results,
      "seconds": (Date().timeIntervalSince(started) * 100).rounded() / 100,
    ]
    if args["releaseAfter"] as? Bool == true {
      body["release"] = DrivingSession.answer(DrivingSession.release(.agent))
    }
    return ok(id, body)
  }

  /// The text of a tool result and whether it was a failure.
  private static func toolText(_ reply: String) -> (String, Bool) {
    guard let message = jsonObject(reply), let result = message["result"] as? [String: Any]
    else {
      let error = (jsonObject(reply)?["error"] as? [String: Any])?["message"] as? String
      return (error ?? "The step returned nothing readable.", true)
    }
    let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
    return (text, result["isError"] as? Bool ?? false)
  }

  /// A title path, or nil when it is not an array of non-empty strings.
  private static func menuPath(_ raw: Any) -> [String]? {
    guard let titles = raw as? [String], !titles.contains(where: \.isEmpty) else { return nil }
    return titles
  }

  private static func jsonObject(_ text: String) -> [String: Any]? {
    text.data(using: .utf8).flatMap {
      try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
    }
  }

  // ─── the application a session verb is meant for ───────────────────────────

  /// Which application `type` or `key` is meant for, or nil when the caller
  /// named none — in which case the event goes to the frontmost application,
  /// and only if this surface's scope admits it. That check is in
  /// `AccessibilityDriver.announceSessionInput`, under every session verb,
  /// rather than here where a verb could be added without it.
  ///
  /// A handle wins over a bundle id, as in `hover`: the store knows which
  /// application the handle came from, and a caller can be wrong. A stale or
  /// out-of-scope handle is a refusal here, before anything is posted, rather
  /// than a reason to fall back on the bundle id and type anyway.
  ///
  /// The process comes with it: a handle's is the one its element belongs to,
  /// else the `pid` the caller named, if any.
  private static func sessionTarget(
    _ args: [String: Any], scope: AccessibilityDriver.Scope
  ) throws -> (bundleId: String, pid: pid_t?)? {
    if let handle = args["handle"] as? String {
      let owner = try AccessibilityDriver.ownerProcess(of: handle, scope: scope)
      try requireHandleAgrees(handlePid: owner.pid, pid: pinnedPid(args))
      return (owner.bundleId, owner.pid)
    }
    return (args["bundleId"] as? String).map { ($0, pinnedPid(args)) }
  }

  /// The application a `click` or `hover` at a point is meant for, brought
  /// forward when named, and refused unless the point is on one of its windows.
  ///
  /// Unlike a keystroke, a point event does not go to the frontmost
  /// application: it goes to whichever window is under the point. So neither
  /// half of the scope check is enough alone. Naming Mail and clicking where
  /// Terminal sits clicked Terminal, and so did naming nothing while Mail was
  /// in front. With no `bundleId` the frontmost application stands in, under
  /// the same scope refusal `type` and `key` get.
  private static func pointOwner(
    _ args: [String: Any], at point: CGPoint, verb: String, scope: AccessibilityDriver.Scope
  ) throws -> String {
    let owner: String
    if let named = args["bundleId"] as? String {
      try bringForward(named, verb: verb, scope: scope)
      owner = named
    } else {
      owner = try AccessibilityDriver.frontmostInReach(scope)
    }
    try requireOnWindow(of: owner, at: point, verb: verb)
    return owner
  }

  /// A verb's point, its `from` or its `to` past where any display can be, or nil.
  ///
  /// Every refusal further on prints the point as whole numbers, and `Int` traps on
  /// a double it cannot hold: `x: 1e300` in one call took the whole app with it.
  private static func pointPastAnyDisplay(_ args: [String: Any]) -> String? {
    let ends = [args, args["from"] as? [String: Any], args["to"] as? [String: Any]]
    for spec in ends.compactMap({ $0 }) {
      for key in ["x", "y"] {
        guard let value = spec[key] as? Double, !(abs(value) <= AppChannel.maxCoordinate) else {
          continue
        }
        return
          "'\(key)' is \(value), which is past any display: points are screen points within "
          + "±\(Int(AppChannel.maxCoordinate))."
      }
    }
    return nil
  }

  /// Polled rather than read once, because the window list trails the focus.
  /// `bringForward` returns when Accessibility reports the application focused,
  /// and the window server can still be stacking the old one on top for a
  /// beat: measured 2026-10-12 raising Calque from behind VS Code, focus moved
  /// at 130 ms and the window at the point at 156 ms. A click made in that gap
  /// was refused as "not on a window of" an application whose window filled
  /// the screen. A point that is really covered is refused half a second later.
  private static func requireOnWindow(of owner: String, at point: CGPoint, verb: String) throws {
    let started = Date()
    var onWindow = AccessibilityDriver.pointOnWindow(of: owner, at: point)
    while !onWindow, Date().timeIntervalSince(started) < 0.5 {
      usleep(20_000)
      onWindow = AccessibilityDriver.pointOnWindow(of: owner, at: point)
    }
    guard onWindow else {
      throw AccessibilityDriver.Failure.refused(
        "(\(Int(point.x)), \(Int(point.y))) is not on a window of \(owner), so nothing was posted "
          + "— the \(verb) would have landed in whatever is on top there. Read the window's frame "
          + "again, or prefer 'handle' with apple_desktop_press or hover.")
    }
  }

  /// One end of a drag: a handle's live centre and the application the store
  /// says it came from, or a point with whatever 'bundleId' came with it. Nil
  /// when it is neither, which the caller refuses as a malformed argument.
  ///
  /// With the process too: a handle's own, or the end's `pid`, which names its
  /// application as a verb's does.
  private static func dragEnd(
    _ spec: [String: Any], scope: AccessibilityDriver.Scope
  ) throws -> (point: CGPoint, owner: String?, pid: pid_t?)? {
    if let handle = spec["handle"] as? String {
      let live = try AccessibilityDriver.hoverPoint(handle: handle, scope: scope)
      try requireHandleAgrees(
        handlePid: live.pid, pid: try pinnedPid(pinned(spec, scope: scope)))
      return (live.point, live.bundleId, live.pid)
    }
    guard let x = spec["x"] as? Double, let y = spec["y"] as? Double else { return nil }
    let end = try pinned(spec, scope: scope)
    return (CGPoint(x: x, y: y), end["bundleId"] as? String, pinnedPid(end))
  }

  /// Bring `owner` to the front and WAIT for it, refusing when it did not come.
  ///
  /// The rule `SimulatorServer.front` enforces for its one application, for the
  /// same measured reason: a click, a keystroke and a pointer sweep are posted to
  /// the session, and the session delivers them to whatever is in front. An agent
  /// driving the application it just opened cannot see that the person at the
  /// keyboard has since switched to their editor — so the event landed there,
  /// and the driving notice, reading the frontmost application, honestly said so.
  private static func bringForward(
    _ owner: String, verb: String, scope: AccessibilityDriver.Scope
  ) throws {
    guard try AccessibilityDriver.activateAndWait(bundleId: owner, scope: scope) else {
      throw AccessibilityDriver.Failure.refused(
        "\(owner) did not come to the front, so nothing was posted — the \(verb) would have "
          + "landed in whatever is frontmost, which is someone else's window.")
    }
  }

  // ─── one copy of an application, by pid ────────────────────────────────────

  /// The verbs that take `bundleId`, and so `pid`. Not `launch`, whose bundle
  /// id names what to start, which has no process yet.
  static let pinnedVerbs: Set<String> = [
    "list_windows", "ui_tree", "find_elements", "wait_for", "menu", "press_menu", "click",
    "hover", "drag", "scroll", "type", "key", "activate",
  ]

  static let unnamedApplication = "Either 'bundleId' or 'pid' is required."
  static let pidShape =
    "'pid' is a process id, a whole number above 0, from apple_desktop_list_apps."

  /// A pid from a JSON number: whole, above 0 and no boolean, which a number
  /// bridges from.
  static func processId(_ raw: Any) -> pid_t? {
    guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
      !CFNumberIsFloatType(number), number.int64Value > 0, number.int64Value <= Int64(Int32.max)
    else { return nil }
    return pid_t(number.int64Value)
  }

  /// The `pid` of arguments `pinned` has checked.
  static func pinnedPid(_ args: [String: Any]) -> pid_t? {
    args["pid"].flatMap(processId)
  }

  /// A running process as `pinned` sees it.
  struct Process {
    let bundleId: String?
    let name: String
  }

  /// `args` with `bundleId` filled from the process `pid` names, or the reason
  /// nothing can be done.
  ///
  /// The pid decides which copy; the bundle id it runs is what the reach is
  /// checked against, as it always was. Given both, they must agree: a caller
  /// that named Maquette and the pid of Safari is mistaken about one of them,
  /// and acting on either would act on what it did not mean.
  ///
  /// **Out of reach, a pid says nothing about what runs as it.** The reach is
  /// checked here, before any refusal names the process: otherwise an agent
  /// scoped to the brokered applications, or lent one, could walk the pids and
  /// read every running application's bundle id off the refusals, which
  /// `list_apps` withholds on purpose. So a pid out of reach, one with no
  /// bundle id to check the reach against, and one nothing runs as are refused
  /// in the same words.
  static func pinned(
    _ args: [String: Any], scope: AccessibilityDriver.Scope,
    lookup: (pid_t) -> Process? = { pid in
      AccessibilityDriver.runningProcess(pid).map { Process(bundleId: $0.bundleId, name: $0.name) }
    }
  ) throws -> [String: Any] {
    guard let raw = args["pid"] else { return args }
    guard let pid = processId(raw) else { throw AccessibilityDriver.Failure.refused(pidShape) }
    guard let bundleId = lookup(pid)?.bundleId, scope.admits(bundleId) else {
      throw AccessibilityDriver.Failure.refused(
        "No application in reach is running as pid \(pid), so nothing was done. "
          + "apple_desktop_list_apps lists those that are, each with its pid.")
    }
    if let named = args["bundleId"] as? String, named != bundleId {
      throw AccessibilityDriver.Failure.refused(
        "pid \(pid) is \(bundleId), not \(named), so nothing was done.")
    }
    var out = args
    out["bundleId"] = bundleId
    out["pid"] = Int(pid)
    return out
  }

  /// Refuses input posted to the session for one copy of an application while
  /// another copy runs.
  ///
  /// The session delivers a click or a key to whatever is in front, and the
  /// front checks this surface makes read a bundle id, which both copies
  /// share. So the other copy, in front, would take input meant for the one
  /// named and pass every check. A channel has no such hole: the app it
  /// reaches is the process that opened it. Without a pid there is nothing to
  /// add here: the lookup by bundle id refuses several copies itself.
  private static func requireOneCopy(_ owner: String, pid: pid_t?, verb: String) throws {
    guard pid != nil else { return }
    let count = AccessibilityDriver.copies(of: owner).count
    guard count > 1 else { return }
    throw AccessibilityDriver.Failure.refused(
      "\(count) copies of \(owner) are running, and a \(verb) posted to the session lands in "
        + "whichever of them is in front, so nothing was posted. A copy launched here with a "
        + "driving channel is driven by its pid alone: start one with apple_desktop_launch, "
        + "'path' and channel: true. Or ask the person to quit the other copy.")
  }

  /// Refuses a `pid` given beside a `handle` that belongs to another process.
  ///
  /// The handle decides, since the store knows which copy it was read from;
  /// a pid that says otherwise means the caller is wrong about one of them,
  /// and acting on the handle would act on the copy it did not mean. As a
  /// `bundleId` that disagrees with a `pid` is refused. A handle whose process
  /// cannot be read is left to decide alone.
  private static func requireHandleAgrees(handlePid: pid_t?, pid: pid_t?) throws {
    guard let handlePid, let pid, handlePid != pid else { return }
    throw AccessibilityDriver.Failure.refused(
      "The handle belongs to pid \(handlePid), not pid \(pid), so nothing was done. A handle "
        + "reaches the copy it was read from: leave 'pid' out, or read that copy's handle.")
  }

  // ─── a channel into one of our own Debug builds ────────────────────────────

  /// The `SupportKitDriving` channel `owner`'s process opened, if it is a Debug
  /// build of one of our apps launched with one (`apple_desktop_launch` with
  /// `channel: true`). Nil for every other application, which is driven as
  /// before, and for one out of reach, whose refusal is the verb's.
  ///
  /// `pid` is the copy; without one, several copies running is a refusal
  /// rather than the first copy's channel.
  private static func channel(
    for owner: String?, pid: pid_t?, scope: AccessibilityDriver.Scope
  ) throws -> AppChannel? {
    guard let owner, scope.admits(owner) else { return nil }
    return try AppChannel.find(bundleId: owner, pid: pid)
  }

  /// What a drag asks beyond the left button: the middle one, modifiers held,
  /// pacing. Each goes only through a channel.
  private static func dragOptions(_ args: [String: Any]) -> (
    middle: Bool, modifiers: [String], paced: Bool
  ) {
    (
      args["button"] as? String == "middle",
      keyModifiers(args).flatMap(channelModifiers) ?? [],
      args["paced"] as? Bool == true
    )
  }

  /// The refusal for arguments only a channel honours, to an application
  /// without one. Refused rather than dropped: a left drag in place of the
  /// middle one, or a hover that never moves, is something else done without
  /// a word.
  private static func channelOnlyRefusal(_ arguments: [String], verb: String, owner: String?)
    -> AccessibilityDriver.Failure
  {
    let named = arguments.joined(separator: " and ")
    let whose = owner.map { "\($0) has none" } ?? "no application was named"
    return .refused(
      "A \(verb)'s \(named) \(arguments.count == 1 ? "goes" : "go") only through a driving "
        + "channel, and \(whose), so nothing was posted. Start a Debug build of it with "
        + "apple_desktop_launch and channel: true, or leave \(arguments.count == 1 ? "it" : "them") "
        + "out.")
  }

  /// What `type` and `key` say of a field in a window its application does
  /// not draw, found by the window list, or by the channel answering that the
  /// app has no window of its own on screen.
  static let foreignWindowFound =
    "The field is in a window its application does not draw, an open or save panel,"
  static let noWindowFound =
    "The application's driving channel has no window of its own on screen: the field is in one "
    + "it does not draw, an open or save panel,"

  /// Whether a channel refused a key or text because the app has no window of
  /// its own on screen: swift-support-kit's "this app has no visible window to
  /// type into".
  static func hasNoWindowOfItsOwn(_ error: Error) -> Bool {
    error.localizedDescription.contains("no visible window to type into")
  }

  /// The action a key stands for in a field no key can be sent to, one in a
  /// window another process draws: return confirms, escape cancels. Nil for
  /// any other key and for one held with a modifier, which is refused.
  static func foreignKeyAction(key: String, modifiers: [String]) -> String? {
    guard modifiers.isEmpty else { return nil }
    switch key.lowercased() {
    case "return", "enter": return "AXConfirm"
    case "escape", "esc": return "AXCancel"
    default: return nil
    }
  }

  /// Why a launch with `channel: true` found no channel for `pid`. The first
  /// version said "no SupportKitDriving" for all three, and two of them are
  /// something else (review N2, N6).
  ///
  /// The container is blamed only for a copy that is sandboxed, or may be:
  /// an unsandboxed Debug build beside an installed sandboxed copy finds that
  /// copy's container refused, and its own channel would never be there.
  static func noChannelReason(
    bundleId: String, pid: pid_t?, confirmed: Bool, container: AppChannel.ContainerAccess,
    sandboxed: Bool?
  ) -> String {
    if !confirmed {
      return
        "Cupertino could not confirm that \(pid.map { "pid \($0)" } ?? "the copy it found") is "
        + "the process this launch started, so its driving channel is not believed: only the "
        + "very process a launch is known to have started is driven through one."
    }
    if container == .refused, sandboxed != false {
      return
        "\(bundleId) is sandboxed, so its driving channel is in its container "
        + "(~/Library/Containers/\(bundleId)/Data/tmp), which macOS lets Cupertino read only with "
        + "Full Disk Access. Grant Cupertino Full Disk Access in System Settings › Privacy & "
        + "Security, then launch it again with channel: true."
    }
    return
      "No driving channel opened. Only a Debug build that links SupportKitDriving and calls "
      + "Driving.startIfRequested() at launch has one."
  }

  /// One verb through the channel. Admitted as background, so no countdown:
  /// the app delivers it to its own windows, so it reaches neither the
  /// person's keyboard nor their cursor. The scope still applies, and the app
  /// hit-tests its own windows, which is why no point is checked here.
  private static func throughChannel(
    _ channel: AppChannel, owner: String, _ command: [String: Any],
    scope: AccessibilityDriver.Scope, timeout: TimeInterval = AppChannel.ackTimeout
  ) throws -> [String: Any] {
    guard scope.admits(owner) else { throw AccessibilityDriver.Failure.outOfScope(owner) }
    // What the channel would refuse, refused before the session is admitted:
    // a refused verb puts no card on screen and no countdown in front of
    // anybody.
    try channel.check(command)
    // Background only while the app is behind the person's: in front, the
    // command lands where they are typing, so it gets the countdown.
    // By process: the copy behind the person's own copy of the same app is
    // behind, though the two share a bundle id.
    // Behind, it also leaves the person's input alone, so the card says they
    // can keep working (`DrivingPolicy.Tier`). A verb whose app has no channel
    // never comes here: it takes the session lane, and the card goes orange.
    let behind = DrivingPolicy.isBackground(
      target: channel.pid, frontmost: AccessibilityDriver.frontmostPid())
    let alone = DrivingPolicy.leavesInputAlone(.channel, behind: behind)
    try DrivingSession.admit(
      owner, pid: channel.pid, background: behind, leavesInputAlone: alone)
    DriveActivity.record(owner, leavesInputAlone: alone)
    return try channel.send(command, timeout: timeout)
  }

  /// A hover takes as long as it sweeps, so its ack is waited on for that long
  /// beyond the usual window.
  ///
  /// `from` starts the sweep there, so each move carries its movement.
  private static func hoverThroughChannel(
    _ channel: AppChannel, owner: String, at point: CGPoint, from: CGPoint?, durationMs: Int,
    id: Any?, scope: AccessibilityDriver.Scope
  ) throws -> String {
    var command: [String: Any] = [
      "verb": "hover", "x": point.x, "y": point.y, "durationMs": durationMs,
    ]
    if let from { command["from"] = [from.x, from.y] }
    let ack = try throughChannel(
      channel, owner: owner, command, scope: scope,
      timeout: AppChannel.ackTimeout + Double(durationMs) / 1000)
    var hovered = channelFields(ack, channel)
    hovered["hovered"] = [point.x, point.y]
    if let from { hovered["from"] = [from.x, from.y] }
    hovered["durationMs"] = durationMs
    return ok(id, hovered)
  }

  /// What a channel verb answers beyond the verb's own fields: the copy it
  /// reached, and the ack's own words. `note` is passed on as the app wrote
  /// it, which is where it says that an event lost its movement or its middle
  /// button.
  private static func channelFields(_ ack: [String: Any], _ channel: AppChannel)
    -> [String: Any]
  {
    var fields: [String: Any] = ["lane": "channel", "pid": Int(channel.pid)]
    for key in ["hit", "identifier", "responder", "note"] {
      if let value = ack[key] as? String, !value.isEmpty { fields[key] = value }
    }
    // The process ended before it answered: `AppChannel.send`.
    if ack["kind"] as? String == "quit" { fields["quit"] = true }
    return fields
  }

  // ─── diagnostics ───────────────────────────────────────────────────────────

  /// Measures the capability rather than asking about it.
  ///
  /// `AXIsProcessTrusted()` is a CLAIM about an identity; reading a real window
  /// is the thing the surface does. They are allowed to disagree, and the
  /// disagreement is the diagnosis — Permissions.swift:449 records a day lost to
  /// a green row over a blind read, caused by four duplicate TCC entries under
  /// one bundle identifier.
  private static func diagnostics(
    surface: Surface, writesAllowed: Bool, scope: AccessibilityDriver.Scope
  ) -> [String: Any] {
    let trusted = AccessibilityDriver.isTrusted()
    let apps = AccessibilityDriver.runningApps(scope: scope)

    var probe = "not attempted"
    if trusted, let first = apps.first(where: { $0.bundleId != Bundle.main.bundleIdentifier }) {
      do {
        let windows = try AccessibilityDriver.windows(
          bundleId: first.bundleId, scope: scope)
        probe = "read \(windows.count) window(s) from \(first.name)"
      } catch {
        probe = "FAILED against \(first.name): \(error.localizedDescription)"
      }
    }

    return [
      "accessibility": trusted ? "granted" : "not granted",
      // What the menu bar is showing right now. Reported because it is the one
      // state in this app that asks something OF the user — a synthetic
      // keystroke goes wherever the focus is — and a caller that can read it can
      // also tell a person why their typing went somewhere unexpected.
      "driving": DrivingSession.diagnostics().map { $0 as Any }
        ?? (DriveActivity.current() ?? "nothing"),
      "windowRead": probe,
      "runningApps": apps.count,
      "writes": writesAllowed ? "enabled" : "disabled — the driving tools are not registered",
      "reach": {
        switch scope {
        case .any: return "any running application"
        case .brokered:
          return
            "\(scope.described) — switch on \"Reach any application\" for Desktop to widen it"
        case .only:
          return "\(scope.described) — this driver was lent for that application alone"
        }
      }() as String,
      // The RUNNING bundle id, never a literal. A Debug build is
      // io.mgcrea.cupertino.debug and holds a TCC identity of its own, so a
      // hardcoded release identifier sends someone to reset a grant that is not
      // the one failing — which is the same class of mistake as granting again
      // on top, and this note exists to prevent exactly that.
      "note":
        "A granted flag over a failed window read means duplicate Accessibility entries for one "
        + "bundle id. Run `tccutil reset Accessibility \(Bundle.main.bundleIdentifier ?? "io.mgcrea.cupertino")` "
        + "and grant it once from the running copy — never add another grant on top.",
    ]
  }

  // ─── instructions ──────────────────────────────────────────────────────────

  /// What a client loads on connect, which the guide never is: a resource is
  /// pull-only, so a caller who never names it drives without reading it. The
  /// session is the one thing about this surface that changes a caller's first
  /// move — a call that waits, a refusal that means "ask, do not retry", a tool
  /// to call at the end — so it is said here. Kept short, because every client
  /// pays for it on every connect.
  private static func instructions(_ writesAllowed: Bool) -> String {
    guard writesAllowed else {
      return """
        Reading macOS applications' interfaces through the Accessibility API. Address controls by
        the handles `apple_desktop_ui_tree` and `apple_desktop_find_elements` return.

        Writes are off, so this surface can only look: the driving tools are not registered at
        all. Fuller notes: `cupertino://desktop/guide`.
        """
    }
    return """
      Reading and driving macOS applications through the Accessibility API. Prefer
      `apple_desktop_press` with a handle from `ui_tree` or `find_elements` over clicking a point,
      and `apple_desktop_press_menu` over clicking the menu bar. Neither brings the application
      forward; click, hover, drag and key do, and so does type unless it is given the field's
      `handle`, which types into that field where it is.
      `apple_desktop_launch` starts an application that is not running, behind the one in front.

      Driving is a session the person at the keyboard can see. The first driving call while they
      are using the Mac may wait a few seconds while Cupertino warns or asks them, unless it goes
      through a driving channel or Accessibility into an application behind theirs. If it comes
      back saying they cancelled or said no, nothing happened: ask them in the conversation, do
      not retry. They can also stop a session part way through; a call refused because they
      stopped it means the same. Send a burst as one `apple_desktop_run`. When you are done, call
      `apple_desktop_release` (or pass `releaseAfter` to `run`). It brings back the app they were
      in, and until then they cannot tell whether you have finished.

      Fuller notes: `cupertino://desktop/guide`.
      """
  }

  // ─── resources ─────────────────────────────────────────────────────────────

  private static func resources() -> [[String: Any]] {
    [
      [
        "uri": "cupertino://desktop/guide",
        "name": "Driving macOS applications",
        "description": "How to address a control, and what the bounds mean.",
        "mimeType": "text/markdown",
      ]
    ]
  }

  private static func readResource(
    _ uri: String, id: Any?, surface: Surface, writesAllowed: Bool,
    scope: AccessibilityDriver.Scope
  ) -> String {
    guard uri == "cupertino://desktop/guide" else {
      return error(id, code: -32602, message: "unknown resource '\(uri)'")
    }
    // Simulator.app is a brokered application now — `simulator` in surfaces.json
    // — so this is reachable under every scope, and the paragraph is no longer
    // gated on the reach. What it says has changed too: the arithmetic it used
    // to ask the model to do by hand is what the simulator surface does.
    //
    // The blank lines belong to the paragraph rather than to the guide around it.
    let simulator = """

      ## An iOS Simulator is a window too

      Simulator.app bridges the simulated device's accessibility tree into this one, so an
      iOS app's own controls are readable and pressable here — no WebDriverAgent and no
      runner process. Frames here are Mac-screen absolute; the `simulator` surface reads the
      same tree in iOS points, with the window scale measured, and is the one to prefer for
      a device. It reaches less than WebDriverAgent does — a tab bar can arrive as an empty
      container — so it is a second opinion and a no-setup lane, not a replacement.

      """
    let text = """
      # Driving macOS applications

      This surface reads and drives any running application's interface through the
      Accessibility API — natively, not through AppleScript or System Events.

      ## Address a control, do not click a coordinate

      `apple_desktop_ui_tree` returns elements carrying a `handle`, an `id`
      (the developer-set AXIdentifier), a `name` and a `point`. Reach for them in that
      order. An identifier is unlocalised and survives a layout change; a point does
      not survive either, and on a non-English Mac a name may not survive at all.

      A text too long for one answer is cut there and carries its `valueLength`:
      `apple_desktop_get_attribute` with `AXValue` reads it whole.

      Do not filter by role to find something clickable. In Catalyst apps controls report
      themselves as AXGenericElement, AXStaticText and AXImage more often than AXButton —
      a role filter misses about 80% of what can be pressed in Maps, Messages and
      Calendar. In AppKit and SwiftUI apps it misses a fifth, and that fifth is the
      clickable heading or row you could not have guessed. The tree already marks
      `pressable`, which is the answer to "what has an AXPress".

      A list row — a sidebar entry, a table or outline row — often has no AXPress, and its
      name sits on a label inside it. The tree marks such a row `selectable`; choose it
      with `apple_desktop_select`, passing the row or the label `find_elements` found by
      name. It is what clicking the row does, without the click.

      ## The tree is bounded on purpose

      A content-heavy window can hold ten thousand elements, and cost per element varies
      two hundredfold between applications, so the default walk stops at 12 deep, 4000
      elements or 5 seconds. The answer names which bound stopped it in `stoppedBy`.
      Reach further with `apple_desktop_expand` on a handle rather than by raising the
      bounds — that is what it is for.

      A container that lists no children but draws some (a UIKit tab bar seen through the
      Simulator) is swept by hit-testing its frame, and the children found that way are
      walked as its own. `recovered` counts them when it happened; they are what is on
      screen, so a scrolled-away sibling is not among them.

      ## A popover is its own window

      Omitting `window` walks every one of them, which is usually what you want.
      Asking for window 0 is how a search for a control that lives in a popover finds
      nothing at all.

      ## The menu bar is not a window

      `ui_tree` and `find_elements` walk windows, so they never see the menu bar. Read a
      menu with `apple_desktop_menu` (`["View"]`) and choose an item with
      `apple_desktop_press_menu` (`["View", "Show Sidebar"]`). Both work on an application in
      the background, with no menu opened and nothing brought forward.

      A disabled item is refused, because pressing it would report success and do nothing.
      SwiftUI applications keep their menus current in the background. AppKit applications
      validate theirs against the key window, so many items read disabled until the
      application is in front: `apple_desktop_activate` it, then read the menu again.

      ## A context menu is a right-click away

      An element the tree marks `showsMenu` opens its context menu with
      `apple_desktop_show_menu`, without moving the pointer or bringing anything forward. A
      view that is not an element at all — a drawing canvas, a map — has nothing to ask, so
      right-click its point instead: `apple_desktop_click` with `button: "right"`.

      Either way, while the menu is open `ui_tree` and `find_elements` list its items first and
      say `openMenus`. Press one to choose it. A separator is an item with no name. To close the
      menu without choosing, `apple_desktop_key` escape with the `bundleId`.

      ## Seeing what you did

      This surface reads structure, never pixels. To look at a window, use
      `apple_screen_capture_surface` on the `screen` surface: it captures a window even when
      it is covered, without raising or focusing anything. Avoid `screencapture` and other
      shell tools, which see only what is in front, so every look takes the focus from the
      person at the keyboard.
      \(simulator)
      ## Name the application you are typing into

      `apple_desktop_click`, `apple_desktop_type` and `apple_desktop_key` post into the
      session, and the session delivers them to whatever is in front — which is not
      necessarily the application you opened a moment ago, because somebody may be using
      this Mac. Pass `bundleId` (or, for type and key, the `handle` of the field you
      focused) and that application is brought to the front first; if it does not come,
      nothing is posted and the call says so. Leave it out and the event goes to whatever
      is frontmost, and is refused when that is out of this surface's reach. A click or a
      hover at a point is also refused unless the point is on a window of that application.

      **`apple_desktop_type` with a `handle` does not bring anything forward.** It types into
      that field where it is, behind the person's application, and reads it back
      (`lane: background`). So the application you typed into is NOT in front afterwards:
      name it again (`bundleId`) on the `key` that follows, a Return to submit, say, or the
      key goes to the person's application. Only a field that cannot be read back, a password
      field, one that took nothing, or one in the application already in front, comes forward
      as before (`lane: foreground`).

      ## Our own Debug builds

      `apple_desktop_launch` with `channel: true` opens a driving channel in a Debug build that
      links swift-support-kit's SupportKitDriving. Click, drag, hover, key and type with its
      `bundleId` then reach its own windows without it coming forward, shortcuts and covered
      windows included (`lane: channel`). Only a process Cupertino launched that way has one:
      after the app or Cupertino restarts, launch it again with `channel: true`.

      Through a channel, and only there: `apple_desktop_scroll` scrolls the view under a point
      (`units` line or pixel); a drag takes `button: "middle"`, `modifiers` held throughout and
      `paced`, which is how a canvas or a 3D view orbits and pans; a hover takes `from`, so its
      moves carry their movement. The answer's `note` is the app's own word, for instance that
      an event lost its movement. An app built against swift-support-kit before 1.25.0 would
      ignore them, so they are refused for it.

      ## Two copies of one application

      A Debug build in a worktree shares its bundle id with the one from the main checkout.
      Launch it by `path` with `channel: true` beside the other: the answer carries its `pid`.
      Every verb that takes `bundleId` takes `pid` too, and with several copies running a
      `bundleId` alone is refused, listing each copy's pid and path (`apple_desktop_list_apps`
      lists them too). A handle always reaches the copy it was read from. Input posted to the
      session cannot tell two copies apart, so drive a second copy through its channel.

      ## Dragging

      `apple_desktop_drag` presses the left button at `from`, walks the pointer to `to` and
      releases it. Each end is `{"handle"}` or `{"x", "y"}`, and a handle's point is re-read at
      call time. Both ends must be on the application's windows; a drop onto another application
      names it in `to.bundleId`, and it has to be within reach like any other target. On a canvas
      a drag is an edit: read the result before the next one, the way you would after a press.

      ## Driving is a session the person can see

      The first driving call while somebody is using this Mac does not act straight away.
      Cupertino warns them first, with a countdown they can cancel or a question they answer,
      whichever they chose, and the call waits for it: a few seconds for a countdown. If it
      comes back saying they cancelled or said no, nothing was posted. Stop and ask them in
      the conversation rather than retrying; Cupertino will not ask them again for
      \(Int(DrivingPolicy.declineCooldown)) s anyway.

      The person can also stop a session at any point, from the notice or the menu bar. The next
      call is then refused saying they stopped it, and a `type` or `hover` under way is cut short.
      What you did before the stop may be half done: do not carry on or start over, ask them.

      After that, every call goes straight through until the session ends. Call
      `apple_desktop_release` when you are done. It takes the notice down and brings back the
      application they were in, unless they have switched away themselves. Leaving it out is not
      free: the notice stays up and they cannot tell a pause from the end. A session with no call
      for a while ends on its own.

      What the notice says depends on the lane each call took, not on the verb. A call through a
      driving channel (`lane: channel`), and a `press`, `press_menu`, `select`, `set_value` or
      `focus`, into an application behind the one they are using reaches nothing of theirs: it
      is not held for a countdown or a question, and the notice says Cupertino is using that
      application and they can keep working. Any other call, or that application coming in
      front, and it asks them not to use the keyboard or mouse until the session ends. So a
      session made only of channel verbs and Accessibility presses into an application behind
      theirs leaves them free to work; keep it that way when you can.

      `apple_desktop_run` takes a whole sequence in one call and stops at the first step that
      fails. Pass `releaseAfter` to hand the Mac back once every step completed.

      ## Wait for the change, do not poll for it

      `apple_desktop_wait_for` blocks until an element matching `id`, `role`, `name` or `value`
      appears, or with `state: "absent"` until it is gone, and answers with the matches and
      their handles. Use it for anything that takes its time: a sheet opening, a turn ending,
      a row arriving. A timeout is an error that says what the last read saw. `value` is how a
      static text is found by what it says, since its text is its value rather than its name.

      ## Name a step's element instead of passing its handle

      In a `run`, a step that takes a `handle` can take `match` and `bundleId` instead, or
      `pid` for one of several copies, and the element is found when the step runs:
      `{"tool": "press", "match": {"name": "Rewind code"}, "bundleId": "…"}`. That is how
      to choose an item in a context menu the step before opened, which a handle read before
      the run cannot reach. A match that finds several elements fails the step unless `index`
      picks one.

      ## Setting a text field

      `apple_desktop_set_value` focuses a text field before writing to it, without bringing
      the application forward. An application built on SwiftUI only hears a write into a
      focused field; written unfocused, the field shows the text while the application never
      receives it. If `focused` comes back false, focus the field and type instead.

      ## Starting an application

      `apple_desktop_launch` starts one that is not running, behind whatever is in front, and
      waits until it answers. It posts no input, so it opens no session and asks nobody; the
      notice says Cupertino opened it. An application that comes forward anyway is sent back
      behind, and the answer says so with `tookFront`. Refused: an application never opened on
      this Mac, which would stop at a Gatekeeper dialog. Opening a document or a URL in it is
      not something this verb does.

      ## Handles go stale

      They point at elements in the window as it was. If a press returns a stale-handle
      error, take a fresh tree rather than retrying. If the application has quit, the call
      says so, with its crash report when there is one, rather than calling it busy.

      A read that times out is safe to retry. A press, select or write that times out may
      already have happened, because an application holds the answer while the action runs
      and an action that opens a modal alert runs until the alert closes: read the window
      before repeating it, or it can happen twice.

      ## Two switches, and they bound different things

      \(writesAllowed
        ? "Writes are ON: press, press_menu, show_menu, select, set_value, click, hover, drag, scroll, type, key, focus, activate, launch, raise_window, set_window_frame, run and release are available."
        : "Writes are OFF, so this surface can only look. The driving tools are not registered at all.")

      \(scope == .any
        ? "Reach is ANY application but Cupertino, including one launch starts."
        : "Reach is limited to \(scope.described). Another application is refused by name, not by silence — widen it in Cupertino if you meant to address one.")
      """
    return result(
      id,
      ["contents": [["uri": uri, "mimeType": "text/markdown", "text": text]]])
  }

  // ─── envelopes ─────────────────────────────────────────────────────────────

  private static func result(_ id: Any?, _ value: Any) -> String {
    InProcessRPC.result(id, value)
  }

  private static func error(_ id: Any?, code: Int, message: String) -> String {
    InProcessRPC.error(id, code: code, message: message)
  }

  private static func ok(_ id: Any?, _ value: [String: Any]) -> String {
    InProcessRPC.ok(id, value)
  }

  /// A tool failure is a result with `isError`, not a JSON-RPC error — the model
  /// has to be able to read why.
  private static func failure(_ id: Any?, _ message: String) -> String {
    InProcessRPC.failure(id, message)
  }

  private static func failed(_ id: Any?, _ error: Error) -> String {
    InProcessRPC.failed(id, error)
  }

  /// A failure whose text is a JSON body, for an answer that still has
  /// something to report: what a timed-out wait last saw, what a run did before
  /// it stopped.
  private static func failure(_ id: Any?, body: [String: Any]) -> String {
    InProcessRPC.result(
      id, ["content": [["type": "text", "text": InProcessRPC.jsonText(body)]], "isError": true])
  }

  // ─── calling off a wait ────────────────────────────────────────────────────

  /// Set from the connection's reader thread when the client calls the request
  /// off; read by the wait loop on the worker between two walks.
  final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var set = false
    func raise() {
      lock.lock()
      set = true
      lock.unlock()
    }
    var isSet: Bool {
      lock.lock()
      defer { lock.unlock() }
      return set
    }
  }

  static let cancelKey = "io.mgcrea.cupertino.desktop.cancel"

  /// Whether the call this thread is serving was called off. A thread-local,
  /// as `DrivingSession.connectionKey` is, so a `wait_for` inside a `run` reads
  /// the run's flag without a parameter threaded through `call`.
  static var isCancelled: Bool {
    (Thread.current.threadDictionary[cancelKey] as? CancelFlag)?.isSet ?? false
  }

  /// Run `body` registered with `InProcessCalls` when it is one of the two calls
  /// that can wait — `wait_for`, and a `run`, which may hold one — so Esc in
  /// Claude Code, or the client hanging up, ends the wait at its next re-check
  /// rather than after a minute nobody is waiting for. Every other call answers
  /// in a round trip and is not worth the registration.
  private static func cancellable(_ name: String, id: Any?, _ body: () -> String) -> String {
    guard name == "apple_desktop_wait_for" || name == "apple_desktop_run",
      let connection = Thread.current.threadDictionary[DrivingSession.connectionKey] as? UUID
    else { return body() }
    let flag = CancelFlag()
    let token = InProcessCalls.register(
      connection: connection, requestId: InProcessCalls.requestId(id) ?? "u\(UUID().uuidString)"
    ) { flag.raise() }
    Thread.current.threadDictionary[cancelKey] = flag
    defer {
      token.done()
      Thread.current.threadDictionary.removeObject(forKey: cancelKey)
    }
    return body()
  }
}
