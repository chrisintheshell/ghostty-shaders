// smooth-cursor.glsl – Gliding Mode
// Simulates smooth cursor movement by interpolating between
// the previous and current cursor positions.

// ── Tunables ──────────────────────────────────────────────
const float DURATION  = 0.14;   // animation duration in seconds
const float EDGE_SOFT = 1.0;    // pixel softness on cursor edges (1.0 matches the crisp real cursor)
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
// grid sample farthest from the background. inkStrength is that distance, near
// zero for a blank cell.
vec3 cellInk(vec4 cell, vec3 bg, out float inkStrength) {
    vec3 best = bg;
    inkStrength = 0.0;
    for (int i = 0; i < 6; i++) {
        for (int j = 0; j < 8; j++) {
            vec2 p = cell.xy + cell.zw * vec2((float(i) + 0.5) / 6.0, -(float(j) + 0.5) / 8.0);
            p = clamp(p, vec2(0.0), iResolution.xy - 1.0);
            vec3 c = texture(iChannel0, p / iResolution.xy).rgb;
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
// word or token), so take the left neighbor's ink, else the right's, else the
// default foreground. Ink is measured against each neighbor's own background,
// so blank padding or gutter cells with a different background never count.
vec3 estimateGlyphColor(vec4 cell) {
    vec4 dx = vec4(cell.z, 0.0, 0.0, 0.0);
    float strength;
    vec3 left = cellInk(cell - dx, sampleCellBackground(cell - dx).rgb, strength);
    if (strength > 0.1) return left;
    vec3 right = cellInk(cell + dx, sampleCellBackground(cell + dx).rgb, strength);
    if (strength > 0.1) return right;
    return iForegroundColor;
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
        // Ghostty draws a hollow block when unfocused, so treat that as non-block.
        bool blockCursor = iCurrentCursorStyle == CURSORSTYLE_BLOCK && iCursorVisible != 0 && iFocus > 0;
        vec4 frame = fragColor;

        // Hide the real cursor at the destination while the animated cursor moves,
        // wherever the animated cursor does not fully cover it.
        if (inDest && sdfAnim > -0.5 * aaSize) {
            // Background of the destination row, read from the neighboring cells.
            vec4 cell = iCurrentCursor;
            vec4 bgColor = rowBackground(cell);

            if (blockCursor) {
                // Ghostty draws a block cursor as a cursor-color fill with the glyph
                // in the cursor-text color: iCursorText when cursor-text is set,
                // otherwise the background (iCursorText then stays zero). Each pixel
                // lies between the two, and its position on that line gives the
                // glyph coverage.
                vec3 fill = iCurrentCursorColor.rgb;
                vec3 text = iCursorText == vec3(0.0) ? bgColor.rgb : iCursorText;
                vec3 fillToText = text - fill;
                float lenSq = dot(fillToText, fillToText);
                float glyph = lenSq > 1e-4 ? clamp(dot(frame.rgb - fill, fillToText) / lenSq, 0.0, 1.0) : 0.0;

                // Redraw the cell as it looks without the cursor.
                vec3 glyphColor = estimateGlyphColor(cell);
                fragColor.rgb = mix(bgColor.rgb, glyphColor, glyph);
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
        // The soft edge is centered on the outline so the cursor keeps its full size.
        float alpha = 1.0 - smoothstep(-0.5 * aaSize, 0.5 * aaSize, sdfAnim);
        if (alpha > 0.001) {
            if (inDest && blockCursor) {
                fragColor = mix(fragColor, frame, alpha);
            } else {
                fragColor = mix(fragColor, iCurrentCursorColor, iCurrentCursorColor.a * alpha);
            }
        }
    }
}
