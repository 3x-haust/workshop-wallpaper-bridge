# Workshop Wallpaper Bridge web

The Workshop Wallpaper Bridge page at https://axolotl.zip/wallpaper. It is not a site of its own: the [axolotl](https://github.com/3x-haust/axolotl) site pulls this folder at build time and mounts it at `mount`.

## Contract

- `project.json`: name, mount path, colours, icons, the card on the company page, and the page's title, description and share image (ko, en).
- `src/index.tsx`: exports `routes`, a map from the path under the mount (`""` for the first page) to a React component.
- `public/`: files served at `/projects/wallpaper/` (icons, share image, card shots).
- Code imports shared pieces only from `@axolotl/kit`. React, styled-components and motion come from the axolotl site.
- The page's own design tokens are in `src/design.ts`.

## Working on it

Keep this repo and `axolotl` side by side (`~/Personal/workshop-wallpaper-bridge`, `~/Personal/axolotl`). `npm run dev` in axolotl links this folder, so edits here show up live at `/wallpaper`.

- `src/assets/desktop.mp4` and `cube.mp4` are the demo GIFs in `assets/`, re-encoded with ffmpeg (H.264, CRF 27), with WebP posters from their first frames.
- `node site/scripts/share-images.mjs`: redraws `public/og/home.png`, the icons and the card shots. Set `CHROMIUM` to a Chromium binary if Playwright's default one is not installed.
- Headline face: Hahmlet (OFL, `public/fonts/OFL.txt`). `bash site/scripts/font.sh` (settings in `site/scripts/font.env`) rebuilds it with every character used in `src/` and `project.json`. Rerun it after changing copy.

A push to `main` that touches `site/` runs `.github/workflows/site.yml`. It writes this commit into axolotl's `projects.json`, and that commit deploys axolotl.zip.
