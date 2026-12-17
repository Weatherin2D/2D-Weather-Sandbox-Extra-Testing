#version 300 es
precision highp float;

in vec2 position_out;
in vec2 mass_out;
in float density_out;

out vec4 fragmentColor;

#define WATER 0
#define ICE   1

void main()
{
  if (mass_out[WATER] < 0.)
    discard;

  // Soft circular / snowflake sprites (MeteoLab-style), not hard square points.
  vec2 c = gl_PointCoord * 2.0 - 1.0;
  float r = length(c);
  float opacity = (mass_out[WATER] + mass_out[ICE]) * 0.10;

  if (mass_out[ICE] > 0.) {
    if (mass_out[WATER] == 0.) {
      // Snow / graupel: soft disk with faint arms.
      float arms = pow(abs(cos(3.0 * atan(c.y, c.x))), 8.0);
      float snow = clamp(smoothstep(1.0, 0.28, r) * arms + smoothstep(0.45, 0.08, r), 0.0, 1.0);
      if (snow < 0.05)
        discard;
      opacity *= snow * 0.95;
      if (density_out < 1.0)
        fragmentColor = vec4(0.97, 0.98, 1.0, opacity);
      else
        fragmentColor = vec4(1.0, 1.0, 0.55, opacity); // hail
    } else {
      // Melting: soft cyan disk.
      float disk = smoothstep(1.0, 0.35, r);
      if (disk < 0.05)
        discard;
      fragmentColor = vec4(0.55, 0.95, 1.0, opacity * disk);
    }
  } else {
    // Rain: soft elongated drop.
    float rain = smoothstep(1.0, 0.45, length(vec2(c.x * 3.2, c.y)));
    if (rain < 0.05)
      discard;
    fragmentColor = vec4(0.45, 0.64, 0.92, opacity * rain * 0.9);
  }
}
