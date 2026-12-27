# For coding agents

Read [CONTRIBUTING.md](CONTRIBUTING.md) first, above all "Rules the code must keep". [How it works](docs/how-it-works.md) explains the parts, [Design](docs/design.md) how the panel looks and speaks.

- **This app deletes files and stops programs.** Never try a change out on the home folder of the person you work for. `scripts/test.sh` and `scripts/pictures.sh` use made-up data. The steps in `.github/workflows/trial.yml` delete for real and are only for GitHub's Macs.
- Don't start the program in `.build` by itself. Only run `scripts/build.sh --install` when you were asked to: it replaces the app the person uses.
- After a change, run `scripts/test.sh`. If it can be seen, run `scripts/pictures.sh` and look at the pictures in `dist/pictures`, in light and dark.
- A new text needs all eight languages: `node scripts/texts.mjs` collects it, `node scripts/texts.mjs list de` shows what German still needs, and `node scripts/texts.mjs add de.json` puts it in.
- What the website says about the app has to stay true. If you change a figure, a limit or what may be deleted, look for it in `website/src` and `README.md`.
- No packages from others, no analytics, no server.
