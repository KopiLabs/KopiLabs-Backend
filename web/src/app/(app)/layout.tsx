import type { ReactNode } from "react";
import { Geist } from "next/font/google";
import "./app.css";

const geist = Geist({ subsets: ["latin"], display: "swap" });

export const metadata = { title: "Kopi Labs", icons: { icon: "/favicon.svg" }, robots: { index: false } };

// Staff-only pages (login, sign-up, dashboard). The public booking pages have their own layout in (public).
export default function AppLayout({ children }: { children: ReactNode }) {
  return (
    <html lang="en">
      <body className={geist.className}>{children}</body>
    </html>
  );
}
