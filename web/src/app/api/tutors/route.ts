import { NextResponse } from "next/server";
import { rpc } from "@/lib/db";

const LEVELS = ["Primary", "PSLE", "Secondary", "O-level", "N-level", "IP", "JC / A-level", "IB", "Polytechnic", "University", "Adult learner"];

// GET /api/tutors?subject=maths&level=Secondary&limit=20: directory of LISTED independent tutors only.
export async function GET(req: Request) {
  const q = new URL(req.url).searchParams;
  const level = q.get("level");
  if (level && !LEVELS.includes(level)) return NextResponse.json({ error: "bad_level" }, { status: 400 });
  const tutors = await rpc("web_list_tutors", {
    p_subject: (q.get("subject") ?? "").slice(0, 40) || null,
    p_level: level || null,
    p_limit: Math.min(Math.max(Number(q.get("limit")) || 20, 1), 50),
  });
  return NextResponse.json({ tutors });
}
