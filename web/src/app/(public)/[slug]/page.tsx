import { notFound } from "next/navigation";
import { getBusiness } from "@/lib/db";
import Booking from "./Booking";

export const dynamic = "force-dynamic";

// DUMMY booking page for a business or an independent tutor: book.kopilabs.sg/<slug>. Logic lives in Booking.tsx; it only calls /api/b/<slug>.
// Unknown handles are a real 404 (not a 200 with an error message).
export default async function Page({ params }: { params: Promise<{ slug: string }> }) {
  const { slug } = await params;
  if (!(await getBusiness(slug))) notFound();
  return <Booking slug={slug} />;
}
