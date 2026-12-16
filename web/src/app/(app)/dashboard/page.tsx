import {
  bookingsBetween, dayRange, getHub, minutesIn, newEnquiries, providersOf, vocab, waitingFor, weekDays,
  type BookingRow, type Provider, type Waiting, type Enquiry,
} from "@/lib/hub";
import { TINTS, groupLessons, hourLabel, type Lesson } from "@/lib/calendar";
import { createBusiness } from "../actions";
import { INDUSTRIES } from "@/lib/industries";
import { Logo } from "../Logo";
import { Shell } from "./Shell";

export const dynamic = "force-dynamic";

const SETUP_ERRORS: Record<string, string> = {
  name: "Give your business a name (2 to 80 characters).",
  failed: "We couldn't set that up. Try again, or use a different name.",
};

function SetupForm({ error }: { error?: string }) {
  return (
    <main className="auth">
      <form className="auth-card" action={createBusiness}>
        <Logo />
        <h1>Set up your business</h1>
        <p className="sub">This takes a minute. You can change everything later.</p>
        {error && SETUP_ERRORS[error] && <div className="alert" role="alert">{SETUP_ERRORS[error]}</div>}
        <div className="field">
          <label htmlFor="name">Business name</label>
          <input className="input" id="name" name="name" maxLength={80} required />
        </div>
        <div className="field">
          <label htmlFor="type">Who is it for?</label>
          <select className="input" id="type" name="type" defaultValue="business">
            <option value="business">A business with a team</option>
            <option value="solo">Just me</option>
          </select>
        </div>
        <div className="field">
          <label htmlFor="template">What kind of business?</label>
          <select className="input" id="template" name="template" defaultValue="" required>
            <option value="" disabled>Choose one…</option>
            {INDUSTRIES.map((i) => <option key={i.id} value={i.id}>{i.label}</option>)}
          </select>
          <span className="note">This sets the words you see, like Client or Patient. You can change them later.</span>
        </div>
        <button className="btn primary block" type="submit">Create</button>
      </form>
    </main>
  );
}

/* ───── small helpers ───── */
const pl = (n: number, one: string, many: string) => `${n} ${n === 1 ? one : many}`;
const initials = (s: string) => s.split(/\s+/).map((x) => x[0]).slice(0, 2).join("").toUpperCase();

export default async function Today({ searchParams }: { searchParams: Promise<{ e?: string }> }) {
  const { e } = await searchParams;
  const hub = await getHub();
  if (!hub.workspace) return <SetupForm error={e} />;

  const w = hub.workspace;
  const v = vocab(w);
  const solo = w.type === "solo";
  const tutor = hub.role === "provider";
  const lead = !tutor; // owners, admins and solo owners handle the chats; a tutor only sees their own lessons

  const day = dayRange(w.timezone);
  const week = weekDays(w.timezone);
  const [allProviders, todayRows, weekRows, waiting, enquiries] = await Promise.all([
    providersOf(w),
    bookingsBetween(w, day.start, day.end),
    tutor ? bookingsBetween(w, week[0].start, week[6].end) : Promise.resolve([] as BookingRow[]),
    lead ? waitingFor(w) : Promise.resolve([] as Waiting[]),
    lead && !solo ? newEnquiries(w) : Promise.resolve([] as Enquiry[]),
  ]);
  const providers = tutor ? allProviders.filter((p) => p.user_id === hub.userId) : allProviders;
  const lessons = groupLessons(todayRows, allProviders);
  const weekLessons = groupLessons(weekRows, allProviders);

  const now = new Date();
  const nowMin = minutesIn(w.timezone, now);
  const fmt = (iso: string) => new Intl.DateTimeFormat("en-SG", { timeZone: w.timezone, hour: "numeric", minute: "2-digit", hour12: true }).format(new Date(iso)).toLowerCase();
  const today = new Intl.DateTimeFormat("en-SG", { timeZone: w.timezone, weekday: "short", day: "numeric", month: "short" }).format(now);
  const isDone = (l: Lesson) => new Date(l.end).getTime() <= now.getTime();
  const done = lessons.filter(isDone).length;
  const people = new Set(todayRows.map((b) => b.student_name.toLowerCase())).size;
  const onTrial = new Set(todayRows.filter((b) => b.service?.is_trial).map((b) => b.student_name.toLowerCase())).size;
  const sortedWaiting = [...waiting].sort((a, b) => b.waitMin - a.waitMin);
  const next = lessons.find((l) => new Date(l.start).getTime() > now.getTime());

  const statusTag = (l: Lesson) =>
    l.status === "attended" ? <span className="tag teal">Attended</span>
    : l.status === "no_show" ? <span className="tag red">No-show</span>
    : isDone(l) ? <span className="tag">Done</span>
    : new Date(l.start).getTime() <= now.getTime() ? <span className="tag amber">Now</span>
    : <span className="tag">Upcoming</span>;

  /* hourly timeline: one row per provider, across the hours that matter today */
  const mins = (iso: string) => minutesIn(w.timezone, new Date(iso));
  let h0 = 9 * 60, h1 = 21 * 60;
  if (lessons.length) {
    h0 = Math.max(0, Math.floor((Math.min(...lessons.map((l) => mins(l.start))) - 60) / 60) * 60);
    h1 = Math.min(24 * 60, Math.ceil((Math.max(...lessons.map((l) => mins(l.end))) + 60) / 60) * 60);
    if (h1 - h0 < 6 * 60) h1 = Math.min(24 * 60, h0 + 6 * 60);
  }
  const span = h1 - h0;
  const pct = (m: number) => `${(((m - h0) / span) * 100).toFixed(2)}%`;
  const ticks = Array.from({ length: Math.floor(span / 60) + 1 }, (_, i) => h0 + i * 60);
  const lanes = providers.length ? providers : (Array.from(new Map(lessons.filter((l) => l.provider).map((l) => [l.providerId, l.provider!])).values()) as Provider[]);
  const tint = (id: string | null) => TINTS[Math.max(0, allProviders.findIndex((p) => p.id === id)) % TINTS.length];

  /* KPI row: it depends on who is looking, as in the design */
  const kpis: { label: string; value: string | number; sub: string; red?: boolean }[] = [
    { label: `${v.sessions} today`, value: lessons.length, sub: `${done} done · ${lessons.length - done} to go` },
    { label: `${v.clients} coming`, value: people, sub: `${onTrial} on a trial` },
  ];
  if (tutor) {
    kpis.push({ label: "This week", value: weekLessons.length, sub: v.sessions.toLowerCase() });
    kpis.push({ label: "Next up", value: next ? fmt(next.start).replace(":00", "").replace(" ", "") : "—", sub: next ? next.title : "done for today" });
  } else if (solo) {
    kpis.push({ label: "Match requests", value: 0, sub: "none new" });
    kpis.push({ label: "Waiting for you", value: sortedWaiting.length, red: sortedWaiting.length > 0, sub: sortedWaiting.length ? `oldest ${sortedWaiting[0].waitMin} min` : "all clear" });
  } else {
    kpis.push({ label: "New enquiries", value: enquiries.length, sub: "in the last 24 hours" });
    kpis.push({ label: "Waiting for staff", value: sortedWaiting.length, red: sortedWaiting.length > 0, sub: sortedWaiting.length ? `oldest ${sortedWaiting[0].waitMin} min` : "all clear" });
  }

  return (
    <Shell hub={hub} v={v} waiting={sortedWaiting.length}>
      <div className="top">
        <h1>Today</h1>
        <span className="date">{today}</span>
      </div>
      <div className="content">
        {lead && sortedWaiting.length > 0 && (
          <div className="alert-bar" role="status">
            <span className="pulse" aria-hidden />
            <b>{pl(sortedWaiting.length, `${v.guardian ? v.guardian.toLowerCase() : "person"} is`, `${v.guardian ? v.guardian.toLowerCase() + "s" : "people"} are`)} waiting for a reply</b>
            <span className="hide-m">· longest {sortedWaiting[0].waitMin} min</span>
            <a href="#waiting">Review →</a>
          </div>
        )}

        <section className="kpis" aria-label="Today at a glance">
          {kpis.map((k) => (
            <div className="kpi" key={k.label}>
              <small>{k.label}</small>
              <strong className={k.red ? "red" : ""}>{k.value}</strong>
              <span>{k.sub}</span>
            </div>
          ))}
        </section>

        <div className="grid">
          <section className="panel" aria-label="Schedule">
            <header>
              <span>{tutor ? "Your schedule" : solo ? "Your schedule" : "Schedule"}</span>
              <a className="btn sm ghost" href="/dashboard/calendar">Open calendar →</a>
            </header>
            {lessons.length === 0 ? (
              <div className="empty">
                <h3>No {v.sessions.toLowerCase()} today</h3>
                <p>{w.slug ? <>Bookings from the bot and your page show up here. Your page: <a href={`/${w.slug}`}>/{w.slug}</a></> : "Bookings from the bot and your page show up here."}</p>
              </div>
            ) : (
              <>
                <div className="lanes-wrap">
                  <div className="lanes" style={{ ["--hours" as string]: ticks.length - 1 }}>
                    <div className="lane lhead">
                      <span />
                      <div className="track">
                        {ticks.map((m) => <span key={m} className="tick" style={{ left: pct(m) }}>{hourLabel(m)}</span>)}
                      </div>
                    </div>
                    {lanes.map((p) => (
                      <div className="lane" key={p.id}>
                        <span className="nm"><i className="dot" style={{ background: tint(p.id).bd }} />{p.name}</span>
                        <div className="track">
                          {lessons.filter((l) => l.providerId === p.id).map((l) => {
                            const t = tint(l.providerId);
                            const s = mins(l.start), len = Math.max(30, (new Date(l.end).getTime() - new Date(l.start).getTime()) / 60000);
                            return (
                              <span key={l.key} className={`blk${isDone(l) ? " past" : ""}`} title={`${l.title} · ${fmt(l.start)}`}
                                style={{ left: pct(s), width: `calc(${((len / span) * 100).toFixed(2)}% - 3px)`, background: t.bg, borderColor: t.bd, color: t.tx }}>{l.title}</span>
                            );
                          })}
                        </div>
                      </div>
                    ))}
                    {nowMin >= h0 && nowMin <= h1 && (
                      <div className="nowl" style={{ left: `calc(120px + (100% - 120px) * ${((nowMin - h0) / span).toFixed(4)})` }} aria-label="Now" />
                    )}
                  </div>
                </div>
                <table className="tbl">
                  <thead><tr><th>Time</th><th>{v.session}</th><th className="hide-s">{v.provider}</th><th className="hide-s">{v.clients}</th><th className="r">Status</th></tr></thead>
                  <tbody>
                    {lessons.map((l) => (
                      <tr key={l.key}>
                        <td className="time">{fmt(l.start)}</td>
                        <td>
                          <b>{l.title}</b> {l.trial && <span className="tag red">Trial</span>}
                          <div className="sub">{Math.round((new Date(l.end).getTime() - new Date(l.start).getTime()) / 60000)} min{l.capacity > 1 ? ` · ${l.students.length} of ${l.capacity}` : ""}</div>
                        </td>
                        <td className="hide-s"><span className="person"><i className="dot" style={{ background: tint(l.providerId).bd }} />{l.provider?.name ?? "—"}</span></td>
                        <td className="hide-s soft">{l.students.map((s) => s.split(" ")[0]).join(", ")}</td>
                        <td className="r">{statusTag(l)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </>
            )}
          </section>

          <div className="col">
            {solo && lead && (
              <section className="panel">
                <header><span>Match requests</span><span className="note">Soon</span></header>
                <div className="empty small"><h3>No new requests</h3><p>Kopi Labs will send you new customers who need what you offer.</p></div>
              </section>
            )}
            {lead && (
              <section className="panel" id="waiting">
                <header><span>{solo ? "Waiting for you" : "Waiting for staff"}</span><span className="note">{sortedWaiting.length}</span></header>
                {sortedWaiting.length ? (
                  <div className="rows">
                    {sortedWaiting.map((x, i) => (
                      <div className="row" key={i}>
                        <span className="av">{initials(x.name)}</span>
                        <div><b>{x.name}</b><p>{x.text}</p></div>
                        <div className="meta"><span className="wait">{x.waitMin}m</span></div>
                      </div>
                    ))}
                  </div>
                ) : (
                  <div className="empty small"><h3>No one waiting</h3><p>The bot is handling every chat right now.</p></div>
                )}
              </section>
            )}
            {lead && !solo && (
              <section className="panel">
                <header><span>New enquiries</span><span className="note">{enquiries.length}</span></header>
                {enquiries.length ? (
                  <div className="rows">
                    {enquiries.map((x, i) => (
                      <div className="row" key={i}>
                        <span className="av">{initials(x.name)}</span>
                        <div><b>{x.name}</b><p>{x.text}</p></div>
                        <div className="meta"><span className={`tag ${x.kind === "Trial" ? "red" : "teal"}`}>{x.kind}</span></div>
                      </div>
                    ))}
                  </div>
                ) : (
                  <div className="empty small"><h3>No enquiries yet</h3><p>When someone messages your bot, they appear here.</p></div>
                )}
              </section>
            )}
            {tutor && (
              <section className="panel">
                <header><span>Your week</span></header>
                <div className="rows">
                  {week.map((d) => {
                    const n = weekLessons.filter((l) => l.start >= d.start.toISOString() && l.start < d.end.toISOString()).length;
                    const dd = new Intl.DateTimeFormat("en-SG", { timeZone: w.timezone, weekday: "short", day: "numeric", month: "short" }).format(d.start).split(" ");
                    return (
                      <div className="row week" key={d.ymd}>
                        <span className="note">{dd[0].replace(",", "")}</span><span>{dd[1]} {dd[2]}</span>
                        <span className="meta">{n ? pl(n, v.session.toLowerCase(), v.sessions.toLowerCase()) : "Free"}</span>
                      </div>
                    );
                  })}
                </div>
              </section>
            )}
          </div>
        </div>
      </div>
    </Shell>
  );
}
