# Custom Ghostty Shaders

This repository contains GLSL shaders for Ghostty cursor effects.

## Shaders

### `smooth_cursor_movement.glsl`

Creates a smooth cursor glide between `iPreviousCursor` and `iCurrentCursor` using cubic ease-out interpolation.

- Primary effect: smooth cursor motion with deceleration into the destination cell.
- Geometry: uses signed-distance rectangles for cursor placement and edge antialiasing.
- Key tunables: `DURATION`, `EDGE_SOFT`, `HIDE_MATCH`.

Recommended Ghostty config, which lets the shader draw the whole cursor with exact colors:

```ini
# Any fixed color, or cell-foreground
cursor-color = #5cf19e
# Hides Ghostty's cursor; the shader draws it
cursor-opacity = 0
# Keeps the character under the cursor in its own color
cursor-text = cell-foreground
```

The shader draws the character under the cursor in the terminal background color. Ghostty still draws its own hollow cursor in unfocused windows. **With `cursor-opacity = 0`, the cursor is invisible if the shader is not loaded or fails to compile.**

With a visible Ghostty cursor, the shader hides it at the destination while the glide runs. With `cursor-color = cell-foreground` it restores the character there in its exact color. With a fixed `cursor-color`, Ghostty's frame no longer holds that color, so the shader borrows it from the nearest character on the same row, or uses the default foreground.

### `cursor_blaze.glsl`

Draws a cursor trail "blaze" between old and new cursor positions using a signed-distance parallelogram.

- Primary effect: a motion trail that visually connects previous and current cursor positions.
- Trail behavior: fades based on movement progress and distance from the destination cursor.
- Trail gating: can suppress short moves and optionally hide same-line trails.
- Key tunables: `DURATION`, `OPACITY`, `DRAW_THRESHOLD`, `HIDE_TRAILS_ON_THE_SAME_LINE`, and the trail color constants.
