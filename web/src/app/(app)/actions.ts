"use server";
// Staff account actions. Messages shown to people come from fixed codes, never from raw error text.
import { redirect } from "next/navigation";
import { supabaseServer } from "@/lib/supabase";
import { INDUSTRY_IDS } from "@/lib/industries";

const str = (f: FormData, k: string) => String(f.get(k) ?? "").trim();
const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

export async function login(formData: FormData) {
  const email = str(formData, "email");
  const password = String(formData.get("password") ?? "");
  if (!EMAIL.test(email) || !password) redirect("/login?e=bad");
  const supabase = await supabaseServer();
  const { error } = await supabase.auth.signInWithPassword({ email, password });
  if (error) redirect("/login?e=bad");
  redirect("/dashboard");
}

export async function signup(formData: FormData) {
  const email = str(formData, "email");
  const password = String(formData.get("password") ?? "");
  if (!EMAIL.test(email)) redirect("/signup?e=email");
  if (password.length < 8) redirect("/signup?e=short");
  const supabase = await supabaseServer();
  const { data, error } = await supabase.auth.signUp({ email, password });
  if (error) redirect("/signup?e=failed");
  // With email confirmation switched on there is no session yet: ask them to check their inbox.
  if (!data.session) redirect("/login?e=confirm");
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
