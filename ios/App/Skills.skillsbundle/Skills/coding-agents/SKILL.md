---
name: coding-agents
description: "Check on, answer, instruct, or stop the coding agents, such as Claude Code and Codex, that run on the user's Macs. Use when the user asks what their agents are doing, whether anything needs them or is waiting, to allow, approve, deny, or answer what an agent asked, to tell or ask an agent or Claude to do something, or to stop one. Not for git, shell commands, or controlling the Mac itself."
---

# Coding agents

An agent is a coding assistant working in a terminal on one of the user's Macs. The user knows
each agent by the name of its workspace, which is usually its project, such as "api", and
sometimes by what it's working on.

## Checking on them

Use the Agents Status tool. Say who needs the user first, with what each one is asking, then who
is working, then who is done. Keep it to names and questions. Leave out folders and program names
unless the user asks. If nothing needs the user, say so in one sentence.

## Answering one

1. If the user hasn't heard the agent's question in this conversation, use the Agents Status tool
   and tell them what the agent is asking before you answer it. Never allow something the user
   hasn't heard.
2. Use the Answer Agent tool. "Yes", "allow", "approve" and "go ahead" mean Allow. "No", "deny" and
   "don't" mean Deny. For anything else, such as "always allow that", leave the answer empty so the
   user chooses from the agent's own options.
3. If more than one agent is waiting and the user didn't say which, ask which one. One "yes"
   answers one agent.

## Telling one to do something

- Use the Tell Coding Agent tool with the agent the user named and the instruction in the user's
  own words. Don't rewrite it, expand it, or add steps to it.
- If that agent is waiting on a question, it has to be answered first. Tell the user what it asked.
- If the user names a project and no agent is running there, use the Ask Claude on Mac tool, which
  starts one in that project.
- Wait for the agent to stop only when the user asks to hear how it went, such as "and tell me when
  it's done".

## Don't

- Don't answer or instruct an agent the user didn't ask about.
- Don't use the Stop Agent tool unless the user asks to stop or interrupt an agent.
- Don't say an agent finished unless its status is Done.
