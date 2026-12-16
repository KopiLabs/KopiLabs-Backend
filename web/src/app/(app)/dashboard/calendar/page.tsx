import { TINTS, groupLessons, hourLabel, timeLabel, tintFor, type Lesson } from "@/lib/calendar";
import { addDays, bookingsBetween, freeTimes, getHub, midnight, minutesIn, providersOf, servicesOf, vocab, ymdIn } from "@/lib/hub";
import { Shell } from "../Shell";
import { cancelBooking, markBooking, rescheduleBooking, staffBook } from "../booking-actions";

export const dynamic = "force-dynamic";

type View = "day" | "week" | "month";
const DAYS = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];
const dow = (ymd: string) => (new Date(`${ymd}T00:00:00Z`).getUTCDay() + 6) % 7; // Mon = 0
const monthStart = (ymd: string) => `${ymd.slice(0, 7)}-01`;
const addMonths = (ymd: string, n: number) => {
  const d = new Date(`${monthStart(ymd)}T00:00:00Z`);
  d.setUTCMonth(d.getUTCMonth() + n);
  return d.toISOString().slice(0, 10);
};
const validYmd = (s?: string) => !!s && /^\d{4}-\d{2}-\d{2}$/.test(s) && !Number.isNaN(Date.parse(`${s}T00:00:00Z`));

export default async function CalendarPage({ searchParams }: { searchParams: Promise<{ v?: string; d?: string; p?: string; b?: string; m?: string; new?: string; s?: string; pv?: string }> }) {
  const q = await searchParams;
  const hub = await getHub();
  if (!hub.workspace) return null;
  const w = hub.workspace;
  const v = vocab(w);
  const tutor = hub.role === "provider";
  const tz = w.timezone;

  const todayYmd = ymdIn(tz, new Date());
  const view: View = q.v === "day" || q.v === "month" ? q.v : "week";
  const ymd = validYmd(q.d) ? q.d! : todayYmd;

  const allProviders = await providersOf(w);
  const own = allProviders.find((p) => p.user_id === hub.userId)?.id;
  const filter = tutor ? own ?? "none" : allProviders.some((p) => p.id === q.p) ? q.p! : "all";

  // the days that are on screen
  let first: string, count: number;
  if (view === "day") { first = ymd; count = 1; }
  else if (view === "week") { first = addDays(ymd, -dow(ymd)); count = 7; }
  else {
    first = addDays(monthStart(ymd), -dow(monthStart(ymd)));
    const last = addDays(addMonths(ymd, 1), -1);
    count = (Math.floor((Date.parse(`${last}T00:00:00Z`) - Date.parse(`${first}T00:00:00Z`)) / 86400000 / 7) + 1) * 7;
  }
  const days = Array.from({ length: count }, (_, i) => addDays(first, i));
  const rows = await bookingsBetween(w, midnight(first, tz), midnight(addDays(first, count), tz));
  const lessons = groupLessons(rows, allProviders).filter((l) => filter === "all" || l.providerId === filter);
  const byDay = (d: string) => lessons.filter((l) => ymdIn(tz, new Date(l.start)) === d).sort((a, b) => a.start.localeCompare(b.start));
  const mins = (iso: string) => minutesIn(tz, new Date(iso));
  const lenMin = (l: Lesson) => Math.round((new Date(l.end).getTime() - new Date(l.start).getTime()) / 60000);

  const href = (o: { v?: View; d?: string; p?: string; b?: string; new?: boolean }) => {
    const sp = new URLSearchParams();
    sp.set("v", o.v ?? view);
    sp.set("d", o.d ?? ymd);
    const p = o.p ?? filter;
    if (p !== "all" && !tutor) sp.set("p", p);
    if (o.b) sp.set("b", o.b);
    if (o.new) sp.set("new", "1");
    return `/dashboard/calendar?${sp}`;
  };
  const prev = view === "month" ? addMonths(ymd, -1) : addDays(ymd, view === "day" ? -1 : -7);
  const nextD = view === "month" ? addMonths(ymd, 1) : addDays(ymd, view === "day" ? 1 : 7);
  const fmtDay = (d: string, o: Intl.DateTimeFormatOptions) => new Intl.DateTimeFormat("en-SG", { timeZone: "UTC", ...o }).format(new Date(`${d}T00:00:00Z`));
  const label = view === "day" ? fmtDay(ymd, { weekday: "short", day: "numeric", month: "long", year: "numeric" })
    : view === "month" ? fmtDay(ymd, { month: "long", year: "numeric" })
    : `${fmtDay(days[0], { day: "numeric", month: "short" })} – ${fmtDay(days[6], { day: "numeric", month: "short", year: "numeric" })}`;
  const clientsLine = (l: Lesson) => `${l.students.length} ${(l.students.length === 1 ? v.client : v.clients).toLowerCase()}`;

  /* time grid (day and week): 48px an hour, from 9am or the earliest lesson to 10pm or the latest */
  const PX = 48 / 60;
  let h0 = 9 * 60, h1 = 22 * 60;
  for (const l of lessons) {
    h0 = Math.min(h0, Math.floor(mins(l.start) / 60) * 60);
    h1 = Math.max(h1, Math.min(24 * 60, Math.ceil(mins(l.end) / 60) * 60));
  }
  const colH = (h1 - h0) * PX;
  const hours = Array.from({ length: (h1 - h0) / 60 }, (_, i) => h0 + i * 60);
  const nowMin = minutesIn(tz, new Date());

  // side-by-side columns for lessons that overlap in one column
  const lanesFor = (list: Lesson[]) => {
    const ends: number[] = [];
    const placed = list.map((l) => {
      const s = mins(l.start), e = s + lenMin(l);
      let k = ends.findIndex((x) => x <= s);
      if (k < 0) { k = ends.length; ends.push(0); }
      ends[k] = e;
      return { l, s, e, k, n: 1 };
    });
    placed.forEach((p) => { p.n = Math.max(...placed.filter((o) => o.s < p.e && p.s < o.e).map((o) => o.k + 1)); });
    return placed;
  };
  const ev = (p: ReturnType<typeof lanesFor>[number]) => {
    const t = tintFor(allProviders, p.l.providerId);
    return (
      <a className="ev" key={p.l.key} href={href({ b: p.l.bookings[0].id })} title={`${p.l.title} · ${timeLabel(p.s)} · ${p.l.provider?.name ?? ""}`}
        style={{ top: (p.s - h0) * PX + 1, height: (p.e - p.s) * PX - 3, left: `calc(3px + ${p.k} * (100% - 6px) / ${p.n})`, width: `calc((100% - 6px) / ${p.n} - ${p.n > 1 ? 2 : 0}px)`, background: t.bg, borderColor: t.bd, color: t.tx }}>
        <b>{p.l.title}</b>
        <span>{timeLabel(p.s)} · {p.l.provider?.name ?? "—"}</span>
        {p.e - p.s >= 90 && <span>{clientsLine(p.l)}</span>}
      </a>
    );
  };
  const nowLine = <div className="nowx" style={{ top: (nowMin - h0) * PX }} aria-label="Now" />;
  const showNow = nowMin >= h0 && nowMin <= h1;

  const lanePeople = filter === "all" ? allProviders : allProviders.filter((p) => p.id === filter);
  const grid = view === "week" ? (
    <div className="wk" style={{ ["--c" as string]: 7 }}>
      <div className="hd corner" />
      {days.map((d, i) => (
        <div className={`hd${d === todayYmd ? " today" : ""}`} key={d}>{DAYS[i]}<b>{fmtDay(d, { day: "numeric" })}</b></div>
      ))}
      <div className="gut">{hours.map((m) => <div key={m}>{hourLabel(m)}</div>)}</div>
      {days.map((d, i) => (
        <div className={`day${i > 4 ? " we" : ""}`} style={{ height: colH }} key={d}>
          {d === todayYmd && showNow && nowLine}
          {lanesFor(byDay(d)).map(ev)}
        </div>
      ))}
    </div>
  ) : (
    <div className="wk" style={{ ["--c" as string]: Math.max(1, lanePeople.length) }}>
      <div className="hd corner" />
      {lanePeople.map((p) => <div className="hd" key={p.id}><i className="dot" style={{ background: tintFor(allProviders, p.id).bd }} /><b>{p.name}</b></div>)}
      <div className="gut">{hours.map((m) => <div key={m}>{hourLabel(m)}</div>)}</div>
      {lanePeople.map((p) => (
        <div className="day" style={{ height: colH }} key={p.id}>
          {ymd === todayYmd && showNow && nowLine}
          {lanesFor(byDay(ymd).filter((l) => l.providerId === p.id)).map(ev)}
        </div>
      ))}
    </div>
  );

  const agenda = (list: string[]) => (
    <section className="panel agenda">
      {list.map((d) => {
        const dl = byDay(d);
        return (
          <div key={d}>
            <div className="ag-d">{fmtDay(d, { weekday: "short", day: "numeric", month: "short" })}{d === todayYmd ? " · Today" : ""}</div>
            {dl.length ? dl.map((l) => (
              <a className="ag" key={l.key} href={href({ b: l.bookings[0].id })}>
                <span className="tm">{timeLabel(mins(l.start))}<small>{lenMin(l)} min</small></span>
                <span className="st" style={{ background: tintFor(allProviders, l.providerId).bd }} />
                <span><b>{l.title}</b><p>{l.provider?.name ?? "—"} · {clientsLine(l)}</p></span>
              </a>
            )) : <div className="ag muted">Nothing booked</div>}
          </div>
        );
      })}
    </section>
  );

  const sel = q.b ? lessons.find((l) => l.bookings.some((b) => b.id === q.b)) : undefined;
  const FLASH: Record<string, [string, boolean]> = {
    cancelled: [`Cancelled. The ${v.client.toLowerCase()} and your team will be told.`, true],
    rescheduled: [`Moved. The ${v.client.toLowerCase()} and your team will be told.`, true],
    marked: ["Saved.", true],
    created: [`Booked. The ${v.client.toLowerCase()} and your team will be told.`, true],
    created_off: [`Booked. This ${v.client.toLowerCase()} isn't on the bot, so they won't get a message. Your team will be told.`, true],
    name: ["Type a name for the booking.", false],
    phone: ["That phone number doesn't look right.", false],
    email: ["That email doesn't look right.", false],
    unavailable: [`That time isn't free, or it's outside working hours. Pick another time.`, false],
    early: ["You can only mark this once it has started.", false],
    denied: ["You aren't allowed to change that booking.", false],
    failed: ["That didn't work. Refresh and try again.", false],
  };
  const flash = q.m ? FLASH[q.m] : undefined;
  const selRow = sel ? rows.find((r) => r.id === sel.bookings[0].id) : undefined;
  const slots = sel && selRow?.service_id && selRow.provider_id ? await freeTimes(selRow.service_id, selRow.provider_id) : [];
  const slotLabel = (iso: string) => `${fmtDay(ymdIn(tz, new Date(iso)), { weekday: "short", day: "numeric", month: "short" })} · ${timeLabel(mins(iso))}`;
  const started = sel ? new Date(sel.start).getTime() <= Date.now() : false;
  const drawer = sel && (
    <>
      <aside className="drawer" role="dialog" aria-label={`${v.session} details`}>
        <div className="dh">
          <div>
            <h2>{sel.title} {sel.trial && <span className="tag red">Trial</span>}</h2>
            <p>{fmtDay(ymdIn(tz, new Date(sel.start)), { weekday: "long", day: "numeric", month: "long" })} · {timeLabel(mins(sel.start))} to {timeLabel(mins(sel.end))} ({lenMin(sel)} min)</p>
            <p>{v.provider}: <b>{sel.provider?.name ?? "—"}</b></p>
          </div>
          <a className="btn sm ghost" href={href({})}>Close</a>
        </div>
        {sel.bookings.map((b) => {
          const here = href({ b: sel.bookings[0].id });
          const hidden = (<><input type="hidden" name="id" value={b.id} /><input type="hidden" name="back" value={here} /></>);
          return (
            <div className="dc" key={b.id}>
              <div className="dr">
                <div><b>{b.name}</b>{b.by && b.by !== b.name && <p>{v.guardian ?? "Booked by"}: {b.by}</p>}</div>
                {b.status === "attended" && <span className="tag teal">Attended</span>}
                {b.status === "no_show" && <span className="tag red">No-show</span>}
              </div>
              {b.status === "confirmed" ? (
                <>
                  {started && (
                    <div className="acts">
                      <form action={markBooking}>{hidden}<input type="hidden" name="status" value="attended" /><button className="btn sm" type="submit">Mark attended</button></form>
                      <form action={markBooking}>{hidden}<input type="hidden" name="status" value="no_show" /><button className="btn sm" type="submit">Mark no-show</button></form>
                    </div>
                  )}
                  <details>
                    <summary>Reschedule</summary>
                    <form action={rescheduleBooking} className="inl">{hidden}
                      <select className="input" name="when" required defaultValue="">
                        <option value="" disabled>{slots.length ? "Pick a new time…" : "No free times in the next 3 weeks"}</option>
                        {slots.map((t) => <option key={t} value={t}>{slotLabel(t)}</option>)}
                      </select>
                      <button className="btn sm primary" type="submit" disabled={!slots.length}>Move</button>
                    </form>
                    <p className="note">The {v.client.toLowerCase()} and your team will be told about the new time.</p>
                  </details>
                  <details>
                    <summary className="danger">Cancel this {v.session.toLowerCase()}</summary>
                    <p className="note">This tells the {v.client.toLowerCase()} and your team. It can&apos;t be undone from here.</p>
                    <form action={cancelBooking}>{hidden}<button className="btn sm danger" type="submit">Yes, cancel it</button></form>
                  </details>
                </>
              ) : (
                <div className="acts">
                  <form action={markBooking}>{hidden}<input type="hidden" name="status" value="confirmed" /><button className="btn sm" type="submit">Undo</button></form>
                </div>
              )}
            </div>
          );
        })}
      </aside>
    </>
  );

  const wantNew = q.new === "1" && !sel && allProviders.length > 0;
  const services = wantNew ? await servicesOf(w) : [];
  const chosenService = services.find((x) => x.id === q.s);
  const newProvider = allProviders.find((p) => p.id === (tutor ? own : q.pv));
  const newSlots = wantNew && chosenService && newProvider ? await freeTimes(chosenService.id, newProvider.id) : [];
  const here = href({ new: true }) + (chosenService ? `&s=${chosenService.id}` : "") + (newProvider && !tutor ? `&pv=${newProvider.id}` : "");
  const newCard = wantNew && (
    <aside className="drawer" role="dialog" aria-label={`New ${v.session.toLowerCase()}`}>
      <div className="dh"><h2>New booking</h2><a className="btn sm ghost" href={href({})}>Close</a></div>
      <form method="get" action="/dashboard/calendar" className="dc">
        <input type="hidden" name="new" value="1" /><input type="hidden" name="v" value={view} /><input type="hidden" name="d" value={ymd} />
        <label className="fl">What for?
          <select className="input" name="s" required defaultValue={chosenService?.id ?? ""}>
            <option value="" disabled>Pick one…</option>
            {services.map((x) => <option key={x.id} value={x.id}>{x.name} ({x.duration_min} min)</option>)}
          </select>
        </label>
        {!tutor && (
          <label className="fl">With who?
            <select className="input" name="pv" required defaultValue={newProvider?.id ?? ""}>
              <option value="" disabled>Pick one…</option>
              {allProviders.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select>
          </label>
        )}
        <button className="btn sm" type="submit">{chosenService && newProvider ? "Refresh times" : "Show free times"}</button>
      </form>
      {chosenService && newProvider && (
        <form action={staffBook} className="dc">
          <input type="hidden" name="service" value={chosenService.id} /><input type="hidden" name="provider" value={newProvider.id} /><input type="hidden" name="back" value={here} />
          <label className="fl">When?
            <select className="input" name="when" required defaultValue="">
              <option value="" disabled>{newSlots.length ? "Pick a time…" : "No free times in the next 3 weeks"}</option>
              {newSlots.map((t) => <option key={t} value={t}>{slotLabel(t)}</option>)}
            </select>
          </label>
          <label className="fl">{v.guardian ? `${v.guardian}'s name` : `${v.client}'s name`}
            <input className="input" name="name" maxLength={80} required />
          </label>
          {v.guardian && <label className="fl">{v.client}&apos;s name <span className="note">(leave blank if it&apos;s the same person)</span><input className="input" name="student" maxLength={80} /></label>}
          <label className="fl">Phone <span className="note">(so we can find them again)</span><input className="input" name="phone" inputMode="tel" maxLength={20} /></label>
          <label className="fl">Email <span className="note">(optional)</span><input className="input" name="email" type="email" maxLength={120} /></label>
          <p className="note">If this {v.client.toLowerCase()} is already on the bot, they get a message. If not, your team is told and nobody can message them.</p>
          <button className="btn primary" type="submit" disabled={!newSlots.length}>Book it</button>
        </form>
      )}
    </aside>
  );

  return (
    <Shell hub={hub} v={v} active="calendar">
      <div className="top"><h1>Calendar</h1><span className="date">{label}</span></div>
      {drawer}
      {newCard}
      <div className={`content${sel || wantNew ? " with-drawer" : ""}`}>
        {flash && <div className={flash[1] ? "ok-bar" : "alert-bar"} role="status">{flash[0]}</div>}
        {allProviders.length === 0 ? (
          <section className="panel">
            <div className="empty">
              <h3>Your calendar is empty</h3>
              <p>Add {v.providers.toLowerCase()}, their hours and your services. Bookings from the bot and your booking page will appear here.</p>
            </div>
          </section>
        ) : (
          <>
            <div className="tool">
              <a className="btn sm" href={href({ d: todayYmd })}>Today</a>
              <a className="btn sm" href={href({ d: prev })} aria-label="Previous">‹</a>
              <a className="btn sm" href={href({ d: nextD })} aria-label="Next">›</a>
              <span className="lbl">{label}</span>
              <span className="sp" />
              <a className="btn sm primary" href={href({ new: true })}>+ New booking</a>
              {!tutor && (
                <div className="pills" role="group" aria-label={`Filter by ${v.provider.toLowerCase()}`}>
                  <a href={href({ p: "all" })} aria-pressed={filter === "all"}>All</a>
                  {allProviders.map((p, i) => (
                    <a key={p.id} href={href({ p: p.id })} aria-pressed={filter === p.id}><i className="dot" style={{ background: TINTS[i % TINTS.length].bd }} />{p.name}</a>
                  ))}
                </div>
              )}
              <div className="pills" role="group" aria-label="View">
                {(["day", "week", "month"] as const).map((x) => (
                  <a key={x} href={href({ v: x })} aria-pressed={view === x}>{x[0].toUpperCase() + x.slice(1)}</a>
                ))}
              </div>
            </div>

            {view === "month" ? (
              <section className="panel">
                <div className="mon">{DAYS.map((d) => <div className="wd" key={d}>{d}</div>)}</div>
                <div className="mon">
                  {days.map((d) => {
                    const dl = byDay(d);
                    const out = d.slice(0, 7) !== ymd.slice(0, 7);
                    return (
                      <a className={`mc${out ? " out" : ""}${d === todayYmd ? " today" : ""}`} key={d} href={href({ v: "day", d })}
                        aria-label={`${fmtDay(d, { weekday: "short", day: "numeric", month: "short" })}, ${dl.length} ${(dl.length === 1 ? v.session : v.sessions).toLowerCase()}`}>
                        <span className="n">{fmtDay(d, { day: "numeric" })}</span>
                        {dl.slice(0, 3).map((l) => {
                          const t = tintFor(allProviders, l.providerId);
                          return <span className="chp" key={l.key} style={{ background: t.bg, borderColor: t.bd, color: t.tx }}>{timeLabel(mins(l.start))} {l.title}</span>;
                        })}
                        {dl.length > 3 && <span className="more">+{dl.length - 3} more</span>}
                        <span className="dots">{dl.slice(0, 4).map((l) => <i key={l.key} style={{ background: tintFor(allProviders, l.providerId).bd }} />)}</span>
                      </a>
                    );
                  })}
                </div>
              </section>
            ) : (
              <>
                <section className="panel cal hide-s">{grid}</section>
                <div className="only-s">{agenda(days)}</div>
              </>
            )}
          </>
        )}
      </div>
    </Shell>
  );
}
