// The Kopi Labs brand: the kopi-cup chat bubble plus the "kopi labs" wordmark.
// Same drawing and colours as the landing page (public/landing.html, symbol #mark), so the two never look different.
export function Logo({ sub }: { sub?: string }) {
  return (
    <a className="brand" href="/" aria-label="Kopi Labs home">
      <svg className="brand-mark" viewBox="0 0 128 128" aria-hidden="true">
        <defs>
          <mask id="kl-swirl" maskUnits="userSpaceOnUse" x="0" y="0" width="128" height="128">
            <circle cx="68" cy="58" r="20" fill="#fff" />
            <circle cx="62" cy="64" r="20" fill="#000" />
          </mask>
        </defs>
        <g transform="translate(-4 4)">
          <circle cx="68" cy="58" r="42" fill="#2A1A12" />
          <rect x="-9" y="0" width="18" height="58" rx="9" transform="translate(68 58) rotate(45)" fill="#2A1A12" />
          <circle cx="68" cy="58" r="34" fill="none" strokeWidth="5" stroke="#FBF5EA" />
          <circle cx="68" cy="58" r="31.5" fill="#C08A5B" />
          <rect width="128" height="128" mask="url(#kl-swirl)" fill="#F4E6CC" />
        </g>
      </svg>
      <span>
        kopi labs
        {sub && <small>{sub}</small>}
      </span>
    </a>
  );
}
