import { redirect } from "next/navigation";
import { supabaseServer } from "@/lib/supabase";
import { setPassword } from "../actions";
import { Logo } from "../Logo";

export const dynamic = "force-dynamic";

const MESSAGES: Record<string, string> = {
  short: "Pick a password with at least 8 characters.",
  same: "That's your old password. Pick a new one.",
  failed: "We couldn't change the password. Ask for a new link and try again.",
};

export default async function ResetPage({ searchParams }: { searchParams: Promise<{ e?: string }> }) {
  const { e } = await searchParams;
  const supabase = await supabaseServer();
  const { data } = await supabase.auth.getUser();
  if (!data.user) redirect("/login?e=link");
  return (
    <main className="auth">
      <form className="auth-card" action={setPassword}>
        <Logo />
        <h1>Set a new password</h1>
        <p className="sub">At least 8 characters.</p>
        {e && MESSAGES[e] && <div className="alert" role="alert">{MESSAGES[e]}</div>}
        <div className="field">
          <label htmlFor="password">New password</label>
          <input className="input" id="password" name="password" type="password" autoComplete="new-password" minLength={8} required />
        </div>
        <button className="btn primary block" type="submit">Save password</button>
      </form>
    </main>
  );
}
