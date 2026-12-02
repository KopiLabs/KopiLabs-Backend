import { NextResponse } from "next/server";
import { getBusiness, rpc, safeMessage } from "@/lib/db";
import { allow, clientIp } from "@/lib/limit";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
// The response carries a one-time claim link: never cache it, never send it as a referrer, never log it (docs/WEB_CONTRACT.md).
const HEADERS = { "Cache-Control": "no-store", "Referrer-Policy": "no-referrer" };
const reply = (body: unknown, status = 200) => NextResponse.json(body, { status, headers: HEADERS });

type Booked = { booking_id: string; provider_id: string; provider_name: string; claim_code: string };

// POST /api/b/<slug>/book
// { service_id, start_at, provider_id|null, name, phone, email?, student_name?, level?, mode?, consent }
// student_name empty = the person booking is the student (adult learners). consent must be true.
export async function POST(req: Request, { params }: { params: Promise<{ slug: string }> }) {
  if (!allow(`book:${clientIp(req)}`, 5, 10 * 60_000)) return reply({ error: "slow_down" }, 429);
  const { slug } = await params;
  let b: Record<string, unknown>;
  try {
    b = await req.json();
  } catch {
    return reply({ error: "bad_request" }, 400);
  }
  const str = (v: unknown, max: number) => (typeof v === "string" ? v.slice(0, max) : "");
  const service = str(b.service_id, 40), provider = b.provider_id ? str(b.provider_id, 40) : null;
  const start = str(b.start_at, 40);
  if (!UUID.test(service) || (provider && !UUID.test(provider)) || Number.isNaN(Date.parse(start)) || b.consent !== true)
    return reply({ error: b.consent !== true ? "Consent is required" : "bad_request" }, 400);
  const mode = b.mode === "online" ? "online" : "centre";

  const biz = await getBusiness(slug);
  if (!biz) return reply({ error: "not_found" }, 404);

  try {
    const rows = await rpc<Booked[]>("web_book", {
      p_workspace: biz.workspace_id, p_service: service, p_start: start, p_provider: provider,
      p_parent_name: str(b.name, 100), p_phone: str(b.phone, 30), p_email: str(b.email, 150) || null,
      p_student_name: str(b.student_name, 100), p_level: str(b.level, 40), p_mode: mode, p_consent: true,
    });
    if (!rows[0]) return reply({ error: "slot_taken" }, 409); // someone just took it: reload the times
    const bot = process.env.TELEGRAM_BOT_USERNAME;
    return reply({
      booking_id: rows[0].booking_id,
      provider_name: rows[0].provider_name,
      telegram_link: bot ? `https://t.me/${bot}?start=claim_${rows[0].claim_code}` : null,
    });
  } catch (e) {
    const msg = safeMessage(e);
    return reply({ error: msg ?? "could_not_book" }, msg ? 400 : 500);
  }
}
