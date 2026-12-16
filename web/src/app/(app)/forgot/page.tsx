import { sendReset } from "../actions";
import { Logo } from "../Logo";

const MESSAGES: Record<string, string> = {
  email: "That email doesn't look right.",
  slow: "We can't send more emails right now. Please try again in about an hour.",
};

export default async function ForgotPage({ searchParams }: { searchParams: Promise<{ e?: string; sent?: string }> }) {
  const { e, sent } = await searchParams;
  return (
    <main className="auth">
      <form className="auth-card" action={sendReset}>
        <Logo />
        <h1>Forgot your password?</h1>
        <p className="sub">We'll email you a link. Open it in this same browser.</p>
        {sent && <div className="info">If that email has an account, the link is on its way.</div>}
        {e && MESSAGES[e] && <div className="alert" role="alert">{MESSAGES[e]}</div>}
        <div className="field">
          <label htmlFor="email">Email</label>
          <input className="input" id="email" name="email" type="email" autoComplete="email" required />
        </div>
        <button className="btn primary block" type="submit">Send the link</button>
        <p className="auth-foot">
          <a href="/login">Back to log in</a>
        </p>
      </form>
    </main>
  );
}
