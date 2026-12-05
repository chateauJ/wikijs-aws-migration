---
description: Append a handoff note to docs/journey.md and commit it
---
 
Append a handoff entry to `docs/journey.md` at the repo root (create the file and the `docs/` folder if missing, starting with the heading `# Build Journal`).
 
**If a note was provided below**, append it exactly as given. Fix only obvious formatting, and add today's date if it's missing:
 
$ARGUMENTS
 
**If nothing was provided above**, write the entry yourself from this session's work, in exactly this format:
 
```
## HANDOFF — <YYYY-MM-DD> · Week <n> · <project>
Done: <what was completed this session, with Issue/PR numbers>
Next step: <the single next concrete action>
Open decisions (Jason's to make): <list, or "none">
Resume/LinkedIn material earned: <facts only, with [MEASURE: …] placeholders for numbers not yet measured>
Spend so far (AWS/API, if known): <amount or "unknown">
```
 
Rules:
- Never invent results, metrics or costs. Use `[MEASURE: …]` or "unknown".
- Add new entries at the **bottom** of the file. Never edit or delete earlier entries.
- Then stage only `docs/journey.md` and commit it with the message `docs(journey): handoff <YYYY-MM-DD>`. Don't push unless I ask.
- Finish by showing me the entry you added, plus one line reminding me to push and sync the GitHub files in my Claude Project.
 