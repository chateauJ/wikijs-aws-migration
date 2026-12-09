---
title: Engineering Onboarding
path: onboarding/engineering
description: Access, tools and the on-call shadowing plan for new platform and software engineers.
tags: [onboarding, engineering]
---
> **SYNTHETIC — TechHealth Inc. (fictional).** Demo content for a migration exercise. No real people, patients or PHI.

# Engineering Onboarding

**Owner:** Engineering Manager

## Week 1: access
- [ ] Source control and CI access through your manager's request.
- [ ] Cloud console access is read-only at first. Changes go through code review and the pipeline, never by hand.
- [ ] No production data on laptops. Local environments use synthetic seed data only.

## Week 2: the platform
- Read the architecture decision records in the platform repository.
- Deploy a change to the development environment from a pull request.
- Run the test suite locally and in CI.

## Weeks 3–6: on-call shadowing
1. Shadow the primary On-call SRE for one rotation: join pages, read along, ask questions.
2. Reverse-shadow for one rotation: you take the pages, the On-call SRE backs you up.
3. Join the rotation once the Engineering Manager signs off.

See [On-call Rotation and Handoff](/on-call/rotation-and-handoff).

## Principles
- Infrastructure as code for everything.
- Least privilege: ask for access when you need it, give it back when you don't.
- Blameless reviews: we fix systems, not people ([Post-incident Review](/on-call/post-incident-review)).
