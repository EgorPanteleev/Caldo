#version 460 core

// Blur my Shell's liquid glass: what is under the glass bent in towards
// its middle along a bezel round its edge, as through a thick lens, with
// a glare where the light catches the bezel, a glow and a thin border at
// the very edge, a shadow inside it and a tint over it all.

#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uSize;
// The glass on the screen, in pixels: left, top, width, height, and its
// corners' radius.
uniform vec4 uRect;
uniform float uRadius;
// How far the bezel bends what is under it.
uniform float uStrength;
// A blur of what is seen through it, in pixels.
uniform float uBlur;
// How wide the bezel is, in pixels.
uniform float uBezel;
// How the bend falls off into the middle: higher keeps it to the rim.
uniform float uThickness;
// What is under the glass made larger, about its middle.
uniform float uZoom;
// Red, green and blue bent each by its own amount.
uniform float uDispersion;
uniform float uGlare;
uniform float uGlareAngle;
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

// Six taps round a ring of radius `r`, a sixth of a turn apart: written
// out rather than a sine and a cosine per tap per pixel.
vec3 ring(vec2 q, float r) {
  vec2 x = vec2(r, 0.0);
  vec2 s = vec2(0.5, 0.8660254) * r;
  return under(q + x).rgb + under(q - x).rgb + under(q + s).rgb +
         under(q - s).rgb + under(q + vec2(-s.x, s.y)).rgb +
         under(q + vec2(s.x, -s.y)).rgb;
}

vec3 seen(vec2 q) {
  if (uBlur < 0.5) return under(q).rgb;
  // Twelve taps on two rings: light, and enough for a glass's haze.
  return (under(q).rgb + ring(q, uBlur * 0.5) + ring(q, uBlur)) / 13.0;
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
  // Past the bezel nothing is bent, and there is no slope to light: most
  // of the glass, read once rather than once for each colour. Clear of the
  // border too, which a bezel under two pixels does not cover.
  if (t <= 0.0 && inside >= 2.0) {
    vec3 c = seen(q);
    vec4 below = under(p);
    c = mix(c, uTintColour.rgb, uTint * uTintColour.a);
    fragColor = vec4(clamp(c, 0.0, 1.0) * below.a, below.a);
    return;
  }
  vec2 n = outward(local, half_, r);
  float bend = pow(t, uThickness) * uStrength * uBezel;
  q -= n * bend;
  vec3 c;
  vec2 spread = n * bend * uDispersion * 0.5;
  if (dot(spread, spread) > 0.0625) {
    c = vec3(seen(q - spread).r, seen(q).g, seen(q + spread).b);
  } else {
    c = seen(q);
  }
  float a = under(p).a;
  c = mix(c, uTintColour.rgb, uTint * uTintColour.a);
  c *= 1.0 - uShadow * pow(t, 2.0) * 0.6;
  vec2 light = vec2(cos(uGlareAngle), sin(uGlareAngle));
  float glare = pow(max(dot(n, light), 0.0), 3.0) * pow(t, 3.0);
  c += vec3(uGlare * glare);
  c += vec3(uGlow * pow(t, 6.0));
  float rim = 1.0 - smoothstep(0.0, 2.0, inside);
  c = mix(c, c * 0.4, uBorder * rim);
  fragColor = vec4(clamp(c, 0.0, 1.0) * a, a);
}
