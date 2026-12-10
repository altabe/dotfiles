---
name: reminder
description: Set a reminder using Apple Reminders (syncs to iPhone via iCloud).
allowed-tools: Bash
---

Set a reminder using Apple Reminders: `osascript` → `tell application "Reminders" to make new reminder in list "Reminders" with properties {name:…, body:…, due date:d, remind me date:d}` (build `d` from `current date`, setting year/month/day/hours/minutes/seconds). Resolve relative times ("after my meeting with X") from Google Calendar first, then confirm the name and time in one line.
