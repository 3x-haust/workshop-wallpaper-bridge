import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

const site = resolve(import.meta.dirname, "..");
const { chromium } = createRequire(resolve(site, "../../axolotl/package.json"))("playwright-core");

const glyph = (back) => `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
  <defs>
    <linearGradient id="b" x1="10" y1="12" x2="54" y2="54" gradientUnits="userSpaceOnUse"><stop stop-color="#9cc2ff"/><stop offset="1" stop-color="#3f7cf0"/></linearGradient>
    <linearGradient id="s" x1="20" y1="22" x2="20" y2="52" gradientUnits="userSpaceOnUse"><stop stop-color="#dbe8ff"/><stop offset="1" stop-color="#ffffff"/></linearGradient>
  </defs>
  <rect x="15" y="7" width="40" height="30" rx="6" transform="rotate(12 35 22)" fill="${back}"/>
  <rect x="8" y="19" width="44" height="34" rx="6.5" fill="url(#b)"/>
  <path d="M8 44.5 21 33l9 7.5 7-5.5 15 11V46.5A6.5 6.5 0 0 1 45.5 53h-31A6.5 6.5 0 0 1 8 46.5Z" fill="url(#s)" opacity=".9"/>
  <circle cx="40" cy="29" r="4" fill="#fff" opacity=".92"/>
</svg>
`;
writeFileSync(join(site, "public/icon.svg"), glyph("#8fa6c8"));

const uri = (svg) => `data:image/svg+xml;base64,${Buffer.from(svg).toString("base64")}`;
const type = (p) => (p.endsWith(".webp") ? "image/webp" : "image/png");
const asset = (p) => `data:${type(p)};base64,${readFileSync(join(site, p)).toString("base64")}`;
const poster = asset("src/assets/desktop-poster.webp");
const onDark = uri(glyph("#5c6f8f"));

const font = `-apple-system, BlinkMacSystemFont, "SF Pro Display", "Apple SD Gothic Neo", "Pretendard", system-ui, sans-serif`;
const base = `*{margin:0;box-sizing:border-box}html,body{width:100%;height:100%}body{font-family:${font};-webkit-font-smoothing:antialiased}`;

const tmp = mkdtempSync(join(tmpdir(), "wallpaper-site-"));
const jobs = [
  ["public/icon-32.png", 32, 32, 1, `<body style="display:grid;place-items:center"><img src="${uri(glyph("#8fa6c8"))}" style="width:32px"></body>`],
  ["public/icon-180.png", 180, 180, 1, `<body style="background:linear-gradient(165deg,#1c2433,#0b0e13);display:grid;place-items:center"><img src="${onDark}" style="width:122px"></body>`],
  [
    "public/og/home.png",
    1200,
    630,
    1,
    `<body style="background:#0a0c0f;color:#eff1f4;position:relative;overflow:hidden">
      <img src="${poster}" style="position:absolute;left:520px;top:110px;width:820px;filter:blur(80px) saturate(1.5);opacity:.55">
      <div style="position:absolute;left:560px;top:92px;width:760px;padding:12px;border-radius:24px;background:#050608;box-shadow:inset 0 0 0 1px rgb(255 255 255 / .1),0 40px 90px -30px #000">
        <img src="${poster}" style="display:block;width:100%;border-radius:13px">
      </div>
      <div style="position:absolute;left:72px;top:72px;bottom:72px;width:460px;display:flex;flex-direction:column;justify-content:space-between">
        <div style="display:flex;align-items:center;gap:14px">
          <img src="${onDark}" style="width:52px">
          <b style="font-size:24px;letter-spacing:-0.01em;line-height:1.15">Workshop<br>Wallpaper Bridge</b>
        </div>
        <div>
          <p style="font-size:54px;font-weight:700;letter-spacing:-0.04em;line-height:1.18">윈도우에서 쓰던<br>배경화면,<br>이제 맥에서.</p>
          <p style="margin-top:22px;font-size:22px;color:#9ca3ae">무료 오픈소스 · macOS 메뉴바 앱</p>
        </div>
      </div>
    </body>`,
  ],
  ...["light", "dark"].map((scheme) => [
    join(tmp, `card-${scheme}.png`),
    1080,
    700,
    2,
    `<body style="background:#000"><img src="${poster}" style="display:block;width:1080px;height:700px;object-fit:cover"></body>`,
  ]),
];

const browser = await chromium.launch(process.env.CHROMIUM ? { executablePath: process.env.CHROMIUM } : {});
for (const [out, width, height, scale, body] of jobs) {
  const page = await browser.newPage({ viewport: { width, height }, deviceScaleFactor: scale });
  await page.setContent(`<!doctype html><html><head><meta charset="utf-8"><style>${base}</style></head>${body}</html>`);
  await page.waitForTimeout(200);
  await page.screenshot({ path: out.startsWith("/") ? out : join(site, out), omitBackground: out.endsWith("-32.png") });
  await page.close();
}
await browser.close();
for (const scheme of ["light", "dark"]) {
  execFileSync("cwebp", ["-quiet", "-q", "82", join(tmp, `card-${scheme}.png`), "-o", join(site, `public/card-${scheme}.webp`)]);
}
rmSync(tmp, { recursive: true, force: true });
console.log("wrote icons, share image and card shots");
