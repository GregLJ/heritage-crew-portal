# Section Register

| ID  | Title                          | Status | Artifact                                    |
|-----|--------------------------------|--------|---------------------------------------------|
| S00 | Tooling & Project Restore      | done   | —                                           |
| S01 | Baseline Dump                  | done   | heritage-backups/ (local, not in repo)      |
| S02 | Auth Link Migration (0001)     | done   | charter-kit/migrations/0001_auth_link.sql   |
| S04 | Claude Code + Supabase MCP     | done   | .mcp.json (read-only, project-scoped)       |
| S05 | Repository Setup               | done   | .gitignore, CLAUDE.md, docs/SECTIONS.md     |
| S03 | resolveTier() authorization    | done   | functions/_shared/tier.ts                   |
| S06 | Project Scaffold & Typecheck   | done   | package.json, tsconfig.json, wrangler.toml, public/.gitkeep, .dev.vars.example |
| S07 | Live resolveTier() Check      | done   | scripts/check-tier.ts                       |
| S08 | First Routes & Waiting Room    | done   | functions/api/config.ts, functions/api/me.ts, functions/_shared/db.ts, functions/_shared/http.ts, public/index.html |
| S09 | Google sign-in                 | done   | public/index.html, functions/api/config.ts — real Google sign-in tested 2027-01-01, returned full_patch for the admin account |
| S10 | Admin approval view            | done   | functions/api/admin/pending.ts, functions/api/admin/approve.ts, public/index.html |
| S11 | Google-only sign-in            | done   | public/index.html (password form removed)   |
| S12 | Admin roster (list, detail, edit, archive) | done | functions/api/admin/roster.ts, functions/api/admin/member.ts, functions/api/admin/member-write.ts, charter-kit/migrations/0002_is_test.sql, public/index.html |
| S13 | Admin create member + advance status | done | functions/api/admin/member-create.ts, functions/api/admin/status-advance.ts, charter-kit/migrations/0003_remove_stray_friend_status.sql, charter-kit/migrations/0004_eligibility_friend_of.sql (not applied), public/index.html |
| S14 | Member return from retirement (single path: Full Patch, tenure retained) | done | functions/api/admin/member-return.ts, functions/api/admin/status-advance.ts, public/index.html |
| S15 | Member detail edit (name, contact, emergency contact, vehicle, notes) | done | functions/_shared/member-contact.ts, functions/_shared/member-validation.ts, functions/api/admin/member.ts, functions/api/admin/member-write.ts, public/index.html |
| S16 | Officer positions (appoint, end, vote override) | done | functions/api/admin/officer-write.ts, functions/api/admin/member.ts, public/index.html |
| UI  | Admin portal layout — tabs, roster list/detail split, card blocks, labeled forms | done | public/index.html |
