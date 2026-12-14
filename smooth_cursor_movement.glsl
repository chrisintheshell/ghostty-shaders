// SPDX-License-Identifier: CC0-1.0
// Shader by Chris Jones (https://github.com/chrisintheshell), 2026
//
// smooth_cursor_movement.glsl – Gliding Mode
// Simulates smooth cursor movement by interpolating between
// the previous and current cursor positions.
//
// Requires cursor-opacity = 0 and cursor-text = cell-foreground in the Ghostty
// config. iChannel0 then holds no cursor, and the shader draws the whole cursor,
// at rest and while gliding, with exact colors. With a visible Ghostty cursor the
// shader passes the frame through unchanged. The cursor is invisible if the
// shader fails to load.

// ── Tunables ──────────────────────────────────────────────
const float DURATION  = 0.12;   // animation duration in seconds
const float EDGE_SOFT = 1.0;    // pixel softness on cursor edges (1.0 is crisp at whole-pixel positions)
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

// Background color of a cell (pixel rect: xy = top-left, zw = size). Glyph ink
// rarely reaches a cell's corners, so sample its four inset corners and keep the
// color most of them share.
vec3 cellBackground(vec4 cell) {
    vec2 lo = vec2(cell.x, cell.y - cell.w) + 1.5;
    vec2 hi = vec2(cell.x + cell.z, cell.y) - 1.5;
    vec2 pts[4] = vec2[4](vec2(lo.x, hi.y), hi, lo, vec2(hi.x, lo.y));
    vec3 c[4];
    for (int i = 0; i < 4; i++) {
        c[i] = texture(iChannel0, clamp(pts[i], vec2(0.0), iResolution.xy - 1.0) / iResolution.xy).rgb;
    }

    vec3 best = c[0];
    int bestVotes = 0;
    for (int i = 0; i < 4; i++) {
        int votes = 0;
        for (int j = 0; j < 4; j++) {
            if (distance(c[i], c[j]) < 0.01) votes++;
        }
        if (votes > bestVotes) {
            bestVotes = votes;
            best = c[i];
        }
    }
    return best;
}

// The glyph color in a cell (pixel rect: xy = top-left, zw = size): the pixel
// farthest from the background. Every pixel is checked so the solid core of
// small glyphs like "." is found, not just their antialiased edge.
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

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
    fragColor = texture(iChannel0, fragCoord.xy / iResolution.xy);

    // Ghostty bakes cursor-opacity into iCurrentCursorColor's alpha, so nonzero
    // means it draws its own cursor. Unfocused, it ignores cursor-opacity and
    // draws a hollow cursor at full alpha.
    if (iCurrentCursorColor.a >= 0.01 || iCursorVisible == 0) return;

    vec2 vu = norm(fragCoord, 1.0);
    vec4 curr = vec4(norm(iCurrentCursor.xy, 1.0), norm(iCurrentCursor.zw, 0.0));
    vec4 prev = vec4(norm(iPreviousCursor.xy, 1.0), norm(iPreviousCursor.zw, 0.0));

    float elapsed = iTime - iTimeCursorChange;
    float t = clamp(elapsed / DURATION, 0.0, 1.0);

    vec2 currCenter = getCursorCenter(curr);
    vec2 prevCenter = getCursorCenter(prev);
    vec2 halfSize = curr.zw * 0.5;

    // iTimeCursorChange also resets on color-only changes; animate only moves.
    bool animating = t < 1.0 && distance(currCenter, prevCenter) > 0.0001;
    vec2 center = animating ? mix(prevCenter, currCenter, ease(t)) : currCenter;

    float sdf = sdfRect(vu, center, halfSize);
    if (iCurrentCursorStyle == CURSORSTYLE_BLOCK_HOLLOW || iCurrentCursorStyle == CURSORSTYLE_LOCK) {
        // Outline. The shader cannot draw Ghostty's lock icon, so it gets one too.
        float ring = norm(vec2(max(1.0, floor(iCurrentCursor.z / 8.0)), 0.0), 0.0).x;
        sdf = abs(sdf + 0.5 * ring) - 0.5 * ring;
    }
    // The soft edge is centered on the outline so the cursor keeps its full size.
    float aaSize = norm(vec2(EDGE_SOFT, 0.0), 0.0).x;
    float alpha = 1.0 - smoothstep(-0.5 * aaSize, 0.5 * aaSize, sdf);
    if (alpha <= 0.001) return;

    // A block cursor redraws the destination glyph exactly, from that cell's own
    // background and ink, in the terminal background color. Elsewhere the moving
    // block stays solid, like Ghostty's cursor, so cells it leaves or passes over
    // (e.g. the character just typed) never show through it.
    vec3 color = iCurrentCursorColor.rgb;
    vec4 cell = iCurrentCursor;   // pixel rect: xy = top-left, zw = size
    bool inDest = fragCoord.x >= cell.x && fragCoord.x < cell.x + cell.z
               && fragCoord.y >= cell.y - cell.w && fragCoord.y < cell.y;
    if (iCurrentCursorStyle == CURSORSTYLE_BLOCK && inDest) {
        vec3 bg = cellBackground(cell);
        float strength;
        vec3 ink = cellInk(cell, bg, strength);
        if (strength > 0.1) {
            // Projecting the pixel onto the background-to-ink line gives its coverage.
            vec3 bgToInk = ink - bg;
            float glyph = clamp(dot(fragColor.rgb - bg, bgToInk) / dot(bgToInk, bgToInk), 0.0, 1.0);
            color = mix(color, iBackgroundColor, glyph);
        }
    }
    fragColor.rgb = mix(fragColor.rgb, color, alpha);
}
