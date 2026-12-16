# Note for Darell: neutral wording for refusal messages (not only tuition)

The dashboard and the public booking page now take their words from each business's `labels`, so a salon says "stylist" and
"appointment". The database refusal messages are the last place still using tuition words.

## Messages that say Parent or Student
- `'Parent name is required'`: raised in `web_book` (`20261130090000_web_booking.sql`), the booking-claims function
  (`20261130100000_booking_claims.sql`) and the self-booking function (`20261202100000_self_booking.sql`).
- `'Student name is required'`: raised in those same functions, plus `bot_parent_functions` (`20261128100000`) and
  `pilot_requests` (`20261207100000`).

## Why it matters
A salon or clinic client who leaves the name blank sees "Parent name is required". `web/src/lib/db.ts` (`SAFE_MESSAGES`)
and possibly the bot match on those exact strings.

## Proposal (add-only, your call)
- Keep the old messages exactly as they are, so nothing the bot matches on breaks.
- Add a neutral second wording, or return an error code (for example `name_required`, `attendee_required`) that the web app
  and the bot turn into the business's own words.
- Either way, tell Rif which strings the bot matches on, so `SAFE_MESSAGES` is updated in step.

## Questions
1. Does the bot match on these exact strings?
2. Neutral text, or codes?
3. Is the bot's own message wording ("Your lesson is booked") label-aware yet?
