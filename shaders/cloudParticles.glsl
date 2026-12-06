// Smoke-style cloud particles. Many soft sprites spawn on cloudy cells.
// Each sprite has its own round outline, so the edge is the sprite edge
// and not a texture clipped by the sim cloud mask. Sprites do not rotate,
// scroll, or share a basemap.
//
// Requires: waterTex, texelSize, resolution, visualQuality, view,
//           cloudShadowStrength, CLOUD / PRECIPITATION.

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

// Symmetric soft disk. local is in units of the sprite radius (edge = 1).
float cloudFluffyPuffAlpha(vec2 local, float seed)
{
  float r2 = dot(local, local);
  if (r2 > 1.0)
    return 0.0;
  return exp(-r2 * 2.15) * smoothstep(1.0, 0.12, r2);
}

// 8 taps on a circle so a cloud just off this pixel is not missed
// (a wide cross was sampling past small clouds and hard-cutting the edge).
void cloudMoistureHalo(vec2 uv, float reachPx, out float densMax, out float precMax)
{
  densMax = 0.0;
  precMax = 0.0;
  float reach = max(reachPx, 1.5);
  vec2 ax = vec2(texelSize.x * reach, 0.0);
  vec2 ay = vec2(0.0, texelSize.y * reach);
  vec2 dg = texelSize * reach * 0.7071;
  vec4 t;
  t = texture(waterTex, clamp(uv + ax, vec2(0.001), vec2(0.999)));
  densMax = max(densMax, t[CLOUD]);
  precMax = max(precMax, t[PRECIPITATION]);
  t = texture(waterTex, clamp(uv - ax, vec2(0.001), vec2(0.999)));
  densMax = max(densMax, t[CLOUD]);
  precMax = max(precMax, t[PRECIPITATION]);
  t = texture(waterTex, clamp(uv + ay, vec2(0.001), vec2(0.999)));
  densMax = max(densMax, t[CLOUD]);
  precMax = max(precMax, t[PRECIPITATION]);
  t = texture(waterTex, clamp(uv - ay, vec2(0.001), vec2(0.999)));
  densMax = max(densMax, t[CLOUD]);
  precMax = max(precMax, t[PRECIPITATION]);
  t = texture(waterTex, clamp(uv + vec2(dg.x, dg.y), vec2(0.001), vec2(0.999)));
  densMax = max(densMax, t[CLOUD]);
  precMax = max(precMax, t[PRECIPITATION]);
  t = texture(waterTex, clamp(uv + vec2(-dg.x, dg.y), vec2(0.001), vec2(0.999)));
  densMax = max(densMax, t[CLOUD]);
  precMax = max(precMax, t[PRECIPITATION]);
  t = texture(waterTex, clamp(uv + vec2(dg.x, -dg.y), vec2(0.001), vec2(0.999)));
  densMax = max(densMax, t[CLOUD]);
  precMax = max(precMax, t[PRECIPITATION]);
  t = texture(waterTex, clamp(uv + vec2(-dg.x, -dg.y), vec2(0.001), vec2(0.999)));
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

  // Small lattice: many smoke sprites, not one texture across the cloud.
  float cellPx = mix(5.2, 3.6, q);

  float dens = max(cloudwater, 0.0);
  float prec = max(precip, 0.0);

  // Sprite radius in sim pixels. Empty pixels inside this distance still draw.
  float spriteReach = cellPx * 1.45;
  if (dens < 0.006 && prec < 0.01) {
    float ringD = 0.0;
    float ringP = 0.0;
    cloudMoistureHalo(cloudUV, spriteReach, ringD, ringP);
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

      // Stable offset. It does not spin or follow the camera.
      vec2 center = cellId + 0.5 + (rj - 0.5) * 0.80;
      vec2 centerUV = clamp((center * cellPx) * texelSize, vec2(0.001), vec2(0.999));
      vec4 moist = texture(waterTex, centerUV);
      float cDens = max(moist[CLOUD], 0.0);
      float cPrec = max(moist[PRECIPITATION], 0.0);
      float cSpawn = smoothstep(0.004, 0.20, cDens);
      float cPSpawn = smoothstep(0.008, 0.22, cPrec);
      if (cSpawn < 0.02 && cPSpawn < 0.02)
        continue;

      float cull = cloudPartHash11(cellId + seed);
      if (cull > mix(0.40, 1.01, max(cSpawn, cPSpawn * 0.40)))
        continue;

      vec2 delta = grid - center;
      // Stay under ~1.45 cells so the 3x3 loop still contains the sprite.
      float radius = mix(1.05, 1.38, clamp(rj.y * 0.65 + cDens * 0.15, 0.0, 1.0));
      vec2 local = delta / radius;
      float pAlpha = cloudFluffyPuffAlpha(local, seed) * cSpawn * ds
        * mix(0.80, 1.15, clamp(cDens * 0.16, 0.0, 1.0));
      if (pAlpha < 0.01)
        continue;

      cover += pAlpha * (1.0 - cover);
      float topFace = clamp(0.40 + local.y * 0.90, 0.0, 1.0);
      topAcc += pAlpha * topFace;
      topW += pAlpha;

      if (cPSpawn > 0.06) {
        vec2 veilLocal = vec2(local.x * 0.9, (local.y + 0.75) * 0.55);
        float veil = exp(-dot(veilLocal, veilLocal) * 1.4) * cPSpawn;
        precipCover += veil * (1.0 - precipCover) * 0.45;
      }
    }
  }

  float particleCover = clamp(cover, 0.0, 1.0);
  float precipParticle = clamp(precipCover, 0.0, 1.0);
  outShade.particleCover = particleCover;
  outShade.precipSoft = precipParticle;
  outShade.billow = particleCover;

  float softMul = mix(0.95, 0.75, clamp((soft - 0.5) / 1.5, 0.0, 1.0));
  float opacity = pow(max(particleCover, 0.0), softMul);
  opacity = max(opacity, pow(precipParticle, softMul) * 0.40);
  if (opacity < 0.012)
    opacity = 0.0;
  outShade.opacity = clamp(opacity, 0.0, 1.0);
  outShade.visualWeight = max(particleCover * 8.0 * ds, 0.0);

  float litSmooth = smoothstep(0.04, 0.55, lit);
  float sunI = litSmooth * clamp(dayMask, 0.0, 1.0);
  float top = topW > 1e-4 ? clamp(topAcc / topW, 0.0, 1.0) : 0.5;

  vec3 topCol = brightTint * vec3(0.98, 0.98, 0.97);
  vec3 baseCol = mix(vec3(0.52, 0.56, 0.62), darkTint, 0.10);
  float lightAmt = smoothstep(0.08, 0.88, top);
  lightAmt = mix(lightAmt * 0.64, lightAmt, sunI);
  vec3 albedo = mix(baseCol, topCol, lightAmt);
  float thick = smoothstep(0.12, 0.55, particleCover);
  float shadeAmt = (1.0 - top) * thick * mix(0.10, 0.34, clamp(cloudShadowStrength, 0.0, 1.0));
  shadeAmt = max(shadeAmt, (1.0 - sunI) * thick * 0.26);
  albedo = mix(albedo, albedo * vec3(0.88, 0.90, 0.94), shadeAmt);
  outShade.albedo = clamp(albedo, 0.0, 1.0);
  return outShade;
}
