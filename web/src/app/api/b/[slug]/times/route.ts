import { NextResponse } from "next/server";
import { getBusiness, rpc } from "@/lib/db";
import { allow, clientIp } from "@/lib/limit";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const DAY = /^\d{4}-\d{2}-\d{2}$/;

// GET /api/b/<slug>/times?service=<uuid>&from=YYYY-MM-DD&to=YYYY-MM-DD[&provider=<uuid>]  (max 31 days)
// Without provider = "anyone": one row per start time, tutors_free = how many tutors could take it.
export async function GET(req: Request, { params }: { params: Promise<{ slug: string }> }) {
  if (!allow(`times:${clientIp(req)}`, 60, 60_000)) return NextResponse.json({ error: "slow_down" }, { status: 429 });
  const { slug } = await params;
  const q = new URL(req.url).searchParams;
  const service = q.get("service") ?? "", from = q.get("from") ?? "", to = q.get("to") ?? "", provider = q.get("provider");
  if (!UUID.test(service) || !DAY.test(from) || !DAY.test(to) || (provider && !UUID.test(provider)))
    return NextResponse.json({ error: "bad_request" }, { status: 400 });
  const span = (Date.parse(to) - Date.parse(from)) / 86_400_000;
  if (!(span >= 0 && span <= 31)) return NextResponse.json({ error: "bad_range" }, { status: 400 });

  const biz = await getBusiness(slug);
  if (!biz) return NextResponse.json({ error: "not_found" }, { status: 404 });
  const times = await rpc("web_available_times", {
    p_workspace: biz.workspace_id, p_service: service, p_from: from, p_to: to, p_provider: provider || null,
  });
  return NextResponse.json({ times });
}
