// The air. Rayleigh, dust and ozone scatter one light source through a
// plane-parallel atmosphere, which integrates in closed form. The sky, the
// haze over distance, the light on the ground and the mirror of the sea all
// read these functions, so they always agree.
const vec3 AIR_RAYLEIGH=vec3(.0464,.1080,.2648),AIR_OZONE=vec3(.0130,.0310,.0016);
const float AIR_DUST=.045;
float airMass(float up){
   float a=clamp(up,-.02,1.);
   return 1./(a+.15*pow(93.885-degrees(acos(a)),-1.253));
}
vec3 airDepth(){ return AIR_RAYLEIGH+AIR_OZONE+AIR_DUST*1.1; }
vec3 sunlight(vec3 sun){
   // Below the horizon the last light fades over six degrees.
   return exp(-airDepth()*airMass(sun.y))*smoothstep(-.10,.02,sun.y);
}
// Radiance of clear air toward `ray`, with the sun at intensity 1.
vec3 airglow(vec3 ray,vec3 sun){
   float mu=clamp(dot(ray,sun),-1.,1.),mv=airMass(max(ray.y,.0)),ms=airMass(sun.y);
   vec3 tau=airDepth(),a=exp(-tau*ms),b=exp(-tau*mv);
   // The quotient turns into a derivative where both paths are as long.
   float k=mv-ms; vec3 path=abs(k)<.01 ? a*tau*mv : (a-b)*mv/k;
   float g=.76,mie=.119*(1.-g*g)*(1.+mu*mu)/pow(1.+g*g-2.*g*mu,1.5)/(2.+g*g)*1.5;
   vec3 one=(AIR_RAYLEIGH*.0597*(1.+mu*mu)+AIR_DUST*mie)/tau;
   // Light scattered twice and more is nearly even over the sky.
   vec3 many=(1.-b)*(1.-exp(-tau*2.2))*exp(-tau*ms*.42)*.085;
   return (path*one+many)*smoothstep(-.16,.03,sun.y);
}
const float SUN_POWER=19.;
vec3 sunDirection(vec3 s){ return dot(s,s)>.01 ? normalize(s) : normalize(vec3(.45,.55,-.7)); }
// The island clock. With scene.sun.w below -1.5 it carries the day fraction
// f as -2-f, and scene.sun.xyz is the key light, which is the moon at night.
// The orbits match core/os/render/viewer/graphics/environment/daylight.ny: 35 degrees north in early
// summer, the compass turned so 13.97 h is the authored sun.
float dayClock(float w){ return w< -1.5 ? clamp(-2.-w,0.,.99999) : -1.; }
vec3 orbit(float f,float lag,float decl){
   float h=6.2831853*(f-lag-.5),lat=.6108652;
   float e=-cos(decl)*sin(h),u=sin(lat)*sin(decl)+cos(lat)*cos(decl)*cos(h),n=cos(lat)*sin(decl)-sin(lat)*cos(decl)*cos(h);
   return vec3(e*.9217807-n*.3876649,u,-n*.9217807-e*.3876649);
}
vec3 skySun(vec4 key){ float f=dayClock(key.w); return f<0. ? sunDirection(key.xyz) : orbit(f,0.,.3490659); }
vec3 skyMoon(vec4 key){ float f=dayClock(key.w); return f<0. ? -sunDirection(key.xyz) : orbit(f,.40,-.2792527); }
// Moonlight on the ground: the lit fraction of the disc, fading in as the
// sun's last light goes.
vec3 moonlight(vec3 sun,vec3 moon){
   float lit=.5-.5*dot(moon,sun);
   return vec3(.62,.72,1.)*.42*lit*smoothstep(-.02,.12,moon.y)*(1.-smoothstep(-.15,-.10,sun.y));
}
// Clear sky below cloud, without the disc. `cover` closes it to a grey deck.
vec3 skyRadiance(vec3 ray,vec3 sun,float cover){
   ray.y=max(ray.y,.0);
   float day=smoothstep(-.18,.06,sun.y),storm=smoothstep(.55,1.,cover);
   vec3 sky=airglow(ray,sun)*SUN_POWER;
   // Clear afternoons deepen overhead. At low sun the long path through
   // dust reddens the horizon nearest the sun and leaves a violet east.
   float dusk=day*(1.-smoothstep(.015,.36,sun.y));
   float belt=exp(-ray.y*6.5);
   float west=clamp(.5+.5*dot(ray,sun),0.,1.);
   sky*=mix(vec3(1.),vec3(.57,.77,1.02),smoothstep(.02,.80,ray.y));
   sky+=mix(vec3(.16,.065,.19),vec3(.85,.21,.046),west*west)*dusk*belt;
   vec3 night=vec3(.007,.014,.034)+vec3(.012,.022,.045)*exp(-ray.y*4.);
   vec3 deck=OVERCAST_RADIANCE*mix(.72,1.08,ray.y)*mix(.03,1.,day);
   return mix(sky+night*(1.-.8*day),deck,storm*.9);
}
// Sunlight focused by a rippled surface: a net of thin bright lines that
// swell where they cross, 0..1. `p` in metres, a mesh is about two across.
float causticNet(vec2 p,float t){
   // Light gathers where a sum of bent waves crosses zero.
   vec2 a=p+vec2(.35*sin(p.y*1.7+t*.7)+.18*sin(p.y*3.9-t*.9+1.3),
                 .35*sin(p.x*1.9-t*.6+.8)+.18*sin(p.x*4.3+t*.8));
   float u=sin(a.x*2.3+t*.35)+sin(a.y*2.6-t*.4)+.6*sin((a.x+a.y)*1.9+t*.3);
   float v=sin(a.x*1.7-a.y*2.2-t*.45)+sin(a.y*3.1+a.x*1.2+t*.33);
   float w=1.-clamp(min(abs(u),abs(v)*1.15)/.42,0.,1.);
   return w*w*w;
}
// Light inside the sea toward `ray`: bright overhead, sinking to deep blue
// below, with slow shafts gathered around the refracted sun. The bed, the
// surface seen from below and the open distance all end in this colour.
vec3 waterVolume(vec3 ray,vec3 sun,float day,float storm,float depth,float t){
   float lit=exp(-max(depth,0.)*.075),up=.5+.5*ray.y;
   vec3 body=mix(vec3(.004,.045,.085),vec3(.020,.200,.215),lit)*mix(.42,1.75,up*up);
   vec3 s=normalize(vec3(sun.x*.75,max(sun.y,.12)+.35,sun.z*.75));
   float mu=max(dot(ray,s),0.);
   vec3 a=normalize(cross(s,vec3(.31,0.,.95))),b=cross(s,a);
   float w=atan(dot(ray,b),dot(ray,a)+1e-5);
   float shaft=.5+.22*sin(w*9.+t*.35)+.16*sin(w*17.-t*.5+1.7)+.12*sin(w*31.+t*.8);
   body+=vec3(.10,.34,.30)*lit*(1.-.8*storm)*(.55*pow(mu,5.)*mix(.55,1.25,shaft*shaft*1.4)+.5*pow(mu,40.));
   return body*(.08+.92*day)*(1.-.4*storm);
}
// ---- Weather. The same clock and cover drive the sky, the land and the
// thunder (environment/weather.ny keeps a copy of the strike times).
float weatherHash(float n){ return fract(sin(mod(n,6283.)*12.9898+4.1)*43758.5453); }
float stormCell(vec2 p,float seconds){
   float t=seconds*.00613592315;
   float a=sin(dot(p,vec2(.0039,.0016))-5.*t);
   float b=sin(dot(p,vec2(-.0019,.0052))+3.*t+1.9);
   float c=sin(dot(p,vec2(.0083,.0047))-11.*t+.9*a);
   return smoothstep(.10,.83,.46*a+.38*b+.16*c);
}
// Anchor the snow edge to the surface, even as the camera moves.
float settledSnow(float depth,vec2 ground,float up,float exposure){
   if(depth<=0. || up<=.24) return 0.;
   float drift=.5+.24*sin(.57*ground.x+.31*ground.y)+.21*sin(.83*ground.y-.22*ground.x);
   return smoothstep(.24,.88,up)*clamp(exposure,0.,1.)*smoothstep(.0,.48,depth-.53*drift);
}
float rainAmount(float cover){ return smoothstep(.70,.90,cover); }
// How far the block world has closed into a globe, seen from height `y`.
const float GLOBE=42000.;
float globe(float y){ return smoothstep(400.,5000.,y); }
// Air left along a ray from high up: 1 through the thick of it, 0 in space.
// Looking down past the edge, what counts is how low the ray dips.
float airLeft(float eye,float up){
   float k=globe(eye); if(k<=0.) return 1.;
   float R=GLOBE/k,low=up<0. ? (R+eye)*sqrt(max(1.-up*up,0.))-R : eye;
   return mix(1.,exp(-max(low-1500.,0.)/2600.),smoothstep(2500.,9000.,eye));
}
// The weather a ray looks into, averaged over the way to the cloud base and
// 3.5 km at most. One lookup out there gave every shower a black column of
// haze and a flat disc of cloud. Sky, haze and water all ask here, so the
// horizon has one colour.
float skyCover(vec3 eye,vec3 ray,float t,float cover){
   float reach=clamp((480.-eye.y)/max(.08,ray.y),0.,3500.);
   vec2 way=ray.xz*reach;
   float here=stormCell(eye.xz,t),sum=here;
   sum+=stormCell(eye.xz+way*.12,t)+stormCell(eye.xz+way*.34,t)+stormCell(eye.xz+way*.62,t)+stormCell(eye.xz+way,t);
   return mix(cover,1.,max(.92*here,.62*sum*.2));
}
// Mean storm on the way to a point. Reading it at the point alone made near
// slopes under a shower fainter than the peaks behind them.
float stormAlong(vec3 eye,vec3 ray,float dist,float t,float cover){
   float sum=0.;
   for(int i=0;i<4;i++) sum+=smoothstep(.53,1.,mix(cover,1.,stormCell(eye.xz+ray.xz*dist*(.125+.25*float(i)),t)));
   return sum*.25;
}
// Match weather.ny::_hash exactly for the 128 slots of a storm cycle.
float strikeHash(float n){
   float a=mod(n*109.+71.,4096.);
   return mod(a*a+127.,4096.)/4096.;
}
// x: brightness of the current strike, y: its compass angle, z: its seed.
vec3 lightning(float t,float cover){
   float power=smoothstep(.82,.93,cover);
   if(power<=0.) return vec3(0.);
   t=mod(t,1024.);
   float slot=floor(t/8.),h=strikeHash(slot+3.),x=t-slot*8.-h*5.;
   if(x<0. || x>1.1 || strikeHash(slot+71.)>.72) return vec3(0.);
   // Two or three strokes down the same channel.
   float flick=exp(-x*13.)+.75*exp(-abs(x-.16)*26.)+.55*exp(-abs(x-.37)*18.)*step(.5,strikeHash(slot+19.));
   return vec3(power*min(flick,1.),6.2831853*strikeHash(slot+37.),slot);
}
// The same moving front bends the grass, trees and falling water.
// Keep integer products below 2^24, as in weather.ny::_gust_corner.
float gustHash(vec2 p){
   vec2 k=mod(p,4096.);
   float n=mod(dot(k,vec2(193.,997.))+71.,4096.);
   return mod(n*n+127.,4096.)/4096.;
}
float gustValue(vec2 p){
   vec2 i=floor(p),f=fract(p); f=f*f*(3.-2.*f);
   return mix(mix(gustHash(i),gustHash(i+vec2(1,0)),f.x),
              mix(gustHash(i+vec2(0,1)),gustHash(i+vec2(1,1)),f.x),f.y);
}
float weatherGust(vec2 p,float seconds){
   vec2 q=p*.055-vec2(.80,.42)*seconds*.34;
   return gustValue(q)*.68+gustValue(q*2.7+9.1)*.32;
}
// Rain and snow stand in the air as real drops and flakes: the ray walks the
// cells of a lattice that falls past the eye, each holding at most one. It
// looks the same in every direction; straight up they come down at the lens.
vec3 fallHash(vec3 c){
   c=fract(mod(c,509.)*vec3(.1031,.1030,.0973)+.013); c+=dot(c,c.yxz+33.33);
   return fract((c.xxy+c.yxx)*c.zyx);
}
float fallLayer(vec3 eye,vec3 ray,float dist,float cell,float speed,vec2 drift,float bend,float t,float snow,int steps,float salt){
   // Vary the slope about the eye, never about sea level. Otherwise a
   // tiny change in wind shifts the whole lattice by metres at altitude.
   vec2 slant=drift*bend;
   vec3 d=vec3(ray.x-slant.x*ray.y,ray.y,ray.z-slant.y*ray.y);
   d=mix(d,vec3(1e-4),lessThan(abs(d),vec3(1e-4)));
   vec3 q=vec3(eye.x-drift.x*eye.y,eye.y+speed*t,eye.z-drift.y*eye.y)/cell+salt;
   vec3 c=floor(q),s=sign(d),grow=abs(1./d),next=(c+.5+.5*s-q)/d;
   float sum=0.,reach=float(steps)*.62,len=dot(d,d),far=dist/cell;
   for(int i=0;i<steps;i++){
      if(min(next.x,min(next.y,next.z))-max(grow.x,max(grow.y,grow.z))>far) break;
      vec3 h=fallHash(c);
      if(h.x<mix(.58,.60,snow)){
         vec3 at=c+.28+.44*fract(h.yzx*vec3(7.13,5.71,9.37)+h.x*3.);
         at.xz+=snow*.16*vec2(sin(t*(1.1+h.y)+h.z*40.),cos(t*(.9+h.z)+h.y*40.));
         float half_=mix((.10+.13*h.y)/cell,0.,snow);
         vec3 w=q-at;
         float run=-dot(w.xz,d.xz)/max(dot(d.xz,d.xz),1e-5);
         float up=clamp(w.y+d.y*run,-half_,half_);
         run=-dot(w-vec3(0.,up,0.),d)/len;
         float away=run*cell;
         if(run>0. && away<dist){
            float l=length(w-vec3(0.,up,0.)+d*run)*cell;
            float size=mix(.0032,.0050+.0055*h.z,snow),wide=max(size,.00105*away);
            float tail=mix(.55+.45*up/max(half_,1e-4)*-1.,1.,snow);
            sum+=(1.-smoothstep(wide*mix(.35,.55,snow),wide*1.25,l))*min(1.,size/wide*mix(1.35,1.6,snow))*tail
                 *smoothstep(.22,.75,away)*(1.-smoothstep(.55*reach,reach,run));
         }
      }
      if(next.x<next.y && next.x<next.z){ next.x+=grow.x; c.x+=s.x; }
      else if(next.y<next.z){ next.y+=grow.y; c.y+=s.y; }
      else { next.z+=grow.z; c.z+=s.z; }
   }
   return sum;
}
float rainVeil(vec3 ray,float dist,vec3 eye,float t,float snow){
   float bend=.66+.78*weatherGust(eye.xz,t);
   // As height decreases the drops travel downwind, towards +X and +Z.
   vec2 drift=-vec2(.80,.42)*mix(.20,.49,snow);
   t=mod(t,256.);
   float near_=fallLayer(eye,ray,dist,.72,mix(8.5,.95,snow),drift,bend,t,snow,9,0.);
   float mid=fallLayer(eye,ray,dist,1.7,mix(9.5,1.2,snow),drift*.9,bend,t,snow,9,37.);
   float far=fallLayer(eye,ray,dist,4.1,mix(10.5,1.5,snow),drift*.8,bend,t,snow,8,71.);
   return min(near_+mid*.8+far*.6,1.);
}
