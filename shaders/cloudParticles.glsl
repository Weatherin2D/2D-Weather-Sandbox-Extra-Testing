// Display-only cauliflower cloud puffs.
// Each puff is a cluster of spheres, lit by the sim sun (half-lambert, skylight,
// silver rim) with cheap self-shadow toward the light. Puff reach stays inside
// the 3x3 neighbourhood so edges are not clipped. Rain veils get wind-slanted
// streaks; the cloud body itself does not scroll or warp.
//
// Requires: waterTex, texelSize, resolution, visualQuality, view, iterNum,
//           sunAngle, sunAzimuth, cloudShadowStrength,
//           and the CLOUD / PRECIPITATION channel macros.

#ifndef CLOUD_RAIN_STREAKS
#define CLOUD_RAIN_STREAKS 1
#endif
#ifndef CLOUD_RAIN_SPEED
#define CLOUD_RAIN_SPEED 0.30
#endif
#ifndef CLOUD_RAIN_SPACING
#define CLOUD_RAIN_SPACING 0.55
#endif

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

// Legacy gaussian puff — kept so any other caller still compiles.
float cloudFluffyPuffAlpha(vec2 local, float seed)
{
  float r2 = dot(local, local);
  if (r2 > 1.65)
    return 0.0;

  vec2 h0 = cloudPartHash22(vec2(seed, seed * 2.17));
  vec2 h1 = cloudPartHash22(vec2(seed * 1.31, seed * 4.17));
  vec2 h2 = cloudPartHash22(vec2(seed * 2.09, seed * 0.71));

  vec2 l0 = local;
  vec2 l1 = local - (h0 - 0.5) * 0.40;
  vec2 l2 = local - (h1 - 0.5) * 0.48;
  vec2 l3 = local - (h2 - 0.5) * 0.34;

  float blob = exp(-dot(l0, l0) * 1.50) * 1.00
             + exp(-dot(l1, l1) * 2.10) * 0.60
             + exp(-dot(l2, l2) * 2.35) * 0.46
             + exp(-dot(l3, l3) * 2.70) * 0.34;

  float feather = smoothstep(1.65, 0.12, r2);
  float alpha = blob * feather;
  alpha = smoothstep(0.0, 0.55, alpha);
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

// Core sphere plus satellites. Accumulates union coverage, the two nearest
// surface heights (for creases), and the normal of the nearest surface.
void cloudPuffLobes(
  vec2 local, float seed, float depthBias, float weight, int lobeCount,
  inout float cover, inout float bestH, inout float secondH, inout vec3 bestN)
{
  float depthW = mix(0.55, 1.0, clamp(weight, 0.0, 1.0));

  for (int k = 0; k < 5; k++) {
    if (k >= lobeCount)
      break;

    float fk = float(k);
    vec2 hk = cloudPartHash22(vec2(seed * 7.13 + fk * 12.9898, seed * 3.77 + fk * 78.233));

    vec2 c = vec2(0.0);
    float rr = 0.60;
    float zb = 0.0;
    if (k > 0) {
      c = (hk - 0.5) * vec2(1.04, 0.90);
      c.y += 0.10;
      rr = mix(0.28, 0.44, fract(hk.x * 13.7 + hk.y * 7.1));
      zb = fract(hk.x * 5.3 + hk.y * 11.7) * 0.18;
    }

    vec2 d = (local - c) / rr;
    float d2 = dot(d, d);
    if (d2 >= 1.0)
      continue;

    float a = clamp((1.0 - smoothstep(0.50, 1.0, d2)) * weight, 0.0, 1.0);
    cover += a * (1.0 - cover);

    if (a > 0.10) {
      float z = sqrt(max(1.0 - d2, 0.0));
      float h = (z * rr + zb + depthBias) * depthW;
      if (h > bestH) {
        secondH = bestH;
        bestH = h;
        bestN = vec3(d, z);
      } else if (h > secondH) {
        secondH = h;
      }
    }
  }
}

// Falling, wind-slanted streaks in 0..1. Phase is wrapped so a large iterNum
// does not quantize fract() and freeze the drops.
float cloudRainStreaks(vec2 worldPos, vec2 windVel, float cellPx)
{
  float slant = clamp(windVel.x * 0.25, -0.6, 0.6);
  float spacing = max(cellPx * CLOUD_RAIN_SPACING, 3.0);
  float cu = (worldPos.x + slant * worldPos.y) / spacing;
  float col = floor(cu);
  float hc = cloudPartHash11(vec2(col, 17.0));

  float fx = abs(fract(cu) - 0.5) * 2.0;
  float line = 1.0 - smoothstep(0.10, 0.70, fx);

  float phase = mod(iterNum, 1024.0);
  float fall = (worldPos.y + phase * CLOUD_RAIN_SPEED * (0.8 + 0.4 * hc))
             / max(cellPx * 2.5, 1e-3) + hc * 9.0;
  float t = fract(fall);
  float drop = smoothstep(0.0, 0.05, t) * (1.0 - smoothstep(0.05, 0.40, t));
  return line * drop;
}

// Sim sun in the side view: x = right, y = up, z = toward the viewer.
vec3 cloudSunDirection()
{
  float side = sin(sunAngle) * sin(sunAzimuth);
  float up = cos(sunAngle);
  return normalize(vec3(side, up, 0.48));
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

  // Cell size keeps a puff inside ~1 cell so the 3x3 neighbourhood is exact.
  float cellPx = mix(8.0, 5.4, q);
  cellPx *= mix(1.08, 0.94, smoothstep(0.0015, 0.015, zoomNorm));
  int lobeCount = (q > 0.5) ? 5 : 3;

  float dens = max(cloudwater, 0.0);
  float prec = max(precip, 0.0);

  if (dens < 0.006 && prec < 0.01) {
    float ringD = 0.0;
    float ringP = 0.0;
    cloudMoistureRing4(cloudUV, cellPx * 1.7, ringD, ringP);
    if (ringD < 0.006 && ringP < 0.01)
      return outShade;
  }

  vec2 grid = worldPos / max(cellPx, 1e-3);
  vec2 baseCell = floor(grid);

  vec3 L = cloudSunDirection();
  vec2 Lxy = L.xy / max(length(L.xy), 1e-3);

  float cover = 0.0;
  float precipCover = 0.0;
  float shadowTau = 0.0;
  float bestH = 0.0;
  float secondH = 0.0;
  vec3 bestN = vec3(0.0, 0.0, 1.0);

  for (int oy = -1; oy <= 1; oy++) {
    for (int ox = -1; ox <= 1; ox++) {
      vec2 cellId = baseCell + vec2(float(ox), float(oy));
      vec2 rj = cloudPartHash22(cellId + vec2(19.7, 7.3));
      float seed = rj.x + rj.y * 0.73;

      vec2 center = cellId + 0.5 + (rj - 0.5) * 0.60;
      vec2 centerWorld = center * cellPx;
      vec2 centerUV = clamp(centerWorld * texelSize, vec2(0.001), vec2(0.999));
      vec4 moist = texture(waterTex, centerUV);
      float cDens = max(moist[CLOUD], 0.0);
      float cPrec = max(moist[PRECIPITATION], 0.0);
      float cSpawn = smoothstep(0.005, 0.18, cDens);
      float cPSpawn = smoothstep(0.008, 0.20, cPrec);
      if (cSpawn < 0.015 && cPSpawn < 0.015)
        continue;

      float cull = cloudPartHash11(cellId + seed);
      if (cull > mix(0.25, 1.01, max(cSpawn, cPSpawn * 0.55)))
        continue;

      vec2 delta = grid - center;
      float radius = mix(0.78, 0.98, clamp(cDens * 0.20 + rj.y * 0.40, 0.0, 1.0));
      vec2 local = delta / radius;

      float w = cSpawn * ds * mix(0.70, 1.15, clamp(cDens * 0.15, 0.0, 1.0));

      if (w > 0.01) {
        vec2 s1 = (delta + Lxy * 0.45) / radius;
        vec2 s2 = (delta + Lxy * 0.95) / radius;
        float wc = min(w, 1.0);
        shadowTau += (1.0 - smoothstep(0.10, 1.0, dot(s1, s1))) * wc * 0.6;
        shadowTau += (1.0 - smoothstep(0.10, 1.0, dot(s2, s2))) * wc * 0.4;

        if (dot(local, local) < 1.46) {
          float depthBias = rj.x * 0.35;
          cloudPuffLobes(local, seed, depthBias, w, lobeCount,
                         cover, bestH, secondH, bestN);
        }
      }

      if (cPSpawn > 0.05) {
        vec2 streakLocal = vec2(local.x * 1.05, (local.y + 0.55) * 0.36);
        float veil = exp(-dot(streakLocal, streakLocal) * 1.15) * cPSpawn;
        precipCover += veil * (1.0 - precipCover) * 0.55;
      }
    }
  }

  // Nine neighbours can each add ~1 of optical depth; cap so bases darken
  // without the whole mass going black.
  shadowTau = min(shadowTau, 2.4);

  float particleCover = clamp(cover, 0.0, 1.0);
  float precipParticle = clamp(precipCover, 0.0, 1.0);

#if CLOUD_RAIN_STREAKS
  if (precipParticle > 0.02) {
    float streak = cloudRainStreaks(worldPos, windVel, cellPx);
    float amt = 0.7 * smoothstep(0.03, 0.30, precipParticle);
    precipParticle = clamp(precipParticle * mix(1.0, 0.40 + streak, amt), 0.0, 1.0);
  }
#endif

  outShade.particleCover = particleCover;
  outShade.precipSoft = precipParticle;
  outShade.billow = particleCover;

  float softMul = mix(0.95, 0.65, clamp((soft - 0.5) / 1.5, 0.0, 1.0));
  float opacity = pow(particleCover, softMul);
  opacity = max(opacity, pow(precipParticle, softMul) * 0.50);
  if (opacity < 0.015)
    opacity = 0.0;
  outShade.opacity = clamp(opacity, 0.0, 1.0);
  outShade.visualWeight = max(particleCover * 8.0 * ds, 0.0);

  float litSmooth = smoothstep(0.02, 0.30, lit);
  float sunI = litSmooth * dayMask;
  float thick = smoothstep(0.10, 0.65, particleCover);
  float shadowK = clamp(cloudShadowStrength, 0.0, 1.0);

  if (bestH > 0.0)
    bestN = normalize(bestN);

  float trans = exp(-shadowTau * 0.75);
  float selfShadow = mix(1.0, trans, mix(0.5, 1.0, shadowK));
  float direct = clamp(dot(bestN, L) * 0.60 + 0.40, 0.0, 1.0);
  float sky = 0.5 + 0.5 * bestN.y;
  float lightAmt = clamp(direct * selfShadow * sunI * 0.85 + sky * 0.30, 0.0, 1.0);

  float crease = (secondH > 0.05) ? (1.0 - smoothstep(0.0, 0.14, bestH - secondH)) : 0.0;

  vec2 nxy = bestN.xy;
  float nxyLen = length(nxy);
  vec2 nHoriz = nxyLen > 1e-4 ? (nxy / nxyLen) : vec2(0.0, 1.0);
  float facing = clamp(dot(nHoriz, Lxy), 0.0, 1.0);
  float rim = pow(clamp(1.0 - bestN.z, 0.0, 1.0), 2.0) * facing * trans;

  vec3 bright = brightTint * mix(0.90, 1.28, lightAmt);
  vec3 dark = mix(darkTint, vec3(0.38, 0.44, 0.55), 0.40);
  float shadeAmt = (1.0 - lightAmt) * thick * mix(0.28, 0.78, shadowK);
  shadeAmt = max(shadeAmt, (1.0 - litSmooth) * thick * shadowK * 0.60);
  shadeAmt = max(shadeAmt, precipParticle * (1.0 - lightAmt) * 0.22);

  vec3 albedo = mix(bright, bright * dark, shadeAmt);
  albedo *= 1.0 - crease * 0.30 * thick;
  albedo += brightTint * rim * sunI * 0.50;
  outShade.albedo = clamp(albedo, 0.0, 1.45);
  return outShade;
}
