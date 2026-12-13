# Custom Ghostty Shaders

This repository contains GLSL shaders for Ghostty cursor effects.

## Shaders

### `smooth_cursor_movement.glsl`

Creates a smooth cursor glide between `iPreviousCursor` and `iCurrentCursor` using cubic ease-out interpolation.

- Primary effect: smooth cursor motion with deceleration into the destination cell.
- Geometry: uses signed-distance rectangles for cursor placement and edge antialiasing.
- Key tunables: `DURATION`, `EDGE_SOFT`.

Required Ghostty config. The shader draws the whole cursor, so Ghostty must hide its own:

```ini
# Cursor color the shader draws with
cursor-color = #5cf19e
# Hides Ghostty's cursor; the shader draws it
cursor-opacity = 0
# Ghostty leaves the character under the cursor as normal text, so the shader
# can find it and redraw it inside the cursor
cursor-text = cell-foreground
```

The shader draws the character under the cursor in the terminal background color. **With `cursor-opacity = 0`, the cursor is invisible if the shader is not loaded or fails to compile.**
