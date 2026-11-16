# Manual presets replace automatic snapshots

Winductor originally compared layouts in the background every 2 seconds, automatically persisted the current snapshot, and automatically restored when the display set grew and matched exactly. A frozen-point ledger (`ReturnHomeLedger`) prevented the layout with fewer displays after disconnection from overwriting the snapshot taken before disconnection. The replacement saves a layout only when the user manually chooses Save as Preset, allows multiple named presets per topology, and restores a matching auto preset after a topology change; otherwise, a restore prompt appears from the menu bar for user confirmation. Reason: once the fixed three-display assumption was removed, it became impossible to determine which automatic snapshot represented the user's intended layout. Rules for frozen points, the home topology, and allowing supersets grew combinatorially with display combinations, and automatic snapshots could turn a temporarily disorganized layout into the restore target.

## Consequences

- Restoration uses the last manually saved layout, not the layout immediately before a display was disconnected. Layout changes are not remembered unless the user saves them.
- Background polling, the frozen-point ledger, home/superset checks, and rolling `history-*` records are removed together. The undo snapshot (automatically captured before restoration, supporting one level of undo) remains: it is a safety net, not a history record.
- The application does not restore at startup: windows are not all present at login, and partial matching does more harm than good.
