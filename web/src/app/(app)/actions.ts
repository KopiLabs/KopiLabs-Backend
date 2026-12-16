"use server";
// Staff account actions. Messages shown to people come from fixed codes, never from raw error text.
import { redirect } from "next/navigation";
import { headers } from "next/headers";
import { supabaseServer } from "@/lib/supabase";
import { INDUSTRY_IDS } from "@/lib/industries";

const str = (f: FormData, k: string) => String(f.get(k) ?? "").trim();
const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
// Where the links in Supabase emails come back to. Supabase only follows addresses on its allowed Redirect URLs list.
const confirmUrl = async (next: string) => `${(await headers()).get("origin")}/auth/confirm?next=${next}`;

export async function login(formData: FormData) {
  const email = str(formData, "email");
  const password = String(formData.get("password") ?? "");
  if (!EMAIL.test(email) || !password) redirect("/login?e=bad");
  const supabase = await supabaseServer();
  const { error } = await supabase.auth.signInWithPassword({ email, password });
  if (error?.code === "email_not_confirmed") redirect("/login?e=confirm");
  if (error?.code === "over_request_rate_limit") redirect("/login?e=slow");
  if (error) redirect("/login?e=bad");
  redirect("/dashboard");
}

export async function signup(formData: FormData) {
  const email = str(formData, "email");
  const password = String(formData.get("password") ?? "");
  if (!EMAIL.test(email)) redirect("/signup?e=email");
  if (password.length < 8) redirect("/signup?e=short");
  const supabase = await supabaseServer();
  const { data, error } = await supabase.auth.signUp({ email, password, options: { emailRedirectTo: await confirmUrl("/dashboard") } });
  if (error?.code === "over_email_send_rate_limit" || error?.code === "over_request_rate_limit") redirect("/signup?e=slow");
  if (error?.code === "weak_password") redirect("/signup?e=weak");
  if (error) redirect("/signup?e=failed");
  // With email confirmation switched on there is no session yet: ask them to check their inbox.
  if (!data.session) redirect("/login?e=confirm");
  redirect("/dashboard");
}

// Always answers the same way, so nobody can use this to find out who has an account.
export async function sendReset(formData: FormData) {
  const email = str(formData, "email");
  if (!EMAIL.test(email)) redirect("/forgot?e=email");
  const supabase = await supabaseServer();
  const { error } = await supabase.auth.resetPasswordForEmail(email, { redirectTo: await confirmUrl("/reset") });
  if (error?.code === "over_email_send_rate_limit" || error?.code === "over_request_rate_limit") redirect("/forgot?e=slow");
  redirect("/forgot?sent=1");
}

export async function setPassword(formData: FormData) {
  const password = String(formData.get("password") ?? "");
  if (password.length < 8) redirect("/reset?e=short");
  const supabase = await supabaseServer();
  const { error } = await supabase.auth.updateUser({ password });
  if (error?.code === "same_password") redirect("/reset?e=same");
  if (error) redirect("/reset?e=failed");
  redirect("/dashboard");
}

export async function logout() {
  const supabase = await supabaseServer();
  await supabase.auth.signOut();
  redirect("/login");
}

export async function createBusiness(formData: FormData) {
  const name = str(formData, "name");
  const type = str(formData, "type") === "solo" ? "solo" : "business";
  const template = INDUSTRY_IDS.includes(str(formData, "template")) ? str(formData, "template") : "general";
  if (name.length < 2 || name.length > 80) redirect("/dashboard?e=name");
  const supabase = await supabaseServer();
  const { error } = await supabase.rpc("create_workspace", { p_name: name, p_type: type, p_template: template });
  if (error) redirect("/dashboard?e=failed");
  redirect("/dashboard");
}
