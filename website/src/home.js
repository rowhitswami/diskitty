// The home page works without this. It lets the shelf be cleared, plays each scene once it is seen, and can stop all motion.
const root = document.documentElement;
const calm = matchMedia('(prefers-reduced-motion: reduce)');
const isStill = () => calm.matches || root.classList.contains('paused');
const wait = (ms) => new Promise((done) => setTimeout(done, ms));
root.classList.add('js');

// Scenes start when they are seen. What goes on for long only does so while it's on the screen.
const starts = new IntersectionObserver((entries) => {
  for (const { isIntersecting, target } of entries) if (isIntersecting) { target.classList.add('in'); starts.unobserve(target); }
}, { threshold: 0.3 });
for (const scene of document.querySelectorAll('.scene')) starts.observe(scene);
const runs = new IntersectionObserver((entries) => { for (const { isIntersecting, target } of entries) target.classList.toggle('on', isIntersecting); });
for (const loop of document.querySelectorAll('.loop')) runs.observe(loop);

const pause = document.querySelector('.pause');
pause.hidden = calm.matches;
pause.addEventListener('click', () => {
  const isPaused = root.classList.toggle('paused');
  pause.querySelector('span').textContent = isPaused ? pause.dataset.play : pause.dataset.pause;
});

// The shelf. Lengths are in the units of home.css: 1400 make its whole width.

/** A value that moves to where it should be like something on a spring. */
class Spring {
  constructor(at, pull, drag) { Object.assign(this, { at, to: at, pull, drag, speed: 0 }); }
  step(time) {
    this.speed += ((this.to - this.at) * this.pull - this.speed * this.drag) * time;
    this.at += this.speed * time;
    if (Math.abs(this.to - this.at) > 0.04 || Math.abs(this.speed) > 0.4) return true;
    this.land();
    return false;
  }
  land() { this.at = this.to; this.speed = 0; }
}

const hero = document.querySelector('.hero'), find = (what) => hero.querySelector(what);
const world = find('.world'), shelf = find('.shelf'), mini = find('.mini'), button = find('.clear'), cat = find('.cat');
const [front, chest, paws, trunk, hips, eyes, pet] = ['.front', '.chest', '.paws', '.trunk', '.hips', '.head .open', '.pet'].map(find);
const size = new Intl.NumberFormat(root.lang, { style: 'unit', unit: 'gigabyte', maximumFractionDigits: 0 });
const first = 202, gap = 8, home = 1207, freeBefore = 9;
const things = [...hero.querySelectorAll('.thing[data-gb]')].map((el) => ({ el, art: el.firstElementChild, gb: Number(el.dataset.gb), x: 0, w: 0, row: find(`li[data-of="${el.dataset.name}"]`), slide: new Spring(0, 130, 17), isGone: false, isGoing: false }));
const all = things.reduce((sum, t) => sum + t.gb, 0);
const colours = { bricks: ['#2f8ff0', '#8cc8ff'], parcels: ['#ff6a4d', '#ffd0c3'], copies: ['#21b98d', '#7ce4c3'], windows: ['#ff8fbd', '#fff'], jar: ['#8a63ff', '#ff6a4d', '#56a9fb', '#21b98d', '#ff8fbd'] };
const head = new Spring(home, 74, 11.5), squeeze = new Spring(1.2, 110, 11), camera = new Spring(0, 36, 12), free = new Spring(freeBefore, 70, 16.8);
let unit = 1, last = 0, isMoving = false, isPlaying = false, wasTouched = false;

/** Where everything should be now. */
function aim(at = 0) {
  let x = first, left = 0;
  for (const t of things) if (!t.isGone) { t.slide.to = x - t.x; x += t.w + gap; left += t.gb; }
  const room = home - (x - 6);
  head.to = x - 6 + Math.min(62, room * 0.35);
  squeeze.to = room > 60 ? 1 : 1.2;
  free.to = freeBefore + all - left;
  const hidden = Math.max(0, 1400 - shelf.clientWidth / unit);
  camera.to = Math.min(hidden, Math.max(0, hidden - (head.to - 90)));
  if (at === 'once') { for (const s of [head, squeeze, camera, free, ...things.map((t) => t.slide)]) s.land(); draw(); return; }
  if (!isMoving) { isMoving = true; last = performance.now(); requestAnimationFrame(frame); }
}

function frame(now) {
  const time = Math.min((now - last) / 1000, 0.05) / 3;
  last = now;
  isMoving = false;
  for (const s of [head, squeeze, camera, free, ...things.map((t) => t.slide)]) for (let i = 0; i < 3; i++) isMoving = s.step(time) || isMoving;
  draw();
  if (isMoving) requestAnimationFrame(frame);
}

function draw() {
  const px = (n) => `${(n * unit).toFixed(2)}px 0`;
  for (const t of things) t.el.style.translate = px(t.slide.at);
  front.style.translate = px(head.at - home);
  paws.style.translate = px(-Math.max(0, Math.min(58, (home - head.at) * 0.35)));
  // The long body is always there. A window over it opens up to the left, so nothing has to be stretched.
  const edge = head.at + 100 - 112;
  trunk.style.visibility = head.at < 1160 ? 'visible' : 'hidden';
  trunk.style.translate = px(edge);
  trunk.firstElementChild.style.translate = px(-edge);
  for (const part of [trunk, hips, chest]) part.style.scale = `1 ${squeeze.at.toFixed(3)}`;
  world.style.translate = px(camera.at);
  const now = Math.round(free.at), go = freeBefore + all - free.at;
  show(find('[data-free]'), size.format(now));
  show(find('[data-go]'), size.format(freeBefore + all - now));
  find('.gauge .go').style.transform = `scaleX(${Math.max(0, go / all).toFixed(3)})`;
}
const show = (el, text) => { if (el.textContent !== text) el.textContent = text; };

function pop(t) {
  if (t.isGone || t.isGoing) return;
  t.isGoing = true;
  const leave = () => {
    const next = things.findLast((o) => !o.isGone && !o.isGoing)?.el ?? button;
    if (document.activeElement === t.el) next.focus({ preventScroll: true });
    t.isGone = true;
    t.isGoing = false;
    t.el.classList.add('gone');
    t.row.classList.add('gone');
    aim(calm.matches ? 'once' : 0);
    tell();
  };
  if (calm.matches) return leave();
  t.art.animate([
    { transform: 'none', easing: 'ease-out' }, { transform: 'scale(1.08, 0.84)', offset: 0.4, easing: 'ease-in' },
    { transform: 'scale(0.9, 1.14) translateY(-7%)', offset: 0.68 }, { transform: 'translateY(-45%) scale(0.1)', opacity: 0 },
  ], { duration: 340, fill: 'forwards' });
  setTimeout(() => { burst(t); fly(t); }, 235);
  setTimeout(leave, 330);
}

/** Bits in the thing's colours, and a ring that opens. */
function burst(t) {
  const add = (kind) => { const el = document.createElement('i'); el.className = kind; world.append(el); return el; };
  const x = t.x + t.slide.at + t.w / 2, y = 76, put = (el, half) => { el.style.left = `${(x - half) * unit}px`; el.style.bottom = `${(y - half) * unit}px`; };
  const ring = add('ring');
  put(ring, 75);
  ring.animate([{ transform: 'scale(0.2)', opacity: 0.9 }, { transform: 'scale(1.35)', opacity: 0 }], { duration: 420, easing: 'cubic-bezier(0.1, 0.7, 0.3, 1)' }).onfinish = () => ring.remove();
  for (let i = 0; i < 14; i++) {
    const bit = add(i % 3 ? 'bit' : 'bit round'), turn = (i / 14) * Math.PI * 2 + Math.random() * 0.5, far = (70 + Math.random() * 90) * unit;
    const across = Math.cos(turn) * far, up = Math.sin(turn) * far * 0.8 + 50 * unit;
    bit.style.background = colours[t.el.dataset.name][i % colours[t.el.dataset.name].length];
    put(bit, 6);
    bit.animate([
      { transform: 'none', easing: 'cubic-bezier(0.1, 0.6, 0.4, 1)' },
      { transform: `translate(${across}px, ${-up}px) rotate(${across * 2}deg)`, opacity: 1, offset: 0.45, easing: 'cubic-bezier(0.5, 0, 0.9, 0.6)' },
      { transform: `translate(${across * 1.4}px, ${90 * unit}px) rotate(${across * 5}deg) scale(0.5)`, opacity: 0 },
    ], { duration: 800 + Math.random() * 300, fill: 'both' }).onfinish = () => bit.remove();
  }
}

/** The size of the thing flies up to the number that counts what is free. */
function fly(t) {
  const frame = hero.getBoundingClientRect(), from = t.el.getBoundingClientRect(), number = find('[data-free]'), to = number.getBoundingClientRect();
  const label = document.createElement('b');
  label.className = 'plus';
  label.setAttribute('aria-hidden', 'true');
  label.textContent = `+${size.format(t.gb)}`;
  hero.append(label);
  const half = label.offsetWidth / 2, start = [from.left + from.width / 2 - frame.left - half, from.top - frame.top], end = [to.left + to.width / 2 - frame.left - half, to.top - frame.top];
  const at = ([x, y], scale) => `translate(${x}px, ${y}px) scale(${scale})`;
  label.animate([
    { transform: at([start[0], start[1] + 30], 0.4), opacity: 0, easing: 'cubic-bezier(0.2, 1.5, 0.4, 1)' }, { transform: at(start, 1), opacity: 1, offset: 0.35, easing: 'cubic-bezier(0.6, 0, 0.3, 1)' },
    { transform: at(end, 0.7), opacity: 1, offset: 0.94 }, { transform: at(end, 0.5), opacity: 0 },
  ], { duration: 950, fill: 'both' }).onfinish = () => {
    label.remove();
    number.animate([{ transform: 'none' }, { transform: 'scale(1.12)' }, { transform: 'none' }], { duration: 260, easing: 'ease-out' });
  };
}

/** The panel's button, the cat's face and what a screen reader says follow from what is left. */
function tell() {
  const left = things.reduce((sum, t) => sum + (t.isGone ? 0 : t.gb), 0);
  button.textContent = left ? hero.dataset.clear.replace('#', size.format(left)) : hero.dataset.again;
  mini.classList.toggle('clean', !left);
  if (left) cat.classList.remove('asleep');
  else setTimeout(() => cat.classList.toggle('asleep', things.every((t) => t.isGone)), calm.matches ? 0 : 1100);
  if (wasTouched) find('[data-said]').textContent = find('.figures > span').textContent.replace(/.*(?= )/, size.format(freeBefore + all - left));
}

async function clearAll() {
  if (isPlaying) return;
  isPlaying = true;
  for (const t of things.filter((o) => !o.isGone).sort((a, b) => b.x - a.x)) { pop(t); if (!calm.matches) await wait(440); }
  await wait(400);
  isPlaying = false;
}

function fillAgain() {
  for (const [i, t] of things.entries()) {
    t.isGone = false;
    for (const a of t.art.getAnimations()) a.cancel();
    t.el.classList.remove('gone');
    t.row.classList.remove('gone');
    t.slide.to = 0;
    t.slide.land();
    if (!calm.matches) t.art.animate([
      { transform: 'translateY(-150%) rotate(-5deg)', opacity: 0, easing: 'cubic-bezier(0.5, 0, 0.9, 0.7)' }, { opacity: 1, offset: 0.25, easing: 'cubic-bezier(0.5, 0, 0.9, 0.7)' },
      { transform: 'none', offset: 0.62, easing: 'ease-out' }, { transform: 'scale(1.07, 0.88)', offset: 0.78 }, { transform: 'none' },
    ], { duration: 620, delay: i * 90, fill: 'backwards' });
  }
  aim(calm.matches ? 'once' : 0);
  tell();
}

for (const t of things) { t.el.disabled = false; t.el.addEventListener('click', () => { wasTouched = true; pop(t); }); }
button.disabled = pet.disabled = false;
button.addEventListener('click', () => { wasTouched = true; if (things.every((t) => t.isGone)) fillAgain(); else clearAll(); });

pet.addEventListener('click', () => {
  wasTouched = true;
  const wasAsleep = cat.classList.contains('asleep');
  cat.classList.add('asleep');
  if (!wasAsleep) setTimeout(() => { if (things.some((t) => !t.isGone)) cat.classList.remove('asleep'); }, 2400);
  if (calm.matches) return;
  for (let i = 0; i < 6; i++) {
    const heart = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    heart.setAttribute('viewBox', '0 0 24 22');
    heart.setAttribute('class', 'heart');
    heart.innerHTML = '<path fill="#f2566b" d="M12 21C5 15 1 11 1 6.500 1 3 3.700 1 6.500 1 9 1 11 2.500 12 4.500 13 2.500 15 1 17.500 1 20.300 1 23 3 23 6.500 23 11 19 15 12 21z"/>';
    world.append(heart);
    heart.style.left = `${(head.at + 30 + i * 24) * unit}px`;
    heart.style.bottom = `${150 * unit}px`;
    const side = (i - 2.5) * 16 * unit;
    heart.animate([{ transform: 'scale(0)', opacity: 0 }, { transform: `translate(${side * 0.4}px, ${-50 * unit}px) scale(1)`, opacity: 1, offset: 0.3 }, { transform: `translate(${side}px, ${-170 * unit}px) scale(0.8)`, opacity: 0 }], { duration: 1300 + i * 90, delay: i * 70, easing: 'ease-out', fill: 'both' }).onfinish = () => heart.remove();
  }
});

// While it's awake, the cat looks at the pointer.
if (matchMedia('(hover: hover)').matches) hero.addEventListener('pointermove', (e) => {
  if (isStill()) return;
  const face = front.getBoundingClientRect(), x = e.clientX - face.left - face.width / 2, y = e.clientY - face.top - face.height * 0.6, far = Math.hypot(x, y) || 1, reach = Math.min(1, far / 200);
  eyes.style.translate = `${(x / far) * 5 * reach}px ${(y / far) * 4 * reach}px`;
}, { passive: true });

// Safari may run this script before the styles are there. They change the shelf's size, so everything is measured again then.
new ResizeObserver(() => {
  unit = world.offsetWidth / 1400;
  for (const t of things) { const look = getComputedStyle(t.el); t.x = Number(look.getPropertyValue('--x')); t.w = Number(look.getPropertyValue('--w')); }
  aim('once');
}).observe(shelf);

// It plays by itself once: a pointer presses the panel's button. Whoever has already touched something is left alone.
const opening = new IntersectionObserver(async ([entry]) => {
  if (!entry.isIntersecting) return;
  opening.disconnect();
  await wait(1100);
  if (isStill() || wasTouched) return;
  const pointer = find('.pointer'), card = mini.getBoundingClientRect(), goal = button.getBoundingClientRect();
  const to = [goal.left - card.left + goal.width * 0.55, goal.top - card.top + goal.height * 0.5], from = [to[0] - 150, to[1] - 130];
  await pointer.animate([{ transform: `translate(${from[0]}px, ${from[1]}px)`, opacity: 0 }, { opacity: 1, offset: 0.2 }, { transform: `translate(${to[0]}px, ${to[1]}px)`, opacity: 1 }], { duration: 850, easing: 'cubic-bezier(0.5, 0, 0.2, 1)', fill: 'forwards' }).finished;
  button.classList.add('pressed');
  await wait(150);
  button.classList.remove('pressed');
  pointer.animate([{ opacity: 1 }, { opacity: 0 }], { duration: 300, delay: 250, fill: 'forwards' });
  if (!wasTouched) clearAll();
}, { threshold: 0.6 });
opening.observe(shelf);

// The three steps go by themselves once, too.
const film = document.querySelector('.film'), steps = [...film.querySelectorAll('input')];
let isLed = true;
for (const event of ['pointerdown', 'keydown', 'focusin']) film.addEventListener(event, () => (isLed = false));
const showing = new IntersectionObserver(async ([entry]) => {
  if (!entry.isIntersecting) return;
  showing.disconnect();
  for (const step of steps.slice(1)) { await wait(1900); if (!isLed || isStill()) return; step.checked = true; }
}, { threshold: 0.6 });
showing.observe(film.querySelector('.stage'));
