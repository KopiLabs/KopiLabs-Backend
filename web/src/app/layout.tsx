import type { ReactNode } from "react";

export const metadata = { title: "Kopi Labs", description: "Parents book lessons themselves. You focus on teaching." };

// DUMMY: no styling on purpose. Replace the pages with your own UI; keep the /api routes.
export default function RootLayout({ children }: { children: ReactNode }) {
  return (
    <html lang="en">
      <body style={{ fontFamily: "system-ui, sans-serif", maxWidth: 720, margin: "2rem auto", padding: "0 1rem" }}>{children}</body>
    </html>
  );
}
