import { NextResponse } from "next/server";
import { getBusiness, rpc } from "@/lib/db";

type Service = { id: string; name: string; duration_min: number; price_cents: number; mode: string; capacity: number };
type Provider = { id: string; name: string };
type Tutor = Record<string, unknown>;

// GET /api/b/<slug>: everything the booking page needs about a business OR an independent tutor (a tutor is a one-person business).
export async function GET(_req: Request, { params }: { params: Promise<{ slug: string }> }) {
  const { slug } = await params;
  const biz = await getBusiness(slug);
  if (!biz) return NextResponse.json({ error: "not_found" }, { status: 404 });
  const { workspace_id, ...business } = biz;

  const services = await rpc<Service[]>("bot_list_services", { p_workspace: workspace_id });
  const withProviders = await Promise.all(
    services.map(async (s) => ({ ...s, providers: await rpc<Provider[]>("bot_list_providers", { p_workspace: workspace_id, p_service: s.id }) })),
  );
  const tutor = (await rpc<Tutor[]>("web_get_tutor", { p_slug: slug }))[0] ?? null;
  if (tutor) delete tutor.workspace_id;

  return NextResponse.json({ slug, business, services: withProviders, tutor });
}
