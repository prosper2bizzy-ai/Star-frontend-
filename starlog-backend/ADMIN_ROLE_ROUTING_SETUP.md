# Starlog administrator roles and request routing

## Environment variables

Set the following in the backend environment (for example, Render). Values are exact email addresses of existing Supabase Auth users. Multiple addresses for one role may be comma-separated.

```env
STARLOG_ADMIN=superadmin@example.com
ADMIN_DESIGN=graphics@example.com
ADMIN_WEB=web@example.com
ADMIN_VIDEO=video@example.com
ADMIN_EMAIL=email@example.com
```

`STARLOG_ADMIN` is the overall Super Admin and can access all administrator functions. The other variables provision the corresponding specialist role. An email configured for more than one role is assigned the highest role in this order: Super Admin, Graphics, Web, Video, Email.

The legacy `STARLOG_ADMIN_EMAILS` variable remains supported and is treated as a Super Admin allowlist for backward compatibility. Remove it after migrating its addresses to `STARLOG_ADMIN` if you no longer need it.

## Role permissions

- `super_admin`: full platform administration, all service queues, administrator security, pricing/affiliate/advertisement controls.
- `graphics_admin`: graphics catalogue/design management and graphics service requests.
- `web_admin`: website and application service requests.
- `video_admin`: video service requests.
- `email_admin`: email design service requests.
- Every administrator role can access the shared customer-support request inbox and update request status.

Backend authorization is authoritative. Hiding a frontend section does not grant or deny access; API dependencies enforce role permissions.

## Database migration

Run `database/admin_role_routing_migration.sql` after the existing schema and administrator security migration. It adds specialist role enum values and an additive `service_requests` queue table. Existing customer orders and payment data are not deleted or rewritten.

Service order forms must create rows in `service_requests` with the matching `service_type` (`graphics`, `web`, `video`, or `email`). The backend derives `assigned_admin_role`; clients must not be trusted to choose their own administrator role.

## Existing customer support

The current project schema has `contact_messages`, which is exposed to authenticated administrator roles through the backend support inbox endpoints. This is a shared customer-support request inbox, not a live two-way chat widget. A live chat UI/realtime messaging feature requires a customer-facing chat interface and realtime subscription integration if desired.

## Important

Create each administrator as a Supabase Auth user first, then set the exact email in the matching backend environment variable and redeploy the backend. Never put these allowlists or service-role credentials in frontend code.

## Persistent live customer-support chat

A separate authenticated chat system is included in `frontend/support-chat.js` and the FastAPI backend. Customers must be signed in to start or continue a chat from `contact.html`. Conversations and messages persist in Supabase; the contact page and administrator dashboard refresh messages every 2.5 seconds so replies appear without reloading. All five authorized administrator roles can view and reply to chats from the Admin dashboard. Admins can close a conversation; customers cannot read another customer's conversation.

Before deploying, run `database/live_support_chat_migration.sql` in the Supabase SQL Editor. Deploy the updated frontend and backend together. No additional environment variable is required; the existing Supabase URL/service-role configuration is used. The legacy contact form and `contact_messages` inbox remain available and are not deleted.

This implementation uses authenticated HTTP polling rather than a WebSocket/Supabase Realtime channel. It is a persistent live-chat experience with near-real-time updates; a WebSocket transport can be added later if instantaneous push delivery is required.
