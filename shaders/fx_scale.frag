#version 460 core

// Blur my Shell's pixelize, downscale and upscale: the image read at a
// coarser grain, each cell one colour made of what is under it.

#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uSize;
// 0 pixelize: cells of uFactor pixels where they are. 1 downscale: the
// image made uFactor times smaller, in the top-left corner. 2 upscale:
// the top-left corner made uFactor times larger.
uniform float uMode;
uniform float uFactor;
// How a cell is made of what is under it: 0 the mean of it (boxcar), 1
// weighted to its middle (triangular), 2 its middle alone (Dirac).
uniform float uSampling;
uniform sampler2D uTexture;

out vec4 fragColor;

vec4 under(vec2 q) {
  vec2 uv = clamp(q / uSize, 0.5 / uSize, 1.0 - 0.5 / uSize);
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  return texture(uTexture, uv);
}

// At most this many taps a side, however large the cell.
const int TAPS = 6;

// The colour of the cell from `corner`, `size` pixels a side.
vec4 cell(vec2 corner, float size) {
  if (uSampling > 1.5 || size <= 1.0) return under(corner + size * 0.5);
  vec4 sum = vec4(0.0);
  float total = 0.0;
  for (int i = 0; i < TAPS; i++) {
    for (int j = 0; j < TAPS; j++) {
      vec2 t = (vec2(float(i), float(j)) + 0.5) / float(TAPS);
      vec2 tent = 1.0 - abs(2.0 * t - 1.0);
      float w = uSampling > 0.5 ? tent.x * tent.y : 1.0;
      sum += under(corner + t * size) * w;
      total += w;
    }
  }
  return sum / total;
}

void main() {
  vec2 p = FlutterFragCoord().xy;
  float f = max(uFactor, 1.0);
  if (uMode < 0.5) {
    fragColor = cell(floor(p / f) * f, f);
  } else if (uMode < 1.5) {
    fragColor = cell(floor(p) * f, f);
  } else {
    fragColor = under((floor(p / f) + 0.5));
  }
}
