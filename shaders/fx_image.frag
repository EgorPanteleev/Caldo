#version 460 core

// Blur my Shell's image: a picture blended into what is under the glass,
// in one of the blend modes the colour effect has.

#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uSize;
uniform vec2 uImageSize;
// How much of the blend is taken.
uniform float uMix;
// Which blend, in Blur my Shell's order (`blendModes` in effects.dart).
uniform float uBlend;
// 0 tiled at its own size, 1 stretched over the screen, 2 as wide as the
// screen, tiled downwards.
uniform float uFit;
uniform float uOpacity;
uniform sampler2D uTexture;
uniform sampler2D uImage;

out vec4 fragColor;

vec4 under(vec2 q) {
  vec2 uv = clamp(q / uSize, 0.5 / uSize, 1.0 - 0.5 / uSize);
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  return texture(uTexture, uv);
}

float lum(vec3 c) { return dot(c, vec3(0.3, 0.59, 0.11)); }

vec3 clipColour(vec3 c) {
  float l = lum(c);
  float n = min(c.r, min(c.g, c.b));
  float x = max(c.r, max(c.g, c.b));
  if (n < 0.0) c = l + (c - l) * l / (l - n);
  if (x > 1.0) c = l + (c - l) * (1.0 - l) / (x - l);
  return c;
}

vec3 setLum(vec3 c, float l) { return clipColour(c + (l - lum(c))); }

float sat(vec3 c) {
  return max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b));
}

vec3 setSat(vec3 c, float s) {
  float lo = min(c.r, min(c.g, c.b));
  float hi = max(c.r, max(c.g, c.b));
  return hi > lo ? (c - lo) * s / (hi - lo) : vec3(0.0);
}

vec3 softLight(vec3 b, vec3 s) {
  vec3 d = mix(((16.0 * b - 12.0) * b + 4.0) * b, sqrt(b), step(0.25, b));
  return mix(b - (1.0 - 2.0 * s) * b * (1.0 - b),
             b + (2.0 * s - 1.0) * (d - b), step(0.5, s));
}

vec3 hardLight(vec3 b, vec3 s) {
  return mix(b * 2.0 * s, 1.0 - (1.0 - b) * (1.0 - (2.0 * s - 1.0)),
             step(0.5, s));
}

// b is what is under, s the picture; both straight, not premultiplied.
vec3 blend(vec3 b, vec3 s) {
  int m = int(uBlend + 0.5);
  if (m == 1) return b * s;
  if (m == 2) return b + s - b * s;
  if (m == 3) return hardLight(s, b);
  if (m == 4) return min(b, s);
  if (m == 5) return max(b, s);
  if (m == 6) return max(b + s - 1.0, 0.0);
  if (m == 7) return min(b + s, 1.0);
  if (m == 8) return mix(min(vec3(1.0), b / max(1.0 - s, 1e-5)), vec3(1.0),
                         step(1.0, s));
  if (m == 9) return mix(1.0 - min(vec3(1.0), (1.0 - b) / max(s, 1e-5)),
                         vec3(0.0), step(s, vec3(0.0)));
  if (m == 10) return hardLight(b, s);
  if (m == 11) return softLight(b, s);
  if (m == 12) return abs(b - s);
  if (m == 13) return b + s - 2.0 * b * s;
  if (m == 14) return setLum(setSat(s, sat(b)), lum(b));
  if (m == 15) return setLum(setSat(b, sat(s)), lum(b));
  if (m == 16) return setLum(s, lum(b));
  if (m == 17) return setLum(b, lum(s));
  return s;
}

void main() {
  vec2 p = FlutterFragCoord().xy;
  vec4 c = under(p);
  vec2 uv;
  if (uFit < 0.5) {
    uv = fract(p / uImageSize);
  } else if (uFit < 1.5) {
    uv = p / uSize;
  } else {
    float scale = uSize.x / uImageSize.x;
    uv = vec2(p.x / uSize.x, fract(p.y / (uImageSize.y * scale)));
  }
  vec4 i = texture(uImage, uv);
  vec3 base = c.a > 0.0 ? c.rgb / c.a : vec3(0.0);
  vec3 pic = i.a > 0.0 ? i.rgb / i.a : vec3(0.0);
  vec3 o = mix(base, clamp(blend(base, pic), 0.0, 1.0), uMix * uOpacity * i.a);
  fragColor = vec4(o * c.a, c.a);
}
