---
name: clean-replays
description: End-of-session step for MetalBot. Delete the bot-game replays the test harness saved into BAR's demos folder, optionally moving notable ones into the git-ignored replays/ folder first.
---

Run at the end of a session (and whenever the user asks to clean up replays).

1. `python replay_cleanup.py list` - the harness-made replays still in BAR's demos folder.
2. If any game was notable in this session (a first win, a surprising loss, a game a note or tracking_log entry
   refers to, or one the user said to keep), keep those: `python replay_cleanup.py keep <name substring> ...`
   (moves them to `replays/`, git-ignored, and deletes the rest). If unsure, ask the user which to keep.
3. Otherwise `python replay_cleanup.py clean`.

Only replays in `replays/manifest.jsonl` are touched; the user's own human-game replays are never deleted.
If a note refers to a deleted replay's path, mention that it is gone.
