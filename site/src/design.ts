import { cssVars, fonts } from "@axolotl/kit";

export const wallLight = {
  "page": "#f3f4f6",
  "panel": "#ffffff",
  "sunk": "#e9ebef",
  "ink": "#111317",
  "ink-2": "#585f6a",
  "ink-3": "#8f96a1",
  "line": "rgb(17 22 32 / 0.09)",
  "line-2": "rgb(17 22 32 / 0.16)",
  "accent": "#2563d9",
  "accent-soft": "rgb(37 99 217 / 0.1)",
  "on-accent": "#ffffff",
  "bar": "rgb(243 244 246 / 0.78)",
  "bezel": "#0c0d10",
  "bezel-edge": "rgb(255 255 255 / 0.08)",
  "glow": "0.5",
  "menu": "rgb(240 240 243 / 0.86)",
  "menu-ink": "#1d1e22",
  "menu-dim": "rgb(29 30 34 / 0.42)",
  "menu-line": "rgb(0 0 0 / 0.1)",
  "menu-edge": "0 0 0 0.5px rgb(0 0 0 / 0.18), 0 22px 60px -12px rgb(20 28 48 / 0.35)",
  "term": "#101216",
  "term-ink": "#e7e9ee",
  "shadow": "0 40px 90px -40px rgb(18 28 52 / 0.45)",
  "desk-1": "#c6d5e6",
  "desk-2": "#e2d3da",
  "desk-4": "#d3dae2",
  "win": "#f8f8f9",
  "win-bar": "#ebebee",
  "win-edge": "0 0 0 0.5px rgb(0 0 0 / 0.16), 0 18px 40px -18px rgb(20 28 48 / 0.35)",
  "thumb-ring": "#2f6fe4",
};

export const wallDark: Partial<typeof wallLight> = {
  "page": "#0a0c0f",
  "panel": "#121519",
  "sunk": "#171a1f",
  "ink": "#eff1f4",
  "ink-2": "#9ca3ae",
  "ink-3": "#6a717c",
  "line": "rgb(255 255 255 / 0.08)",
  "line-2": "rgb(255 255 255 / 0.14)",
  "accent": "#79adff",
  "accent-soft": "rgb(121 173 255 / 0.12)",
  "on-accent": "#0a1426",
  "bar": "rgb(10 12 15 / 0.72)",
  "bezel": "#050608",
  "bezel-edge": "rgb(255 255 255 / 0.1)",
  "glow": "0.75",
  "menu": "rgb(38 39 44 / 0.86)",
  "menu-ink": "#eceef2",
  "menu-dim": "rgb(236 238 242 / 0.4)",
  "menu-line": "rgb(255 255 255 / 0.1)",
  "menu-edge": "0 0 0 0.5px rgb(255 255 255 / 0.16), 0 0 0 1px rgb(0 0 0 / 0.6), 0 22px 60px -12px rgb(0 0 0 / 0.6)",
  "term": "#0d0f13",
  "shadow": "0 40px 90px -40px rgb(0 0 0 / 0.8)",
  "desk-1": "#172636",
  "desk-2": "#2a1d24",
  "desk-4": "#1b2129",
  "win": "#1d1f23",
  "win-bar": "#25272c",
  "win-edge": "0 0 0 0.5px rgb(255 255 255 / 0.14), 0 0 0 1px rgb(0 0 0 / 0.5), 0 18px 40px -18px rgb(0 0 0 / 0.7)",
  "thumb-ring": "#ffffff",
};

export const wall = { light: wallLight, dark: { ...wallLight, ...wallDark } };

export const wallCss = `
${cssVars({ ...wallLight, font: fonts.text, display: fonts.display, mono: fonts.mono })}
&[data-scheme="dark"] {
${cssVars(wallDark)}
}
`;
