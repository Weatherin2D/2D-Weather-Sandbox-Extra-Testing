// Display-only cloud PARTICLES — no filled density blobs, no sim-cell pixels.
// Sky stays blank; soft circular particles appear only where cloud water exists.
// Inspired by MeteoLab / weather3d particle cloud look.
//
// Requires: noiseTex, waterTex, texelSize, resolution, visualQuality, iterNum,
//           cloudShadowStrength, view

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

// Soft round sprite (MeteoLab-style point particle).
float cloudPartSoftDisk(vec2 delta, float radius)
{
  float r = max(radius, 1e-4);
  float d = length(delta) / r;
  return clamp(exp(-d * d * 3.0) * 1.05 + exp(-d * d * 0.70) * 0.35, 0.0, 1.0);
}

// Soft elongated precip streak particle.
float cloudPartSoftStreak(vec2 delta, float radius)
{
  float r = max(radius, 1e-4);
  vec2 e = vec2(delta.x * 2.6, delta.y * 0.55) / r;
  float d = length(e);
  return clamp(exp(-d * d * 2.4), 0.0, 1.0);
}

float cloudPartNoise(vec2 worldPos, float time)
{
  vec2 uv = worldPos * vec2(0.0030, 0.0034) + vec2(time * 0.00028, time * 0.00020);
  return texture(noiseTex, uv * 0.22 + 0.31).r;
}

vec2 cloudBilinearCP(vec2 uv)
{
  vec4 w = texture(waterTex, clamp(uv, vec2(0.001), vec2(0.999)));
  return vec2(max(w[CLOUD], 0.0), max(w[PRECIPITATION], 0.0));
}

struct CloudParticleShading {
  float visualWeight;
  float opacity;
  float precipSoft;
  vec3 albedo;
  float particleCover;
  float billow;
};

// Particles ONLY. Density never fills a cell — blank sky unless a soft disk hits.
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
  outShade.precipSoft = max(precip, 0.0);

  float q = clamp(visualQuality, 0.0, 1.0);
  float ds = max(densScale, 0.01);

  // Fast reject: no local moisture and no nearby moisture → blank sky.
  float localHint = max(cloudwater, 0.0) + max(precip, 0.0) * 0.4;
  if (localHint < 0.002) {
    vec2 peek = cloudBilinearCP(cloudUV + texelSize * vec2(2.0, 0.0))
      + cloudBilinearCP(cloudUV - texelSize * vec2(2.0, 0.0))
      + cloudBilinearCP(cloudUV + texelSize * vec2(0.0, 2.0))
      + cloudBilinearCP(cloudUV - texelSize * vec2(0.0, 2.0));
    if (peek.x + peek.y * 0.4 < 0.012)
      return outShade;
  }

  float zoomNorm = clamp(view[2] / max(resolution.x, 1.0), 0.0, 1.0);
  // Particle spacing in sim-pixels. Smaller → denser particle cloud.
  float cellPx = mix(3.2, 1.55, clamp(q, 0.0, 1.0));
  cellPx *= mix(1.12, 0.88, smoothstep(0.0015, 0.012, zoomNorm));

  vec2 grid = worldPos / max(cellPx, 1e-3);
  vec2 baseCell = floor(grid);

  float cover = 0.0;
  float precipCover = 0.0;
  float lightBias = 0.0;
  float densAccum = 0.0;
  float densW = 0.0;

  int extent = q >= 0.80 ? 2 : 1;
  for (int oy = -2; oy <= 2; oy++) {
    if (oy < -extent || oy > extent) continue;
    for (int ox = -2; ox <= 2; ox++) {
      if (ox < -extent || ox > extent) continue;

      vec2 cellId = baseCell + vec2(float(ox), float(oy));
      vec2 rnd = cloudPartHash22(cellId + vec2(19.7, 7.3));

      for (int pi = 0; pi < 2; pi++) {
        vec2 rndP = (pi == 0) ? rnd : cloudPartHash22(cellId + vec2(41.2, 13.9));
        vec2 drift = vec2(
          sin(iterNum * 0.010 + rndP.x * 6.2832) * 0.10,
          cos(iterNum * 0.008 + rndP.y * 6.2832) * 0.09);
        vec2 center = cellId + ((pi == 0) ? rndP * 0.90 : rndP * 0.75) + drift;

        // Density at the PARTICLE center — particles exist only in moist air.
        vec2 pWorld = center * cellPx;
        vec2 pUV = clamp(pWorld * texelSize, vec2(0.001), vec2(0.999));
        vec2 cp = cloudBilinearCP(pUV);
        float pCloud = cp.x;
        float pPrecip = cp.y;

        if (pCloud < 0.006 && pPrecip < 0.008)
          continue;

        // Spawn chance from density — sparse moisture = sparse particles.
        float spawn = smoothstep(0.005, 0.22, pCloud);
        float cull = cloudPartHash11(cellId + vec2(float(pi) * 17.0, 3.1) + rndP);
        // Thin cloud culls most lattice sites → sky shows between particles.
        if (cull > mix(0.18, 0.92, spawn))
          continue;

        vec2 delta = grid - center;
        float sizeMul = mix(0.70, 1.70, clamp(pCloud * 0.25 + rndP.y * 0.35, 0.0, 1.0));
        sizeMul *= mix(1.12, 1.0, smoothstep(0.002, 0.010, zoomNorm));

        float disk = cloudPartSoftDisk(delta, sizeMul);
        float pAlpha = disk * spawn * mix(0.55, 1.15, clamp(pCloud * 0.15, 0.0, 1.0)) * ds;
        // Over operator — overlapping soft disks build volume; gaps stay sky.
        cover = cover + pAlpha * (1.0 - cover);
        lightBias += pAlpha * (0.40 + 0.60 * clamp(0.55 - delta.y, 0.0, 1.0));
        densAccum += pCloud * pAlpha;
        densW += pAlpha;

        if (pi == 0 && pCloud > 0.20 && rndP.x > 0.40) {
          vec2 c2 = cellId + cloudPartHash22(cellId + 55.0) * 0.70 + drift * 0.5;
          vec2 d2 = grid - c2;
          float a2 = cloudPartSoftDisk(d2, sizeMul * 0.85) * spawn * 0.70 * ds;
          cover = cover + a2 * (1.0 - cover);
          lightBias += a2 * (0.40 + 0.60 * clamp(0.55 - d2.y, 0.0, 1.0));
        }

        // Precip as soft streaks — never blocky shafts.
        if (pPrecip > 0.01) {
          float pSpawn = smoothstep(0.01, 0.20, pPrecip);
          if (cloudPartHash11(cellId + vec2(9.9, float(pi))) < mix(0.15, 0.85, pSpawn)) {
            float streak = cloudPartSoftStreak(delta, mix(0.8, 1.6, rndP.x));
            float sAlpha = streak * pSpawn * mix(0.35, 0.95, clamp(pPrecip * 0.4, 0.0, 1.0));
            precipCover = precipCover + sAlpha * (1.0 - precipCover);
          }
        }
      }
    }
  }

  // CRITICAL: opacity is particle coverage ONLY — never density-fill a cell.
  float particleCover = clamp(cover, 0.0, 1.0);
  float precipParticle = clamp(precipCover, 0.0, 1.0);
  outShade.particleCover = particleCover;
  outShade.precipSoft = precipParticle;

  float n = cloudPartNoise(worldPos, iterNum);
  float ridge = 1.0 - abs(n * 2.0 - 1.0);
  outShade.billow = ridge;

  float edgeNoise = mix(0.90, 1.10, n);
  particleCover = clamp(particleCover * edgeNoise, 0.0, 1.0);

  float softMul = mix(1.15, 0.75, clamp((soft - 0.5) / 1.5, 0.0, 1.0));
  float opacity = pow(clamp(particleCover, 0.0, 1.0), softMul);
  opacity = max(opacity, pow(precipParticle, softMul) * 0.85);
  // Kill ghost haze — if almost no particle hit, show blank sky.
  if (opacity < 0.025)
    opacity = 0.0;
  outShade.opacity = clamp(opacity, 0.0, 1.0);

  float meanDens = densW > 1e-4 ? densAccum / densW : max(cloudwater, 0.0);
  outShade.visualWeight = max(particleCover * max(meanDens, 0.05) * 10.0 * ds, 0.0);

  // Particle lighting: bright tops, darker bases.
  float litSmooth = smoothstep(0.02, 0.30, lit);
  float partLit = cover > 1e-4 ? clamp(lightBias / max(cover, 1e-4), 0.0, 1.0) : 0.5;
  float thick = smoothstep(0.15, 0.75, particleCover);

  vec3 bright = brightTint * mix(0.92, 1.20, partLit * litSmooth * dayMask);
  vec3 dark = mix(darkTint, vec3(0.30, 0.36, 0.48), 0.55);
  float shadeAmt = (1.0 - partLit) * thick * mix(0.35, 1.0, cloudShadowStrength);
  shadeAmt = max(shadeAmt, (1.0 - litSmooth) * thick * cloudShadowStrength * 0.85);
  shadeAmt = max(shadeAmt, precipParticle * thick * 0.55);

  vec3 albedo = mix(bright, bright * dark, shadeAmt);
  albedo = mix(albedo, brightTint * vec3(1.18, 1.12, 1.05),
    partLit * litSmooth * dayMask * thick * 0.40 * mix(0.75, 1.2, ridge));

  outShade.albedo = clamp(albedo, 0.0, 1.55);
  return outShade;
}
