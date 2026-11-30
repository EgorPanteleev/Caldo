#version 460 core

// Blur my Shell's noise: each pixel made lighter or darker by a random
// amount, fixed to the screen's pixels so what passes under the glass
// moves under it rather than with it. Added to the colour rather than
// mixed with a grey, so it speckles a dark ground as it does a light one
// and leaves its hue alone.

#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uSize;
// How far each pixel strays from its own colour: 0 none, 1 the most.
uniform float uNoise;
// Where the speckles sit: 1 as much lighter as darker, keeping the
// surface's brightness; towards 0 only darker, towards 2 only lighter.
uniform float uLightness;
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
  vec3 base = c.a > 0.0 ? c.rgb / c.a : vec3(0.0);
  // Each pixel's stray, from the darkest to the lightest the lightness
  // allows: -1 to 1 at 1, -1 to 0 at 0, 0 to 1 at 2.
  float r = hash(floor(p));
  float s = mix(clamp(uLightness - 2.0, -1.0, 0.0), clamp(uLightness, 0.0, 1.0), r);
  vec3 o = clamp(base + s * uNoise * 0.2, 0.0, 1.0);
  fragColor = vec4(o * c.a, c.a);
}
