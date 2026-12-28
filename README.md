# Blueshot

Greenshot-style screenshot + markup for macOS, built for copy/paste. Lives in the menu bar; also keeps a searchable
clipboard history. Free and open source (MIT).

## Why Blueshot
1. **There is no true 1:1 Greenshot equivalent for the Mac.** Mac screenshot tools either stop at capture or turn
   into a whole new workflow. Blueshot keeps the Greenshot one: press a shortcut, drag a region, mark it up, and it's
   on your clipboard.
2. **Greenshot for Windows can be improved, and it breaks all the time.** Blueshot aims to be better than Greenshot
   for Windows without changing the workflow you already know: the capture is on the clipboard the moment you
   let go, ↩ copies the marked-up image and closes, and everything you need is one key away.

Blueshot is an independent project and isn't affiliated with Greenshot.

## Install
1. Download `Blueshot-<version>.zip` from the [Releases](../../releases) page, unzip it, and drag **Blueshot.app** into
   **Applications**. Runs on macOS 14 (Sonoma) or later, Apple Silicon and Intel.
2. Open it. macOS says **"Blueshot" Not Opened: Apple could not verify "Blueshot" is free of malware**. It says this about
   any app that isn't notarized (a paid Apple Developer service), which Blueshot isn't yet. To open it:
   - Click **Done** (not Move to Trash).
   - Open **System Settings → Privacy & Security**, scroll down to the message about Blueshot, and click **Open Anyway**.
   - Confirm with **Open Anyway** and your password. macOS asks again for each new version you download.
3. On your first capture macOS asks for **Screen Recording** permission. Allow it, then choose "Quit & Reopen" if asked.
4. **⌘⇧3 is taken by macOS** (its full-screen screenshot) on a new Mac, so either pick another Blueshot shortcut in
   Settings, or free ⌘⇧3 in System Settings → Keyboard → Keyboard Shortcuts → Screenshots. Settings shows a warning
   while macOS still owns a Blueshot shortcut.

## Use
- **⌘⇧3**: drag a region (Esc or right-click cancels). It's **already on your clipboard**, and the editor opens.
- Mark it up, then **↩ copies the marked-up image and closes**. ⌘C copies and keeps the editor open. ⌘S saves.
- Tools (click or press the key): **V** select · **R** rectangle · **E** ellipse · **A** arrow · **L** line · **T** text ·
  **P** pen · **H** highlighter · **N** numbered step · **C** crop
- **Arrowheads**: with the arrow tool (or an arrow selected), the toolbar's **→ / ← / ↔** buttons put the head at the
  end, at the start, or at both ends. New arrows use whatever you picked last.
- ⇧ constrains (square/circle, 45° lines, straight highlighter). ⌫ deletes the selection. Arrow keys nudge it (⇧ = 10pt).
- **Select several**: with the select tool (V), drag on empty space to draw a selection rectangle; everything fully inside
  is selected. ⇧-click adds/removes one; ⇧-drag adds more; ⌘A selects all. Drag any of them to move them all;
  ⌫, arrow keys, colours (1–7), width/fill/border and Arrange all apply to the whole selection, with one undo.
- **Paste pictures**: ⌘V drops the clipboard's picture (a screenshot, a copied image, an image file from Finder) onto the
  capture, or drag images onto it. Move, resize (corners keep proportions, ⇧ frees them), layer and delete it like any element.
  Give it a frame with **Border** (colour, or None) and the width buttons (thickness); the next paste uses the same frame.
- Fill toggle: solid rectangles/ellipses (great for redacting) and a background behind text.
- **Border** on a filled rectangle or ellipse: **None** hides its outline (a clean white box to cover something up),
  a colour brings it back. A shape without a fill always keeps its outline, so it can't go invisible.
- Crop: drag the area to keep, then ↩ or double-click. Esc cancels. Undo un-crops.
- **1–7** set the colour of the selection (or the next shape): 1 red · 2 orange · 3 yellow · 4 green · 5 blue · 6 black · 7 white.
- Text row: size (pick one, or click **⌄ / ⌃** for the next size down / up; **⌘↑ / ⌘↓**) · **B** / *I* / U (⌘B ⌘I ⌘U) · align left/centre/right · align top/middle/bottom. Fill + Border are on the main row.
- Opening a text box (double-click with V, or click with T) puts the caret where you clicked. While typing, clicks anywhere
  inside the box move the caret; only clicks outside finish editing (⌘A selects all the text).
- Anything hanging over the edge of the screenshot can still be clicked, moved and resized out there (only the part on the
  screenshot is exported). If it runs out of the window, zoom out (⌘-) to reach it.
- Text boxes grow downward: a drawn box keeps its width; a clicked box widens up to ~400pt, then wraps.
- **Right-click** any element: Bring to Front (⌥⌘]) · Bring Forward (⌘]) · Send Backward (⌘[) · Send to Back (⌥⌘[) · Delete.
- Menu bar icon → **Settings…** (⌘,): **Selection speed** slider for the capture screen (0.5×–2×, 1× = normal Mac pointer).
- **Esc** backs out one step (cancel → select tool → clear selection). It never closes the editor: use ↩ or ⌘W.
- ⌘Z / ⌘⇧Z undo/redo · ⌘= / ⌘- / ⌘0 / ⌘9 zoom · ⌘Q closes editors (Blueshot keeps running; quit from the menu bar icon).
- Menu bar icon: Capture, Clipboard History, Open Image…, Settings…, Launch at Login, Screen Recording settings, Quit.

## Clipboard history (⌘⇧2)
Like Windows' ⊞V or Raycast's clipboard history. Blueshot remembers what you copy (text, images, files; last 200).
- **⌘⇧2** opens it over whatever app you're in. Type to search; ↑ / ↓ to pick; the right side previews it.
- **↩** pastes into the app you were in · **⇧↩** pastes as plain text · **⌘↩** (or ⌘C) just copies · **⌘1–9** pastes that row.
- **⌘P** pins (pinned items stay at the top and are never trimmed) · **⌘⌫** deletes · **⌘T** cycles All / Text / Images / Files · **Esc** clears the search, then closes.
- Pasting straight into apps needs **Accessibility** permission (Settings → Paste into apps → Allow…). Without it, ↩ copies and you press ⌘V.
- Passwords from password managers (anything marked concealed/transient) are never saved. History is stored in
  `~/Library/Application Support/Blueshot/ClipboardHistory`. Settings can turn it off or clear it.
- **Every shortcut is yours to change**: menu bar icon → **Keyboard Shortcuts…** (⌥⌘K). It lists every action:
  capture and history (work anywhere), the tools, colours, editor commands, text formatting, arrange, zoom and the
  clipboard history window. Click a shortcut and press new keys; ↺ puts back one default, ✕ removes it,
  **Restore All Defaults** undoes everything. Editor keys can be single letters; keys already in use are refused with
  a note saying where. Esc and the arrow keys stay reserved (cancel / nudge).

## Build from source
Needs the Xcode Command Line Tools (`xcode-select --install`); full Xcode isn't required.

    ./build.sh             # builds build/Blueshot.app for this Mac
    ./build.sh --install   # copies it to ~/Applications and launches it (never interrupts an open editor)
    .build/release/Blueshot --selftest /tmp/blueshot-test   # headless test suite; shows nothing on screen

macOS ties Screen Recording permission to the app's signature. An ad-hoc signed build changes signature every time, so
macOS asks again after each rebuild. To avoid that, create a self-signed code-signing certificate named
**Blueshot Local Signing** in Keychain Access (Certificate Assistant → Create a Certificate → Code Signing);
`build.sh` uses it automatically.

## Making a release

    ./release.sh 1.4       # → dist/Blueshot-1.4.zip, one app for Apple Silicon + Intel

Without signing, people who download it have to click **Open Anyway** once (see Install). To make it open normally on
any Mac, sign and notarize it with an Apple Developer ID (Apple Developer Program, $99/year):

    xcrun notarytool store-credentials blueshot-notary --apple-id you@example.com --team-id TEAMID   # once
    DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=blueshot-notary ./release.sh 1.4

Or let GitHub do it: pushing a tag (`git tag v1.4 && git push --tags`) runs `.github/workflows/release.yml`, which builds
the zip and publishes a GitHub Release. Add these repository secrets to have it signed and notarized there:
`DEVELOPER_ID`, `DEVELOPER_ID_CERT_P12` (base64 of the exported .p12), `DEVELOPER_ID_CERT_PASSWORD`, `APPLE_ID`,
`APPLE_TEAM_ID`, `APPLE_APP_PASSWORD` (an app-specific password from account.apple.com).

## License
MIT. See [LICENSE](LICENSE).
