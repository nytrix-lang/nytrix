// Compatibility-profile twins of lit.frag's glowRadiance() and the colour
// gather of screenLight(). Inputs come from backend/gl/screen.ny: the view
// prepass (emissive energy in blue, mipmapped; window depth) and the last
// frame's lit scene. viewRect: viewport origin and 1/size. viewInfo: bloom,
// bounce gain, bounce radius, 1 when the prepass ran this frame (also read
// by compat.frag's screen AO).
uniform sampler2D viewMap, viewDepth, viewRadiance;
uniform vec4 viewRect, viewInfo;
// Screen reflections: on, scene unit scale (lit.frag scene.params.x).
uniform vec4 viewTrace;

vec2 viewUv(vec2 frag){ return (frag-viewRect.xy)*viewRect.zw; }

// Emissive bloom: mips 3..5 of the energy channel, added before exposure.
// The prepass target is viewport sized, so a bias of n selects mip n.
vec3 glowRadiance(){
  if(viewInfo.x<=0.0) return vec3(0.0);
  vec2 uv = viewUv(gl_FragCoord.xy);
  float energy = texture2D(viewMap,uv,3.0).b*0.45
               + texture2D(viewMap,uv,4.0).b*0.35
               + texture2D(viewMap,uv,5.0).b*0.20;
  return vec3(energy*viewInfo.x);
}

// Clip W (view distance) from window depth: z_clip = a*w + b for the
// camera view-projection held in GL_PROJECTION.
float viewDistanceAt(vec2 uv){
  float d = texture2D(viewDepth,uv).r;
  if(d>=1.0) return 0.0;
  mat4 rows = transpose(gl_ProjectionMatrix);
  float a = dot(rows[2].xyz,rows[3].xyz)/max(dot(rows[3].xyz,rows[3].xyz),1e-12);
  float b = rows[2].w-a*rows[3].w;
  float zn = d*2.0-1.0;
  return abs(zn-a)<1e-7 ? 0.0 : b/(zn-a);
}

// Last frame's pixel back to scene radiance: inverse of display.glsl's
// displayTransform (exposure, then PBR Neutral, exactly; ACES and AgX use
// the Neutral inverse, the bounce being a small diffuse term).
vec3 neutralInverse(vec3 o){
  const float start = 0.76, d = 0.24, desaturation = 0.15;
  vec3 c = max(o,vec3(0.0));
  float p = max(c.r,max(c.g,c.b));
  if(p>=start){
    p = min(p,0.9999);
    float peak = d*d/(1.0-p)-d+start;
    float g = 1.0-1.0/(desaturation*(peak-p)+1.0);
    c = (c-g*p)/max(1.0-g,1e-4)*(peak/p);
  }
  float m = min(c.r,min(c.g,c.b));
  float offset = m<0.04 ? sqrt(max(m,0.0)/6.25) : 0.04;
  offset = m<0.04 ? offset-6.25*offset*offset : 0.04;
  return max(c+offset,vec3(0.0));
}
vec3 viewRadianceLod(vec2 uv, float lod){
  vec3 c = texture2D(viewRadiance,uv,lod).rgb;
  vec3 s = mix(c/12.92,pow((c+0.055)/1.055,vec3(2.4)),step(vec3(0.04045),c));
  return neutralInverse(s)/exp2(NY_DISPLAY_PARAMS.y);
}

vec3 viewRadianceAt(vec2 uv){ return viewRadianceLod(uv,0.0); }

// lit.frag reflectSceneLinear over the window depth and last frame's
// radiance: a growing-step march from the surface, a free sample before
// the first crossing, four bisection steps, a roughness-matched mip.
vec3 reflectScene(vec3 ray, float roughness, vec3 fallback){
  if(viewTrace.x<0.5 || viewInfo.w<0.5) return fallback;
  float unit = max(viewTrace.y,0.0001);
  vec4 start = gl_ProjectionMatrix*vec4(world,1.0);
  vec4 delta = gl_ProjectionMatrix*vec4(ray*unit,0.0);
  bool freeSpace = false;
  float last = 0.0;
  for(int i=1;i<=32;i++){
    float t = float(i)*(0.018+float(i)*0.006);
    vec4 clip = start+t*delta;
    if(clip.w<=0.0) break;
    vec2 uv = clip.xy/clip.w*0.5+0.5;
    vec2 edge = min(uv,1.0-uv);
    float margin = min(edge.x,edge.y);
    if(margin<=0.0) break;
    float z = viewDistanceAt(uv);
    float gap = clip.w-(z>0.0 ? z : 1e30);
    if(gap < -0.01*unit) freeSpace = true;
    if(freeSpace && gap>=0.0){
      if(gap > (0.12+2.0*(t-last))*unit) break;
      for(int k=0;k<4;k++){
        float mid = 0.5*(last+t);
        vec4 q = start+delta*mid;
        vec2 sampleUV = q.xy/q.w*0.5+0.5;
        float zq = viewDistanceAt(sampleUV);
        if(q.w<(zq>0.0 ? zq : 1e30)) last = mid;
        else { t = mid; uv = sampleUV; }
      }
      float lod = clamp(log2(max(1.0,roughness*roughness*t*unit/(clip.w*viewRect.z))),0.0,7.0);
      float weight = smoothstep(0.0,0.04,margin)*(1.0-smoothstep(0.22,0.44,roughness));
      return mix(fallback,viewRadianceLod(uv,lod),weight);
    }
    last = t;
  }
  return fallback;
}

float glSliceIntegral(float h, float angle){
  return 0.25*(cos(angle)-cos(2.0*h-angle)+2.0*h*sin(angle));
}

bool glSupportedDepth(vec2 uv, vec2 axis, float z, float tolerance){
  vec2 stepUV = floor(axis*1.5+0.5)*viewRect.zw;
  float a = viewDistanceAt(uv-stepUV);
  float b = viewDistanceAt(uv+stepUV);
  return min(abs(a-z),abs(b-z))<=tolerance;
}

// Diffuse radiance gathered from visible occluders (lit.frag screenLight,
// colour transport only; contact AO is a separate pass).
vec3 screenBounce(vec3 N){
  if(viewInfo.y<=0.0 || viewInfo.z<=0.0) return vec3(0.0);
  vec3 plane = cross(dFdx(world),dFdy(world));
  if(dot(plane,plane)>1e-24) N = normalize(plane);
  mat4 rows = transpose(gl_ProjectionMatrix);
  vec2 invSize = viewRect.zw;
  float depth = 1.0/max(gl_FragCoord.w,1e-7);
  vec3 forward = rows[3].xyz;
  vec3 right = cross(rows[1].xyz,forward);
  vec3 up = cross(forward,rows[0].xyz);
  float det = dot(rows[0].xyz,right);
  if(abs(det)<1e-8) return vec3(0.0);
  vec2 frag = gl_FragCoord.xy-viewRect.xy;
  vec2 ndc = frag*invSize*2.0-1.0;
  vec3 ray = (ndc.x*right+ndc.y*up+cross(rows[0].xyz,rows[1].xyz))/det;
  vec3 dx = right*(2.0*invSize.x/det);
  vec3 dy = up*(2.0*invSize.y/det);
  vec3 V = -normalize(ray);
  if(dot(N,V)<0.0) N = -N;
  float radius = viewInfo.z;
  float bias = max(0.007*radius,0.8*(1.0+depth)*(1.0+depth)/65535.0);
  float bounceRadius = 2.8*radius;
  vec3 incoming = vec3(0.0);
  float full = 0.0;
  for(int s=0; s<3; ++s){
    float a = 3.14159265*(float(s)+0.25)/3.0;
    vec2 axis = vec2(cos(a),sin(a));
    vec3 stepRay = dx*axis.x+dy*axis.y;
    vec3 tangent = normalize(stepRay-V*dot(stepRay,V));
    vec2 projected = vec2(max(0.0001,dot(N,V)),dot(N,tangent));
    float weight = length(projected);
    float tilt = atan(projected.y,projected.x);
    float span = clamp(radius/(depth*length(stepRay)),2.0,96.0);
    for(int side=0; side<2; ++side){
      float signSide = side==0 ? 1.0 : -1.0;
      float angle = signSide*tilt;
      float lightHorizon = 1.57079633+angle;
      full += weight*glSliceIntegral(lightHorizon,angle);
      for(int tap=1; tap<=4; ++tap){
        float t = float(tap)*0.25;
        float reach = tap==4 ? min(144.0,span*1.35) : 1.0+(span-1.0)*t*t;
        vec2 delta = floor(axis*signSide*reach+0.5);
        vec2 uv = (frag+delta)*invSize;
        if(any(lessThan(uv,vec2(0.0))) || any(greaterThanEqual(uv,vec2(1.0)))) break;
        float z = viewDistanceAt(uv);
        if(z<=0.0 || abs(z-depth)>bounceRadius) continue;
        vec3 offset = (z-depth)*ray+z*(dx*delta.x+dy*delta.y);
        float len = length(offset);
        if(len<=bias || len>=bounceRadius || dot(N,offset)<=bias+0.14*len) continue;
        vec3 dir = normalize(offset-bias*N);
        float theta = acos(clamp(dot(V,dir),-1.0,1.0));
        float lightTheta = mix(theta,1.57079633+angle,smoothstep(0.20*bounceRadius,bounceRadius,len));
        if(lightTheta>=lightHorizon) continue;
        if(!glSupportedDepth(uv,axis,z,max(4.0*bias,5.0*z*length(stepRay)))) continue;
        float cover = max(0.0,glSliceIntegral(lightHorizon,angle)-glSliceIntegral(lightTheta,angle));
        vec3 radiance = viewRadianceAt(uv);
        float peak = max(radiance.r,max(radiance.g,radiance.b));
        incoming += radiance*(cover*weight/max(1.0,peak/4.0));
        lightHorizon = lightTheta;
      }
    }
  }
  return incoming*viewInfo.y/max(full,1e-4);
}
