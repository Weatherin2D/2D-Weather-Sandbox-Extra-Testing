// Display-only soft particle cloud look (MeteoLab-inspired).
// Reads simulation cloud water — never writes back to simulation textures.
//
// Instead of filling each condensed cell as a solid white pixel, cloud mass is
// drawn as overlapping soft circular particles with cauliflower billow structure.
// Requires uniforms from the including display shader:
//   noiseTex, waterTex, texelSize, resolution, visualQuality, iterNum,
//   cloudShadowStrength, sunAngle

// Cheap 2D hash in [0,1]^2 — particle jitter / size seeds.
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

// Soft circular kernel (matches MeteoLab precip sprite softness).
float cloudPartSoftDisk(vec2 delta, float radius)
{
  float r = max(radius, 1e-4);
  float d = length(delta) / r;
  // Soft core + soft falloff — reads as a round particle, not a hard pixel.
  float core = exp(-d * d * 2.8);
  float halo = exp(-d * d * 0.85) * 0.35;
  return clamp(core + halo, 0.0, 1.0);
}

// Multi-octave detail from baked noiseTex (LOD-gated).
float cloudPartFBM(vec2 worldPos, float time, float quality)
{
  vec2 uv = worldPos * vec2(0.0026, 0.0030) + vec2(time * 0.00038, time * 0.00028);
  float n0 = texture(noiseTex, uv * 0.10 + 0.21).r;
  float n1 = texture(noiseTex, uv * 0.36 + 4.13).r;
  float n2 = quality >= 0.50 ? texture(noiseTex, uv * 1.05 + 8.47).r : n1;
  float n3 = quality >= 0.70 ? texture(noiseTex, uv * 2.35 + 12.9).r : n2;
  return n0 * 0.45 + n1 * 0.30 + n2 * 0.16 + n3 * 0.09;
}

// Ridged FBM for cauliflower / cumulus lobes (MeteoLab billow look).
float cloudPartRidge(vec2 worldPos, float time, float quality)
{
  float n = cloudPartFBM(worldPos * 1.40 + 9.1, time * 0.9, quality);
  return 1.0 - abs(n * 2.0 - 1.0);
}

struct CloudParticleShading {
  float visualWeight;
  float opacity;
  vec3 albedo;
  float particleCover;
  float billow;
};

// Build soft-particle cloud coverage + albedo from sim density (read-only).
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

  float q = clamp(visualQuality, 0.0, 1.0);
  float ds = max(densScale, 0.01);

  // Hermite-smoothed density for soft presence (avoids stair-step cells).
  float smoothD = smoothCloudWater(waterTex, cloudUV, resolution);
  float dens = max(mix(cloudwater, smoothD, 0.72), 0.0);
  float presence = smoothstep(0.004, 0.14, dens);

  // --- Soft particle lattice (display-only; no sim writeback) ---
  // Particle spacing in sim-pixels: denser when zoomed / high quality.
  float zoomNorm = clamp(view[2] / max(resolution.x, 1.0), 0.0, 1.0);
  float cellPx = mix(3.6, 1.55, clamp(q, 0.0, 1.0));
  cellPx *= mix(1.35, 0.85, smoothstep(0.0015, 0.012, zoomNorm));

  vec2 grid = worldPos / max(cellPx, 1e-3);
  vec2 baseCell = floor(grid);
  float cover = 0.0;
  float lightBias = 0.0;

  // 3x3 neighbor particles — enough overlap for continuous bodies without
  // looking like filled pixels. Quality gates the outer ring.
  int extent = q >= 0.55 ? 2 : 1;
  for (int oy = -2; oy <= 2; oy++) {
    if (oy < -extent || oy > extent)
      continue;
    for (int ox = -2; ox <= 2; ox++) {
      if (ox < -extent || ox > extent)
        continue;

      vec2 cellId = baseCell + vec2(float(ox), float(oy));
      vec2 rnd = cloudPartHash22(cellId + vec2(17.1, 9.3));
      // Slow drift so particles feel alive without tracking wind for every sprite.
      vec2 drift = vec2(
        sin(iterNum * 0.011 + rnd.x * 6.28) * 0.12,
        cos(iterNum * 0.009 + rnd.y * 6.28) * 0.10);
      vec2 center = cellId + rnd * 0.92 + drift;

      // Primary particle.
      {
        vec2 delta = grid - center;
        // Size grows with local density — sparse condensation = small soft disks.
        float sizeMul = mix(0.55, 1.55, clamp(dens * 0.22 + rnd.y * 0.35, 0.0, 1.0));
        float disk = cloudPartSoftDisk(delta, sizeMul);
        float localPresence = presence * smoothstep(0.003, 0.10, dens);
        float amp = mix(0.55, 1.25, clamp(dens * 0.18, 0.0, 1.0));
        float w = disk * localPresence * amp;
        cover += w;
        lightBias += w * (0.55 + 0.45 * clamp(0.5 - delta.y, 0.0, 1.0));
      }

      // Secondary particle in dense cells (fills gaps without solid fill).
      float secondary = dens > 0.08 ? cloudPartHash11(cellId + 31.7) : 1.0;
      if (dens > 0.25 && secondary > 0.45) {
        vec2 rnd2 = cloudPartHash22(cellId + vec2(41.2, 7.9));
        vec2 pCenter = cellId + rnd2 * 0.85 + drift * 0.6;
        vec2 delta = grid - pCenter;
        float sizeMul = mix(0.55, 1.55, clamp(dens * 0.22 + rnd2.y * 0.35, 0.0, 1.0));
        float disk = cloudPartSoftDisk(delta, sizeMul);
        float localPresence = presence * smoothstep(0.003, 0.10, dens);
        float amp = mix(0.55, 1.25, clamp(dens * 0.18, 0.0, 1.0));
        float w = disk * localPresence * amp * 0.85;
        cover += w;
        lightBias += w * (0.55 + 0.45 * clamp(0.5 - delta.y, 0.0, 1.0));
      }
    }
  }

  // Normalize particle coverage into a soft 0..~1.4 field.
  float particleCover = clamp(cover * 0.42, 0.0, 1.55);
  outShade.particleCover = particleCover;

  // Cauliflower / billow structure from ridged noise (MeteoLab-style towers).
  float fbm = cloudPartFBM(worldPos, iterNum, q);
  float ridge = cloudPartRidge(worldPos, iterNum, q);
  outShade.billow = ridge;

  // Edge erosion + lobe push so silhouettes aren't rectangular cells.
  float edgeBreak = (fbm - 0.48) * 0.28 * presence;
  float lobePush = (ridge - 0.42) * 0.18 * presence
    * (1.0 - smoothstep(0.55, 0.95, presence));
  float visualDensity = max(dens + edgeBreak + lobePush, 0.0);

  // Particle field modulates density: sparse condensation → soft disks;
  // dense cores → overlapping particles fill like a volumetric body.
  float particulate = mix(particleCover, max(particleCover, 0.85), smoothstep(0.12, 0.55, dens));
  // Ridged billows punch soft holes / create lobes inside the body.
  particulate *= mix(0.72, 1.22, ridge);
  visualDensity *= mix(0.35, 1.0, clamp(particulate, 0.0, 1.0));

  float cloudWeight = max(visualDensity * 13.6 * ds, 0.0);
  outShade.visualWeight = cloudWeight;

  float opacity = clamp(1.0 - (1.0 / (1.0 + cloudWeight)), 0.0, 1.0);
  opacity = pow(opacity, 1.0 / clamp(soft, 0.15, 2.5));
  // Extra particle-edge breakup so soft blobs don't merge into solid white slabs.
  float edgePresence = presence * (1.0 - smoothstep(0.35, 0.90, opacity));
  float wispBreak = (cloudPartFBM(worldPos * 2.1 + 5.0, iterNum * 1.1, q) - 0.5) * 0.20 * edgePresence;
  opacity = clamp(opacity + wispBreak, 0.0, 1.0);
  // Thin single-cell condensation: force soft particle alpha instead of a hard pixel.
  float sparseSoft = particleCover * smoothstep(0.004, 0.06, dens) * (1.0 - smoothstep(0.08, 0.35, dens));
  opacity = max(opacity, sparseSoft * 0.55);
  outShade.opacity = opacity;

  // Neutral reflectance for the existing finalLight pass.
  float densBright = 1.0 / (visualDensity * 0.0055 + 1.0);
  vec3 baseAlbedo = densBright * brightTint;

  // Per-particle mottling (soft grain, not grid pixels).
  float mottling = ((fbm - 0.5) * 0.12 + (ridge - 0.5) * 0.08)
    * smoothstep(0.05, 0.45, visualDensity) * dayMask;
  baseAlbedo *= (1.0 + mottling);

  float thickMask = smoothstep(0.22, 0.80, opacity);
  float litSmooth = smoothstep(0.03, 0.22, lit);
  float inShadow = (1.0 - litSmooth) * thickMask;

  vec3 albedo = mix(baseAlbedo, baseAlbedo * darkTint, inShadow * cloudShadowStrength);

  // Particle-top highlights — soft disks catch light on the upper edge.
  float partLit = 0.0;
  if (cover > 1e-4)
    partLit = clamp(lightBias / cover, 0.0, 1.0);
  albedo = mix(albedo, baseAlbedo * vec3(1.10, 1.07, 0.98), partLit * litSmooth * dayMask * 0.35 * thickMask);

  // Convective tower cue from vertical gradient (read-only).
  float below = smoothCloudWater(waterTex, cloudUV - vec2(0.0, texelSize.y), resolution);
  float above = smoothCloudWater(waterTex, cloudUV + vec2(0.0, texelSize.y), resolution);
  float vertGrad = above - below;
  float tower = smoothstep(0.006, 0.048, vertGrad)
    * smoothstep(0.05, 0.45, visualDensity)
    * litSmooth * dayMask;
  tower *= mix(0.75, 1.25, ridge);
  albedo = mix(albedo, baseAlbedo * vec3(1.12, 1.08, 0.98), tower * 0.42);

  // Cooler / darker bases.
  float baseShade = smoothstep(0.0, -0.035, -vertGrad) * thickMask
    * smoothstep(0.04, 0.38, visualDensity);
  albedo = mix(albedo, albedo * mix(darkTint, vec3(0.44, 0.50, 0.64), 0.55), baseShade * 0.55);

  // Storm core charcoal-blue (never pure black).
  float stormCore = inShadow * smoothstep(0.10, 0.58, visualDensity) * thickMask;
  vec3 stormTint = mix(darkTint, vec3(0.36, 0.42, 0.55), 0.48);
  albedo = mix(albedo, baseAlbedo * stormTint, stormCore * 0.50);

  // Anvil hint when precip sits high in dense cloud.
  float anvil = smoothstep(0.18, 0.52, visualDensity)
    * smoothstep(0.02, 0.22, precip)
    * smoothstep(0.32, 0.72, cloudUV.y)
    * dayMask;
  float anvilLum = dot(albedo, vec3(0.2126, 0.7152, 0.0722));
  albedo = mix(albedo, mix(vec3(anvilLum), albedo * vec3(0.90, 0.93, 1.02), 0.50), anvil * 0.35);

  outShade.albedo = clamp(albedo, 0.0, 1.45);
  return outShade;
}
