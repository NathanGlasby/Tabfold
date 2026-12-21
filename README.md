# Tabfold

Tabfold groups related tabs in Ardia while you browse on a Mac. It lives in the menu bar. Click the folder to see your groups, pause automatic grouping, organize the current window or undo the last change.

Tabfold is an independent project. It has no affiliation with Ardia, OpenAI or Thaw.

<img src="Previews/Overview.png" width="720" alt="Tabfold showing two example groups in an Ardia window">

## When it runs

The first time Tabfold sees your windows, it saves a starting point. It leaves those tabs alone until something changes or you click **Organize now**.

While you use Ardia, Tabfold checks the sidebar locally about every 20 seconds. New tabs and visits to a different site in the active tab count as changes. A new title, a reload or a switch between existing tabs doesn't count.

- The usual check comes an hour after the previous review. If nothing changed, Luna stays idle.
- Opening four tabs in three minutes can bring the check forward.
- Opening a tab after ten minutes of work in one tab can also bring it forward.

Tabfold waits at least 25 seconds after a change. Automatic requests are at least ten minutes apart. A request needs a regular, visible Ardia window in front and a click, scroll or keypress in the last 45 seconds. Mouse movement alone doesn't count. Tabfold also waits when the Mac sleeps or locks, when the active tab is loading or playing audio, and when a page is in full screen.

Click **Organize now** to request a review directly, even while automatic grouping is paused. Right-click for quick actions. Click the Tabfold name to open the main window.

## How it groups tabs

Tabfold sends a numbered list of up to 64 eligible tabs and up to 40 existing group names to GPT-6 Luna at low reasoning effort through the signed-in Codex CLI. This uses your ChatGPT allowance. A request can return no matches.

A new group needs at least two tabs. A single tab can join a matching group. Tabfold keeps windows and profiles separate and leaves existing group members, private windows, Little Ardia, pins, split panes and sleeping tabs alone. It checks the sidebar before and after moving tabs.

Luna picks an icon topic in the same request. Tabfold maps it to one of 36 macOS symbols. New groups get a symbol when Tabfold creates them. When a tab joins an existing group, Tabfold adds a symbol only if the group still has Ardia’s default folder. It keeps custom icons and the “no icon” choice.

**Undo** puts the tabs it can still identify back in their earlier order. It also restores the default folder on an existing group if the icon Tabfold added is still there. Tabs you moved elsewhere and icons you changed stay put. Tabfold remembers one undo for up to seven days. Automatic reviews skip tabs you ungrouped until you change sites or reopen them.

## Menu bar and Thaw

After Ardia confirms a grouping, the menu bar folder shows a checkmark for 20 seconds. This works for automatic and manual runs. Refreshing the window, finding no matches and undoing a group don’t trigger the checkmark.

In Thaw, **Modules → Triggers** and **Layout → Show When Its Icon Changes** let Thaw watch the icon. On macOS 27, Thaw can miss changes while the icon is hidden.

For a direct reveal, keep Thaw running, enable its Settings URI feature and switch on **Reveal Tabfold in Thaw** in Tabfold’s settings. This is optional and off by default. Thaw asks for broad permission to control its settings. Tabfold sends only the [temporary reveal command](https://github.com/thaw-app/Thaw/blob/04feb3a/docs/URI_SCHEMES.md#L459) with its own bundle ID. It checks whether commands are enabled and whether Tabfold is on Thaw’s approval list. It never sends tab details to Thaw or writes Thaw’s settings.

**Test icon** tries the checkmark and any enabled reveal without moving tabs or calling Luna. Thaw decides when to hide the item again. To revoke permission, remove Tabfold from Thaw’s approved apps.

## Privacy

Luna receives site names, short titles, existing group names and a flag for which tabs changed. Tabfold leaves out page contents, full URLs and browser identifiers. Titles can contain private information. Turn off **Include short tab titles** or add domains under **Privacy** to limit what gets shared.

Tabfold stores its settings, excluded sites, tab IDs, site fingerprints, pending changes, recent run times and undo details in `~/Library/Application Support/Tabfold/memory.json`. The last 50 activity entries can include group names. The file doesn't contain a list of your tab titles or full URLs. Use **Show memory in Finder** to inspect it.

The app runs `codex exec` in ephemeral, read-only mode with shell tools, apps, plugins, hooks, browsing and web search disabled. It reads the time since input without collecting the keys you press. Tabfold needs no Accessibility or Screen Recording permission.

## Build and run

Use macOS 26 or newer, Xcode with the macOS 26 SDK or newer, [Codex CLI](https://developers.openai.com/codex/cli/) signed in to ChatGPT with access to GPT-6 Luna, and the Ardia CLI with browser control enabled. The app checks `~/.local/bin`, `/opt/homebrew/bin` and `/usr/local/bin`. It also checks Ardia's bundled CLI location.

```sh
swift test
Scripts/build.sh
dist/Tabfold.app/Contents/MacOS/Tabfold --diagnose
```

Copy `dist/Tabfold.app` to your Applications folder and launch it. Turn on **Open at login** in Settings to start quietly when you sign in. The build script signs the app locally. It doesn't create a Developer ID signature or notarize the app.

The default test suite uses simulated tabs and a test clock. These optional checks use the installed CLIs.

```sh
# Read the current Ardia window without moving any tabs.
TABFOLD_CHECK_ARDIA=1 swift test --filter readArdia

# Send one synthetic classification request through your ChatGPT account.
TABFOLD_CHECK_LUNA=1 swift test --filter sampleLuna
```
