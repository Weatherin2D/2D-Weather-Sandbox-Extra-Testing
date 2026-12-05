// Display-only FLUFFY cloud particles — world-locked, wind-reactive.
// Moisture is ALWAYS taken at each puff CENTER (never the fragment), so soft
// edges extend past the sim cell mask. Far sky early-outs with a 4-tap ring.
//
// Requires: waterTex, texelSize, resolution, visualQuality, view, iterNum,
//           cloudShadowStrength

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

// Value-noise style hash field (no texture) for wispy detail.
float cloudHashNoise(vec2 p)
{
  vec2 i = floor(p);
  vec2 f = fract(p);
  f = f * f * (3.0 - 2.0 * f);
  float a = cloudPartHash11(i);
  float b = cloudPartHash11(i + vec2(1.0, 0.0));
  float c = cloudPartHash11(i + vec2(0.0, 1.0));
  float d = cloudPartHash11(i + vec2(1.0, 1.0));
  return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

float cloudHashFbm(vec2 p)
{
  float n = cloudHashNoise(p);
  n += cloudHashNoise(p * 2.13 + 3.1) * 0.50;
  n += cloudHashNoise(p * 4.27 + 7.9) * 0.25;
  return n * 0.57;
}

// Detailed fluffy puff: multi-lobe, wispy edges, wind stretch/rotation baked into local.
float cloudFluffyPuffAlpha(vec2 local, float seed, float detail)
{
  float r2 = dot(local, local);
  if (r2 > 1.45)
    return 0.0;

  // Secondary cauliflower lobes (cheap, hash-placed).
  vec2 h = cloudPartHash22(vec2(seed, seed * 2.17));
  vec2 h2 = cloudPartHash22(vec2(seed * 1.3, seed * 4.1));
  vec2 lobeB = local - (h - 0.5) * 0.55;
  vec2 lobeC = local - (h2 - 0.5) * 0.70;
  float env = exp(-dot(local, local) * 1.85)
    + exp(-dot(lobeB, lobeB) * 2.6) * 0.62
    + exp(-dot(lobeC, lobeC) * 3.1) * 0.38;

  // Interior billow / ridge detail — more when zoomed in (detail↑).
  float n = cloudHashFbm(local * mix(2.4, 4.2, detail) + seed * 5.0);
  float ridge = 1.0 - abs(n * 2.0 - 1.0);
  float body = mix(n, ridge, 0.42);

  float a = atan(local.y, local.x);
  float wobble = 0.82 + 0.18 * sin(a * (3.0 + h.x * 4.0) + seed * 5.0 + n * 2.5);

  float alpha = env * wobble * mix(0.40, 1.20, body);
  alpha *= smoothstep(1.45, 0.10, r2);

  // Wisp fringe — eroded silhouette.
  float wisp = cloudHashNoise(local * mix(3.5, 6.0, detail) + seed * 9.0);
  alpha *= mix(0.70, 1.18, wisp);
  return clamp(alpha, 0.0, 1.0);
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
  // More detail when zoomed in (view[2] larger → zoomNorm larger).
  float detail = clamp(smoothstep(0.001, 0.02, zoomNorm) * 0.65 + q * 0.35, 0.0, 1.0);

  // World-space lattice (sim pixels). Smaller → more puffs, tracks camera with the sim.
  float cellPx = mix(3.2, 1.7, clamp(q, 0.0, 1.0));
  cellPx *= mix(1.15, 0.85, smoothstep(0.0015, 0.015, zoomNorm));

  float dens = max(cloudwater, 0.0);
  float prec = max(precip, 0.0);

  // Far clear sky: cheap reject. Near-cloud empty sky continues so soft edges overhang.
  if (dens < 0.006 && prec < 0.01) {
    float ringD = 0.0;
    float ringP = 0.0;
    cloudMoistureRing4(cloudUV, cellPx * 2.6, ringD, ringP);
    if (ringD < 0.006 && ringP < 0.01)
      return outShade;
  }

  // Wind: advect puff centers + rotate/stretch so motion reads in the cloud field.
  float windMag = length(windVel);
  vec2 windDir = windMag > 1e-5 ? (windVel / windMag) : vec2(1.0, 0.0);
  float windAmt = clamp(windMag * 8.0, 0.0, 1.0);
  // Continuous world drift (fractional lattice units).
  vec2 drift = windVel * iterNum * 0.045;

  vec2 grid = (worldPos - drift * cellPx) / max(cellPx, 1e-3);
  vec2 baseCell = floor(grid);

  float cover = 0.0;
  float precipCover = 0.0;
  float lightBias = 0.0;

  for (int oy = -1; oy <= 1; oy++) {
    for (int ox = -1; ox <= 1; ox++) {
      vec2 cellId = baseCell + vec2(float(ox), float(oy));
      vec2 rj = cloudPartHash22(cellId + vec2(19.7, 7.3));
      vec2 rj2 = cloudPartHash22(cellId + vec2(3.1, 14.9));
      float seed = rj.x + rj.y * 0.73;

      // Jittered center in lattice space, plus a little turbulent sway.
      vec2 center = cellId + 0.5 + (rj - 0.5) * 1.55;
      center += vec2(
        sin(iterNum * 0.011 + seed * 6.28) * mix(0.04, 0.14, windAmt),
        cos(iterNum * 0.009 + seed * 4.17) * mix(0.03, 0.12, windAmt));
      // Shear along wind so rising/sheared towers look alive.
      center += windDir.yx * vec2(1.0, -1.0) * (rj2.x - 0.5) * 0.25 * windAmt;

      // WORLD moisture at puff center — never the fragment. This is what lets
      // soft falloff paint empty sky outside the pixelated sim mask.
      vec2 centerWorld = center * cellPx + drift * cellPx;
      vec2 centerUV = clamp(centerWorld * texelSize, vec2(0.001), vec2(0.999));
      vec4 moist = texture(waterTex, centerUV);
      float cDens = max(moist[CLOUD], 0.0);
      float cPrec = max(moist[PRECIPITATION], 0.0);
      float cSpawn = smoothstep(0.005, 0.18, cDens);
      float cPSpawn = smoothstep(0.008, 0.20, cPrec);
      if (cSpawn < 0.015 && cPSpawn < 0.015)
        continue;

      float cull = cloudPartHash11(cellId + seed);
      if (cull > mix(0.18, 0.94, max(cSpawn, cPSpawn * 0.55)))
        continue;

      vec2 delta = grid - center;

      // Per-puff rotation: unique heading + spin from wind and time.
      float ang = seed * 6.2831853
        + atan(windDir.y, windDir.x) * (0.35 + windAmt * 0.65)
        + iterNum * mix(0.004, 0.018, windAmt) * (0.5 + rj2.y);
      float ca = cos(ang);
      float sa = sin(ang);
      vec2 lr = vec2(ca * delta.x - sa * delta.y, sa * delta.x + ca * delta.y);

      // Warp / stretch with the flow (horizontal shear + vertical loft).
      float stretch = mix(1.0, 1.45, windAmt * (0.4 + rj.x * 0.6));
      lr.x *= stretch;
      lr.y *= mix(0.88, 1.22, fract(seed * 7.13));
      lr.y -= lr.x * windDir.y * 0.35 * windAmt; // parallelogram warp

      float radius = mix(1.15, 2.15, clamp(cDens * 0.22 + rj.y * 0.38, 0.0, 1.0));
      radius *= mix(1.12, 0.95, detail);
      vec2 local = lr / max(radius, 1e-3);

      float pAlpha = cloudFluffyPuffAlpha(local, seed, detail) * cSpawn * ds
        * mix(0.65, 1.20, clamp(cDens * 0.16, 0.0, 1.0));
      if (pAlpha < 0.012)
        continue;

      float oneMinus = 1.0 - cover;
      cover += pAlpha * oneMinus;
      lightBias += pAlpha * clamp(0.55 - local.y, 0.0, 1.0);

      if (cPSpawn > 0.04) {
        // Streaks also rotate into the wind.
        vec2 streakLocal = vec2(local.x * 2.6, local.y * 0.50);
        streakLocal.x -= windDir.x * local.y * 0.4 * windAmt;
        float streak = exp(-dot(streakLocal, streakLocal) * 2.3) * cPSpawn;
        precipCover += streak * (1.0 - precipCover) * 0.62;
      }
    }
  }

  float particleCover = clamp(cover, 0.0, 1.0);
  float precipParticle = clamp(precipCover, 0.0, 1.0);
  outShade.particleCover = particleCover;
  outShade.precipSoft = precipParticle;
  outShade.billow = particleCover;

  float softMul = mix(1.05, 0.72, clamp((soft - 0.5) / 1.5, 0.0, 1.0));
  float opacity = pow(particleCover, softMul);
  opacity = max(opacity, pow(precipParticle, softMul) * 0.65);
  if (opacity < 0.02)
    opacity = 0.0;
  outShade.opacity = clamp(opacity, 0.0, 1.0);
  outShade.visualWeight = max(particleCover * 8.0 * ds, 0.0);

  float litSmooth = smoothstep(0.02, 0.30, lit);
  float partLit = cover > 1e-4 ? clamp(lightBias / max(cover, 1e-4), 0.0, 1.0) : 0.5;
  float thick = smoothstep(0.12, 0.70, particleCover);

  vec3 bright = brightTint * mix(0.92, 1.18, partLit * litSmooth * dayMask);
  vec3 dark = mix(darkTint, vec3(0.28, 0.34, 0.46), 0.50);
  float shadeAmt = (1.0 - partLit) * thick * mix(0.40, 1.0, cloudShadowStrength);
  shadeAmt = max(shadeAmt, (1.0 - litSmooth) * thick * cloudShadowStrength * 0.8);
  shadeAmt = max(shadeAmt, precipParticle * thick * 0.4);

  outShade.albedo = clamp(mix(bright, bright * dark, shadeAmt), 0.0, 1.50);
  return outShade;
}
