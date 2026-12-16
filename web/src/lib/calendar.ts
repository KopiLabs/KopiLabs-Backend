// Shared by the Today and Calendar pages: provider colours, grouping bookings into lessons, small time helpers.
import type { BookingRow, Provider } from "@/lib/hub";

export const TINTS = [
  { bg: "#e7f2f1", bd: "#2f8f8a", tx: "#1c5a56" },
  { bg: "#fbebe6", bd: "#c9432a", tx: "#8a2e1c" },
  { bg: "#f7eee2", bd: "#b57b3e", tx: "#6b4520" },
  { bg: "#edf3e3", bd: "#6f9a36", tx: "#43611c" },
];
export const hourLabel = (m: number) => { const h = Math.floor(m / 60) % 24; return `${((h + 11) % 12) + 1}${h < 12 ? "am" : "pm"}`; };
export const timeLabel = (m: number) => { const mm = m % 60; return mm ? `${hourLabel(m).replace(/(am|pm)/, `:${String(mm).padStart(2, "0")}$1`)}` : hourLabel(m); };
export const tintFor = (all: Provider[], id: string | null) => TINTS[Math.max(0, all.findIndex((p) => p.id === id)) % TINTS.length];

export type Lesson = { key: string; start: string; end: string; title: string; trial: boolean; capacity: number; provider: Provider | null; providerId: string | null; students: string[]; status: BookingRow["status"]; bookings: { id: string; name: string; status: BookingRow["status"]; by: string | null }[] };

export function groupLessons(rows: BookingRow[], providers: Provider[]): Lesson[] {
  // One lesson can have several students (a group class): same service, same provider, same start.
  const map = new Map<string, Lesson>();
  for (const b of rows) {
    const key = `${b.provider_id}|${b.service_id}|${b.start_at}`;
    const hit = map.get(key);
    if (hit) { hit.students.push(b.student_name); hit.bookings.push({ id: b.id, name: b.student_name, status: b.status, by: b.parent?.name ?? null }); }
    else
      map.set(key, {
        key, start: b.start_at, end: b.end_at, title: b.service?.name ?? "Booking", trial: !!b.service?.is_trial, capacity: b.service?.capacity ?? 1,
        providerId: b.provider_id, provider: providers.find((p) => p.id === b.provider_id) ?? (b.provider ? { id: b.provider_id ?? "", name: b.provider.name, user_id: null } : null),
        students: [b.student_name], status: b.status, bookings: [{ id: b.id, name: b.student_name, status: b.status, by: b.parent?.name ?? null }],
      });
  }
  return [...map.values()];
}

