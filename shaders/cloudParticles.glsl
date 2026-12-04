// Display-only soft particle / photographic cloud look.
// Target: soft cauliflower tops, dark flat bases, feathered edges — not sim-cell pixels.
// Reads simulation cloud/precip — never writes back.
//
// Requires uniforms from the including display shader:
//   noiseTex, waterTex, texelSize, resolution, visualQuality, iterNum,
//   cloudShadowStrength, view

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

float cloudPartSoftDisk(vec2 delta, float radius)
{
  float r = max(radius, 1e-4);
  float d = length(delta) / r;
  return clamp(exp(-d * d * 2.4) + exp(-d * d * 0.55) * 0.42, 0.0, 1.0);
}

float cloudPartFBM(vec2 worldPos, float time, float quality)
{
  vec2 uv = worldPos * vec2(0.0024, 0.0028) + vec2(time * 0.00032, time * 0.00024);
  float n0 = texture(noiseTex, uv * 0.09 + 0.21).r;
  float n1 = texture(noiseTex, uv * 0.32 + 4.13).r;
  float n2 = quality >= 0.45 ? texture(noiseTex, uv * 0.95 + 8.47).r : n1;
  float n3 = quality >= 0.65 ? texture(noiseTex, uv * 2.20 + 12.9).r : n2;
  float n4 = quality >= 0.85 ? texture(noiseTex, uv * 4.80 + 21.3).r : n3;
  return n0 * 0.40 + n1 * 0.28 + n2 * 0.16 + n3 * 0.10 + n4 * 0.06;
}

float cloudPartRidge(vec2 worldPos, float time, float quality)
{
  float n = cloudPartFBM(worldPos * 1.45 + 9.1, time * 0.9, quality);
  return 1.0 - abs(n * 2.0 - 1.0);
}

// Wide soft density reconstruction — kills stair-step cell edges by spilling
// cloud mass several cells into clear air (display-only).
vec2 cloudWideSoftFields(vec2 cloudUV, float quality)
{
  // x = cloud liquid, y = precip
  float c0 = smoothCloudWater(waterTex, cloudUV, resolution);
  float p0 = texture(waterTex, cloudUV)[PRECIPITATION];
  if (quality < 0.35)
    return vec2(c0, p0);

  // Separable-ish diamond + diagonals. Radius grows with quality.
  float reach = mix(1.4, 3.6, clamp(quality, 0.0, 1.0));
  vec2 px = texelSize * reach;

  float cAcc = c0 * 2.2;
  float pAcc = p0 * 2.2;
  float wSum = 2.2;

  // Cross
  vec2 o1 = vec2(px.x, 0.0);
  vec2 o2 = vec2(0.0, px.y);
  vec2 o3 = vec2(px.x * 1.7, 0.0);
  vec2 o4 = vec2(0.0, px.y * 1.7);

  float wNear = 1.15;
  float wFar = 0.55;
  float wDiag = 0.70;

  #define CLOUD_SOFT_TAP(off, wt) \
  { \
    vec2 u = clamp(cloudUV + (off), vec2(0.001), vec2(0.999)); \
    float c = smoothCloudWater(waterTex, u, resolution); \
    float p = texture(waterTex, u)[PRECIPITATION]; \
    cAcc += c * (wt); pAcc += p * (wt); wSum += (wt); \
  }

  CLOUD_SOFT_TAP(o1, wNear)
  CLOUD_SOFT_TAP(-o1, wNear)
  CLOUD_SOFT_TAP(o2, wNear)
  CLOUD_SOFT_TAP(-o2, wNear)
  CLOUD_SOFT_TAP(o3, wFar)
  CLOUD_SOFT_TAP(-o3, wFar)
  CLOUD_SOFT_TAP(o4, wFar)
  CLOUD_SOFT_TAP(-o4, wFar)

  if (quality >= 0.55) {
    vec2 d1 = vec2(px.x, px.y) * 1.15;
    vec2 d2 = vec2(px.x, -px.y) * 1.15;
    CLOUD_SOFT_TAP(d1, wDiag)
    CLOUD_SOFT_TAP(-d1, wDiag)
    CLOUD_SOFT_TAP(d2, wDiag)
    CLOUD_SOFT_TAP(-d2, wDiag)
  }

  #undef CLOUD_SOFT_TAP

  return vec2(cAcc, pAcc) / max(wSum, 1e-5);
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
  outShade.precipSoft = max(precip, 0.0);

  float q = clamp(visualQuality, 0.0, 1.0);
  float ds = max(densScale, 0.01);

  // Domain-warp the sample UV so silhouettes aren't axis-aligned to the grid.
  float warpN0 = cloudPartFBM(worldPos * 0.55 + 3.7, iterNum * 0.7, q);
  float warpN1 = cloudPartFBM(worldPos * 0.55 + 11.2, iterNum * 0.65, q);
  float warpAmp = mix(1.2, 2.8, q); // in sim-cells
  vec2 warpedUV = cloudUV + vec2(warpN0 - 0.5, warpN1 - 0.5) * texelSize * warpAmp;
  warpedUV = clamp(warpedUV, vec2(0.001), vec2(0.999));

  // Wide soft fields kill pixel stairs; warp breaks rectangular outlines.
  vec2 softFields = cloudWideSoftFields(warpedUV, q);
  float dens = max(mix(max(cloudwater, 0.0), softFields.x, 0.92), 0.0);
  float precipSoft = max(mix(max(precip, 0.0), softFields.y, 0.88), 0.0);
  outShade.precipSoft = precipSoft;

  float presence = smoothstep(0.002, 0.10, dens);

  // --- Soft particle lattice: disks spill across cell boundaries ---
  float zoomNorm = clamp(view[2] / max(resolution.x, 1.0), 0.0, 1.0);
  // Larger particles = softer, less pixel-like. Zoom-in still keeps some grain.
  float cellPx = mix(4.8, 2.2, clamp(q, 0.0, 1.0));
  cellPx *= mix(1.25, 0.90, smoothstep(0.0015, 0.012, zoomNorm));

  vec2 grid = worldPos / max(cellPx, 1e-3);
  vec2 baseCell = floor(grid);
  float cover = 0.0;
  float lightBias = 0.0;

  int extent = q >= 0.50 ? 2 : 1;
  for (int oy = -2; oy <= 2; oy++) {
    if (oy < -extent || oy > extent) continue;
    for (int ox = -2; ox <= 2; ox++) {
      if (ox < -extent || ox > extent) continue;

      vec2 cellId = baseCell + vec2(float(ox), float(oy));
      vec2 rnd = cloudPartHash22(cellId + vec2(17.1, 9.3));
      vec2 drift = vec2(
        sin(iterNum * 0.009 + rnd.x * 6.28) * 0.14,
        cos(iterNum * 0.007 + rnd.y * 6.28) * 0.12);
      vec2 center = cellId + rnd * 0.88 + drift;

      // Sample density at the particle center so cloudy neighbors spill soft
      // disks into this fragment (the key anti-pixel fix).
      vec2 pWorld = center * cellPx;
      vec2 pUV = clamp(pWorld * texelSize, vec2(0.001), vec2(0.999));
      float pDens = smoothCloudWater(waterTex, pUV, resolution);
      // Cheap presence gate — skip empty neighbor particles.
      if (pDens < 0.004 && dens < 0.004)
        continue;

      vec2 delta = grid - center;
      float sizeMul = mix(0.85, 2.15, clamp(pDens * 0.18 + rnd.y * 0.40, 0.0, 1.0));
      // Extra soft halo so edges feather like the photo reference.
      float disk = cloudPartSoftDisk(delta, sizeMul);
      float amp = mix(0.70, 1.45, clamp(pDens * 0.20, 0.0, 1.0));
      float w = disk * smoothstep(0.003, 0.12, pDens) * amp;
      cover += w;
      lightBias += w * (0.45 + 0.55 * clamp(0.55 - delta.y, 0.0, 1.0));

      // Second particle in denser cores.
      if (pDens > 0.18 && cloudPartHash11(cellId + 31.7) > 0.40) {
        vec2 rnd2 = cloudPartHash22(cellId + vec2(41.2, 7.9));
        vec2 c2 = cellId + rnd2 * 0.80 + drift * 0.55;
        vec2 d2 = grid - c2;
        float s2 = mix(0.75, 1.90, clamp(pDens * 0.18 + rnd2.y * 0.35, 0.0, 1.0));
        float w2 = cloudPartSoftDisk(d2, s2) * smoothstep(0.003, 0.12, pDens) * amp * 0.80;
        cover += w2;
        lightBias += w2 * (0.45 + 0.55 * clamp(0.55 - d2.y, 0.0, 1.0));
      }
    }
  }

  float particleCover = clamp(cover * 0.38, 0.0, 1.65);
  outShade.particleCover = particleCover;

  float fbm = cloudPartFBM(worldPos, iterNum, q);
  float ridge = cloudPartRidge(worldPos, iterNum, q);
  outShade.billow = ridge;

  // Strong cauliflower silhouette: ridged lobes + FBM erosion on the soft field.
  float edgeBreak = (fbm - 0.50) * 0.42 * presence;
  float lobePush = (ridge - 0.40) * 0.30 * presence
    * (1.0 - smoothstep(0.50, 0.95, presence));
  float visualDensity = max(dens + edgeBreak + lobePush, 0.0);

  // Particles define the body. Soft-blurred density provides mass; particle
  // cover feathers edges so nothing snaps to a cell rectangle.
  float particulate = clamp(particleCover, 0.0, 1.55);
  // Empty of particles but still soft density → faint mist (photo wisps).
  particulate = max(particulate, smoothstep(0.02, 0.18, dens) * 0.35);
  particulate *= mix(0.78, 1.28, ridge);
  visualDensity *= clamp(particulate, 0.0, 1.35);

  float cloudWeight = max(visualDensity * 12.5 * ds, 0.0);
  outShade.visualWeight = cloudWeight;

  float opacity = clamp(1.0 - (1.0 / (1.0 + cloudWeight)), 0.0, 1.0);
  // Higher softness → more feathered edges (photo look).
  float softPow = 1.0 / clamp(soft * 1.35, 0.20, 3.0);
  opacity = pow(opacity, softPow);

  // Feather the rim harder — kill hard cell outlines.
  float rim = presence * (1.0 - smoothstep(0.18, 0.78, opacity));
  float wisp = (cloudPartFBM(worldPos * 2.4 + 5.0, iterNum * 1.05, q) - 0.5) * 0.28 * rim;
  wisp += (ridge - 0.5) * 0.16 * rim;
  opacity = clamp(opacity + wisp, 0.0, 1.0);

  // Soft particle coverage itself as alpha near edges.
  float softEdge = particleCover * smoothstep(0.002, 0.08, dens);
  opacity = max(opacity, softEdge * 0.42);
  // Extra edge feather: never allow a hard 0/1 snap at cell boundaries.
  opacity *= smoothstep(0.0, 0.08, opacity + softEdge * 0.25);
  outShade.opacity = clamp(opacity, 0.0, 1.0);

  // --- Photographic albedo: bright cauliflower top, dark flat base ---
  float densBright = 1.0 / (visualDensity * 0.0045 + 1.0);
  vec3 baseAlbedo = densBright * brightTint;

  float mottling = ((fbm - 0.5) * 0.10 + (ridge - 0.5) * 0.12)
    * smoothstep(0.04, 0.40, visualDensity) * dayMask;
  baseAlbedo *= (1.0 + mottling);

  float thickMask = smoothstep(0.18, 0.78, opacity);
  float litSmooth = smoothstep(0.02, 0.28, lit);
  float inShadow = (1.0 - litSmooth) * thickMask;

  vec3 albedo = mix(baseAlbedo, baseAlbedo * darkTint, inShadow * cloudShadowStrength);

  // Particle-top highlights (sunlit cauliflower).
  float partLit = cover > 1e-4 ? clamp(lightBias / cover, 0.0, 1.0) : 0.0;
  albedo = mix(albedo, brightTint * vec3(1.18, 1.12, 1.04),
    partLit * litSmooth * dayMask * 0.48 * thickMask * mix(0.7, 1.25, ridge));

  // Vertical structure from soft density gradient.
  float below = smoothCloudWater(waterTex, warpedUV - vec2(0.0, texelSize.y * 1.5), resolution);
  float above = smoothCloudWater(waterTex, warpedUV + vec2(0.0, texelSize.y * 1.5), resolution);
  float vertGrad = above - below;

  // Tower tops: bright white like the photo.
  float tower = smoothstep(0.004, 0.045, vertGrad)
    * smoothstep(0.04, 0.40, visualDensity)
    * litSmooth * dayMask;
  tower *= mix(0.70, 1.35, ridge);
  albedo = mix(albedo, brightTint * vec3(1.22, 1.16, 1.06), tower * 0.58);

  // Flat dark base under the tower.
  float baseShade = smoothstep(0.0, -0.030, -vertGrad) * thickMask
    * smoothstep(0.03, 0.35, visualDensity);
  float lowInColumn = 1.0 - smoothstep(0.10, 0.48, cloudUV.y);
  baseShade *= mix(0.45, 1.0, lowInColumn);
  // Also darken when precip hangs under the cloud (photo microburst look).
  baseShade = max(baseShade, smoothstep(0.04, 0.28, precipSoft) * thickMask * 0.55);
  vec3 baseCool = vec3(0.28, 0.34, 0.46);
  albedo = mix(albedo, albedo * mix(darkTint, baseCool, 0.65), baseShade * 0.78);

  // Storm core charcoal (never pure black).
  float stormCore = max(inShadow, baseShade * 0.7) * smoothstep(0.08, 0.50, visualDensity) * thickMask;
  vec3 stormTint = mix(darkTint, vec3(0.32, 0.38, 0.50), 0.55);
  albedo = mix(albedo, baseAlbedo * stormTint, stormCore * 0.55);

  outShade.albedo = clamp(albedo, 0.0, 1.55);
  return outShade;
}
