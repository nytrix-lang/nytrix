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
layout(location=5) flat in vec4 deckEye;
#define CLOUD_MOON skyMoon(SKY_KEY)
#define SUN_VECTOR scene.sun.xyz
#define SKY_KEY scene.sun
#define CLOUD_OVERRIDE scene.sunColor.w
#define CLOUD_NOISE texSamplers[nonuniformEXT(vTexIndex & 0xffffu)]
#define CLOUD_SHOWERS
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
// Six aperture rays in the tangent plane of the sun. Composite before
// clouds and the moon, so a hidden light cannot shine through them.
float solarRays(vec3 ray,vec3 sun,float mu){
   if(mu<.98) return 0.;
   vec3 axis=normalize(cross(sun,abs(sun.y)<.99 ? vec3(0,1,0) : vec3(0,0,1)));
   vec2 q=vec2(dot(ray,axis),dot(ray,cross(axis,sun)));
   float r=length(q);
   float gap=min(abs(q.y),abs(.8660254*abs(q.x)-.5*abs(q.y)));
   float spoke=exp(-gap/(.0012+.016*r))*exp(-24.*r);
   float corona=exp(-40.*r);
   return (1.-smoothstep(.12,.19,r))*(.86*spoke+.66*corona);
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
   sky+=(glow+light*solarRays(ray,sun,mu)*clearSun)*smoothstep(-.06,.05,sun.y);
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
// Stars of many sizes: few bright, many faint, each with its own colour and
// a slow shimmer that grows towards the horizon.
vec3 starField(vec3 at,float salt,float px){
   vec3 cell=floor(at)+salt; float h=skyHash(cell);
   if(h<.982) return vec3(0.);
   vec3 offset=vec3(skyHash(cell+7.1),skyHash(cell+13.7),skyHash(cell+29.3))*.5+.25;
   float size=length(fract(at)-offset),rare=fract(h*913.7);
   float power=.085+1.6*pow(rare,6.);
   float shimmer=.96+.04*sin(weather.x*(.45+.7*rare)+h*900.);
   // Black body colours from orange giants to blue, a sharp core and, on the
   // few bright ones, a small glow.
   float heat=fract(h*97.);
   vec3 tint=heat<.4 ? mix(vec3(1.,.62,.36),vec3(1.,.93,.82),heat*2.5) : mix(vec3(1.,.97,.95),vec3(.60,.76,1.),(heat-.4)/.6);
   // Never thinner than a pixel, or stars would wink out as the view turns.
   float radius=.052+.065*rare;
   float wide=min(.24,sqrt(radius*radius+.56*px*px));
   float core=exp(-2.2*size*size/(wide*wide))*min(1.,radius*radius/(wide*wide)*2.);
   float halo=pow(rare,5.)*.064*exp(-size*13.);
   return tint*power*shimmer*(core*1.25+halo);
}
// Curtains of polar light. Each step up the ray looks at a higher sheet of
// the same folded bands, so a band reads as rays that stand on a green hem
// and run out into violet.
vec3 aurora(vec3 ray){
   if(ray.y<.03) return vec3(0.);
   float t=weather.x;
   vec2 base=ray.xz/(ray.y+.10);
   vec3 sum=vec3(0.);
   const int N=22;
   float grain=fract(52.9829189*fract(dot(gl_FragCoord.xy,vec2(.06711056,.00583715))));
   for(int i=0;i<N;i++){
      float s=(float(i)+.45+.10*grain)/float(N);
      vec2 p=base*(1.+.62*s);
      // Slow folds: the band's centre line wanders, two bands side by side.
      float fold=.62*sin(p.x*.62+t*.017)+.26*sin(p.x*1.55-t*.031+1.3)+.10*sin(p.x*4.1+t*.05);
      float a=p.y+1.55+fold,b=p.y+3.1+1.25*fold+.35*sin(p.x*.4-t*.012);
      float sheet=exp(-a*a*85.)+.55*exp(-b*b*38.);
      if(sheet<.004) continue;
      // Rays: brightness that depends on the place along the band only.
      float along=p.x+.25*fold;
      float rays=cloudCell(vec3(along*.42+t*.0011,.31,t*.0006)).g*.65+cloudCell(vec3(along*1.7-t*.0019,.72,.2)).g*.55;
      rays=smoothstep(.30,.92,rays);
      float fall=mix(exp(-s*3.0),exp(-s*7.5),1.-rays);
      vec3 tone=mix(vec3(.05,.95,.42),mix(vec3(.12,.42,.85),vec3(.62,.16,.88),smoothstep(.35,.80,s)),smoothstep(.10,.52,s));
      sum+=tone*sheet*fall*(.22+1.25*rays);
   }
   return sum*(2.6/float(N))*smoothstep(.03,.16,ray.y);
}
#ifndef NY_COMPAT_SKY
vec3 rainTint(float day,float snow){ return mix(vec3(.030,.040,.060),vec3(.34,.40,.47),day)*(.55+.9*snow); }
// The channel of a strike: a jagged thread from the deck to the horizon.
vec3 boltGlow(vec3 ray,float t,float cover){
   vec3 f=lightning(t,cover);
   if(f.x<=0. || ray.y<-.02 || ray.y>.42) return vec3(0.);
   float turn=atan(ray.z,ray.x)-f.y; turn-=6.2831853*floor(turn/6.2831853+.5);
   float y=ray.y,wobble=0.,gain=.055,scale=9.;
   for(int i=0;i<4;i++){
      float k=y*scale+f.z*7.3+float(i)*19.,a=floor(k);
      wobble+=gain*(mix(weatherHash(a),weatherHash(a+1.),k-a)-.5); gain*=.52; scale*=2.3;
   }
   float d=abs(turn-wobble),thin=.0011+.0010*(1.-y/.42);
   float core=thin*thin/(d*d+thin*thin),halo=exp(-d*26.);
   return f.x*(vec3(1.9,2.1,2.8)*core*3.2+vec3(.25,.30,.55)*halo)*(1.-smoothstep(.30,.42,y));
}
#endif
// Ice cloud far above the cumulus: thin combed streaks that catch the sun.
vec4 cirrus(vec3 ray,vec3 sun,float storm){
   if(ray.y<=.03) return vec4(0.);
   vec2 p=ray.xz/(ray.y+.10)+weather.x*vec2(.0016,.0007);
   vec2 q=mat2(.83,.56,-.56,.83)*p;
   float broad=cloudCell(vec3(q*vec2(.050,.085),.13)).r;
   // Twist each ice plume with the broad field so the fine streaks
   // do not fan out from one point across the whole sky.
   q.y+=.74*broad+.14*sin(q.x*1.3+2.1*broad);
   q.x+=.38*sin(q.y*1.7);
   float comb=cloudCell(vec3(q*vec2(.10,.62),.61)).g*.62+cloudCell(vec3(q*vec2(.31,1.9),.27)).g*.38;
   float thick=smoothstep(.46,.79,broad)*smoothstep(.39,.84,comb)*smoothstep(.05,.42,ray.y)*(1.-storm)*.24;
   float mu=max(dot(ray,sun),0.);
   vec3 light=sunlight(vec3(sun.x,max(sun.y+.05,.0),sun.z))*(1.15+2.2*pow(mu,14.))+skyRadiance(vec3(0,1,0),sun,0.)*.55;
   return vec4(light*thick,thick);
}
// Neighbour worlds. Each is a lit sphere: day side, soft terminator, night
// side, and a shell of air that glows along the sunlit limb. `at` is its
// direction, `size` its angular radius, `pole` the axis it turns about.
// The alpha is what it hides of the stars behind it.
// Octaves finer than a pixel settle at their mean, so a small disc stays calm.
float landFbm(vec3 p,float px){
   float sum=0.,gain=.5,wide=px*8.;
   for(int i=0;i<4;i++){ sum+=gain*mix(cloudCell(p).g,.48,smoothstep(.35,1.1,wide)); p=p.yzx*2.07+.31; gain*=.5; wide*=2.07; }
   return sum;
}
vec4 world(vec3 ray,vec3 sun,vec3 at,float size,vec3 pole,int kind){
   float mu=dot(ray,at);
   if(mu<cos(size*3.1)) return vec4(0.);
   vec3 t1=normalize(cross(at,pole)),t2=cross(t1,at);
   vec2 q=vec2(dot(ray,t1),dot(ray,t2))/size;
   float r=length(q),px=clamp(fwidth(r),.0005,1.),edge=max(px,.002);
   vec3 L=normalize(vec3(dot(sun,t1),dot(sun,t2),-dot(sun,at)+.35));
   // By night they are the show: never more than half turned away.
   L=normalize(vec3(L.xy,max(L.z,.42)));
   vec4 sum=vec4(0.);
   vec3 skin=kind==0 ? vec3(1.,.72,.42) : (kind==1 ? vec3(1.,.46,.24) : (kind==2 ? vec3(.42,.72,1.) : vec3(.55,1.,.86)));
   if(r<1.+edge){
      vec2 xy=q/max(r,1.);
      vec3 n=vec3(xy,sqrt(max(1.-dot(xy,xy),0.)));
      // Turn the surface about its tilted axis.
      float tilt=kind==0 ? .42 : .2,spin=weather.x*(kind==0 ? .012 : .004);
      vec3 m=vec3(n.x*cos(tilt)+n.y*sin(tilt),n.y*cos(tilt)-n.x*sin(tilt),n.z);
      vec3 g=vec3(m.x*cos(spin)+m.z*sin(spin),m.y,m.z*cos(spin)-m.x*sin(spin));
      vec3 ground; float gloss=0.;
      if(kind==0){
         // Belts and zones, sheared by eddies, with one long-lived storm.
         float eddy=landFbm(g*vec3(.55,1.3,.55)+.2,px*1.3)-.45;
         float lat=g.y+.075*eddy,belt=.5+.5*sin(lat*21.+2.2*sin(lat*6.3));
         ground=mix(vec3(.52,.30,.16),vec3(.93,.80,.60),smoothstep(.2,.8,belt+.5*eddy));
         ground=mix(ground,vec3(.70,.47,.31),.5*smoothstep(.35,.9,abs(lat)));
         vec2 eye=(vec2(atan(g.x,g.z)-.6,g.y+.34))*vec2(1.,2.1);
         ground=mix(ground,vec3(.72,.24,.11),.8*(1.-smoothstep(.13,.21,length(eye)+.04*eddy)));
      } else if(kind==1){
         float h=landFbm(g*.62+.11,px*0.62),c=landFbm(g*1.9+.5,px*1.9);
         ground=mix(vec3(.24,.085,.045),vec3(.80,.40,.20),smoothstep(.28,.68,h*.7+c*.35));
         ground=mix(ground,vec3(.90,.88,.86),smoothstep(.84,.93,abs(g.y)+.13*(c-.45)));
      } else {
         float h=landFbm(g*.50+(kind==2 ? .43 : .07),px*0.5),c=landFbm(g*1.3+vec3(spin*.8,0.,.6),px*1.3);
         float land=smoothstep(.45,.49,h);
         vec3 sea=kind==2 ? vec3(.018,.085,.22) : vec3(.015,.17,.19);
         vec3 dry=kind==2 ? mix(vec3(.10,.22,.075),vec3(.46,.38,.22),smoothstep(.49,.66,h)) : mix(vec3(.24,.12,.30),vec3(.46,.33,.42),smoothstep(.49,.66,h));
         ground=mix(sea,dry,land); gloss=1.-land;
         ground=mix(ground,vec3(.86,.91,.96),smoothstep(.76,.88,abs(g.y)+.16*(h-.45)));
         float veil=smoothstep(.46,.66,c);
         ground=mix(ground,vec3(.93,.95,.98),veil*.92); gloss*=1.-veil;
      }
      float mu0=dot(n,L),lit=smoothstep(-.10,.16,mu0)*max(mu0+.06,0.);
      vec3 warm=mix(vec3(1.,.52,.26),vec3(1.),smoothstep(.0,.35,mu0));
      float shade=1.;
      if(kind==0){
         // The ring lays its shadow over the clouds.
         float x=(n.y+n.x*.30)/max(L.y+L.x*.30,.12);
         float at_=length(n-L*x); shade=1.-.55*smoothstep(1.32,1.42,at_)*(1.-smoothstep(2.05,2.2,at_))*step(0.,x*mu0);
      }
      vec3 col=ground*lit*warm*1.75*shade;
      col+=gloss*pow(max(dot(reflect(-L,n),vec3(0,0,1)),0.),38.)*vec3(1.,.86,.66)*.9*smoothstep(0.,.2,mu0);
      // Air thickens toward the limb.
      float limb=pow(1.-n.z,kind==1 ? 4.5 : 2.6);
      col=mix(col,skin*(lit*1.15+.03),limb*(kind==1 ? .35 : .72));
      float solid=1.-smoothstep(1.-edge,1.+edge,r);
      sum=vec4((col+vec3(.0025,.004,.008))*solid,solid);
   }
   if(kind!=1 && r>1.-edge && r<1.35){
      float mu0=dot(vec3(q/max(r,.001),.0),L);
      float glow=exp(-(r-1.)*26.)*smoothstep(-.35,.55,mu0);
      sum.rgb+=skin*glow*.62*(1.-sum.a); sum.a=max(sum.a,glow*.25);
   }
   if(kind==0 && r<2.7){
      // Rings: a flat disc seen aslant, in front below, hidden behind above.
      vec2 v=vec2(q.x*cos(.30)+q.y*sin(.30),(q.y*cos(.30)-q.x*sin(.30))/.27);
      float w=length(v),aa=fwidth(w);
      bool front=v.y<0.;
      if(w>1.32 && w<2.3 && (front || r>1.)){
         float grooves=cloudCell(vec3(w*1.7,.31,.7)).g*.6+cloudCell(vec3(w*5.9,.13,.2)).b*.4;
         float a=smoothstep(1.32,1.38+aa,w)*(1.-smoothstep(2.2-aa,2.3,w))*mix(.30,.95,smoothstep(.25,.75,grooves));
         a*=1.-.85*smoothstep(.035,.0,abs(w-1.93)-.02);
         // The planet's own shadow falls across them.
         vec3 place=vec3(v.x,.0,v.y);
         vec2 sunward=normalize(L.xz+1e-4);
         float behind=dot(place.xz,-sunward),off=abs(dot(place.xz,vec2(-sunward.y,sunward.x)));
         float dark=step(0.,behind)*(1.-smoothstep(.88,1.02,off));
         vec3 ice=mix(vec3(.62,.50,.38),vec3(.95,.88,.76),grooves)*(.25+.95*max(L.z*.5+.5,0.))*(1.-.9*dark);
         sum=vec4(mix(sum.rgb,ice,a),max(sum.a,a));
      }
   }
   return sum;
}
// The family of worlds. They keep their places among the stars, which turn
// slowly, so each rises and sets.
vec4 worlds(vec3 ray,vec3 sun){
   vec4 sum=vec4(0.);
   float turn=weather.x*.00035,c=cos(turn),s=sin(turn);
   const vec4 at[4]=vec4[4](vec4(-.62,.46,-.64,.125),vec4(.74,.34,-.52,.030),vec4(.30,.66,.69,.044),vec4(-.80,.20,.56,.021));
   for(int i=0;i<4;i++){
      vec3 d=normalize(at[i].xyz); d=vec3(d.x*c-d.z*s,d.y,d.x*s+d.z*c);
      if(dot(ray,d)<cos(at[i].w*3.1)) continue;
      vec4 one=world(ray,sun,d,at[i].w,vec3(.12,.97,.2),i==1 ? 1 : (i==2 ? 2 : (i==3 ? 3 : 0)));
      sum=one+sum*(1.-one.a);
   }
   return sum;
}
vec3 heavens(vec3 ray){
   vec3 sun=skySun(SKY_KEY),moon=skyMoon(SKY_KEY);
   float cover=clamp(max(weather.y,CLOUD_OVERRIDE),0.,1.);
#ifndef NY_COMPAT_SKY
   // Showers cross the block world as cells: look into the one over there.
   float calm=cover; bool cells=deckEye.w>3.5;
   float roofing=cells ? deckEye.w-4. : deckEye.w;
   if(cells) cover=skyCover(deckEye.xyz,ray,weather.x,calm);
#endif
   float storm=smoothstep(.55,1.,cover);
   vec3 sky=skyRadiance(ray,sun,cover);
   float space=0.;
#ifndef NY_COMPAT_SKY
   if(deckEye.w>.5){
      // Over the top of the air the day goes dark but for a thin blue rim.
      float left=airLeft(deckEye.y,ray.y);
      space=1.-left;
      vec3 rim=skyRadiance(normalize(vec3(ray.x,.06,ray.z)),sun,min(cover,.5));
      sky=mix(sky,rim*vec3(.55,.85,1.25),smoothstep(3000.,12000.,deckEye.y)*step(ray.y,.05))*left*left;
   }
#endif
   float mu=dot(ray,sun);
   // The sun as a sphere: a hard limb, darker and redder toward the rim.
   // Chord length agrees with angular radius within the solar disc.
   float rs=length(ray-sun)/.0125;
   // Average the photosphere over the angular pixel footprint. Evaluate
   // derivatives before the horizon test and any moon-only branches.
   float starPx=min(max(length(dFdx(ray)),length(dFdy(ray))),.004);
   float limbPx=max(.025,starPx*(.7/.0125));
   vec3 limb=mix(vec3(1.,.62,.36),vec3(1.),sqrt(max(1.-rs*rs,0.)));
   vec3 disc=sunlight(sun)*(60.*limb*(1.-smoothstep(1.-limbPx,1.+limbPx,rs))+.5*pow(max(mu,0.),900.)+solarRays(ray,sun,mu))*(1.-storm);
   float night=max(1.-smoothstep(-.14,.04,sun.y),space*space);
   if(space>.5) storm=0.;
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
   if(ray.y>0. || space>.3) sky+=disc*(1.-shown);
   if(night>.02 && (ray.y>.0 || space>.3)) {
      // Two scales of dust break up a band of unresolved starlight.
      vec3 pole=normalize(vec3(.50,.28,.82));
      float latitude=dot(ray,pole);
      float band=exp(-latitude*latitude*38.);
      float dust=cloudCell(ray*.52).g+.38*cloudCell(ray*1.72).b;
      float lane=exp(-pow(abs(latitude+.032*sin(ray.x*12.))*24.,2.));
      sky+=vec3(.034,.036,.065)*band*(1.-.75*lane)*dust*night
          *(1.-storm)*smoothstep(.02,.24,ray.y)*(1.-shown);
      sky+=(starField(ray*150.,.0,starPx*150.)+starField(ray*310.,41.,starPx*310.)*.55)*mix(1.,1.7,space)*night*(1.-storm)*max(smoothstep(.0,.22,ray.y),space)*(1.-shown);
      sky+=aurora(ray)*night*(1.-storm)*(1.-shown)*(1.-space);
   }
#ifndef NY_COMPAT_SKY
   if(deckEye.w>.5){
      // Other worlds stand behind the air: by day it washes them out from
      // below, at night and from space they are plain to see.
      vec4 far=worlds(ray,sun);
      if(far.a>0.){
         float clear_=(1.-shown)*(1.-.92*storm)*max(smoothstep(-.02,.16,ray.y),space);
         float dayAir=1.-max(night,space);
         // Bright day air adds itself in front, it never turns black.
         vec3 through=exp(-airDepth()*airMass(max(ray.y,.0))*.8*(1.-space));
         sky=mix(sky,sky*mix(0.,.93,dayAir)+far.rgb/max(far.a,.001)*through*mix(1.,.34,dayAir),far.a*clear_);
      }
   }
#endif
   // Light around the moon falls on the air behind the clouds.
   // A tight ring, a bright corona and a wide blue breath over half the sky.
   float full=max(0.,.5-.5*dot(sun,moon))*smoothstep(-.04,.10,moon.y)*night*(1.-storm),mp=max(mm,0.);
   sky+=full*(vec3(.12,.17,.27)*pow(mp,127.)+vec3(.030,.052,.115)*pow(mp,18.)+vec3(.010,.022,.060)*pow(mp,4.));
   float grain=fract(52.9829189*fract(dot(gl_FragCoord.xy,vec2(.06711056,.00583715))));
   vec4 ice=cirrus(ray,sun,storm)*(1.-min(1.,space*2.2));
   sky=sky*(1.-ice.a)+ice.rgb;
#ifndef NY_COMPAT_SKY
   if(deckEye.w>.5){
      sky+=boltGlow(ray,weather.x,cover);
      cloudCells=cells ? 1. : 0.;
      vec4 deck=cloudDeck(deckEye.xyz,ray,1e9,sun,cover,weather.x,grain);
      sky=sky*deck.a+deck.rgb;
      float rain=(1.-step(.02,space))*rainAmount(cells ? mix(calm,1.,stormCell(deckEye.xz,weather.x)) : cover)*(roofing<2.5 ? 1. : 0.);
      if(rain>0.){
         float snow=roofing>1.5 ? 1. : 0.,day=smoothstep(-.15,.09,sun.y);
         vec3 mist=skyRadiance(normalize(vec3(ray.x,.05,ray.z)),sun,cover)*.55;
         sky=mix(sky,mist,rain*.75*exp(-max(ray.y,0.)*3.2));
         sky+=rainTint(day,snow)*rainVeil(ray,1e6,deckEye.xyz,weather.x,snow)*rain*mix(.55,1.,snow);
      }
      // Roll off bright voxel cloud tops in linear light, before display encoding.
      float peak=max(sky.r,max(sky.g,sky.b));
      return sky/(1.+.22*max(peak-.55,0.));
   }
#endif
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
      vec3 dir=normalize(vDir),ray=skyViewRay(dir),color=vec3(0.);
      // Under water only the window overhead shows the sky. Everything
      // lower is open sea, also past the last wave of the surface mesh.
      float sea=smoothstep(0.,.18,waterDepth)*(1.-smoothstep(.30,.60,dir.y));
      if(sea<1.) color=(vTexIndex & 0xffffu)<1024u ? heavens(ray) : atmosphere(ray);
      if(sea>0.) {
         vec3 sun=skySun(SKY_KEY);
         float cover=clamp(max(weather.y,CLOUD_OVERRIDE),0.,1.);
         color=mix(color,waterVolume(dir,sun,smoothstep(-.15,.17,sun.y),smoothstep(.55,1.,cover),waterDepth,weather.x),sea);
      }
      outColor=vec4(displayEncode(color,gl_FragCoord.xy),1.0);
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
