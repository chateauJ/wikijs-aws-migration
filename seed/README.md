# Seed content (Issue #4)

Synthetic content for TechHealth Inc., a **fictional** health care provider. `make seed` loads it into a Wiki.js (see the README's "Seed content" section for where and how).

## Rules (CLAUDE.md: synthetic data only)
- Every page carries the banner `> **SYNTHETIC — TechHealth Inc. (fictional).** ...` near the top. The loader refuses a page without it.
- Role titles only ("Charge Nurse", "On-call SRE", "Privacy Officer"): no personal names, no patients, no PHI. Email addresses use `.example` domains.
- CI runs `scripts/ci/seed-phi-guard.sh seed`, which fails on SSN-, MRN- and date-of-birth-like patterns.

## Page format
```markdown
---
title: Calling the Rapid Response Team
path: clinical/sops/rapid-response
description: One sentence, shown in page lists and search.
tags: [clinical, sop, escalation]
---
> **SYNTHETIC — TechHealth Inc. (fictional).** Demo content for a migration exercise. No real people, patients or PHI.

# Calling the Rapid Response Team
...
```
- `path`: lowercase words joined by `-` and `/`, no leading slash; unique across the seed. `home` is the site's start page. The first segment can't be one Wiki.js reserves: one character, two letters or `xx-yy` (read as a locale: `/it/runbooks/x` would be page `runbooks/x` in Italian, a 404), or `login`, `logout`, `register`, `verify`, `favicons`, `fonts`, `img`, `js`, `svg`. The loader refuses them.
- `tags`: an inline list of lowercase words (Wiki.js lowercases tags anyway).
- Content stays under 64 KB per page: DMS copies it in limited LOB mode capped at 128 KB (#9), and the rendered HTML is larger than the Markdown.
- Links between pages use absolute paths (`[Fall Prevention](/clinical/sops/fall-prevention)`); `make test` checks that each one resolves to a seed page or asset.

## Layout
| Folder | Pages |
|---|---|
| `pages/clinical-sops` | 6 clinical SOPs |
| `pages/it-runbooks` | 6 IT runbooks |
| `pages/hipaa-training` | 5 HIPAA training and policy pages |
| `pages/onboarding` | 4 onboarding pages, including `home` |
| `pages/on-call` | 4 on-call pages |
| `assets` | `techhealth-logo.png` (drawn in code, 296 bytes), uploaded to the root asset folder |

The folders are for people; Wiki.js uses each page's `path`. A changed file updates its page on the next `make seed`; a removed file is **not** deleted from the wiki.

`letsencrypt-staging-roots.pem` holds Let's Encrypt's public staging roots, so the loader can verify legacy's staging certificate (dev default) instead of skipping verification.
