import type { NextConfig } from "next";

const config: NextConfig = {
  poweredByHeader: false,
  // One site: the landing page (public/landing.html, copied from KopiLabs/kopilabs-website) answers at "/".
  // The dashboard is under /dashboard, /login and /signup; booking pages are /<handle>.
  async rewrites() {
    return { beforeFiles: [{ source: "/", destination: "/landing.html" }, { source: "/favicon.ico", destination: "/favicon.svg" }], afterFiles: [], fallback: [] };
  },
  async headers() {
    return [{ source: "/:path*", headers: [{ key: "X-Content-Type-Options", value: "nosniff" }] }];
  },
};
export default config;
