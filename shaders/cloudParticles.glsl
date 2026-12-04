// Display-only soft particle / photographic cloud look (GPU-budgeted).
// Soft cauliflower edges without per-pixel TDR: early-outs, bilinear soft blur,
// hash particles with NO per-particle texture samples.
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

float cloudPartSoftDisk(vec2 delta, float radius)
{
  float r = max(radius, 1e-4);
  float d = length(delta) / r;
  return clamp(exp(-d * d * 2.2) + exp(-d * d * 0.50) * 0.40, 0.0, 1.0);
}

// Cheap 2-tap FBM (LOD adds at most one more). Shared across warp/detail.
float cloudPartFBM(vec2 worldPos, float time, float quality)
{
  vec2 uv = worldPos * vec2(0.0024, 0.0028) + vec2(time * 0.00032, time * 0.00024);
  float n0 = texture(noiseTex, uv * 0.10 + 0.21).r;
  float n1 = texture(noiseTex, uv * 0.38 + 4.13).r;
  float n = n0 * 0.62 + n1 * 0.38;
  if (quality >= 0.70)
    n = n * 0.72 + texture(noiseTex, uv * 1.15 + 8.47).r * 0.28;
  return n;
}

float cloudPartRidge(float fbmVal)
{
  return 1.0 - abs(fbmVal * 2.0 - 1.0);
}

// Single bilinear tap of cloud+precip (NOT Hermite — soft blur needs many taps cheaply).
vec2 cloudBilinearCP(vec2 uv)
{
  vec4 w = texture(waterTex, clamp(uv, vec2(0.001), vec2(0.999)));
  return vec2(max(w[CLOUD], 0.0), max(w[PRECIPITATION], 0.0));
}

// Wide soft density: ~5–9 bilinear taps total (was 50+ Hermite samples).
vec2 cloudWideSoftFields(vec2 cloudUV, float quality)
{
  vec2 c0 = cloudBilinearCP(cloudUV);
  if (quality < 0.30)
    return c0;

  float reach = mix(1.6, 3.2, clamp(quality, 0.0, 1.0));
  vec2 px = texelSize * reach;

  vec2 acc = c0 * 2.4;
  float wSum = 2.4;

  // 4-tap cross (always)
  acc += cloudBilinearCP(cloudUV + vec2( px.x, 0.0)) * 1.1;
  acc += cloudBilinearCP(cloudUV + vec2(-px.x, 0.0)) * 1.1;
  acc += cloudBilinearCP(cloudUV + vec2(0.0,  px.y)) * 1.1;
  acc += cloudBilinearCP(cloudUV + vec2(0.0, -px.y)) * 1.1;
  wSum += 4.4;

  // Far cross only when quality allows
  if (quality >= 0.55) {
    vec2 far = px * 1.85;
    acc += cloudBilinearCP(cloudUV + vec2( far.x, 0.0)) * 0.55;
    acc += cloudBilinearCP(cloudUV + vec2(-far.x, 0.0)) * 0.55;
    acc += cloudBilinearCP(cloudUV + vec2(0.0,  far.y)) * 0.55;
    acc += cloudBilinearCP(cloudUV + vec2(0.0, -far.y)) * 0.55;
    wSum += 2.2;
  }

  return acc / max(wSum, 1e-5);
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
  outShade.precipSoft = max(precip, 0.0);

  float q = clamp(visualQuality, 0.0, 1.0);
  float ds = max(densScale, 0.01);

  // Cheap reject: empty sky fragments skip all soft work.
  // Soft spill can still reach ~2–3 cells out, so peek neighbors once.
  float localHint = max(cloudwater, 0.0) + max(precip, 0.0) * 0.35;
  if (localHint < 0.0015) {
    vec2 peek = cloudBilinearCP(cloudUV + texelSize * vec2(1.8, 0.0))
      + cloudBilinearCP(cloudUV - texelSize * vec2(1.8, 0.0))
      + cloudBilinearCP(cloudUV + texelSize * vec2(0.0, 1.8))
      + cloudBilinearCP(cloudUV - texelSize * vec2(0.0, 1.8));
    if (peek.x + peek.y * 0.35 < 0.010)
      return outShade;
  }

  // One shared FBM for warp + billow (was many stacked FBM calls).
  float fbm = cloudPartFBM(worldPos, iterNum, q);
  float ridge = cloudPartRidge(cloudPartFBM(worldPos * 1.35 + 9.1, iterNum * 0.9, q));
  outShade.billow = ridge;

  float warpAmp = mix(1.0, 2.4, q);
  vec2 warpedUV = clamp(
    cloudUV + vec2(fbm - 0.5, ridge - 0.5) * texelSize * warpAmp,
    vec2(0.001), vec2(0.999));

  vec2 softFields = cloudWideSoftFields(warpedUV, q);
  float dens = max(mix(max(cloudwater, 0.0), softFields.x, 0.90), 0.0);
  float precipSoft = max(mix(max(precip, 0.0), softFields.y, 0.85), 0.0);
  outShade.precipSoft = precipSoft;

  if (dens < 0.0015 && precipSoft < 0.002)
    return outShade;

  float presence = smoothstep(0.002, 0.10, dens);

  // Hash particle lattice — shape only, no texture samples per particle.
  // Soft-blurred dens already spilled into clear air; particles feather it.
  float zoomNorm = clamp(view[2] / max(resolution.x, 1.0), 0.0, 1.0);
  float cellPx = mix(5.2, 2.6, clamp(q, 0.0, 1.0));
  cellPx *= mix(1.20, 0.92, smoothstep(0.0015, 0.012, zoomNorm));

  vec2 grid = worldPos / max(cellPx, 1e-3);
  vec2 baseCell = floor(grid);
  float cover = 0.0;
  float lightBias = 0.0;

  // 3x3 always; outer ring only at high quality (was 5x5 + texture taps).
  int extent = q >= 0.75 ? 2 : 1;
  for (int oy = -2; oy <= 2; oy++) {
    if (oy < -extent || oy > extent) continue;
    for (int ox = -2; ox <= 2; ox++) {
      if (ox < -extent || ox > extent) continue;

      vec2 cellId = baseCell + vec2(float(ox), float(oy));
      vec2 rnd = cloudPartHash22(cellId + vec2(17.1, 9.3));
      vec2 drift = vec2(
        sin(iterNum * 0.009 + rnd.x * 6.28) * 0.12,
        cos(iterNum * 0.007 + rnd.y * 6.28) * 0.10);
      vec2 center = cellId + rnd * 0.88 + drift;
      vec2 delta = grid - center;

      float sizeMul = mix(0.90, 2.05, clamp(dens * 0.18 + rnd.y * 0.40, 0.0, 1.0));
      float disk = cloudPartSoftDisk(delta, sizeMul);
      float amp = mix(0.75, 1.40, clamp(dens * 0.20, 0.0, 1.0));
      float w = disk * presence * amp;
      cover += w;
      lightBias += w * (0.45 + 0.55 * clamp(0.55 - delta.y, 0.0, 1.0));
    }
  }

  float particleCover = clamp(cover * 0.40, 0.0, 1.65);
  outShade.particleCover = particleCover;

  float edgeBreak = (fbm - 0.50) * 0.40 * presence;
  float lobePush = (ridge - 0.40) * 0.28 * presence
    * (1.0 - smoothstep(0.50, 0.95, presence));
  float visualDensity = max(dens + edgeBreak + lobePush, 0.0);

  float particulate = clamp(particleCover, 0.0, 1.55);
  particulate = max(particulate, smoothstep(0.02, 0.18, dens) * 0.38);
  particulate *= mix(0.80, 1.26, ridge);
  visualDensity *= clamp(particulate, 0.0, 1.35);

  float cloudWeight = max(visualDensity * 12.5 * ds, 0.0);
  outShade.visualWeight = cloudWeight;

  float opacity = clamp(1.0 - (1.0 / (1.0 + cloudWeight)), 0.0, 1.0);
  float softPow = 1.0 / clamp(soft * 1.35, 0.20, 3.0);
  opacity = pow(opacity, softPow);

  float rim = presence * (1.0 - smoothstep(0.18, 0.78, opacity));
  float wisp = (fbm - 0.5) * 0.26 * rim + (ridge - 0.5) * 0.14 * rim;
  opacity = clamp(opacity + wisp, 0.0, 1.0);

  float softEdge = particleCover * smoothstep(0.002, 0.08, dens);
  opacity = max(opacity, softEdge * 0.42);
  opacity *= smoothstep(0.0, 0.08, opacity + softEdge * 0.25);
  outShade.opacity = clamp(opacity, 0.0, 1.0);

  // Photographic albedo
  float densBright = 1.0 / (visualDensity * 0.0045 + 1.0);
  vec3 baseAlbedo = densBright * brightTint;
  float mottling = ((fbm - 0.5) * 0.10 + (ridge - 0.5) * 0.12)
    * smoothstep(0.04, 0.40, visualDensity) * dayMask;
  baseAlbedo *= (1.0 + mottling);

  float thickMask = smoothstep(0.18, 0.78, opacity);
  float litSmooth = smoothstep(0.02, 0.28, lit);
  float inShadow = (1.0 - litSmooth) * thickMask;
  vec3 albedo = mix(baseAlbedo, baseAlbedo * darkTint, inShadow * cloudShadowStrength);

  float partLit = cover > 1e-4 ? clamp(lightBias / cover, 0.0, 1.0) : 0.0;
  albedo = mix(albedo, brightTint * vec3(1.18, 1.12, 1.04),
    partLit * litSmooth * dayMask * 0.48 * thickMask * mix(0.7, 1.25, ridge));

  // Vertical structure: 2 bilinear taps (was 8 Hermite samples).
  float below = cloudBilinearCP(warpedUV - vec2(0.0, texelSize.y * 1.6)).x;
  float above = cloudBilinearCP(warpedUV + vec2(0.0, texelSize.y * 1.6)).x;
  float vertGrad = above - below;

  float tower = smoothstep(0.004, 0.045, vertGrad)
    * smoothstep(0.04, 0.40, visualDensity)
    * litSmooth * dayMask;
  tower *= mix(0.70, 1.35, ridge);
  albedo = mix(albedo, brightTint * vec3(1.22, 1.16, 1.06), tower * 0.58);

  float baseShade = smoothstep(0.0, -0.030, -vertGrad) * thickMask
    * smoothstep(0.03, 0.35, visualDensity);
  float lowInColumn = 1.0 - smoothstep(0.10, 0.48, cloudUV.y);
  baseShade *= mix(0.45, 1.0, lowInColumn);
  baseShade = max(baseShade, smoothstep(0.04, 0.28, precipSoft) * thickMask * 0.55);
  vec3 baseCool = vec3(0.28, 0.34, 0.46);
  albedo = mix(albedo, albedo * mix(darkTint, baseCool, 0.65), baseShade * 0.78);

  float stormCore = max(inShadow, baseShade * 0.7) * smoothstep(0.08, 0.50, visualDensity) * thickMask;
  vec3 stormTint = mix(darkTint, vec3(0.32, 0.38, 0.50), 0.55);
  albedo = mix(albedo, baseAlbedo * stormTint, stormCore * 0.55);

  outShade.albedo = clamp(albedo, 0.0, 1.55);
  return outShade;
}
