# Design

A small instrument anyone can read in five seconds. It looks like part of macOS, only a few years ahead.

## The panel
- **One size, 340 × 440 points, on every page.** Something new has to find its place inside, the panel doesn't grow for it. If it can't, something else goes.
- **Five dials are the navigation.** Each is one topic with one number, and one press opens its page. There is no menu and no start page.
- **One number and one picture per page**, at the top. Below it one list, with at most one button for each line. Details open inside the line.
- **Shown, not told.** A line's own background is its bar, a row of small strokes shows how busy an agent was, a segment of a bar is one project. What a sign means is said when the pointer rests on it, and to VoiceOver. If a sentence can be left out, it is.
- **One black button** at the bottom right does the sensible thing for this page. If there is nothing to do, it isn't there.
- Before anything is removed, stopped or closed, a card asks and lists exactly what will happen. The same card then shows what was done.

## Look
- One sheet of glass that lets the wallpaper through. From macOS 26 on it is the system's own Liquid Glass.
- **No colour of its own.** Black on light, white on dark. When colour appears, it means something: green works, orange is worth a look, red needs you now. A word or a shape always says the same thing.
- Text is 11, 12, 13, 15 or 20 points in the system's font. Distances are 4, 8, 12, 16 and 20. Numbers have digits of equal width, so nothing jumps.
- Motion shows a change and nothing else, 0.3 seconds at most. With Reduce Motion there is none.
- All text has a contrast of at least 4.5 to 1 over white, black, coloured and busy wallpapers. This is measured on pictures of the real panel, not assumed.
- With Reduce Transparency the glass turns solid. Every button has a name for VoiceOver and can be pressed with it.

## Icons
- They are the system's own (SF Symbols), in one weight. An icon only stands without a word where macOS uses it the same way, such as a lock or a cloud, or where the word is right beside it on the page.
- Apps and tools appear with their own icon.

## Menu bar
Eight icons, five numbers, one or two lines. People choose, and the choice is shown right there in Settings. When something needs attention, the icon gets a dot. It never blinks.

## Words
- Words a person knows who has never written code. Branches, ports and commands only appear where someone looks for them.
- Buttons say what happens: Stop, Clear, Back up, Put back, Answer. Sentences, not headlines. No long dashes, no exclamation marks.
- Every error says what to do next.
- Demo names: Sam, Alex, Recipe app, Landing page, Blog, Budget sheet, Photo sorter.

## The website
The app is quiet, its website is cheerful. It opens with the reason people come: getting storage back.

- **One story on top.** Things that tools can make again crowd a cat off its shelf. Somebody presses Clear, they pop one after another, and the cat stretches out. The figures are sample data and say so. The pictures of the panel are the real app.
- Sunny yellow by day, a blue room by night, and one colour for each section.
- Things move once, when they are first seen. Only the cats go on, breathing and dreaming. One button stops everything, with Reduce Motion nothing moves, and without a script everything is still there to read.
- The drawings in `website/src/art` are SVG made by hand. No video, no packages and no fonts to load: headings are in Avenir Next, which every Mac has.
- After a change, look at it by day and by night, on a phone, and in German and Japanese. `node website/tools/og.mjs` makes the pictures for shared links anew.

## Languages
- In code, every text is in English: `localized("Stop all")`, or directly in `Text("…")`, `Button("…")` and `.help("…")`. Whole sentences only, never put together from pieces, because the order of words differs. Lists are joined with `listed([…])`.
- `node scripts/texts.mjs` collects them into `Texts/Localizable.xcstrings`. A text whose meaning isn't clear on its own gets a `comment` there.
- Numbers, dates and sizes are written by the system, in the way of each language.
- Leave room: German and French need a third more than English. Look at every page in German and Japanese before a release.

New texts use the same words as the old ones:

| | People are | Agents | Memory, swap | Processor | Backup | Tidy up | Agent copy | Stop, close, quit |
|---|---|---|---|---|---|---|---|---|
| de | du | Agenten | Speicher, Swap | Prozessor | Backup, sichern | Aufräumen | Agenten-Kopie | Stoppen, Schließen, Beenden |
| es | tú | agentes | memoria, Swap | procesador | copia (de seguridad) | Limpiar | carpeta de agente | Detener, Cerrar, Salir |
| fr | vous | agents | mémoire, Échange | processeur | sauvegarde | Nettoyer | copie d’agent | Arrêter, Fermer, Quitter |
| pt-BR | você | agentes | memória, troca | processador | backup | Arrumar | cópia de agente | Parar, Fechar, Encerrar |
| ja | です・ます | エージェント | メモリ、スワップ | CPU | バックアップ | 片付ける | 作業用コピー | 停止、閉じる、終了 |
| ko | 해요 | 에이전트 | 메모리, 스왑 | CPU | 백업 | 정리하기 | 에이전트 사본 | 중단, 닫기, 종료 |
| zh-Hans | 你 | 智能体 | 内存、交换空间 | 处理器 | 备份 | 整理 | 智能体的副本 | 停止、关闭、退出 |

In the guides, "worktree" stays an English word everywhere except in Korean (워크트리). No native speaker has read these texts yet.
