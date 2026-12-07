// Server-only rate limit, counted in the database so every server instance shares it (web_allow).
// The IP address is scrambled with the server key before it is stored. Trusts x-forwarded-for, which Vercel sets itself.
import { createHmac } from "node:crypto";
import { rpc } from "./db";

const clientIp = (req: Request) =>
  req.headers.get("x-forwarded-for")?.split(",")[0]?.trim() || req.headers.get("x-real-ip") || "unknown";

export async function allow(req: Request, action: string, max: number, windowSeconds: number): Promise<boolean> {
  const who = createHmac("sha256", process.env.SUPABASE_SERVICE_ROLE_KEY ?? "").update(clientIp(req)).digest("hex").slice(0, 32);
  try {
    return await rpc<boolean>("web_allow", { p_key: `${action}:${who}`, p_max: max, p_window_seconds: windowSeconds });
  } catch (e) {
    // If the limiter itself fails, let the request through: the page cannot work without the database anyway.
    console.error("rate limit unavailable", e instanceof Error ? e.message : e);
    return true;
  }
}
