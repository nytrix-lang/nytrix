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
// The deck follows the globe's curve when it is seen from high up.
float cloudRadius=CLOUD_RADIUS;
float cloudHeight(vec3 p){ return (length(p+vec3(0,cloudRadius,0))-cloudRadius-CLOUD_BASE)/(CLOUD_TOP-CLOUD_BASE); }
// 1 where showers cross the land as cells: clouds then tower over each one.
float cloudCells=0.;
float cloudDensity(vec3 p,float h,float cover,float t,bool fine){
   if(h<=0. || h>=1.) return 0.;
#ifdef CLOUD_SHOWERS
   if(cloudCells>0.) cover=mix(cover,1.,.72*stormCell(p.xz/1.739,t));
#endif
   // Shear the tops slowly without letting the cloud base drift apart.
   vec3 w=p+vec3(9.,0,3.2)*t;
   w.xz+=h*vec2(460.+130.*sin(t*.014),-180.+95.*cos(t*.011));
   vec4 far=cloudCell(vec3(w.xz/21000.,.37));
   // Fronts and clearings tens of kilometres wide gather the clouds into
   // banks. An overcast sky closes the gaps again.
   float front=cloudCell(vec3(w.zx/83000.,.71)).r-.5;
   float want=cover+(.55*(far.r-.5)+.22*(far.g-.5)+.95*front-.05)*(1.-.55*smoothstep(.6,1.,cover));
   if(want<=.12) return 0.;

   // Stretch groups along the wind and let local humidity vary the
   // cloud tops. Sample in the advected frame so the wisps stay attached.
   vec4 bank=cloudCell(vec3((w.xz+vec2(.34,-.18)*w.zx)/vec2(12800.,5700.),.23));
   w.xz+=(bank.rg-.5)*vec2(1130.,590.);
   want+=(bank.r-.5)*.24*(1.-smoothstep(.65,1.,cover));
   // Flat bases, domes that narrow with height.
   float tall=mix(.36,1.,smoothstep(.16,.88,want+.28*(bank.g-.5)));
   float shape=smoothstep(0.,.07,h)*(1.-smoothstep(.12*tall,tall,h)*.85)*(1.-smoothstep(.82*tall,tall,h));
   float level=1.-clamp(want,0.,1.)*1.12;
   // Both noise channels are bounded by one. Reject clear air before
   // the 3D sample, including the empty space above short clouds.
   if(shape<=level) return 0.;
   vec4 n=cloudCell(vec3(w.x,w.y*1.15,w.z)/7400.);
   // Break up the broad humidity field at the scale of a cloud
   // tower. Use the same lobes in the light and camera marches.
   // Bent by the broad field, or every lobe comes out the same round ball.
   vec4 tower=cloudCell((w+vec3(n.g-.5,.27*(n.b-.5),n.r-.5)*920.)/3100.+vec3(.31,.19,.63));
   float body=n.r*.36+n.g*.19+tower.r*.27+tower.g*.18;
   float d=clamp((body*shape-level)/max(1.-level,.05),0.,1.);
   if(d<=0. || !fine) return d;
   vec4 e=cloudCell(w/1370.+vec3(0,-t*.002,0)),e2=cloudCell(w/590.+vec3(t*.002,0,0));
   float cells=e.g*.62+e.b*.24+e2.g*.14;
   cells=mix(1.-cells,cells,smoothstep(.02,.28,h));
   // Bite deep into the rim and little into the core: crisp heads, solid body.
   float bite=(1.-cells)*.49*(1.-.72*smoothstep(.0,.55,d));
   return smoothstep(.0,.50,clamp((d-bite)/(1.-bite),0.,1.));
}
float cloudPhase(float mu,float g){ return .0796*(1.-g*g)/pow(1.+g*g-2.*g*mu,1.5); }
// Distances along a ray to the shell of height `h`, seen from height `e`.
// Written without the difference of two huge squares.
vec2 cloudShell(float e,float up,float h){
   float c=(cloudRadius+e)*up,q=c*c-(e-h)*(2.*cloudRadius+e+h);
   if(q<0.) return vec2(1.,-1.);
   q=sqrt(q); return vec2(-c-q,-c+q);
}
// Light in rgb and what still passes in a, for a ray from `eye` that ends
// after `reach` metres. The eye may stand below, inside or above the deck.
vec4 cloudsFrom(vec3 eye,vec3 ray,float reach,vec3 sun,float cover,float t,float jitter){
   if(cover<=.02) return vec4(0,0,0,1);
   vec2 low=cloudShell(eye.y,ray.y,CLOUD_BASE),high=cloudShell(eye.y,ray.y,CLOUD_TOP);
   float from=0.,to=0.;
   if(eye.y<CLOUD_BASE){
      if(ray.y<=.004) return vec4(0,0,0,1);
      from=low.y; to=high.y;
   } else if(eye.y>CLOUD_TOP){
      if(high.x>high.y || high.x<0.) return vec4(0,0,0,1);
      from=high.x; to=low.x<=low.y ? low.x : high.y;
   } else to=low.x<=low.y && low.x>0. ? low.x : high.y;
   bool among=from<=0.;
   to=min(min(to,from+(among ? 14000. : 9000.)),reach);
   if(from>42000.+4.*max(eye.y,0.) || to<=from) return vec4(0,0,0,1);
   float storm=smoothstep(.55,1.,cover);
   // Anchor sample spheres at the camera. Starting a fresh grid at
   // the base of the deck translates it by hundreds of metres per
   // degree near the horizon, drawing the same silhouette in stripes.
   // Clip only the first and last interval to the shell. New intervals
   // enter at zero optical depth, including when flying into the deck.
   float span=to-from;
   // Tighter spacing toward the zenith, where the fast-changing
   // vertical density otherwise resolves into successive rings.
   float upper=smoothstep(CLOUD_TOP,CLOUD_TOP+1800.,eye.y);
   float stride=mix(112.,86.,upper)*inversesqrt(1.+1.2*ray.y*ray.y);
   float first=floor(from/stride)*stride;
   float count=max(1.,span/stride);
   int steps=int(ceil(among ? count : (to-first)/stride));
   vec3 key=sunlight(sun)*SUN_POWER*.92,roof=skyRadiance(vec3(0,1,0),sun,cover),rim=skyRadiance(normalize(vec3(ray.x,.12,ray.z)),sun,cover);
   float dark=1.-smoothstep(-.18,.06,sun.y);
   vec3 night=vec3(.008,.015,.031)*dark;
   // After dark the moon takes over as the lamp.
   vec3 lamp=sun;
#ifdef CLOUD_MOON
   if(sun.y<-.09){ lamp=CLOUD_MOON; key=moonlight(sun,lamp)*.92; }
#endif
   vec3 flash=lightning(t,cover);
   vec3 bolt=vec3(cos(flash.y),.0,sin(flash.y));
   float mu=dot(ray,lamp),clear=1.,seen=0.,depthSum=0.;
   // Phase depends only on the two directions, never on sample depth.
   vec4 phase;
   float g=.78;
   for(int o=0;o<4;o++){ phase[o]=mix(cloudPhase(mu,g),cloudPhase(mu,-.25*g),.22); g*=.55; }
   vec3 sum=vec3(0);
   vec3 toward=normalize(vec3(lamp.x,max(lamp.y,.10),lamp.z));
   float begin=from;
   for(int i=0;i<steps;i++){
      // Among the clouds the steps grow with distance from the eye.
      float f=min(float(i+1)/count,1.);
      float end=among ? from+span*f*(.45+.55*f) : min(to,first+float(i+1)*stride);
      // Keep each stratum close to its midpoint. Large random shifts
      // turned the leading edge into a moving screen-door pattern.
      float width=end-begin,x=begin+width*(.5+(jitter-.5)*(among ? .38 : .16));
      begin=end;
      vec3 p=eye+ray*x; float h=cloudHeight(p);
      float d=cloudDensity(p,h,cover,t,true);
      if(d<=.0005) continue;
      // Cover between this point and the sun.
      float tau=0.,s=70.;
      for(int j=0;j<3;j++){
         vec3 q=p+toward*s; tau+=cloudDensity(q,cloudHeight(q),cover,t,j==0)*s*1.5; s*=2.65;
      }
      tau*=.036*mix(1.,.45,storm);
      // Octaves of ever softer light stand in for repeated scattering.
      float lit=0.,a=1.,b=1.;
      for(int o=0;o<4;o++){ lit+=a*exp(-tau*b)*phase[o]; a*=.62; b*=.32; }
      float powder=mix(1.-exp(-d*9.-h*2.5),1.,.45+.55*max(mu,0.));
      float edgeLight=exp(-tau*.72)*smoothstep(.68,1.,mu)*(1.-d);
      vec3 ambient=mix(rim*vec3(.13,.17,.25),roof*.80,smoothstep(.02,.80,h));
      // Creases between the heads see less of the sky.
      ambient*=mix(1.,.62,(1.-exp(-tau*.55))*(1.-storm));
      // The dense base picks up cool sky fill, the sunward edge stays
      // luminous even with the core already optically thick.
      edgeLight+=.21*exp(-tau*.31)*smoothstep(.26,1.,mu)*(1.-d);
      vec3 glow=key*(lit*powder*1.22+.12*edgeLight)+ambient*(1.-.40*d)+night*(.60+.70*h+.28*exp(-tau*.5));
      // A strike lights the deck from within, brightest around its channel.
      if(flash.x>0.) glow+=vec3(.62,.72,1.)*flash.x*(.35+3.2*pow(max(dot(normalize(vec3(ray.x,0.,ray.z)),bolt),0.),14.))*(1.-.6*h);
      float ext=d*mix(.019,.011,dark),pass=exp(-ext*width);
      sum+=clear*glow*(1.-pass); depthSum+=clear*(1.-pass)*x; seen+=clear*(1.-pass);
      clear*=pass;
      if(clear<.004) break;
   }
   if(seen<=0.) return vec4(0,0,0,1);
   // Far cloud sinks into the air in front of it.
   float air=1.-exp(-depthSum/seen*(.0000235+.00003*storm)*exp(-max(eye.y-CLOUD_TOP,0.)/6000.));
   sum=mix(sum,skyRadiance(ray,sun,cover)*seen,air);
   // A rain cloud keeps most of the light to itself.
   sum*=1.-.52*rainAmount(cover)*(1.-.6*flash.x);
   // Roll the sunlit crowns off softly and keep their hue: past the knee
   // they gain ever less, so the modelling never burns out to flat white.
   float peak=max(max(sum.r,sum.g),sum.b)/seen;
   if(peak>.55) sum*=(.55+.52*(1.-exp(-(peak-.55)/.95)))/peak;
   float edge=eye.y<CLOUD_BASE ? smoothstep(.004,.062,ray.y) : 1.;
   // The deck thins out before the last distance it is drawn at.
   edge*=1.-smoothstep(.62,1.,from/(42000.+4.*max(eye.y,0.)));
   return vec4(sum*edge,mix(1.,clear,edge));
}
vec4 clouds(vec3 ray,vec3 sun,float cover,float t,float jitter){ return cloudsFrom(vec3(0),ray,1e9,sun,cover,t,jitter); }
// The block world hangs the same clouds lower and smaller, among its peaks:
// base at 330 m, crowns up to 1250 m. Metres there to metres here.
const float DECK_SCALE=1.739,DECK_LIFT=526.;
vec3 deckPoint(vec3 p){ return vec3(p.x*DECK_SCALE,p.y*DECK_SCALE+DECK_LIFT,p.z*DECK_SCALE); }
vec4 cloudDeck(vec3 eye,vec3 ray,float reach,vec3 sun,float cover,float t,float jitter){
   float k=globe(eye.y);
   if(k>0.) cloudRadius=min(CLOUD_RADIUS,GLOBE*DECK_SCALE/k);
   return cloudsFrom(deckPoint(eye),ray,reach*DECK_SCALE,sun,cover,t,jitter);
}
// Sunlight left under the deck at a point on the land, 0..1.
float deckShade(vec3 p,vec3 sun,float cover,float t){
   if(cover<=.02) return 1.;
   vec3 q=deckPoint(p),s=vec3(sun.x,max(sun.y,.16),sun.z);
   float sum=0.;
   for(int i=0;i<2;i++){
      float h=i==0 ? .14 : .40,up=CLOUD_BASE+h*(CLOUD_TOP-CLOUD_BASE)-q.y;
      if(up>0.) sum+=cloudDensity(q+s*(up/s.y),h,cover,t,false);
   }
   return exp(-sum*3.4);
}
