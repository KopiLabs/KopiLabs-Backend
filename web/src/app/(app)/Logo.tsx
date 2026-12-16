export function Logo({ title = "Kopi Hub", sub }: { title?: string; sub?: string }) {
  return (
    <div className="logo">
      <div className="logo-tile" aria-hidden>☕</div>
      <div>
        {title}
        {sub && <small>{sub}</small>}
      </div>
    </div>
  );
}
