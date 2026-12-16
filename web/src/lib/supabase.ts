// Server-only. Staff sign in with Supabase Auth; every query runs as that person, so row level security decides what they see.
// This uses the PUBLISHABLE key, never the service role key (that one is only in lib/db.ts for the public booking routes).
import { createServerClient } from "@supabase/ssr";
import { cookies } from "next/headers";

export function supabaseEnv() {
  const url = process.env.SUPABASE_URL;
  const key = process.env.SUPABASE_PUBLISHABLE_KEY;
  if (!url || !key) throw new Error("Server is not configured");
  return { url, key };
}

export async function supabaseServer() {
  const { url, key } = supabaseEnv();
  const store = await cookies();
  return createServerClient(url, key, {
    cookies: {
      getAll: () => store.getAll(),
      setAll(list) {
        // Server components cannot set cookies; the proxy refreshes the session instead, so this is safe to ignore there.
        try {
          list.forEach(({ name, value, options }) => store.set(name, value, options));
        } catch {}
      },
    },
  });
}
