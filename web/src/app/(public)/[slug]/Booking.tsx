"use client";
import { useEffect, useState } from "react";

type Provider = { id: string; name: string };
type Service = { id: string; name: string; duration_min: number; price_cents: number; providers: Provider[] };
type Info = {
  business: { labels: Record<string, string> | null; name: string; address: string; hours: string; levels: string[] | null; cancel_cutoff_hours: number };
  services: Service[];
  tutor: { headline: string; bio: string; subjects: string[]; levels: string[]; id_verified: boolean } | null;
};
type Time = { start_at: string; provider_id: string | null; provider_name: string | null; tutors_free: number };

const day = (d: Date) => d.toLocaleDateString("en-CA"); // YYYY-MM-DD (the workspace timezone is Singapore; fine for a dummy)

export default function Booking({ slug }: { slug: string }) {
  const [info, setInfo] = useState<Info | null | "missing">(null);
  const [service, setService] = useState<Service | null>(null);
  const [provider, setProvider] = useState("");
  const [times, setTimes] = useState<Time[]>([]);
  const [slot, setSlot] = useState<Time | null>(null);
  const [forSelf, setForSelf] = useState(false);
  const [form, setForm] = useState({ name: "", phone: "", email: "", student: "", consent: false });
  const [msg, setMsg] = useState("");
  const [done, setDone] = useState<{ provider_name: string; telegram_link: string | null } | null>(null);

  useEffect(() => {
    fetch(`/api/b/${slug}`).then(async (r) => setInfo(r.ok ? await r.json() : "missing"));
  }, [slug]);

  useEffect(() => {
    if (!service) return;
    const from = new Date(), to = new Date(Date.now() + 13 * 86_400_000);
    const q = new URLSearchParams({ service: service.id, from: day(from), to: day(to) });
    if (provider) q.set("provider", provider);
    setSlot(null);
    fetch(`/api/b/${slug}/times?${q}`).then(async (r) => setTimes(r.ok ? (await r.json()).times : []));
  }, [slug, service, provider]);

  async function book() {
    if (!slot || !service) return;
    setMsg("");
    const res = await fetch(`/api/b/${slug}/book`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        service_id: service.id, start_at: slot.start_at, provider_id: slot.provider_id ?? (provider || null),
        name: form.name, phone: form.phone, email: form.email, student_name: forSelf || !(typeof info === "object" && info?.business.labels?.guardian) ? "" : form.student, consent: form.consent,
      }),
    });
    const data = await res.json();
    if (res.ok) setDone(data);
    else if (data.error === "slot_taken") { setMsg("Someone just took that time. Pick another."); setSlot(null); setProvider((p) => p); }
    else setMsg(data.error ?? "Could not book");
  }

  if (info === null) return <p>Loading…</p>;
  if (info === "missing") return <p>We could not find that page.</p>;
  if (done)
    return (
      <main>
        <h1>Booked!</h1>
        <p>With {done.provider_name}. {info.business.cancel_cutoff_hours}h notice to change.</p>
        {done.telegram_link && <p><a href={done.telegram_link} rel="noreferrer noopener">Get reminders on Telegram</a></p>}
      </main>
    );

  const L = info.business.labels ?? {};
  const who = (L.provider || "team member").toLowerCase(), thing = (L.booking || "appointment").toLowerCase(), guardian = L.guardian || "";
  return (
    <main>
      <h1>{info.business.name}</h1>
      <p>{info.business.address} {info.business.hours}</p>
      {info.tutor && <p>{info.tutor.headline}. {info.tutor.subjects.join(", ")}. {info.tutor.id_verified ? "[ID verified]" : ""}</p>}

      <h2>1. What would you like to book?</h2>
      {info.services.map((s) => (
        <div key={s.id}><button onClick={() => { setService(s); setProvider(""); }}>{s.name} ({s.duration_min} min{s.price_cents ? `, $${s.price_cents / 100}` : ""})</button></div>
      ))}

      {service && (
        <>
          <h2>2. Which {who}?</h2>
          <select value={provider} onChange={(e) => setProvider(e.target.value)}>
            <option value="">Anyone</option>
            {service.providers.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
          </select>
          <h2>3. Time</h2>
          {times.length === 0 && <p>No free times in the next 2 weeks.</p>}
          {times.slice(0, 40).map((t) => (
            <button key={t.start_at + (t.provider_id ?? "")} onClick={() => setSlot(t)} style={{ margin: 2, fontWeight: slot === t ? "bold" : "normal" }}>
              {new Date(t.start_at).toLocaleString("en-SG", { weekday: "short", day: "numeric", month: "short", hour: "numeric", minute: "2-digit" })}
            </button>
          ))}
        </>
      )}

      {slot && (
        <>
          <h2>4. Your details</h2>
          {guardian && <label><input type="checkbox" checked={forSelf} onChange={(e) => setForSelf(e.target.checked)} /> This {thing} is for me</label>}
          <p><input placeholder={forSelf || !guardian ? "Your name" : guardian ? `${guardian} name` : "Your name"} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></p>
          {guardian && !forSelf && <p><input placeholder="Name of the person attending" value={form.student} onChange={(e) => setForm({ ...form, student: e.target.value })} /></p>}
          <p><input placeholder="Phone" value={form.phone} onChange={(e) => setForm({ ...form, phone: e.target.value })} /></p>
          <p><input placeholder="Email (optional)" value={form.email} onChange={(e) => setForm({ ...form, email: e.target.value })} /></p>
          <label><input type="checkbox" checked={form.consent} onChange={(e) => setForm({ ...form, consent: e.target.checked })} /> I agree to the privacy notice [link to notice]</label>
          <p><button onClick={book} disabled={!form.consent}>Confirm booking</button></p>
          {msg && <p role="alert">{msg}</p>}
        </>
      )}
    </main>
  );
}
