# Topology identity uses adjacency, excluding resolution

Topology = the set of display UUIDs + adjacency arrangement (the touching edges of each adjacent display pair and the order of neighbors along the same edge) + each display's rotation. Resolution, offsets along an edge, and the choice of main display do not participate. Reason: macOS expresses arrangements in point coordinates with the main display's upper-left corner as the origin. Changing any display's resolution shifts other displays' coordinates, so coordinate-based identity would treat a resolution-only change as a different topology. Window geometry is stored as proportions normalized to its owning display, so restoration already handles resolution and main-display changes correctly.

## Considered Options

- UUID set alone (the previous definition): swapping displays left and right would still count as the same topology, and restoring with the old arrangement would put windows on the semantically wrong displays.
- Display count + arrangement + resolution, ignoring UUIDs: this could match unfamiliar displays of the same model, but could not distinguish left from right for two identical displays. Including resolution in identity also conflicts with normalized geometry.

## Consequences

- Dragging a display to a different edge in System Settings puts existing presets under a different topology (still visible in the main window, but no longer matched automatically). Small vertical or horizontal offset adjustments along the same edge do not affect identity.
