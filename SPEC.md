# Heritage Crew — Website & Member Portal

## Purpose
Public website plus authenticated member portal for the Heritage chapter of the
Disciple Christian Motorcycle Club. Single source of truth is the existing
Supabase database.

## Scope — Phase 1 (MVP1)
- Public: landing, chapter info, event calendar (public events only), inquiry/contact form
- Authenticated: member dashboard (own record, own attendance, meeting percentage,
  advancement eligibility), members-only events, documents with permission gates,
  officer roster, meeting minutes (approved only)
- Storefront with Stripe Checkout (deferred until products exist)
- Dues collection via Stripe ACH (Phase 2)

## Account model
- An admin approves accounts one at a time, for Hangaround and above. Sign-ups stay
  enabled; approval (linking `members.auth_user_id`) is the gate.
- Members sign in with Google. `members.auth_user_id` links to `auth.users`.
- `members.is_admin` is the only manually-granted privilege flag.
- Officer authority is derived live from `officer_positions`.

## Explicitly out of scope
- Any automated advancement, removal, suspension, or rank change
- Any financial trigger that affects member standing
- Google Chat/Meet embedding (link to a Google Space instead)

## Hosting
- Cloudflare Pages (static + Pages Functions), Supabase (data + auth), GitHub (private repo)

## Repeatability
This repo is the template. A new charter gets its own Supabase project and its own
deployment; chapter-specific values are data, not code.
