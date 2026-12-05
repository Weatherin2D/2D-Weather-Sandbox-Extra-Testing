// Display-only PUFFY cloud particles — soft cumulus blobs, world-locked.
// Moisture at each puff CENTER so edges overhang sim cells. Wind gently
// drifts/rotates puffs — no harsh stretch/warp (that caused stripe artifacts).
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

// Soft low-frequency value noise — keep frequencies low to avoid stripe/moire.
float cloudSoftNoise(vec2 p)
{
  vec2 i = floor(p);
  vec2 f = fract(p);
  // Quintic fade — smoother than cubic, fewer grid lines.
  f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
  float a = cloudPartHash11(i);
  float b = cloudPartHash11(i + vec2(1.0, 0.0));
  float c = cloudPartHash11(i + vec2(0.0, 1.0));
  float d = cloudPartHash11(i + vec2(1.0, 1.0));
  return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

// Soft cumulus puff: overlapping blobs + gentle billow, feathered edge.
// No high-frequency multiply, no ridged noise (those read as stripes/metal).
float cloudFluffyPuffAlpha(vec2 local, float seed)
{
  float r2 = dot(local, local);
  if (r2 > 1.75)
    return 0.0;

  vec2 h0 = cloudPartHash22(vec2(seed, seed * 2.17));
  vec2 h1 = cloudPartHash22(vec2(seed * 1.31, seed * 4.17));
  vec2 h2 = cloudPartHash22(vec2(seed * 2.09, seed * 0.71));

  // Main body + 3 soft satellite lobes (cauliflower cumulus).
  vec2 l0 = local;
  vec2 l1 = local - (h0 - 0.5) * 0.58;
  vec2 l2 = local - (h1 - 0.5) * 0.72;
  vec2 l3 = local - (h2 - 0.5) * 0.48;
  // Tighter vertical squash on satellites = stacked fluff.
  l1.y *= 0.92;
  l2.y *= 0.88;
  l3.x *= 0.95;

  float blob = exp(-dot(l0, l0) * 1.35) * 1.00
             + exp(-dot(l1, l1) * 1.85) * 0.72
             + exp(-dot(l2, l2) * 2.15) * 0.58
             + exp(-dot(l3, l3) * 2.50) * 0.42;

  // Very soft interior billow (1 octave, low freq) — modulates density gently.
  float billow = cloudSoftNoise(local * 1.65 + seed * 3.7);
  blob *= mix(0.86, 1.10, billow);

  // Wider feather into sky — puffy cumulus edge, not a hard cut.
  float feather = smoothstep(1.75, 0.22, r2);
  float alpha = blob * feather;
  // Soft knee so overlaps stay creamy white, not metallic.
  alpha = smoothstep(0.02, 0.85, alpha);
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

  // Slightly larger cells → softer overlapping fluff (less grainy lattice).
  float cellPx = mix(3.8, 2.2, clamp(q, 0.0, 1.0));
  cellPx *= mix(1.12, 0.90, smoothstep(0.0015, 0.015, zoomNorm));

  float dens = max(cloudwater, 0.0);
  float prec = max(precip, 0.0);

  if (dens < 0.006 && prec < 0.01) {
    float ringD = 0.0;
    float ringP = 0.0;
    cloudMoistureRing4(cloudUV, cellPx * 2.8, ringD, ringP);
    if (ringD < 0.006 && ringP < 0.01)
      return outShade;
  }

  float windMag = length(windVel);
  vec2 windDir = windMag > 1e-5 ? (windVel / windMag) : vec2(1.0, 0.0);
  float windAmt = clamp(windMag * 6.0, 0.0, 1.0);
  // Gentle drift only — keeps motion without shearing the texture into stripes.
  vec2 drift = windVel * iterNum * 0.028;

  vec2 grid = (worldPos - drift * cellPx) / max(cellPx, 1e-3);
  vec2 baseCell = floor(grid);

  float cover = 0.0;
  float precipCover = 0.0;
  float lightBias = 0.0;
  float rimAcc = 0.0;

  for (int oy = -1; oy <= 1; oy++) {
    for (int ox = -1; ox <= 1; ox++) {
      vec2 cellId = baseCell + vec2(float(ox), float(oy));
      vec2 rj = cloudPartHash22(cellId + vec2(19.7, 7.3));
      vec2 rj2 = cloudPartHash22(cellId + vec2(3.1, 14.9));
      float seed = rj.x + rj.y * 0.73;

      vec2 center = cellId + 0.5 + (rj - 0.5) * 1.40;
      // Soft sway — small amplitude.
      center += vec2(
        sin(iterNum * 0.008 + seed * 6.28) * mix(0.02, 0.07, windAmt),
        cos(iterNum * 0.007 + seed * 4.17) * mix(0.02, 0.06, windAmt));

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
      if (cull > mix(0.16, 0.93, max(cSpawn, cPSpawn * 0.55)))
        continue;

      vec2 delta = grid - center;

      // Mild unique rotation + slow wind spin. No stretch / parallelogram warp.
      float ang = seed * 6.2831853
        + windAmt * 0.35 * atan(windDir.y, windDir.x)
        + iterNum * 0.0035 * (0.4 + rj2.y * windAmt);
      float ca = cos(ang);
      float sa = sin(ang);
      vec2 lr = vec2(ca * delta.x - sa * delta.y, sa * delta.x + ca * delta.y);
      // Tiny aspect only (cumulus often slightly wider than tall).
      lr.x *= mix(0.92, 1.08, fract(seed * 3.91));
      lr.y *= mix(0.90, 1.05, fract(seed * 7.13));

      float radius = mix(1.55, 2.70, clamp(cDens * 0.20 + rj.y * 0.40, 0.0, 1.0));
      vec2 local = lr / max(radius, 1e-3);

      float pAlpha = cloudFluffyPuffAlpha(local, seed) * cSpawn * ds
        * mix(0.70, 1.15, clamp(cDens * 0.15, 0.0, 1.0));
      if (pAlpha < 0.01)
        continue;

      float oneMinus = 1.0 - cover;
      cover += pAlpha * oneMinus;
      // +Y is up: bright tops, darker bases.
      float topFace = clamp(0.38 + local.y * 0.80, 0.0, 1.0);
      lightBias += pAlpha * topFace;
      float rad = length(local);
      float edge = smoothstep(0.42, 0.92, rad) * (1.0 - smoothstep(1.15, 1.55, rad));
      rimAcc += pAlpha * edge * topFace;

      if (cPSpawn > 0.05) {
        // Wide soft veil hanging under the puff — not a hard column.
        vec2 streakLocal = vec2(local.x * 1.05, (local.y + 0.55) * 0.36);
        float streak = exp(-dot(streakLocal, streakLocal) * 1.15) * cPSpawn;
        precipCover += streak * (1.0 - precipCover) * 0.55;
      }
    }
  }

  float particleCover = clamp(cover, 0.0, 1.0);
  float precipParticle = clamp(precipCover, 0.0, 1.0);
  outShade.particleCover = particleCover;
  outShade.precipSoft = precipParticle;
  outShade.billow = particleCover;

  // Softer opacity curve → creamier, puffier builds.
  float softMul = mix(0.95, 0.65, clamp((soft - 0.5) / 1.5, 0.0, 1.0));
  float opacity = pow(particleCover, softMul);
  opacity = max(opacity, pow(precipParticle, softMul) * 0.50);
  if (opacity < 0.015)
    opacity = 0.0;
  outShade.opacity = clamp(opacity, 0.0, 1.0);
  outShade.visualWeight = max(particleCover * 8.0 * ds, 0.0);

  float litSmooth = smoothstep(0.02, 0.30, lit);
  float partLit = cover > 1e-4 ? clamp(lightBias / max(cover, 1e-4), 0.0, 1.0) : 0.5;
  float rim = cover > 1e-4 ? clamp(rimAcc / max(cover, 1e-4), 0.0, 1.0) : 0.0;
  float thick = smoothstep(0.10, 0.65, particleCover);

  // Soft volumetric shading — bright sunlit tops, creamy shaded bases, silver rim.
  vec3 bright = brightTint * mix(0.90, 1.28, partLit * litSmooth * dayMask);
  vec3 dark = mix(darkTint, vec3(0.38, 0.44, 0.55), 0.40);
  float shadeAmt = (1.0 - partLit) * thick * mix(0.28, 0.78, cloudShadowStrength);
  shadeAmt = max(shadeAmt, (1.0 - litSmooth) * thick * cloudShadowStrength * 0.60);
  shadeAmt = max(shadeAmt, precipParticle * (1.0 - partLit) * 0.22);

  vec3 albedo = mix(bright, bright * dark, shadeAmt);
  albedo += brightTint * rim * litSmooth * dayMask * 0.42;
  outShade.albedo = clamp(albedo, 0.0, 1.45);
  return outShade;
}
