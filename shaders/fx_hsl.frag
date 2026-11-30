#version 460 core

// Blur my Shell's colour-space effects: the image from RGB into HSL, or
// back, so the effects between two of them work on hue, saturation and
// lightness.

#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uSize;
// 0 RGB to HSL, 1 HSL to RGB.
uniform float uDirection;
uniform sampler2D uTexture;

out vec4 fragColor;

vec4 under(vec2 q) {
  vec2 uv = clamp(q / uSize, 0.5 / uSize, 1.0 - 0.5 / uSize);
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  return texture(uTexture, uv);
}

vec3 toHsl(vec3 c) {
  float hi = max(c.r, max(c.g, c.b));
  float lo = min(c.r, min(c.g, c.b));
  float l = (hi + lo) * 0.5;
  float d = hi - lo;
  if (d < 1e-5) return vec3(0.0, 0.0, l);
  float s = d / (1.0 - abs(2.0 * l - 1.0));
  float h;
  if (hi == c.r) {
    h = mod((c.g - c.b) / d, 6.0);
  } else if (hi == c.g) {
    h = (c.b - c.r) / d + 2.0;
  } else {
    h = (c.r - c.g) / d + 4.0;
  }
  return vec3(h / 6.0, clamp(s, 0.0, 1.0), l);
}

vec3 toRgb(vec3 hsl) {
  vec3 k = mod(vec3(0.0, 8.0, 4.0) + hsl.x * 12.0, 12.0);
  float a = hsl.y * min(hsl.z, 1.0 - hsl.z);
  return hsl.z - a * max(vec3(-1.0), min(min(k - 3.0, 9.0 - k), vec3(1.0)));
}

void main() {
  vec4 c = under(FlutterFragCoord().xy);
  vec3 rgb = c.a > 0.0 ? c.rgb / c.a : vec3(0.0);
  vec3 o = uDirection < 0.5 ? toHsl(rgb) : toRgb(rgb);
  fragColor = vec4(clamp(o, 0.0, 1.0) * c.a, c.a);
}
