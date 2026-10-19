#version 460 core
#include <flutter/runtime_effect.glsl>
uniform vec2 u_size;
uniform float u_radius;
uniform sampler2D u_input;
out vec4 frag_color;

float roundedBox(vec2 p, vec2 b, float r) {
  vec2 q = abs(p) - b + r;
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}
void main() {
  vec2 p = FlutterFragCoord().xy;
  vec2 halfSize = u_size * 0.5;
  float radius = min(u_radius, min(halfSize.x, halfSize.y));
  vec2 local = p - halfSize;
  float distance = roundedBox(local, halfSize, radius);
  vec2 uv = p / u_size;
  #ifdef IMPELLER_TARGET_OPENGLES
    uv.y = 1.0 - uv.y;
  #endif
  vec4 center = texture(u_input, clamp(uv, 0.001, 0.999));
  if (distance < -28.0) {
    frag_color = center;
    return;
  }
  vec2 normal = normalize(vec2(
    roundedBox(local + vec2(0.5, 0), halfSize, radius) - roundedBox(local - vec2(0.5, 0), halfSize, radius),
    roundedBox(local + vec2(0, 0.5), halfSize, radius) - roundedBox(local - vec2(0, 0.5), halfSize, radius)) + vec2(0.00001));
  float edge = pow(1.0 - smoothstep(0.0, 28.0, -distance), 2.0);
  vec2 shift = normal * edge * 9.0 / u_size;
  #ifdef IMPELLER_TARGET_OPENGLES
    shift.y = -shift.y;
  #endif
  vec3 rgb = vec3(texture(u_input, clamp(uv + shift, 0.001, 0.999)).r,
    texture(u_input, clamp(uv + shift * 0.9, 0.001, 0.999)).g,
    texture(u_input, clamp(uv + shift * 0.8, 0.001, 0.999)).b);
  frag_color = vec4(rgb, center.a);
}
