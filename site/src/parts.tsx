import { animate, motion, useInView, useReducedMotion } from "motion/react";
import { useEffect, useId, useRef, useState, type ReactNode } from "react";
import styled from "styled-components";

import { ease, usePrefs, type Lang } from "@axolotl/kit";

export const GITHUB = "https://github.com/3x-haust/workshop-wallpaper-bridge";
export const RELEASES = `${GITHUB}/releases`;
export const DMG = `${GITHUB}/releases/latest/download/WorkshopWallpaperBridge-macOS-arm64.dmg`;

export function useLang(): Lang {
  return usePrefs((s) => s.lang);
}

export function useL() {
  const lang = useLang();
  return <T,>(ko: T, en: T) => (lang === "ko" ? ko : en);
}

export function Glyph({ className = "glyph" }: { className?: string }) {
  const id = useId().replace(/[^a-zA-Z0-9_-]/g, "");
  return (
    <svg className={className} viewBox="0 0 64 64" aria-hidden="true">
      <defs>
        <linearGradient id={`b${id}`} x1="10" y1="12" x2="54" y2="54" gradientUnits="userSpaceOnUse">
          <stop stopColor="#9cc2ff" />
          <stop offset="1" stopColor="#3f7cf0" />
        </linearGradient>
        <linearGradient id={`s${id}`} x1="20" y1="22" x2="20" y2="52" gradientUnits="userSpaceOnUse">
          <stop stopColor="#dbe8ff" />
          <stop offset="1" stopColor="#ffffff" />
        </linearGradient>
      </defs>
      <rect x="15" y="7" width="40" height="30" rx="6" transform="rotate(12 35 22)" fill="currentColor" opacity="0.28" />
      <rect x="8" y="19" width="44" height="34" rx="6.5" fill={`url(#b${id})`} />
      <path d="M8 44.5 21 33l9 7.5 7-5.5 15 11V46.5A6.5 6.5 0 0 1 45.5 53h-31A6.5 6.5 0 0 1 8 46.5Z" fill={`url(#s${id})`} opacity="0.9" />
      <circle cx="40" cy="29" r="4" fill="#ffffff" opacity="0.92" />
    </svg>
  );
}

export function Clip({ src, poster, label, className }: { src: string; poster: string; label: string; className?: string }) {
  const reduce = useReducedMotion();
  const ref = useRef<HTMLVideoElement>(null);
  const seen = useInView(ref, { margin: "200px 0px 200px 0px" });
  useEffect(() => {
    const v = ref.current;
    if (!v || reduce) return;
    if (seen) v.play().catch(() => {});
    else v.pause();
  }, [seen, reduce]);
  if (reduce) return <img className={className} src={poster} alt={label} />;
  return <video ref={ref} className={className} src={src} poster={poster} muted loop playsInline preload="metadata" aria-label={label} />;
}

export function Display({ src, poster, label, children }: { src: string; poster: string; label: string; children?: ReactNode }) {
  return (
    <Screen>
      <img className="ambient" src={poster} alt="" aria-hidden="true" />
      <div className="bezel">
        <Clip className="glass" src={src} poster={poster} label={label} />
      </div>
      {children}
    </Screen>
  );
}

const Screen = styled.figure`
  position: relative;
  margin: 0;
  isolation: isolate;

  .ambient {
    position: absolute;
    inset: 6% 4% -2%;
    width: 92%;
    height: 96%;
    object-fit: cover;
    filter: blur(70px) saturate(1.5);
    opacity: var(--glow);
    z-index: -1;
    transform: translateZ(0);
  }
  .bezel {
    padding: clamp(6px, 0.9vw, 12px);
    border-radius: clamp(14px, 2vw, 26px);
    background: var(--bezel);
    box-shadow: inset 0 0 0 1px var(--bezel-edge), var(--shadow);
  }
  .glass {
    display: block;
    width: 100%;
    aspect-ratio: 960 / 624;
    object-fit: cover;
    border-radius: clamp(8px, 1.2vw, 15px);
    background: #000;
  }
`;

type Row =
  | { kind: "item"; ko: string; en: string; check?: boolean; sub?: [string, string]; key?: boolean }
  | { kind: "line" };

const rows: Row[] = [
  { kind: "item", ko: "설정 열기", en: "Open Settings" },
  { kind: "line" },
  { kind: "item", ko: "화면", en: "Display", sub: ["연결된 모든 화면", "All connected displays"] },
  { kind: "item", ko: "디스플레이", en: "Display", sub: ["Fill", "Fill"] },
  { kind: "item", ko: "화면 식별", en: "Identify" },
  { kind: "item", ko: "선택 화면 정지", en: "Stop selected" },
  { kind: "line" },
  { kind: "item", ko: "월페이퍼 직접 조작", en: "Interact with wallpaper", check: true },
  { kind: "item", ko: "바탕화면 아이콘과 위젯 가리기", en: "Hide desktop icons and widgets" },
  { kind: "item", ko: "로그인 시 열기", en: "Open at Login", check: true },
  { kind: "item", ko: "다른 앱에 가려지면 자동 일시정지", en: "Auto-pause Behind Apps" },
  { kind: "item", ko: "화면 보호기 애니메이션", en: "Animate Screen Saver", check: true },
  { kind: "item", ko: "업데이트 자동 확인", en: "Auto-check Updates", check: true },
  { kind: "item", ko: "재생 정지", en: "Stop Playback" },
  { kind: "line" },
  { kind: "item", ko: "라이브러리 순환 재생", en: "Rotate Library", check: true, key: true },
  { kind: "item", ko: "무작위 순환", en: "Shuffle Rotation", check: true },
  { kind: "item", ko: "다음 월페이퍼", en: "Next Wallpaper" },
  { kind: "item", ko: "순환 간격", en: "Rotate Every", sub: ["5분", "5m"] },
  { kind: "line" },
  { kind: "item", ko: "종료", en: "Quit" },
];

export function MenuMock() {
  const L = useL();
  const reduce = useReducedMotion();
  return (
    <Menu
      role="img"
      aria-label={L("Workshop Wallpaper Bridge 메뉴바 메뉴", "The Workshop Wallpaper Bridge menu bar menu")}
      initial={reduce ? false : { opacity: 0, y: -10, scale: 0.98 }}
      whileInView={{ opacity: 1, y: 0, scale: 1 }}
      viewport={{ once: true, margin: "0px 0px -120px 0px" }}
      transition={{ duration: 0.6, ease }}
    >
      <div className="bar" aria-hidden="true">
        <span className="clock">{L("오전 9:41", "9:41 AM")}</span>
        <span className="icon on">
          <Glyph className="mono" />
        </span>
      </div>
      <ul aria-hidden="true">
        {rows.map((r, i) =>
          r.kind === "line" ? (
            <li key={i} className="sep" />
          ) : (
            <li key={i} className={r.key ? "hot" : undefined}>
              <span className="chk">{r.check ? "✓" : ""}</span>
              <span className="t">{L(r.ko, r.en)}</span>
              {r.sub && (
                <span className="val">
                  {L(r.sub[0], r.sub[1])}
                  <svg viewBox="0 0 8 12">
                    <path d="M2 1.5 6.5 6 2 10.5" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round" />
                  </svg>
                </span>
              )}
            </li>
          ),
        )}
      </ul>
    </Menu>
  );
}

const Menu = styled(motion.div)`
  width: 100%;
  max-width: 360px;
  font: 13.5px/1.2 var(--font);
  color: var(--menu-ink);

  .bar {
    display: flex;
    justify-content: flex-end;
    align-items: center;
    gap: 14px;
    height: 30px;
    padding: 0 6px;
    font-size: 13px;
    font-weight: 500;
    color: var(--ink-2);
  }
  .icon {
    display: grid;
    place-items: center;
    width: 34px;
    height: 24px;
    border-radius: 6px;
  }
  .icon.on { background: var(--line-2); }
  .mono { width: 18px; height: 18px; color: var(--ink); }
  .clock { order: 2; }

  ul {
    margin: 6px 0 0 auto;
    padding: 5px;
    border-radius: 12px;
    background: var(--menu);
    backdrop-filter: blur(30px) saturate(1.8);
    -webkit-backdrop-filter: blur(30px) saturate(1.8);
    box-shadow: var(--menu-edge);
    list-style: none;
  }
  li {
    display: flex;
    align-items: center;
    height: 24px;
    padding: 0 9px 0 4px;
    border-radius: 6px;
    white-space: nowrap;
  }
  li.hot { background: #2f6fe4; color: #fff; }
  li.hot .val { color: rgb(255 255 255 / 0.85); }
  .chk { width: 18px; text-align: center; font-size: 12px; }
  .t { flex: 1; overflow: hidden; text-overflow: ellipsis; }
  .val { display: inline-flex; align-items: center; gap: 8px; margin-left: 18px; color: var(--menu-dim); }
  .val svg { width: 7px; height: 11px; }
  .sep { height: 1px; margin: 5px 10px; padding: 0; background: var(--menu-line); border-radius: 0; }
`;

export function RenderProgress() {
  const L = useL();
  const reduce = useReducedMotion();
  const ref = useRef<HTMLDivElement>(null);
  const seen = useInView(ref, { once: true, margin: "0px 0px -80px 0px" });
  const [pct, setPct] = useState(reduce ? 100 : 0);
  useEffect(() => {
    if (!seen || reduce) return;
    const c = animate(0, 100, { duration: 3.2, ease: [0.4, 0, 0.2, 1], delay: 0.3, onUpdate: (v) => setPct(Math.round(v)) });
    return () => c.stop();
  }, [seen, reduce]);
  const done = pct >= 100;
  return (
    <Progress ref={ref}>
      <div className="row">
        <span className="dot" data-done={done ? "" : undefined} />
        <span className="label">{done ? L("캐시에 저장됨 · 다음부터 바로 재생", "Cached · plays instantly next time") : `Rendering scene to video… ${pct}%`}</span>
      </div>
      <div className="track">
        <div className="fill" style={{ width: `${pct}%` }} />
      </div>
    </Progress>
  );
}

const Progress = styled.div`
  display: grid;
  gap: 10px;
  padding: 14px 16px;
  border-radius: 12px;
  background: var(--term);
  color: var(--term-ink);
  font: 12.5px/1.3 var(--mono);

  .row { display: flex; align-items: center; gap: 9px; min-height: 17px; }
  .dot { width: 7px; height: 7px; border-radius: 50%; background: #f5b74e; flex: none; }
  .dot[data-done] { background: #5fd38d; }
  .label { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .track { height: 4px; border-radius: 4px; background: rgb(255 255 255 / 0.1); overflow: hidden; }
  .fill { height: 100%; border-radius: 4px; background: #79adff; }
`;

export function LoopBar() {
  const L = useL();
  const reduce = useReducedMotion();
  return (
    <Loop aria-label={L("20초 반복 영상, 끝 1.2초가 처음 1.2초로 겹쳐 넘어가요", "A 20-second loop whose last 1.2 seconds crossfade into its first 1.2 seconds")} role="img">
      <div className="strip">
        <span className="fade a" />
        <span className="fade b" />
        {!reduce && (
          <motion.span
            className="head"
            initial={{ left: "0%" }}
            animate={{ left: "100%" }}
            transition={{ duration: 6, ease: "linear", repeat: Infinity }}
          />
        )}
      </div>
      <div className="ticks" aria-hidden="true">
        <span>0s</span>
        <span>10s</span>
        <span>20s</span>
      </div>
      <div className="legend" aria-hidden="true">
        <span>
          <i /> {L("겹쳐 넘어가는 1.2초", "1.2 s crossfade")}
        </span>
        <span className="loop">↺ {L("다시 처음으로", "back to start")}</span>
      </div>
    </Loop>
  );
}

const Loop = styled.div`
  .strip {
    position: relative;
    height: 44px;
    border-radius: 10px;
    background:
      repeating-linear-gradient(90deg, transparent 0 calc(5% - 1px), var(--line) calc(5% - 1px) 5%),
      var(--sunk);
    overflow: hidden;
  }
  .fade { position: absolute; top: 0; bottom: 0; width: 6%; opacity: 0.85; }
  .fade.a { left: 0; background: linear-gradient(90deg, var(--accent), color-mix(in srgb, var(--accent) 10%, transparent)); }
  .fade.b { right: 0; background: linear-gradient(90deg, color-mix(in srgb, var(--accent) 10%, transparent), var(--accent)); }
  .head { position: absolute; top: 6px; bottom: 6px; width: 2px; margin-left: -1px; border-radius: 2px; background: var(--ink); }
  .ticks { display: flex; justify-content: space-between; margin-top: 8px; font: 12px var(--mono); color: var(--ink-3); }
  .legend { display: flex; justify-content: space-between; margin-top: 14px; font-size: 13.5px; color: var(--ink-2); }
  .legend i { display: inline-block; width: 10px; height: 10px; margin-right: 6px; border-radius: 3px; background: var(--accent); vertical-align: -1px; }
  .loop { font-family: var(--mono); font-size: 12.5px; }
`;

export function Copy({ text }: { text: string }) {
  const L = useL();
  const [done, setDone] = useState(false);
  return (
    <button
      type="button"
      className="copy"
      onClick={() => {
        navigator.clipboard?.writeText(text).then(() => {
          setDone(true);
          setTimeout(() => setDone(false), 1600);
        });
      }}
    >
      {done ? L("복사됨", "Copied") : L("복사", "Copy")}
    </button>
  );
}
