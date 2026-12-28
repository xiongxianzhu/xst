import { refract } from './refraction';
import { detectInstaller, downloadLinks } from './downloads';

const mast = document.querySelector('header')!;
function pinNavigation() {
  mast.toggleAttribute('data-floating', window.scrollY > 12);
}
window.addEventListener('scroll', pinNavigation, { passive: true });
pinNavigation();

const tabs = [...document.querySelectorAll<HTMLButtonElement>('[role=tab]')];
const captions = document.querySelectorAll<HTMLElement>('.captions p');
const reduced = matchMedia('(prefers-reduced-motion: reduce)');

function createDroplet(items: HTMLElement[], current: HTMLElement) {
  const group = items[0].parentElement!;
  const drop = group.querySelector<HTMLElement>('.droplet')!;
  let selected = current;
  let position = 0;
  let goal = 0;
  let velocity = 0;
  let flow = 0;
  let width = 0;
  let height = 0;
  let frame = 0;
  let last = 0;

  // The trailing edge follows velocity with a short lag. Both radii meet
  // continuously at a semicircle when the droplet settles or changes direction.
  function paint() {
    const strain = flow * flow;
    const sx = 1 + .28 * strain;
    const sy = 1 - .13 * strain;
    const radius = height / 2 * sy / sx;
    const tail = (width - radius * 2) * strain;
    const left = radius + (flow > 0 ? tail : 0);
    const right = radius + (flow < 0 ? tail : 0);
    drop.style.transform = `translate3d(${position}px,0,0) scale(${sx},${sy})`;
    drop.style.borderRadius = `${left}px ${right}px ${right}px ${left}px / 50%`;
  }

  // Integrate the damped spring in elapsed seconds, retaining momentum on reversal.
  function glide(now: number) {
    const dt = Math.max(0, (now - last) / 1000);
    last = now;
    const distance = position - goal;
    const friction = 13.5;
    const damping = Math.exp(-friction * dt);
    const speed = 10.5;
    const s = Math.sin(speed * dt);
    const c = Math.cos(speed * dt);
    const amplitude = (velocity + friction * distance) / speed;
    position = goal + damping * (distance * c + amplitude * s);
    velocity = damping * (velocity * c - s * (speed * distance + friction * amplitude));
    const targetFlow = Math.tanh(velocity / (width * 4.5));
    flow += (targetFlow - flow) * (1 - Math.exp(-dt / .038));
    if (reduced.matches || (Math.abs(position - goal) < .04 && Math.abs(velocity) < 1 && Math.abs(flow) < .01)) {
      position = goal;
      velocity = flow = 0;
      frame = 0;
    } else {
      frame = requestAnimationFrame(glide);
    }
    paint();
  }

  function place(tab: HTMLElement, animate: boolean) {
    selected = tab;
    width = drop.offsetWidth;
    height = drop.offsetHeight;
    goal = tab.offsetLeft - items[0].offsetLeft;
    if (!animate || reduced.matches || !width) {
      position = goal;
      velocity = flow = 0;
      cancelAnimationFrame(frame);
      frame = 0;
      paint();
    } else if (!frame && position !== goal) {
      last = performance.now();
      frame = requestAnimationFrame(glide);
    }
  }

  place(current, false);
  new ResizeObserver(() => place(selected, false)).observe(group);
  return (next: HTMLElement) => place(next, true);
}

const movePreview = createDroplet(tabs, tabs[0]);

const languages = [...document.querySelectorAll<HTMLAnchorElement>('.languages a')];
const moveLanguage = createDroplet(languages, languages.find(link => link.hasAttribute('aria-current'))!);

function switchLanguage(next: HTMLAnchorElement) {
  if (next.lang === document.documentElement.lang) return;
  const scrollTop = window.scrollY;
  document.documentElement.lang = next.lang;
  for (const link of languages) {
    if (link === next) link.setAttribute('aria-current', 'page');
    else link.removeAttribute('aria-current');
  }
  moveLanguage(next);
  // Both translations share a grid cell. Only metadata and accessible names
  // need an explicit update, so changing language doesn't reflow the page.
  const title = document.querySelector('title')!;
  [title.text, title.dataset.otherText] = [title.dataset.otherText!, title.text];
  for (const attr of ['aria-label', 'alt', 'content']) {
    const other = 'data-other-' + (attr === 'aria-label' ? 'label' : attr);
    for (const element of document.querySelectorAll('[' + other + ']')) {
      const current = element.getAttribute(attr)!;
      element.setAttribute(attr, element.getAttribute(other)!);
      element.setAttribute(other, current);
    }
  }
  const alternate = document.querySelector<HTMLLinkElement>(`link[hreflang="${next.lang}"]`)!;
  document.querySelector<HTMLLinkElement>('link[rel=canonical]')!.href = alternate.href;
  window.scrollTo({ top: scrollTop, behavior: 'instant' });
}

for (const link of languages) {
  link.addEventListener('click', event => {
    if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey || event.button !== 0) return;
    event.preventDefault();
    if (link.lang === document.documentElement.lang) return;
    history.pushState(null, '', link.href);
    switchLanguage(link);
  });
}
window.addEventListener('popstate', () => {
  const path = location.pathname.replace(/\/index\.html$/, '/').replace(/\/?$/, '/');
  const next = languages.find(link => link.pathname === path);
  if (next) switchLanguage(next);
});

function choose(next: HTMLButtonElement) {
  tabs.forEach((tab, i) => {
    const active = tab === next;
    tab.tabIndex = active ? 0 : -1;
    tab.setAttribute('aria-selected', String(active));
    document.getElementById(tab.getAttribute('aria-controls')!)!.hidden = !active;
    captions[i].hidden = !active;
  });
  movePreview(next);
}
tabs.forEach((tab, i) => {
  tab.addEventListener('click', () => choose(tab));
  tab.addEventListener('keydown', event => {
    const keys: Record<string, number> = {
      ArrowLeft: (i + tabs.length - 1) % tabs.length,
      ArrowRight: (i + 1) % tabs.length, Home: 0, End: tabs.length - 1,
    };
    if (!Object.hasOwn(keys, event.key)) return;
    event.preventDefault();
    const next = tabs[keys[event.key]];
    next.focus();
    choose(next);
  });
});

const modal = document.querySelector('dialog')!;
const large = modal.querySelector('img')!;
document.querySelectorAll<HTMLAnchorElement>('.zoom').forEach(link => {
  link.addEventListener('click', event => {
    if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return;
    event.preventDefault();
    large.src = link.href;
    large.alt = link.querySelector('img')!.alt;
    modal.showModal();
    large.parentElement!.scrollLeft = 0;
  });
});
modal.querySelector('.full-size')!.addEventListener('click', () => modal.close());

for (const choices of document.querySelectorAll('.choices')) {
  const buttons = [...choices.querySelectorAll('button')];
  const moveChoice = createDroplet(buttons, buttons[0]);
  const views = choices.parentElement!.querySelectorAll<HTMLElement>('.sample, .shortcuts');
  buttons.forEach((button, index) => {
    button.addEventListener('click', () => {
      moveChoice(button);
      buttons.forEach((item, i) => {
        item.setAttribute('aria-pressed', String(i === index));
        views[i].hidden = i !== index;
      });
    });
  });
}

const actions = document.querySelector<HTMLElement>('.downloads')!;
const links = [...actions.querySelectorAll<HTMLAnchorElement>('[data-asset]')];
const fallback = links[0].href;
void detectInstaller(navigator).then(file => {
  links.find(link => link.dataset.asset === file)?.setAttribute('data-current', '');
});

async function resolveDownloads() {
  const response = await fetch('https://api.github.com/repos/xiongxianzhu/xst/releases/latest', {
    signal: AbortSignal.timeout(5000),
  });
  if (!response.ok) throw new Error('Release lookup failed');
  const urls = downloadLinks(await response.json());
  for (const [suffix, url] of urls) {
    const link = links.find(item => item.dataset.asset === suffix);
    if (link) link.href = url;
  }
}

// Warm the links on first intent. All three buttons share one request.
let lookup: Promise<void> | undefined;
function prepare() {
  return lookup ??= resolveDownloads().catch(() => {
    lookup = undefined;
    console.info('Installer links unavailable. Using GitHub Releases.');
  });
}
actions.addEventListener('pointerenter', prepare);
actions.addEventListener('focusin', prepare);

for (const link of links) {
  link.addEventListener('click', async event => {
    if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey || link.href !== fallback) return;
    event.preventDefault();
    if (link.hasAttribute('aria-busy')) return;
    link.setAttribute('aria-busy', 'true');
    try {
      await prepare();
      window.location.assign(link.href);
    } finally {
      link.removeAttribute('aria-busy');
    }
  });
}
// Keep one light in group coordinates, including the gaps between downloads.
function followLight(group: HTMLElement, surfaces: HTMLElement[]) {
  let pointer: number | undefined;
  let frame = 0;
  let x = 0, y = 0;
  function paint() {
    frame = 0;
    const boxes = surfaces.map(surface => surface.getBoundingClientRect());
    surfaces.forEach((surface, i) => {
      const box = boxes[i];
      surface.style.setProperty('--light-x', (x - box.left) + 'px');
      surface.style.setProperty('--light-y', (y - box.top) + 'px');
      surface.toggleAttribute('data-lit', true);
    });
  }
  function move(event: PointerEvent) {
    if (pointer !== event.pointerId) return;
    x = event.clientX;
    y = event.clientY;
    if (!frame) frame = requestAnimationFrame(paint);
  }
  function begin(event: PointerEvent) {
    if (!event.isPrimary || pointer !== undefined) return;
    pointer = event.pointerId;
    move(event);
  }
  function end(event?: PointerEvent) {
    if (event && event.pointerId !== pointer) return;
    cancelAnimationFrame(frame);
    frame = 0;
    pointer = undefined;
    for (const surface of surfaces) surface.removeAttribute('data-lit');
  }
  group.addEventListener('pointerenter', event => { if (event.pointerType === 'mouse') begin(event); });
  group.addEventListener('pointerdown', begin);
  group.addEventListener('pointermove', move);
  group.addEventListener('pointerup', event => { if (event.pointerType !== 'mouse') end(event); });
  group.addEventListener('pointercancel', end);
  group.addEventListener('pointerleave', end);
  window.addEventListener('blur', () => end());
}

followLight(actions, links);
followLight(mast, [mast.querySelector<HTMLElement>('.bar')!]);
for (const group of document.querySelectorAll<HTMLElement>('.tabs, .choices, .languages')) {
  followLight(group, [group]);
}
refract();
