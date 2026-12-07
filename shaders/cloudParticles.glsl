// Volumetric cloud shading. The sim moisture is the volume: a smooth density
// field with a lighting normal, sun self-shadow, and a silver edge. No
// sprites, no basemap, no spinning texture.
//
// Requires: waterTex, texelSize, resolution, visualQuality, view, sunAngle,
//           sunAzimuth, cloudShadowStrength, CLOUD / PRECIPITATION.

// Air moisture only. Land reuses the CLOUD channel for sustained moisture and
// the ocean reuses it for salinity, so a wall cell must not read as cloud.
// X is wrapped (fract) so horizon-warp samples follow the repeating domain
// instead of clamping onto one edge column and smearing it across the view.
void cloudSample(vec2 uv, out float cloud, out float precip)
{
  cloud = 0.0;
  precip = 0.0;
  if (uv.y <= 0.0 || uv.y >= 1.0)
    return;
  vec2 u = vec2(fract(uv.x), clamp(uv.y, 0.001, 0.999));
  if (texture(wallTex, u)[DISTANCE] == 0)
    return;
  vec4 t = texture(waterTex, u);
  cloud = max(t[CLOUD], 0.0);
  precip = max(t[PRECIPITATION], 0.0);
}

vec3 cloudSunDirection()
{
  float side = sin(sunAngle) * sin(sunAzimuth);
  float up = max(cos(sunAngle), -0.2);
  return normalize(vec3(side, up, 0.62));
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

  float ds = max(densScale, 0.01);
  float zoomNorm = clamp(view[2] / max(resolution.x, 1.0), 0.0, 0.05);
  // Close views need several cells of feather or the cell step shows.
  // Far views stay tighter so a small cloud is not blurred away.
  float radPx = mix(4.5, 9.0, smoothstep(0.002, 0.02, zoomNorm));
  vec2 rad = texelSize * radPx;

  float dens = max(cloudwater, 0.0);
  float prec = max(precip, 0.0);
  if (cloudUV.y <= 0.0 || cloudUV.y >= 1.0) {
    dens = 0.0;
    prec = 0.0;
  }
  // Clear air does no extra fetches. Those taps on every sky pixel were
  // resetting the GPU at high resolution. The caller's sample is already blended.
  if (dens < 0.003 && prec < 0.006)
    return outShade;
  // Surface cells pack climate moisture / salinity in the CLOUD channel.
  if (texture(wallTex, vec2(fract(cloudUV.x), clamp(cloudUV.y, 0.001, 0.999)))[DISTANCE] == 0)
    return outShade;

  float dL = 0.0;
  float dR = 0.0;
  float dD = 0.0;
  float dU = 0.0;
  float pL = 0.0;
  float pR = 0.0;
  float pD = 0.0;
  float pU = 0.0;

  cloudSample(cloudUV - vec2(rad.x, 0.0), dL, pL);
  cloudSample(cloudUV + vec2(rad.x, 0.0), dR, pR);
  cloudSample(cloudUV - vec2(0.0, rad.y), dD, pD);
  cloudSample(cloudUV + vec2(0.0, rad.y), dU, pU);

  // Blur is the silhouette. The center density keeps the core opaque.
  float blurD = (dens + dL + dR + dD + dU) / 5.0;
  float blurP = (prec + pL + pR + pD + pU) / 5.0;

  float absorb = mix(16.0, 30.0, clamp((soft - 0.5) / 1.5, 0.0, 1.0));
  float coreA = (1.0 - exp(-dens * absorb * ds)) * smoothstep(0.004, 0.08, dens);
  float edgeA = (1.0 - exp(-blurD * absorb * 0.65 * ds)) * smoothstep(0.0008, 0.045, blurD);
  // The visible edge is the blur. The raw cell only fills the interior.
  float alpha = clamp(max(coreA * 0.85, edgeA), 0.0, 1.0);

  // Billow the edge only. The core stays solid so noise cannot punch holes.
  float cd = clamp(max(dens, blurD) * 1.5, 0.0, 1.0);
  float n1 = texture(noiseTex, worldPos * vec2(0.010, 0.016)).r;
  float n2 = texture(noiseTex, worldPos * vec2(0.024, 0.036) + 2.3).r;
  float erode = n1 * 0.55 + n2 * 0.30;
  float billowed = clamp((cd - erode * 0.4) / max(1.0 - erode * 0.4, 0.35), 0.0, 1.0);
  float edgeW = 1.0 - smoothstep(0.18, 0.6, cd);
  alpha = clamp(mix(alpha, billowed, edgeW), 0.0, 1.0);

  // Rain: curtain bands times falling streaks, not a solid sheet.
  float pBody = max(prec, blurP);
  float scroll = iterNum * 0.012;
  float streaks = texture(noiseTex, vec2((worldPos.x + worldPos.y * 0.12) * 0.045, worldPos.y * 0.01 + scroll)).r;
  float curtains = texture(noiseTex, vec2(worldPos.x * 0.008 + 5.0, worldPos.y * 0.0025 + scroll * 0.25)).g;
  float rain = clamp(pBody * 1.1, 0.0, 1.0);
  rain *= (0.28 + 0.9 * smoothstep(0.3, 0.8, curtains));
  rain *= (0.22 + 1.15 * streaks * streaks);
  rain *= 1.0 - smoothstep(0.12, 0.55, alpha);
  float precipA = clamp(rain * 0.5, 0.0, 0.48);

  if (alpha < 0.004 && precipA < 0.004)
    return outShade;

  // The upward cross sample is the overhead signal. An extra far tap was
  // another full texture pair on every cloudy pixel.
  float above = dU;
  // How much cloud sits overhead. A long ramp, so the lit top is a gradient.
  float overhead = smoothstep(0.0, 0.22, above);
  float topness = 1.0 - overhead;
  float thickness = smoothstep(0.03, 0.35, max(dens, blurD));

  vec2 grad = vec2(dL - dR, dD - dU);
  float edgeAmt = smoothstep(0.003, 0.07, length(grad));
  vec3 N = normalize(vec3(grad * mix(0.6, 3.4, edgeAmt), mix(1.2, 0.40, edgeAmt)));

  vec3 L = cloudSunDirection();
  float sunI = smoothstep(0.04, 0.50, lit) * clamp(dayMask, 0.0, 1.0);
  float wrapL = clamp(dot(N, L) * 0.55 + 0.45, 0.0, 1.0);

  // Overhead darkening only. Extra sun taps were resetting the GPU.
  float tau = above * mix(2.2, 5.5, clamp(cloudShadowStrength, 0.0, 1.0));
  tau *= smoothstep(0.2, 0.65, alpha);
  float trans = exp(-tau);

  // Phase: rain shafts brighten when the sun is in front of the camera.
  float gPh = 0.55;
  float phase = (1.0 - gPh * gPh) / pow(max(1.0 + gPh * gPh - 2.0 * gPh * L.z, 1e-3), 1.5);
  phase = clamp(phase * 0.22, 0.0, 1.0);
  float sunEl = clamp(L.y, 0.0, 1.0);
  vec3 sunCol = mix(vec3(0.70, 0.40, 0.24), vec3(0.76, 0.73, 0.66), smoothstep(0.0, 0.35, sunEl));
  vec3 amb = mix(vec3(0.32, 0.38, 0.48), vec3(0.46, 0.56, 0.68), smoothstep(0.0, 0.4, sunEl));
  float baseShade = exp(-above * 4.5);
  float scatter = trans * (0.5 + 0.5 * phase) * wrapL;
  vec3 cloudLit = sunCol * scatter * baseShade * sunI + amb * (0.22 + 0.78 * baseShade) * 0.42;
  cloudLit = mix(cloudLit, amb * 0.55, thickness * (1.0 - topness) * 0.35);
  // Rain: forward scatter, brighter against a dark storm, not a flat sheet.
  vec3 rainLit = mix(vec3(0.55, 0.60, 0.66), vec3(0.72, 0.78, 0.84), clamp(phase * (0.35 + 0.65 * (1.0 - sunEl)), 0.0, 1.0));
  float cw = alpha;
  float rw = precipA;
  vec3 albedo = (cloudLit * cw + rainLit * rw) / max(cw + rw, 1e-3);
  albedo = clamp(albedo * brightTint, vec3(0.32), vec3(0.78));

  outShade.particleCover = alpha;
  outShade.precipSoft = precipA;
  outShade.billow = alpha;
  outShade.opacity = clamp(max(alpha, precipA * 0.2), 0.0, 1.0);
  outShade.visualWeight = max(max(dens, blurD) * 10.0 * ds, 0.0);
  outShade.albedo = clamp(albedo, 0.0, 1.0);
  return outShade;
}
