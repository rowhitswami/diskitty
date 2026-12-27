# How it works

Fullpurr is one native Mac app without a server, an account or packages from others. It uses what comes with macOS: SwiftUI, SQLite, CryptoKit, FSEvents and git.

`Sources/AppCore` looks, decides, keeps and deletes. It has no windows and is what the tests are about. `Sources/MenuApp` is the panel, the menu bar and the messages.

## Agents
- **All programs are read in one go**, straight from the system, which takes about 10 ms.
- **Claude Code and Codex** write down on the Mac what they do. The app reads the end of those records to know the job, the state and the question. Of the other agents it only knows how busy they are and what they use.
- **What belongs to an agent:** everything it started, and everything that carries its mark. Agents leave a name in the environment of the programs they start, and it stays there after the agent has gone. That's how a forgotten server is recognized.
- **Stopping** means asking a program to end (`SIGTERM`), and saying so if it doesn't. It is never forced. Only known kinds of developer tools can be stopped. A server that only waits for visitors has nothing to lose. Anything else that was left running, such as an import or a bot, may still be at a job. So it is never part of "Stop all", and only stops when someone stops that one by name.

## Versions of projects
- The app finds projects that use git in the usual places of the home folder, and wherever agents have worked in it. A new project an agent starts in is found within half a minute. Projects on other disks aren't found, because a clone only works on the same one.
- macOS reports a change, and a few seconds later the app takes a version. Only files that changed are cloned, and a clone takes no space until one of the two changes.
- Clones are locked, so a stray `rm -rf` can't remove them.
- Folders that tools make again, such as `node_modules`, are left out, and so are projects with more than 150,000 files.
- A large file that changes all the time would fill the disk, so it gets a version less often: about every 20 seconds for 1 MB, every 20 minutes for 60 MB. The files of an SQLite database wait together, because one of them from another moment would spoil it.
- Every version is kept for two hours, then fewer and fewer of them for 30 days. All of them together take at most 5 GB, or a tenth of the free space if that is less, but at least 200 MB. What was there before a project lost files stays for a week, even above the limit. Copies that agents delete by the dozen only stay for as long as there is room.
- Before an older version is put back, the present one is saved. If something is in the way, such as a locked file, nothing is changed at all.
- A project inside another one, such as a submodule, has its own versions and backups.

## Backups
- They hold what exists nowhere else: commits that were never pushed, changed and new files, stashes, and private files such as `.env`. Small projects are saved whole. What was only pushed to a folder on the same disk counts as not pushed.
- They go to a folder the person chooses. There is no server.
- **How they are locked:** each file has a key of its own, made with HKDF-SHA256 from this Mac's key (128 random bits) and 32 random bytes. The contents are sealed in blocks of 1 MB with ChaCha20-Poly1305. The number of a block and whether it is the last one are part of its seal, so nothing can be cut off, swapped or repeated without being noticed. See [SealedFile.swift](../Sources/AppCore/SealedFile.swift).
- The key is in the Keychain. The recovery code is the same key, written so it can be copied from paper.
- Opening a backup never writes over anything, never leaves the new folder and never runs anything from inside the backup.

## Clearing space
- **Only what is in the fixed list** in [Catalog.swift](../Sources/AppCore/Catalog.swift) can be deleted: caches that tools fill again, old simulators, Xcode archives and old Claude Code chats. Claude's memory notes beside the chats are never touched.
- Right before deleting, the app checks again that the folder is where it should be, isn't a link and isn't in use.
- **Copies of projects** that agents have finished with are put away by git itself, which refuses if anything in them isn't saved. Whatever git ignores is kept, except folders that tools are certain to make again. Everything can be brought back for 30 days. A copy with a locked file in it is left alone.
- What tools can't make again is never ticked in advance.
- The space it reports is what really became free, measured before and after.

## By itself
"Tidy up", under "By itself" in Settings, is off until someone turns it on. Then, once a day while nobody uses the Mac, it clears what tools make again and stops servers that were left running and that nobody has used for three hours. Copies of projects are left to the person. If more than 60 GB would go at once, it asks. Backups are made by themselves once a folder for them is chosen.

## When the date is wrong
Old versions, old backups, old chats and copies that were put away are deleted for good when they are too old. A Mac whose date jumped ahead would delete all of them at once. So the app keeps a [date of its own](../Sources/AppCore/Clocks.swift), which goes on with the time that has really passed. It believes a jump only after the Mac has been awake for 24 hours since. Everything else that waits is counted in the time the Mac was awake, not in dates.

## Looking at projects made by others
A project can tell git to run programs. Fullpurr looks at every project on the Mac, also at ones that were only downloaded, so it switches those settings off when it asks git. The one exception is Git LFS. Git also isn't allowed to go online, except to fetch the rest of a project when a backup is opened.

It needs git 2.36 or later, because older ones don't know some of the questions. If there are several, it takes the first one that is new enough.
