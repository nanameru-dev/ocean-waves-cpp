// Distances are metres. All lighting is linear until the final BGRA8 write.
float ocFifth(float x) { float x2 = x*x; return x2*x2*x; }

float4 ocDisplay(float3 light, float2 px, float exposure) {
    float3 c = max(light * exposure, 0.0f);
    c = c * (1.35f*c + 0.60f) / (c * (1.35f*c + 1.15f) + 0.90f);
    c = select(1.055f * pow(c, 1.0f/2.4f) - 0.055f, 12.92f*c, c < 0.0031308f);
    float dither = fract(52.982f * fract(dot(px, float2(0.06711056f, 0.00583715f))));
    return float4(c + (dither-0.5f)/255.0f, 1.0f);
}

float ocHash(float2 p) {
    float3 q = fract(p.xyx * float3(0.1031f, 0.11369f, 0.13787f));
    q += dot(q, q.yzx + 19.19f);
    return fract((q.x + q.y)*q.z);
}

float ocNoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f*f*(3.0f-2.0f*f);
    float2 a = float2(ocHash(i), ocHash(i + float2(0,1)));
    float2 b = float2(ocHash(i + float2(1,0)), ocHash(i + 1));
    float2 c = mix(a,b,f.x);
    return mix(c.x,c.y,f.y);
}

float2 ocOctave(float2 p) {
    return float2(1.62f*p.x - 1.28f*p.y, 1.28f*p.x + 1.62f*p.y) + 6.43f;
}

float3 ocSunTint(float elevation) {
    return mix(float3(1.0f,0.46f,0.18f), float3(1.0f,0.974f,0.91f),
               smoothstep(0.0f,0.25f,elevation));
}

// A continuous radiance field shared by the sky, the path through sea mist
// and the specular reflection. The disc is integrated separately on water.
float3 ocSky(float y, float cosine, float sunHeight) {
    float h = max(y,0.0f);
    float d2 = max(2.0f - 2.0f*cosine, 0.0f);
    float sunset = 1.0f - smoothstep(0.018f,0.23f,sunHeight);
    float3 air = float3(0.025f,0.133f,0.368f)
               + float3(0.215f,0.460f,0.78f)*exp(-2.7f*h)
               + float3(0.81f,0.71f,0.64f)*exp(-12.0f*h);
    air *= 1.0f - 0.26f*sunset;
    float haze = (1.0f+sunset)*exp(-2.8f*d2);
    air += mix(float3(0.40f,0.41f,0.43f),float3(1.88f,0.67f,0.16f),sunset)
         * haze * exp(-3.6f*h);
    return air + ocSunTint(sunHeight)*(0.064f/(0.017f + d2));
}

// Project onto a curved layer so the cloud footprint stays finite at the horizon.
float3 ocClouds(float3 ray, float3 sun, float time, float3 sky) {
    float h = max(0.0f,ray.y);
    float2 p = ray.xz * (1.16f / (h + sqrt(h*h + 0.0027f)));
    p -= time * float2(0.0017f,0.0054f);
    float2 high = p * float2(1.5f,4.5f) + 17.0f;
    float veil = ocNoise(high)*0.55f + ocNoise(ocOctave(high))*0.30f
               + ocNoise(ocOctave(ocOctave(high)))*0.15f;
    float2 q = p*2.05f + float2(37.2f,0.91f);
    q += 0.72f * float2(veil, ocNoise(q*0.74f+3.5f));
    float2 edge = sun.xz * 0.21f;
    float base = ocNoise(q);
    float shadow = 0.62f * ocNoise(q+edge) + 0.38f * ocNoise(ocOctave(q+edge));
    float cloud = base*0.452f;
    float weight = 0.254f;
    float footprint = max(length(dfdx(q)),length(dfdy(q)));
    for(int i=0; i<5; ++i) {
        q = ocOctave(q);
        footprint *= 2.06f;
        cloud += weight * mix(ocNoise(q), 0.5f, smoothstep(0.3f,1.0f,footprint));
        weight *= 0.57f;
    }
    float density = cloud - 0.56f - 0.15f*smoothstep(0.12f,0.62f,h);
    float alpha = smoothstep(-0.041f,0.14f,density)
                * smoothstep(0.008f,0.10f,h) * 0.55f;
    float rim = smoothstep(-0.13f,0.225f,cloud-shadow)
              * (1.0f-smoothstep(0.01f,0.25f,density));
    float3 vapor = float3(0.44f,0.57f,0.74f) + 0.23f*sky
                 + ocSunTint(sun.y)*(0.26f + 1.75f*rim);
    sky += (0.4f+0.4f*sky)*smoothstep(0.60f,0.91f,veil)*smoothstep(0.0f,0.25f,h);
    return mix(sky, vapor, alpha);
}


// Low cumulus seen in silhouette. A stereographic projection keeps the
// distant banks from flattening to horizontal lines at grazing incidence.
float3 ocCloudBank(float3 ray, float3 sun, float time, float3 sky) {
    float h = ray.y;
    float2 p = ray.xz*(15.0f/(1.0f+2.45f*h)) - time*float2(0.004f,0.008f);
    float2 q = p + 3.1f;
    q += 0.28f*float2(ocNoise(q*1.7f),ocNoise(q*1.7f+11.57f));
    float2 toward = (sun.xz-ray.xz*(sun.y+0.47f))*0.168f;
    float mass = 0.0f, lit = 0.0f;
    float amplitude = 0.416f;
    float footprint = max(length(dfdx(q)),length(dfdy(q)));
    for(int j=0; j<7; ++j) {
        float weight = amplitude * (1.0f-smoothstep(0.33f,0.86f,footprint));
        float n = ocNoise(q);
        mass += (n-0.5f)*weight;
        if(j<4) lit += (n-ocNoise(q+toward))*weight;
        q = ocOctave(q);
        toward = ocOctave(toward)-6.43f;
        footprint *= 2.06f;
        amplitude *= 0.635f;
    }
    float top = 0.052f + (ocNoise(p*0.42f)-0.5f)*0.07f;
    float density = mass+0.051f - max(h-top,0.0f)*2.12f
                  - max(0.032f-h,0.0f)*6.5f;
    float cover = smoothstep(-0.038f,0.055f,density)*smoothstep(0.0f,0.058f,h);
    float lighting = saturate(0.33f + 3.4f*lit - density + 2.7f*(h-0.055f));
    float silver = (1.0f-smoothstep(0.0f,0.12f,density)) * smoothstep(0.61f,0.99f,dot(sun,ray));
    float3 radiance = float3(0.37f,0.48f,0.675f)
                    + ocSunTint(sun.y)*(0.12f + 1.08f*lighting + 0.96f*silver);
    return mix(sky,radiance,cover*0.68f);
}

struct OcSkyVertex {
    float4 position [[position]];
    float3 ray;
};

vertex OcSkyVertex skyVS(uint id [[vertex_id]], constant Frame& f [[buffer(0)]]) {
    float2 ndc = float2(id == 1u ? 3 : -1, id == 2u ? 3 : -1);
    float3 ray = f.forwardDt.xyz + f.rightTan.w *
        (ndc.x*f.upAspect.w*f.rightTan.xyz + ndc.y*f.upAspect.xyz);
    return {float4(ndc,1,1), ray};
}

fragment float4 skyFS(OcSkyVertex in [[stage_in]], constant Frame& f [[buffer(0)]]) {
    float3 ray = normalize(in.ray), sun = f.sun.xyz;
    float3 sky = ocSky(ray.y, dot(ray,sun), sun.y);
    if(ray.y > 0.0f) {
        float angle = length(ray-sun);
        float pixel = 1.4f*f.rightTan.w/f.sea.w;
        float disc = 38.0f*(1.0f-smoothstep(0.0056f-pixel,0.0056f+pixel,angle))
                   + 3.3f*exp(-angle*39.0f);
        sky = ocClouds(ray,sun,f.eyeTime.w,sky);
        sky = ocCloudBank(ray,sun,f.eyeTime.w,sky);
        sky += ocSunTint(sun.y)*disc;
    }
    return ocDisplay(sky,in.position.xy,f.sun.w);
}

struct OcWaterVertex {
    float4 position [[position]];
    float3 relative;
    float2 uv; // Undisplaced horizontal coordinates carried along with the water.
};

constexpr sampler ocLinear(coord::normalized, address::repeat, filter::linear,
                           mip_filter::linear);
constexpr sampler ocAniso(coord::normalized, address::repeat, filter::linear,
                          mip_filter::linear, max_anisotropy(4));

// Above the surface, a single view can span several kilometres. At each
// vertex of a triangular lattice choose an independent patch of long swell.
// Interpolate adjacent patches with unit power so seams do not look calmer.
struct OcPatches {
    float2 origin, axis;
    float3 weights;
};

OcPatches ocPatches(float2 p) {
    float2 lattice = float2(p.x-0.5773503f*p.y,1.1547005f*p.y)/137.0f;
    float2 vertexID = floor(lattice);
    float2 t = fract(lattice);
    float flip = t.x+t.y>1.0f ? 1.0f : 0.0f;
    t = mix(t,1.0f-t,flip);
    float3 w = float3(1.0f-t.x-t.y,t.x,t.y);
    return {vertexID+flip, float2(1.0f-2.0f*flip), normalize(w*w)};
}

float2 ocPatchOffset(OcPatches blend, int i) {
    float2 id = blend.origin;
    if(i == 1) id.x += blend.axis.x;
    if(i == 2) id.y += blend.axis.y;
    return float2(ocHash(id+18.27f),ocHash(id+73.91f));
}

vertex OcWaterVertex oceanVS(uint id [[vertex_id]], constant Frame& f [[buffer(0)]],
                             texture2d_array<float> displacement [[texture(0)]]) {
    uint nx = uint(f.grid.x);
    uint j = id/(nx+1u), i = id - j*(nx+1u);
    // The seam shares the exact same angle. The first ring is a single point.
    float theta = float(i == nx ? 0u : i) * (6.28318530718f / f.grid.x);
    // At altitude the tangent to the curved surface can lie beyond the
    // ordinary mesh range. Extend the last ring to the visible horizon.
    float range = max(f.grid.w,sqrt(12742000.0f*max(f.eyeTime.y,0.0f)));
    float step = log2(1.0f + range)/f.grid.y;
    float radius = exp2(float(j)*step)-1.0f;
    float2 offset = radius*float2(sin(theta), -cos(theta));
    float2 uv = f.eyeTime.xz + offset;
    // At altitude the view spans many tiles. Bend the incoming wavefronts
    // by a gentle, long-period current, leaving the under-eye probe intact.
    float2 current = sin(uv.yx*float2(0.0141f,0.0173f) + 0.009f*uv)*9.0f
                   + sin(uv*float2(0.0281f,0.0358f) - 0.019f*uv.yx)*3.8f;
    uv += current*smoothstep(90.0f,385.0f,f.eyeTime.y);
    // Filter displacement by grid spacing. The normals retain sub-grid detail.
    float mip = log2((1.0f+radius)*step*0.48f*512.0f);
    float3 nearSwell = displacement.sample(ocLinear,uv/320.0f,0,level(mip-8.32193f)).xyz;
    float3 delta = nearSwell + displacement.sample(ocLinear,uv/43.0f,1,level(mip-5.42626f)).xyz
                 + displacement.sample(ocLinear,uv/5.7f,2,level(mip-2.51096f)).xyz;
    float aerial = smoothstep(120.0f,325.0f,f.eyeTime.y);
    if (aerial>0.0f) {
        OcPatches blend = ocPatches(uv);
        float3 farSwell = 0;
        for (int i=0;i<3;++i) {
            float2 at = uv/320.0f + ocPatchOffset(blend,i);
            farSwell += blend.weights[i]*displacement.sample(ocLinear,at,0,level(mip-8.32193f)).xyz;
        }
        delta += aerial*(farSwell-nearSwell);
    }
    float3 p = delta + float3(offset.x,-f.eyeTime.y-radius*radius/12742000.0f,offset.y);
    float z = dot(p,f.forwardDt.xyz);
    float2 xy = float2(dot(p,f.rightTan.xyz)/f.upAspect.w, dot(p,f.upAspect.xyz));
    float depth = (z-f.grid.z) * (range/(range-f.grid.z));
    return {float4(xy/f.rightTan.w,depth,z),p,uv};
}

// Estimate the horizon seen from a wave facet. The coarser distant taps
// suppress unresolvable wavelets and soften the shadow cast across a trough.
float ocSunVisibility(texture2d_array<float> heights, float2 uv, float3 sun,
                      float height) {
    float rise = -1.0f;
    float r = 0.72f;
    for(int i=0;i<4;++i) {
        float2 p = uv + r*sun.xz;
        float y = heights.sample(ocLinear,p/320.0f,0,level(float(i)-2.0f)).y;
        if(i<3) y += heights.sample(ocLinear,p/43.0f,1,level(float(i)*1.45f)).y;
        rise = max(rise,(y-height)/r);
        r *= 3.25f;
    }
    return 1.0f - smoothstep(sun.y-0.05f,sun.y+0.14f,rise);
}

float ocSunGlitter(float3 normal, float3 view, float3 sun, float nv,
                   float roughness, float calm) {
    float3 h = (view+sun)*rsqrt(max(dot(view+sun,view+sun),1e-9f));
    float nh = saturate(dot(normal,h));
    float nl = saturate(dot(normal,sun));
    float vh = saturate(dot(view,h));
    float fresnel = 0.0204f + 0.9796f*ocFifth(1.0f-vh);
    float a2 = roughness*roughness;
    // Beckmann slope density, with masking/shadowing on grazing facets.
    float c2 = max(nh*nh,0.01f);
    float d = exp((c2-1.0f)/(a2*c2))/(3.141593f*a2*c2*c2);
    float visibility = nl / ((nv+sqrt(nv*nv+a2))*(nl+sqrt(nl*nl+a2)));
    // For near-mirror conditions only a sliver of the footprint contains
    // the disc, so retain its shape before compressing the highlight.
    float spec = fresnel*d*visibility*mix(1.0f,0.009f,calm);
    return 18.0f*spec/(18.0f+spec);
}

// Filaments gather on the boundaries of bubbles of entrained air.
float ocCells(float2 p) {
    float2 tile = floor(p), uv = fract(p);
    float low = 3.0f, high = 3.0f;
    for (int y=-1; y<=1; ++y) for (int x=-1; x<=1; ++x) {
        float2 cell = float2(x,y);
        float2 jitter = float2(ocHash(cell+tile),ocHash(cell+tile+12.61f));
        float2 d = cell+0.18f+0.64f*jitter-uv;
        float r = dot(d,d);
        high = min(high,max(low,r));
        low = min(low,r);
    }
    return 1.0f-smoothstep(0.014f,0.16f,high-low);
}

// Transverse streaks of fresh aeration give way to thinner, wind-sheared
// filaments. Fade each band of detail down to its mean as it goes subpixel.
float2 ocFoam(float2 p, float footprint, float fresh, float trail, float time, float storm) {
    float2 drift = float2(0.4472f,0.8944f)*time;
    p -= 0.18f*drift;
    float2 st = float2(dot(p,float2(0.8944f,-0.4472f)),dot(p,float2(0.4472f,0.8944f)));
    float2 u = st*float2(0.85f,0.47f);
    float2 warp = float2(ocNoise(u),ocNoise(1.27f*u+2.5f)) - 0.5f;
    float2 q = (u + 0.77f*warp)*float2(3.2f,2.45f);
    float swash = ocNoise(q);
    float2 q2 = 1.5f*ocOctave(q) + float2(0.03f,-0.08f)*time;
    float ripple = ocNoise(q2);
    float2 q3 = ocOctave(q2)+float2(swash,ripple)*1.8f;
    float pores = ocNoise(q3);
    float lace = 1.0f-smoothstep(0.017f,0.19f,abs(ripple-0.5f));
    float cells = 0.24f;
    if (footprint<0.021f) {
        float2 grain = float2(pores,ocNoise(q3+18.4f));
        cells = mix(ocCells(q3*3.5f+2.9f*grain),cells,smoothstep(0.002f,0.021f,footprint));
    }
    float broad = 1.0f - smoothstep(0.24f,1.25f,footprint);
    float mid = 1.0f - smoothstep(0.05f,0.43f,footprint);
    float fine = 1.0f - smoothstep(0.015f,0.105f,footprint);
    float fleck = (swash-0.5f)*mid*0.87f + (lace-0.32f)*fine*0.36f
                + (pores-0.5f)*fine*0.53f + (cells-0.24f)*0.25f;
    float age = trail/(trail+fresh+0.001f);
    float mass = 1.0f-exp(-2.0f*fresh-1.87f*trail);
    mass *= 1.0f - 0.27f*age;
    float breakup = fleck + broad*(warp.x+warp.y*0.38f)*0.62f;
    breakup *= (0.84f + 0.39f*age);
    float cover = smoothstep(0.055f,0.87f,mass+breakup)*smoothstep(0.0f,0.18f,mass);
    // Wind tears openings through the thick film on an overturning face.
    if (storm>0.0f && footprint<0.15f) {
        float2 spray = st*float2(13.0f,9.0f) + 1.4f*float2(swash,pores);
        float tears = 0.67f*ocNoise(spray)+0.33f*ocNoise(ocOctave(spray));
        float clear = smoothstep(0.52f,0.86f,tears-0.15f*fleck);
        cover *= 1.0f - 0.76f*clear*storm*(1.0f-smoothstep(0.018f,0.108f,footprint));
    }
    float film = saturate(0.30f + 0.45f*mass + 0.77f*fleck + 0.31f*warp.y*broad);
    return float2(mix(cover,mass,1.0f-broad),film*(1.0f-0.37f*age));
}

fragment float4 oceanFS(OcWaterVertex in [[stage_in]], constant Frame& f [[buffer(0)]],
                        texture2d_array<float> displacement [[texture(0)]],
                        texture2d_array<float> slopes [[texture(1)]]) {
    float2 p = in.uv;
    float3 sun = f.sun.xyz;
    float dist = length(in.relative);
    float3 v = -in.relative/dist;
    float wind = f.sea.x;
    float4 a = slopes.sample(ocAniso,p/320.0f,0);
    float4 b = slopes.sample(ocAniso,p/43.0f,1);
    float4 c = slopes.sample(ocAniso,p/5.7f,2);
    float4 da = displacement.sample(ocAniso,p/320.0f,0);
    float4 db = displacement.sample(ocAniso,p/43.0f,1);
    float aerial = smoothstep(120.0f,325.0f,f.eyeTime.y);
    if (aerial>0.0f) {
        OcPatches blend = ocPatches(p);
        float4 field = 0, shape = 0;
        gradient2d g = gradient2d(dfdx(p/320.0f),dfdy(p/320.0f));
        for (int i=0;i<3;++i) {
            float2 at = p/320.0f + ocPatchOffset(blend,i);
            field += blend.weights[i]*displacement.sample(ocAniso,at,0,g);
            shape += blend.weights[i]*slopes.sample(ocAniso,at,0,g);
        }
        da = mix(da,field,aerial);
        a = mix(a,shape,aerial);
    }
    float pixel = dist*(2.0f*f.rightTan.w/f.sea.w);
    float footprint = max(pixel,sqrt(length(dfdx(p))*length(dfdy(p))));

    // A second, rotated sample of the finest spectrum extends the tail
    // through the last centimetres of the capillary range.
    float2 u = p + 0.40f*db.xz - f.eyeTime.w*float2(0.018f,0.053f);
    float2 rot = float2(0.8f*u.x-0.6f*u.y,0.6f*u.x+0.8f*u.y);
    float2 cap = slopes.sample(ocAniso,rot/1.78f,2).xy;
    float2 tiny = float2(0.8f*cap.x+0.6f*cap.y,-0.6f*cap.x+0.8f*cap.y);
    float2 broad = a.xy+b.xy;
    float2 cap2 = slopes.sample(ocAniso,(p+0.24f*db.xz-f.eyeTime.w*float2(0.064f,0.13f))/0.61f,2).xy;
    float2 slope = broad + c.xy*0.87f + tiny*0.52f + cap2*0.22f;
    // Even in a lull there is a small, short-lived capillary spectrum.
    float calm = 1.0f-smoothstep(0.01f,0.19f,(wind+0.06f)*f.sea.y);
    slope += calm*(1.74f*tiny+1.37f*cap2+1.26f*c.xy+1.34f*b.xy);
    float3 n = normalize(float3(-slope.x,1,-slope.y));
    float facing = dot(n,v);
    // At grazing angles the visible fraction of a pixel is biased towards
    // facets tilted towards the eye, even on a back-facing mean slope.
    float tilt = facing-0.068f*(1.0f-calm);
    float variance = mix(0.012f,0.00032f,calm);
    n = normalize(n + v*0.50f*(sqrt(tilt*tilt+variance)-tilt));
    float nv = saturate(dot(n,v));
    float3 refl = reflect(-v,n);
    float crest = saturate(a.w+0.61f*b.w);
    float breaking = smoothstep(0.34f,0.96f,crest)*smoothstep(0.045f,0.36f,b.w+0.6f*b.z);
    float fresh = saturate(a.z + b.z + breaking*(0.40f+0.42f*wind));
    float2 eddy = clamp(b.xy*1.37f,-0.48f,0.48f) + 0.23f*a.xy;
    float wake = displacement.sample(ocAniso,(p+eddy)/320.0f,0).w;
    float trail = mix(da.w,wake,0.71f*(1.0f-aerial))+0.86f*db.w;
    float lift = da.y+db.y;
    float ridge = smoothstep(-1.35f,1.62f,lift);
    float light = ocSunVisibility(displacement,p,sun,lift);
    light = mix(light,smoothstep(-0.2f,0.35f,dot(n,sun)),aerial);
    float3 warm = ocSunTint(sun.y);
    float3 sky = ocSky(refl.y,dot(sun,refl),sun.y);
    // Only mirror-smooth water resolves the larger structures in the sky.
    if (calm>0.0f) {
        float2 projected = refl.xz*(15.0f/(1.0f+2.45f*max(refl.y,0.0f)))
                         - f.eyeTime.w*float2(0.004f,0.008f) + 3.1f;
        float cumulus = 0.61f*ocNoise(projected)+0.39f*ocNoise(ocOctave(projected));
        float cloud = smoothstep(0.38f,0.71f,cumulus)*smoothstep(0.0f,0.12f,refl.y);
        float3 silver = float3(0.57f,0.71f,0.88f)+warm*0.30f;
        sky = mix(sky,silver,0.40f*calm*cloud);
    }
    float open = smoothstep(-0.21f,0.37f,refl.y + 0.12f*(ridge-0.5f));
    open = mix(open,smoothstep(-0.052f,0.083f,refl.y),calm);
    float3 reflected = mix(float3(0.056f,0.115f,0.178f),sky,open);
    float fresnel = 0.0204f + 0.935f*ocFifth(1.0f-nv);
    float scatter = smoothstep(-0.3f,1.0f,-dot(sun,v));
    float through = smoothstep(-0.18f,0.51f,dot(broad,sun.xz));
    float body = (0.41f+0.70f*ridge)*(0.68f+0.50f*light);
    float3 water = float3(0.0014f,0.029f,0.060f)*body;
    water += float3(0.002f,0.113f,0.116f)*scatter*(0.32f+0.68f*light)
           * (0.22f + 0.78f*through)*(0.19f+1.87f*crest+0.46f*ridge);
    water += float3(0.003f,0.043f,0.066f)*light*saturate(dot(n,sun));
    water += float3(0.027f,0.17f,0.168f)*saturate(fresh+trail)*0.87f;
    float3 color = mix(water,reflected,fresnel);
    float width = 0.016f + wind*0.044f
                + (0.06f+0.11f*wind)*(1.0f-0.72f*calm)*smoothstep(0.01f,0.47f,footprint);
    float glitter = ocSunGlitter(n,v,sun,nv,width*(1.0f-0.24f*calm),calm);
    glitter /= 1.0f+0.145f*glitter*calm;
    color += warm * glitter * (0.13f+0.87f*light);

    if (fresh+trail > 0.0001f) {
        float2 foam = ocFoam(p+da.xz*0.26f+db.xz*0.57f+eddy*0.11f,
                             footprint,fresh,trail,f.eyeTime.w,
                             smoothstep(0.85f,1.56f,wind*f.sea.y));
        float3 diffuse = float3(0.68f,0.865f,1.13f)*(0.53f+0.47f*n.y);
        diffuse += warm*light*(0.26f+2.7f*saturate(dot(sun,n)));
        color = mix(color, diffuse*(0.18f+0.58f*fresh+0.92f*foam.y), foam.x);
    }
    float3 mist = ocSky(0.34f*saturate(v.y),-dot(v,sun),sun.y);
    // The dense maritime haze sits mostly below an airborne observer.
    float altitude = smoothstep(55.0f,1150.0f,f.eyeTime.y);
    float extinction = mix(0.00038f-0.00031f*saturate(v.y),
                           0.000042f-0.000021f*saturate(v.y),altitude);
    mist = mix(mist,0.78f*ocSky(0.16f+0.24f*saturate(v.y),-dot(v,sun),sun.y),0.69f*altitude);
    float haze = 1.0f-exp(-dist*extinction);
    color = mix(color,mist,haze);
    // Integrate the nearly horizontal silhouette over a pixel at altitude.
    float horizon = sqrt(max(f.eyeTime.y,0.0f)/3185500.0f);
    float edge = 1.0f-smoothstep(0.0f,5.5f*f.rightTan.w/f.sea.w,v.y-horizon);
    color = mix(color,ocSky(0.0f,-dot(v,sun),sun.y),edge*altitude);
    return ocDisplay(color,in.position.xy,f.sun.w);
}
