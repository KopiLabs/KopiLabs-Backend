// Server-only helper: calls a Supabase RPC function with the service role key (docs/WEB_CONTRACT.md).
// Never import this from a client component: the key must never reach the browser.

export class DbError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

export async function rpc<T>(fn: string, args: Record<string, unknown> = {}): Promise<T> {
  const url = process.env.SUPABASE_URL;
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !key) throw new DbError(500, "Server is not configured");
  const res = await fetch(`${url}/rest/v1/rpc/${fn}`, {
    method: "POST",
    headers: { apikey: key, Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
    body: JSON.stringify(args),
    cache: "no-store",
  });
  if (!res.ok) {
    let message = "Request failed";
    try {
      message = ((await res.json()) as { message?: string }).message ?? message;
    } catch {}
    throw new DbError(res.status, message);
  }
  return (await res.json()) as T;
}

// Refusals from our own functions that are safe and useful to show a person. Anything else becomes a generic error.
const SAFE_MESSAGES = new Set([
  "Consent is required",
  "Parent name is required",
  "Student name is required",
  "A valid phone number is required",
  "Email looks wrong",
  "Not eligible for this level",
  "Trial already used",
]);
export const safeMessage = (e: unknown) => (e instanceof DbError && SAFE_MESSAGES.has(e.message) ? e.message : null);

export type Business = {
  workspace_id: string;
  name: string;
  short_name: string;
  address: string;
  phone: string;
  hours: string;
  timezone: string;
  labels: Record<string, string>;
  branding: Record<string, unknown>;
  levels: string[] | null;
  cancel_cutoff_hours: number;
};

// Public handle -> workspace. The browser never sends a workspace id; the server resolves it from the slug.
export async function getBusiness(slug: string): Promise<Business | null> {
  if (!/^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$/i.test(slug)) return null;
  const rows = await rpc<Business[]>("web_get_business", { p_slug: slug });
  return rows[0] ?? null;
}
