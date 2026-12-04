// Display-only FLUFFY cloud particles — smoke/cumulus puffs, not grid disks.
// Sky stays blank unless a soft irregular puff sprite covers the fragment.
//
// Requires: noiseTex, waterTex, texelSize, resolution, visualQuality, iterNum,
//           cloudShadowStrength, view
// Optional: cloudPuffTex (atlas) + useCloudPuffAtlas > 0.5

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

float cloudPartNoise2(vec2 uv)
{
  return texture(noiseTex, uv).r;
}

// Domain-warped multi-octave value for fluffy smoke interiors.
float cloudFluffNoise(vec2 p, float seed)
{
  vec2 u = p * 0.55 + seed * 3.1;
  // Domain warp so lobes are organic, not circular.
  float w0 = cloudPartNoise2(u * 0.07 + 0.13);
  float w1 = cloudPartNoise2(u * 0.07 + 4.7);
  u += vec2(w0 - 0.5, w1 - 0.5) * 1.35;
  float n = cloudPartNoise2(u * 0.11 + seed);
  n = n * 0.55 + cloudPartNoise2(u * 0.23 + 2.1 + seed) * 0.30;
  n = n + cloudPartNoise2(u * 0.47 + 5.9 + seed) * 0.15;
  return clamp(n, 0.0, 1.0);
}

vec2 cloudBilinearCP(vec2 uv)
{
  vec4 w = texture(waterTex, clamp(uv, vec2(0.001), vec2(0.999)));
  return vec2(max(w[CLOUD], 0.0), max(w[PRECIPITATION], 0.0));
}

// Irregular fluffy puff in local particle space ([-1,1]^2). Returns alpha.
// Looks like soft cumulus / smoke — not a circle, not a square.
float cloudFluffyPuffAlpha(vec2 local, float seed, float quality)
{
  float r = length(local);
  if (r > 1.25)
    return 0.0;

  // Rotate/skew breakup so puffs aren't axis-aligned.
  float ang = seed * 6.2832;
  float ca = cos(ang);
  float sa = sin(ang);
  vec2 lr = vec2(ca * local.x - sa * local.y, sa * local.x + ca * local.y);
  // Slight vertical squash like photo cumulus.
  lr.y *= mix(0.85, 1.15, fract(seed * 7.13));
  lr.x *= mix(0.90, 1.20, fract(seed * 3.91));

  float n = cloudFluffNoise(lr * 2.4, seed);
  // Ridged lobes for cauliflower billows.
  float ridge = 1.0 - abs(n * 2.0 - 1.0);
  float body = mix(n, ridge, 0.45);

  // Soft radial envelope — wide and feathered (smoke edge).
  float envelope = exp(-r * r * mix(1.6, 2.4, fract(seed * 1.7)));
  // Noise erodes the silhouette into fluffy irregular edges.
  float edge = smoothstep(0.18, 0.62, body * envelope + envelope * 0.25);
  float alpha = envelope * mix(0.35, 1.15, body);
  alpha *= edge;
  // Extra wisp fringe
  if (quality >= 0.55) {
    float wisp = cloudPartNoise2(lr * 3.8 + seed * 9.0);
    alpha *= mix(0.75, 1.15, wisp);
  }
  return clamp(alpha, 0.0, 1.0);
}

// Optional atlas sample: 6x4 fluffy photo sprites on black→alpha.
vec4 cloudAtlasSample(vec2 local, float seed)
{
  // local [-1,1] → sprite UV. Soft discard outside.
  if (abs(local.x) > 1.05 || abs(local.y) > 1.05)
    return vec4(0.0);
  float ang = seed * 6.2832;
  float ca = cos(ang * 0.35); // mild rotation so tiles don't look stamped
  float sa = sin(ang * 0.35);
  vec2 lr = vec2(ca * local.x - sa * local.y, sa * local.x + ca * local.y);
  vec2 suv = lr * 0.5 + 0.5;
  suv = clamp(suv, vec2(0.02), vec2(0.98));

  // 6 columns × 4 rows
  float cols = 6.0;
  float rows = 4.0;
  float idx = floor(fract(seed * 17.23) * (cols * rows));
  float col = mod(idx, cols);
  float row = floor(idx / cols);
  vec2 atlasUV = (vec2(col, row) + suv) / vec2(cols, rows);
  // Atlas is stored top-down in image space; flip Y for GL.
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

  float localHint = max(cloudwater, 0.0) + max(precip, 0.0) * 0.4;
  if (localHint < 0.002) {
    vec2 peek = cloudBilinearCP(cloudUV + texelSize * vec2(2.2, 0.0))
      + cloudBilinearCP(cloudUV - texelSize * vec2(2.2, 0.0))
      + cloudBilinearCP(cloudUV + texelSize * vec2(0.0, 2.2))
      + cloudBilinearCP(cloudUV - texelSize * vec2(0.0, 2.2));
    if (peek.x + peek.y * 0.4 < 0.012)
      return outShade;
  }

  float zoomNorm = clamp(view[2] / max(resolution.x, 1.0), 0.0, 1.0);
  // Larger fluffy puffs; heavy jitter breaks any lattice/grid read.
  float cellPx = mix(5.5, 2.8, clamp(q, 0.0, 1.0));
  cellPx *= mix(1.20, 0.90, smoothstep(0.0015, 0.012, zoomNorm));

  vec2 grid = worldPos / max(cellPx, 1e-3);
  vec2 baseCell = floor(grid);

  float cover = 0.0;
  float precipCover = 0.0;
  vec3 colAccum = vec3(0.0);
  float colW = 0.0;
  float lightBias = 0.0;
  float densAccum = 0.0;

  int extent = q >= 0.75 ? 2 : 1;
  for (int oy = -2; oy <= 2; oy++) {
    if (oy < -extent || oy > extent) continue;
    for (int ox = -2; ox <= 2; ox++) {
      if (ox < -extent || ox > extent) continue;

      vec2 cellId = baseCell + vec2(float(ox), float(oy));
      // Strong jitter — particles do not sit on a visible grid.
      vec2 rnd = cloudPartHash22(cellId + vec2(19.7, 7.3));
      vec2 rnd2 = cloudPartHash22(cellId + vec2(3.9, 11.1));

      // 1–2 puffs per cell depending on density.
      for (int pi = 0; pi < 2; pi++) {
        vec2 rj = (pi == 0) ? rnd : rnd2;
        float seed = rj.x + rj.y * 0.73 + float(pi) * 0.19;

        // Jitter across ~1.6 cells so lattice disappears.
        vec2 center = cellId + 0.5 + (rj - 0.5) * 1.65;
        center += vec2(
          sin(iterNum * 0.007 + seed * 6.28) * 0.08,
          cos(iterNum * 0.006 + seed * 4.12) * 0.07);

        vec2 pWorld = center * cellPx;
        vec2 pUV = clamp(pWorld * texelSize, vec2(0.001), vec2(0.999));
        vec2 cp = cloudBilinearCP(pUV);
        float pCloud = cp.x;
        float pPrecip = cp.y;
        if (pCloud < 0.006 && pPrecip < 0.008)
          continue;

        float spawn = smoothstep(0.005, 0.20, pCloud);
        // Sparse moisture → sparse puffs (sky between). Dense → many overlaps.
        float cull = cloudPartHash11(cellId + vec2(float(pi) * 13.0, seed));
        if (cull > mix(0.20, 0.93, spawn))
          continue;

        vec2 delta = grid - center;
        // Fluffy puffs are larger and softer than old disks.
        float radius = mix(1.05, 2.15, clamp(pCloud * 0.22 + rj.y * 0.40, 0.0, 1.0));
        radius *= mix(1.15, 1.0, smoothstep(0.002, 0.010, zoomNorm));
        vec2 local = delta / max(radius, 1e-3);

        float pAlpha = 0.0;
        vec3 pCol = brightTint;

        if (useAtlas) {
          vec4 atl = cloudAtlasSample(local, seed);
          pAlpha = atl.a * spawn * mix(0.65, 1.2, clamp(pCloud * 0.18, 0.0, 1.0));
          // Atlas RGB is prelit fluff; mix with scene lighting later.
          float atlLum = max(max(atl.r, atl.g), atl.b);
          pCol = mix(brightTint * 0.55, brightTint, clamp(atlLum * 1.3, 0.0, 1.0));
          pCol = mix(pCol, darkTint * brightTint, (1.0 - atlLum) * 0.55);
        } else {
          pAlpha = cloudFluffyPuffAlpha(local, seed, q) * spawn
            * mix(0.60, 1.20, clamp(pCloud * 0.18, 0.0, 1.0));
          // Procedural shade: bright top, soft dark underside (photo puff look).
          float topLit = clamp(0.55 - local.y * 0.85 + cloudFluffNoise(local, seed + 1.7) * 0.2, 0.0, 1.0);
          pCol = mix(brightTint * darkTint * 0.85, brightTint * 1.15, topLit);
        }

        pAlpha *= ds;
        if (pAlpha < 0.01)
          continue;

        // Over-operator: overlapping fluff builds volume; gaps stay sky.
        float oneMinus = 1.0 - cover;
        cover = cover + pAlpha * oneMinus;
        colAccum += pCol * pAlpha * oneMinus;
        colW += pAlpha * oneMinus;
        lightBias += pAlpha * clamp(0.55 - local.y, 0.0, 1.0);
        densAccum += pCloud * pAlpha;

        // Soft precip wisps (smoke-like streaks), not block columns.
        if (pPrecip > 0.012 && cloudPartHash11(cellId + 8.8) < smoothstep(0.01, 0.22, pPrecip)) {
          vec2 streakLocal = vec2(local.x * 2.8, local.y * 0.55);
          float streak = exp(-dot(streakLocal, streakLocal) * 2.2)
            * smoothstep(0.01, 0.20, pPrecip);
          precipCover = precipCover + streak * (1.0 - precipCover) * 0.7;
        }
      }
    }
  }

  float particleCover = clamp(cover, 0.0, 1.0);
  float precipParticle = clamp(precipCover, 0.0, 1.0);
  outShade.particleCover = particleCover;
  outShade.precipSoft = precipParticle;
  outShade.billow = particleCover;

  float softMul = mix(1.05, 0.70, clamp((soft - 0.5) / 1.5, 0.0, 1.0));
  float opacity = pow(particleCover, softMul);
  opacity = max(opacity, pow(precipParticle, softMul) * 0.75);
  if (opacity < 0.02)
    opacity = 0.0;
  outShade.opacity = clamp(opacity, 0.0, 1.0);

  outShade.visualWeight = max(particleCover * 8.0 * ds, 0.0);

  float litSmooth = smoothstep(0.02, 0.30, lit);
  float partLit = cover > 1e-4 ? clamp(lightBias / max(cover, 1e-4), 0.0, 1.0) : 0.5;
  float thick = smoothstep(0.12, 0.70, particleCover);

  vec3 baseCol = colW > 1e-4 ? (colAccum / colW) : brightTint;
  // Scene light response on top of puff self-shading.
  vec3 bright = baseCol * mix(0.90, 1.22, partLit * litSmooth * dayMask);
  vec3 dark = mix(darkTint, vec3(0.28, 0.34, 0.46), 0.50);
  float shadeAmt = (1.0 - partLit) * thick * mix(0.40, 1.0, cloudShadowStrength);
  shadeAmt = max(shadeAmt, (1.0 - litSmooth) * thick * cloudShadowStrength * 0.80);
  shadeAmt = max(shadeAmt, precipParticle * thick * 0.45);

  vec3 albedo = mix(bright, bright * dark, shadeAmt);
  albedo = mix(albedo, brightTint * vec3(1.16, 1.10, 1.04),
    partLit * litSmooth * dayMask * thick * 0.35);

  outShade.albedo = clamp(albedo, 0.0, 1.55);
  return outShade;
}
