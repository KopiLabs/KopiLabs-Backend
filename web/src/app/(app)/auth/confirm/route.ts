import { redirect } from "next/navigation";
import type { NextRequest } from "next/server";
import { supabaseServer } from "@/lib/supabase";

// Where the sign-up and password-reset email links land. It swaps the one-time code for a signed-in session.
// Only the two addresses below are ever followed, so a crafted link cannot send someone elsewhere.
export async function GET(request: NextRequest) {
  const q = request.nextUrl.searchParams;
  const next = q.get("next") === "/reset" ? "/reset" : "/dashboard";
  const code = q.get("code");
  if (code) {
    const supabase = await supabaseServer();
    const { error } = await supabase.auth.exchangeCodeForSession(code);
    if (!error) redirect(next);
  }
  redirect("/login?e=link");
}
