import { useEffect, useRef, useState } from 'react';
import { FEATURES, GROUPS } from '../data/features';

/* Every feature by name, beside a screen that stays put. The name level with
   the middle of the screen lights up as the list scrolls past, and the screen
   shows that feature's own window, card or options. Pointing at a name shows
   it too, and a click brings it to the middle. */

const INDEX = new Map(FEATURES.map((f, i) => [f.id, i]));

export default function Features() {
  const listRef = useRef<HTMLDivElement>(null);
  const screenRef = useRef<HTMLDivElement>(null);
  const [scrolled, setScrolled] = useState(0);
  const [pointed, setPointed] = useState<number | null>(null);
  const [isNear, setIsNear] = useState(false);
  // pictures stay once they've been fetched
  const seen = useRef(new Set<number>());
  const active = pointed ?? scrolled;

  // where on the window a name lights up: level with the screen beside it,
  // or, when the two are stacked, where the first name is as the list starts
  // to slide under it. `isHeld` answers for when the screen has reached the
  // place where it stays put.
  const aim = (isHeld = false) => {
    const stage = screenRef.current!.parentElement!;
    const box = stage.getBoundingClientRect();
    const top = isHeld ? parseFloat(getComputedStyle(stage).top) : box.top;
    if (box.right <= listRef.current!.getBoundingClientRect().left) return Math.min(innerHeight * 0.75, top + screenRef.current!.offsetHeight / 2);
    const first = listRef.current!.querySelector<HTMLElement>('[data-feature]')!;
    return top + box.height + first.offsetTop + first.offsetHeight / 2;
  };

  useEffect(() => {
    const list = listRef.current!;
    const names = [...list.querySelectorAll<HTMLElement>('[data-feature]')];
    let raf = 0;
    const update = () => {
      raf = 0;
      const box = list.getBoundingClientRect();
      if (box.bottom < 0 || box.top > innerHeight * 2) return;
      setIsNear(true);
      const y = aim() - box.top;
      let best = 0, gap = Infinity;
      names.forEach((n, i) => {
        const d = Math.abs(n.offsetTop + n.offsetHeight / 2 - y);
        if (d < gap) { gap = d; best = i; }
      });
      setScrolled(best);
    };
    const queue = () => { if (!raf) raf = requestAnimationFrame(update); };
    const onScroll = () => { setPointed(null); queue(); };
    // a still pointer gets "moved" by the page scrolling under it: only a real move counts
    let last = '';
    const onMove = (e: PointerEvent) => {
      const at = `${e.screenX},${e.screenY}`;
      if (e.pointerType !== 'mouse' || at === last) return;
      const isFirst = last === '';
      last = at;
      if (isFirst) return;
      const name = (e.target as Element).closest?.<HTMLElement>('[data-feature]');
      setPointed(name ? INDEX.get(name.dataset.feature!)! : null);
    };
    const onLeave = () => setPointed(null);
    update();
    const ro = new ResizeObserver(queue);
    ro.observe(list);
    addEventListener('scroll', onScroll, { passive: true });
    addEventListener('resize', queue);
    addEventListener('pointermove', onMove, { passive: true });
    document.documentElement.addEventListener('pointerleave', onLeave);
    return () => {
      ro.disconnect();
      cancelAnimationFrame(raf);
      removeEventListener('scroll', onScroll);
      removeEventListener('resize', queue);
      removeEventListener('pointermove', onMove);
      document.documentElement.removeEventListener('pointerleave', onLeave);
    };
  }, []);

  const center = (e: React.MouseEvent<HTMLElement>) => {
    const box = e.currentTarget.getBoundingClientRect();
    const isCalm = matchMedia('(prefers-reduced-motion: reduce)').matches;
    scrollBy({ top: box.top + box.height / 2 - aim(true), behavior: isCalm ? 'auto' : 'smooth' });
  };

  if (isNear) for (let i = active - 2; i <= active + 3; i++) seen.current.add(i);
  const feature = FEATURES[active];

  return (
    <section id="features" className="features" aria-labelledby="features-title">
      <div className="frame features-in">
        <div className="features-head">
          <h2 id="features-title" className="h2">Sixty features. Only the ones you want.</h2>
          <p className="lede">Nearly all of them start switched off. One that’s off runs nothing and asks for nothing, so NotchTune stays light.</p>
        </div>
        <div className="features-stage" aria-hidden="true">
          <div ref={screenRef} className="features-screen">
            {FEATURES.map((f, i) => seen.current.has(i) && (
              <img
                key={f.id} className={`features-shot${i === active ? ' on' : ''}`} alt=""
                srcSet={`/assets/features/${f.id}.webp 2x`} style={f.radius ? { borderRadius: f.radius } : undefined} decoding="async"
              />
            ))}
          </div>
          <p className="features-line"><b>{feature.name}.</b> {feature.line}</p>
        </div>
        <div ref={listRef} className="features-list">
          {GROUPS.map((g) => (
            <div key={g.title} className="features-group">
              <h3>{g.title}</h3>
              <ul>
                {g.features.map((f) => (
                  <li key={f.id} data-feature={f.id} className={f === feature ? 'on' : undefined} onClick={center}>
                    {f.name}<span className="sr-only">. {f.line}</span>
                  </li>
                ))}
              </ul>
            </div>
          ))}
        </div>
      </div>
    </section>
  );
}
