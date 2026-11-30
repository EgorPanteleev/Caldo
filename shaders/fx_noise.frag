#version 460 core

// Blur my Shell's noise: a random grain, fixed to the screen's pixels so
// what passes under the glass moves under it rather than with it.

#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uSize;
// How much of each pixel is grain.
uniform float uAmount;
// How light the grain is: from black at 0 to twice as light at 2.
uniform float uLightness;
// How many pixels one grain takes across.
uniform float uGrain;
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

void main() {
  vec2 p = FlutterFragCoord().xy;
  vec4 c = under(p);
  float n = hash(floor(p / max(uGrain, 1.0)));
  vec3 grain = vec3(n * uLightness) * c.a;
  fragColor = vec4(mix(c.rgb, min(grain, vec3(c.a)), uAmount), c.a);
}
