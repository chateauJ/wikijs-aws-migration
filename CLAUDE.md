# <repo>
Purpose: <one line>
Owner/designer: Jason Chau. Implement the ADRs in docs/adr; don't change architecture without asking.
Stack: <...>
Commands: build `<...>` · test `<...>` · lint `<...>` · deploy `<...>` · destroy `<...>`
Conventions: conventional commits; tests for all new logic.
Progress: see docs/journey.md. When I say "wrap up," or before a session ends, run /handoff.

## Shared rules
- No NAT Gateway.
- Tag every AWS resource `project=<repo>`.
- Keep the AWS Budgets alert in place.
- No secrets in code or in git.
- Synthetic data only; never real names, patients or PHI.
- Conventional commits.
- One Issue per PR (`Closes #N`).
- At the end of every session, remind me to destroy anything that was applied.
