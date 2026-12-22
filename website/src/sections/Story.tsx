import { useEffect, useRef, useState, type CSSProperties } from 'react';
import { DOWNLOAD_URL, REPO_URL } from '../hooks/useLatestRelease';
import MacBook from '../components/MacBook';

/* The page's one big moment: a MacBook that opens as you arrive, then, as
   you scroll, moves in on the notch and steps through what NotchTune shows
   there. Every picture on the screen is a real capture of the app (made by
   `SiteCaptureTests` at 2x), placed at its true size in macOS points. */

type LayerId = 'pill-working' | 'agents' | 'pill-waiting' | 'summary' | 'usage' | 'music' | 'vitals' | 'tools' | 'shelf' | 'myspace' | 'mirror' | 'pill-meeting' | 'meeting' | 'settings';

// w/h in points; `top` is where the image sits on the screen (the island
// hangs from the very top, the Settings window sits under the menu bar).
// The closed pills' wings are uneven, so `dx` puts their notch gap on the
// notch: how far the image's centre sits from the screen's.
const LAYERS: { id: LayerId; src: string; w: number; h: number; top?: number; dx?: number; alt: string }[] = [
  { id: 'pill-working', src: 'pill-working', w: 468, h: 38, dx: -54, alt: 'The closed notch while Claude Code works in api: running swift test, 41 seconds in.' },
  { id: 'agents', src: 'agents', w: 650, h: 356, alt: 'The island open under the notch: usage limits, eight tabs, then four sessions. Claude is running swift test in api, Codex fixed the checkout button in web, Claude wrote the release notes in docs, and Codex renamed the color tokens in design-system.' },
  { id: 'pill-waiting', src: 'pill-waiting', w: 488, h: 38, dx: -64, alt: 'The closed notch turned amber: Codex needs approval to run git push origin main, waiting 13 seconds.' },
  { id: 'summary', src: 'completion', w: 550, h: 203, alt: 'The island showing a finished task: Claude Code finished in web. Edited 4 files, tests passed, 3 minutes 12 seconds, with Jump to Ghostty and Reply.' },
  { id: 'usage', src: 'usage', w: 650, h: 642, alt: 'Usage and limits under the agent list: Claude at 42% of its 5-hour limit and 63% of its weekly one, Codex at 12% and 31%, then today’s tokens by the hour, 15.2 million worth $10.87 at API prices, split by model.' },
  { id: 'music', src: 'music', w: 650, h: 532, alt: 'The island on its Music tab: Still Water by Juniper Coast at 1:21 of 3:56 with its controls, four lines of lyrics with the current one lit, and bars moving with the sound.' },
  { id: 'vitals', src: 'vitals', w: 650, h: 578, alt: 'The island on its Vitals tab: CPU and GPU load with temperatures, two fans with Auto, Max, Boost and Presets, memory, a battery charging at 44 watts and full in 1 hour 16 minutes, storage, and network traffic with a speed test.' },
  { id: 'tools', src: 'tools', w: 650, h: 462, alt: 'The island on its Tools tab: a pasta timer and a focus round, Keep Awake with two hours left, eight quick toggles from Dark Mode to Screen Saver, and buttons for windows, screenshots, recording, copying text, picking a color and converting files.' },
  { id: 'shelf', src: 'shelf', w: 650, h: 634, alt: 'The island on its Shelf tab: four things copied earlier with a search field, parked files, a link and a note, and a download at 65%.' },
  { id: 'myspace', src: 'myspace', w: 650, h: 479, alt: 'The island on its Myspace tab: a box to drop a thought, filters for reminders, text, images and files, a reminder to check the staging deploy, and today’s three images.' },
  { id: 'mirror', src: 'mirror', w: 650, h: 475, alt: 'The island on its Mirror tab: a black-and-white picture across the full width, flipped like a mirror, of a woman with windswept curly hair in front of a city skyline, with a FaceTime HD Camera drop-down and zoom, flip and expand buttons underneath.' },
  { id: 'pill-meeting', src: 'pill-meeting', w: 484, h: 38, dx: -17, alt: 'The closed notch four minutes before Design review, 09:45 to 10:15.' },
  { id: 'meeting', src: 'meeting', w: 650, h: 418, alt: 'The island with the Design review banner above the agent list: in 4 minutes, 09:45 to 10:15, with Join.' },
  { id: 'settings', src: 'settings', w: 960, h: 690, top: 52, alt: 'NotchTune Settings on Appearance: a live preview of the notch on a MacBook, and the first of twenty pixel characters. The sidebar lists every page, with the notch’s eight tabs under Tab Bar.' },
];

type CamId = 'full' | 'notch' | 'pill' | 'window';

// tint: the colour the screen throws into the room at each step
const MOON = 'rgb(112 162 196)';
const FRAMES: { id?: string; cam: CamId; layer: LayerId; tint: string; title?: string; line?: string }[] = [
  { cam: 'full', layer: 'agents', tint: MOON },
  {
    id: 'agents', cam: 'notch', layer: 'agents', tint: MOON,
    title: 'All your agents, at a glance.',
    line: 'Claude Code, Codex, Cursor, Antigravity and seven more, one line each: what it’s doing, in which terminal, and for how long.',
  },
  {
    cam: 'pill', layer: 'pill-working', tint: 'rgb(110 150 255)',
    title: 'Watch them work.',
    line: 'With the notch closed, it still says what’s running and for how long.',
  },
  {
    cam: 'pill', layer: 'pill-waiting', tint: 'rgb(255 166 64)',
    title: 'Amber when one needs you.',
    line: 'Allow with ⌘Y or deny with ⌘N, and the agent carries on.',
  },
  {
    id: 'summaries', cam: 'notch', layer: 'summary', tint: 'rgb(84 204 120)',
    title: 'Every finished task, in one line.',
    line: 'Files edited, whether the tests passed, and how long it took. Return jumps back to the terminal.',
  },
  {
    id: 'usage', cam: 'notch', layer: 'usage', tint: 'rgb(222 142 104)',
    title: 'Know what’s left this week.',
    line: 'Plan limits and when they reset, and what your tokens would cost at API prices. It reads the logs already on your Mac.',
  },
  {
    id: 'music', cam: 'notch', layer: 'music', tint: 'rgb(150 176 214)',
    title: 'Music, with the words.',
    line: 'Spotify or Apple Music under the notch: the cover, the controls, and a two-finger swipe to skip. Turn on lyrics to follow along.',
  },
  {
    id: 'vitals', cam: 'notch', layer: 'vitals', tint: 'rgb(96 206 132)',
    title: 'How your Mac is doing.',
    line: 'Heat, fans, memory, battery, disks and network, with a speed test built in. It only measures while you’re looking.',
  },
  {
    id: 'tools', cam: 'notch', layer: 'tools', tint: 'rgb(232 178 104)',
    title: 'The small jobs, one hover away.',
    line: 'Set a timer, keep your Mac awake while an agent finishes, take a screenshot, or snap a window into place.',
  },
  {
    id: 'shelf', cam: 'notch', layer: 'shelf', tint: 'rgb(110 150 255)',
    title: 'A shelf for right now.',
    line: 'What you’ve copied, the files you’re carrying between apps, and downloads on their way in.',
  },
  {
    id: 'myspace', cam: 'notch', layer: 'myspace', tint: 'rgb(140 150 255)',
    title: 'A space for loose thoughts.',
    line: 'Jot a note, drop a file on the notch, or set a reminder. It all waits for you there, on your Mac.',
  },
  {
    id: 'mirror', cam: 'notch', layer: 'mirror', tint: 'rgb(226 170 132)',
    title: 'A mirror before the call.',
    line: 'Your camera across the notch, flipped like a mirror, with zoom and a camera picker, or expanded for a closer look. It’s only on while the tab is open.',
  },
  {
    id: 'meetings', cam: 'notch', layer: 'meeting', tint: 'rgb(80 150 255)',
    title: 'Meetings, a few minutes early.',
    line: 'A countdown, then a Join button, then quiet while you’re in the call. Your calendars never leave your Mac.',
  },
  {
    id: 'personalize', cam: 'window', layer: 'settings', tint: 'rgb(160 110 255)',
    title: 'Make it yours.',
    line: 'Twenty characters, trackpad haptics you can tune, and only the tabs you want, in the order you like.',
  },
];

const LAST = FRAMES.length - 1;
const HOLD = 0.6; // frames of scroll the last step stays pinned for
const SPAN = 0.66; // viewport heights of scroll per step
// The shade stops short of the picture on short windows, so that the bottom of
// a tall capture only ever sits in this first part of its gradient.
const SHADE_CLEAR = 0.7;
// the section each step belongs to, for the nav
const SECTIONS = FRAMES.map((_, i) => FRAMES.slice(0, i + 1).reverse().find((f) => f.id)?.id ?? null);

type Cam = { z: number; x: number; y: number };

const clamp = (v: number, lo = 0, hi = 1) => Math.min(hi, Math.max(lo, v));
const ease = (t: number) => (t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2);

export default function Story({ onSection }: { onSection: (id: string | null) => void }) {
  const storyRef = useRef<HTMLElement>(null);
  const stageRef = useRef<HTMLDivElement>(null);
  const introRef = useRef<HTMLDivElement>(null);
  const camRef = useRef<HTMLDivElement>(null);
  const shadeRef = useRef<HTMLDivElement>(null);
  const captionsRef = useRef<HTMLDivElement>(null);
  const [active, setActive] = useState(0);
  const [boot, setBoot] = useState(0); // 0 screen off, 1 Claude working, 2 island open
  const [meetingOpen, setMeetingOpen] = useState(false);

  // arrival: the lid opens, the screen wakes, Claude works, the island opens
  useEffect(() => {
    if (matchMedia('(prefers-reduced-motion: reduce)').matches) { setBoot(2); return; }
    const a = setTimeout(() => setBoot(1), 2000);
    const b = setTimeout(() => setBoot(2), 3200);
    return () => { clearTimeout(a); clearTimeout(b); };
  }, []);

  // the meeting pill opens into its banner after a beat
  const meetingStep = FRAMES.findIndex((f) => f.id === 'meetings');
  useEffect(() => {
    setMeetingOpen(false);
    if (active !== meetingStep) return;
    const t = setTimeout(() => setMeetingOpen(true), 1300);
    return () => clearTimeout(t);
  }, [active, meetingStep]);

  // the camera follows the scroll; React only hears about step changes
  useEffect(() => {
    const story = storyRef.current!, stage = stageRef.current!, cam = camRef.current!;
    const intro = introRef.current!, shade = shadeRef.current!, captions = captionsRef.current!;
    const reduce = matchMedia('(prefers-reduced-motion: reduce)');
    const still: Cam = { z: 1, x: 0, y: 0 };
    let cams = FRAMES.map(() => still);
    let shades = FRAMES.map(() => 0);
    let span = 1, current = -1, section: string | null = null, raf = 0;

    const measure = () => {
      const screen = cam.querySelector<HTMLElement>('.mbp-screen')!;
      const lid = screen.offsetParent as HTMLElement, mbp = lid.offsetParent as HTMLElement;
      const sx = screen.offsetLeft + lid.offsetLeft + mbp.offsetLeft;
      const sy = screen.offsetTop + lid.offsetTop + mbp.offsetTop;
      const pt = screen.offsetWidth / 1512;
      const vw = stage.clientWidth, vh = stage.clientHeight;
      const css = getComputedStyle(stage);
      const nav = parseFloat(css.getPropertyValue('--nav-h')) || 48;
      const pad = parseFloat(getComputedStyle(intro).paddingLeft) || 20;
      const room = Math.max(...[...captions.children].map((c) => (c as HTMLElement).offsetHeight)) + pad * 2 + 16;
      const top = nav + Math.max(20, vh * 0.045);
      // focus point (in points on the screen) to a place on the stage, at P css px per point
      const aim = (fx: number, fy: number, P: number): Cam => {
        const z = P / pt;
        return { z, x: vw / 2 - cam.offsetLeft - (sx + fx * pt) * z, y: top - cam.offsetTop - (sy + fy * pt) * z };
      };
      // as close as fits: the card's full height, above the caption
      const fit = (w: number, h: number) => Math.min(1, (vw - pad * 2) / w, (vh - top - room) / h);
      const layers = FRAMES.map((f) => LAYERS.find((l) => l.id === f.layer)!);
      cams = FRAMES.map(({ cam }, i) => {
        const l = layers[i];
        if (cam === 'full') return still;
        if (cam === 'pill') return aim(756, 0, Math.min(1.2, fit(680, 440) * 1.18));
        if (cam === 'window') return aim(756, 0, fit(l.w - 26, l.h + (l.top ?? 0) + 8));
        return aim(756, 0, fit(680, Math.max(440, l.h)));
      });
      // the Settings window reaches lower, so the shade under its caption is shorter
      shades = FRAMES.map((f, i) => {
        const reach = vh * (f.cam === 'window' ? 0.3 : 0.5);
        if (f.cam === 'full') return reach;
        const bottom = top + ((layers[i].top ?? 0) + layers[i].h) * cams[i].z * pt;
        return Math.min(reach, (vh - bottom) / SHADE_CLEAR);
      });
      span = (story.offsetHeight - stage.offsetHeight) / (LAST + HOLD);
    };

    const update = () => {
      raf = 0;
      const s = clamp(-story.getBoundingClientRect().top / span, 0, LAST + HOLD);
      const i = Math.min(Math.floor(s), LAST);
      const next = Math.min(i + 1, LAST);
      let t = i === LAST ? 0 : clamp((s - i - 0.15) / 0.7);
      t = reduce.matches ? (t < 0.5 ? 0 : 1) : ease(t);
      const a = cams[i], b = cams[next];
      const z = a.z + (b.z - a.z) * t, x = a.x + (b.x - a.x) * t, y = a.y + (b.y - a.y) * t;
      cam.style.transform = `translate3d(${x}px, ${y}px, 0) scale(${z})`;
      const away = clamp(s / 0.45);
      intro.style.opacity = String(1 - away);
      intro.style.transform = `translateY(${-24 * away}px)`;
      intro.style.visibility = away >= 1 ? 'hidden' : '';
      shade.style.opacity = String(clamp(s / 0.6));
      const step = Math.min(LAST, Math.round(s));
      shade.style.height = `${shades[step]}px`;
      if (step !== current) { current = step; setActive(step); }
      const inView = story.getBoundingClientRect().bottom > stage.clientHeight / 2;
      const nextSection = inView ? SECTIONS[step] : null;
      if (nextSection !== section) { section = nextSection; onSection(nextSection); }
    };
    const queue = () => { if (!raf) raf = requestAnimationFrame(update); };
    const relayout = () => { measure(); update(); };

    relayout();
    const ro = new ResizeObserver(relayout);
    ro.observe(stage); ro.observe(story);
    addEventListener('scroll', queue, { passive: true });
    reduce.addEventListener('change', queue);
    return () => {
      ro.disconnect();
      removeEventListener('scroll', queue);
      reduce.removeEventListener('change', queue);
      cancelAnimationFrame(raf);
    };
  }, [onSection]);

  let shown: LayerId | null = FRAMES[active].layer;
  if (active === 0) shown = boot === 0 ? null : boot === 1 ? 'pill-working' : 'agents';
  if (active === meetingStep && !meetingOpen) shown = 'pill-meeting';

  return (
    <section ref={storyRef} className="story" style={{ height: `calc(100svh + ${(LAST + HOLD) * SPAN * 100}svh)` }} aria-labelledby="hero-title">
      {FRAMES.map((f, i) => f.id && (
        <span key={f.id} id={f.id} className="story-anchor" style={{ top: `calc(${(i - 0.02) * SPAN * 100}svh)` }} />
      ))}
      <div ref={stageRef} className="story-stage">
        <div ref={introRef} className="story-intro frame">
          <h1 id="hero-title" className="h1">The calm at the top of your screen.</h1>
          <p className="story-sub">A free, open-source notch companion for your AI coding agents, your music and your Mac.</p>
          <p className="cta">
            <a className="btn" href={DOWNLOAD_URL}>Download for Mac</a>
            <a className="more" href={REPO_URL}>View on GitHub</a>
          </p>
          <p className="story-req">macOS 14+ · Apple Silicon</p>
        </div>
        <div ref={camRef} className="story-cam">
          <MacBook label="A MacBook Pro with NotchTune under the notch." tint={FRAMES[active].tint}>
            {LAYERS.map((l) => (
              <img
                key={l.id}
                className={`layer layer-${l.id}${shown === l.id ? ' on' : ''}`}
                src={`/assets/shots/${l.src}.webp`}
                width={l.w}
                height={l.h}
                alt={shown === l.id ? l.alt : ''}
                aria-hidden={shown === l.id ? undefined : true}
                style={{ '--w': l.w, '--h': l.h, '--top': l.top ?? 0, '--dx': l.dx ?? 0 } as CSSProperties}
                decoding="async"
                {...(l.id === 'agents' || l.id === 'pill-working' ? { fetchPriority: 'high' as const } : { fetchPriority: 'low' as const })}
              />
            ))}
          </MacBook>
        </div>
        <div ref={shadeRef} className="story-shade" />
        <div ref={captionsRef} className="story-captions frame">
          {FRAMES.map((f, i) => f.title && (
            <div key={i} className={`caption${active === i ? ' on' : ''}`}>
              <h2 className="h2">{f.title}</h2>
              <p className="lede">{f.line}</p>
            </div>
          ))}
        </div>
      </div>
    </section>
  );
}
