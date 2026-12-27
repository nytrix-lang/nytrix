#version 450
#ifdef NY_COMPAT_SKY
uniform vec3 rayBase,rayRight,rayUp; // the view ray over the screen
uniform vec4 daylight;
uniform vec4 windCover;
in vec2 screen;
out vec4 outColor;
// display.glsl transform as Vulkan: daylight.w = exposure stops, windCover.z = tone curve.
#define NY_GL_COMPAT 1
#define NY_DISPLAY_PARAMS vec4(0.0,daylight.w,windCover.z,0.0)
#include "display.glsl"
#define weather windCover.xy
#define SUN_VECTOR daylight.xyz
// The Vulkan heavens() as is: scene key (direction, -2-f day clock),
// cloud noise, overcast override (gl/inspect.ny draw_sky).
uniform vec4 skyKey;
uniform vec2 skyFlags;
uniform sampler2D cloudNoise;
#define SKY_KEY skyKey
#define CLOUD_OVERRIDE skyFlags.y
#define CLOUD_NOISE cloudNoise
const float PI = 3.141592653589793 ;
#include "air.glsl"
#include "clouds.glsl"
#else
#extension GL_GOOGLE_include_directive : require
#include "display.glsl"
#extension GL_EXT_nonuniform_qualifier : enable
layout(location=0) in vec3 vDir ;
layout(location=1) flat in uint vTexIndex ;
layout(set=0, binding=0) uniform sampler2D texSamplers[1024] ;
layout(location=0) out vec4 outColor ;
const float PI = 3.141592653589793 ;
vec2 dirToLatLongUvRaw(vec3 d){
   d = normalize(d) ;
   float u = 0.5 + atan(d.x, 0.0 - d.z) / (2.0 * PI) ;
   float v = 0.5 - asin(clamp(d.y, -1.0, 1.0)) / PI ;
   return vec2(u, v) ;
}
vec3 sampleLatLongSeamLod(uint skyIndex, vec3 d, float lod){
   vec2 uvRaw = dirToLatLongUvRaw(d) ;
   float u = fract(uvRaw.x) ;
   float v = clamp(uvRaw.y, 1e-5, 0.99999) ;
   vec3 c = textureLod(texSamplers[nonuniformEXT(skyIndex)], vec2(u, v), lod).rgb ;
   ivec2 ts = textureSize(texSamplers[nonuniformEXT(skyIndex)], 0) ;
   float seamW = max(2.5 / float(max(ts.x, 1)), 1e-5) ;
   float seamDist = min(u, 1.0 - u) ;
   if(seamDist < seamW){
      float uAlt = (u < 0.5) ? (u + 1.0) : (u - 1.0) ;
      vec3 cAlt = textureLod(texSamplers[nonuniformEXT(skyIndex)], vec2(uAlt, v), lod).rgb ;
      float t = clamp(seamDist / seamW, 0.0, 1.0) ;
      c = mix((c + cAlt) * 0.5, c, t) ;
   }
   return c ;
}
layout(location=2) flat in vec2 weather;
layout(location=3) flat in float waterDepth;
layout(location=4) flat in uint moonTexIndex;
#define SUN_VECTOR scene.sun.xyz
#define SKY_KEY scene.sun
#define CLOUD_OVERRIDE scene.sunColor.w
#define CLOUD_NOISE texSamplers[nonuniformEXT(vTexIndex & 0xffffu)]
#include "air.glsl"
#include "clouds.glsl"
#endif
// Stylized fair-weather sky: a calm gradient, a soft sun and one sheet of
// heaped clouds. A cloud is a single surface, never stacked slices: its
// round crowns and shaded bases come from how much cloud lies between a
// point and the light.
float skyHash(vec3 cell) {
   vec3 p=fract(cell*vec3(0.1031,0.11369,0.13787));
   p+=dot(p,p.yzx+19.19);
   return fract((p.x+p.y)*p.z);
}
vec2 skyHash2(vec2 cell) {
   vec3 p=fract(cell.xyx*vec3(.1031,.1030,.0973));
   p+=dot(p,p.yzx+33.33);
   return fract((p.xx+p.yz)*p.zy);
}
// Smooth lattice noise, two independent channels for the cost of one.
vec2 swell(vec2 p) {
   vec2 i=floor(p),f=p-i;
   f=f*f*f*(f*(f*6.-15.)+10.);
   return mix(mix(skyHash2(i),skyHash2(i+vec2(1,0)),f.x),
              mix(skyHash2(i+vec2(0,1)),skyHash2(i+vec2(1,1)),f.x),f.y);
}
// Round lobes: 1 at the centre of the nearest puff, 0 between puffs.
float puffs(vec2 p) {
   vec2 i=floor(p),f=p-i;
   float d=1.;
   for(int y=-1;y<=1;y++) for(int x=-1;x<=1;x++) {
      vec2 o=vec2(x,y);
      vec2 r=o+.18+.64*skyHash2(i+o)-f;
      d=min(d,dot(r,r));
   }
   return 1.-d;
}
// Thickness of the cloud at p; not positive in clear air.
float heap(vec2 p,float cover,float detail) {
   vec2 broad=swell(p*1.15),mid=swell(mat2(.8,.6,-.6,.8)*p*2.6+17.3);
   float bank=.60*broad.x+.40*mid.x;
   float level=mix(.76,.14,cover*(.62+.38*cover));
   float h=(bank-level)*2.9;
   if(h<-.40) return h;
   // Lobes shape the edge of a bank; they do not float free of it.
   float edge=smoothstep(-.40,.05,h);
   // Inside it they only add, so the body has no ragged holes.
   float core=1.-smoothstep(-.02,.24,h);
   float lobe=puffs(p*3.7+mid.y*.35)-.60;
   h+=lobe*.80*edge*(lobe<0. ? core : 1.);
   if(detail>.01 && h>-.14) {
      lobe=puffs(mat2(.6,-.8,.8,.6)*p*8.6)-.60;
      h+=lobe*.34*detail*edge*(lobe<0. ? core : 1.);
   }
   return h;
}
vec3 atmosphere(vec3 ray) {
   vec3 sun=dot(SUN_VECTOR,SUN_VECTOR)>0.01 ? normalize(SUN_VECTOR) : normalize(vec3(0.45,0.55,-0.7));
   float cover=clamp(max(weather.y,CLOUD_OVERRIDE),0.0,1.0);
   float day=smoothstep(-0.15,0.17,sun.y);
   float warm=1.0-smoothstep(0.03,0.36,abs(sun.y));
   float storm=smoothstep(.55,1.,cover);
   float mu=max(0.0,dot(ray,sun));
   float up=max(ray.y,0.0);
   vec3 light=mix(vec3(1.0,0.965,0.87),vec3(1.0,0.50,0.24),warm);
   // Three stops: pale haze, clear mid blue, deep zenith.
   vec3 haze=mix(vec3(.60,.80,.98),mix(vec3(.80,.56,.52),light,.35+.65*mu),warm);
   vec3 middle=mix(vec3(.24,.53,.93),vec3(.38,.42,.68),warm);
   vec3 zenith=mix(vec3(.055,.225,.60),vec3(.075,.14,.40),warm);
   vec3 sky=mix(haze,middle,1.-exp(-up*5.2));
   sky=mix(sky,zenith,smoothstep(.12,.95,up));
   sky=mix(sky,OVERCAST_RADIANCE,storm*.86);
   // Sun: a round disc, a tight halo and a wide warm bloom.
   float clearSun=1.-.9*storm;
   vec3 glow=light*(.20*pow(mu,7.)+.42*pow(mu,90.)+7.5*smoothstep(.99955,.99985,mu))*clearSun;
   sky+=glow*smoothstep(-.06,.05,sun.y);
   sky+=vec3(.42,.12,.05)*warm*exp(-abs(ray.y)*7.)*(.15+.85*mu)*(1.-storm);
   sky=mix(vec3(.007,.014,.040)+vec3(.012,.022,.045)*exp(-up*4.),sky,day);
   if(ray.y<=0.0) return sky;
   if(day<0.98) {
      // A direction-space lattice avoids a longitude seam.
      vec3 cell=ray*170.;
      float star=skyHash(floor(cell));
      float size=length(fract(cell)-.5);
      sky+=mix(vec3(1.,.86,.72),vec3(.74,.86,1.),fract(star*97.))*smoothstep(.985,1.,star)*1.6
         *(1.-smoothstep(.03,.24,size))*(1.-day)*smoothstep(.02,.3,ray.y);
   }
   if(cover<=0.0) return sky;
   // A shallow dome: clouds keep their shape on the way down to the horizon.
   float slope=ray.y+.27;
   vec2 dir=ray.xz/slope,wind=weather.x*vec2(.0085,.0030);
   vec2 p=dir*1.15+wind;
   float near=smoothstep(.04,.35,ray.y);
   float h=heap(p,cover,near);
   float mass=smoothstep(0.,mix(.30,.13,near),h);
   if(mass>0.) {
      // Light falls from the sun and from overhead. On screen overhead is
      // up, which puts bright crowns over shaded bases all around the sky.
      vec2 over=-dir/(length(dir)+.12);
      vec2 toward=sun.xz*.55+over*(1.1-.5*sun.y);
      toward*=1./max(length(toward),.35);
      float veil=.55*max(0.,heap(p+toward*.055,cover,near))+.75*max(0.,heap(p+toward*.150,cover,0.));
      float lit=exp(-1.15*veil)*(1.-.22*smoothstep(.2,1.3,h));
      // A closed deck keeps broad, slow relief.
      lit=mix(lit,.15+.75*swell(p*mat2(.8,.6,-.6,.8)*1.7).x,storm*.8);
      vec3 shade=mix(vec3(.44,.58,.82),vec3(.27,.32,.40),storm);
      shade=mix(shade,vec3(.43,.33,.50),warm*.9);
      vec3 body=mix(vec3(.80,.88,.99),vec3(.44,.50,.56),storm);
      body=mix(body,vec3(.95,.60,.50),warm*.8);
      vec3 tone=mix(shade,body,smoothstep(.22,.62,lit));
      tone=mix(tone,light*mix(1.32,.72,storm),smoothstep(.56,.94,lit));
      // Thin rims glow around the sun.
      tone+=light*pow(mu,9.)*(.08+.8*(1.-smoothstep(.0,.5,h)))*clearSun;
      tone=mix(tone,haze,.80*exp(-ray.y*8.));
      tone=mix(vec3(.022,.034,.066)+vec3(.034,.045,.070)*lit,tone,day);
      sky=mix(sky,tone,mass*smoothstep(.0,.10,ray.y)*smoothstep(0.,.10,cover));
   }
   return sky;
}
// Actual near-side geography from NASA's LROC CGI Moon Kit, area-filtered
// into a small linear material map. See the images/moon.ny header for provenance.
// North is +map.y and lunar east is +map.x; no synthetic crater overlay.
float moonAlbedo(vec2 map,float pixel){
#ifdef NY_COMPAT_SKY
   return .60;
#else
   if(moonTexIndex>=1024u) return .60;
   vec2 uv=clamp(vec2(.5+map.x/PI,.5-map.y/PI),vec2(0),vec2(1));
   // Explicit footprint avoids implicit derivatives inside the lunar limb.
   float lod=log2(max(pixel*(256./PI),1.));
   float value=textureLod(texSamplers[nonuniformEXT(moonTexIndex)],uv,lod).r;
   return .42+.30*value;
#endif
}
vec3 moonSurface(vec3 normal,vec2 map,vec3 sun,float pixel,float terminatorWidth){
   float incidence=dot(normal,sun),lit=max(incidence,0.);
   // Rough lunar soil has a broad backscatter component, with a little
   // diffuse falloff. The sphere and sun direction define the terminator.
   float diffuse=(.72*(2.*lit/(lit+normal.z+.05))+.28*lit)
      *smoothstep(-terminatorWidth,terminatorWidth,incidence);
   float phase=clamp(.5+.5*sun.z,0.,1.);
   float earthshine=.002+.012*(1.-phase)*(1.-phase);
   vec3 albedo=vec3(1.,.985,.965)*moonAlbedo(map,pixel);
   return albedo*(.45*diffuse+vec3(.70,.76,.86)*earthshine);
}
vec3 heavens(vec3 ray){
   vec3 sun=skySun(SKY_KEY),moon=skyMoon(SKY_KEY);
   float cover=clamp(max(weather.y,CLOUD_OVERRIDE),0.,1.),storm=smoothstep(.55,1.,cover);
   vec3 sky=skyRadiance(ray,sun,cover);
   float mu=dot(ray,sun);
   // The sun as a sphere: a hard limb, darker and redder toward the rim.
   float rs=acos(clamp(mu,-1.,1.))/.0125;
   vec3 limb=mix(vec3(1.,.62,.36),vec3(1.),sqrt(max(1.-rs*rs,0.)));
   vec3 disc=sunlight(sun)*(60.*limb*(1.-smoothstep(.92,1.,rs))+.5*pow(max(mu,0.),900.))*(1.-storm);
   float night=1.-smoothstep(-.14,.04,sun.y);
   // A solid spherical moon behind the air and clouds. Its material frame
   // follows celestial north, so the basins stay attached throughout the orbit.
   float shown=0.;
   float mm=dot(ray,moon);
   if(mm>.99) {
      const vec3 pole=vec3(-.31755,.5735764,-.75507);
      vec3 across=cross(moon,pole);
      if(dot(across,across)<.00001) across=cross(moon,vec3(1,0,0));
      vec3 t1=normalize(across),t2=cross(t1,moon);
      vec2 q=vec2(dot(ray,t1),dot(ray,t2))/.0185;
      float radius=length(q),edge=max(.0005,.5*fwidth(radius));
      vec2 xy=q/max(radius,1.);
      vec3 face=vec3(xy,sqrt(max(1.-dot(xy,xy),0.)));
      vec2 map=vec2(atan(face.x,max(face.z,.0001)),asin(clamp(face.y,-1.,1.)));
      vec3 localSun=vec3(dot(sun,t1),dot(sun,t2),-dot(sun,moon));
      float pixel=max(length(dFdx(map)),length(dFdy(map)));
      float terminatorWidth=max(.0005,.5*fwidth(dot(face,localSun)));
      shown=(1.-smoothstep(1.-edge,1.+edge,radius))*smoothstep(-.03,.02,moon.y);
      if(shown>0.) {
         vec3 face_=moonSurface(face,map,localSun,pixel,terminatorWidth);
         vec3 transmission=exp(-airDepth()*airMass(moon.y)*.35);
         // Air in front of the moon still scatters light. Adding its lunar
         // radiance preserves that veil without bleaching the material itself.
         sky+=face_*transmission*shown*(1.-storm*.9);
      }
   }
   if(ray.y>0.) sky+=disc*(1.-shown);
   if(night>.02 && ray.y>.0) {
      vec3 cell=ray*170.; float star=skyHash(floor(cell)),size=length(fract(cell)-.5);
      sky+=mix(vec3(1.,.86,.72),vec3(.74,.86,1.),fract(star*97.))*smoothstep(.985,1.,star)*1.6
         *(1.-smoothstep(.03,.24,size))*night*(1.-storm)*smoothstep(.02,.3,ray.y)*(1.-shown);
   }
   float grain=fract(52.9829189*fract(dot(gl_FragCoord.xy,vec2(.06711056,.00583715))));
   vec4 heap_=clouds(ray,sun,cover,weather.x,grain);
   return sky*heap_.a+heap_.rgb;
}
#ifdef NY_COMPAT_SKY
void main(){
   vec3 ray=normalize(rayBase+rayRight*screen.x+rayUp*screen.y);
   // As Vulkan: the ray-marched heavens when the cloud noise is bound.
   outColor=vec4(displayEncode(skyFlags.x>0.5 ? heavens(ray) : atmosphere(ray),gl_FragCoord.xy),1.);
}
#else
vec3 skyViewRay(vec3 ray){
   // Snell's window contains the whole upper hemisphere, not just the
   // unrefracted zenith. Bend the real sky/cloud/moon lookup, so its detail
   // survives underwater. The water pass owns Fresnel and absorption.
   float immersion=smoothstep(0.,.18,waterDepth);
   if(immersion<=0. || ray.y<=0.) return ray;
   vec2 lateral=ray.xz*mix(1.,1.333,immersion);
   // Beyond the critical angle the water interface is reflective. Keep the
   // hidden sky lookup finite at its horizon instead of normalizing zero.
   return normalize(vec3(lateral.x,sqrt(max(1.-dot(lateral,lateral),0.)),lateral.y));
}
void main(){
   if((vTexIndex & 0x20000u)!=0u){
      vec3 ray=skyViewRay(normalize(vDir));
      outColor=vec4(displayEncode((vTexIndex & 0xffffu)<1024u ? heavens(ray) : atmosphere(ray),gl_FragCoord.xy),1.0);
      return;
   }
   uint skyIndex = vTexIndex & 0xffffu ;
   if(skyIndex >= 1024u){
      outColor = vec4(0.05, 0.05, 0.08, 1.0) ;
      return ;
   }
   vec3 sampled = sampleLatLongSeamLod(skyIndex, vDir, 0.0) ;
   vec3 radiance = scene.sunColor.w>0.5 ? OVERCAST_RADIANCE
                  : ((vTexIndex & 0x10000u) != 0u ? sampled : srgbToLinear(sampled)) ;
   vec3 sky = displayTransform(radiance) ;
   outColor = vec4(ditherSrgb8(linearToSrgb(sky), gl_FragCoord.xy), 1.0) ;
}
#endif
