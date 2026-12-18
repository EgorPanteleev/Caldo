#version 460 core

// The backdrop bends towards the centre along a rounded bezel. Only the
// bezel adds dispersion and directional lighting.

#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uSize;
// The glass on the screen, in pixels: left, top, width, height, and its
// corners' radius.
uniform vec4 uRect;
uniform float uRadius;
// How far the bezel bends what is under it.
uniform float uStrength;
// How wide the bezel is, in pixels.
uniform float uBezel;
// How the bend falls off into the middle: higher keeps it to the rim.
uniform float uThickness;
// What is under the glass made larger, about its middle.
uniform float uZoom;
// Red, green and blue bent each by its own amount.
uniform float uDispersion;
uniform float uGlare;
uniform vec2 uLight;
uniform float uGlow;
uniform float uBorder;
uniform float uShadow;
uniform float uTint;
uniform vec4 uTintColour;
uniform sampler2D uTexture;

out vec4 fragColor;

vec4 under(vec2 q) {
  vec2 uv = clamp(q / uSize, 0.5 / uSize, 1.0 - 0.5 / uSize);
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  return texture(uTexture, uv);
}

// How far `p` is outside a rounded box about the origin: negative inside.
float box(vec2 p, vec2 half_, float r) {
  vec2 q = abs(p) - half_ + r;
  return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

// The way out of [box] from `p`, which is the way the bezel slopes: worked
// out from the box itself, where four more of [box] were taken before.
vec2 outward(vec2 p, vec2 half_, float r) {
  vec2 q = abs(p) - half_ + r;
  vec2 way = q.x > 0.0 && q.y > 0.0
      ? normalize(q)
      : (q.x > q.y ? vec2(1.0, 0.0) : vec2(0.0, 1.0));
  return way * vec2(p.x < 0.0 ? -1.0 : 1.0, p.y < 0.0 ? -1.0 : 1.0);
}

void main() {
  vec2 p = FlutterFragCoord().xy;
  vec2 half_ = uRect.zw * 0.5;
  vec2 centre = uRect.xy + half_;
  float r = min(uRadius, min(half_.x, half_.y));
  vec2 local = p - centre;
  float d = box(local, half_, r);
  if (d > 0.0) {
    fragColor = under(p);
    return;
  }
  float inside = -d;
  float t = clamp(1.0 - inside / max(uBezel, 1.0), 0.0, 1.0);
  vec2 q = centre + local / max(uZoom, 0.01);
  vec4 below = under(p);
  // Past the bezel nothing is bent, and there is no slope to light: most
  // of the glass, read once rather than once for each colour. Clear of the
  // border too, which a bezel under two pixels does not cover.
  if (t <= 0.0 && inside >= 2.0) {
    vec3 c = uZoom == 1.0 ? below.rgb : under(q).rgb;
    c = mix(c, uTintColour.rgb, uTint * uTintColour.a);
    fragColor = vec4(clamp(c, 0.0, 1.0) * below.a, below.a);
    return;
  }
  vec2 n = outward(local, half_, r);
  float bend = pow(t, uThickness) * uStrength * uBezel;
  q -= n * bend;
  vec3 c = under(q).rgb;
  vec2 spread = n * bend * uDispersion * 0.5;
  if (dot(spread, spread) > 0.0625) {
    // Ease dispersion in so it does not leave a line.
    float separation = smoothstep(0.25, 0.75, length(spread));
    c.rb = mix(c.rb, vec2(under(q - spread).r, under(q + spread).b), separation);
  }
  c = mix(c, uTintColour.rgb, uTint * uTintColour.a);
  c *= 1.0 - uShadow * pow(t, 2.0) * 0.6;
  float light = max(dot(n, uLight), 0.0) * t;
  float glare = light * light * light;
  c += vec3(uGlare * glare);
  c += vec3(uGlow * pow(t, 6.0));
  float rim = 1.0 - smoothstep(0.0, 2.0, inside);
  c = mix(c, c * 0.4, uBorder * rim);
  fragColor = vec4(clamp(c, 0.0, 1.0) * below.a, below.a);
}
