// Ray-marched fair-weather cumulus and storm deck in one shell. CLOUD_NOISE
// is a baked 64^3 tile set: r broad billows, g b a finer cells (see
// etc/assets/images/cloud.ny). Coverage decides where a cloud stands and how tall it
// grows; the cells erode its rim, wispy below and cauliflower on top.
const float CLOUD_BASE=1100.,CLOUD_TOP=2700.,CLOUD_RADIUS=420000.;
vec4 cloudCell(vec3 p){
   // Slices of the volume lie in an 8 x 8 sheet, two of them blended.
   p=fract(p); float z=p.z*64.,a=floor(z),f=z-a;
   vec2 uv=p.xy*62./64.+1./64.;
   float b=mod(a+1.,64.); a=mod(a,64.);
   vec4 u=textureLod(CLOUD_NOISE,(vec2(mod(a,8.),floor(a/8.))+uv)/8.,0.);
   vec4 v=textureLod(CLOUD_NOISE,(vec2(mod(b,8.),floor(b/8.))+uv)/8.,0.);
   return mix(u,v,f);
}
float cloudHeight(vec3 p){ return (length(p+vec3(0,CLOUD_RADIUS,0))-CLOUD_RADIUS-CLOUD_BASE)/(CLOUD_TOP-CLOUD_BASE); }
float cloudDensity(vec3 p,float h,float cover,float t,bool fine){
   if(h<=0. || h>=1.) return 0.;
   // Shear the tops slowly without letting the cloud base drift apart.
   vec3 w=p+vec3(9.,0,3.2)*t;
   w.xz+=h*vec2(460.+130.*sin(t*.014),-180.+95.*cos(t*.011));
   vec4 far=cloudCell(vec3(w.xz/21000.,.37));
   float want=cover+.55*(far.r-.5)+.22*(far.g-.5);
   if(want<=.12) return 0.;
   vec4 n=cloudCell(vec3(w.x,w.y*1.15,w.z)/7400.);
   float body=n.r*.72+n.g*.28;
   // Flat bases, domes that narrow with height.
   float tall=mix(.45,1.,smoothstep(.2,.8,want));
   float shape=smoothstep(0.,.07,h)*(1.-smoothstep(.12*tall,tall,h)*.85)*(1.-smoothstep(.82*tall,tall,h));
   float level=1.-clamp(want,0.,1.)*1.12;
   float d=clamp((body*shape-level)/max(1.-level,.05),0.,1.);
   if(d<=0. || !fine) return d;
   vec4 e=cloudCell(w/1500.+vec3(0,-t*.0035,0)),e2=cloudCell(w/460.+vec3(t*.004,0,0));
   float cells=e.g*.50+e.b*.28+e2.g*.22;
   cells=mix(1.-cells,cells,smoothstep(.02,.28,h));
   float bite=(1.-cells)*.62*(1.-.55*d);
   return clamp((d-bite*.55)/(1.-bite*.55),0.,1.);
}
float cloudPhase(float mu,float g){ return .0796*(1.-g*g)/pow(1.+g*g-2.*g*mu,1.5); }
// Returns light in rgb and what still passes through in a.
vec4 clouds(vec3 ray,vec3 sun,float cover,float t,float jitter){
   if(ray.y<=.004 || cover<=.02) return vec4(0,0,0,1);
   float c=CLOUD_RADIUS*ray.y;
   float from=sqrt(c*c+2.*CLOUD_RADIUS*CLOUD_BASE+CLOUD_BASE*CLOUD_BASE)-c;
   float to=sqrt(c*c+2.*CLOUD_RADIUS*CLOUD_TOP+CLOUD_TOP*CLOUD_TOP)-c;
   to=min(to,from+9000.); if(from>42000.) return vec4(0,0,0,1);
   float storm=smoothstep(.55,1.,cover);
   int steps=int(mix(52.,30.,smoothstep(.05,.5,ray.y)));
   float pace=(to-from)/float(steps),x=from+pace*(.25+.5*jitter);
   vec3 key=sunlight(sun)*SUN_POWER*.92,roof=skyRadiance(vec3(0,1,0),sun,cover),rim=skyRadiance(normalize(vec3(ray.x,.12,ray.z)),sun,cover);
   vec3 moon=vec3(.020,.030,.055)*(1.-smoothstep(-.18,.06,sun.y));
   float mu=dot(ray,sun),clear=1.,seen=0.,depthSum=0.;
   // Phase depends only on the two directions, never on sample depth.
   vec4 phase;
   float g=.78;
   for(int o=0;o<4;o++){ phase[o]=mix(cloudPhase(mu,g),cloudPhase(mu,-.25*g),.22); g*=.55; }
   vec3 sum=vec3(0);
   vec3 toward=normalize(vec3(sun.x,max(sun.y,.10),sun.z));
   for(int i=0;i<steps;i++,x+=pace){
      vec3 p=ray*x; float h=cloudHeight(p);
      float d=cloudDensity(p,h,cover,t,true);
      if(d<=.004) continue;
      // Cover between this point and the sun.
      float tau=0.,s=55.;
      for(int j=0;j<4;j++){
         vec3 q=p+toward*s; tau+=cloudDensity(q,cloudHeight(q),cover,t,j<1)*s*1.25; s*=2.1;
      }
      tau*=.020*mix(1.,.62,storm);
      // Octaves of ever softer light stand in for repeated scattering.
      float lit=0.,a=1.,b=1.;
      for(int o=0;o<4;o++){ lit+=a*exp(-tau*b)*phase[o]; a*=.62; b*=.32; }
      float powder=mix(1.-exp(-d*9.-h*2.5),1.,.45+.55*max(mu,0.));
      float edgeLight=exp(-tau*.72)*smoothstep(.68,1.,mu)*(1.-d);
      vec3 ambient=mix(rim*.24,roof*.85,smoothstep(.02,.85,h));
      vec3 glow=key*(lit*powder*1.64+.12*edgeLight)+ambient*(1.-.40*d)+moon;
      float ext=d*.026,pass=exp(-ext*pace);
      sum+=clear*glow*(1.-pass); depthSum+=clear*(1.-pass)*x; seen+=clear*(1.-pass);
      clear*=pass;
      if(clear<.012){ clear=0.; break; }
   }
   if(seen<=0.) return vec4(0,0,0,1);
   // Far cloud sinks into the air in front of it.
   float air=1.-exp(-depthSum/seen*(.0000235+.00003*storm));
   sum=mix(sum,skyRadiance(ray,sun,cover)*seen,air);
   float edge=smoothstep(.004,.035,ray.y);
   return vec4(sum*edge,mix(1.,clear,edge));
}
