"use server";
// Cancel, move or mark a booking. These call the same database functions the bot uses, as the signed-in person, so the database
// decides who may do what and writes the notifications itself (client, provider and staff chat; never the person who acted).
import { redirect } from "next/navigation";
import { supabaseServer } from "@/lib/supabase";
import { getHub, ymdIn } from "@/lib/hub";


const str = (f: FormData, k: string) => String(f.get(k) ?? "").trim();
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const back = (f: FormData, code: string, keep = false) => {
  const b = str(f, "back");
  const base = b.startsWith("/dashboard/calendar") ? b : "/dashboard/calendar";
  const u = new URL(base, "http://x");
  u.searchParams.set("m", code);
  if (!keep) u.searchParams.delete("b");
  redirect(`${u.pathname}${u.search}`);
};

export async function cancelBooking(f: FormData) {
  const id = str(f, "id");
  if (!UUID.test(id)) back(f, "failed");
  const supabase = await supabaseServer();
  const { data, error } = await supabase.rpc("cancel_service_booking", { p_booking: id, p_enforce_cutoff: false });
  back(f, error ? "denied" : data === "cancelled" ? "cancelled" : "failed");
}

export async function rescheduleBooking(f: FormData) {
  const id = str(f, "id"), when = str(f, "when");
  if (!UUID.test(id) || Number.isNaN(Date.parse(when))) back(f, "failed", true);
  const supabase = await supabaseServer();
  const { data, error } = await supabase.rpc("reschedule_booking", { p_booking: id, p_new_start: new Date(when).toISOString(), p_enforce_cutoff: false });
  back(f, error ? "denied" : data === "rescheduled" ? "rescheduled" : data === "unavailable" ? "unavailable" : "failed", true);
}

export async function markBooking(f: FormData) {
  const id = str(f, "id"), status = str(f, "status");
  if (!UUID.test(id) || !["attended", "no_show", "confirmed"].includes(status)) back(f, "failed", true);
  const supabase = await supabaseServer();
  const { data: row } = await supabase.from("bookings").select("start_at,status").eq("id", id).maybeSingle();
  if (!row || row.status === "cancelled") back(f, "failed", true);
  if (status !== "confirmed" && new Date(row!.start_at).getTime() > Date.now()) back(f, "early", true);
  const { data, error } = await supabase.from("bookings").update({ status }).eq("id", id).neq("status", "cancelled").select("id");
  back(f, error || !data?.length ? "denied" : "marked", true);
}

// Staff add a booking (phone call, walk-in). The database finds or creates the client by phone and applies the normal rules.
export async function staffBook(f: FormData) {
  const service = str(f, "service"), provider = str(f, "provider"), when = str(f, "when");
  if (!UUID.test(service) || !UUID.test(provider) || Number.isNaN(Date.parse(when)) || str(f, "name").length < 1) back(f, str(f, "name") ? "failed" : "name", true);
  const hub = await getHub();
  if (!hub.workspace) back(f, "failed");
  const supabase = await supabaseServer();
  const { data, error } = await supabase.rpc("staff_book", {
    p_workspace: hub.workspace!.id, p_service: service, p_provider: provider, p_start: new Date(when).toISOString(),
    p_name: str(f, "name"), p_phone: str(f, "phone") || null, p_email: str(f, "email") || null, p_student_name: str(f, "student") || null,
  });
  if (error) {
    const m = error.message;
    back(f, /Phone number/.test(m) ? "phone" : /Email/.test(m) ? "email" : /name/i.test(m) ? "name" : /Not allowed/.test(m) ? "denied" : "failed", true);
  }
  const row = (data as { booking_id: string; client_on_bot: boolean }[] | null)?.[0];
  if (!row) back(f, "unavailable", true);
  redirect(`/dashboard/calendar?v=week&d=${ymdIn(hub.workspace!.timezone, new Date(when))}&b=${row!.booking_id}&m=${row!.client_on_bot ? "created" : "created_off"}`);
}
