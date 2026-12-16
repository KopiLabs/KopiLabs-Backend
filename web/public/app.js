/* Kopi Labs landing page behaviour.
   Sections, in order: sample data, hero demo, slot race, calculator, pricing, nav menu, smooth scroll.
   Anything that moves respects the visitor's "reduce motion" setting (the `reduce` flag below):
   those visitors see the finished state with no animation. */
(() => {
  const reduce = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  const $ = (s, r = document) => r.querySelector(s);
  const $$ = (s, r = document) => [...r.querySelectorAll(s)];

  /* ---------- sample data per industry (all names made up) ----------
     One entry per tab in the hero demo (Tuition, Salon, Clinic, Home services).
     Each has the chat lines, the slot buttons, and the timetable rows shown in Kopi Labs.
     Do not put real customer or business names here. */
  const DATA = {
    tuition: {
      biz: 'Bright Path Tuition', day: 'Saturday',
      ask: 'Hi, got trial class for P5 Maths this week?',
      offer: 'Yes! Free P5 Maths trial slots:',
      options: ['Thu 4pm', 'Sat 10am', 'Sat 2pm'], pick: 1,
      booked: 'Booked: <b>P5 Maths trial, Sat 10am</b> with Ms Tan. I\'ll remind you the day before.',
      remindDay: 'Friday', remind: 'Reminder: P5 Maths trial tomorrow at 10am. Plans changed?',
      toast: 'Reminder sent for the Sat 10am trial',
      rows: [
        ['9:00am', 'Sec 3 Chemistry', 'Mr Lim · 6 students', 'booked'],
        ['10:00am', 'P5 Maths trial', 'Ms Tan · new parent', 'target'],
        ['11:30am', 'P6 Science', 'Ms Tan · 4 students', 'booked'],
        ['2:00pm', 'Open', 'Ms Tan', 'open']
      ]
    },
    salon: {
      biz: 'Studio Lumi Hair', day: 'Saturday',
      ask: 'Can book a haircut this Sat?',
      offer: 'Sure! Jia Hui is free at:',
      options: ['11am', '1:30pm', '4pm'], pick: 1,
      booked: 'Booked: <b>Haircut, Sat 1:30pm</b> with Jia Hui. I\'ll remind you the day before.',
      remindDay: 'Friday', remind: 'Reminder: haircut tomorrow at 1:30pm with Jia Hui. Plans changed?',
      toast: 'Reminder sent for the Sat 1:30pm haircut',
      rows: [
        ['10:00am', 'Colour and treatment', 'Jia Hui · regular', 'booked'],
        ['11:00am', 'Open', 'Jia Hui', 'open'],
        ['1:30pm', 'Haircut', 'Jia Hui · new client', 'target'],
        ['4:00pm', 'Open', 'Jia Hui', 'open']
      ]
    },
    clinic: {
      biz: 'Harbour Physio', day: 'Tuesday',
      ask: 'Any physio slot next Tue evening?',
      offer: 'Tuesday evening, free slots:',
      options: ['5pm', '6pm', '7:30pm'], pick: 1,
      booked: 'Booked: <b>First visit, Tue 6pm</b> with Mei Ling. I\'ll remind you the day before.',
      remindDay: 'Monday', remind: 'Reminder: first visit tomorrow at 6pm with Mei Ling. Plans changed?',
      toast: 'Reminder sent for the Tue 6pm visit',
      rows: [
        ['4:00pm', 'Follow-up session', 'Mei Ling · returning', 'booked'],
        ['5:00pm', 'Open', 'Mei Ling', 'open'],
        ['6:00pm', 'First visit', 'Mei Ling · new patient', 'target'],
        ['7:30pm', 'Open', 'Mei Ling', 'open']
      ]
    },
    home: {
      biz: 'CoolAir Services', day: 'Friday',
      ask: 'Aircon servicing for 3 units, when can?',
      offer: 'We can come on Friday:',
      options: ['9am', '2pm', '4:30pm'], pick: 1,
      booked: 'Booked: <b>Aircon servicing, Fri 2pm</b>. Team A will see it in their schedule.',
      remindDay: 'Thursday', remind: 'Reminder: aircon servicing tomorrow at 2pm. Plans changed?',
      toast: 'Reminder sent for the Fri 2pm job',
      rows: [
        ['9:00am', 'Open', 'Team A', 'open'],
        ['11:00am', 'Chemical wash', 'Team A · Tampines', 'booked'],
        ['2:00pm', 'Servicing, 3 units', 'Team A · Bishan', 'target'],
        ['4:30pm', 'Open', 'Team A', 'open']
      ]
    }
  };

  /* ---------- hero demo ----------
     Plays the four steps on a loop: customer asks, bot offers free slots, booked and locked,
     reminder goes out. It pauses while the demo is off screen. Clicking a tab restarts it
     with that industry's data. */
  const chat = $('#chat'), slots = $('#slots'), toast = $('#toast');
  const steps = $$('#steps li');
  const segBtns = $$('.seg button');
  let current = 'tuition';
  let runId = 0;
  let visible = true;

  const esc = (t) => t.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
  const wait = (ms, id) => new Promise((res, rej) => setTimeout(() => (id === runId ? res() : rej('stop')), ms));
  const waitVisible = (id) => new Promise((res, rej) => {
    const tick = () => { if (id !== runId) return rej('stop'); visible ? res() : setTimeout(tick, 300); };
    tick();
  });

  function add(html, cls) {
    const el = document.createElement('div');
    el.className = cls;
    el.innerHTML = html;
    chat.appendChild(el);
    return el;
  }
  const typing = (side) => add('<i></i><i></i><i></i>', 'typing' + (side === 'out' ? ' out' : ''));
  const keyboard = (opts, two) => add(opts.map((o) => `<span>${esc(o)}</span>`).join(''), 'kb' + (two ? ' two' : ''));

  function tagFor(state) {
    if (state === 'booked') return '<span class="tag booked">Booked</span>';
    if (state === 'new') return '<span class="tag new">New booking</span>';
    if (state === 'held') return '<span class="tag held">Holding</span>';
    return '<span class="tag open">Free</span>';
  }
  function renderSlots(d, final) {
    slots.innerHTML = d.rows.map(([t, title, sub, st], i) => {
      const s = st === 'target' ? (final ? 'new' : 'open') : st;
      const shown = st === 'target' && !final ? 'Open' : title;
      const shownSub = st === 'target' && !final ? sub.split(' · ')[0] : sub;
      return `<li class="slot${s === 'open' ? ' is-open' : ''}" data-i="${i}"><time>${t}</time><span class="sw"><b>${esc(shown)}</b><span>${esc(shownSub)}</span></span>${tagFor(s)}</li>`;
    }).join('');
  }
  function setTarget(d, state) {
    const i = d.rows.findIndex((r) => r[3] === 'target');
    const li = slots.children[i];
    if (!li) return;
    const [, title, sub] = d.rows[i];
    li.classList.remove('is-open');
    li.querySelector('.sw').innerHTML = `<b>${esc(title)}</b><span>${esc(sub)}</span>`;
    li.querySelector('.tag').outerHTML = tagFor(state);
    if (state === 'new') li.classList.add('flash');
  }
  function stepTo(n, dur) {
    steps.forEach((li, i) => {
      const bar = li.querySelector('.bar i');
      li.classList.toggle('on', i === n);
      if (i < n) { bar.style.transition = 'none'; bar.style.width = '100%'; }
      else if (i > n) { bar.style.transition = 'none'; bar.style.width = '0'; }
      else {
        bar.style.transition = 'none'; bar.style.width = '0';
        void bar.offsetWidth;
        bar.style.transition = `width ${dur}ms linear`; bar.style.width = '100%';
      }
    });
  }
  function showToast(text) {
    toast.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5 12.5l4.2 4.2L19 7"/></svg>${esc(text)}`;
    toast.classList.add('show');
  }

  function reset(d) {
    chat.innerHTML = '';
    toast.classList.remove('show');
    $('#biz-name').textContent = d.biz;
    $('#hub-day').textContent = d.day;
    renderSlots(d, false);
  }

  function finalState(d) {
    reset(d);
    add(esc(d.ask), 'msg out');
    add(esc(d.offer), 'msg in');
    const kb = keyboard(d.options);
    kb.children[d.pick].classList.add('hit');
    add(d.booked, 'msg in');
    renderSlots(d, true);
    steps.forEach((li) => { li.classList.add('on'); li.querySelector('.bar i').style.width = '100%'; });
  }

  async function play(id) {
    const d = DATA[current];
    try {
      for (;;) {
        await waitVisible(id);
        reset(d);
        stepTo(-1, 0);
        await wait(500, id);

        stepTo(0, 2200);
        let t = typing('out');
        await wait(900, id); t.remove();
        add(esc(d.ask), 'msg out');
        await wait(1300, id);

        stepTo(1, 2700);
        t = typing('in');
        await wait(900, id); t.remove();
        add(esc(d.offer), 'msg in');
        const kb = keyboard(d.options);
        await wait(1800, id);

        stepTo(2, 3200);
        kb.children[d.pick].classList.add('hit');
        setTarget(d, 'held');
        await wait(700, id);
        add(d.booked, 'msg in');
        setTarget(d, 'new');
        await wait(2500, id);

        stepTo(3, 3600);
        add(esc(d.remindDay) + ', 10:00am', 'daymark');
        await wait(500, id);
        add(esc(d.remind), 'msg in');
        keyboard(['Move', 'Cancel'], true);
        showToast(d.toast);
        await wait(3100, id);
        await wait(2400, id);
      }
    } catch (e) { /* a newer run took over */ }
  }

  function start(ind) {
    current = ind;
    runId++;
    segBtns.forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.ind === ind)));
    if (reduce) { finalState(DATA[ind]); return; }
    play(runId);
  }

  segBtns.forEach((b) => b.addEventListener('click', () => start(b.dataset.ind)));

  const stage = $('.stage');
  if ('IntersectionObserver' in window && stage) {
    new IntersectionObserver(([e]) => { visible = e.isIntersecting; }, { threshold: 0.15 }).observe(stage);
  }
  document.addEventListener('visibilitychange', () => { if (document.hidden) visible = false; });

  start('tuition');

  /* ---------- slot race ----------
     "Two people, one slot" demo: two customers tap Sat 5pm at once; the first gets it,
     the second is offered the next free slot. Shows why double bookings cannot happen. */
  const raceBtn = $('#race'), log = $('#race-log');
  const sat5 = $('#c-sat5'), sat7 = $('#c-sat7');
  const logLine = (time, text) => { const li = document.createElement('li'); li.innerHTML = `<i>${time}</i><span>${text}</span>`; log.appendChild(li); };
  const pause = (ms) => new Promise((r) => setTimeout(r, reduce ? 0 : ms));
  raceBtn?.addEventListener('click', async () => {
    raceBtn.disabled = true;
    log.innerHTML = '';
    sat5.className = 'cell open'; sat5.textContent = 'Free';
    sat7.className = 'cell open'; sat7.textContent = 'Free';
    await pause(200);
    logLine('0.0s', 'Customer A taps Sat 5pm.');
    sat5.className = 'cell locked'; sat5.textContent = 'Locked for A';
    await pause(700);
    logLine('0.3s', 'Customer B taps Sat 5pm too.');
    await pause(700);
    sat7.className = 'cell offered'; sat7.textContent = 'Offered to B';
    logLine('0.3s', 'B is offered Sat 7pm instead. No clash.');
    raceBtn.textContent = 'Run it again';
    raceBtn.disabled = false;
  });

  /* ---------- calculator ----------
     Hours saved a month = chats a day x minutes per chat x 30 days / 60 x share the bot handles.
     A rough estimate for the sales chat, not a promise. */
  const rC = $('#r-chats'), rM = $('#r-mins'), rS = $('#r-share');
  function fill(r) { r.style.setProperty('--p', ((r.value - r.min) / (r.max - r.min)) * 100 + '%'); }
  function calc() {
    const chats = +rC.value, mins = +rM.value, share = +rS.value;
    const hours = Math.round((chats * mins * 30 / 60) * share / 100);
    $('#o-chats').textContent = chats;
    $('#o-mins').textContent = mins + ' min';
    $('#o-share').textContent = share + '%';
    $('#o-hours').textContent = hours;
    const days = Math.round(hours / 8);
    $('#o-days').textContent = days >= 1
      ? `That's about ${days} full working day${days === 1 ? '' : 's'} a month.`
      : `That's about ${Math.max(1, Math.round(hours * 60 / 4.3))} minutes a week.`;
    [rC, rM, rS].forEach(fill);
  }
  [rC, rM, rS].forEach((r) => r?.addEventListener('input', calc));
  if (rC) calc();

  /* ---------- pricing (DRAFT until Rif confirms) ----------
     PLANS below is the single place to change plan names, prices and features; the cards
     are built from it. YEARLY_OFF is the yearly discount (placeholder 20%).
     Monthly / Yearly switch: yearly rolls each price down to its per-month amount and shows
     "billed yearly, S$X a year" plus a "20% off" badge. */
  const ICONS = {
    bot: '<rect x="4" y="8" width="16" height="11" rx="3"/><path d="M12 4v4M9 13h.01M15 13h.01"/>',
    bell: '<path d="M6 16V11a6 6 0 0 1 12 0v5l1.5 2h-15z"/><path d="M10 20.5a2 2 0 0 0 4 0"/>',
    store: '<path d="M4 9l1.5-5h13L20 9M4 9h16v11H4zM9 20v-6h6v6"/>',
    cup: '<path d="M5 8h11v6a5 5 0 0 1-5 5h-1a5 5 0 0 1-5-5z"/><path d="M16 10h1.5a2.5 2.5 0 0 1 0 5H16M9 3.5v2M12 3.5v2"/>',
    users: '<circle cx="9" cy="9" r="3.5"/><path d="M3 19c.8-3 3.2-4.5 6-4.5s5.2 1.5 6 4.5M16 6.5a3 3 0 0 1 0 5.5M18 14.8c1.5.6 2.5 1.9 3 4.2"/>',
    sliders: '<path d="M4 7h10M18 7h2M4 17h4M12 17h8"/><circle cx="16" cy="7" r="2"/><circle cx="10" cy="17" r="2"/>',
    branch: '<path d="M3 20h18M5 20V10l4-3 4 3v10M13 20v-7l3-2 3 2v7"/>',
    help: '<circle cx="12" cy="12" r="9"/><path d="M9.5 9.5a2.5 2.5 0 1 1 3.5 2.3c-.7.3-1 .9-1 1.7M12 17h.01"/>'
  };
  const ico = (k) => `<svg class="ico" viewBox="0 0 24 24" aria-hidden="true">${ICONS[k]}</svg>`;
  const CHK = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5 12.5l4.5 4.5L19 7.5"/></svg>';
  const YEARLY_OFF = 0.2; // draft idea, not decided

  const PLANS = [
    { name: 'Kopi-O', info: 'For one location', desc: 'For one location getting started with bookings in chat.', m: 79, btn: 'Start with Kopi-O',
      feats: [['bot', 'Booking bot on Telegram'], ['bell', 'FAQ answers and reminders'], ['store', 'Kopi Labs for one location']] },
    { name: 'Kopi', info: 'For growing teams', desc: 'For centres and salons with a growing team.', m: 149, btn: 'Start with Kopi', rec: true,
      feats: [['cup', 'Everything in Kopi-O'], ['users', 'More staff and providers'], ['sliders', 'Your own questions and fields']] },
    { name: 'Kopi Gao', info: 'For several branches', desc: 'For businesses running more than one branch.', m: 249, btn: 'Talk to us',
      feats: [['cup', 'Everything in Kopi'], ['branch', 'Several branches'], ['help', 'Priority help from us']] }
  ];
  const INCLUDES = ['Book, move and cancel with buttons', 'Daily summary of tomorrow', 'Staff alerts in Telegram'];
  const perMonth = (p, f) => (f === 'yearly' ? Math.round(p.m * (1 - YEARLY_OFF)) : p.m);

  function rollHTML(len) {
    return Array.from({ length: len }, () => '<span class="d"><span class="s">' + '0123456789'.split('').map((n) => `<span>${n}</span>`).join('') + '</span></span>').join('');
  }
  function setRoll(el, value) {
    const str = value.toLocaleString('en-SG');
    el.setAttribute('aria-label', 'S$' + str);
    const shape = str.replace(/\d/g, '0');
    if (el.dataset.shape !== shape) {
      el.innerHTML = '<span aria-hidden="true" style="display:inline-flex">' + str.split('').map((ch) => (/\d/.test(ch) ? rollHTML(1) : `<span class="c">${ch}</span>`)).join('') + '</span>';
      el.dataset.shape = shape;
    }
    const strips = el.querySelectorAll('.s');
    let i = 0;
    str.split('').forEach((ch) => { if (/\d/.test(ch)) strips[i++].style.transform = `translateY(-${+ch}em)`; });
  }

  const g1 = $('#p1-grid');
  g1.innerHTML = PLANS.map((p, i) => `
    <div class="rv" data-i="${i}"><article class="c1${p.rec ? ' rec' : ''}">
      <div class="c1-top"><h3>${p.name}</h3><span class="badges">${p.rec ? '<span class="badge">Recommended</span>' : ''}<span class="badge off" hidden>${Math.round(YEARLY_OFF * 100)}% off</span></span></div>
      <p class="c1-desc">${p.desc}</p>
      <div class="c1-price">S$<span class="roll" data-plan="${i}"></span><small>/month</small></div>
      <p class="c1-bill">billed monthly</p>
      <a class="c1-btn" href="#try">${p.btn}</a>
      <ul class="c1-feats">${p.feats.map(([k, t]) => `<li>${ico(k)}${t}</li>`).join('')}</ul>
      <div class="c1-inc"><h4>Every plan includes:</h4><ul>${INCLUDES.map((t) => `<li><span class="chk">${CHK}</span>${t}</li>`).join('')}</ul></div>
    </article></div>`).join('');
  const thumb = $('.p1-thumb');
  function moveThumb() {
    const on = $('.p1-switch button[aria-pressed="true"]');
    if (!on || !on.offsetWidth) return;
    thumb.style.left = on.offsetLeft + 'px';
    thumb.style.width = on.offsetWidth + 'px';
  }
  function setFreq(f) {
    $$('.freq button').forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.freq === f)));
    $$('#p1-grid .roll').forEach((el) => setRoll(el, perMonth(PLANS[+el.dataset.plan], f)));
    $$('#p1-grid .c1-bill').forEach((el, i) => {
      el.textContent = f === 'yearly'
        ? `billed yearly, S$${(perMonth(PLANS[i], f) * 12).toLocaleString('en-SG')} a year`
        : 'billed monthly';
    });
    $$('#p1-grid .off').forEach((el) => { el.hidden = f !== 'yearly'; });
    moveThumb();
  }
  $$('.freq button').forEach((b) => b.addEventListener('click', () => setFreq(b.dataset.freq)));
  window.addEventListener('resize', moveThumb);
  setFreq('monthly');

  // fade the pricing section in, one piece after another, the first time it scrolls into view
  const rvs = $$('.pv1 .rv');
  const reveal = () => rvs.forEach((el, i) => { el.style.transitionDelay = (i * 0.12) + 's'; el.classList.add('in'); });
  if (reduce || !('IntersectionObserver' in window)) reveal();
  else {
    const io = new IntersectionObserver(([e]) => { if (e.isIntersecting) { reveal(); io.disconnect(); } }, { threshold: 0.2 });
    io.observe($('.pv1'));
  }

  document.fonts?.ready.then(moveThumb);

  /* ---------- nav: adds a shadow once you scroll, and opens/closes the phone menu ---------- */
  const nav = $('#nav'), toggle = $('.nav-toggle'), mnav = $('#mnav');
  const onScroll = () => nav.classList.toggle('scrolled', window.scrollY > 8);
  window.addEventListener('scroll', onScroll, { passive: true });
  onScroll();
  toggle.addEventListener('click', () => {
    const open = toggle.getAttribute('aria-expanded') === 'true';
    toggle.setAttribute('aria-expanded', String(!open));
    toggle.setAttribute('aria-label', open ? 'Open menu' : 'Close menu');
    mnav.hidden = open;
  });
  $$('#mnav a').forEach((a) => a.addEventListener('click', () => {
    toggle.setAttribute('aria-expanded', 'false'); toggle.setAttribute('aria-label', 'Open menu'); mnav.hidden = true;
  }));

  /* ---------- smooth scroll ----------
     Uses the Lenis library (loaded from a CDN in index.html). If it fails to load, the page
     still works with normal scrolling. Menu links stop 76px above a section so the
     sticky nav does not cover the heading. */
  window.addEventListener('load', () => {
    if (reduce || typeof window.Lenis !== 'function') return;
    const lenis = new window.Lenis({ lerp: 0.11, wheelMultiplier: 1 });
    window.__lenis = lenis;
    const raf = (t) => { lenis.raf(t); requestAnimationFrame(raf); };
    requestAnimationFrame(raf);
    $$('a[href^="#"]').forEach((a) => a.addEventListener('click', (e) => {
      const id = a.getAttribute('href');
      const el = id.length > 1 && document.querySelector(id);
      if (!el) return;
      e.preventDefault();
      lenis.scrollTo(el, { offset: id === '#top' ? -200 : -76 });
    }));
  });
})();
