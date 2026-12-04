// Display-only FLUFFY cloud particles — soft overhang past sim cells.
// Puffs are NOT clipped to the pixelated cloud mask: empty sky near moisture
// still shades particles whose centers sit in cloudy cells. Far clear sky
// early-outs after a cheap 4-tap ring (no Hermite soft upsample).
//
// Requires: waterTex, texelSize, resolution, visualQuality, view,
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

float cloudFluffyPuffAlpha(vec2 local, float seed)
{
  float r2 = dot(local, local);
  if (r2 > 1.3)
    return 0.0;

  float ang = seed * 6.2831853;
  float ca = cos(ang);
  float sa = sin(ang);
  vec2 lr = vec2(ca * local.x - sa * local.y, sa * local.x + ca * local.y);
  lr.x *= mix(0.90, 1.18, fract(seed * 3.91));
  lr.y *= mix(0.85, 1.15, fract(seed * 7.13));

  vec2 h = cloudPartHash22(vec2(seed, seed * 2.17));
  vec2 lobeB = lr - (h - 0.5) * 0.50;
  float env = exp(-dot(lr, lr) * 2.1) + exp(-dot(lobeB, lobeB) * 2.8) * 0.60;

  float a = atan(lr.y, lr.x);
  float wobble = 0.84 + 0.16 * sin(a * (3.0 + h.x * 3.0) + seed * 5.0);
  return clamp(env * wobble * smoothstep(1.3, 0.12, r2), 0.0, 1.0);
}

// 4 raw taps — far-sky reject / near-cloud gate only.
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
  vec3 darkTint)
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

  float cellPx = mix(7.0, 4.0, clamp(q, 0.0, 1.0));
  cellPx *= mix(1.2, 1.0, smoothstep(0.0015, 0.012, zoomNorm));

  float dens = max(cloudwater, 0.0);
  float prec = max(precip, 0.0);
  // True when this fragment is outside the sim cloud mask but within puff reach.
  bool overhangBand = false;

  if (dens < 0.008 && prec < 0.012) {
    float ringD = 0.0;
    float ringP = 0.0;
    cloudMoistureRing4(cloudUV, cellPx * 2.4, ringD, ringP);
    if (ringD < 0.008 && ringP < 0.012)
      return outShade;
    overhangBand = true;
    dens = max(dens, ringD);
    prec = max(prec, ringP);
  }

  vec2 grid = worldPos / max(cellPx, 1e-3);
  vec2 baseCell = floor(grid);

  float cover = 0.0;
  float precipCover = 0.0;
  float lightBias = 0.0;

  float localSpawn = smoothstep(0.006, 0.20, dens);
  float localPSpawn = smoothstep(0.01, 0.22, prec);

  for (int oy = -1; oy <= 1; oy++) {
    for (int ox = -1; ox <= 1; ox++) {
      vec2 cellId = baseCell + vec2(float(ox), float(oy));
      vec2 rj = cloudPartHash22(cellId + vec2(19.7, 7.3));
      float seed = rj.x + rj.y * 0.73;

      vec2 center = cellId + 0.5 + (rj - 0.5) * 1.45;

      float cDens = dens;
      float cPrec = prec;
      float cSpawn = localSpawn;
      float cPSpawn = localPSpawn;

      // Outside the mask: moisture from the puff CENTER so edges are not
      // hard-clipped to sim cells. Interior keeps fragment dens (0 extra taps).
      if (overhangBand) {
        vec2 centerUV = clamp((center * cellPx) * texelSize, vec2(0.001), vec2(0.999));
        vec4 moist = texture(waterTex, centerUV);
        cDens = max(moist[CLOUD], 0.0);
        cPrec = max(moist[PRECIPITATION], 0.0);
        cSpawn = smoothstep(0.006, 0.20, cDens);
        cPSpawn = smoothstep(0.01, 0.22, cPrec);
        if (cSpawn < 0.02 && cPSpawn < 0.02)
          continue;
      }

      float cull = cloudPartHash11(cellId + seed);
      if (cull > mix(0.25, 0.95, max(cSpawn, cPSpawn * 0.5)))
        continue;

      vec2 delta = grid - center;
      float radius = mix(1.35, 2.45, clamp(cDens * 0.2 + rj.y * 0.35, 0.0, 1.0));
      vec2 local = delta / max(radius, 1e-3);

      float pAlpha = cloudFluffyPuffAlpha(local, seed) * cSpawn * ds
        * mix(0.7, 1.15, clamp(cDens * 0.15, 0.0, 1.0));
      if (pAlpha < 0.012)
        continue;

      float oneMinus = 1.0 - cover;
      cover += pAlpha * oneMinus;
      lightBias += pAlpha * clamp(0.55 - local.y, 0.0, 1.0);

      if (cPSpawn > 0.05) {
        vec2 streakLocal = vec2(local.x * 2.5, local.y * 0.55);
        float streak = exp(-dot(streakLocal, streakLocal) * 2.4) * cPSpawn;
        precipCover += streak * (1.0 - precipCover) * 0.6;
      }
    }
  }

  float particleCover = clamp(cover, 0.0, 1.0);
  float precipParticle = clamp(precipCover, 0.0, 1.0);
  outShade.particleCover = particleCover;
  outShade.precipSoft = precipParticle;
  outShade.billow = particleCover;

  float softMul = mix(1.05, 0.75, clamp((soft - 0.5) / 1.5, 0.0, 1.0));
  float opacity = pow(particleCover, softMul);
  opacity = max(opacity, pow(precipParticle, softMul) * 0.65);
  if (opacity < 0.02)
    opacity = 0.0;
  outShade.opacity = clamp(opacity, 0.0, 1.0);
  outShade.visualWeight = max(particleCover * 8.0 * ds, 0.0);

  float litSmooth = smoothstep(0.02, 0.30, lit);
  float partLit = cover > 1e-4 ? clamp(lightBias / max(cover, 1e-4), 0.0, 1.0) : 0.5;
  float thick = smoothstep(0.12, 0.70, particleCover);

  vec3 bright = brightTint * mix(0.92, 1.15, partLit * litSmooth * dayMask);
  vec3 dark = mix(darkTint, vec3(0.28, 0.34, 0.46), 0.50);
  float shadeAmt = (1.0 - partLit) * thick * mix(0.40, 1.0, cloudShadowStrength);
  shadeAmt = max(shadeAmt, (1.0 - litSmooth) * thick * cloudShadowStrength * 0.8);
  shadeAmt = max(shadeAmt, precipParticle * thick * 0.4);

  outShade.albedo = clamp(mix(bright, bright * dark, shadeAmt), 0.0, 1.45);
  return outShade;
}
