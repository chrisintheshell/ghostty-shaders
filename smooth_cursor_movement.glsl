// smooth_cursor_movement.glsl – Gliding Mode
// Simulates smooth cursor movement by interpolating between
// the previous and current cursor positions.
//
// Two modes, chosen from the Ghostty config:
// - cursor-opacity = 0 and cursor-text = cell-foreground (recommended): iChannel0
//   holds no cursor, so the shader draws the whole cursor, at rest and while
//   gliding, with exact colors. The cursor is invisible if the shader fails.
// - Otherwise Ghostty has already drawn the real cursor at its destination, so
//   while the glide runs the shader hides it and draws a moving copy, estimating
//   the hidden glyph's color where the frame no longer holds it.

// ── Tunables ──────────────────────────────────────────────
const float DURATION  = 0.14;   // animation duration in seconds
const float EDGE_SOFT = 1.0;    // pixel softness on cursor edges (1.0 matches the crisp real cursor)
const float HIDE_MATCH = 0.12;  // RGB distance treated as cursor color when masking non-block cursors
// ─────────────────────────────────────────────────────────

// Cubic ease-out: immediate movement, smooth deceleration into destination
float ease(float t) {
    return 1.0 - pow(1.0 - t, 3.0);
}

// Pixels to a space where y spans -1..1 and x is scaled by the aspect ratio.
// isPosition = 1.0 also moves the origin to the screen center; use 0.0 for sizes.
vec2 norm(vec2 value, float isPosition) {
    return (value * 2.0 - (iResolution.xy * isPosition)) / iResolution.y;
}

// Center of a cursor rect (xy = top-left corner in y-up coordinates, zw = size)
vec2 getCursorCenter(vec4 cursor) {
    return vec2(cursor.x + cursor.z / 2.0, cursor.y - cursor.w / 2.0);
}

// Signed distance to an axis-aligned rectangle
float sdfRect(vec2 p, vec2 center, vec2 halfSize) {
    vec2 d = abs(p - center) - halfSize;
    return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
}

// Background color near a rect of cells (pixel rect: xy = top-left, zw = size).
// Cell centers often hold glyph ink (e.g. the character just typed), so
// sample the rect's inset corners instead and keep the sample least like the
// cursor color.
vec4 sampleCellBackground(vec4 cell) {
    vec2 lo = vec2(cell.x, cell.y - cell.w) + 1.5;
    vec2 hi = vec2(cell.x + cell.z, cell.y) - 1.5;
    vec2 pts[4] = vec2[4](vec2(lo.x, hi.y), hi, lo, vec2(hi.x, lo.y));

    vec4 best = vec4(0.0);
    float bestDist = -1.0;
    for (int i = 0; i < 4; i++) {
        vec2 p = clamp(pts[i], vec2(0.0), iResolution.xy - 1.0);
        vec4 c = texture(iChannel0, p / iResolution.xy);
        float d = distance(c.rgb, iCurrentCursorColor.rgb);
        if (d > bestDist) {
            bestDist = d;
            best = c;
        }
    }
    return best;
}

// Whether a cell's background belongs to its row only, i.e. differs from the
// cells directly above and below it, as Neovim's CursorLine does.
bool rowOnlyBackground(vec4 cell, vec3 bg) {
    vec4 dy = vec4(0.0, cell.w, 0.0, 0.0);
    return distance(bg, sampleCellBackground(cell + dy).rgb) > 0.01
        && distance(bg, sampleCellBackground(cell - dy).rgb) > 0.01;
}

// Background of the row at a cell, read from its neighbors. When they differ,
// as for the first text cell after a line-number gutter or window padding on a
// CursorLine, prefer the one whose background belongs to this row only: the
// cursor's row highlight, not the gutter or padding it shares with other rows.
vec4 rowBackground(vec4 cell) {
    vec4 dx = vec4(cell.z, 0.0, 0.0, 0.0);
    vec4 left = sampleCellBackground(cell - dx);
    vec4 right = sampleCellBackground(cell + dx);

    if (distance(left.rgb, right.rgb) > 0.01) {
        bool leftOwn = rowOnlyBackground(cell - dx, left.rgb);
        bool rightOwn = rowOnlyBackground(cell + dx, right.rgb);
        if (leftOwn && !rightOwn) return left;
        if (rightOwn && !leftOwn) return right;
    }

    // Otherwise keep the neighbor least like the cursor color.
    return distance(left.rgb, iCurrentCursorColor.rgb) >= distance(right.rgb, iCurrentCursorColor.rgb) ? left : right;
}

// The most ink-like color in a cell (pixel rect: xy = top-left, zw = size): the
// pixel farthest from the background. Every pixel is checked so the solid core
// of small glyphs like "." is found, not just their antialiased edge.
// inkStrength is that distance, near zero for a blank cell.
vec3 cellInk(vec4 cell, vec3 bg, out float inkStrength) {
    vec3 best = bg;
    inkStrength = 0.0;
    vec2 lo = max(floor(vec2(cell.x, cell.y - cell.w)), vec2(0.0)) + 0.5;
    vec2 hi = min(vec2(cell.x + cell.z, cell.y), iResolution.xy);
    for (float x = lo.x; x < hi.x; x += 1.0) {
        for (float y = lo.y; y < hi.y; y += 1.0) {
            vec3 c = texture(iChannel0, vec2(x, y) / iResolution.xy).rgb;
            float d = distance(c, bg);
            if (d > inkStrength) {
                inkStrength = d;
                best = c;
            }
        }
    }
    return best;
}

// Estimate the color of the glyph under the cursor, which Ghostty's frame only
// holds in the cursor colors. Neighboring characters usually share it (same
// word or token), so search outward along the row, up to 3 cells each side,
// for the nearest one with ink, past spaces (e.g. onto "&" in "Splitting &
// Navigation"). At equal distance, after a horizontal move, try the side away
// from the cell just left first: that cell is often a different token (moving
// from "." onto "c" in ".clipper"). Ink is measured against each cell's own
// background, so blank padding or gutter cells never count. With no ink nearby,
// fall back to the default foreground.
vec3 estimateGlyphColor(vec4 cell) {
    vec4 dx = vec4(cell.z, 0.0, 0.0, 0.0);
    bool movedRight = abs(iPreviousCursor.y - cell.y) < 0.5 && iPreviousCursor.x < cell.x;
    vec4 away = movedRight ? dx : -dx;

    float strength;
    for (int i = 1; i <= 3; i++) {
        vec4 n = cell + away * float(i);
        vec3 ink = cellInk(n, sampleCellBackground(n).rgb, strength);
        if (strength > 0.1) return ink;
        n = cell - away * float(i);
        ink = cellInk(n, sampleCellBackground(n).rgb, strength);
        if (strength > 0.1) return ink;
    }
    return iForegroundColor;
}

// Draw the whole cursor centered at `center` (normalized space), for when
// cursor-opacity = 0 hides Ghostty's own. With cursor-text = cell-foreground the
// frame then holds no cursor pixels, so a block cursor redraws the destination
// glyph exactly, from that cell's own background and ink. Elsewhere the moving
// block stays solid, like Ghostty's cursor, so cells it leaves or passes over
// (e.g. the character just typed) never show through it.
void drawCursor(inout vec4 fragColor, vec2 fragCoord, vec2 vu, vec2 center, vec2 halfSize, float aaSize) {
    float sdf = sdfRect(vu, center, halfSize);
    if (iCurrentCursorStyle == CURSORSTYLE_BLOCK_HOLLOW || iCurrentCursorStyle == CURSORSTYLE_LOCK) {
        // Outline. The shader cannot draw Ghostty's lock icon, so it gets one too.
        float ring = norm(vec2(max(1.0, floor(iCurrentCursor.z / 8.0)), 0.0), 0.0).x;
        sdf = abs(sdf + 0.5 * ring) - 0.5 * ring;
    }
    float alpha = 1.0 - smoothstep(-0.5 * aaSize, 0.5 * aaSize, sdf);
    if (alpha <= 0.001) return;

    vec3 color = iCurrentCursorColor.rgb;
    vec4 cell = iCurrentCursor;   // pixel rect: xy = top-left, zw = size
    bool inDest = fragCoord.x >= cell.x && fragCoord.x < cell.x + cell.z
               && fragCoord.y >= cell.y - cell.w && fragCoord.y < cell.y;
    if (iCurrentCursorStyle == CURSORSTYLE_BLOCK && inDest) {
        vec3 bg = sampleCellBackground(cell).rgb;
        float strength;
        vec3 ink = cellInk(cell, bg, strength);
        float glyph = 0.0;
        if (strength > 0.1) {
            vec3 bgToInk = ink - bg;
            glyph = clamp(dot(fragColor.rgb - bg, bgToInk) / dot(bgToInk, bgToInk), 0.0, 1.0);
        }
        // Glyphs under the cursor use the terminal background color.
        color = mix(color, iBackgroundColor, glyph);
    }
    fragColor.rgb = mix(fragColor.rgb, color, alpha);
}

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
    fragColor = texture(iChannel0, fragCoord.xy / iResolution.xy);

    vec2 vu = norm(fragCoord, 1.0);
    vec4 curr = vec4(norm(iCurrentCursor.xy, 1.0), norm(iCurrentCursor.zw, 0.0));
    vec4 prev = vec4(norm(iPreviousCursor.xy, 1.0), norm(iPreviousCursor.zw, 0.0));

    float elapsed = iTime - iTimeCursorChange;
    float t = clamp(elapsed / DURATION, 0.0, 1.0);
    float easedT = ease(t);

    vec2 currCenter = getCursorCenter(curr);
    vec2 prevCenter = getCursorCenter(prev);
    vec2 halfSize = curr.zw * 0.5;

    // iTimeCursorChange also resets on color-only changes; animate only moves.
    float dist = distance(currCenter, prevCenter);
    bool animating = t < 1.0 && dist > 0.0001;
    vec2 lerpCenter = animating ? mix(prevCenter, currCenter, easedT) : currCenter;
    float aaSize = norm(vec2(EDGE_SOFT, 0.0), 0.0).x;

    // Ghostty bakes cursor-opacity into iCurrentCursorColor's alpha, so 0 means
    // its cursor is hidden and the shader draws it. Unfocused, Ghostty ignores
    // cursor-opacity and draws its own hollow cursor at full alpha.
    if (iCurrentCursorColor.a < 0.01) {
        if (iCursorVisible != 0) drawCursor(fragColor, fragCoord, vu, lerpCenter, halfSize, aaSize);
        return;
    }

    if (animating) {
        float sdfReal = sdfRect(vu, currCenter, halfSize);
        float sdfAnim = sdfRect(vu, lerpCenter, halfSize);

        bool inDest = sdfReal <= 0.0;
        // Ghostty draws a hollow block when unfocused, so treat that as non-block.
        bool blockCursor = iCurrentCursorStyle == CURSORSTYLE_BLOCK && iCursorVisible != 0 && iFocus > 0;
        vec4 frame = fragColor;

        // Hide the real cursor at the destination while the animated cursor moves,
        // wherever the animated cursor does not fully cover it.
        if (inDest && sdfAnim > -0.5 * aaSize) {
            vec4 cell = iCurrentCursor;
            vec4 bgColor = rowBackground(cell);

            if (blockCursor) {
                // Ghostty draws a block cursor as a cursor-color fill with the glyph
                // in the cursor-text color. Projecting each pixel onto the
                // fill-to-text line gives the glyph coverage.
                vec3 fill = iCurrentCursorColor.rgb;
                // Ghostty sets iCursorColor only for a fixed cursor-color. With
                // cursor-color = cell-foreground the fill is the glyph's own color.
                bool cellColors = distance(iCursorColor, fill) > 0.002;
                // iCursorText is only valid for a fixed cursor-text; it stays zero
                // when unset, and the glyph is then drawn in the background color.
                vec3 text = cellColors || iCursorText == vec3(0.0) ? bgColor.rgb : iCursorText;
                vec3 fillToText = text - fill;
                float lenSq = dot(fillToText, fillToText);
                float glyph = lenSq > 1e-4 ? clamp(dot(frame.rgb - fill, fillToText) / lenSq, 0.0, 1.0) : 0.0;

                // Redraw the cell as it looks without the cursor.
                vec3 glyphColor = cellColors ? fill : estimateGlyphColor(cell);
                fragColor.rgb = mix(bgColor.rgb, glyphColor, glyph);
            } else {
                // Other styles only cover part of the cell: paint out the pixels that
                // closely match the cursor color.
                float cursorMatch = 1.0 - smoothstep(0.0, HIDE_MATCH, distance(fragColor.rgb, iCurrentCursorColor.rgb));
                fragColor = mix(fragColor, bgColor, cursorMatch);
            }
        }

        // Draw the animated cursor. The soft edge is centered on the outline so the
        // cursor keeps its full size.
        float alpha = 1.0 - smoothstep(-0.5 * aaSize, 0.5 * aaSize, sdfAnim);
        if (alpha > 0.001) {
            // Over the destination cell, reveal the real cursor from the frame, so
            // the glyph shows as it will on arrival instead of vanishing into a
            // solid block.
            if (inDest && blockCursor) {
                fragColor = mix(fragColor, frame, alpha);
            } else {
                fragColor = mix(fragColor, iCurrentCursorColor, iCurrentCursorColor.a * alpha);
            }
        }
    }
}
