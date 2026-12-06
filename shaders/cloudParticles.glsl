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
  float zoomNorm = clamp(view[2] / max(resolution.x, 1.0), 0.0, 0.05);
  // Close views need several cells of feather or the cell step shows.
  // Far views stay tighter so a small cloud is not blurred away.
  float radPx = mix(4.5, 9.0, smoothstep(0.002, 0.02, zoomNorm));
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

  // Blur is the silhouette. The center density keeps the core opaque.
  float blurD = (dens + dL + dR + dD + dU) / 5.0;
  float blurP = (prec + pL + pR + pD + pU) / 5.0;

  float absorb = mix(16.0, 30.0, clamp((soft - 0.5) / 1.5, 0.0, 1.0));
  float coreA = (1.0 - exp(-dens * absorb * ds)) * smoothstep(0.004, 0.08, dens);
  float edgeA = (1.0 - exp(-blurD * absorb * 0.65 * ds)) * smoothstep(0.0008, 0.045, blurD);
  // The visible edge is the blur. The raw cell only fills the interior.
  float alpha = clamp(max(coreA * 0.85, edgeA), 0.0, 1.0);

  float precipA = 1.0 - exp(-max(prec, blurP) * 12.0 * ds);
  precipA *= smoothstep(0.004, 0.08, max(prec, blurP)) * (1.0 - smoothstep(0.22, 0.62, alpha));
  precipA = clamp(precipA, 0.0, 1.0);

  if (alpha < 0.004 && precipA < 0.004)
    return outShade;

  // A second sample higher up so "cloud above" falls off over several cells,
  // not in one step at the top of the mass.
  float dUFar = 0.0;
  float pIgnore = 0.0;
  cloudSample(cloudUV + vec2(0.0, rad.y * 2.6), dUFar, pIgnore);
  float above = dU * 0.5 + dUFar * 0.5;
  // How much cloud sits overhead. A long ramp, so the lit top is a gradient.
  float overhead = smoothstep(0.0, 0.22, above);
  float topness = 1.0 - overhead;
  float thickness = smoothstep(0.03, 0.35, max(dens, blurD));

  vec2 grad = vec2(dL - dR, dD - dU);
  float edgeAmt = smoothstep(0.003, 0.07, length(grad));
  vec3 N = normalize(vec3(grad * mix(0.6, 3.4, edgeAmt), mix(1.2, 0.40, edgeAmt)));

  vec3 L = cloudSunDirection();
  float sunI = smoothstep(0.04, 0.50, lit) * clamp(dayMask, 0.0, 1.0);
  float wrapL = clamp(dot(N, L) * 0.6 + 0.4, 0.0, 1.0);

  // Five steps toward the sun. Beer darkens anything with cloud in the way.
  float tau = 0.0;
  if (max(dens, blurD) > 0.006) {
    vec2 sunStep = normalize(L.xy + vec2(1e-4, 0.55)) * rad * 1.25;
    for (int i = 1; i <= 5; i++) {
      float s = 0.0;
      float ign = 0.0;
      cloudSample(cloudUV + sunStep * float(i), s, ign);
      tau += s * (1.15 - float(i) * 0.12);
    }
  }
  tau *= mix(0.5, 1.35, clamp(cloudShadowStrength, 0.0, 1.0));
  // The thin crown is the lit skin. The march was stepping through the
  // body and turning those pixels black.
  float interior = smoothstep(0.18, 0.62, alpha);
  interior *= 1.0 - smoothstep(0.45, 0.92, topness) * 0.9;
  tau *= interior;
  float trans = exp(-tau);

  // Soft light down the column. No rim along the density contour — that
  // was the hard white band and the jagged inner streaks.
  float crown = smoothstep(0.15, 0.85, topness) * mix(0.55, 1.0, trans) * sunI;
  float under = smoothstep(0.2, 0.8, overhead * thickness);

  // Warm sunlit white, blue-grey shadow. The mix stays gentle so it
  // cannot form a white stripe along a cell boundary.
  vec3 crownCol = clamp(brightTint * vec3(0.74, 0.72, 0.66), vec3(0.42), vec3(0.76));
  vec3 coreCol = clamp(mix(vec3(0.50, 0.56, 0.66), darkTint, 0.08), vec3(0.40), vec3(0.68));
  vec3 underCol = vec3(0.42, 0.50, 0.62);
  float litMix = crown * mix(0.7, 1.0, wrapL) * 0.38;
  vec3 albedo = mix(coreCol, crownCol, litMix);
  albedo = mix(albedo, coreCol * 0.92, thickness * (1.0 - litMix) * smoothstep(0.4, 0.85, alpha) * 0.28);
  albedo = mix(albedo, underCol, under * 0.3);
  albedo = clamp(albedo, vec3(0.40), vec3(0.76));

  outShade.particleCover = alpha;
  outShade.precipSoft = precipA;
  outShade.billow = alpha;
  outShade.opacity = clamp(max(alpha, precipA * 0.55), 0.0, 1.0);
  outShade.visualWeight = max(max(dens, blurD) * 10.0 * ds, 0.0);
  outShade.albedo = clamp(albedo, 0.0, 1.0);
  return outShade;
}
