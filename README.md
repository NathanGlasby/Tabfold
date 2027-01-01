<p align="center">
  <img src="Previews/Banner.svg" alt="Tabfold" width="100%">
</p>

<p align="center">
  Tabfold groups related tabs in Ardia while you browse on your Mac.
</p>

<p align="center">
  <strong><a href="https://github.com/NathanGlasby/Tabfold/releases/latest">Download for Mac</a></strong>
  · <a href="#get-started">Setup</a>
  · <a href="#privacy">Privacy</a>
  · <a href="#build-from-source">Build</a>
</p>

<p align="center">
  <img src="Previews/Overview.png" width="680" alt="Tabfold added a hotel page to Lisbon trip and grouped three guitar tabs under Guitar practice. Two more tabs are waiting.">
</p>

## Get started

Download Tabfold to organize your Ardia tabs. Automatic grouping is on by default. Click **Preview** beside **Organize Now** to check the suggestions before moving anything.

You'll need an Apple silicon Mac running macOS 26 or later. The app is signed locally and hasn't been notarized by Apple.

1. Enable the command line tool and browser control in Ardia.
2. [Download the latest release](https://github.com/NathanGlasby/Tabfold/releases/latest), unzip the macOS archive and drag `Tabfold.app` into Applications. If you're updating, quit Tabfold first.
3. To use ChatGPT, sign in through the [Codex CLI](https://developers.openai.com/codex/cli/). You can also choose **Apple Intelligence** or **Site rules** under **Settings → Group with** and skip the sign-in.

Open Tabfold and click the sheepdog in the menu bar. The first time Tabfold sees your windows, it leaves your tabs in place. Click **Organize Now** to sort them right away, even while automatic grouping is paused. To start Tabfold when you sign in, turn on **Open at login** in Settings.

## Working with groups

A single tab can join an existing group. It takes at least two related tabs to start a new one. For example, a hotel page can join *Lisbon trip* while a few guitar lessons form their own group.

- **Preview groups.** Click **Preview** beside **Organize Now**. Uncheck a whole group or individual tabs, rename new groups, then click **Move**. Tabfold waits up to ten minutes while you decide. Applying the preview reuses the answer. Cancel leaves your tabs in place.
- **Group tabs yourself.** Click **Pick Tabs** in Overview or right-click a loose tab and choose **Group Selected Tabs**. Pick one tab to join an existing group or at least two to start a new one. In long lists, filter by title or site and click **Select shown**. The count tells you how many checked tabs are outside the filter. You can move up to 64 tabs at once without AI.
- **Jump to a tab.** Click the magnifying glass or press **⌘F** in Tabfold. Search titles, sites and group names across regular windows in the same profile. Use the arrow keys and Return to switch. If the same address is open more than once, check **Duplicates** to find the copies. Search stays on your Mac and never closes a tab.
- **Keep one tab loose.** Right-click an ungrouped tab and choose **Keep Loose**. Automatic grouping skips it until you change sites or choose **Allow Automatic Grouping**. You can still group it by hand.
- **Take a break.** Click the pause button for 15 minutes, an hour, until 8 AM tomorrow or until you resume. A timed pause survives a restart.
- **Set your preferences.** Under **Settings → Your wishes**, tell the model how you like to group tabs in up to 300 characters. Try "Keep work and personal tabs apart." You can also turn on **Color new groups by topic**.
- **Undo a grouping.** Use **Undo** in the menu or Overview for the latest grouping within 12 hours. You can also press ⌘Z while it's visible. Under **Activity**, you can undo the last ten groupings in any order for up to seven days.

<details>
<summary>Which tabs can move?</summary>

Tabfold keeps windows and profiles separate. It skips private windows, Little Ardia, pinned tabs, split views, containers, sites you've excluded and local pages such as localhost. Tabs already in a group stay there. Sleeping tabs can move without waking up.

If a collapsed group would hide the tab you're reading, Tabfold waits until you switch tabs or expand the group. It checks the sidebar again before moving anything, leaves out pages you closed or changed and confirms the moves with Ardia.

Each new group gets one of 36 macOS symbols. When a tab joins an existing group, Tabfold only adds a symbol if the group still uses Ardia's default folder. It respects custom icons and the "no icon" setting.

</details>

<details>
<summary>What happens if I've moved tabs since the last grouping?</summary>

Undo puts tabs back near their old neighbours. It respects tabs you moved elsewhere, icons you changed and groups you've since pinned or shared. If Tabfold added a symbol to an existing group, Undo restores its default folder.

If some tabs are in a window or profile Tabfold can't reach, it restores the others and tells you what's left. You can reopen a closed window to undo its groupings. Automatic reviews skip tabs you took out of a group until you visit another site in them or reopen them.

</details>

## New in 1.5.0

- Turn on **Use separate settings** to use site rules in one Ardia profile and Apple Intelligence or ChatGPT in another. Each profile can have its own models, rules, wishes and timing. Pause, skipped sites and title sharing apply everywhere.
- **Learn from corrections** is off by default. Turn it on, then undo a grouping or drag a tab out of a group Tabfold put it in. For 30 days, automatic AI runs in that profile avoid putting the same page back under the same group name. Manual requests and site rules still work. **Forget** clears the profile's corrections.
- **Clean Up** appears in Overview when two eligible groups have matching names, ignoring capitalization and extra spaces. Review the tabs before merging. The larger group keeps its icon, color and position. No pages close. You can't undo a merge in Tabfold.
- **Battery saver** spaces out sidebar checks. Low Power Mode does this too. Tabfold listens for changes while you use Ardia and falls back to timed checks if the event stream stops.
- Turn on **Settings → Automatic updates** to check GitHub daily and install verified updates when Tabfold is idle. This is off by default. **Check Now** runs a single check. The first upgrade from 1.4 requires a manual download.

With titles enabled, Tabfold looks for repository names in short page titles. It can reuse an existing project group and pick relevant groups even when the sidebar has more than 40. If a model fails and you have a fallback, automatic reviews can skip the failing model temporarily. **Organize Now** still tries your first choice.

## When Tabfold runs

Tabfold checks the sidebar locally while you use Ardia. These checks don't use AI. Once an hour, Tabfold reviews any changes using your chosen method.

Opening a tab or visiting a different site in the active tab counts as a change. In a window you open later, every tab counts as new. Reloading a page, switching tabs or getting a new page title doesn't trigger a review.

Under **Settings → Look sooner**, you can turn each of these triggers on or off.

| Trigger | What brings the review forward |
| --- | --- |
| Related tabs | A new tab resembles a loose tab or group. Tabfold compares sites and words in titles on your Mac. |
| Several new tabs | You open four tabs within three minutes. |
| Focused work | You open a tab after ten minutes of work in another tab. |

Tabfold waits 25 seconds after the latest change and leaves at least ten minutes between automatic AI requests. The menu tells you when the next check is due and what's holding it up.

<details>
<summary>Why is Tabfold waiting?</summary>

A regular Ardia window needs to be in front, with a click, scroll or keypress in the last 45 seconds. Mouse movement alone doesn't count. Automatic reviews wait while your Mac sleeps or is locked, while the active page loads or plays audio, and while a page fills the screen.

If you leave while a model is thinking, Tabfold keeps the result for up to 30 minutes. Pausing cancels pending automatic moves. A grouping you requested yourself can still go ahead. Changing your wishes or excluded sites cancels any plan that used the old settings.

</details>

## Choosing how to group tabs

Under **Settings → Group with**, choose one of three methods.

| Method | What happens |
| --- | --- |
| ChatGPT | Tabfold asks the model you choose in Codex. You can select a fallback. |
| Apple Intelligence | The model on your Mac handles the whole request. If it can't, your tabs stay put. |
| Site rules | You choose which sites belong together. Tabfold matches them on your Mac without an AI request. |

For a site rule, click **Add Site Rule**, name the group and enter sites separated by commas or line breaks. You can paste links. Tabfold keeps just the site name, drops a leading `www.` and treats other subdomains separately. For example, a rule called *Train trip* might include `tickets.example` and `maps.example`. A rule can join an existing group with the same name. Skipped sites always take priority.

### ChatGPT and fallbacks

Tabfold uses GPT-6 Luna by default. ChatGPT requests use your account's allowance and run at low reasoning effort.

If you choose a **Fallback model**, it gets the same tabs when the first model fails or takes longer than 45 seconds. Most ChatGPT models share an allowance, so a usage limit can affect both. Tabfold skips the second ChatGPT model when Codex is unavailable or signed out.

**Apple Intelligence** can try last, even if you've reached a ChatGPT limit. It runs on your Mac, handles up to 40 tabs at a time and tends to find fewer groups. When selected as a fallback, it gives your ChatGPT models the first try. Choose **Apple Intelligence** under **Group with** to keep every request on this Mac.

<details>
<summary>Settings preview, request limits and retries</summary>

<p align="center">
  <img src="Previews/Settings.png" width="680" alt="Settings with selectors for the primary and fallback models, the Apple Intelligence checkbox and the Look sooner switches">
</p>

Each ChatGPT request covers up to 64 loose tabs and 40 existing groups, with up to four sites per group. In larger windows, tabs take turns. **Organize Now** tells you how many are left.

Before an automatic fallback, Tabfold checks that you're still using the same Ardia window and that the page is ready. Each model request counts as an AI run. Activity shows which fallback answered.

If all models fail, automatic reviews usually pause for five minutes to an hour. When Codex gives a reset time for a usage limit, Tabfold waits until then or tries again in six hours, whichever comes first. After you sign back in to Codex, Tabfold usually notices within a minute.

</details>

## Privacy

Open **Privacy → See what gets sent about this window** to inspect the proposed request on your Mac. Opening that disclosure sends nothing. The **Preview** button in the menu asks your chosen grouping method for suggestions, so it can use a ChatGPT request.

ChatGPT receives site names, short tab titles, group names with some of their sites, your wishes and a flag for which tabs changed. Page contents, full URLs and browser identifiers stay out of the request. Apple Intelligence processes its requests on your Mac.

Tabfold filters common sensitive details from titles and group names, including email addresses, phone numbers, card numbers and sign-in codes. It can miss things. You can turn off **Include short tab titles** or exclude individual sites.

<details>
<summary>Local storage and permissions</summary>

Tabfold stores settings, site rules, skipped sites, tab IDs, site fingerprints, pending changes, recent run times and undo details in `~/Library/Application Support/Tabfold/memory.json`. The last 200 activity entries can include group names. The file also holds profile and correction fingerprints. Tab titles and full URLs stay out of this file. Click **Show in Finder** under Privacy to inspect it.

If Tabfold can't read the file, it preserves the original and offers to start over. It carries over readable settings and excluded sites. If it can't recover them, it starts paused so you can set them again. If another copy of Tabfold changes the file, the older copy stops making changes. Quit both copies and reopen the one you want to use.

Tabfold runs `codex exec` in ephemeral, read-only mode with shell tools, apps, plugins, hooks, browsing and web search disabled. It checks how long it's been since your last input without recording what you type. It needs neither Accessibility nor Screen Recording permission.

</details>

## The sheepdog in the menu bar

<p align="center">
  <img src="Previews/MenuBar.png" width="560" alt="The five sheepdog icons for watching, sorting, just grouped, paused and needs you">
</p>

The dog raises an ear and smiles for 20 seconds after Ardia confirms a grouping. Three dots mean it's working on a request you made. A sleeping dog means automatic grouping is paused. An exclamation mark means something needs your attention.

<details>
<summary>See the menu</summary>

<p align="center">
  <img src="Previews/Menu.png" width="362" alt="The Tabfold menu with the next check time, recent groups, Undo, a list of open tabs and Organize Now">
</p>

</details>

<details>
<summary>Show the icon temporarily with Thaw</summary>

In Thaw, enable **Modules → Triggers** and **Layout → Show When Its Icon Changes**. On macOS 27, Thaw can miss changes while the icon is hidden.

For a direct reveal, keep Thaw running, enable its Settings URI feature and turn on **Reveal the icon in Thaw** in Tabfold. This is off by default. Thaw asks for broad permission to control its settings. Tabfold only sends the [temporary reveal command](https://github.com/thaw-app/Thaw/blob/04feb3a/docs/URI_SCHEMES.md#L459) with its own bundle ID. It checks for permission, keeps tab details private and leaves Thaw's settings alone.

Click **Test** to try the smile and reveal without moving tabs or asking a model. Thaw decides when to hide the icon again. Remove Tabfold from Thaw's approved apps to revoke permission.

</details>

## Build from source

Use Xcode with the macOS 26 SDK or newer. Tabfold looks for the command line tools in `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin` and Ardia's bundled CLI location.

```sh
swift test
Scripts/build.sh
```

Swift Package Manager fetches Sparkle from its official GitHub release. The build script signs `dist/Tabfold.app` locally. You don't need an update signing key to build or test.

For maintainers, `Scripts/updates.sh sign` uses the matching private key in the Mac's login Keychain. It builds the archive, generates the update feed and verifies both signatures locally. It doesn't publish anything. The ZIP, checksum and `appcast.xml` belong together on the corresponding GitHub release.

The [grouping benchmark](Benchmarks/Grouping/README.md) includes 126 everyday examples and 31 busy windows with up to 64 loose tabs. Its default command checks the examples offline. Live model runs are optional.

<details>
<summary>Run the optional integration tests</summary>

The default suite uses simulated tabs and a test clock. These checks use the installed tools or the on-device model.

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

</details>

---

Tabfold is an independent project. It has no affiliation with Ardia, OpenAI or Thaw.
