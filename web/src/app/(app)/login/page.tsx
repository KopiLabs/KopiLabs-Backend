import { login } from "../actions";
import { Logo } from "../Logo";

const MESSAGES: Record<string, string> = {
  bad: "Email or password is wrong. Try again.",
  slow: "Too many tries just now. Wait a few minutes, then try again.",
  link: "That email link didn't work. It may be old, or opened in a different browser. Try logging in, or ask for a new one.",
};

export default async function LoginPage({ searchParams }: { searchParams: Promise<{ e?: string }> }) {
  const { e } = await searchParams;
  return (
    <main className="auth">
      <form className="auth-card" action={login}>
        <Logo />
        <h1>Log in</h1>
        <p className="sub">Welcome back to Kopi Labs.</p>
        {e === "confirm" && <div className="info">Check your email to confirm your account, then log in.</div>}
        {e && MESSAGES[e] && <div className="alert" role="alert">{MESSAGES[e]}</div>}
        <div className="field">
          <label htmlFor="email">Email</label>
          <input className="input" id="email" name="email" type="email" autoComplete="email" required />
        </div>
        <div className="field">
          <label htmlFor="password">Password</label>
          <input className="input" id="password" name="password" type="password" autoComplete="current-password" required />
        </div>
        <button className="btn primary block" type="submit">Log in</button>
        <p className="auth-foot">
          <a href="/forgot">Forgot your password?</a>
        </p>
        <p className="auth-foot">
          New here? <a href="/signup">Create an account</a>
        </p>
      </form>
    </main>
  );
}
