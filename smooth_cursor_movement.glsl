// smooth-cursor.glsl – Gliding Mode
// Simulates smooth cursor movement by interpolating between
// the previous and current cursor positions.

// ── Tunables ──────────────────────────────────────────────
const float DURATION  = 0.14;   // animation duration in seconds
const float EDGE_SOFT = 1.5;    // pixel softness on cursor edges
const float HIDE_MATCH = 0.12;  // color-match threshold for destination cursor masking
// ─────────────────────────────────────────────────────────

// Cubic ease-out: immediate movement, smooth deceleration into destination
float ease(float t) {
    return 1.0 - pow(1.0 - t, 3.0);
}

// Normalize coordinates to a -1..1 space
vec2 norm(vec2 value, float isPosition) {
    return (value * 2.0 - (iResolution.xy * isPosition)) / iResolution.y;
}

// Get center of a cursor rect (xy = bottom-left corner, zw = size)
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

    float dist = distance(currCenter, prevCenter);
    bool animating = t < 1.0 && dist > 0.0001;

    if (animating) {
        vec2 lerpCenter = mix(prevCenter, currCenter, easedT);

        float sdfReal = sdfRect(vu, currCenter, halfSize);
        float sdfAnim = sdfRect(vu, lerpCenter, halfSize);

        float aaSize = norm(vec2(EDGE_SOFT, 0.0), 0.0).x;
        bool inDest = sdfReal <= 0.0;
        bool blockCursor = iCurrentCursorStyle == CURSORSTYLE_BLOCK && iCursorVisible != 0;
        vec4 frame = fragColor;

        // Hide the real cursor at the destination while the animated cursor moves,
        // wherever the animated cursor does not fully cover it.
        if (inDest && sdfAnim > -aaSize) {
            // Background of the destination row, read from the neighboring cells.
            vec4 cell = iCurrentCursor;
            vec4 bgColor = sampleCellBackground(vec4(cell.x - cell.z, cell.y, cell.z * 3.0, cell.w));

            if (blockCursor) {
                // A block cursor fills the cell with the cursor color and draws the
                // glyph in the background color. Swap the two to restore the cell as
                // it looks without the cursor. With cursor-color = cell-foreground
                // this restores the glyph's own color.
                fragColor.rgb = clamp(iCurrentCursorColor.rgb + bgColor.rgb - fragColor.rgb, 0.0, 1.0);
            } else {
                // Other styles only cover part of the cell: paint out the pixels that
                // closely match the cursor color.
                float cursorMatch = 1.0 - smoothstep(0.0, HIDE_MATCH, distance(fragColor.rgb, iCurrentCursorColor.rgb));
                fragColor = mix(fragColor, bgColor, cursorMatch);
            }
        }

        // Draw the animated cursor at the interpolated position. Where it overlaps
        // the destination cell, show the real block cursor from the frame, so the
        // glyph there appears as it will once the cursor arrives instead of
        // vanishing into a solid block.
        float alpha = 1.0 - smoothstep(-aaSize, 0.0, sdfAnim);
        if (alpha > 0.001) {
            if (inDest && blockCursor) {
                fragColor = mix(fragColor, frame, alpha);
            } else {
                fragColor = mix(fragColor, iCurrentCursorColor, iCurrentCursorColor.a * alpha);
            }
        }
    }
}
