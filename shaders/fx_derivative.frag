#version 460 core

// Blur my Shell's derivative: how fast the image changes, which is light
// along its edges and dark where it is flat.

#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uSize;
// 0 a one-step difference, 1 a two-step one, 2 the laplacian.
uniform float uOperation;
uniform sampler2D uTexture;

out vec4 fragColor;

vec4 under(vec2 q) {
  vec2 uv = clamp(q / uSize, 0.5 / uSize, 1.0 - 0.5 / uSize);
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  return texture(uTexture, uv);
}

void main() {
  vec2 p = FlutterFragCoord().xy;
  vec4 c = under(p);
  vec2 x = vec2(1.0, 0.0), y = vec2(0.0, 1.0);
  vec3 d;
  if (uOperation < 0.5) {
    d = abs(under(p + x).rgb - c.rgb) + abs(under(p + y).rgb - c.rgb);
  } else if (uOperation < 1.5) {
    d = 0.5 * (abs(under(p + x).rgb - under(p - x).rgb) +
               abs(under(p + y).rgb - under(p - y).rgb));
  } else {
    d = abs(4.0 * c.rgb - under(p + x).rgb - under(p - x).rgb -
            under(p + y).rgb - under(p - y).rgb);
  }
  fragColor = vec4(min(d, vec3(1.0)) * c.a, c.a);
}
