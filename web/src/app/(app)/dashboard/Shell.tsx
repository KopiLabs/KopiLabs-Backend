import type { ReactNode } from "react";
import type { Hub, Vocab, Workspace } from "@/lib/hub";
import { logout } from "../actions";
import { Logo } from "../Logo";

type Ready = Extract<Hub, { workspace: Workspace }>;

// Rendered by each dashboard page (not a layout), because layouts are reused after a redirect and would show a stale menu.
// The menu follows the design: a tutor sees less than an owner, a solo practice has Matches, all words come from the vocab.
export function Shell({ hub, v, waiting = 0, active = "today", children }: { hub: Ready; v: Vocab; waiting?: number; active?: "today" | "calendar" | "contacts" | "settings"; children: ReactNode }) {
  const solo = hub.workspace.type === "solo";
  const tutor = hub.role === "provider";
  const role = solo ? `Solo ${v.provider.toLowerCase()}` : tutor ? v.provider : hub.role === "admin" ? "Admin" : "Owner";

  const items: { label: string }[] = [];
  if (solo) items.push({ label: "Matches" });
  const later = tutor ? ["Inbox"] : solo ? ["Inbox", "Payments"] : ["Leads", "Inbox", "Payments"];

  return (
    <div className="shell">
      <aside className="side">
        <div className="brand">
          <Logo sub={hub.workspace.name} />
        </div>
        <a className={`nav${active === "today" ? " on" : ""}`} href="/dashboard" aria-current={active === "today" ? "page" : undefined}>
          Today {waiting > 0 && !tutor && <span className="badge">{waiting}</span>}
        </a>
        <a className={`nav${active === "calendar" ? " on" : ""}`} href="/dashboard/calendar" aria-current={active === "calendar" ? "page" : undefined}>Calendar</a>
        <a className={`nav${active === "contacts" ? " on" : ""}`} href="/dashboard/contacts" aria-current={active === "contacts" ? "page" : undefined}>{v.contacts}</a>
        {items.map((i) => (
          <span className="nav off" key={i.label}>{i.label} <span className="soon">Soon</span></span>
        ))}
        {hub.role === "owner" || hub.role === "admin" ? (
          <a className={`nav${active === "settings" ? " on" : ""}`} href="/dashboard/settings" aria-current={active === "settings" ? "page" : undefined}>Settings</a>
        ) : null}
        <h4 className="coming">Coming later</h4>
        {later.map((l) => (
          <span className="nav off coming" key={l}>{l} <span className="soon">Soon</span></span>
        ))}
        <form className="me" action={logout}>
          <div>
            <b>{hub.email}</b>
            <span>{role}</span>
          </div>
          <button className="btn" type="submit">Log out</button>
        </form>
      </aside>
      <div className="main">{children}</div>
    </div>
  );
}
