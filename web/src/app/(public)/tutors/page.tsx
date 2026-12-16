import { rpc } from "@/lib/db";

export const dynamic = "force-dynamic";
type T = { slug: string; name: string; headline: string; subjects: string[]; levels: string[]; id_verified: boolean };

// DUMMY directory of listed independent tutors. The JSON version is GET /api/tutors.
export default async function Tutors() {
  const tutors = await rpc<T[]>("web_list_tutors", { p_limit: 50 });
  return (
    <main>
      <h1>Tutors</h1>
      {tutors.length === 0 && <p>No tutors listed yet.</p>}
      <ul>
        {tutors.map((t) => (
          <li key={t.slug}>
            <a href={`/${t.slug}`}>{t.name}</a>: {t.headline} ({t.subjects.join(", ")}; {t.levels.join(", ")}){t.id_verified ? " [ID verified]" : ""}
          </li>
        ))}
      </ul>
    </main>
  );
}
