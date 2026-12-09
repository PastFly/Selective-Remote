# Selective-Remote development

This repository is the source of truth for the application. Use GitHub Issues for work and decisions, pull requests for changes and verification, and docs/ for maintained technical documentation. Keep handoffs short and link existing evidence instead of reproducing it.

## Start and finish a task

- Verify the current branch, working tree, upstream, relevant pull requests and current main before editing. Preserve unrelated changes. Use an isolated feature branch/worktree for bounded work.
- Use focused code navigation and existing tests. Reuse verified evidence only when the relevant source, environment and scope are unchanged.
- Make the smallest coherent change, run affected tests and builds, investigate failures, and review the diff. Continue through reversible steps within the authorized task without asking for a new approval at each step.
- Record exact commit, checks, acceptance scope, limitations and next step in the PR or issue. Distinguish planned, implemented, verified, merged, released and deployed; do not treat one as proof of another.
- Before merging, verify the exact expected head and current base, required checks, review, mergeability, and relevant functional/visual acceptance. After merging, verify main, the resulting tree and post-merge checks. Never bypass repository protections or required checks.
- Keep public documentation free of credentials, private infrastructure details, customer data, sensitive logs and backups. Preserve private operational records separately; do not copy them into this repository.

## Quality and safety

- Use authorized, isolated synthetic data and supported application entry points for tests. Do not change production users, Vault data, browser profiles, access policy, encryption invariants or infrastructure merely to unblock tests.
- Keep Vault plaintext and unwrapped keys on clients; preserve personal and shared Vault isolation, authorization, revocation and key management. Never log or commit secrets.
- Distinguish local visual previews, isolated authenticated tests, deployed staging and production acceptance. Verify the actual origin, source/assets, session, device and Vault state for authenticated tests. Preserve trusted browser/device state when testing restoration; use only scoped test cleanup.
- For changed UI, verify real rendered functionality and usability, RU/EN localization, Graphite/Light themes, responsive layouts, keyboard/focus behavior and accessibility basics. Close only test instances created for the run.
- Preserve backup and rollback paths for deployment, recovery and migrations. An authorized production change requires a verified inventory, recovery path and acceptance; a successful local build is not deployment authorization.
- Use the normal release workflow; verify source/tag, exact artifact, signing/integrity and distribution checks before claiming a release. Do not bypass checks to publish.
- Report blocked or partial checks honestly. Do not claim independent review or real-environment acceptance from simulated results.

## Tooling and communication

Prefer free/local tools. Use indexed semantic search for discovery, symbol navigation for exact references, and Git/GitHub/runtime checks for authoritative state. Use external documentation for version-sensitive dependencies, not as a substitute for reading this project's code.
