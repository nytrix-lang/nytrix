#version 130
#define NY_GL_COMPAT 1
// Exposure stops, tone curve, sky fill, overcast (gl/inspect.ny look()).
uniform vec4 look;
#define NY_DISPLAY_PARAMS vec4(0.0,look.x,look.y,0.0)
#include "display.glsl"
uniform sampler2D imageMap, reliefMap, aoMap;
uniform vec4 params, maps, eye, emission, tint;
uniform vec4 source[64], energy[64], cone[64];
uniform int count, shadowLight;
uniform sampler2D sunMap;
uniform vec2 sunFilter;
// Cascade atlas: on, tile width, tile height, +1 perspective (-1 ortho).
uniform vec4 sunAtlas, sunSplits;
uniform float sunReach;
uniform mat4 sunNear, sunMid, sunFar;
// Contact AO: strength, radius (scene units), method, on.
uniform vec4 aoParams;
varying vec3 n, world;
varying vec2 uv, reliefUV, aoUV;

vec3 encode(vec3 x) {
    x = max(x, vec3(0.0));
    return mix(12.92*x, 1.055*pow(x,vec3(1.0/2.4))-0.055, step(vec3(0.0031308),x));
}

vec3 response(vec3 N, vec3 V, vec3 L, vec3 base, vec3 f0, float rough) {
    float nl = max(dot(N,L),0.0);
    float nh = max(dot(N,normalize(L+V)),0.0);
    float gloss = clamp(2.0/(rough*rough+0.002)-2.0,1.0,350.0);
    return nl*(base*(1.0-params.z)+f0*((gloss+2.0)*0.125)*pow(nh,gloss));
}

vec3 surfaceNormal() {
    vec3 N = normalize(gl_FrontFacing ? n : -n);
    if (maps.x <= 0.0) return N;
    // Derivative cotangent frame supports mirrored and rotated UVs.
    vec3 dx = dFdx(world), dy = dFdy(world);
    vec2 du = dFdx(reliefUV), dv = dFdy(reliefUV);
    vec3 T = cross(dy,N)*du.x+cross(N,dx)*dv.x;
    vec3 B = cross(dy,N)*du.y+cross(N,dx)*dv.y;
    float len = max(dot(T,T),dot(B,B));
    vec3 m = texture2D(reliefMap,reliefUV).xyz*2.0-1.0;
    if (len <= 1e-20) return N;
    return normalize(N*m.z+(T*m.x+B*m.y)*maps.x*inversesqrt(len));
}

// Three full size tiles stacked in one R32F atlas (gl/shadow.ny).
float sunDepth(int id, int row, vec2 size, vec2 px) {
    px = clamp(px, vec2(0.0), size - 1.0);
    return texture2D(sunMap,(px + vec2(0.0,float(row)) + 0.5) / vec2(sunAtlas.y,3.0*sunAtlas.z)).r;
}
#include "sunfilter.glsl"
#include "suncascade.glsl"
#include "glscreen.glsl"
float cascadeVisibility(int cascade, vec3 world, vec3 plane, vec3 L) {
    vec2 sz = sunAtlas.yz;
    int row = cascade*int(sunAtlas.z);
    mat4 lightVP = cascade==0 ? sunNear : (cascade==1 ? sunMid : sunFar);
    vec3 q; vec2 center; float texelDepth, bias;
    if (!sunTileSetup(lightVP,sz,world,plane,L,q,center,texelDepth,bias)) return -1.0;
    return sunTileFilter(0,row,sz,lightVP,plane,L,center,q.z-bias,sunFilter.y);
}
float rayDepth(int depth,vec2 uv,ivec2 extent){return viewDistanceAt(uv);}
float sunlight(vec3 L, vec3 worldPoint, vec3 geomNormal) {
    if (sunAtlas.x < 0.5) return 1.0;
    vec4 cam = gl_ProjectionMatrix*vec4(worldPoint,1.0);
    float depth = sunAtlas.w>0.0 ? cam.w : cam.z/max(cam.w,1e-8);
    float v = sunCascades(worldPoint,geomNormal,L,depth,sunSplits,sunReach);
    if (v>0.2 && sunFilter.x>0.5 && viewInfo.w>0.5) {
        v=min(v,traceSunContact(gl_ProjectionMatrix,worldPoint,geomNormal,L,max(viewTrace.y,0.0001),
                               int(sunFilter.x)*8,0,ivec2(1.0/viewRect.zw+0.5),1.0));
    }
    return v>=0.0 ? v : 1.0;
}


// Screen-space AO, the Vulkan screenLight without the colour gather
// (lit.frag): SSAO (0), HBAO (1) or GTAO (2) over the view prepass depth
// (glscreen.glsl; viewInfo.w marks it valid this frame).
vec2 roundAway(vec2 v) { return sign(v)*floor(abs(v)+0.5); }
float screenOcclusion(vec3 N, vec3 V) {
    mat4 rows = transpose(gl_ProjectionMatrix);
    if (aoParams.w<0.5 || aoParams.x<=0.0 || viewInfo.w<0.5 || length(rows[3].xyz)<1e-6) return 1.0;
    // Match the horizon to the actual receiver plane, leaving the BRDF smooth.
    vec3 plane = cross(dFdx(world),dFdy(world));
    if (dot(plane,plane)>1e-24) N = normalize(dot(plane,V)<0.0 ? -plane : plane);
    vec2 invSize = viewRect.zw;
    vec2 frag = gl_FragCoord.xy-viewRect.xy;
    float depth = 1.0/max(gl_FragCoord.w,1e-7);
    vec3 forward = rows[3].xyz;
    vec3 right = cross(rows[1].xyz,forward);
    vec3 up = cross(forward,rows[0].xyz);
    float det = dot(rows[0].xyz,right);
    if (abs(det)<1e-8) return 1.0;
    // GL window rows run upward: ndc.y grows with gl_FragCoord.y.
    vec2 ndc = frag*invSize*2.0-1.0;
    vec3 ray = (ndc.x*right+ndc.y*up+cross(rows[0].xyz,rows[1].xyz))/det;
    vec3 dx = right*(2.0*invSize.x/det);
    vec3 dy = up*(2.0*invSize.y/det);
    V = -normalize(ray);
    if (dot(N,V)<0.0) N = -N;
    float radius = aoParams.y;
    float bias = max(0.007*radius,0.8*(1.0+depth)*(1.0+depth)/65535.0);
    float method = aoParams.z;
    if (method<0.5) {
        // SSAO: a disk in the projected hemisphere, order independent.
        float occlusion = 0.0;
        for (int i=0;i<16;i++) {
            float radial = (float(i/4)+1.0)/4.0;
            float phi = 6.28318530718*float(i-4*(i/4))/4.0+float(i/4)*0.63;
            vec2 axis = vec2(cos(phi),sin(phi));
            vec3 stepRay = dx*axis.x+dy*axis.y;
            float span = clamp(radius/(depth*length(stepRay)),2.0,96.0);
            vec2 delta = roundAway(axis*(1.0+(span-1.0)*radial*radial));
            vec2 uv = (frag+delta)*invSize;
            if (any(lessThan(uv,vec2(0.0))) || any(greaterThanEqual(uv,vec2(1.0)))) continue;
            float z = viewDistanceAt(uv);
            if (z<=0.0 || abs(z-depth)>radius) continue;
            vec3 offset = (z-depth)*ray+z*(dx*delta.x+dy*delta.y);
            float len = length(offset);
            if (len<=bias || len>=radius || dot(N,offset)<=bias+0.14*len) continue;
            if (!glSupportedDepth(uv,axis,z,max(4.0*bias,5.0*z*length(stepRay)))) continue;
            occlusion += max(0.0,(dot(N,offset)-bias)/len-0.14)*(1.0-len/radius)/0.86;
        }
        return clamp(1.0-aoParams.x*clamp(occlusion/8.0,0.0,1.0),0.0,1.0);
    }
    float visibility = 0.0, full = 0.0, horizonOcclusion = 0.0, horizonFull = 0.0;
    for (int s=0; s<3; ++s) {
        float a = 3.14159265359*(float(s)+0.25)/3.0;
        vec2 axis = vec2(cos(a),sin(a));
        vec3 stepRay = dx*axis.x+dy*axis.y;
        vec3 tangent = normalize(stepRay-V*dot(stepRay,V));
        vec2 projected = vec2(max(0.0001,dot(N,V)),dot(N,tangent));
        float weight = length(projected);
        float tilt = atan(projected.y,projected.x);
        float span = clamp(radius/(depth*length(stepRay)),2.0,96.0);
        for (int side=0; side<2; ++side) {
            float signSide = side==0 ? 1.0 : -1.0;
            float angle = signSide*tilt;
            float horizon = 1.57079632679+angle;
            full += weight*glSliceIntegral(horizon,angle);
            for (int tap=1; tap<=4; ++tap) {
                float t = float(tap)*0.25;
                vec2 delta = roundAway(axis*signSide*(1.0+(span-1.0)*t*t));
                vec2 uv = (frag+delta)*invSize;
                if (any(lessThan(uv,vec2(0.0))) || any(greaterThanEqual(uv,vec2(1.0)))) break;
                float z = viewDistanceAt(uv);
                if (z<=0.0 || abs(z-depth)>radius) continue;
                vec3 offset = (z-depth)*ray+z*(dx*delta.x+dy*delta.y);
                float len = length(offset);
                // Angle bias: a tap within ~8 degrees of the receiver plane
                // is the receiver itself through depth quantisation.
                if (len<=bias || len>=radius || dot(N,offset)<=bias+0.14*len) continue;
                vec3 dir = normalize(offset-bias*N);
                float theta = acos(clamp(dot(V,dir),-1.0,1.0));
                theta = mix(theta,1.57079632679+angle,smoothstep(0.35*radius,radius,len));
                if (theta>=horizon) continue;
                if (!glSupportedDepth(uv,axis,z,max(4.0*bias,5.0*z*length(stepRay)))) continue;
                horizon = min(horizon,theta);
            }
            visibility += weight*glSliceIntegral(horizon,angle);
            float tangentH = 1.57079632679+angle;
            horizonOcclusion += weight*max(0.0,cos(horizon)-cos(tangentH));
            horizonFull += weight*(1.0-cos(tangentH));
        }
    }
    float obscurance = method<1.5 ? horizonOcclusion/max(horizonFull,1e-4) : 1.0-visibility/max(full,1e-4);
    return clamp(1.0-aoParams.x*obscurance,0.0,1.0);
}

// ---- Lit model shared with lit.frag (Vulkan): GGX, height-correlated Smith,
// Schlick Fresnel, split-sum environment BRDF, procedural sky fill with the
// one-bounce sun term, then display.glsl's exposure and tone curve.
const float PI = 3.141592653589793;
const vec3 DEFAULT_KEY_DIR = vec3(-0.40, 0.82, 0.42);
const vec3 DEFAULT_KEY_COLOR = vec3(1.0, 0.98, 0.95);
float sat1(float x) { return clamp(x, 0.0, 1.0); }
float pow5(float x) { x = sat1(x); float x2 = x*x; return x2*x2*x; }
float D_GGX(float NoH, float a) { float a2 = a*a; float d = NoH*NoH*(a2-1.0)+1.0; return a2/(PI*d*d); }
float V_Smith(float NoV, float NoL, float a) {
    float a2 = a*a;
    float s = NoL*sqrt(NoV*NoV*(1.0-a2)+a2)+NoV*sqrt(NoL*NoL*(1.0-a2)+a2);
    return s > 0.0 ? 0.5/s : 0.0;
}
vec2 envBrdf(float roughness, float NoV) {
    const vec4 c0 = vec4(-1.0, -0.0275, -0.572, 0.022);
    const vec4 c1 = vec4(1.0, 0.0425, 1.04, -0.04);
    vec4 r = roughness*c0+c1;
    float a004 = min(r.x*r.x, exp2(-9.28*NoV))*r.x+r.y;
    return max(vec2(-1.04, 1.04)*a004+r.zw, vec2(0.0));
}
vec3 fallbackEnv(vec3 d) {
    float up = clamp(d.y*0.5+0.5, 0.0, 1.0);
    return mix(vec3(0.10,0.09,0.08), mix(vec3(0.62,0.68,0.76), vec3(0.78,0.86,0.98), up), smoothstep(0.35,0.60,up));
}
// Lat-long environment (render set_env_tex / set_env_spec_tex): diffuse and
// specular bound, linear flags, mip levels, as lit.frag sampleEnvDiffuse/Spec.
uniform sampler2D envMap, envSpecMap;
uniform vec4 envInfo, envLevels;
vec2 dirToLatLongUv(vec3 d) {
    float u = 0.5+atan(d.x,-d.z)/(2.0*PI);
    float v = 0.5-asin(clamp(d.y,-1.0,1.0))/PI;
    return vec2(u,clamp(v,1e-5,0.99999));
}
vec3 envDiffuse(vec3 d) {
    if (look.w > 0.5) return OVERCAST_RADIANCE;
    if (envInfo.x < 0.5) return fallbackEnv(d)*look.z;
    vec3 c = textureLod(envMap,dirToLatLongUv(normalize(d)),max(envLevels.x-5.0,0.0)).rgb;
    return (envInfo.y > 0.5 ? c : srgbToLinear(c))*look.z;
}
vec3 envSpecular(vec3 d, float roughness) {
    if (look.w > 0.5) return OVERCAST_RADIANCE;
    if (envInfo.z < 0.5) return fallbackEnv(d)*look.z;
    float kmax = max(envLevels.y-5.0,0.0);
    float lod = clamp(kmax+log2(max(roughness*roughness,1e-4)),0.0,kmax);
    vec3 c = textureLod(envSpecMap,dirToLatLongUv(normalize(d)),lod).rgb;
    return (envInfo.w > 0.5 ? c : srgbToLinear(c))*look.z;
}
// evalPunctual (lit.frag, core metallic/roughness lobe).
vec3 punctual(vec3 N, vec3 V, vec3 L, vec3 diffuseColor, vec3 F0, vec3 F90, vec3 dF0, float dF90,
              float a, vec3 energyComp, vec3 irradiance) {
    float NoL = dot(N,L);
    if (NoL <= 0.0) return vec3(0.0);
    vec3 H = normalize(L+V);
    float NoH = sat1(dot(N,H)), VoH = sat1(dot(V,H));
    float NoV = max(dot(N,V),1e-4);
    vec3 F = F0+(F90-F0)*pow5(1.0-VoH);
    vec3 Fd = dF0+(vec3(dF90)-dF0)*pow5(1.0-VoH);
    vec3 spec = F*D_GGX(NoH,a)*V_Smith(NoV,NoL,a)*energyComp;
    return ((vec3(1.0)-Fd)*diffuseColor/PI+spec)*NoL*irradiance;
}
void main() {
    vec4 texel = params.w>0.0 ? texture2D(imageMap,uv) : vec4(1.0);
    vec3 N = surfaceNormal();
    if (maps.y<0.5 && params.w>0.0) texel.rgb = mix(texel.rgb/12.92,pow((texel.rgb+0.055)/1.055,vec3(2.4)),step(vec3(0.04045),texel.rgb));
    vec3 base = gl_Color.rgb*tint.rgb*texel.rgb;
    float alpha = texel.a*gl_Color.a*tint.a;
    float ao = maps.w>=0.0 ? texture2D(aoMap,aoUV).r : 1.0;
    vec3 channel;
    if (params.x>10.5) channel = gl_FrontFacing ? vec3(.12,.86,.72) : vec3(1.,.32,.19);
    else if (params.x>9.5) channel = max(0.,emission.w)*encode(base);
    else if (params.x>8.5) {
        float visibility=1.;
        if(shadowLight>=0 && shadowLight<count) visibility=sunlight(normalize(-cone[shadowLight].xyz),world,N);
        channel=vec3(visibility);
    }
    else if (params.x<1.5) channel = 0.5+0.5*N;
    else if (params.x<2.5) channel = vec3(0.0,params.y,params.z);
    else if (params.x<3.5) channel = vec3(ao);
    else if (emission.w<0.0) channel = encode(base);
    else {
        vec3 V = normalize(eye.xyz-world);
        vec3 Ng = normalize(gl_FrontFacing ? n : -n);
        float NoV = max(dot(N,V),1e-4);
        vec3 R = reflect(-V,N);
        float metal = params.z;
        float a = max(params.y*params.y,1e-3);
        float effRough = sqrt(a);
        vec3 dF0 = vec3(0.04*maps.z);
        float dF90 = maps.z;
        vec3 F0 = mix(dF0,base,metal);
        vec3 F90 = mix(vec3(dF90),vec3(1.0),metal);
        vec3 diffuseColor = base*(1.0-metal);
        vec2 ab = envBrdf(effRough,NoV);
        vec3 energyComp = vec3(1.0)+F0*(1.0/max(ab.x+ab.y,1e-3)-1.0);
        float rim = pow(1.0-clamp(dot(N,V),0.0,1.0),5.0);
        vec3 Lo = vec3(0.0);
        vec3 bounceCol = vec3(0.0), bounceDir = vec3(0.0,1.0,0.0);
        if (params.x>4.5) {
            if (count==0) {
                vec3 L = normalize(DEFAULT_KEY_DIR);
                Lo += punctual(N,V,L,diffuseColor,F0,F90,dF0,dF90,a,energyComp,DEFAULT_KEY_COLOR);
            }
            for (int i=0; i<64; i++) {
                if (i>=count) break;
                vec3 L = -cone[i].xyz;
                float atten = 1.0;
                vec3 shade = vec3(1.0);
                if (source[i].w>0.5) {
                    L = source[i].xyz-world;
                    float d2 = max(dot(L,L),1e-8);
                    float radius = energy[i].w;
                    if (radius>0.0 && d2>=radius*radius) continue;
                    L *= inversesqrt(d2);
                    atten = 1.0/d2;
                    if (radius>0.0) { float r = d2/(radius*radius); atten *= sat1(1.0-r*r); }
                    if (source[i].w>1.5) {
                        float outerCos = cone[i].w, innerCos = min(outerCos+0.1,1.0);
                        float t = sat1((dot(-L,normalize(cone[i].xyz))-outerCos)/max(innerCos-outerCos,1e-4));
                        atten *= t*t;
                    }
                } else {
                    L = normalize(L);
                    if (i==0) { bounceCol = energy[i].rgb; bounceDir = L; }
                }
                if (i==shadowLight) shade = sunRim(sunlight(L,world,Ng));
                Lo += punctual(N,V,L,diffuseColor,F0,F90,dF0,dF90,a,energyComp,energy[i].rgb*atten*shade);
            }
        }
        // Image based: the procedural sky (or overcast dome) with the
        // one-bounce sun fill, as lit.frag when no environment map is bound.
        vec3 irradiance = envDiffuse(N);
        if (look.w>0.5) irradiance *= 0.76+0.24*N.y;
        else if (dot(bounceCol,bounceCol)>0.0) {
            float lum = dot(irradiance,vec3(0.2126,0.7152,0.0722));
            irradiance = mix(irradiance,vec3(lum)*vec3(1.08,1.0,0.88),0.55);
            irradiance += bounceCol*max(bounceDir.y,0.0)*vec3(0.40,0.35,0.27)*(0.45*(0.5-0.5*N.y)+0.13)*0.3183;
        }
        float burial = 1.0-clamp(look.z,0.0,1.0);
        if (look.w<0.5 && burial>0.0) irradiance += vec3(0.34,0.31,0.26)*burial*(0.5-0.5*N.y)*0.3183;
        float occlusion = mix(1.0,ao,max(maps.w,0.0))*screenOcclusion(N,V);
        vec3 FssEss = F0*ab.x+F90*ab.y;
        vec3 FdEss = dF0*ab.x+vec3(dF90)*ab.y;
        vec3 incoming = envSpecular(R,effRough);
        if (look.w>0.5) incoming *= 1.0-0.38*smoothstep(0.0,0.35,-R.y);
        // Screen reflections (glscreen.glsl), as lit.frag reflectScene.
        if (params.x>4.5 && max(FssEss.r,max(FssEss.g,FssEss.b))>0.04 && effRough<0.44) incoming = reflectScene(R,effRough,incoming);
        vec3 specIbl = incoming*FssEss*energyComp*occlusion;
        // Screen bounce (gl/screen.ny) joins the diffuse indirect, as lit.frag.
        vec3 indirect = params.x>4.5 ? screenBounce(Ng) : vec3(0.0);
        vec3 ibl = (irradiance*occlusion+indirect)*diffuseColor*(vec3(1.0)-FdEss)+specIbl;
        vec3 color = max(Lo+ibl,vec3(0.0));
        if (params.x>4.5) {
            color += emission.rgb+glowRadiance();
            alpha *= 1.0-emission.w*(0.74-0.6*rim);
        }
#ifdef NY_VK_FOG_FAR
        // NYTRIX_VK_FOG_* far clamp, as lit.frag (gl/inspect.ny adds the defines).
        float fogNear = NY_VK_FOG_FAR*NY_VK_FOG_NEAR_FRACTION;
        float fogT = clamp((min(length(world-eye.xyz),NY_VK_FOG_FAR)-fogNear)/max(0.001,NY_VK_FOG_FAR-fogNear),0.0,1.0);
        color = mix(color,NY_VK_FOG_COLOR,fogT);
#endif
        channel = ditherSrgb8(linearToSrgb(displayTransform(color)),gl_FragCoord.xy);
    }
    gl_FragColor = vec4(channel,alpha);
}
