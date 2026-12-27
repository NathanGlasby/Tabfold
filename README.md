<img src="Previews/AppIcon.png" width="96" alt="The Tabfold icon, a black, white and tan sheepdog on a green tile">

# Tabfold

Tabfold groups related tabs in Ardia while you browse on a Mac. It lives in the menu bar as a small sheepdog. Click the dog to see what's waiting, what moved last and which tabs are in each group. You can sort the window right away, undo a grouping or jump to a tab from there.

Tabfold is an independent project. It has no affiliation with Ardia, OpenAI or Thaw.

<img src="Previews/Menu.png" width="362" alt="The Tabfold menu with four tabs grouped into a new Guitar practice group and an existing Lisbon trip group, an Undo button, and two tabs waiting for the next check">

## When it runs

The first time Tabfold sees your windows, it saves a starting point. Those tabs stay where they are until something changes or you click **Organize Now**. In a window you open later, every tab counts as new.

While you use Ardia, Tabfold looks at the sidebar about every 20 seconds. This happens on your Mac and doesn't involve AI. New tabs count as changes, and so does going to a different site in the tab you're using. A new title, a reload or a switch between tabs doesn't count.

If something is waiting, Tabfold asks a model an hour after the previous review. Three things bring it forward, and each has a switch in Settings:

- A new tab resembles another loose tab or a group. Tabfold compares sites and words in titles on your Mac to find out.
- You opened four tabs within three minutes.
- You opened a tab after ten minutes of work in another one.

<img src="Previews/Settings.png" width="740" alt="Tabfold's settings with a switch for automatic grouping, menus for the model and its fallback, a checkbox for Apple Intelligence, and switches for looking sooner">

Tabfold waits until 25 seconds after the last change, and automatic requests are at least ten minutes apart. A request needs a regular Ardia window in front and a click, scroll or keypress in the last 45 seconds. Mouse movement alone isn't enough. Tabfold also holds back while the Mac sleeps or is locked, while the page in front is loading or playing sound, and while a page fills the screen. The menu says what it's waiting for and when the next check is due.

If you leave while the model is thinking, the finished plan waits up to 30 minutes for you to come back. Pausing drops a plan that Tabfold asked for on its own. One you asked for yourself still goes ahead. If you change your wishes or skip a site in the meantime, the plan is out of date and Tabfold drops it.

If no model could help, automatic requests pause for five minutes to an hour. When Codex gives a reset time for a ChatGPT limit, Tabfold waits until then or tries again in six hours, whichever comes first. The menu shows when requests can start again. If Codex was signed out, Tabfold notices within about a minute that you're signed in again and goes back to the usual timing.

**Organize Now** asks for a review directly, even while automatic grouping is paused. Right-click the dog for quick actions.

## How it groups tabs

Tabfold sends a numbered list of up to 64 loose tabs to the model you picked through the signed-in Codex CLI. It adds up to 40 existing groups, each with its name and up to four of its sites. This uses your ChatGPT allowance. The model may find no matches. In a window with more loose tabs, they take turns, and **Organize Now** tells you how many are left.

A new group needs at least two tabs. A single tab can join a group that fits. You can also say what you prefer under **Your wishes** in Settings, for example "keep work and personal tabs apart" or "start group names with an emoji". There's room for 300 characters.

Tabfold keeps windows and profiles separate. It never moves pinned tabs, split views, tabs in containers, sites you skip or tabs that already have a group. Pages without a public address, such as localhost, stay where they are too. It ignores private windows and Little Ardia. Sleeping tabs can move, and they stay asleep.

The tab you're on doesn't go into a collapsed group, because it would vanish from the sidebar while you're reading it. It follows when you go to another tab or expand the group.

An answer takes a few seconds, so Tabfold looks at the sidebar again before anything moves. It leaves out a tab that has closed or gone to another page and moves the rest. Then it checks what Ardia did, and it only reports moves it can see.

The model picks an icon topic in the same request. Tabfold maps it to one of 36 macOS symbols. New groups get that symbol, and a color too if you turn on **Color new groups by topic**. When a tab joins an existing group, Tabfold adds a symbol only if the group still has Ardia's default folder. It keeps custom icons and the "no icon" choice.

## Models

GPT-6 Luna sorts your tabs unless you pick another model under **AI models** in Settings. The list comes from Codex and has the models your ChatGPT account can use. Every model runs at low reasoning effort, the lowest setting they have.

If your first model fails or takes longer than 45 seconds, Tabfold can send the same tabs to your fallback. Most ChatGPT models share one allowance, so a usage limit can affect both. Tabfold skips the second ChatGPT model if Codex itself is unavailable or signed out. During automatic grouping, each fallback runs only while you're still using the same Ardia window and the page you're on is ready.

Tick **Use Apple Intelligence if both fail** to let the model in macOS try last. It runs on your Mac and costs nothing, so it also works after you reach a ChatGPT limit. You need to have Apple Intelligence turned on in System Settings. It takes up to 40 tabs at a time and finds fewer groups than the models from ChatGPT. With this ticked, Tabfold works without Codex as well.

When a stand-in did the work, the activity list says which one. Every model that gets asked counts as an AI run.

## Undo

The last ten groupings each have their own **Undo** under Activity for up to seven days, and you can undo them in any order. The menu and Overview have a button for the latest one during its first twelve hours. ⌘Z works wherever you can see that grouping.

<img src="Previews/Overview.png" width="740" alt="The Overview pane with the latest grouping, its Undo button and a list of the tabs and groups in the current window">

Tabs go back to where they were, even if you have moved, closed or opened others since. If a group was there before and got its symbol from Tabfold, it gets the default folder back. Tabs you moved elsewhere and icons you changed stay put. So do the tabs in a group you have pinned or shared in the meantime.

If some of the tabs are in a window or profile that isn't showing, Tabfold puts back the ones it can reach and tells you about the rest. When you close a window, its groupings stay in the list, and you can undo them after you reopen it. Automatic checks skip tabs you ungrouped until you go to another site in them or reopen them.

## Menu bar and Thaw

<img src="Previews/MenuBar.png" width="560" alt="The five menu bar icons: watching, sorting, just grouped, paused and needs you">

After Ardia confirms a grouping, the dog raises its ear and smiles for 20 seconds. This works for automatic and manual runs. It sleeps while automatic grouping is paused. Three dots mean it's working on something you asked for, and an exclamation mark means something needs your attention.

In Thaw, **Modules → Triggers** and **Layout → Show When Its Icon Changes** let Thaw watch the icon. On macOS 27, Thaw can miss changes while the icon is hidden.

For a direct reveal, keep Thaw running, enable its Settings URI feature and switch on **Reveal the icon in Thaw** in Tabfold's settings. This is optional and off by default. Thaw asks for broad permission to control its settings. Tabfold sends only the [temporary reveal command](https://github.com/thaw-app/Thaw/blob/04feb3a/docs/URI_SCHEMES.md#L459) with its own bundle ID. It checks whether commands are enabled and whether Tabfold is on Thaw's approval list. It never sends tab details to Thaw or writes Thaw's settings.

**Test** tries the smile and any enabled reveal without moving tabs or using AI. Thaw decides when to hide the item again. To revoke permission, remove Tabfold from Thaw's approved apps.

## Privacy

The model receives site names, short titles, group names with some of their sites, your wishes and a flag for which tabs changed. Tabfold leaves out page contents, full URLs and browser identifiers. To see the exact list for the current window, open **See what gets sent about this window** under Privacy. Looking at it sends nothing. Apple Intelligence gets the same details, but they never leave your Mac. With more than 64 loose tabs, it also says how many have to wait their turn.

Tabfold cuts web addresses, email addresses, phone and card numbers, sign-in codes and anything that looks like a password or key out of titles and group names before it sends them. It can miss some, and titles can contain other private information. Turn off **Include short tab titles** or add sites to skip to limit what gets shared.

Tabfold stores its settings, skipped sites, tab IDs, site fingerprints, pending changes, recent run times and undo details in `~/Library/Application Support/Tabfold/memory.json`. The last 200 activity entries can include group names. The file doesn't contain tab titles or full URLs. Use **Show in Finder** under Privacy to inspect it. If Tabfold can't read the file, it leaves it alone and offers to start with an empty one. Your settings and skipped sites come along if they are still readable. If they aren't, or if you move the damaged file away while Tabfold is open, Tabfold starts out paused and asks you to set them again.

The app runs `codex exec` in ephemeral, read-only mode with shell tools, apps, plugins, hooks, browsing and web search disabled. It reads the time since input without collecting the keys you press. Tabfold needs no Accessibility or Screen Recording permission.

## Build and run

Use macOS 26 or newer, Xcode with the macOS 26 SDK or newer, [Codex CLI](https://developers.openai.com/codex/cli/) signed in to ChatGPT, and the Ardia CLI with browser control enabled. The app checks `~/.local/bin`, `/opt/homebrew/bin` and `/usr/local/bin`. It also checks Ardia's bundled CLI location.

```sh
swift test
Scripts/build.sh
dist/Tabfold.app/Contents/MacOS/Tabfold --diagnose
```

Copy `dist/Tabfold.app` to your Applications folder and launch it. Turn on **Open at login** in Settings to start quietly when you sign in. The build script signs the app locally. It doesn't create a Developer ID signature or notarize the app.

To look at the interface without touching your tabs, run the app with `--gallery` and any of the scenes or panes in `Samples.swift`, for example `--gallery news activity dark`. It shows invented tabs and closes by itself after two minutes.

The default test suite uses simulated tabs and a test clock. These optional checks use the installed CLIs.

```sh
# Read the current Ardia window without moving any tabs.
TABFOLD_CHECK_ARDIA=1 swift test --filter readArdia

# Send one synthetic classification request through your ChatGPT account.
TABFOLD_CHECK_LUNA=1 swift test --filter sampleLuna

# Let Apple Intelligence sort the same synthetic tabs on this Mac.
TABFOLD_CHECK_APPLE=1 swift test --filter sampleAppleIntelligence

# Group and undo tabs in a separate Ardia that runs with its own data folder.
TABFOLD_SPARE_ARDIA=/path/to/data swift test --filter groupAndUndoInASpareArdia
```
