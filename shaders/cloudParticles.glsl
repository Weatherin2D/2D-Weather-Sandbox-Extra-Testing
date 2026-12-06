// Painterly cumulus. Large soft puffs, white tops, grey bases, and a
// noise-texture edge that feathers into the sky. World-locked: no spin,
// stretch, or scrolling warp. Rain stays a soft veil under the mass.
//
// Requires: waterTex, noiseTex, texelSize, resolution, visualQuality, view,
//           iterNum, cloudShadowStrength, CLOUD / PRECIPITATION.

#ifndef CLOUD_RAIN_STREAKS
#define CLOUD_RAIN_STREAKS 1
#endif
#ifndef CLOUD_RAIN_SPEED
#define CLOUD_RAIN_SPEED 0.30
#endif
#ifndef CLOUD_RAIN_SPACING
#define CLOUD_RAIN_SPACING 0.55
#endif

vec2 cloudPartHash22(vec2 p)
{
  vec3 p3 = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.xx + p3.yz) * p3.zy);
}

float cloudPartHash11(vec2 p)
{
  return cloudPartHash22(p).x;
}

// Slightly wider than tall, with a soft upper lobe.
// Reach stays inside one cell so the 3x3 neighbourhood does not clip the sides.
float cloudFluffyPuffAlpha(vec2 local, float seed)
{
  vec2 h0 = cloudPartHash22(vec2(seed, seed * 2.17));
  vec2 h1 = cloudPartHash22(vec2(seed * 1.7, seed * 4.9));
  vec2 p = vec2(local.x * 0.90, local.y);
  float r2 = dot(p, p);
  if (r2 > 1.55)
    return 0.0;

  vec2 topL = p - vec2((h0.x - 0.5) * 0.36, 0.20);
  vec2 sideL = p - vec2((h1.x - 0.5) * 0.48, (h1.y - 0.5) * 0.22);

  float blob = exp(-dot(p, p) * 1.15)
             + exp(-dot(topL, topL) * 1.85) * 0.70
             + exp(-dot(sideL, sideL) * 2.20) * 0.42;
  return clamp(blob * smoothstep(1.55, 0.08, r2), 0.0, 1.0);
}

void cloudMoistureRing4(vec2 uv, float reachPx, out float densMax, out float precMax)
{
  densMax = 0.0;
  precMax = 0.0;
  vec2 r = texelSize * max(reachPx, 1.0);
  vec4 t;
  t = texture(waterTex, clamp(uv + vec2(r.x, 0.0), vec2(0.001), vec2(0.999)));
  densMax = max(densMax, t[CLOUD]);
  precMax = max(precMax, t[PRECIPITATION]);
  t = texture(waterTex, clamp(uv + vec2(-r.x, 0.0), vec2(0.001), vec2(0.999)));
  densMax = max(densMax, t[CLOUD]);
  precMax = max(precMax, t[PRECIPITATION]);
  t = texture(waterTex, clamp(uv + vec2(0.0, r.y), vec2(0.001), vec2(0.999)));
  densMax = max(densMax, t[CLOUD]);
  precMax = max(precMax, t[PRECIPITATION]);
  t = texture(waterTex, clamp(uv + vec2(0.0, -r.y), vec2(0.001), vec2(0.999)));
  densMax = max(densMax, t[CLOUD]);
  precMax = max(precMax, t[PRECIPITATION]);
}

float cloudRainStreaks(vec2 worldPos, vec2 windVel, float cellPx)
{
  float slant = clamp(windVel.x * 0.25, -0.6, 0.6);
  float spacing = max(cellPx * CLOUD_RAIN_SPACING, 3.0);
  float cu = (worldPos.x + slant * worldPos.y) / spacing;
  float col = floor(cu);
  float hc = cloudPartHash11(vec2(col, 17.0));

  float fx = abs(fract(cu) - 0.5) * 2.0;
  float line = 1.0 - smoothstep(0.10, 0.70, fx);

  float phase = mod(iterNum, 1024.0);
  float fall = (worldPos.y + phase * CLOUD_RAIN_SPEED * (0.8 + 0.4 * hc))
             / max(cellPx * 2.5, 1e-3) + hc * 9.0;
  float t = fract(fall);
  float drop = smoothstep(0.0, 0.05, t) * (1.0 - smoothstep(0.05, 0.40, t));
  return line * drop;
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

  float q = clamp(visualQuality, 0.0, 1.0);
  float ds = max(densScale, 0.01);
  float zoomNorm = clamp(view[2] / max(resolution.x, 1.0), 0.0, 1.0);

  // Big cells so overlapping disks read as one painted mass, still inside 3x3.
  float cellPx = mix(10.0, 6.5, q);
  cellPx *= mix(1.06, 0.94, smoothstep(0.0015, 0.015, zoomNorm));

  float dens = max(cloudwater, 0.0);
  float prec = max(precip, 0.0);

  if (dens < 0.006 && prec < 0.01) {
    float ringD = 0.0;
    float ringP = 0.0;
    cloudMoistureRing4(cloudUV, cellPx * 1.8, ringD, ringP);
    if (ringD < 0.006 && ringP < 0.01)
      return outShade;
  }

  vec2 grid = worldPos / max(cellPx, 1e-3);
  vec2 baseCell = floor(grid);

  float cover = 0.0;
  float precipCover = 0.0;
  float topAcc = 0.0;
  float topW = 0.0;

  for (int oy = -1; oy <= 1; oy++) {
    for (int ox = -1; ox <= 1; ox++) {
      vec2 cellId = baseCell + vec2(float(ox), float(oy));
      vec2 rj = cloudPartHash22(cellId + vec2(19.7, 7.3));
      float seed = rj.x + rj.y * 0.73;

      vec2 center = cellId + 0.5 + (rj - 0.5) * 0.55;
      vec2 centerUV = clamp((center * cellPx) * texelSize, vec2(0.001), vec2(0.999));
      vec4 moist = texture(waterTex, centerUV);
      float cDens = max(moist[CLOUD], 0.0);
      float cPrec = max(moist[PRECIPITATION], 0.0);
      float cSpawn = smoothstep(0.004, 0.22, cDens);
      float cPSpawn = smoothstep(0.008, 0.22, cPrec);
      if (cSpawn < 0.02 && cPSpawn < 0.02)
        continue;

      // Keep enough puffs that thin cloud stays a mass instead of scattered holes.
      float cull = cloudPartHash11(cellId + seed);
      if (cull > mix(0.55, 1.01, max(cSpawn, cPSpawn * 0.45)))
        continue;

      vec2 delta = grid - center;
      float radius = mix(0.95, 1.12, clamp(cDens * 0.18 + rj.y * 0.35, 0.0, 1.0));
      vec2 local = delta / radius;
      float pAlpha = cloudFluffyPuffAlpha(local, seed) * cSpawn * ds
        * mix(0.75, 1.10, clamp(cDens * 0.14, 0.0, 1.0));
      if (pAlpha < 0.008)
        continue;

      float oneMinus = 1.0 - cover;
      cover += pAlpha * oneMinus;
      // Weight by the raw alpha, not the saturated cover, or dense masses
      // average to "always bright" and lose the grey base.
      float topFace = clamp(0.42 + local.y * 0.95, 0.0, 1.0);
      topAcc += pAlpha * topFace;
      topW += pAlpha;

      if (cPSpawn > 0.05) {
        vec2 veilLocal = vec2(local.x * 0.85, (local.y + 0.85) * 0.42);
        float veil = exp(-dot(veilLocal, veilLocal) * 1.05) * cPSpawn;
        precipCover += veil * (1.0 - precipCover) * 0.50;
      }
    }
  }

  float particleCover = clamp(cover, 0.0, 1.0);
  float precipParticle = clamp(precipCover, 0.0, 1.0);

  // Two low-frequency noise taps: ragged cotton edge, faint brush inside.
  // Only on pixels that already have cloud or rain.
  float brush = 0.5;
  if (particleCover > 0.004 || precipParticle > 0.02) {
    vec2 nuv = worldPos * vec2(0.012, 0.018);
    float n = texture(noiseTex, nuv).r;
    float n2 = texture(noiseTex, nuv * 0.45 + vec2(2.3, 5.1)).r;
    brush = clamp(n * 0.65 + n2 * 0.35, 0.0, 1.0);
    // Cotton fringe: noise only softens the outline, the core stays solid.
    float edge = 1.0 - smoothstep(0.10, 0.82, particleCover);
    float ragged = mix(0.78, 1.0, smoothstep(0.30, 0.75, brush));
    particleCover *= mix(1.0, ragged, edge * 0.50);
    particleCover = clamp(particleCover, 0.0, 1.0);
  }

#if CLOUD_RAIN_STREAKS
  if (precipParticle > 0.04) {
    float streak = cloudRainStreaks(worldPos, windVel, cellPx);
    float amt = 0.28 * smoothstep(0.05, 0.35, precipParticle);
    precipParticle = clamp(precipParticle * mix(1.0, 0.72 + streak * 0.45, amt), 0.0, 1.0);
  }
#endif

  outShade.particleCover = particleCover;
  outShade.precipSoft = precipParticle;
  outShade.billow = particleCover;

  float softMul = mix(0.90, 0.62, clamp((soft - 0.5) / 1.5, 0.0, 1.0));
  float opacity = pow(particleCover, softMul);
  opacity = max(opacity, pow(precipParticle, softMul) * 0.42);
  if (opacity < 0.012)
    opacity = 0.0;
  outShade.opacity = clamp(opacity, 0.0, 1.0);
  outShade.visualWeight = max(particleCover * 8.0 * ds, 0.0);

  float litSmooth = smoothstep(0.04, 0.55, lit);
  float sunI = litSmooth * clamp(dayMask, 0.0, 1.0);
  float top = topW > 1e-4 ? clamp(topAcc / topW, 0.0, 1.0) : 0.55;
  // Painted grey patches on the shaded side only.
  float greyPatch = smoothstep(0.38, 0.72, brush);
  top = clamp(top - greyPatch * (1.0 - top) * 0.18, 0.0, 1.0);

  // Stay under 1. Scene sunlight multiplies this, so values above 1 clip the top white.
  vec3 topCol = brightTint * vec3(0.98, 0.98, 0.97);
  vec3 baseCol = mix(vec3(0.50, 0.54, 0.60), darkTint, 0.10);
  float cap = smoothstep(0.55, 0.95, top) * sunI;
  float lightAmt = smoothstep(0.05, 0.90, top);
  lightAmt = mix(lightAmt * 0.62, lightAmt, sunI);
  vec3 albedo = mix(baseCol, topCol, lightAmt);
  albedo = mix(albedo, topCol, cap * 0.22);
  float thick = smoothstep(0.10, 0.55, particleCover);
  float shadeAmt = (1.0 - top) * thick * mix(0.12, 0.38, clamp(cloudShadowStrength, 0.0, 1.0));
  shadeAmt = max(shadeAmt, (1.0 - sunI) * thick * 0.30);
  albedo = mix(albedo, albedo * vec3(0.86, 0.88, 0.92), shadeAmt);
  outShade.albedo = clamp(albedo, 0.0, 1.0);
  return outShade;
}
