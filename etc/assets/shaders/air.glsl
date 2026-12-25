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
   float mu=dot(ray,sun),mv=airMass(max(ray.y,.0)),ms=airMass(sun.y);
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
// The orbits match core/os/render/viewer/environment/daylight.ny: 35 degrees north in early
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
   vec3 night=vec3(.007,.014,.034)+vec3(.012,.022,.045)*exp(-ray.y*4.);
   vec3 deck=OVERCAST_RADIANCE*mix(.72,1.08,ray.y)*mix(.03,1.,day);
   return mix(sky+night*(1.-.8*day),deck,storm*.9);
}
