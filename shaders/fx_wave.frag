#version 460 core

// Blur my Shell's vapor wave: what is under the glass pushed about by a
// few waves laid one over another, its colours spread apart, with a
// grain; flowing, when it is set to, by the time it is given.

#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uSize;
uniform float uFrequency;
// How far the waves push, in pixels.
uniform float uAmplitude;
uniform float uOctaves;
// How far apart red and blue are pushed, in pixels.
uniform float uDispersion;
uniform float uGrain;
uniform float uSaturation;
uniform float uBrightness;
uniform float uZoom;
// Seconds, already at the flow's speed; 0 for a still wave.
uniform float uTime;
// Pixels to a point, so a wave is as wide on any screen.
uniform float uRatio;
uniform sampler2D uTexture;

out vec4 fragColor;

vec4 under(vec2 q) {
  vec2 uv = clamp(q / uSize, 0.5 / uSize, 1.0 - 0.5 / uSize);
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  return texture(uTexture, uv);
}

float hash(vec2 p) {
  vec3 q = fract(vec3(p.xyx) * 0.1031);
  q += dot(q, q.yzx + 33.33);
  return fract((q.x + q.y) * q.z);
}

vec2 push(vec2 p) {
  vec2 o = vec2(0.0);
  float k = uFrequency * 0.0015 / uRatio;
  float a = 1.0;
  for (int i = 0; i < 6; i++) {
    if (float(i) >= uOctaves) break;
    float t = uTime * (1.0 + float(i) * 0.37);
    o += a * vec2(sin(p.y * k + t + float(i) * 1.7),
                  cos(p.x * k * 1.13 - t * 0.8 + float(i) * 2.3));
    k *= 2.03;
    a *= 0.5;
  }
  return o * uAmplitude;
}

void main() {
  vec2 p = FlutterFragCoord().xy;
  vec2 centre = uSize * 0.5;
  vec2 q = centre + (p - centre) / max(uZoom, 0.01);
  vec2 o = push(q);
  vec2 spread = normalize(o + 1e-6) * uDispersion * 0.2;
  vec4 c = under(q + o);
  vec3 rgb = vec3(under(q + o - spread).r, c.g, under(q + o + spread).b);
  float l = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
  rgb = mix(vec3(l), rgb, uSaturation) * uBrightness;
  rgb += (hash(floor(p)) - 0.5) * uGrain * 0.004;
  fragColor = vec4(clamp(rgb, 0.0, 1.0) * c.a, c.a);
}
