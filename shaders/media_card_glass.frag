#version 460 core
#include <flutter/runtime_effect.glsl>

uniform vec2 u_size;
uniform float u_pixelRatio;
uniform float u_radius;
uniform sampler2D u_artwork;
out vec4 frag_color;

void main() {
  vec2 position = FlutterFragCoord().xy;
  vec2 halfSize = u_size * 0.5;
  vec2 local = position - halfSize;
  float radius = min(u_radius * u_pixelRatio, min(halfSize.x, halfSize.y));
  vec2 corner = abs(local) - (halfSize - radius);
  vec2 outward = max(corner, 0.0);
  float distance = length(outward) + min(max(corner.x, corner.y), 0.0) - radius;

  // A convex rim displaces pixels towards the centre of the artwork.
  float bend = 1.0 - smoothstep(0.0, 9.0 * u_pixelRatio, -distance);
  vec2 normal = sign(local) * (dot(outward, outward) > 0.0 ? normalize(outward) : (corner.x > corner.y ? vec2(1.0, 0.0) : vec2(0.0, 1.0)));
  vec2 uv = (position - normal * bend * bend * 6.0 * u_pixelRatio) / u_size;
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  frag_color = texture(u_artwork, clamp(uv, 0.0, 1.0));
}
