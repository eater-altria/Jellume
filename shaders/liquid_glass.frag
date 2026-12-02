#version 460 core
#include <flutter/runtime_effect.glsl>
uniform vec2 u_size;
uniform float u_radius;
uniform float u_pixelRatio;
uniform float u_controls;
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
  frag_color = center;
  bool controls = u_controls > 0.5;
  float bevel = (controls ? 12.0 : 28.0) * u_pixelRatio;
  float highlight = 0.0;
  if (distance >= -bevel) {
    vec2 normal = normalize(vec2(
      roundedBox(local + vec2(0.5, 0), halfSize, radius) - roundedBox(local - vec2(0.5, 0), halfSize, radius),
      roundedBox(local + vec2(0, 0.5), halfSize, radius) - roundedBox(local - vec2(0, 0.5), halfSize, radius)) + vec2(0.00001));
    float edge = 1.0 - smoothstep(0.0, bevel, -distance);
    float bend = controls ? -10.0 * sin(edge * 2.5) : 9.0 * edge * edge;
    vec2 shift = normal * bend * u_pixelRatio / u_size;
#ifdef IMPELLER_TARGET_OPENGLES
    shift.y = -shift.y;
#endif
    vec4 r = texture(u_input, clamp(uv + shift, 0.001, 0.999));
    vec4 g = texture(u_input, clamp(uv + shift * 0.9, 0.001, 0.999));
    vec4 b = texture(u_input, clamp(uv + shift * 0.8, 0.001, 0.999));
    vec3 rgb = vec3(r.r, g.g, b.b) / max(vec3(r.a, g.a, b.a), vec3(0.00001));
    frag_color = vec4(rgb * center.a, center.a);
    float facing = dot(normal, vec2(-0.6, -0.8));
    highlight = pow(edge, 4.0) * (0.06 + 0.28 * facing * facing);
  }
  if (controls) {
    // Preserve detail on dark frames and compress highlights behind the controls.
    vec3 rgb = frag_color.rgb / max(frag_color.a, 0.00001);
    float luma = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
    rgb /= 1.0 + 1.5 * luma;
    frag_color.rgb = mix(rgb, vec3(1.0), highlight) * frag_color.a;
  }
}
