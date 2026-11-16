# Winductor

Winductor is a macOS menu bar tool for personal use: manually save window layout presets for any number and arrangement of displays, then restore application windows on each desktop when the display arrangement changes.

## Language

English terms below are canonical domain terms. The Simplified Chinese and Traditional Chinese equivalents constrain UI translations; Traditional Chinese uses Taiwanese software terminology. “Space” appears as “Desktop” in the UI, and “Topology” as “Display Arrangement”.

**Display** (Simplified Chinese: 屏幕; Traditional Chinese: 螢幕):
A physical display identified by its stable UUID.
_Avoid_: Monitor (监视器 / 監視器).

**Space** (Simplified Chinese: 桌面; Traditional Chinese: 桌面):
A macOS virtual desktop; each display has its own set of Spaces, including dedicated Spaces for fullscreen apps.
_Avoid_: Workspace; using “virtual desktop” interchangeably with other concepts.

**Fullscreen App** (Simplified Chinese: 全屏应用; Traditional Chinese: 全螢幕 App):
An application that occupies a dedicated Space on a display in fullscreen mode.

**Layout** (Simplified Chinese: 布局; Traditional Chinese: 佈局):
The complete arrangement at a moment in time: the Spaces on each display, the application windows and their geometry (position and size) in each Space, and which applications are fullscreen.

**Snapshot** (Simplified Chinese: 快照; Traditional Chinese: 快照):
A persistent record of a layout at a particular moment.

**Topology** (Simplified Chinese: 拓扑; Traditional Chinese: 拓撲):
The identity of a display group: its set of display UUIDs, relative arrangement, and each display's rotation, excluding resolution; changing any identity element produces a different topology.
_UI label_: Display Arrangement / 屏幕排列 / 螢幕排列.
_Avoid_: Base; display configuration (which can be confused with tools that identify configurations by combinations of resolutions).

**Preset** (Simplified Chinese: 预设; Traditional Chinese: 預設組合):
A named snapshot manually saved by the user under a topology; a topology can have multiple presets, usable only when the current topology matches exactly.
_Avoid_: Current snapshot, automatic snapshot, scheme.

**Auto Preset** (Simplified Chinese: 自动预设; Traditional Chinese: 自動預設組合):
A preset marked for automatic restoration, with at most one per topology; matching it after a topology change restores it without confirmation.
_UI label_: A preset with Auto Restore / 自动恢复 / 自動還原 enabled.
_Avoid_: Default preset.

**Restore Prompt** (Simplified Chinese: 恢复提示; Traditional Chinese: 還原提示):
A prompt anchored to the menu bar icon when a topology change matches presets but no auto preset, awaiting the user's preset selection and confirmation.
_Avoid_: Restore notification, popup.

**Main Window** (Simplified Chinese: 主窗口; Traditional Chinese: 主視窗):
The unified window for viewing and managing presets and application settings; Manage Presets… opens the current arrangement, while Settings opens General.
Its sidebar contains Current Arrangement (the current topology), Other Arrangements, one page per topology, and the General and About pages.
_UI labels_: Manage Presets… / 管理预设… / 管理預設組合…; Settings / 设置 / 設定; Current Arrangement / 当前排列 / 目前排列; Other Arrangements / 其他排列 / 其他排列; General / 通用 / 一般; About / 关于 / 關於.
_Avoid_: Management window, preset management window, settings window.

**Display Ownership** (Simplified Chinese: 屏归属; Traditional Chinese: 螢幕歸屬):
The display to which a window belongs: the display of its Space, or, without Space membership, the display with the largest overlap with its frame; a wholly offscreen window belongs to the display whose center is closest.
Snapshots, restoration, and the verifier share this definition.
_Avoid_: Center-point ownership, frame ownership.

**Restore** (Simplified Chinese: 恢复; Traditional Chinese: 還原):
Returning windows and fullscreen apps to their original displays, Spaces, and geometry according to a snapshot.

**Degradation Ladder** (Simplified Chinese: 降级阶梯; Traditional Chinese: 降級階梯):
The four levels of restoration capability: window geometry and display ownership → Space membership → fullscreen state → Space membership of minimized windows.
An unavailable level degrades only that level; all other levels restore normally.

**Conservative Match** (Simplified Chinese: 保守匹配; Traditional Chinese: 保守比對):
Restoration affects only windows that match snapshot entries; unmatched windows, applications that are not running, and windows outside the snapshot remain untouched, without guessing or launching applications.

**Sibling Order** (Simplified Chinese: 兄弟序; Traditional Chinese: 同級順序):
The deterministic order of same-title windows within one application, sorted first by vertical and then horizontal position, used to pair snapshot windows with live windows.
_Avoid_: Window index, Z-order.

**Geometry Fallback** (Simplified Chinese: 几何兜底; Traditional Chinese: 幾何後備比對):
Secondary matching after a title mismatch: pair windows by nearest proportional geometry, only within the same application and only when the target window has not already been matched.
_Avoid_: Fuzzy matching, guessed matching.

**Undo Snapshot** (Simplified Chinese: 回滚快照; Traditional Chinese: 復原快照):
A snapshot of the current state taken immediately before restoration, supporting one level of undo for the last restore.
_Avoid_: Undo point, backup.

**Two-stage Undo** (Simplified Chinese: 两段式撤销; Traditional Chinese: 兩階段復原):
Undoing a restore involving fullscreen apps in two stages: first skip fullscreen apps and prompt the user, then complete the geometry rollback on a second undo after the user manually exits fullscreen on the affected displays.
_Avoid_: Single-stage undo, forced guidance.

**One-shot Restore** (Simplified Chinese: 一次性恢复; Traditional Chinese: 單次還原):
A single round of restoration that stops once windows are placed and leaves every window untouched until the next trigger.
_Avoid_: Continuous correction.

**Not Ready** (Simplified Chinese: 未就绪; Traditional Chinese: 尚未就緒):
The application's quiet state while Accessibility and Screen Recording permissions are incomplete: it only polls, saves no snapshots, triggers no restores, and displays an “!” badge on the menu bar icon.
_Avoid_: Unauthorized, degraded mode.

**Verifier** (Simplified Chinese: 验证器; Traditional Chinese: 驗證器):
An inspection tool that runs independently of the application and compares live window/Space state with the preset used for the latest restore (or a specified preset), reporting an acceptance verdict for each entry: pass, fail, or expected skip.
_Avoid_: Test script, automatic verification.
