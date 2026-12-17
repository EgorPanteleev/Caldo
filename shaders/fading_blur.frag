#version 460 core

// A light blur that varies with height. A two-dimensional tent avoids
// leaving horizontal edges sharp or smearing text along one axis.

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

void main() {
  vec2 p = FlutterFragCoord().xy;
  float span = uFoot - uTop;
  float t = abs(span) < 0.5 ? 1.0 : clamp((p.y - uTop) / span, 0.0, 1.0);
  // Eased in, so the start of it can't be told.
  float sigma = uMost * t * t;
  if (sigma < 0.25) {
    fragColor = under(p);
    return;
  }
  // Rotated off the pixel axes, with spacing chosen to give variance
  // sigma squared in both directions.
  vec2 x = vec2(1.3066, 0.5412) * sigma;
  vec2 y = vec2(-x.y, x.x);
  vec4 axes = under(p + x) + under(p - x) + under(p + y) + under(p - y);
  vec4 corners = under(p + x + y) + under(p + x - y) +
                 under(p - x + y) + under(p - x - y);
  fragColor = under(p) * 0.25 + axes * 0.125 + corners * 0.0625;
}
