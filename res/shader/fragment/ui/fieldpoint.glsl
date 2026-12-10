/* Circular soft point for batched minor-entity fields. */
#include fragment

layout(location = 0) out vec4 fragColor;
flat in vec4 color;

void main() {
  vec2 p = uv * 2.0 - vec2(1.0);
  float r = length(p);
  float core = exp(-20.0 * r * r);
  float halo = 0.18 * exp(-4.0 * r * r);
  float edge = 1.0 - smoothstep(0.72, 1.0, r);
  float alpha = (core + halo) * edge * color.a;
  vec3 rgb = color.rgb * 1.35;
  vec4 outCol = vec4(rgb * alpha, alpha);
  if (isnan(outCol.r) || isnan(outCol.g) || isnan(outCol.b) || isnan(outCol.a)) {
    outCol = vec4(0.0);
  }
  fragColor = max(vec4(0.0), outCol);
}
