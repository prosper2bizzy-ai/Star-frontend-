# Starlog Admin Management

## What was added

- Backend-controlled admin authority.
- `STARLOG_ADMIN_EMAILS` backend environment variable.
- `/api/admin/status` to verify admin authority before showing the admin tools.
- New design upload supports category + subcategory, level, preview image, and optional private original/source file.
- Design management: list, edit metadata, replace preview, replace source file, deactivate/reactivate.
- Deactivated designs remain in the database so old orders are not broken.
- Hot Picks: 10 fixed slots, replace image, link a Hot Pick to an existing design, edit title/description, show/hide.
- Backend enforces the same category/package restrictions used for orders.
- Storage policies keep previews public and original/source files admin-only.
- Existing Paystack pricing remains Simple ₦5,000, Classic ₦6,300, Premium ₦8,000, Supa ₦10,000.

## One-time backend setup

In Render, add:

`STARLOG_ADMIN_EMAILS=your-admin-email@example.com`

Use the exact email of the Starlog account you will use as administrator. Multiple admins can be comma-separated.

The user must first exist in Supabase Auth. After that, sign in normally. The backend automatically creates/refreshes the matching row in `public.admins`.

Do not put an admin email list in frontend JavaScript.

## Database setup

Run `database/Starlog_Database_Schema-4.sql` in Supabase SQL Editor. This file contains the existing schema plus the admin catalogue/Hot Picks hardening patch.

The schema creates/uses:
- `public.admins`
- `public.templates`
- `public.hot_picks`
- `design-previews` storage bucket
- `original-design-files` private storage bucket

## Admin workflow

1. Sign in with the email configured in `STARLOG_ADMIN_EMAILS`.
2. Open `admin.html`.
3. Upload a design:
   - choose category
   - choose subcategory
   - choose allowed package
   - choose preview image
   - optionally attach the editable/source file
4. The backend validates the admin identity and package/category rule before saving.
5. Use Manage Designs to:
   - edit title/description
   - replace preview
   - replace source file
   - deactivate/reactivate
6. Use Hot Picks to:
   - assign an existing design to a slot, or
   - upload a separate Hot Pick image
   - change title/description
   - hide/show a slot
7. Existing orders are not deleted when a design is deactivated.

## Deployment

Deploy the edited backend and frontend together. Then redeploy the frontend so the new admin page is live.

If an old browser still shows the previous admin page, hard-refresh the page or clear the site cache.
