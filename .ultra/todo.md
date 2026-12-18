## Canvas diagnostics: capture a window showing the wrong panes

- [x] Help ▸ Copy Canvas Diagnostics, and the palette: what every window holds — its projects, the one selected, each canvas in it and where every pane's view is — copied as text and saved under Application Support (`CanvasDiagnostics`)
- [x] A selected project whose canvas is missing from the window is given one: looked at a moment after each selection, rebuilt when it is not there, counted in the diagnostics (`CanvasWatch`)
- [ ] Find what closes the `AttributeGraph` cycle at launch that leaves the detail column on its placeholder — seen once, 0.40.24 opening after an update, not reproduced in Ultra Dev

## Inactive projects across launches

- [x] A project that is inactive — marked by hand, or by the clock — is inactive still when the app opens fresh, through its agents relaunching, until a new turn begins in it or it is marked active (`AgentStateTracker.restoreInactive`)
- [x] An inactive project wakes when an agent in it starts asking, and when a relaunched agent's banner runs straight on into a turn (`AgentStateTracker.bannerLimit`); the answer window has no tab for a turn that merely finished in a project still inactive
- [x] An inactive project is not heard from: an agent asking in it no longer wakes it, and nothing that ends or asks in it sends a notification or gets a tab in the answer window — until a new turn begins in it or it is marked active (`AgentMonitor.isPutAway`)

## Agents follow a light/dark switch

- [x] A pane tells the program in it when its theme turns light or dark — DEC mode 2031, `CSI ? 997 ; 1|2 n`, and the `CSI ? 996 n` query — so Claude Code on its Auto theme recolours its composer with the pane (`ColorSchemeReports`)

## Answer window: reply to a waiting agent without coming back to Ultra

- [x] Settings ▸ Agents: when an agent waits, show a notification or the answer window (`Preferences.agentAttention`)
- [x] The answer window: a small floating window, top right, on the window's glass and theme, that mirrors the waiting pane's screen and types into it (`AnswerPanel`)
  - [x] A tab per waiting pane; a bar with Open in Ultra and Close
  - [x] Keys: ⌘⎋ from any app takes and gives back the keyboard; ⌘↩ opens the pane in Ultra, ⌘W closes, ⇧⌘[ and ⇧⌘] change tab
  - [x] View ▸ Show Answer Window (⌃⌘Y), and the palette
  - [x] The pane itself in the window, not a copy of its text: the selected tab's pane visits a one-pane canvas there — colours, cursor, scrollback, selection, mouse — and goes home when the tab changes or the window closes; the window is larger and resizable (`AnswerPanel.host`)
  - [x] Ultra Dev: View ▸ Demo: Answer Window, the palette, and a button in Settings ▸ Tuning show it on the front project's shells (`AnswerPanel.showPreview`)
- [x] A neutral background the pane's own text cannot be read on — an agent's dark composer left on a light pane, Claude Code's `brightBlack` message block on the light theme — is washed to a tint of the pane as it is drawn, and when the theme changes (`LegibleBackgrounds`)
- [x] Text in a colour an agent mixed from the theme it was launched on — Codex's transcript and composer, dark greys left on a pane turned dark — is redrawn in the pane's own colours when the theme changes, and its composer with it (`LegibleBackgrounds.translated`)

## Git pane: open a changed file

- [x] A changed file opens in the editor from its row — a button on hover, and the row's right-click menu, which also has Open All Changed Files and the row's other verbs by name (`GitTile.openFile`)

## Right-click menus in the panes

- [x] File tree: a row's menu gains Expand/Collapse, Go to Folder in Shell, Open in Default App, Copy Relative Path, Copy Name, Rename… and Move to Trash; the pane's own menu has New File, dotfiles, Reload and the folder's verbs
- [x] Todo: a task's menu (done, edit, send, copy, remove), a section's (target, fold, rename, remove) and the pane's (progress, fold all, open and reveal the list, clear)
- [x] Context: a row's menu (send, open in editor, pin, copy reference and path, reveal, remove) and the pane's (add, send all, copy all, clear unpinned)
- [ ] Ports, Resources, Editor and Chat have no right-click menu yet

## Browser: Web Inspector opens

- [x] The footer's button, ⌥⌘I and right-click ▸ Inspect Element open Web Inspector: the web view's configuration turns on `developerExtrasEnabled`, which `isInspectable` alone does not (`BrowserSession.webView`)
- [x] A docked Web Inspector no longer makes the pane blink: the web view sits in a container of its own, so the inspector docks beside it there instead of fighting SwiftUI for the page's frame (`BrowserWebContainer`)


## Browser: annotate a page and send it to the agent

- [x] The footer’s cursor button, Pane ▸ Browser ▸ Annotate Page (⌃⌘A) and the palette start annotating: the element under the pointer is outlined, a click — or the arrows and ↩ — picks it, and a comment is typed beside it (`BrowserAnnotations`)
- [x] Each comment leaves a numbered marker on its element; picking a marked element edits or removes its comment
- [x] Done — where the cursor button was, and ⌃⌘A again — types the page, each element's selector and text, the comments and a screenshot's path at the shell's prompt, unsubmitted; Discard Annotations drops them
- [x] The annotate button is `pointer.arrow.ipad` at the footer's trailing end, where the address was; Done is `checkmark.circle.fill`; over the footer and the comment card the pointer is the arrow, not the crosshair
- [x] Done also puts what it sends on the clipboard (`BrowserSession.deliver`)
- [ ] Source hints: each annotation carries the component's name and its source file and line when the page is a dev build — React, Vue, Svelte — so the agent goes to the file instead of searching for the selector
- [ ] Choose where it goes: a menu on the checkmark listing the project's agent panes, with an option to submit straight away
- [ ] Computed styles with each comment — font size, colour, spacing, size — so "make this smaller" has a starting number
- [ ] Region annotations: drag a rectangle to comment on an area, or the gap between elements
- [ ] Markers survive a reload: elements are found again by selector after the dev server reloads the page

## Settings ▸ Panes

- [x] The Tiles tab of Settings is called Panes
- [x] Settings ▸ Panes ▸ Kinds of pane: each kind but Shell and Agent can be turned off, and is then not offered in Pane ▸ New Pane, Change Pane To, a pane's own menu or the palette; open panes of the kind stay (`Preferences.disabledPanes`)

## Pane footers on demand

- [x] Settings ▸ Tiles: show a pane's footer only while the pointer is over the pane or the pane is focused (`Preferences.footersOnDemand`); View ▸ Footers on Demand, and the palette
- [x] Under the setting every footer floats over the foot of its pane on glass, as the Todo progress bar does, as far in from the bottom as from the sides; scroll views gain the room at their end, a toast or composer stands above the bar, and the browser's page is covered rather than resized (`TileFooterBand`)
- [x] Browser: the footer floats and shows only while the pointer is over the pane, with the setting on or off; focus alone does not bring it up (`TileFooterReveal.onHover`)

## New Terminal in the sidebar; one Add Project button on the belt

- [x] Sidebar: a `+ New Terminal` row under the last project, the column's width — a session on no project, as the belt's `+` is (`NewTerminalRow`)
- [x] Belt: the sidebar's Add Project button — the stack with a plus, and its menu — in place of the `+` and the folder (`AddProjectButton`)
- [x] The `+ New Terminal` row stands off the last project, and a selected project's glass keeps its shadow: the row's cell no longer cuts it off (`UnclippedRow`)

## Launch with a new terminal

- [x] Settings ▸ General ▸ Startup: when Ultra opens, reopen the last projects or start with a new terminal (`Preferences.launchContent`)

## Palette: a shell or an agent pane in the project

- [x] ⌘K finds Add Shell Pane (⌥⌘T) — the Shell was the one kind left out of the list — and Add Agent Pane shows ⌥⌘A and, in a project with no agent yet, opens Customize rather than sitting dimmed (`PaneCommands.paneKinds`)
- [x] The project's agents by name: Add ‹agent› Pane and Change Pane to ‹agent›, as Pane ▸ New Pane lists them (`PaneCommands.agentPanes`)

## Browser: tabs are address fields

- [x] Each tab is an address field on the address line — the showing tab's is the one you type in, the others show their address, come forward on a click, and only the showing tab closes, from the X under the pointer — and the tab strip over it is gone (`BrowserAddressBelt`)
- [x] New Tab's plus is at the end of the address belt, after the last tab, and no longer in the footer
- [x] A page loading or reloading fills its address capsule from the leading end, a translucent wash under the address, in place of the line along its foot

## Browser: sign in with Google

- [x] A window a page opens is a tab still tied to that page — `window.opener`, `postMessage` — and one that closes itself brings the page that opened it forward, so a sign-in popup can finish (`BrowserSession.openWindow`)
- [x] The page sees Safari's user agent rather than an embedded web view's, which Google refuses to sign in (`BrowserSession.userAgentSuffix`)

## Browser: a page can ask for a file

- [x] "Select file" opens the open panel, as a sheet on the pane's window, taking what the page's `<input type="file">` says — several files, a folder, the types in `accept` (`BrowserDialogs.chooseFiles`)
- [x] JavaScript's `alert`, `confirm` and `prompt` are sheets headed by the page that asked (`BrowserDialogs.ask`)

## Browser: downloads

- [x] A link with `download`, a response sent as an attachment and a type the pane cannot show are saved to Downloads, beside what is already there and never over it; a toast says so, with Cancel while it is on its way and Show in Finder once it is there (`BrowserDownloads`)
- [x] Pane ▸ Browser ▸ Show Last Download in Finder and Cancel Download, and the palette

## Browser: annotate inside a frame

- [x] An element inside a frame of the page's own origin — an email preview, a component canvas — is outlined, picked and marked like any other, named after its frame (`iframe[src="…"] >>> td > a`); it was one element, the iframe, because a frame hears its own pointer and the page around it does not (`BrowserAnnotations.script`)

## No alert sounds from a test run

- [x] `swift test` plays no system alert: every beep goes through one function that is silent in a test process, where an agent running the suite rang out of the speakers (`SystemBeep`)

## Ask before quitting

- [x] ⌘Q, Quit in the menu bar item and closing the last pane ask "Quit Ultra?" first, naming the agents still working; ↩ quits, ⎋ cancels, and Don't ask again or Settings ▸ General ▸ Quitting turns it off. A logout, a restart and Sparkle's relaunch into an update never ask (`QuitConfirmation`)

## Drag a pane out to a window of its own

- [x] A pane dragged by its header and let go outside the window opens in a window of its own there, at the size it was; the card wears the new-window symbol while it is outside; ⎋, and a drop on the window's own sidebar or bar, cancel (`PaneDragHandleView`)
- [x] A pane dragged from its own window onto its session's canvas lands where the highlight shows, as one undo step; a pane of another project is refused (`LayoutStore.receive`)
- [x] A pane's own window is the pane alone, with no traffic lights and no bar: its header moves the window, its ✕ closes the pane, its `…` menu has Dock In; ⌥-drag picks the pane up to drop it in the main window (`PaneWindowContent`)
- [x] Pane ▸ Keep Window on Top, and in the pane's `…` menu: the window stays over every other app's, remembered with the session (`LayoutStore.keepsOnTop`)

## Material: glass or plain

- [x] Material ▸ Glass, Plain in the sidebar's `…` menu, the View menu, the palette and Settings ▸ Appearance: plain is one solid colour for the window and its panes, white in light and black in dark, with a hairline round each pane and no aurora (`Appearance.material`)
