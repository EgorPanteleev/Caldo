#version 460 core

// A blur up and down only, none at the top of the strip, growing row by
// row to its most at the foot: the ground under the tab bar. One pass, for
// a small blur, where blurring one way can't be told from blurring both;
// a second pass across never showed (on Impeller it read the screen as it
// was, not this pass's output).

#include <flutter/runtime_effect.glsl>

precision highp float;

// Set by the engine: the size of what is under the strip, and it. The
// texture is the screen's, not the strip's, and so are the coordinates.
uniform vec2 uSize;
// The blur's sigma at the foot, in pixels.
uniform float uMost;
// The strip's top and foot on the screen, in pixels.
uniform float uTop;
uniform float uFoot;
uniform sampler2D uTexture;

out vec4 fragColor;

// What is under the strip at a point on the screen. OpenGL ES hands the
// texture over upside down.
vec4 under(vec2 q) {
  vec2 uv = clamp(q / uSize, 0.5 / uSize, 1.0 - 0.5 / uSize);
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  return texture(uTexture, uv);
}

const int TAPS = 12;

void main() {
  vec2 p = FlutterFragCoord().xy;
  float t = clamp((p.y - uTop) / (uFoot - uTop), 0.0, 1.0);
  // Eased in, so the start of it can't be told.
  float sigma = uMost * t * t;
  if (sigma < 0.25) {
    fragColor = under(p);
    return;
  }
  // Taps spread over three sigmas either side, paired about the middle.
  // Spaced in sigmas, their weights are the same at every blur: worked
  // out as each the last times a ratio that shrinks by a constant
  // (Turkowski's incremental Gaussian), from constants the compiler folds,
  // where there was an exp for each of twenty-five taps at every pixel.
  float spacing = 3.0 * sigma / float(TAPS);
  const float K = 9.0 / float(TAPS * TAPS);
  vec3 g = vec3(1.0, exp(-0.5 * K), exp(-K));
  vec4 sum = under(p);
  float total = 1.0;
  for (int i = 1; i <= TAPS; i++) {
    g.xy *= g.yz;
    float y = float(i) * spacing;
    sum += (under(p + vec2(0.0, y)) + under(p - vec2(0.0, y))) * g.x;
    total += 2.0 * g.x;
  }
  fragColor = sum / total;
}
