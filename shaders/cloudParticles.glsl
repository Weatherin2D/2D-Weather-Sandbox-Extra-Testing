// Volumetric cloud shading. The sim moisture is the volume: a smooth density
// field with a lighting normal, sun self-shadow, and a silver edge. No
// sprites, no basemap, no spinning texture.
//
// Requires: waterTex, texelSize, resolution, visualQuality, view, sunAngle,
//           sunAzimuth, cloudShadowStrength, CLOUD / PRECIPITATION.

// Air moisture only. Land reuses the CLOUD channel for sustained moisture and
// the ocean reuses it for salinity, so a wall cell must not read as cloud.
// X is wrapped (fract) so horizon-warp samples follow the repeating domain
// instead of clamping onto one edge column and smearing it across the view.
void cloudSample(vec2 uv, out float cloud, out float precip)
{
  cloud = 0.0;
  precip = 0.0;
  if (uv.y <= 0.0 || uv.y >= 1.0)
    return;
  vec2 u = vec2(fract(uv.x), clamp(uv.y, 0.001, 0.999));
  if (texture(wallTex, u)[DISTANCE] == 0)
    return;
  vec4 t = texture(waterTex, u);
  cloud = max(t[CLOUD], 0.0);
  precip = max(t[PRECIPITATION], 0.0);
}

vec3 cloudSunDirection()
{
  float side = sin(sunAngle) * sin(sunAzimuth);
  float up = max(cos(sunAngle), -0.2);
  return normalize(vec3(side, up, 0.62));
}

struct CloudParticleShading {
  float visualWeight;
  float opacity;
  float precipSoft;
  vec3 albedo;
  float particleCover;
  float billow;
};

CloudParticleShading shadeParticleCloud(
  float cloudwater,
  float precip,
  float lit,
  float dayMask,
  vec2 cloudUV,
  vec2 worldPos,
  float densScale,
  float soft,
  vec3 brightTint,
  vec3 darkTint,
  vec2 windVel)
{
  CloudParticleShading outShade;
  outShade.particleCover = 0.0;
  outShade.billow = 0.5;
  outShade.visualWeight = 0.0;
  outShade.opacity = 0.0;
  outShade.albedo = brightTint;
  outShade.precipSoft = 0.0;

  float ds = max(densScale, 0.01);
  float zoom = clamp(view[2] / max(resolution.x, 1.0), 0.0, 1.0);
  // Wider samples when zoomed in, so the edge stays soft instead of a cell step.
  float radPx = mix(2.2, 4.0, smoothstep(0.0015, 0.02, zoom));
  vec2 rad = texelSize * radPx;

  float dens = max(cloudwater, 0.0);
  float prec = max(precip, 0.0);
  // Surface cells pack climate moisture / salinity in the CLOUD channel.
  if (cloudUV.y <= 0.0 || cloudUV.y >= 1.0
      || texture(wallTex, vec2(fract(cloudUV.x), clamp(cloudUV.y, 0.001, 0.999)))[DISTANCE] == 0) {
    dens = 0.0;
    prec = 0.0;
  }

  float dL = 0.0;
  float dR = 0.0;
  float dD = 0.0;
  float dU = 0.0;
  float pL = 0.0;
  float pR = 0.0;
  float pD = 0.0;
  float pU = 0.0;

  // Empty sky: one cheap cross. Skip the lighting taps when nothing is near.
  if (dens < 0.003 && prec < 0.006) {
    cloudSample(cloudUV - vec2(rad.x, 0.0), dL, pL);
    cloudSample(cloudUV + vec2(rad.x, 0.0), dR, pR);
    cloudSample(cloudUV - vec2(0.0, rad.y), dD, pD);
    cloudSample(cloudUV + vec2(0.0, rad.y), dU, pU);
    if (max(max(dL, dR), max(dD, dU)) < 0.003 && max(max(pL, pR), max(pD, pU)) < 0.006)
      return outShade;
  } else {
    cloudSample(cloudUV - vec2(rad.x, 0.0), dL, pL);
    cloudSample(cloudUV + vec2(rad.x, 0.0), dR, pR);
    cloudSample(cloudUV - vec2(0.0, rad.y), dD, pD);
    cloudSample(cloudUV + vec2(0.0, rad.y), dU, pU);
  }

  // Average with the cross so the silhouette feathers over a few cells.
  float blurD = (dens * 2.0 + dL + dR + dD + dU) / 6.0;
  float body = max(dens, blurD);
  float blurP = (prec * 2.0 + pL + pR + pD + pU) / 6.0;
  float bodyP = max(prec, blurP);

  float absorb = mix(16.0, 30.0, clamp((soft - 0.5) / 1.5, 0.0, 1.0));
  float alpha = 1.0 - exp(-body * absorb * ds);
  alpha *= smoothstep(0.001, 0.035, body);
  alpha = clamp(alpha, 0.0, 1.0);

  float precipA = 1.0 - exp(-bodyP * 14.0 * ds);
  precipA *= smoothstep(0.004, 0.07, bodyP) * (1.0 - smoothstep(0.2, 0.6, alpha));
  precipA = clamp(precipA, 0.0, 1.0);

  if (alpha < 0.004 && precipA < 0.004)
    return outShade;

  // Top of the mass (less cloud above) vs base (cloud stacked overhead).
  float column = dens + dU + dD;
  float topness = column > 1e-4 ? clamp((dens + dD * 0.35 - dU) / column, 0.0, 1.0) : 0.5;
  float thickness = smoothstep(0.015, 0.20, body);

  vec2 grad = vec2(dL - dR, dD - dU);
  float edgeAmt = smoothstep(0.003, 0.07, length(grad));
  vec3 N = normalize(vec3(grad * mix(0.6, 3.4, edgeAmt), mix(1.2, 0.40, edgeAmt)));

  vec3 L = cloudSunDirection();
  float sunI = smoothstep(0.04, 0.50, lit) * clamp(dayMask, 0.0, 1.0);
  float wrapL = clamp(dot(N, L) * 0.6 + 0.4, 0.0, 1.0);

  // Shadow from cloud toward the sun, plus whatever is already stacked above.
  float tau = dU * 4.0;
  if (body > 0.008) {
    vec2 sunStep = normalize(L.xy + vec2(1e-4, 0.55)) * rad * 1.6;
    float s1 = 0.0;
    float s2 = 0.0;
    float ign = 0.0;
    cloudSample(cloudUV + sunStep, s1, ign);
    cloudSample(cloudUV + sunStep * 2.2, s2, ign);
    tau += s1 * 0.7 + s2 * 0.45;
  }
  tau *= mix(0.45, 1.15, clamp(cloudShadowStrength, 0.0, 1.0));
  float trans = exp(-tau);

  // Lit crown, shadowed belly, dark core. Ambient stays low so the depth reads.
  float crown = topness * trans;
  float direct = wrapL * crown * sunI;
  float ambient = mix(0.07, 0.20, sunI) * mix(0.55, 1.0, topness);
  float lightAmt = clamp(direct + ambient, 0.0, 1.0);

  vec2 nxy = N.xy;
  float nlen = length(nxy);
  float facing = nlen > 1e-3 ? clamp(dot(nxy / nlen, normalize(L.xy + vec2(1e-4, 0.45))), 0.0, 1.0) : 0.0;
  float fringe = (1.0 - smoothstep(0.08, 0.45, alpha)) * alpha;
  float rim = fringe * facing * trans * sunI;

  vec3 topCol = brightTint * vec3(1.0, 0.995, 0.98);
  vec3 baseCol = mix(vec3(0.34, 0.39, 0.46), darkTint, 0.22);
  vec3 albedo = mix(baseCol, topCol, lightAmt);
  // Optical depth: thick interior is darker than the sunlit skin.
  albedo = mix(albedo, baseCol * 0.78, thickness * (1.0 - crown) * 0.72);
  albedo = mix(albedo, topCol, rim * 0.7);

  outShade.particleCover = alpha;
  outShade.precipSoft = precipA;
  outShade.billow = alpha;
  outShade.opacity = clamp(max(alpha, precipA * 0.55), 0.0, 1.0);
  outShade.visualWeight = max(body * 10.0 * ds, 0.0);
  outShade.albedo = clamp(albedo, 0.0, 1.0);
  return outShade;
}
