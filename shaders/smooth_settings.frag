#version 460 core

#include <flutter/runtime_effect.glsl>
precision highp float;

uniform vec2 uSize;
uniform float uBottom;
uniform float uRamp;
uniform float uRadius;
uniform vec2 uAxis;
uniform vec3 uAdd;
uniform float uGain;
uniform vec4 uFill;
uniform sampler2D uTexture;
out vec4 fragColor;

vec4 under(vec2 p) {
  vec2 uv = clamp(p, vec2(0.5), uSize - 0.5) / uSize;
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  return texture(uTexture, uv);
}

vec4 ring(vec2 p, vec2 v) {
  vec2 w = vec2(-v.y, v.x);
  return under(p + v) + under(p - v) + under(p + w) + under(p - w);
}

void main() {
  vec2 p = FlutterFragCoord().xy;
  if (p.y >= uBottom) {
    fragColor = under(p);
    return;
  }
  float t = clamp((uBottom - p.y) / uRamp, 0.0, 1.0);
  float fade = smoothstep(0.0, 1.0, t);
  // Ease in at the foot so sharp rows soften gradually.
  float radius = uRadius * fade * fade;
  vec4 c;
  if (uAxis == vec2(0.0)) {
    // A small, dense kernel keeps a text stroke from reappearing at
    // each tap of the wider, separable Gaussian.
    float a = min(3.0, radius * 0.30);
    c = (ring(p, a * vec2(0.50, 0.18)) +
         ring(p, a * vec2(0.44, 0.89)) +
         ring(p, a * vec2(1.44, 0.05)) +
         ring(p, a * vec2(1.71, 1.29))) / 16.0;
  } else {
    vec2 stepSize = radius * 0.28 * uAxis;
    c = under(p);
    float weight = 1.0;
    for (int i = 1; i <= 9; i++) {
      float d = float(i) * 0.28;
      float w = exp(-0.5 * d * d);
      vec2 delta = float(i) * stepSize;
      c += (under(p + delta) + under(p - delta)) * w;
      weight += w * 2.0;
    }
    c /= weight;
  }
  // Normalize at the screen edge. A partly transparent result would
  // reveal the original sharp text through the blur.
  vec3 rgb = c.rgb / max(c.a, 0.0001);
  if (uAxis.x == 1.0) {
    // Composite the surface before rounding to the output texture. A
    // fixed sub-level dither breaks up bands without flickering on scroll.
    rgb = mix(rgb, rgb * uGain + uAdd, fade);
    rgb = mix(rgb, uFill.rgb, uFill.a * t);
    float noise = fract(52.982 * fract(dot(floor(p), vec2(0.06711056, 0.00583715))));
    rgb += (noise - 0.5) / 255.0;
  }
  fragColor = vec4(rgb, 1.0);
}
