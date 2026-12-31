import { AnimatePresence, motion, useMotionValueEvent, useScroll } from "motion/react";
import { useEffect, useRef, useState, type KeyboardEvent, type ReactNode } from "react";
import styled, { createGlobalStyle, useTheme } from "styled-components";

import { ease, fonts, Link, motionPresets, SiteFooter, usePrefs } from "@axolotl/kit";

import cubePoster from "./assets/cube-poster.webp";
import cube from "./assets/cube.mp4";
import desktopPoster from "./assets/desktop-poster.webp";
import desktop from "./assets/desktop.mp4";
import desktopSmall from "./assets/desktop-small.mp4";
import { wall, wallCss } from "./design";
import { BarIcon, Clip, Copy, DMG, GITHUB, Glyph, LoopBar, MenuMock, RELEASES, RenderProgress, useL, useLang } from "./parts";

const XATTR = `xattr -r -d com.apple.quarantine "/Applications/Workshop Wallpaper Bridge.app"`;

function useClock(lang: "ko" | "en") {
  const [now, setNow] = useState(() => new Date());
  useEffect(() => {
    const t = setInterval(() => setNow(new Date()), 15000);
    return () => clearInterval(t);
  }, []);
  const day = now.toLocaleDateString(lang === "ko" ? "ko-KR" : "en-US", { month: "short", day: "numeric", weekday: "short" });
  const time = now.toLocaleTimeString(lang === "ko" ? "ko-KR" : "en-US", { hour: "numeric", minute: "2-digit" });
  return `${day} ${time}`;
}

function MenuBar() {
  const L = useL();
  const lang = useLang();
  const setLang = usePrefs((s) => s.setLang);
  const other = lang === "ko" ? "en" : "ko";
  const clock = useClock(lang);
  const [open, setOpen] = useState(false);
  const [over, setOver] = useState(true);
  const wrap = useRef<HTMLDivElement>(null);
  const { scrollY } = useScroll();
  useMotionValueEvent(scrollY, "change", (y) => setOver(y < window.innerHeight - 40));

  useEffect(() => {
    if (!open) return;
    const close = (e: MouseEvent) => {
      if (!wrap.current?.contains(e.target as Node)) setOpen(false);
    };
    const esc = (e: globalThis.KeyboardEvent) => e.key === "Escape" && setOpen(false);
    addEventListener("pointerdown", close);
    addEventListener("keydown", esc);
    return () => {
      removeEventListener("pointerdown", close);
      removeEventListener("keydown", esc);
    };
  }, [open]);

  return (
    <header className="mbar" data-over={over ? "" : undefined}>
      <nav className="mbar-left" aria-label={L("사이트", "Site")}>
        <Link className="mbar-home" href="/wallpaper" aria-label="Workshop Wallpaper Bridge">
          <Glyph className="mbar-glyph" />
          <b>Workshop Wallpaper Bridge</b>
        </Link>
        <Link className="mi hide-sm" href="#spaces">
          {L("쓰는 법", "How it works")}
        </Link>
        <Link className="mi hide-sm" href="#install">
          {L("설치", "Install")}
        </Link>
        <Link className="mi hide-sm" href="#faq">
          {L("질문", "FAQ")}
        </Link>
        <a className="mi hide-md" href={GITHUB}>
          GitHub
        </a>
      </nav>
      <div className="mbar-right">
        <button type="button" className="mi" lang={other} onClick={() => setLang(other)}>
          {lang === "ko" ? "EN" : "한"}
        </button>
        <a className="mi mi-strong hide-xs" href={DMG} data-track="download_dmg">
          {L("다운로드", "Download")}
        </a>
        <div className="drop" ref={wrap}>
          <button
            type="button"
            className="mi mi-icon"
            aria-expanded={open}
            aria-label={L("Workshop Wallpaper Bridge 메뉴 열기", "Open the Workshop Wallpaper Bridge menu")}
            onClick={() => setOpen((v) => !v)}
          >
            <BarIcon />
          </button>
          <AnimatePresence>
            {open && (
              <motion.div className="drop-menu" exit={{ opacity: 0, transition: { duration: 0.12 } }}>
                <MenuMock bare />
              </motion.div>
            )}
          </AnimatePresence>
        </div>
        <span className="mi clock" aria-hidden="true">
          {clock}
        </span>
      </div>
    </header>
  );
}

type Space = { id: string; name: [string, string]; tone: string; body: ReactNode };

function Win({ title, children, className }: { title: string; children: ReactNode; className?: string }) {
  return (
    <div className={`win ${className ?? ""}`}>
      <div className="win-bar">
        <span className="lights" aria-hidden="true">
          <i />
          <i />
          <i />
        </span>
        <span className="win-title">{title}</span>
      </div>
      <div className="win-body">{children}</div>
    </div>
  );
}

function Spaces() {
  const L = useL();
  const [active, setActive] = useState(0);
  const [dir, setDir] = useState(1);
  const tabs = useRef<(HTMLButtonElement | null)[]>([]);

  const spaces: Space[] = [
    {
      id: "how",
      name: ["쓰는 법", "How it works"],
      tone: "var(--desk-1)",
      body: (
        <div className="desk-grid">
          <div className="desk-head">
            <h2>{L("폴더 두 개만 복사해 오면 돼요.", "Copy two folders over. That’s the setup.")}</h2>
            <p>
              {L(
                "원본 폴더는 건드리지 않아요. 앱이 맥 안에 사본을 따로 만들어서 틀어요.",
                "Your copied folder stays untouched. The app keeps its own copy on your Mac and plays that.",
              )}
            </p>
          </div>
          <div className="wins">
            <Win title={L("1  윈도우에서 복사해요", "1  Copy from Windows")}>
              <p>{L("스팀 폴더 안에 있는 두 개를 맥으로 옮겨요.", "Two folders inside Steam go to your Mac.")}</p>
              <div className="path">
                <span className="tag">{L("배경화면", "Wallpapers")}</span>
                <code>
                  steamapps/
                  <wbr />
                  workshop/
                  <wbr />
                  content/
                  <wbr />
                  431960
                </code>
              </div>
              <div className="path">
                <span className="tag">{L("씬 배경화면을 쓸 때만", "Only for scene wallpapers")}</span>
                <code>
                  steamapps/
                  <wbr />
                  common/
                  <wbr />
                  wallpaper_engine/
                  <wbr />
                  assets
                </code>
              </div>
            </Win>
            <Win title={L("2  Scan을 눌러요", "2  Hit Scan")}>
              <p>
                {L(
                  "내 배경화면에서 431960 폴더를 고르고 Scan을 눌러요. 쓰고 싶은 걸 골라 Import Selected를 누르면 끝이에요.",
                  "In My Wallpapers, choose the 431960 folder and hit Scan. Tick the ones you want and click Import Selected.",
                )}
              </p>
              <div className="flow" aria-hidden="true">
                <span className="mbtn">Browse…</span>
                <span className="mbtn">Scan</span>
                <span className="mbtn mbtn-blue">Import Selected</span>
              </div>
            </Win>
            <Win title={L("3  누르면 바로 바탕화면이에요", "3  Click one, it's your desktop")}>
              <p>
                {L(
                  "씬은 처음 틀 때만 영상으로 만드느라 조금 기다려요. 다음부터는 바로 나와요.",
                  "A scene takes a moment the first time while it's turned into video. After that it starts right away.",
                )}
              </p>
              <RenderProgress />
            </Win>
          </div>
        </div>
      ),
    },
    {
      id: "formats",
      name: ["되는 것", "What plays"],
      tone: "var(--desk-2)",
      body: (
        <div className="desk-grid">
          <div className="desk-head">
            <h2>{L("영상도, 웹도, 씬도 틀 수 있어요.", "It plays video, web, image and scene wallpapers.")}</h2>
          </div>
          <div className="wins wins-2">
            <Win title={L("형식", "Formats")} className="win-list">
              <ul className="formats">
                {[
                  [[".mp4", ".mov", ".m4v"], ["그냥 틀어요. HEVC hev1 영상은 화질은 그대로 두고 맥이 읽을 수 있게 바꿔 둬요.", "They just play. HEVC hev1 files get rewrapped for macOS without losing quality."]],
                  [[".webm", ".mkv", ".avi"], ["맥 안에서 ffmpeg로 바꾼 다음 틀어요.", "ffmpeg converts them on your Mac first."]],
                  [["index.html"], ["마우스로 만질 수 있어요. WebGL도 돌아가요.", "They react to your mouse. WebGL works too."]],
                  [[".jpg", ".png", ".gif", ".heic"], ["움직이지 않는 그림으로 바탕화면에 띄워요.", "Shown as a still picture on the desktop."]],
                  [
                    ["scene.pkg"],
                    [
                      "간단한 씬은 시계 같은 스크립트까지 그 자리에서 돌려요. 복잡한 씬은 영상으로 만들어서 틀어요.",
                      "Simple scenes run their scripts, like clocks, live. Complex scenes are rendered to video and played.",
                    ],
                  ],
                ].map(([exts, d], i) => (
                  <li key={i}>
                    <div className="exts">
                      {exts.map((e) => (
                        <code key={e}>{e}</code>
                      ))}
                    </div>
                    <p>{L(d[0], d[1])}</p>
                  </li>
                ))}
              </ul>
            </Win>
            <Win title="scene.pkg" className="win-loop">
              <h3>{L("씬이 다시 처음으로 돌아가도 티가 안 나요.", "You won't see where a scene loops.")}</h3>
              <p>
                {L(
                  "처음 틀 때 20초짜리 영상으로 만들어 두는데, 끝 1.2초를 처음 1.2초에 겹쳐서 이어요. 만든 영상은 저장해 두고, scene.pkg가 바뀌면 새로 만들어요.",
                  "The first time, a scene becomes a 20-second video whose last 1.2 seconds blend into its first. It's saved, and made again only if scene.pkg changes.",
                )}
              </p>
              <LoopBar />
              <p className="note">
                {L(
                  "윈도우 Wallpaper Engine과 똑같지는 않아요. 파티클이나 셰이더 효과가 많은 씬은 다르게 보일 수 있어요.",
                  "It isn't the Windows app. Scenes heavy on particles or shader effects can look different.",
                )}
              </p>
            </Win>
          </div>
        </div>
      ),
    },
    {
      id: "touch",
      name: ["만지기", "Click it"],
      tone: "#000",
      body: (
        <div className="desk-video">
          <Clip className="desk-clip" src={cube} poster={cubePoster} label={L("바탕화면에서 마우스로 돌리는 큐브 배경화면", "A cube wallpaper turned with the mouse on the desktop")} />
          <div className="desk-caption">
            <p className="eyebrow">{L("재생 및 조작", "Play & Interact")}</p>
            <h2>{L("바탕화면을 마우스로 만질 수 있어요.", "You can click your wallpaper.")}</h2>
            <p>
              {L(
                "큐브를 끌면 시점이 돌고, 누르면 면이 돌아가요. 웹이랑 씬 배경화면에서 돼요. 바탕화면 아이콘을 눌러야 할 땐 메뉴바에서 끄면 돼요.",
                "Drag the cube to turn it, click to turn a face. This works on web and scene wallpapers. When you need your desktop icons, switch it off in the menu bar.",
              )}
            </p>
          </div>
        </div>
      ),
    },
    {
      id: "menu",
      name: ["메뉴바", "Menu bar"],
      tone: "var(--desk-4)",
      body: (
        <div className="desk-menu">
          <div className="mini-bar" aria-hidden="true">
            <span />
            <span className="mini-icon">
              <BarIcon />
            </span>
          </div>
          <div className="desk-menu-in">
            <div className="desk-head">
              <h2>{L("설정 창 안 열고 메뉴바에서 바꿔요.", "Change it from the menu bar, no window needed.")}</h2>
              <ul className="feats">
                {[
                  [["모니터마다 따로", "One per monitor"], ["모니터마다 다른 배경화면을 틀어요. Fit, Fill, Stretch도 모니터마다 기억해요.", "Each monitor gets its own wallpaper, and keeps its own Fit, Fill or Stretch."]],
                  [["돌아가며 틀기", "Take turns"], ["30초에서 1시간마다 다음 배경화면으로 넘어가요. 섞어서 틀 수도 있어요.", "Move to the next wallpaper every 30 seconds up to every hour, in order or shuffled."]],
                  [["화면 보호기", "Screen saver"], ["잠가 두고 자리를 비워도 화면 보호기에서 배경화면이 계속 움직여요. 보여 주려고 잠금을 풀어 둘 필요 없어요.", "Lock your Mac and walk away. The screen saver keeps the wallpaper moving, so you don't have to leave it unlocked to show it off."]],
                  [["CPU 2.35%", "2.35% CPU"], ["M2 맥에서 MP4 하나를 20초 동안 재 보니 CPU 평균 2.35%, 메모리 107.1MB였어요. 6월 초 버전에서 잰 값이에요.", "An MP4 on an M2 Mac, measured over 20 seconds: 2.35% CPU and 107.1 MB of memory on average. Early June build."]],
                  [["가려지면 멈추기", "Pause when covered"], ["켜 두면 창이 바탕화면을 덮는 동안 멈추고, 바탕화면이 보이면 이어서 틀어요.", "Turn it on and it pauses while windows cover the desktop, then picks up when you come back."]],
                  [["내 영상도 돼요", "Your own videos"], ["Wallpaper Engine이 없어도 돼요. Add Video File로 가진 영상을 고르면 그게 배경화면이에요.", "You don't need Wallpaper Engine for this. Add Video File, pick any video you have, and that's your wallpaper."]],
                ].map(([t, d], i) => (
                  <li key={i}>
                    <h3>{L(t[0], t[1])}</h3>
                    <p>{L(d[0], d[1])}</p>
                  </li>
                ))}
              </ul>
            </div>
            <div className="desk-menu-shot">
              <MenuMock />
            </div>
          </div>
        </div>
      ),
    },
  ];

  const go = (i: number) => {
    const n = (i + spaces.length) % spaces.length;
    setDir(n > active ? 1 : -1);
    setActive(n);
    return n;
  };
  const key = (e: KeyboardEvent<HTMLButtonElement>) => {
    if (e.key !== "ArrowRight" && e.key !== "ArrowLeft") return;
    e.preventDefault();
    const n = go(active + (e.key === "ArrowRight" ? 1 : -1));
    tabs.current[n]?.focus();
  };
  const s = spaces[active];

  return (
    <section className="spaces" id="spaces" aria-label={L("데스크톱", "Desktops")}>
      <div className="mc" role="tablist" aria-label={L("데스크톱", "Desktops")}>
        {spaces.map((sp, i) => (
          <button
            key={sp.id}
            ref={(el) => {
              tabs.current[i] = el;
            }}
            type="button"
            role="tab"
            id={`tab-${sp.id}`}
            aria-selected={i === active}
            aria-controls="space-panel"
            tabIndex={i === active ? 0 : -1}
            className="mc-space"
            onClick={() => go(i)}
            onKeyDown={key}
          >
            <span className="mc-thumb" style={{ background: sp.tone }} aria-hidden="true">
              {sp.id === "touch" ? (
                <img src={cubePoster} alt="" loading="lazy" decoding="async" />
              ) : (
                <>
                  <i className="tw a" />
                  <i className="tw b" />
                  {sp.id !== "menu" && <i className="tw c" />}
                </>
              )}
            </span>
            <span className="mc-name">
              {L(`데스크톱 ${i + 1}`, `Desktop ${i + 1}`)} · {L(sp.name[0], sp.name[1])}
            </span>
          </button>
        ))}
      </div>

      <div className="desk-frame" id="space-panel" role="tabpanel" aria-labelledby={`tab-${s.id}`}>
        <AnimatePresence mode="popLayout" initial={false} custom={dir}>
          <motion.div
            key={s.id}
            className="desk"
            style={{ background: s.tone }}
            custom={dir}
            variants={{
              in: (d: number) => ({ x: `${d * 18}%`, opacity: 0 }),
              on: { x: "0%", opacity: 1 },
              out: (d: number) => ({ x: `${d * -18}%`, opacity: 0 }),
            }}
            initial="in"
            animate="on"
            exit="out"
            transition={{ duration: 0.55, ease }}
          >
            {s.body}
          </motion.div>
        </AnimatePresence>
      </div>
    </section>
  );
}

export function WallpaperHome() {
  const [clean, setClean] = useState(false);
  useEffect(() => {
    if (!clean) return;
    const restore = (e: globalThis.KeyboardEvent) => {
      if (e.key === "Escape") setClean(false);
    };
    window.addEventListener("keydown", restore);
    return () => window.removeEventListener("keydown", restore);
  }, [clean]);
  const scheme = useTheme().scheme;
  const lang = useLang();
  const L = useL();
  const setLang = usePrefs((s) => s.setLang);
  const other = lang === "ko" ? "en" : "ko";

  return (
    <Root data-scheme={scheme} data-lang={lang}>
      <PageStyle $scheme={scheme} $lang={lang} />
      <a className="skip" href="#main">
        {L("본문 바로가기", "Skip to content")}
      </a>
      <MenuBar />

      <main id="main">
        <section className="hero" data-clean={clean}>
          <Clip className="hero-clip" src={desktop} small={desktopSmall} poster={desktopPoster} label={L("맥 바탕화면에서 움직이는 Wallpaper Engine 배경화면", "A Wallpaper Engine wallpaper moving on a Mac desktop")} />
          <div className="hero-shade" aria-hidden="true" />
          <button type="button" className="preview" aria-pressed={clean} onClick={() => setClean(!clean)}>
            {clean ? L("설명 보기", "Show details") : L("배경만 보기", "Just the wallpaper")}
          </button>
          <div className="hero-in" inert={clean}>
            <motion.h1 {...motionPresets.enter(0)}>
              <span className="q">
                <span className="q-mark" aria-hidden="true">
                  “
                </span>
                {L(
                  <>
                    맥에서는 월페이퍼{"\u00a0"}엔진{" "}
                    <br />
                    못{"\u00a0"}쓰잖아.”
                  </>,
                  <>
                    You can’t use Wallpaper{"\u00a0"}Engine{" "}
                    <br />
                    on a{"\u00a0"}Mac.”
                  </>,
                )}
              </span>
              <span className="a">{L("이 말이 싫어서 만들었어요.", "I got tired of hearing that, so I built this.")}</span>
            </motion.h1>
            <motion.p className="what" {...motionPresets.enter(1)}>
              {L(
                "Workshop Wallpaper Bridge는 윈도우에서 쓰던 Wallpaper Engine 배경화면을 맥 바탕화면에서 그대로 틀어 주는 무료 앱이에요.",
                "Workshop Wallpaper Bridge plays the Wallpaper Engine wallpapers you had on Windows on your Mac desktop. It's free.",
              )}
            </motion.p>
            <motion.div className="cta" {...motionPresets.enter(2)}>
              <a className="mac-btn mac-btn-blue" href={DMG} data-track="download_dmg">
                {L("DMG 내려받기", "Download the DMG")}
              </a>
              <a className="mac-btn" href={GITHUB}>
                {L("GitHub에서 보기", "View on GitHub")}
              </a>
            </motion.div>
          </div>
          <motion.p className="hero-meta" {...motionPresets.enter(3)}>
            macOS 14+ · Apple Silicon · {L("무료", "Free")} · MIT
            <br />
            {L("M2 맥에서 영상 하나 틀 때 CPU 평균 2.35%", "2.35% CPU on average playing a video on an M2 Mac")}
          </motion.p>
        </section>

        <Spaces />

        <section className="block" id="install">
          <motion.div className="install" {...motionPresets.rise}>
            <div className="install-text">
              <h2>{L("받아서 옮기고, 한 줄만 붙여 넣으면 돼요.", "Download it, drag it in, paste one line.")}</h2>
              <ol className="install-steps">
                <li>{L("DMG를 열고 앱을 응용 프로그램 폴더로 끌어 놓아요.", "Open the DMG and drag the app into Applications.")}</li>
                <li>{L("터미널에 아래 한 줄을 붙여 넣어요.", "Paste the line below into Terminal.")}</li>
                <li>{L("앱을 열면 메뉴바에 아이콘이 생겨요.", "Open the app. Its icon appears in the menu bar.")}</li>
              </ol>
              <p className="why">
                {L(
                  "아직 Apple 공증을 못 받았어요. 유료 개발자 계정이 없어서예요. 이 한 줄을 안 넣으면 macOS가 앱이 손상됐다고 해요. 이 저장소 Releases에서 받은 DMG에만 써 주세요.",
                  "The app isn't notarized yet, because there's no paid Apple Developer account behind it. Skip this line and macOS says the app is damaged. Only run it on a DMG from this repo's Releases page.",
                )}
              </p>
              <div className="cta">
                <a className="mac-btn mac-btn-blue" href={DMG} data-track="download_dmg">
                  {L("DMG 내려받기", "Download the DMG")}
                </a>
                <a className="mac-btn mac-btn-plain" href={RELEASES}>
                  {L("모든 릴리즈", "All releases")}
                </a>
              </div>
            </div>
            <div className="term">
              <div className="term-bar">
                <span className="lights" aria-hidden="true">
                  <i />
                  <i />
                  <i />
                </span>
                <span className="term-title">Terminal</span>
              </div>
              <pre>
                <code>
                  <span className="prompt">~ % </span>
                  {XATTR}
                </code>
              </pre>
              <Copy text={XATTR} />
            </div>
          </motion.div>
        </section>

        <section className="block faq-block" id="faq">
          <motion.h2 {...motionPresets.rise}>{L("자주 묻는 질문", "Questions")}</motion.h2>
          <div className="faq">
            {[
              [
                ["Wallpaper Engine이 있어야 하나요?", "Do I need Wallpaper Engine?"],
                [
                  "창작마당 배경화면을 쓰려면 있어야 해요. 배경화면과 씬 에셋은 내가 가진 윈도우 Wallpaper Engine에서 복사해 오고, 이 앱은 에셋을 받아 오지도 나눠 주지도 않아요. 가진 영상만 쓸 거면 없어도 돼요.",
                  "For Workshop wallpapers, yes. They and the scene assets come from your own copy on Windows, and the app never downloads or ships them. If you only want to use your own videos, you don't need it.",
                ],
              ],
              [
                ["모든 배경화면이 되나요?", "Does every wallpaper work?"],
                [
                  "아니요. 영상, 웹, 그림은 대부분 돼요. 씬은 확실히 되는 것만 지원해서, 효과가 복잡하면 다르게 보이거나 미리보기 그림으로 남을 수 있어요.",
                  "No. Most video, web and image wallpapers do. Scenes are supported carefully, so complex effects can look different or stay as the preview picture.",
                ],
              ],
              [
                ["원본 폴더가 바뀌나요?", "Does it change my original folder?"],
                [
                  "안 바뀌어요. 가져온 건 ~/Library/Application Support/WorkshopWallpaperBridge 에 따로 복사해 둬요. 지울 때도 이 사본이랑 만들어 둔 영상만 지워요.",
                  "No. Imports are copied to ~/Library/Application Support/WorkshopWallpaperBridge. Removing one deletes only that copy and its saved videos.",
                ],
              ],
              [
                ["내 영상도 배경화면으로 쓸 수 있나요?", "Can I use my own videos?"],
                ["돼요. 폴더를 스캔하는 대신 Add Video File을 누르면 돼요.", "Yes. Click Add Video File instead of scanning a folder."],
              ],
              [
                ["Steam에서 바로 받을 수는 없나요?", "Can it download from Steam directly?"],
                [
                  "Steam에 로그인해서 창작마당을 찾고 받는 기능을 만들고 있어요. 아직 공개 버전에 들어간다고 약속하지는 않아요.",
                  "Signing in to Steam to find and download Workshop items is being built. It isn't promised for the public release yet.",
                ],
              ],
              [
                ["공식 앱인가요?", "Is this an official app?"],
                [
                  "아니요. Valve, Steam, Wallpaper Engine과 관계없는 개인 오픈소스 프로젝트예요. Wallpaper Engine은 그 주인의 상표예요.",
                  "No. It's an independent open source project with no tie to Valve, Steam or Wallpaper Engine. Wallpaper Engine is a trademark of its owner.",
                ],
              ],
            ].map(([q, a], i) => (
              <motion.details key={i} {...motionPresets.item(i)}>
                <summary>
                  {L(q[0], q[1])}
                  <svg viewBox="0 0 12 12" aria-hidden="true">
                    <path d="M2.5 4.5 6 8l3.5-3.5" />
                  </svg>
                </summary>
                <p>{L(a[0], a[1])}</p>
              </motion.details>
            ))}
          </div>
        </section>
      </main>

      <SiteFooter
        lang={lang}
        width={1180}
        brand={
          <Link className="foot-brand" href="/wallpaper" aria-label="Workshop Wallpaper Bridge">
            <Glyph className="foot-glyph" />
            <span>Workshop Wallpaper Bridge</span>
          </Link>
        }
        line={L("윈도우에서 쓰던 Wallpaper Engine 배경화면을 맥 바탕화면에서 그대로 틀어 주는 무료 오픈소스 앱이에요.", "A free, open source app that plays the Wallpaper Engine wallpapers you had on Windows on your Mac desktop.")}
        nav={
          <>
            <a href={RELEASES}>{L("릴리즈", "Releases")}</a>
            <a href={GITHUB}>{L("소스 코드", "Source code")}</a>
            <a href={`${GITHUB}/blob/main/SECURITY.md`}>{L("보안 정책", "Security")}</a>
            <button type="button" lang={other} onClick={() => setLang(other)}>
              {lang === "ko" ? "English" : "한국어"}
            </button>
          </>
        }
        aside={<Link href="/">{L("아홀로틀이 만들어요", "Made by Axolotl")}</Link>}
      />
    </Root>
  );
}

const PageStyle = createGlobalStyle<{ $scheme: "light" | "dark"; $lang: "ko" | "en" }>`
  @font-face { font-family: "Hahmlet"; src: url("/projects/wallpaper/fonts/hahmlet.woff2") format("woff2"); font-weight: 100 900; font-display: swap; }
  html, body { overflow-x: clip; }
  html body {
    background: ${(p) => wall[p.$scheme].page};
    color: ${(p) => wall[p.$scheme].ink};
    font: 16px/1.55 ${fonts.text};
    word-break: ${(p) => (p.$lang === "ko" ? "keep-all" : "normal")};
    overflow-wrap: ${(p) => (p.$lang === "ko" ? "anywhere" : "normal")};
  }
`;

const Root = styled.div`
  ${wallCss}

  --sf: ui-sans-serif, -apple-system, BlinkMacSystemFont, "SF Pro Display", "Apple SD Gothic Neo", "Pretendard", system-ui, sans-serif;
  color: var(--ink);
  font: 16px/1.55 var(--font);
  -webkit-font-smoothing: antialiased;

  h1, h2, h3 { margin: 0; font-family: var(--sf); text-wrap: balance; }
  p { margin: 0; text-wrap: pretty; }
  ul, ol { margin: 0; padding: 0; list-style: none; }
  code, pre { font-family: var(--mono); }
  img { display: block; max-width: 100%; }
  a:focus-visible, button:focus-visible, summary:focus-visible { outline: 2px solid #79adff; outline-offset: 2px; border-radius: 6px; }

  .skip { position: absolute; left: -999px; top: 34px; z-index: 40; padding: 8px 12px; border-radius: 8px; background: var(--ink); color: var(--page); }
  .skip:focus { left: 8px; }

  /* menu bar */
  .mbar { position: fixed; inset: 0 0 auto; z-index: 30; display: flex; justify-content: space-between; align-items: center; height: 30px; padding: 0 10px; font: 500 13.5px/1 var(--sf); color: var(--menu-ink); background: color-mix(in srgb, var(--page) 78%, transparent); backdrop-filter: blur(24px) saturate(1.6); -webkit-backdrop-filter: blur(24px) saturate(1.6); box-shadow: 0 0.5px 0 var(--line-2); transition: background 0.25s, color 0.25s; }
  .mbar[data-over] { color: #fff; background: rgb(18 20 24 / 0.32); box-shadow: none; }
  .mbar-left, .mbar-right { display: flex; align-items: center; gap: 2px; min-width: 0; }
  .mbar-home { display: inline-flex; align-items: center; gap: 9px; padding: 0 10px 0 6px; height: 24px; color: inherit; text-decoration: none; white-space: nowrap; }
  .mbar-home b { font-weight: 700; }
  .mbar-glyph { width: 17px; height: 17px; color: currentColor; }
  .mi { display: inline-flex; align-items: center; height: 24px; padding: 0 9px; border: 0; border-radius: 5px; background: none; color: inherit; font: inherit; text-decoration: none; white-space: nowrap; cursor: default; }
  a.mi, button.mi { cursor: pointer; }
  a.mi:hover, button.mi:hover, .mi[aria-expanded="true"] { background: rgb(127 127 127 / 0.28); }
  .mi-strong { font-weight: 700; }
  .mi-icon { padding: 0 8px; }
  .bar-icon { width: 19px; height: 15px; }
  .clock { font-variant-numeric: tabular-nums; }
  .drop { position: relative; }
  .drop-menu { position: absolute; top: 29px; right: -60px; width: 330px; color: var(--menu-ink); font-weight: 400; }
  .drop-menu ul { background: var(--win); }

  /* hero */
  .hero { position: relative; height: 100svh; min-height: 640px; max-height: 1100px; overflow: hidden; background: #000; color: #fff; }
  .hero-clip { position: absolute; inset: 0; width: 100%; height: 100%; object-fit: cover; object-position: 50% 40%; }
  .hero-shade { position: absolute; inset: 0; background: linear-gradient(transparent 20%, rgb(0 0 0 / .42) 52%, rgb(0 0 0 / .8)); }
  .hero-in { position: absolute; inset: auto 6% clamp(38px, 6vh, 74px); text-align: center; }
  .hero-in, .hero-shade, .hero-meta { transition: opacity .32s ease; }
  .hero[data-clean="true"] :is(.hero-in, .hero-meta, .hero-shade) { opacity: 0 !important; pointer-events: none; }
  .preview { position: absolute; z-index: 1; top: 54px; right: 4%; padding: 11px 16px; border: 1px solid #ffffff59; color: white; font: 500 14px var(--sf); border-radius: 24px; background: #1118; cursor: pointer; }
  .preview:hover { background: #111b; }
  .hero .what { margin-inline: auto; text-wrap: balance; }
  .hero .cta { justify-content: center; }
  .hero .mac-btn { border-radius: 24px; height: 44px; }
  .hero .mac-btn-blue { background: #fff; color: #161516; }
  .hero .mac-btn-blue:hover { background: #eee; }
  @media (prefers-reduced-motion: reduce) {
    .hero-in, .hero-shade, .hero-meta { transition: none; }
  }
  .hero h1 { display: grid; gap: 0.5em; font-family: "Hahmlet", var(--sf); font-weight: 400; text-wrap: initial; text-shadow: 0 1px 2px rgb(0 0 0 / 0.3), 0 2px 28px rgb(0 0 0 / 0.45); }
  .hero .q { position: relative; display: block; font-size: clamp(34px, 4.45vw, 76px); font-weight: 300; line-height: 1.16; letter-spacing: -0.012em; }
  .hero .q-mark { margin-right: .06em; }
  @media (min-width: 961px) { .hero .q br { display: none; } }
  &[data-lang="en"] .hero .q { font-size: clamp(32px, 3.9vw, 64px); }
  .hero .a { display: block; text-wrap: balance; font-size: clamp(22px, 2.3vw, 34px); font-weight: 600; line-height: 1.3; letter-spacing: -0.005em; }
  .what { margin-top: 24px; max-width: 34em; font-size: clamp(16px, 1.3vw, 18px); color: rgb(255 255 255 / 0.86); text-shadow: 0 1px 12px rgb(0 0 0 / 0.5); }
  .cta { display: flex; flex-wrap: wrap; gap: 10px; margin-top: 28px; }
  .mac-btn { display: inline-flex; align-items: center; height: 38px; padding: 0 18px; border-radius: 9px; background: rgb(255 255 255 / 0.16); color: #fff; font: 500 15px var(--sf); text-decoration: none; backdrop-filter: blur(20px); -webkit-backdrop-filter: blur(20px); box-shadow: inset 0 0 0 0.5px rgb(255 255 255 / 0.25); }
  .mac-btn:hover { background: rgb(255 255 255 / 0.24); }
  .mac-btn-blue { background: #2f6fe4; box-shadow: inset 0 0.5px 0 rgb(255 255 255 / 0.3); }
  .mac-btn-blue:hover { background: #3b7af0; }
  @media (max-width: 1200px) { .hero-meta { display: none; } }
  .hero-meta { position: absolute; right: clamp(20px, 5vw, 72px); bottom: clamp(36px, 7vh, 80px); text-align: right; font: 13px/1.7 var(--sf); color: rgb(255 255 255 / 0.82); }

  /* spaces */
  .spaces { padding: clamp(72px, 9vw, 120px) clamp(12px, 3vw, 40px) 0; }
  .mc { display: flex; justify-content: center; gap: clamp(10px, 1.6vw, 22px); max-width: 1320px; margin: 0 auto 22px; overflow-x: auto; scrollbar-width: none; }
  .mc::-webkit-scrollbar { display: none; }
  .mc-space { display: flex; flex-direction: column; align-items: center; gap: 9px; flex: none; padding: 4px; border: 0; background: none; color: var(--ink-2); font: 500 12.5px var(--sf); cursor: pointer; }
  .mc-thumb { position: relative; display: block; width: clamp(120px, 13vw, 176px); aspect-ratio: 16 / 10; border-radius: 7px; overflow: hidden; box-shadow: 0 0 0 1px var(--line-2); transition: box-shadow 0.2s, transform 0.2s; }
  .mc-thumb img { width: 100%; height: 100%; object-fit: cover; }
  .mc-space:hover .mc-thumb { transform: translateY(-2px); }
  .mc-space[aria-selected="true"] { color: var(--ink); }
  .mc-space[aria-selected="true"] .mc-thumb { box-shadow: 0 0 0 2.5px var(--thumb-ring); }
  .tw { position: absolute; border-radius: 3px; background: var(--win); box-shadow: 0 0 0 0.5px var(--line-2); }
  .tw.a { left: 9%; top: 34%; width: 34%; height: 44%; }
  .tw.b { left: 47%; top: 24%; width: 26%; height: 50%; }
  .tw.c { left: 77%; top: 40%; width: 16%; height: 34%; }
  .mc-name { white-space: nowrap; }

  .desk-frame { position: relative; max-width: 1320px; margin: 0 auto; border-radius: 16px; overflow: hidden; box-shadow: 0 0 0 1px var(--line); }
  .desk { min-height: 580px; color: var(--ink); }
  .desk-grid { padding: clamp(28px, 4vw, 56px); }
  .desk-head { max-width: 720px; }
  .desk h2, .block h2 { font-family: "Hahmlet", var(--sf); font-size: clamp(28px, 3.2vw, 46px); font-weight: 400; line-height: 1.22; letter-spacing: -0.01em; }
  .desk-head > p { margin-top: 14px; max-width: 36em; font-size: 17px; color: var(--ink-2); }

  .wins { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 18px; margin-top: 40px; align-items: start; }
  .wins-2 { grid-template-columns: minmax(0, 1.15fr) minmax(0, 1fr); }
  .win { border-radius: 11px; background: var(--win); box-shadow: var(--win-edge); overflow: hidden; }
  .win:nth-child(2) { margin-top: 28px; }
  .win:nth-child(3) { margin-top: 10px; }
  .wins-2 .win:nth-child(2) { margin-top: 44px; }
  .win-bar { position: relative; display: flex; align-items: center; height: 30px; padding: 0 12px; background: var(--win-bar); border-bottom: 0.5px solid var(--line); }
  .lights { display: flex; gap: 7px; }
  .lights i { width: 11px; height: 11px; border-radius: 50%; background: #ff5f57; }
  .lights i:nth-child(2) { background: #febc2e; }
  .lights i:nth-child(3) { background: #28c840; }
  .win-title { position: absolute; left: 70px; right: 70px; text-align: center; font: 600 12.5px var(--sf); color: var(--ink-2); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .win-body { display: grid; gap: 12px; padding: 18px; font-size: 15px; }
  .win-body > p { color: var(--ink-2); }
  .win-body h3 { font-size: 20px; font-weight: 500; letter-spacing: -0.02em; line-height: 1.3; }
  .win-body .note { font-size: 13.5px; color: var(--ink-2); }
  .path { display: grid; gap: 4px; padding: 10px 12px; border-radius: 8px; background: var(--sunk); }
  .path .tag { font-size: 12px; font-weight: 600; color: var(--ink-2); }
  .path code { font-size: 12.5px; overflow-wrap: anywhere; }
  .flow { display: flex; flex-wrap: wrap; gap: 6px; }
  .mbtn { padding: 4px 11px; border-radius: 6px; background: var(--page); box-shadow: 0 0 0 0.5px var(--line-2), 0 1px 1px rgb(0 0 0 / 0.08); font: 500 13px var(--sf); }
  .mbtn-blue { background: #2f6fe4; color: #fff; box-shadow: none; }
  .formats li { display: grid; gap: 6px; padding: 12px 0; border-bottom: 0.5px solid var(--line); }
  .formats li:first-child { padding-top: 0; }
  .formats li:last-child { border-bottom: 0; padding-bottom: 0; }
  .exts { display: flex; flex-wrap: wrap; gap: 5px; }
  .exts code { padding: 2px 7px; border-radius: 5px; background: var(--sunk); font-size: 13px; }
  .formats p { color: var(--ink-2); font-size: 14.5px; }

  .desk-video { position: relative; height: 100%; min-height: 580px; color: #fff; }
  .desk-clip { position: absolute; inset: 0; width: 100%; height: 100%; object-fit: cover; }
  .desk-caption { position: absolute; left: clamp(20px, 4vw, 56px); bottom: clamp(24px, 4vw, 52px); max-width: 520px; padding: 22px 24px; border-radius: 14px; background: rgb(18 20 24 / 0.55); backdrop-filter: blur(24px) saturate(1.4); -webkit-backdrop-filter: blur(24px) saturate(1.4); }
  .desk-caption h2 { color: #fff; font-size: clamp(26px, 2.6vw, 38px); }
  .desk-caption p { margin-top: 10px; color: rgb(255 255 255 / 0.78); font-size: 15.5px; }
  .desk-caption .eyebrow { margin: 0 0 8px; color: #9cc2ff; font-size: 13px; font-weight: 600; }

  .desk-menu { min-height: 580px; }
  .mini-bar { display: flex; justify-content: space-between; align-items: center; height: 28px; padding: 0 14px; background: color-mix(in srgb, var(--page) 55%, transparent); color: var(--ink); }
  .mini-icon { display: grid; place-items: center; width: 34px; height: 22px; border-radius: 5px; background: rgb(127 127 127 / 0.28); margin-right: 290px; }
  .desk-menu-in { display: grid; grid-template-columns: minmax(0, 1fr) 380px; gap: 48px; padding: 0 clamp(28px, 4vw, 56px) clamp(28px, 4vw, 56px); }
  .desk-menu-in .desk-head { padding-top: clamp(28px, 4vw, 56px); }
  .desk-menu-shot { padding-top: 2px; }
  .feats { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 22px 28px; margin-top: 36px; }
  .feats h3 { font-size: 16px; font-weight: 600; letter-spacing: -0.01em; }
  .feats p { margin-top: 5px; color: var(--ink-2); font-size: 14.5px; }

  /* install, faq */
  .block { max-width: 1180px; margin: 0 auto; padding: clamp(96px, 12vw, 150px) 28px 0; }
  .install { display: grid; grid-template-columns: minmax(0, 1fr) minmax(0, 1.05fr); gap: 56px; align-items: center; }
  .install-steps { display: grid; gap: 10px; margin-top: 26px; counter-reset: i; }
  .install-steps li { counter-increment: i; display: flex; gap: 12px; font-size: 16.5px; }
  .install-steps li::before { content: counter(i); flex: none; display: grid; place-items: center; width: 24px; height: 24px; margin-top: 1px; border-radius: 50%; background: var(--line); font: 600 12px var(--mono); color: var(--ink-2); }
  .why { margin-top: 20px; font-size: 14.5px; color: var(--ink-2); }
  .install .mac-btn-plain { background: var(--line); color: var(--ink); box-shadow: none; backdrop-filter: none; }
  .install .mac-btn-plain:hover { background: var(--line-2); }
  .term { position: relative; border-radius: 11px; background: var(--term); color: var(--term-ink); box-shadow: 0 0 0 0.5px rgb(255 255 255 / 0.12), 0 0 0 1px rgb(0 0 0 / 0.4), var(--shadow); overflow: hidden; }
  .term-bar { position: relative; display: flex; align-items: center; height: 30px; padding: 0 12px; background: #24262b; }
  .term-title { position: absolute; left: 0; right: 0; text-align: center; font: 600 12.5px var(--sf); color: rgb(255 255 255 / 0.55); pointer-events: none; }
  .term pre { margin: 0; padding: 16px 20px 30px; font-size: 14px; line-height: 1.6; white-space: pre-wrap; overflow-wrap: anywhere; }
  .prompt { color: #8fd18f; }
  .copy { position: absolute; top: 4px; right: 8px; padding: 3px 10px; border: 0; border-radius: 7px; background: rgb(255 255 255 / 0.1); color: var(--term-ink); font: 500 12.5px var(--font); cursor: pointer; }
  .copy:hover { background: rgb(255 255 255 / 0.18); }

  .faq-block { max-width: 820px; }
  .faq { margin-top: 32px; border-top: 1px solid var(--line); }
  .faq details { border-bottom: 1px solid var(--line); }
  .faq summary { display: flex; justify-content: space-between; align-items: center; gap: 16px; padding: 20px 2px; font: 500 17.5px var(--sf); letter-spacing: -0.01em; cursor: pointer; list-style: none; }
  .faq summary::-webkit-details-marker { display: none; }
  .faq summary svg { width: 14px; height: 14px; flex: none; fill: none; stroke: var(--ink-3); stroke-width: 1.6; stroke-linecap: round; stroke-linejoin: round; transition: transform 0.25s; }
  .faq details[open] summary svg { transform: rotate(180deg); }
  .faq details p { padding: 0 2px 22px; max-width: 40em; color: var(--ink-2); }

  .foot-brand { display: inline-flex; align-items: center; gap: 10px; color: var(--ink); text-decoration: none; font-weight: 600; font-size: 15px; }
  .foot-glyph { width: 26px; height: 26px; color: var(--ink); }
  footer { margin-top: clamp(96px, 12vw, 150px); }

  @media (max-width: 1080px) {
    .wins { grid-template-columns: 1fr 1fr; }
    .wins .win:nth-child(n) { margin-top: 0; }
    .desk-menu-in { grid-template-columns: 1fr; }
    .mini-icon { margin-right: 20px; }
    .desk-menu-shot { order: -1; justify-self: end; width: 100%; max-width: 360px; }
    .desk-menu-in .desk-head { padding-top: 0; }
  }
  @media (max-width: 860px) {
    .hide-md { display: none; }
    .wins, .wins-2 { grid-template-columns: 1fr; }
    .install { grid-template-columns: 1fr; gap: 32px; }
    .hero-meta { display: none; }
  }
  @media (max-width: 720px) {
    .hide-sm { display: none; }
    .mbar-home b { display: none; }
    .clock { display: none; }
    .drop-menu { right: 0; width: min(330px, calc(100vw - 16px)); }
    .mbar { height: calc(30px + env(safe-area-inset-top)); padding: env(safe-area-inset-top) max(4px, env(safe-area-inset-right)) 0 max(4px, env(safe-area-inset-left)); }
    .mbar-home { position: relative; padding: 0 14px 0 13px; }
    a.mi, button.mi { position: relative; padding: 0 13px; }
    .mi-icon { padding: 0 12.5px; }
    .mbar-home::after, a.mi::after, button.mi::after { content: ""; position: absolute; left: 0; right: 0; top: -3px; height: 44px; }
  }
  @media (max-width: 640px) {
    .hero { min-height: 710px; }
    .hero-clip { object-position: 44% 50%; }
    .hero-shade { background: linear-gradient(transparent 5%, #0009 52%, #000d); }
    .hero-in { left: 16px; right: 16px; }
    .hero .q { font-size: clamp(24px, 7.6vw, 38px); }
    .mc { justify-content: flex-start; }
    .desk, .desk-video, .desk-menu { min-height: 560px; }
    .desk-video { min-height: 620px; }
    .desk-caption { left: 12px; right: 12px; bottom: 12px; padding: 18px; }
    .feats { grid-template-columns: 1fr; }
    .block { padding: 80px 18px 0; }
    .mac-btn { height: 44px; }
    .desk-grid { padding: 26px 16px 16px; }
    .desk-head > p { font-size: 16.5px; }
    .wins { gap: 14px; margin-top: 28px; }
    .win-body { grid-template-columns: minmax(0, 1fr); padding: 16px; }
    .win-title { left: 68px; right: 12px; text-align: left; }
    .desk-menu-in { gap: 32px; padding: 0 18px 26px; }
    .feats { gap: 22px; margin-top: 28px; }
    .formats p, .feats p, .why { font-size: 15px; }
    .copy::after { content: ""; position: absolute; inset: -4px -6px -18px; }
    .foot-brand { position: relative; }
    .foot-brand::after { content: ""; position: absolute; inset: -9px 0; }
    footer { margin-top: 64px; }
  }
  @media (max-width: 380px) {
    .hide-xs { display: none; }
  }
`;
