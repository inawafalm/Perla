---
name: project-work
description: "Work on a code project on one of the user's Macs, such as seeing what changed, committing, pushing, pulling, running a shell command like the tests or a build in the project, or running one of the Mac's own shortcuts. Use when the user asks about a project's changes or branch, asks to commit, push, pull or sync it, asks to run tests, a build, a script or a command, or asks to run a shortcut on the Mac. Not for telling a coding agent to do the work, and not for shortcuts on this iPhone."
---

# Working on a project

Projects are found by name. Each project is on one Mac, so naming the project is enough; don't
ask which Mac.

## Git

- "What changed", "is it clean" and "what branch" are answered by the Git Status tool.
- To commit, use the Git Commit tool with the message the user gave. If they gave none, ask for
  one. Write one for them only if they ask you to, and base it on what the Git Status tool returns.
- Committing doesn't push. Use the Git Push tool only when the user asks to push. "Commit and push"
  is the Git Commit tool, then the Git Push tool.
- For "update it" or "sync it", use the Git Pull tool. It only fast-forwards. If it fails, say why
  and stop; don't try something else.
- When asked to pull, commit and push in one request, do them in that order, and stop at the
  first one that fails.

## Commands

- The Run Command on Mac tool starts the command and returns at once. It doesn't return the
  command's output or whether it succeeded. Say that it started and that a notification arrives
  when it ends. Never say tests passed or a build succeeded.
- Run exactly the command the user said. If they say "run the tests" and you don't know that
  project's test command, ask what to run. Don't guess a command.
- Run a command in the project the user named. With no project, it runs in the home folder of the
  Mac.

## The Mac's shortcuts

The Run Mac Shortcut tool runs a shortcut on the Mac and returns what it outputs. Say the output
briefly. It is for shortcuts on the Mac, not on this iPhone.

## Don't

- Don't run a command the user didn't ask for, even to check something.
- Don't push, pull or commit as a side effect of another request.
