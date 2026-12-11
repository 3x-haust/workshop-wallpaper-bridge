import { motion } from "motion/react";
import styled, { createGlobalStyle, useTheme } from "styled-components";

import { fonts, Link, motionPresets, SiteFooter, usePrefs } from "@axolotl/kit";

import cubePoster from "./assets/cube-poster.webp";
import cube from "./assets/cube.mp4";
import desktopPoster from "./assets/desktop-poster.webp";
import desktop from "./assets/desktop.mp4";
import { wall, wallCss } from "./design";
import { Clip, Copy, Display, DMG, GITHUB, Glyph, LoopBar, MenuMock, RELEASES, RenderProgress, useL, useLang } from "./parts";

const XATTR = `xattr -r -d com.apple.quarantine "/Applications/Workshop Wallpaper Bridge.app"`;

export function WallpaperHome() {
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

      <header className="top">
        <div className="top-in">
          <Link className="brand" href="/wallpaper" aria-label="Workshop Wallpaper Bridge">
            <Glyph className="brand-glyph" />
            <span>Workshop Wallpaper Bridge</span>
          </Link>
          <nav className="nav" aria-label={L("사이트", "Site")}>
            <Link className="hide-sm" href="#how">
              {L("쓰는 법", "How it works")}
            </Link>
            <Link className="hide-sm" href="#formats">
              {L("되는 것", "What plays")}
            </Link>
            <Link className="hide-sm" href="#faq">
              {L("질문", "FAQ")}
            </Link>
            <a className="hide-md" href={GITHUB}>
              GitHub
            </a>
            <button type="button" className="lang" lang={other} onClick={() => setLang(other)}>
              {lang === "ko" ? "EN" : "한국어"}
            </button>
            <a className="btn btn-sm" href={DMG}>
              {L("다운로드", "Download")}
            </a>
          </nav>
        </div>
      </header>

      <main id="main">
        <section className="hero">
          <motion.p className="meta" {...motionPresets.enter(0)}>
            <span>macOS 14+</span>
            <span>Apple Silicon</span>
            <span>{L("무료", "Free")}</span>
            <span>{L("오픈소스 · MIT", "Open source · MIT")}</span>
          </motion.p>
          <motion.h1 {...motionPresets.enter(1)}>
            {L(
              <>
                맥으로 옮겨도
                <br />
                배경화면은 그대로예요.
              </>,
              <>
                Your wallpapers
                <br />
                come with you to the Mac.
              </>,
            )}
          </motion.h1>
          <motion.p className="what" {...motionPresets.enter(2)}>
            {L(
              "Workshop Wallpaper Bridge는 Wallpaper Engine 배경화면을 맥 바탕화면에서 틀어 주는 무료 앱이에요.",
              "Workshop Wallpaper Bridge is a free Mac app that plays Wallpaper Engine wallpapers on your desktop.",
            )}
          </motion.p>
          <motion.p className="lede" {...motionPresets.enter(2)}>
            {L(
              "윈도우 PC에서 431960 폴더를 복사해 와요. Scan을 누르고 하나 고르면, 맥 바탕화면에서 바로 움직여요.",
              "Copy the 431960 folder from your Windows PC. Hit Scan, pick one, and it starts moving on your desktop.",
            )}
          </motion.p>
          <motion.div className="cta" {...motionPresets.enter(3)}>
            <a className="btn btn-lg" href={DMG} data-track="download_dmg">
              <svg className="btn-ico" viewBox="0 0 16 16" aria-hidden="true">
                <path d="M8 2.5v8M4.5 7 8 10.5 11.5 7M3 13.5h10" />
              </svg>
              {L("DMG 내려받기", "Download the DMG")}
            </a>
            <a className="btn btn-lg btn-quiet" href={GITHUB}>
              {L("GitHub에서 보기", "View on GitHub")}
            </a>
          </motion.div>
          <motion.p className="fine" {...motionPresets.enter(4)}>
            {L("Dock에는 안 뜨고 메뉴바에만 있어요.", "It sits in the menu bar, not the Dock.")}
          </motion.p>

          <motion.div className="stage" initial={{ opacity: 0, y: 40 }} animate={{ opacity: 1, y: 0 }} transition={{ duration: 1, delay: 0.35, ease: [0.22, 1, 0.36, 1] }}>
            <Display src={desktop} poster={desktopPoster} label={L("맥 바탕화면에서 움직이는 Wallpaper Engine 배경화면", "A Wallpaper Engine wallpaper moving on a Mac desktop")} />
          </motion.div>
        </section>

        <section className="block" id="how">
          <motion.div className="head" {...motionPresets.rise}>
            <p className="eyebrow">{L("쓰는 법", "How it works")}</p>
            <h2>{L("폴더 두 개만 복사해 오면 돼요.", "Copy two folders over. That's the setup.")}</h2>
            <p className="sub">
              {L(
                "복사해 온 폴더는 그대로 둬요. 앱은 맥 안에 사본을 따로 만들어서 틀어요.",
                "The folder you copied stays as it is. The app keeps its own copy on your Mac and plays that.",
              )}
            </p>
          </motion.div>

          <ol className="steps">
            <motion.li className="step" {...motionPresets.item(0)}>
              <span className="n">1</span>
              <h3>{L("윈도우에서 복사해요", "Copy from Windows")}</h3>
              <p>{L("스팀 폴더 안에 있는 두 개를 맥으로 옮겨요.", "Two folders inside Steam go to your Mac.")}</p>
              <div className="paths">
                <div className="path">
                  <span className="tag">{L("배경화면", "Wallpapers")}</span>
                  <code>steamapps/<wbr />workshop/<wbr />content/<wbr />431960</code>
                </div>
                <div className="path">
                  <span className="tag">{L("씬 배경화면을 쓸 때만", "Only for scene wallpapers")}</span>
                  <code>steamapps/<wbr />common/<wbr />wallpaper_engine/<wbr />assets</code>
                </div>
              </div>
            </motion.li>
            <motion.li className="step" {...motionPresets.item(1)}>
              <span className="n">2</span>
              <h3>{L("Scan을 눌러요", "Hit Scan")}</h3>
              <p>
                {L(
                  "내 배경화면에서 431960 폴더를 고르고 Scan을 눌러요. 쓰고 싶은 걸 골라 Import Selected를 누르면 끝이에요.",
                  "In My Wallpapers, choose the 431960 folder and hit Scan. Tick the ones you want and click Import Selected.",
                )}
              </p>
              <div className="flow" aria-hidden="true">
                <span className="mbtn">Browse…</span>
                <span className="arrow">→</span>
                <span className="mbtn">Scan</span>
                <span className="arrow">→</span>
                <span className="mbtn mbtn-blue">Import Selected</span>
              </div>
            </motion.li>
            <motion.li className="step" {...motionPresets.item(2)}>
              <span className="n">3</span>
              <h3>{L("누르면 바로 바탕화면이에요", "Click one, it's your desktop")}</h3>
              <p>
                {L(
                  "씬은 처음 틀 때만 영상으로 만드느라 조금 기다려요. 다음부터는 바로 나와요.",
                  "A scene takes a moment the first time while it's turned into video. After that it starts right away.",
                )}
              </p>
              <RenderProgress />
            </motion.li>
          </ol>
        </section>

        <section className="block" id="formats">
          <motion.div className="head" {...motionPresets.rise}>
            <p className="eyebrow">{L("되는 것", "What plays")}</p>
            <h2>{L("영상도, 웹도, 씬도 틀 수 있어요.", "It plays video, web, image and scene wallpapers.")}</h2>
          </motion.div>

          <motion.ul className="formats" {...motionPresets.rise}>
            <li>
              <div className="exts">
                <code>.mp4</code>
                <code>.mov</code>
                <code>.m4v</code>
              </div>
              <p>{L("그냥 틀어요. HEVC hev1 영상은 화질은 그대로 두고 맥이 읽을 수 있게 바꿔 둬요.", "They just play. HEVC hev1 files get rewrapped for macOS without losing quality.")}</p>
              <span className="res">{L("바로 틀어요", "Plays as is")}</span>
            </li>
            <li>
              <div className="exts">
                <code>.webm</code>
                <code>.mkv</code>
                <code>.avi</code>
              </div>
              <p>{L("맥 안에서 ffmpeg로 바꾼 다음 틀어요.", "ffmpeg converts them on your Mac first.")}</p>
              <span className="res">{L("바꿔서 틀어요", "Converted first")}</span>
            </li>
            <li>
              <div className="exts">
                <code>index.html</code>
              </div>
              <p>{L("마우스로 만질 수 있어요. WebGL도 돌아가요.", "They react to your mouse. WebGL works too.")}</p>
              <span className="res">{L("만질 수 있어요", "Clickable")}</span>
            </li>
            <li>
              <div className="exts">
                <code>.jpg</code>
                <code>.png</code>
                <code>.gif</code>
                <code>.heic</code>
              </div>
              <p>{L("움직이지 않는 그림으로 바탕화면에 띄워요.", "Shown as a still picture on the desktop.")}</p>
              <span className="res">{L("그림으로 띄워요", "Still")}</span>
            </li>
            <li>
              <div className="exts">
                <code>scene.pkg</code>
              </div>
              <p>
                {L(
                  "간단한 씬은 시계 같은 스크립트까지 그 자리에서 돌려요. 복잡한 씬은 영상으로 만들어서 틀어요.",
                  "Simple scenes run their scripts live. Complex scenes are rendered to video and played.",
                )}
              </p>
              <span className="res">{L("씬마다 달라요", "Depends on the scene")}</span>
            </li>
          </motion.ul>

          <div className="split">
            <motion.div className="split-text" {...motionPresets.rise}>
              <h3>{L("씬이 다시 처음으로 돌아가도 티가 안 나요.", "You won't see where a scene loops.")}</h3>
              <p>
                {L(
                  "처음 틀 때 20초짜리 영상으로 만들어 두는데, 끝 1.2초를 처음 1.2초에 겹쳐서 이어요. 만든 영상은 저장해 두고, scene.pkg가 바뀌면 새로 만들어요.",
                  "The first time, a scene becomes a 20-second video whose last 1.2 seconds blend into its first. It's saved, and made again only if scene.pkg changes.",
                )}
              </p>
              <p className="note">
                {L(
                  "윈도우 Wallpaper Engine과 똑같지는 않아요. 파티클이나 셰이더 효과가 많은 씬은 다르게 보일 수 있어요.",
                  "It isn't the Windows app. Scenes heavy on particles or shader effects can look different.",
                )}
              </p>
            </motion.div>
            <motion.div className="split-visual panel-box" {...motionPresets.rise}>
              <LoopBar />
            </motion.div>
          </div>
        </section>

        <section className="block touch">
          <div className="touch-in">
            <motion.div className="touch-text" {...motionPresets.rise}>
              <p className="eyebrow">{L("재생 및 조작", "Play & Interact")}</p>
              <h2>{L("바탕화면을 마우스로 만질 수 있어요.", "You can click your wallpaper.")}</h2>
              <p className="sub">
                {L(
                  "큐브를 끌면 시점이 돌고, 누르면 면이 돌아가요. 웹이랑 씬 배경화면에서 돼요. 바탕화면 아이콘을 눌러야 할 땐 메뉴바에서 끄면 돼요.",
                  "Drag the cube to turn it, click to turn a face. This works on web and scene wallpapers. When you need your desktop icons, switch it off in the menu bar.",
                )}
              </p>
            </motion.div>
            <motion.div className="touch-visual" {...motionPresets.rise}>
              <Clip className="cube" src={cube} poster={cubePoster} label={L("바탕화면에서 마우스로 돌리는 큐브 배경화면", "A cube wallpaper turned with the mouse on the desktop")} />
            </motion.div>
          </div>
        </section>

        <section className="block" id="menu">
          <div className="menu-grid">
            <div className="menu-copy">
              <motion.div {...motionPresets.rise}>
                <p className="eyebrow">{L("메뉴바", "Menu bar")}</p>
                <h2>{L("설정 창 안 열고 메뉴바에서 바꿔요.", "Change it from the menu bar, no window needed.")}</h2>
              </motion.div>
              <ul className="feats">
                {[
                  [
                    ["모니터마다 따로", "One per monitor"],
                    [
                      "모니터마다 다른 배경화면을 틀어요. Fit, Fill, Stretch도 모니터마다 기억해요.",
                      "Each monitor gets its own wallpaper, and keeps its own Fit, Fill or Stretch.",
                    ],
                  ],
                  [
                    ["돌아가며 틀기", "Take turns"],
                    ["30초에서 1시간마다 다음 배경화면으로 넘어가요. 섞어서 틀 수도 있어요.", "Move to the next wallpaper every 30 seconds up to every hour, in order or shuffled."],
                  ],
                  [
                    ["화면 보호기", "Screen saver"],
                    ["화면 보호기에서도 영상 배경화면이 움직여요.", "Video wallpapers keep moving in the screen saver."],
                  ],
                  [
                    ["가려지면 멈추기", "Pause when covered"],
                    ["켜 두면 창이 바탕화면을 덮는 동안 멈춰요. 소리는 처음엔 꺼져 있어요.", "Turn it on and it pauses while windows cover it. Sound starts off."],
                  ],
                  [
                    ["위젯 고칠 때도", "While you edit widgets"],
                    [
                      "macOS 26부터는 위젯을 고치는 동안에도 배경화면이 계속 움직여요.",
                      "On macOS 26 and later, the wallpaper keeps moving while you edit widgets.",
                    ],
                  ],
                ].map(([t, d], i) => (
                  <motion.li key={i} {...motionPresets.item(i)}>
                    <h3>{L(t[0], t[1])}</h3>
                    <p>{L(d[0], d[1])}</p>
                  </motion.li>
                ))}
              </ul>
            </div>
            <div className="menu-visual">
              <MenuMock />
            </div>
          </div>
        </section>

        <section className="block" id="install">
          <motion.div className="install" {...motionPresets.rise}>
            <div className="install-text">
              <p className="eyebrow">{L("설치", "Install")}</p>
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
            </div>
            <div className="term">
              <div className="term-bar" aria-hidden="true">
                <i />
                <i />
                <i />
              </div>
              <pre>
                <code>
                  <span className="prompt">$ </span>
                  {XATTR}
                </code>
              </pre>
              <Copy text={XATTR} />
            </div>
          </motion.div>
          <motion.div className="cta cta-center" {...motionPresets.rise}>
            <a className="btn btn-lg" href={DMG} data-track="download_dmg">
              {L("DMG 내려받기", "Download the DMG")}
            </a>
            <a className="btn btn-lg btn-quiet" href={RELEASES}>
              {L("모든 릴리즈", "All releases")}
            </a>
          </motion.div>
        </section>

        <section className="block narrow" id="faq">
          <motion.h2 {...motionPresets.rise}>{L("자주 묻는 질문", "Questions")}</motion.h2>
          <div className="faq">
            {[
              [
                ["Wallpaper Engine이 있어야 하나요?", "Do I need Wallpaper Engine?"],
                [
                  "네. 배경화면과 씬에 쓰는 에셋은 내가 가진 윈도우 Wallpaper Engine에서 복사해 와야 해요. 이 앱은 에셋을 받아 오지도, 같이 나눠 주지도 않아요.",
                  "Yes. The wallpapers and the scene assets come from your own copy on Windows. The app never downloads or ships them.",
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
            <Glyph className="brand-glyph" />
            <span>Workshop Wallpaper Bridge</span>
          </Link>
        }
        line={L("Wallpaper Engine 배경화면을 맥 바탕화면에서 틀어 주는 무료 오픈소스 앱이에요.", "A free, open source app that plays Wallpaper Engine wallpapers on your Mac desktop.")}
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

  color: var(--ink);
  font: 16px/1.55 var(--font);
  -webkit-font-smoothing: antialiased;

  h1, h2, h3 { margin: 0; text-wrap: balance; }
  p { margin: 0; text-wrap: pretty; }
  ul, ol { margin: 0; padding: 0; list-style: none; }
  code, pre { font-family: var(--mono); }
  img { display: block; max-width: 100%; }
  a:focus-visible, button:focus-visible, summary:focus-visible { outline: 2px solid var(--accent); outline-offset: 3px; border-radius: 8px; }

  .skip { position: absolute; left: -999px; top: 8px; z-index: 30; padding: 8px 12px; border-radius: 8px; background: var(--ink); color: var(--page); }
  .skip:focus { left: 8px; }

  .top { position: sticky; top: 0; z-index: 20; background: var(--bar); backdrop-filter: saturate(1.6) blur(18px); -webkit-backdrop-filter: saturate(1.6) blur(18px); box-shadow: 0 1px 0 var(--line); }
  .top-in { display: flex; align-items: center; justify-content: space-between; max-width: 1240px; height: 56px; margin: 0 auto; padding: 0 28px; }
  .brand, .foot-brand { display: inline-flex; align-items: center; gap: 10px; color: var(--ink); text-decoration: none; font-weight: 600; font-size: 15px; letter-spacing: -0.01em; }
  .brand-glyph { width: 26px; height: 26px; color: var(--ink); flex: none; }
  .nav { display: flex; align-items: center; gap: 2px; }
  .nav > a:not(.btn), .nav .lang { padding: 6px 11px; border: 0; border-radius: 8px; background: none; color: var(--ink-2); font: inherit; font-size: 14px; text-decoration: none; cursor: pointer; }
  .nav > a:not(.btn):hover, .nav .lang:hover { color: var(--ink); background: var(--line); }
  .nav .btn { margin-left: 8px; }

  .btn { display: inline-flex; align-items: center; justify-content: center; gap: 8px; height: 42px; padding: 0 20px; border-radius: 999px; background: var(--accent); color: var(--on-accent); font-size: 15px; font-weight: 600; text-decoration: none; white-space: nowrap; transition: filter 0.15s, background 0.15s; }
  .btn:hover { filter: brightness(1.08); }
  .btn-sm { height: 32px; padding: 0 14px; font-size: 13.5px; }
  .btn-lg { height: 50px; padding: 0 24px; font-size: 16px; }
  .btn-quiet { background: var(--line); color: var(--ink); }
  .btn-quiet:hover { background: var(--line-2); filter: none; }
  .btn-ico { width: 16px; height: 16px; fill: none; stroke: currentColor; stroke-width: 1.8; stroke-linecap: round; stroke-linejoin: round; }
  .cta { display: flex; flex-wrap: wrap; justify-content: center; gap: 10px; }

  main { overflow: clip; }

  .hero { max-width: 1240px; margin: 0 auto; padding: clamp(64px, 9vw, 120px) 28px 0; text-align: center; }
  .meta { display: inline-flex; flex-wrap: wrap; justify-content: center; gap: 6px; margin-bottom: 28px; }
  .meta span { padding: 5px 11px; border-radius: 999px; background: var(--line); color: var(--ink-2); font-size: 13px; font-weight: 500; }
  .hero h1 { font-family: var(--display); font-size: clamp(38px, 6vw, 78px); font-weight: 700; line-height: 1.02; letter-spacing: -0.045em; }
  &[data-lang="ko"] .hero h1 { line-height: 1.14; letter-spacing: -0.035em; }
  .what { max-width: 32em; margin: 26px auto 0; font-size: clamp(17px, 1.5vw, 20px); font-weight: 500; color: var(--ink); }
  .lede { max-width: 32em; margin: 8px auto 34px; font-size: clamp(17px, 1.5vw, 20px); color: var(--ink-2); }
  .fine { margin-top: 16px; font-size: 13.5px; color: var(--ink-3); }
  .stage { max-width: 1120px; margin: clamp(56px, 7vw, 88px) auto 0; }

  .block { max-width: 1180px; margin: 0 auto; padding: clamp(96px, 12vw, 160px) 28px 0; }
  .block.narrow { max-width: 820px; }
  .head { max-width: 760px; margin-bottom: 48px; }
  .eyebrow { margin-bottom: 14px; color: var(--accent); font-size: 14px; font-weight: 600; }
  .block h2 { font-family: var(--display); font-size: clamp(32px, 3.8vw, 52px); font-weight: 700; line-height: 1.08; letter-spacing: -0.04em; }
  &[data-lang="ko"] .block h2 { line-height: 1.22; letter-spacing: -0.03em; }
  .sub { margin-top: 18px; max-width: 36em; font-size: 18px; color: var(--ink-2); }

  .steps { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 16px; counter-reset: s; }
  .step { display: flex; flex-direction: column; gap: 10px; padding: 28px; border-radius: 22px; background: var(--panel); box-shadow: inset 0 0 0 1px var(--line); }
  .step .n { display: grid; place-items: center; width: 28px; height: 28px; margin-bottom: 8px; border-radius: 50%; background: var(--accent-soft); color: var(--accent); font: 600 13px var(--mono); }
  .step h3 { font-size: 19px; font-weight: 650; letter-spacing: -0.02em; }
  .step > p { color: var(--ink-2); font-size: 15px; }
  .step > :last-child { margin-top: auto; }
  .paths { display: grid; gap: 8px; padding-top: 14px; }
  .path { display: grid; gap: 6px; padding: 12px 14px; border-radius: 12px; background: var(--sunk); }
  .path .tag { font-size: 12px; font-weight: 600; color: var(--ink-3); }
  .path code { font-size: 12.5px; color: var(--ink); overflow-wrap: anywhere; }
  .flow { display: flex; flex-wrap: wrap; align-items: center; gap: 6px; padding: 18px 14px; border-radius: 12px; background: var(--sunk); }
  .mbtn { padding: 4px 11px; border-radius: 6px; background: var(--panel); box-shadow: 0 0 0 0.5px var(--line-2), 0 1px 1px rgb(0 0 0 / 0.08); font-size: 13px; font-weight: 500; }
  .mbtn-blue { background: #2f6fe4; color: #fff; box-shadow: none; }
  .arrow { color: var(--ink-3); font-size: 13px; }

  .formats { border-top: 1px solid var(--line); }
  .formats li { display: grid; grid-template-columns: minmax(0, 0.9fr) minmax(0, 1.5fr) auto; align-items: center; gap: 28px; padding: 24px 4px; border-bottom: 1px solid var(--line); }
  .exts { display: flex; flex-wrap: wrap; gap: 6px; }
  .exts code { padding: 4px 9px; border-radius: 7px; background: var(--sunk); font-size: 14px; }
  .formats p { color: var(--ink-2); }
  .res { justify-self: end; padding: 5px 12px; border-radius: 999px; background: var(--accent-soft); color: var(--accent); font-size: 13px; font-weight: 600; white-space: nowrap; }

  .split { display: grid; grid-template-columns: minmax(0, 1fr) minmax(0, 1.1fr); gap: 56px; align-items: center; margin-top: 72px; }
  .split-text h3 { font-family: var(--display); font-size: clamp(22px, 2vw, 28px); font-weight: 650; letter-spacing: -0.025em; line-height: 1.25; }
  .split-text p { margin-top: 14px; color: var(--ink-2); }
  .split-text .note { font-size: 14.5px; color: var(--ink-3); }
  .panel-box { padding: 32px; border-radius: 22px; background: var(--panel); box-shadow: inset 0 0 0 1px var(--line); }

  .touch-in { display: grid; grid-template-columns: minmax(0, 0.9fr) minmax(0, 1.1fr); gap: 64px; align-items: center; }
  .cube { width: 100%; aspect-ratio: 800 / 500; object-fit: cover; border-radius: 22px; box-shadow: inset 0 0 0 1px var(--line), var(--shadow); background: #000; }

  .menu-grid { display: grid; grid-template-columns: minmax(0, 1fr) 380px; gap: 72px; align-items: start; }
  .feats { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 28px 32px; margin-top: 44px; }
  .feats h3 { font-size: 16.5px; font-weight: 650; letter-spacing: -0.01em; }
  .feats p { margin-top: 6px; color: var(--ink-2); font-size: 15px; }
  .menu-visual { position: sticky; top: 96px; display: flex; justify-content: flex-end; padding: 22px; border-radius: 26px; background: var(--sunk); }

  .install { display: grid; grid-template-columns: minmax(0, 1fr) minmax(0, 1.05fr); gap: 56px; align-items: center; }
  .install-steps { display: grid; gap: 10px; margin-top: 26px; counter-reset: i; }
  .install-steps li { counter-increment: i; display: flex; gap: 12px; font-size: 16.5px; }
  .install-steps li::before { content: counter(i); flex: none; display: grid; place-items: center; width: 24px; height: 24px; margin-top: 1px; border-radius: 50%; background: var(--line); font: 600 12px var(--mono); color: var(--ink-2); }
  .why { margin-top: 22px; font-size: 14.5px; color: var(--ink-3); }
  .term { position: relative; border-radius: 16px; background: var(--term); color: var(--term-ink); box-shadow: inset 0 0 0 1px rgb(255 255 255 / 0.06), var(--shadow); overflow: hidden; }
  .term-bar { display: flex; gap: 7px; padding: 13px 14px; }
  .term-bar i { width: 11px; height: 11px; border-radius: 50%; background: rgb(255 255 255 / 0.16); }
  .term pre { margin: 0; padding: 8px 22px 30px; font-size: 14px; line-height: 1.6; white-space: pre-wrap; overflow-wrap: anywhere; }
  .prompt { color: #79adff; }
  .copy { position: absolute; top: 8px; right: 10px; padding: 5px 11px; border: 0; border-radius: 7px; background: rgb(255 255 255 / 0.1); color: var(--term-ink); font: 500 12.5px var(--font); cursor: pointer; }
  .copy:hover { background: rgb(255 255 255 / 0.18); }
  .cta-center { margin-top: 56px; }

  .faq { margin-top: 36px; border-top: 1px solid var(--line); }
  .faq details { border-bottom: 1px solid var(--line); }
  .faq summary { display: flex; justify-content: space-between; align-items: center; gap: 16px; padding: 22px 2px; font-size: 17.5px; font-weight: 600; letter-spacing: -0.01em; cursor: pointer; list-style: none; }
  .faq summary::-webkit-details-marker { display: none; }
  .faq summary svg { width: 14px; height: 14px; flex: none; fill: none; stroke: var(--ink-3); stroke-width: 1.6; stroke-linecap: round; stroke-linejoin: round; transition: transform 0.25s; }
  .faq details[open] summary svg { transform: rotate(180deg); }
  .faq details p { padding: 0 2px 24px; max-width: 40em; color: var(--ink-2); }

  footer { margin-top: clamp(96px, 12vw, 160px); }

  @media (max-width: 1040px) {
    .steps { grid-template-columns: 1fr; }
    .step > :last-child { margin-top: 8px; }
    .menu-grid { grid-template-columns: 1fr; gap: 40px; }
    .menu-visual { position: static; justify-content: center; }
  }
  @media (max-width: 960px) {
    .top-in { padding: 0 20px; }
    .hide-md { display: none; }
    .split, .touch-in, .install { grid-template-columns: 1fr; gap: 36px; }
    .formats li { grid-template-columns: 1fr auto; gap: 10px 20px; }
    .formats p { grid-column: 1 / -1; grid-row: 2; }
    .res { grid-row: 1; grid-column: 2; }
  }
  @media (max-width: 720px) {
    .hide-sm { display: none; }
    .brand span { display: none; }
  }
  @media (max-width: 640px) {
    .hero, .block { padding-left: 18px; padding-right: 18px; }
    .block { padding-top: 88px; }
    .feats { grid-template-columns: 1fr; }
    .step { padding: 22px; }
    .panel-box { padding: 22px; }
    .menu-visual { padding: 14px; }
    .lede br { display: none; }
  }
`;
