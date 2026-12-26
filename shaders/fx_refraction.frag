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
// Disjoint chat controls can share the same frost and lens pass.
uniform vec4 uSecond;
uniform vec4 uThird;
uniform vec4 uFourth;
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

// Mean of the bezel's falloff over the part of the pixel inside the lens.
float profile(vec2 t, float power, float scale) {
  float integral = power + 1.0;
  return (pow(t.x, integral) - pow(t.y, integral)) * scale / integral;
}

// Integral of the outline's smoothstep from the edge to a depth in pixels.
float outlineArea(float depth) {
  float x = min(depth * 0.5, 1.0);
  return x * (2.0 - x * x * (2.0 - x));
}

bool covers(vec4 rect, vec2 p) {
  return rect.z > 0.0 && all(greaterThanEqual(p, rect.xy - 0.75)) &&
      all(lessThanEqual(p, rect.xy + rect.zw + 0.75));
}

void main() {
  vec2 p = FlutterFragCoord().xy;
  vec4 rect = uRect;
  if (uSecond.z > 0.0) {
    if (covers(uSecond, p)) rect = uSecond;
    else if (covers(uThird, p)) rect = uThird;
    else if (covers(uFourth, p)) rect = uFourth;
  }
  vec2 half_ = rect.zw * 0.5;
  vec2 centre = rect.xy + half_;
  float r = min(uRadius, min(half_.x, half_.y));
  vec2 local = p - centre;
  float inside = -box(local, half_, r);
  const float pixelReach = 0.707107;
  if (inside <= -pixelReach) {
    fragColor = under(p);
    return;
  }
  // The slope must reach zero before opposite sides of a pill or disc meet.
  float bezel = min(uBezel, min(half_.x, half_.y));
  vec2 q = centre + local / max(uZoom, 0.01);
  vec4 below = under(p);
  // Past the bezel and outline, the glass needs no per-channel samples.
  if (inside >= max(bezel, 2.0) + pixelReach) {
    vec3 c = uZoom == 1.0 ? below.rgb : under(q).rgb;
    c = mix(c, uTintColour.rgb, uTint * uTintColour.a);
    fragColor = vec4(clamp(c, 0.0, 1.0) * below.a, below.a);
    return;
  }
  vec2 n = outward(local, half_, r);
  // Project a physical pixel onto the normal and filter the narrow rim
  // across that span so its brightness changes smoothly around curves.
  float span = abs(n.x) + abs(n.y);
  float far = inside + span * 0.5;
  if (far <= 0.0) {
    fragColor = below;
    return;
  }
  float near = max(far - span, 0.0);
  float width = far - near;
  vec2 t = clamp(1.0 - vec2(near, far) / bezel, 0.0, 1.0);
  float scale = bezel / width;
  float bend = profile(t, uThickness, scale) * uStrength * bezel;
  q -= n * bend;
  vec3 c = under(q).rgb;
  vec2 spread = n * bend * uDispersion * 0.5;
  if (dot(spread, spread) > 0.0625) {
    // Ease dispersion in so it does not leave a line.
    float separation = smoothstep(0.25, 0.75, length(spread));
    c.rb = mix(c.rb, vec2(under(q - spread).r, under(q + spread).b), separation);
  }
  c = mix(c, uTintColour.rgb, uTint * uTintColour.a);
  c *= 1.0 - uShadow * profile(t, 2.0, scale) * 0.6;
  float light = max(dot(n, uLight), 0.0);
  float glare = light * light * light * profile(t, 3.0, scale);
  c += vec3(uGlare * glare);
  c += vec3(uGlow * profile(t, 6.0, scale));
  float rim = (outlineArea(far) - outlineArea(near)) / width;
  c = mix(c, c * 0.4, uBorder * rim);
  fragColor = mix(
      below, vec4(clamp(c, 0.0, 1.0) * below.a, below.a), width / span);
}
