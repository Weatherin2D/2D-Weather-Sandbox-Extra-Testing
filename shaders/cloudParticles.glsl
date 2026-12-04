// Display-only FLUFFY cloud particles — GPU-budgeted.
// Soft irregular puffs (not squares/grid). Sky blank unless a puff hits.
// Cost cap: 3x3 lattice, 1 puff/cell, hash-shaped fluff (no per-puff noise taps).
// Optional atlas = 1 texture sample/puff when useCloudPuffAtlas > 0.5.
//
// Requires: noiseTex, waterTex, texelSize, resolution, visualQuality, iterNum,
//           cloudShadowStrength, view
// Optional: cloudPuffTex, useCloudPuffAtlas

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

vec2 cloudBilinearCP(vec2 uv)
{
  vec4 w = texture(waterTex, clamp(uv, vec2(0.001), vec2(0.999)));
  return vec2(max(w[CLOUD], 0.0), max(w[PRECIPITATION], 0.0));
}

// Cheap fluffy silhouette — hash lobes only (no texture fetches).
float cloudFluffyPuffAlpha(vec2 local, float seed)
{
  float r2 = dot(local, local);
  if (r2 > 1.35)
    return 0.0;

  float ang = seed * 6.2831853;
  float ca = cos(ang);
  float sa = sin(ang);
  vec2 lr = vec2(ca * local.x - sa * local.y, sa * local.x + ca * local.y);
  lr.x *= mix(0.88, 1.22, fract(seed * 3.91));
  lr.y *= mix(0.82, 1.18, fract(seed * 7.13));

  // Two soft lobes → irregular cumulus, not a circle.
  vec2 h = cloudPartHash22(vec2(seed, seed * 2.17));
  vec2 lobeB = lr - (h - 0.5) * 0.55;
  float env = exp(-dot(lr, lr) * 2.05) + exp(-dot(lobeB, lobeB) * 2.7) * 0.65;

  // Angular edge wobble (fluffy perimeter).
  float a = atan(lr.y, lr.x);
  float wobble = 0.82 + 0.18 * sin(a * (3.0 + h.x * 3.0) + seed * 5.0)
    + 0.08 * sin(a * 7.0 - seed * 3.0);
  float alpha = env * wobble;
  // Feathered smoke edge
  alpha *= smoothstep(1.35, 0.15, r2);
  return clamp(alpha, 0.0, 1.0);
}

vec4 cloudAtlasSample(vec2 local, float seed)
{
  if (abs(local.x) > 1.05 || abs(local.y) > 1.05)
    return vec4(0.0);
  float ang = seed * 6.2831853 * 0.35;
  float ca = cos(ang);
  float sa = sin(ang);
  vec2 lr = vec2(ca * local.x - sa * local.y, sa * local.x + ca * local.y);
  vec2 suv = clamp(lr * 0.5 + 0.5, vec2(0.02), vec2(0.98));
  float cols = 6.0;
  float rows = 4.0;
  float idx = floor(fract(seed * 17.23) * (cols * rows));
  float col = mod(idx, cols);
  float row = floor(idx / cols);
  vec2 atlasUV = (vec2(col, row) + suv) / vec2(cols, rows);
  atlasUV.y = 1.0 - atlasUV.y;
  return texture(cloudPuffTex, atlasUV);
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
  bool useAtlas = useCloudPuffAtlas > 0.5;

  // Cheap reject — one neighbor ring only when local air is dry.
  float localHint = max(cloudwater, 0.0) + max(precip, 0.0) * 0.4;
  if (localHint < 0.003) {
    vec2 peek = cloudBilinearCP(cloudUV)
      + cloudBilinearCP(cloudUV + texelSize * vec2(2.0, 0.0))
      + cloudBilinearCP(cloudUV + texelSize * vec2(0.0, 2.0));
    if (peek.x + peek.y * 0.4 < 0.014)
      return outShade;
  }

  float zoomNorm = clamp(view[2] / max(resolution.x, 1.0), 0.0, 1.0);
  // Larger cells = fewer particles = less GPU work, still fluffy.
  float cellPx = mix(6.5, 3.4, clamp(q, 0.0, 1.0));
  cellPx *= mix(1.25, 0.95, smoothstep(0.0015, 0.012, zoomNorm));

  vec2 grid = worldPos / max(cellPx, 1e-3);
  vec2 baseCell = floor(grid);

  float cover = 0.0;
  float precipCover = 0.0;
  vec3 colAccum = vec3(0.0);
  float colW = 0.0;
  float lightBias = 0.0;

  // Hard cap: 3x3, one puff per cell. (Was 5x5 × 2 — TDR.)
  for (int oy = -1; oy <= 1; oy++) {
    for (int ox = -1; ox <= 1; ox++) {
      vec2 cellId = baseCell + vec2(float(ox), float(oy));
      vec2 rj = cloudPartHash22(cellId + vec2(19.7, 7.3));
      float seed = rj.x + rj.y * 0.73;

      vec2 center = cellId + 0.5 + (rj - 0.5) * 1.55;
      center += 0.06 * vec2(
        sin(iterNum * 0.007 + seed * 6.28),
        cos(iterNum * 0.006 + seed * 4.12));

      vec2 pUV = clamp((center * cellPx) * texelSize, vec2(0.001), vec2(0.999));
      vec2 cp = cloudBilinearCP(pUV);
      float pCloud = cp.x;
      float pPrecip = cp.y;
      if (pCloud < 0.007 && pPrecip < 0.010)
        continue;

      float spawn = smoothstep(0.005, 0.18, pCloud);
      float cull = cloudPartHash11(cellId + seed);
      if (cull > mix(0.22, 0.92, spawn))
        continue;

      vec2 delta = grid - center;
      float radius = mix(1.15, 2.25, clamp(pCloud * 0.22 + rj.y * 0.35, 0.0, 1.0));
      vec2 local = delta / max(radius, 1e-3);

      float pAlpha;
      vec3 pCol;

      if (useAtlas) {
        vec4 atl = cloudAtlasSample(local, seed);
        pAlpha = atl.a * spawn * mix(0.70, 1.15, clamp(pCloud * 0.18, 0.0, 1.0));
        float atlLum = max(max(atl.r, atl.g), atl.b);
        pCol = mix(brightTint * darkTint * 0.9, brightTint * 1.12, clamp(atlLum * 1.25, 0.0, 1.0));
      } else {
        pAlpha = cloudFluffyPuffAlpha(local, seed) * spawn
          * mix(0.65, 1.15, clamp(pCloud * 0.18, 0.0, 1.0));
        float topLit = clamp(0.55 - local.y * 0.85, 0.0, 1.0);
        pCol = mix(brightTint * darkTint * 0.85, brightTint * 1.12, topLit);
      }

      pAlpha *= ds;
      if (pAlpha < 0.012)
        continue;

      float oneMinus = 1.0 - cover;
      cover = cover + pAlpha * oneMinus;
      colAccum += pCol * pAlpha * oneMinus;
      colW += pAlpha * oneMinus;
      lightBias += pAlpha * clamp(0.55 - local.y, 0.0, 1.0);

      if (pPrecip > 0.014) {
        vec2 streakLocal = vec2(local.x * 2.6, local.y * 0.55);
        float streak = exp(-dot(streakLocal, streakLocal) * 2.3)
          * smoothstep(0.01, 0.20, pPrecip);
        precipCover = precipCover + streak * (1.0 - precipCover) * 0.65;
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
  opacity = max(opacity, pow(precipParticle, softMul) * 0.70);
  if (opacity < 0.02)
    opacity = 0.0;
  outShade.opacity = clamp(opacity, 0.0, 1.0);
  outShade.visualWeight = max(particleCover * 8.0 * ds, 0.0);

  float litSmooth = smoothstep(0.02, 0.30, lit);
  float partLit = cover > 1e-4 ? clamp(lightBias / max(cover, 1e-4), 0.0, 1.0) : 0.5;
  float thick = smoothstep(0.12, 0.70, particleCover);

  vec3 baseCol = colW > 1e-4 ? (colAccum / colW) : brightTint;
  vec3 bright = baseCol * mix(0.90, 1.20, partLit * litSmooth * dayMask);
  vec3 dark = mix(darkTint, vec3(0.28, 0.34, 0.46), 0.50);
  float shadeAmt = (1.0 - partLit) * thick * mix(0.40, 1.0, cloudShadowStrength);
  shadeAmt = max(shadeAmt, (1.0 - litSmooth) * thick * cloudShadowStrength * 0.80);
  shadeAmt = max(shadeAmt, precipParticle * thick * 0.45);

  vec3 albedo = mix(bright, bright * dark, shadeAmt);
  albedo = mix(albedo, brightTint * vec3(1.14, 1.08, 1.03),
    partLit * litSmooth * dayMask * thick * 0.30);

  outShade.albedo = clamp(albedo, 0.0, 1.55);
  return outShade;
}
