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
const hahmlet = `@font-face{font-family:Hahmlet;src:url(data:font/woff2;base64,${readFileSync(join(site, "public/fonts/hahmlet.woff2")).toString("base64")}) format("woff2");font-weight:100 900}`;
const base = `${hahmlet}*{margin:0;box-sizing:border-box}html,body{width:100%;height:100%}body{font-family:${font};-webkit-font-smoothing:antialiased}`;

const fam = font.replace(/"/g, "'");
const bar = `<svg viewBox="0 0 20 16" width="19" height="15" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linejoin="round"><path d="M6.2 1.6 17.6 3.4a1.4 1.4 0 0 1 1.2 1.6l-1.3 8.1"/><rect x="1.2" y="4.2" width="13.6" height="10.2" rx="1.6"/><path d="m1.6 12.4 3.9-3.6 2.8 2.4 2.2-1.7 3.9 3.2"/><circle cx="10.6" cy="7.4" r="1" fill="currentColor" stroke="none"/></svg>`;
const white = uri(glyph("#ffffff").replace('fill="url(#b)"', 'fill="#ffffff" fill-opacity=".9"').replace('fill="url(#s)" opacity=".9"', 'fill="#1b2433" opacity=".5"').replace('fill="#fff" opacity=".92"', 'fill="#1b2433" opacity=".5"'));
const menuBar = (iconX) => `<div style="position:absolute;inset:0 0 auto;height:30px;display:flex;align-items:center;gap:20px;padding:0 14px;background:rgb(18 20 24 / .45);backdrop-filter:blur(20px);color:#fff;font:500 14px ${fam}">
  <span style="display:flex;align-items:center;gap:9px"><img src="${white}" style="width:17px"><b>Workshop Wallpaper Bridge</b></span><span>쓰는 법</span><span>설치</span><span>질문</span>
  <span style="position:absolute;left:${iconX}px;top:3px;width:36px;height:24px;border-radius:5px;background:rgb(255 255 255 / .22);display:grid;place-items:center">${bar}</span>
  <span style="position:absolute;right:14px">12월 11일 (금) 오후 9:41</span>
</div>`;
const rows = [["설정 열기"], 0, ["화면", "연결된 모든 화면"], ["디스플레이", "Fill"], ["화면 식별"], ["선택 화면 정지"], 0, ["월페이퍼 직접 조작", "", 1], ["바탕화면 아이콘과 위젯 가리기"], ["로그인 시 열기", "", 1], ["다른 앱에 가려지면 자동 일시정지"], ["화면 보호기 애니메이션", "", 1], ["재생 정지"], 0, ["라이브러리 순환 재생", "", 1, 1], ["무작위 순환", "", 1], ["다음 월페이퍼"], ["순환 간격", "5분"], 0, ["종료"]];
const menu = (dark, left) => {
  const ink = dark ? "#eceef2" : "#1d1e22";
  const dim = dark ? "rgb(236 238 242 / .45)" : "rgb(29 30 34 / .42)";
  const line = dark ? "rgb(255 255 255 / .1)" : "rgb(0 0 0 / .1)";
  const items = rows.map((r) => r === 0
    ? `<div style="height:1px;margin:5px 10px;background:${line}"></div>`
    : `<div style="display:flex;align-items:center;height:24px;padding:0 10px 0 4px;border-radius:6px;${r[3] ? "background:#2f6fe4;color:#fff" : ""}"><span style="width:18px;text-align:center;font-size:12px">${r[2] ? "✓" : ""}</span><span style="flex:1">${r[0]}</span>${r[1] ? `<span style="color:${r[3] ? "#fff" : dim}">${r[1]} ›</span>` : ""}</div>`).join("");
  return `<div style="position:absolute;left:${left}px;top:33px;width:320px;padding:5px;border-radius:12px;background:${dark ? "#26272c" : "#f4f4f6"};color:${ink};font:13.5px/1.2 ${fam};box-shadow:0 0 0 .5px ${dark ? "rgb(255 255 255 / .16)" : "rgb(0 0 0 / .18)"},0 22px 60px -12px rgb(0 0 0 / .5)">${items}</div>`;
};
const shade = `<div style="position:absolute;inset:0;background:radial-gradient(110% 100% at 0% 100%, rgb(0 0 0 / .8) 0%, rgb(0 0 0 / .58) 38%, rgb(0 0 0 / .2) 64%, transparent 80%),linear-gradient(0deg, rgb(0 0 0 / .4) 0%, transparent 34%)"></div>`;
const scene = (w, h) => `<img src="${poster}" style="position:absolute;inset:0;width:${w}px;height:${h}px;object-fit:cover;object-position:50% 40%">`;

const tmp = mkdtempSync(join(tmpdir(), "wallpaper-site-"));
const jobs = [
  ["public/icon-32.png", 32, 32, 1, `<body style="display:grid;place-items:center"><img src="${uri(glyph("#8fa6c8"))}" style="width:32px"></body>`],
  ["public/icon-180.png", 180, 180, 1, `<body style="background:#151a22;display:grid;place-items:center"><img src="${onDark}" style="width:122px"></body>`],
  [
    "public/og/home.png",
    1200,
    630,
    1,
    `<body style="position:relative;overflow:hidden;background:#000;color:#fff">
      ${scene(1200, 630)}${shade}${menuBar(880)}
      <div style="position:absolute;left:78px;bottom:56px;font-family:Hahmlet,${fam};text-shadow:0 1px 2px rgb(0 0 0 / .3),0 2px 28px rgb(0 0 0 / .45)">
        <p style="position:relative;font-size:62px;font-weight:300;line-height:1.16;letter-spacing:-0.012em"><span style="position:absolute;right:100%;padding-right:.06em">“</span>맥에서는 월페이퍼 엔진<br>못 쓰잖아.”</p>
        <p style="margin-top:22px;font-size:32px;font-weight:600;line-height:1.3">이 말이 싫어서 만들었습니다.</p>
      </div>
    </body>`,
  ],
  ...["light", "dark"].map((scheme) => [
    join(tmp, `card-${scheme}.png`),
    1080,
    700,
    2,
    `<body style="position:relative;overflow:hidden;background:#000">${scene(1080, 700)}${menuBar(640)}${menu(scheme === "dark", 470)}</body>`,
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
