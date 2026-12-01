# Modular Mini dashboard

The top-edge panel shares the selected workbench wallpaper and translucent materials. The glass samples that artwork within the panel, and an open panel follows appearance changes immediately. The top shoulders attach to the screen edge, and the header avoids the actual camera notch. Date/time and weather are independently visible; long header content is reduced within the available safe space rather than crossing the notch.

Click the date or time on the left to open Home in the existing main window. Click the city or weather on the right to open Calendar & Reminders with the city picker, even before a city is set. Saving or dismissing the picker leaves Calendar & Reminders open. Existing dialogs and unsaved configuration keep their navigation protection. Header text uses a consistent **12 pt** size, including time and temperature values.

**Show seconds** is available in the Mini's display settings and the main window's top-entry settings. It defaults to off and saves independently of header visibility. The visible clock updates each second when enabled, otherwise on minute boundaries, using the homepage's timezone and 12/24-hour preference. It does not change reminder times or increase weather/provider polling.

Cards retain a fixed width of **220 pt**. Small cards are **72 pt** high and medium cards are **113 pt** high, separated by **10 pt**. A column holds at most three small cards or two medium cards. The default seven cards occupy four columns: **978 × 292 pt** on the common 32 pt top-safe-area geometry. The maximum panel width is **978 pt** (four columns); extra cards paginate. Unusual safe areas can increase the height to protect the header. Available screen width can reduce the number of visible columns, with pagination preserving access to every enabled card.

Default content:

- First column: realtime upload/download with a recent 60-second curve and today's local traffic, followed by CPU/GPU temperatures and both fans.
- Second column: a half-height capacity card shows startup volume and unified memory readings with separate meters. The upcoming reminder occupies the other half.
- Third column: Codex and Claude quotas.
- Fourth column: CPU usage shows the total, user and system percentages from the device sampler. Other configured service cards follow in their saved order. The local network-budget card is optional.

Missing hardware, weather or account readings show an unavailable state instead of sample values. Provider quotas include observation/reset information. IPRoyal stays available in Usage. To show a configured IPRoyal source in Mini, enable its checkbox under **Settings → Mini display → Service quotas** or in the Mini display editor. Restore defaults turns that checkbox off. Other configured service sources keep their existing visibility rules. Their IDs survive renaming and reordering.

Clicking a card brings the existing workbench forward and opens its corresponding page or source. The capacity card opens the Device overview. CPU usage and thermal cards open their respective Device detail pages. There is no duplicate workbench button or hover-only detail arrow. Enter layout editing to drag cards or use the ordering controls; normal mode never interprets a click as a reorder. Display settings control individual cards and the two header groups, and can restore defaults. Disabling every card leaves the configuration entry reachable.

The saved layout is independent of temporary screen-width pagination. Previous explicit direct-workbench and disabled top-entry choices remain valid after preference migration. Existing custom layouts merge disk and memory at the earlier saved position and show the combined card when either was visible. CPU is added to the default layout and is available to select in custom layouts. Previously displayed IPRoyal cards require a new explicit selection. The Mini reuses existing collectors and snapshots; opening it does not start another provider quota poller. Its network curve updates without first opening Network Monitor and covers all local traffic, with no VPN split. Weather, calendar and hardware visibility follow the shared lifecycle, and hidden content releases its host after the close animation.

These point measurements describe the native layout, not an HTML screenshot's pixel scaling. Test fixtures render real views offscreen with synthetic data; actual pointer dragging across monitors and long-running sensor/account behavior remain separate acceptance activities.

`--mini-appearance-check --mini-background-check` runs the six wallpaper and open-panel appearance checks entirely offscreen. `DESKDEN_MINI_OUTPUT` optionally saves synthetic native previews.
