# Rules for an AI agent that writes tickets

Load this file before writing a Jira ticket. It applies to any agent that creates or rewrites ticket text. asdlc itself writes no tickets; this file is for a team's own ticket-writing agents.

1. Use the matching template: `bug.md` for a defect, `feature.md` for anything else. Keep its headings, in its order.
2. Set `Written by: AI` in every section that has that line.
3. Leave "Reporter's guess" and "Suggested approach" empty unless you read the code. If you did, say what you read, and keep `Confidence` honest.
4. Write open questions instead of confident guesses. Put anything you are unsure of under "Open questions" (feature) or in the section's text (bug), as a question.
5. Fill every required section, or say plainly that you cannot. "Not sure" is a fine answer under "Must still work".
