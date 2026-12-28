<p align="center"><img src="website/public/icon.png" width="88" alt=""></p>
<h1 align="center">Diskitty</h1>
<p align="center">Get your storage back from AI agents and developer tools.</p>
<p align="center"><a href="https://diskitty.rohitswami.com">Website</a> · <a href="#get-it">Get it</a> · <a href="https://github.com/rowhitswami/diskitty/issues">Report a problem</a> · <a href="CONTRIBUTING.md">Work on it</a></p>

<p align="center"><a href="https://diskitty.rohitswami.com"><img src="website/public/og.jpg" width="840" alt="A ginger cat stretched out along a shelf that has just been cleared. Beside it: 60 GB free, 51 GB cleared."></a></p>

<p align="center">
<picture><source media="(prefers-color-scheme: dark)" srcset="website/public/img/disk-dark.webp"><img src="website/public/img/disk.webp" width="272" alt="118 GB free and 51 GB that can go: finished agent copies, the npm cache, Xcode build files."></picture>
<picture><source media="(prefers-color-scheme: dark)" srcset="website/public/img/agents-dark.webp"><img src="website/public/img/agents.webp" width="272" alt="Five agents in a list, each with its activity and its memory. The first one asks a question."></picture>
<picture><source media="(prefers-color-scheme: dark)" srcset="website/public/img/project-dark.webp"><img src="website/public/img/project.webp" width="272" alt="A project that isn’t backed up, with a list of earlier versions to go back to."></picture>
</p>

AI agents and developer tools fill a Mac with copies, caches and build files. Diskitty is a small panel in the menu bar that shows what can go, and clears it when you say so. It also keeps an eye on Claude Code, Codex, Gemini, OpenCode, Aider and other coding agents. It’s free and open source, needs no account, and sends nothing about you anywhere.

## What it does
- **Storage:** what you can do without, with the size of each: copies of projects that agents have finished with, Xcode builds, old simulators, and the caches of npm, pip, Gradle, Homebrew, Chrome and others.
- **Agents:** who waits for you and what they ask, how busy each one is, what it takes, and which servers were left running. One click brings you to the right chat or tab.
- **Memory and processor:** why the Mac is slow or hot, with the agent or app behind it, and a warning before memory runs out.
- **Backup:** a version of your git projects after every change, so deleted work can be put back. What exists only on this Mac goes into locked backups in a folder you choose.
- **Menu bar:** you pick the icon and the numbers beside it.

## Get it
Paste this into Terminal. It builds the app on your Mac and opens it.

```sh
git clone https://github.com/rowhitswami/diskitty
cd diskitty
scripts/build.sh --install
```

It takes a few minutes. You need macOS 15.6 or later, and Apple’s free command line tools, version 26 or later. If you don’t have them, macOS offers to install them at the first line. The app goes into the Applications folder of your home folder.

There is no ready-made download yet: macOS blocks downloaded apps that Apple hasn’t checked, and this one doesn’t have that check.

**To update it,** run `git pull` and `scripts/build.sh --install`. If you have no developer certificate, macOS then asks for its permissions again.

**To remove it,** choose “Delete all” in Settings, quit it there, and move it to the Trash. Your backups stay where you put them.

## What it may touch
- It deletes only what is on [a fixed list](Sources/AppCore/Catalog.swift), after you’ve seen it and said yes. What your tools can’t make again is never ticked for you. You can let it tidy up once a day while you’re away. Then it only takes what your tools make again, and stops servers nobody has used for hours.
- It asks programs to stop and never forces them.
- Everything it reads stays on your Mac. Backups are locked before they get to the folder you choose, and only your recovery code opens them.

[How it works](docs/how-it-works.md) has the details, down to how backups are locked.

## Good to know
- It’s new and has run on few Macs. Keep Time Machine or another backup as well.
- Claude Code and Codex write down what they do, so with those you see the job and the question. Of other agents it only knows how busy they are and what they use.
- It speaks English, German, Spanish, French, Brazilian Portuguese, Japanese, Korean and Simplified Chinese. No native speaker has checked the translations yet, and [corrections are welcome](CONTRIBUTING.md).
- It’s independent. Claude, Codex, Gemini and other names belong to their owners, who have nothing to do with it.

## Licence
Copyright © 2026 Rohit Swami. Free to use, change and pass on under the [GPL-3.0](LICENSE).
