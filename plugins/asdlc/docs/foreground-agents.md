# Foreground agents

Start every agent with `run_in_background: false`: Claude Code can run an agent in the background by default, the turn then ends while it works, and the command's pre-approved tools no longer apply, so later steps stall on permission prompts (or a headless run stops with its claims left behind). Agents that run in parallel are started together in one message, each with `run_in_background: false`, and the command waits for all of them in that same turn before it goes on. Never end a turn waiting for an agent.

Commands that start agents (`jira-run`, `implement-prd`, `review-pr`, `jira-trap` and the plan-only flow) point here instead of repeating the rule.
