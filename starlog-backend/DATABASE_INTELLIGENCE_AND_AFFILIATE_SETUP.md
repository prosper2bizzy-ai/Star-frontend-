# Starlog live database intelligence and affiliate links

## What changed

- The existing Gemini + `docs.html` assistant remains in place.
- The assistant can now use permission-scoped live Supabase context for public catalogue searches, signed-in customers' own orders/payments, and administrator-only registration/revenue/activity questions.
- The assistant forwards the current Supabase access token when the visitor is signed in. Private records are never fetched without a verified token.
- Admin reporting uses successful payment rows only. If authentication, authorization, or a database query fails, the assistant is instructed to say the data is unavailable rather than fabricate it.
- Public catalogue context includes only public template fields. No private profile fields are sent to Gemini.
- The current database schema does not include a downloadable eBook inventory table or a seller/business directory. The assistant explicitly explains these limitations rather than pretending those records exist.
- Admins can add/edit/delete affiliate links and enter multiple search terms separated by commas (for example: `logo design, business cards, flyer templates`). Terms are stored as an array.

## Required database step

Run `database/affiliate_links_migration.sql` once in Supabase SQL Editor. The full schema file also includes the affiliate table definition, but the standalone migration is safer when upgrading an already deployed database.

## Deploy

1. Commit and push the updated project files.
2. Run the SQL migration above in the Starlog Supabase project.
3. Deploy the backend on Render. Existing Gemini and Supabase environment variables remain in use.
4. Deploy the frontend static site.
5. Sign in as an administrator and open `admin.html`. The Affiliate links section appears below Hot Picks.
6. Add a title, affiliate URL, and comma-separated search terms.

## Security notes

- Admin reporting requires the backend `require_admin` check.
- Customer order/payment queries are filtered by the authenticated Supabase user ID.
- Affiliate management endpoints require administrator authentication.
- The Gemini API key remains backend-only.

## Affiliate images, digital products, and advertisements (follow-up)

Run `database/affiliate_and_ads_image_migration.sql` in the Supabase SQL editor after the earlier affiliate migration.

This adds:

- `affiliate_links.image_url` and `affiliate_links.image_source` for OG previews and manual uploads
- `advertisements` table for Home/Market carousel slides (image + Visit Site URL)
- `orders.discount_percent` and `orders.list_price` for the 8% first-design referral discount

Backend behaviour:

1. `POST /api/admin/affiliate-links` fetches `og:image` / `twitter:image` automatically.
2. If scraping fails, admin can upload via `POST /api/admin/affiliate-links/{id}/image`.
3. `GET /api/digital-products` returns active affiliate products for the public digital products page.
4. `GET /api/advertisements` and admin advertisement endpoints power the promotional carousel.
5. `POST /api/orders` applies `REFERRAL_DISCOUNT_PERCENT` (default 8) when the buyer has `profiles.referred_by` set and has no prior design orders.

Environment:

- Prefer `SUPABASE_SECRET_KEY=sb_secret_...` (legacy `SUPABASE_SERVICE_ROLE_KEY` still accepted).
