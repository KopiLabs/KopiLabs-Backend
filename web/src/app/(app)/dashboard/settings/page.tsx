import { redirect } from "next/navigation";
import { getHub, vocab } from "@/lib/hub";
import { supabaseServer } from "@/lib/supabase";
import { addProvider, addService, saveHours, saveLinks, setProviderActive, setServiceActive } from "../settings-actions";
import { Shell } from "../Shell";

export const dynamic = "force-dynamic";

// Monday first, using the database's weekday numbers (0 = Sunday).
const WEEK: [number, string][] = [[1, "Monday"], [2, "Tuesday"], [3, "Wednesday"], [4, "Thursday"], [5, "Friday"], [6, "Saturday"], [0, "Sunday"]];
const FLASH: Record<string, [string, boolean]> = {
  saved: ["Saved.", true], service_added: ["Service added.", true], provider_added: ["Added.", true],
  name: ["Give it a name (up to 80 characters).", false], duration: ["Length must be between 5 and 480 minutes.", false],
  capacity: ["How many people at once must be between 1 and 100.", false], hours: ["Each day needs a start and an end, and the end must be after the start. Leave both blank for a day off.", false],
  denied: ["Only the owner or an admin can change settings.", false], failed: ["That didn't save. Refresh and try again.", false],
};
const hhmm = (t: string) => t.slice(0, 5);

export default async function Settings({ searchParams }: { searchParams: Promise<{ m?: string }> }) {
  const { m } = await searchParams;
  const hub = await getHub();
  if (!hub.workspace) redirect("/dashboard");
  if (hub.role !== "owner" && hub.role !== "admin") redirect("/dashboard");
  const w = hub.workspace;
  const v = vocab(w);
  const solo = w.type === "solo";
  const supabase = await supabaseServer();
  const [{ data: svcs }, { data: provs }, { data: links }, { data: rules }] = await Promise.all([
    supabase.from("services").select("id,name,duration_min,capacity,is_trial,active").eq("workspace_id", w.id).order("name"),
    supabase.from("providers").select("id,name,active").eq("workspace_id", w.id).order("name"),
    supabase.from("provider_services").select("provider_id,service_id"),
    supabase.from("availability_rules").select("provider_id,weekday,start_time,end_time").eq("workspace_id", w.id),
  ]);
  const services = svcs ?? [], providers = provs ?? [];
  const linked = new Set((links ?? []).map((l) => `${l.provider_id}:${l.service_id}`));
  const activeServices = services.filter((s) => s.active), activeProviders = providers.filter((p) => p.active);
  const flash = m ? FLASH[m] : undefined;
  const noHours = activeProviders.filter((p) => !(rules ?? []).some((r) => r.provider_id === p.id));
  const unlinked = activeProviders.filter((p) => !(links ?? []).some((l) => l.provider_id === p.id));

  return (
    <Shell hub={hub} v={v} active="settings">
      <div className="top"><h1>Settings</h1><span className="date">{w.name}</span></div>
      <div className="content">
        {flash && <div className={flash[1] ? "ok-bar" : "alert-bar"} role="status">{flash[0]}</div>}
        {(noHours.length > 0 || unlinked.length > 0 || activeServices.length === 0) && (
          <div className="alert-bar" role="status">
            <b>Before anyone can book:</b>&nbsp;
            {activeServices.length === 0 ? "add a service. " : ""}
            {unlinked.length > 0 ? `Say what ${unlinked.map((p) => p.name).join(", ")} can do. ` : ""}
            {noHours.length > 0 ? `Set working hours for ${noHours.map((p) => p.name).join(", ")}.` : ""}
          </div>
        )}

        <section className="panel">
          <header><span>Services</span><span className="note">{activeServices.length} active</span></header>
          <div className="rows">
            {services.map((s) => (
              <div className="row set" key={s.id}>
                <div>
                  <b className={s.active ? "" : "hid"}>{s.name}</b> {s.is_trial && <span className="tag red">Trial</span>} {!s.active && <span className="tag">Hidden</span>}
                  <p>{s.duration_min} min{s.capacity > 1 ? ` · up to ${s.capacity} at once` : ""}</p>
                </div>
                <form action={setServiceActive}><input type="hidden" name="id" value={s.id} /><input type="hidden" name="active" value={s.active ? "0" : "1"} />
                  <button className="btn sm" type="submit">{s.active ? "Hide" : "Show again"}</button></form>
              </div>
            ))}
          </div>
          <form action={addService} className="addrow">
            <label className="fl">Name<input className="input" name="name" maxLength={80} required placeholder="e.g. Haircut, Consultation, 60-minute session" /></label>
            <label className="fl">Minutes<input className="input" name="duration" type="number" min={5} max={480} step={5} defaultValue={60} required /></label>
            <label className="fl">At once<input className="input" name="capacity" type="number" min={1} max={100} defaultValue={1} required /></label>
            <label className="chk"><input type="checkbox" name="trial" /> First-time offer</label>
            <button className="btn primary" type="submit">Add service</button>
          </form>
        </section>

        <section className="panel">
          <header><span>{solo ? "You" : v.providers}</span><span className="note">{activeProviders.length} active</span></header>
          <div className="rows">
            {providers.map((p) => (
              <div className="row set" key={p.id}>
                <div><b className={p.active ? "" : "hid"}>{p.name}</b> {!p.active && <span className="tag">Hidden</span>}</div>
                {!solo && (
                  <form action={setProviderActive}><input type="hidden" name="id" value={p.id} /><input type="hidden" name="active" value={p.active ? "0" : "1"} />
                    <button className="btn sm" type="submit">{p.active ? "Hide" : "Show again"}</button></form>
                )}
              </div>
            ))}
          </div>
          {!solo && (
            <form action={addProvider} className="addrow">
              <label className="fl">Name<input className="input" name="name" maxLength={80} required placeholder={`${v.provider}'s name`} /></label>
              <button className="btn primary" type="submit">Add {v.provider.toLowerCase()}</button>
            </form>
          )}
          {!solo && <p className="note pad">Letting them log in comes later (invites). For now they appear on the calendar and can be booked.</p>}
        </section>

        {activeProviders.length > 0 && activeServices.length > 0 && (
          <section className="panel">
            <header><span>Who does what</span></header>
            <form action={saveLinks}>
              <div className="matrix" style={{ ["--n" as string]: activeProviders.length }}>
                <span />
                {activeProviders.map((p) => <b key={p.id}>{p.name}</b>)}
                {activeServices.map((s) => (
                  <div className="mrow" key={s.id}>
                    <span>{s.name}</span>
                    {activeProviders.map((p) => (
                      <label key={p.id} className="cell"><input type="checkbox" name="link" value={`${p.id}:${s.id}`} defaultChecked={linked.has(`${p.id}:${s.id}`)} aria-label={`${p.name} does ${s.name}`} /></label>
                    ))}
                  </div>
                ))}
              </div>
              <div className="addrow"><button className="btn primary" type="submit">Save</button></div>
            </form>
          </section>
        )}

        {activeProviders.map((p) => {
          const mine = (rules ?? []).filter((r) => r.provider_id === p.id);
          const split = WEEK.some(([d]) => mine.filter((r) => r.weekday === d).length > 1);
          return (
            <section className="panel" key={p.id}>
              <header><span>Working hours{activeProviders.length > 1 || !solo ? `: ${p.name}` : ""}</span></header>
              <form action={saveHours}>
                <input type="hidden" name="provider" value={p.id} />
                <div className="hours">
                  {WEEK.map(([d, label]) => {
                    const r = mine.find((x) => x.weekday === d);
                    return (
                      <div className="hrow" key={d}>
                        <span>{label}</span>
                        <input className="input" type="time" name={`start_${d}`} defaultValue={r ? hhmm(r.start_time) : ""} aria-label={`${label} start`} />
                        <span className="note">to</span>
                        <input className="input" type="time" name={`end_${d}`} defaultValue={r ? hhmm(r.end_time) : ""} aria-label={`${label} end`} />
                      </div>
                    );
                  })}
                </div>
                <p className="note pad">Leave a day blank for a day off. Clients can only book inside these hours.{split ? " This person has split hours on some days; saving keeps only the first window of each day." : ""}</p>
                <div className="addrow"><button className="btn primary" type="submit">Save hours</button></div>
              </form>
            </section>
          );
        })}
      </div>
    </Shell>
  );
}
