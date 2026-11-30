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

vec3 seen(vec2 q) {
  if (uBlur < 0.5) return under(q).rgb;
  // Twelve taps on two rings: light, and enough for a glass's haze.
  vec3 sum = under(q).rgb;
  for (int i = 0; i < 12; i++) {
    float a = float(i) * 0.5236;
    float r = uBlur * (i < 6 ? 0.5 : 1.0);
    sum += under(q + vec2(cos(a), sin(a)) * r).rgb;
  }
  return sum / 13.0;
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
  // The way out of the glass from here, which is the way the bezel slopes.
  vec2 e = vec2(1.0, 0.0);
  vec2 n = normalize(vec2(box(local + e.xy, half_, r) - box(local - e.xy, half_, r),
                          box(local + e.yx, half_, r) - box(local - e.yx, half_, r)) + 1e-6);
  float inside = -d;
  float t = clamp(1.0 - inside / max(uBezel, 1.0), 0.0, 1.0);
  float bend = pow(t, uThickness) * uStrength * uBezel;
  vec2 q = centre + local / max(uZoom, 0.01) - n * bend;
  vec3 c;
  if (uDispersion > 0.0) {
    vec2 spread = n * bend * uDispersion * 0.5;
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
