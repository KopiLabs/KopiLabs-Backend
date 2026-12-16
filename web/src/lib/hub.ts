// Server-only helpers for the dashboard. Queries run as the signed-in person, so row level security limits what comes back:
// owners and admins see the whole business, a tutor sees only their own lessons and none of the waiting chats.
import { cache } from "react";
import { redirect } from "next/navigation";
import { supabaseServer } from "@/lib/supabase";

export type Workspace = {
  id: string;
  name: string;
  slug: string | null;
  timezone: string;
  template: string;
  type: "business" | "solo";
  labels: Record<string, string>;
};
type Role = "owner" | "admin" | "provider";
export type Hub = { userId: string; email: string } & ({ role: Role; workspace: Workspace } | { role: null; workspace: null });

export const getHub = cache(async (): Promise<Hub> => {
  const supabase = await supabaseServer();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) redirect("/login");
  const { data } = await supabase
    .from("members")
    .select("role, workspace:workspaces(id,name,slug,timezone,template,type,labels)")
    .eq("user_id", user.id)
    .order("created_at")
    .limit(1);
  const row = data?.[0] as unknown as { role: Role; workspace: Workspace } | undefined;
  if (!row?.workspace) return { userId: user.id, email: user.email ?? "", role: null, workspace: null };
  return { userId: user.id, email: user.email ?? "", role: row.role, workspace: row.workspace };
});

// One word list for every kind of business. Every word comes from the business's own labels (set by its template, editable later),
// so nothing here knows about tuition, salons or clinics. Missing labels fall back to neutral words.
export type Vocab = {
  provider: string; providers: string; client: string; clients: string; session: string; sessions: string;
  contacts: string; guardian: string | null; newLabel: string;
};
const plural = (w: string) => (/[^aeiou]y$/i.test(w) ? w.slice(0, -1) + "ies" : /(s|x|ch|sh)$/i.test(w) ? w + "es" : w + "s");
export function vocab(w: Workspace): Vocab {
  const l = w.labels ?? {};
  const provider = l.provider || "Team member", client = l.contact || "Client", session = l.booking || "Appointment";
  return {
    provider, providers: l.providers || plural(provider), client, clients: l.clients || plural(client), session, sessions: l.sessions || plural(session),
    // "Families" style page names only make sense for a business with a team; a solo practice just lists its clients.
    contacts: w.type === "business" && l.group ? l.group : l.clients || plural(client),
    guardian: l.guardian || null,
    newLabel: `New ${session.toLowerCase()}`,
  };
}

/* ───── time zones: "today" means today in the business's own zone ───── */
function offsetMs(date: Date, tz: string) {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone: tz, hourCycle: "h23", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit",
  }).formatToParts(date);
  const g = (t: string) => Number(parts.find((p) => p.type === t)!.value);
  return Date.UTC(g("year"), g("month") - 1, g("day"), g("hour"), g("minute"), g("second")) - date.getTime();
}
export const ymdIn = (tz: string, d: Date) => new Intl.DateTimeFormat("en-CA", { timeZone: tz }).format(d); // 2026-12-16
export const midnight = (ymd: string, tz: string) => {
  const guess = new Date(`${ymd}T00:00:00Z`);
  return new Date(guess.getTime() - offsetMs(guess, tz));
};
export const addDays = (ymd: string, n: number) => new Date(new Date(`${ymd}T00:00:00Z`).getTime() + n * 86400000).toISOString().slice(0, 10);
export function minutesIn(tz: string, d: Date) {
  const p = new Intl.DateTimeFormat("en-GB", { timeZone: tz, hourCycle: "h23", hour: "2-digit", minute: "2-digit" }).formatToParts(d);
  return Number(p.find((x) => x.type === "hour")!.value) * 60 + Number(p.find((x) => x.type === "minute")!.value);
}
export function dayRange(tz: string, now = new Date()) {
  const ymd = ymdIn(tz, now);
  return { start: midnight(ymd, tz), end: midnight(addDays(ymd, 1), tz) };
}
// Monday to Sunday containing today.
export function weekDays(tz: string, now = new Date()) {
  const ymd = ymdIn(tz, now);
  const dow = (new Date(`${ymd}T00:00:00Z`).getUTCDay() + 6) % 7; // Mon = 0
  const mon = addDays(ymd, -dow);
  return Array.from({ length: 7 }, (_, i) => {
    const d = addDays(mon, i);
    return { ymd: d, start: midnight(d, tz), end: midnight(addDays(d, 1), tz), today: d === ymd };
  });
}

/* ───── data ───── */
export type BookingRow = {
  id: string; student_name: string; start_at: string; end_at: string; created_at: string;
  status: "confirmed" | "cancelled" | "attended" | "no_show";
  service_id: string | null; provider_id: string | null;
  service: { name: string; duration_min: number; is_trial: boolean; capacity: number } | null;
  provider: { name: string } | null;
  parent: { name: string } | null;
};
const BOOKING_COLS =
  "id,student_name,start_at,end_at,created_at,status,service_id,provider_id,service:services(name,duration_min,is_trial,capacity),provider:providers(name),parent:contacts!bookings_parent_contact_id_fkey(name)";

export async function bookingsBetween(w: Workspace, from: Date, to: Date): Promise<BookingRow[]> {
  const supabase = await supabaseServer();
  const { data } = await supabase.from("bookings").select(BOOKING_COLS).eq("workspace_id", w.id).neq("status", "cancelled")
    .gte("start_at", from.toISOString()).lt("start_at", to.toISOString()).order("start_at");
  return (data ?? []) as unknown as BookingRow[];
}

export type Provider = { id: string; name: string; user_id: string | null };
export async function providersOf(w: Workspace): Promise<Provider[]> {
  const supabase = await supabaseServer();
  const { data } = await supabase.from("providers").select("id,name,user_id").eq("workspace_id", w.id).eq("active", true).order("name");
  return (data ?? []) as Provider[];
}

export type Waiting = { name: string; text: string; waitMin: number };
// People who asked for a person. Only owners and admins can read these (row level security), so a tutor gets an empty list.
export async function waitingFor(w: Workspace): Promise<Waiting[]> {
  const supabase = await supabaseServer();
  const { data } = await supabase.from("staff_threads").select("reason,handed_off_at,contact:contacts(name)")
    .eq("workspace_id", w.id).eq("status", "staff").order("handed_off_at");
  const now = Date.now();
  return ((data ?? []) as unknown as { reason: string; handed_off_at: string; contact: { name: string } | null }[]).map((r) => ({
    name: r.contact?.name ?? "Someone",
    text: r.reason || "Asked to talk to a person",
    waitMin: Math.max(0, Math.round((now - new Date(r.handed_off_at).getTime()) / 60000)),
  }));
}

export type Enquiry = { name: string; text: string; kind: "Trial" | "New"; at: string };
// New in the last 24 hours: trial bookings, and new leads.
export async function newEnquiries(w: Workspace): Promise<Enquiry[]> {
  const supabase = await supabaseServer();
  const since = new Date(Date.now() - 86400000).toISOString();
  const [leads, trials] = await Promise.all([
    supabase.from("leads").select("parent_name,student_name,notes,preferred_time,created_at").eq("workspace_id", w.id).eq("stage", "new").gte("created_at", since),
    supabase.from("bookings").select(BOOKING_COLS).eq("workspace_id", w.id).neq("status", "cancelled").gte("created_at", since),
  ]);
  const out: Enquiry[] = [];
  for (const b of ((trials.data ?? []) as unknown as BookingRow[]).filter((x) => x.service?.is_trial))
    out.push({ name: b.parent?.name ?? b.student_name, text: `Booked ${/^[aeiou]/i.test(b.service!.name) ? "an" : "a"} ${b.service!.name.toLowerCase()}`, kind: "Trial", at: b.created_at });
  for (const l of (leads.data ?? []) as { parent_name: string; student_name: string; notes: string; preferred_time: string; created_at: string }[])
    out.push({ name: l.parent_name || l.student_name || "New enquiry", text: l.notes || l.preferred_time || "Asked about a place", kind: "New", at: l.created_at });
  return out.sort((a, b) => b.at.localeCompare(a.at));
}

// Free times a booking can move to: the same list the bot and booking page offer (backend decides, so hours, leave and clashes are respected).
export async function freeTimes(serviceId: string, providerId: string, days = 21): Promise<string[]> {
  const supabase = await supabaseServer();
  const from = new Date(), to = new Date(Date.now() + days * 86400000);
  const { data } = await supabase.rpc("bookable_times", { p_service: serviceId, p_from: from.toISOString().slice(0, 10), p_to: to.toISOString().slice(0, 10), p_provider: providerId });
  return ((data ?? []) as { start_at: string }[]).map((r) => r.start_at).slice(0, 60);
}

export type Service = { id: string; name: string; duration_min: number };
export async function servicesOf(w: Workspace): Promise<Service[]> {
  const supabase = await supabaseServer();
  const { data } = await supabase.from("services").select("id,name,duration_min").eq("workspace_id", w.id).eq("active", true).order("name");
  return (data ?? []) as Service[];
}

export type Contact = {
  id: string; kind: "parent" | "student"; name: string; phone: string | null; email: string | null; parent_id: string | null;
  level: string | null; status: "active" | "paused" | "left"; chat_id: string | null; created_at: string;
};
export type ContactBooking = {
  id: string; parent_contact_id: string | null; student_contact_id: string | null; student_name: string; start_at: string;
  status: "confirmed" | "cancelled" | "attended" | "no_show" | "late_cancelled"; service: { name: string } | null; provider: { name: string } | null;
};
// Everyone this person may see (owners/admins: all; a provider: only the clients on their own bookings; row level security decides).
export async function contactsAndBookings(w: Workspace) {
  const supabase = await supabaseServer();
  const [c, b] = await Promise.all([
    supabase.from("contacts").select("id,kind,name,phone,email,parent_id,level,status,chat_id,created_at").eq("workspace_id", w.id).order("name").limit(1000),
    supabase.from("bookings").select("id,parent_contact_id,student_contact_id,student_name,start_at,status,service:services(name),provider:providers(name)")
      .eq("workspace_id", w.id).order("start_at", { ascending: false }).limit(3000),
  ]);
  return { contacts: (c.data ?? []) as Contact[], bookings: (b.data ?? []) as unknown as ContactBooking[] };
}
