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

// Cloudlet: a fat core so neighbours overlap into a solid mass, plus small
// billows that only add lumps. Nothing in here cuts a hole.
float cloudFluffyPuffAlpha(vec2 local, float seed)
{
  vec2 p = vec2(local.x * 0.92, local.y);
  float r2 = dot(p, p);
  if (r2 > 1.35)
    return 0.0;

  vec2 h0 = cloudPartHash22(vec2(seed, seed * 2.17));
  vec2 h1 = cloudPartHash22(vec2(seed * 1.9, seed * 4.4));
  vec2 topL = p - vec2((h0.x - 0.5) * 0.42, 0.28);
  vec2 sideL = p - vec2((h1.x - 0.5) * 0.50, (h1.y - 0.5) * 0.18);

  float core = 1.0 - smoothstep(0.28, 1.22, r2);
  float billow = exp(-dot(topL, topL) * 2.8) * 0.55
               + exp(-dot(sideL, sideL) * 3.1) * 0.38;
  return clamp(core + billow * smoothstep(1.35, 0.40, r2), 0.0, 1.0);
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

  // Larger sprites. Radius in cell units stays inside the 3x3 neighborhood.
  float cellPx = mix(9.0, 6.4, q);

  float dens = max(cloudwater, 0.0);
  float prec = max(precip, 0.0);

  // Sprite radius in sim pixels. Empty pixels inside this distance still draw.
  float spriteReach = cellPx * 1.85;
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
      vec2 rj0 = cloudPartHash22(cellId + vec2(19.7, 7.3));
      vec2 rj1 = cloudPartHash22(cellId + vec2(4.2, 13.8));
      vec2 centerUV = clamp(((cellId + 0.5) * cellPx) * texelSize, vec2(0.001), vec2(0.999));
      vec4 moist = texture(waterTex, centerUV);
      float cDens = max(moist[CLOUD], 0.0);
      float cPrec = max(moist[PRECIPITATION], 0.0);
      // Wide ramp so a sprite fades in as moisture arrives and fades out as it leaves.
      float fade = smoothstep(0.0, 0.18, cDens);
      float cPSpawn = smoothstep(0.0, 0.22, cPrec);
      if (fade < 0.015 && cPSpawn < 0.015)
        continue;

      float solid = smoothstep(0.08, 0.16, cDens);
      for (int pi = 0; pi < 2; pi++) {
        vec2 rj = pi == 0 ? rj0 : rj1;
        float seed = rj.x + rj.y * 0.73 + float(pi) * 0.17;
        // Thin edges fade a sprite out instead of deleting it at a hard threshold.
        float keep = 1.0;
        if (solid < 0.5) {
          float gate = mix(0.55, 1.01, fade);
          keep = 1.0 - smoothstep(gate - 0.28, gate, cloudPartHash11(cellId + seed));
        }
        float appear = fade * keep;
        if (appear < 0.02 && cPSpawn < 0.02)
          continue;

        vec2 center = cellId + 0.5 + (rj - 0.5) * 0.70;
        vec2 delta = grid - center;
        // Grow toward full size as the sprite fades in.
        float radius = mix(1.25, 1.48, clamp(rj.y * 0.45 + solid * 0.55, 0.0, 1.0));
        radius *= mix(0.62, 1.0, appear);
        vec2 local = delta / radius;
        float pAlpha = cloudFluffyPuffAlpha(local, seed) * appear * ds;
        if (pAlpha < 0.008)
          continue;

        cover += pAlpha * (1.0 - cover);
        float topFace = clamp(0.35 + local.y * 1.05, 0.0, 1.0);
        topAcc += pAlpha * topFace;
        topW += pAlpha;

        if (cPSpawn > 0.08 && pi == 0) {
          vec2 veilLocal = vec2(local.x * 1.1, (local.y + 0.9) * 0.7);
          float veil = exp(-dot(veilLocal, veilLocal) * 1.6) * cPSpawn;
          precipCover += veil * (1.0 - precipCover) * 0.28;
        }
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
  if (opacity < 0.004)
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
