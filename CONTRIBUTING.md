# Work on Diskitty

Thank you for helping. Small fixes can go straight into a pull request. For anything larger, please [open an issue](https://github.com/rowhitswami/diskitty/issues) first, so nobody builds something that doesn't fit.

## The easiest ways to help
- **Correct a translation.** No native speaker has checked the German, Spanish, French, Portuguese, Japanese, Korean and Chinese texts yet. The app's are in `Texts/Localizable.xcstrings`, the website's in `website/src/text` and `website/src/guides`.
- **Tell us about an agent** it doesn't recognize, or shows the wrong way.
- **Try it on another Mac**, above all one with an Intel chip, or with macOS 14 or 15. GitHub's Macs build and open every change, also on Intel with macOS 15, but nobody has used it there for a whole day yet.

## Build and test
You need Apple's command line tools, version 26 or later. The app has no packages from others. The scripts for texts and the website need Node.

```sh
scripts/test.sh                # everything that must never go wrong, in throwaway folders
scripts/build.sh --install     # builds it for this Mac, puts it into ~/Applications and opens it
scripts/pictures.sh            # photographs every page with made-up data into dist/pictures
scripts/measure.sh 60          # what the installed app takes, fails above the limits
node scripts/texts.mjs         # collects the texts, says what is missing in which language
node website/build.mjs         # makes website/dist
node website/check.mjs         # looks for broken links, missing texts and leftovers
```

Please don't start the program with `swift run`: only the built app has what it needs to ask for permissions.

Before a release, start **Trial** in GitHub's Actions tab. It tries the installed app with real presses on macOS 26 and 15: it clears, breaks a project and puts it back, and opens a backup on a "new Mac". All of that is real, so its steps are only for the Macs that GitHub throws away afterwards. Never run them on yours.

| Folder | |
|---|---|
| `Sources/AppCore` | Everything that looks, decides, keeps and deletes. No windows, all of it tested |
| `Sources/MenuApp` | The panel, the menu bar and the messages |
| `Tests` | They make a home folder of their own and never touch a real one |
| `Texts` | The words of the app in eight languages |
| `scripts/pictures` | A made-up Mac, for pictures of the panel |
| `website` | [diskitty.rohitswami.com](https://diskitty.rohitswami.com), built and published from `main` |

[How it works](docs/how-it-works.md) explains the parts, [Design](docs/design.md) how it looks and speaks.

## Rules the code must keep
People trust this app with their work, so these come before any feature.

1. Never remove work that exists nowhere else. Check again right before acting.
2. Never force a program to quit. Ask it to stop, then say so if it didn't.
3. Only delete what is on the fixed list in `Catalog.swift`, or finished copies of a project through `git worktree remove` without `--force`.
4. Never follow a symbolic link out of the home folder.
5. Save the present version before putting an older one back.
6. Say only what was measured. Sizes are what someone really gets back.
7. File names and contents never leave the Mac unlocked. No analytics.
8. Claude's memory notes are never deleted.
9. Always ask first. What tools can't make again is never ticked in advance.
10. Never delete because of the Mac's date alone. It can be wrong. `SureDate` tells the time for that.

A change that deletes, moves or stops something needs a test that shows what it leaves alone.

## Traps we fell into
- **Starting a tool:** use `Shell.run` or `Process.run(within:reading:input:)`. `waitUntilExit` can miss the end and then waits for ever, and a tool stops when nobody reads what it writes.
- **Comparing folders:** use `URL.real`. The same folder can be written in several ways, such as `/tmp` and `/private/tmp`, or `Projects` and `projects`.
- **Waiting:** count with `Uptime`, not with dates. Somebody may set the clock while you wait.
- **Simulators:** `simctl` can take minutes or hang, because Apple's service behind it does. Let nothing else wait for the answer. Ask it only through `Simulators`: what `xcrun simctl` starts may install parts of Xcode first.
- **Asking git:** use `Git.run`, which keeps the project from starting programs of its own.
- **Animating:** where the model changes in several steps, change it plainly and put `.animation(_:value:)` on the view. If a row has just gone from a list and `withAnimation` then changes something that two views read, SwiftUI redraws one of them too early, and it keeps showing the old state. That left “Finishing…” on screen after everything was done. A view’s own `@State` is fine.
- **Opening a menu:** not from the action of a button that reacts when the mouse button goes down. The menu keeps the moment when it comes up again, the button waits for that for good, and no key and no click reaches the app any more. `MenuBar` opens its menu before the button hears of the click.
- **Naming things for VoiceOver:** `.accessibilityElement(children: .ignore)` takes away what a button does, and nobody who sees the button notices. Use `spoken` for lines that only say something, and leave buttons alone. `VoiceOverTests` looks at every page the way VoiceOver does.

## Speed is part of the product
It runs all day on Macs that are busy already. `scripts/measure.sh` fails if the installed app takes more than this with its panel closed and nothing going on: 0.5% of one core, 60 MB of memory, 15 MB on the disk. What it starts, such as git, counts too. While agents change files, about 1% is normal, because every version has to be found and saved.

- What can't have changed isn't read again.
- Git is only asked about projects in which something changed, and never the same thing twice in one look. macOS tells the app which projects those are.
- A build changes thousands of folders that don't matter, and macOS reports each. Finding that out has to cost next to nothing.
- An installation changes so many files at once that macOS loses track of everything the same stream is about. So each project has a stream of its own, and only that one is looked through again.
- Nothing is drawn while the panel is closed, except the menu bar when its number changes.

## Licence
Diskitty is under the [GPL-3.0](LICENSE). What you contribute is, too.
