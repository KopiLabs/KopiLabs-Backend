# One website: landing page + dashboard

Kopi Labs is one Next.js app in `web/`, deployed as one Vercel project on one domain.

| Address | What it is |
|---|---|
| `/` | The landing page (Jerry's static page, served from `web/public/landing.html` by a rewrite in `web/next.config.ts`) |
| `/login`, `/signup`, `/dashboard/...` | Kopi Hub, the staff dashboard |
| `/<handle>` (e.g. `/bright-minds`) | A business's public booking page |
| `/tutors` | Tutor directory |

## Where the landing page comes from
The source of truth for the landing page's look and words is the repo [`KopiLabs/kopilabs-website`](https://github.com/KopiLabs/kopilabs-website)
(owner: Jerry). It is plain HTML/CSS/JS with no build step. A copy lives in `web/public/`:

| In `kopilabs-website/public/` | In this repo |
|---|---|
| `index.html` | `web/public/landing.html` |
| `styles.css`, `app.js`, `favicon.svg`, `assets/` | the same names in `web/public/` |

Only change made to the copy: the two "Log in" links point to `/login` (they were `#login`). The top of `landing.html` says so.

## To update the landing page after Jerry changes his repo
```
git clone https://github.com/KopiLabs/kopilabs-website.git /tmp/kw
cp -r /tmp/kw/public/assets /tmp/kw/public/styles.css /tmp/kw/public/app.js /tmp/kw/public/favicon.svg web/public/
cp /tmp/kw/public/index.html web/public/landing.html
sed -i 's|href="#login"|href="/login"|g' web/public/landing.html     # keep the login links working
```
Then re-add the one-line comment at the top, and check `/` in the browser. Do not edit `landing.html` by hand for content: change it in Jerry's repo so the two never drift.

## Known gaps (from the landing page itself)
- The footer links `privacy.html` and `terms.html`, which do not exist yet (404). They need the real, lawyer-reviewed pages (Jira MAIN-3).
- "Try the demo bot" buttons still jump to `#try`; they need the real bot link once the demo bot exists.
- The landing page's own `TODO(team)` notes still apply (search the file for `TODO(team)`).
