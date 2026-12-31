// Water in metres. Shared GLSL 120/450 pass. All lookups, including
// refraction and contact shadows, stay inside the current camera.
#define PORT water[0]
#define LEVEL water[1].x
#define CLOCK water[1].y
#define WEATHER water[1].z
#define FLOW water[7].xy
#define BEND water[7].z
#define BLUR water[7].w
#define IOR water[6].w
#define NET water[5].w
#define LENS water[2].w
#define DEBUG_WATER floor(water[2].x/16.)
#define WATER_MODE mod(water[2].x,4.)
#define WATER_QUALITY mod(floor(water[2].x/4.),4.)
float seed(vec2 p){
   vec3 q=fract(p.xyx*vec3(.1031,.11369,.13787));
   q+=dot(q,q.yzx+19.19);
   return fract((q.x+q.y)*q.z);
}
vec2 bounded(vec2 p){return clamp(p,PORT.xy+.5/SIZE,PORT.xy+PORT.zw-.5/SIZE);}
vec3 fetchSea(vec2 p){return S(bounded(p));}
float rangeSea(vec2 p){return D(bounded(p));}
vec3 pathRay(vec2 uv){
   vec2 q=(uv-PORT.xy)/PORT.zw*2.-1.;
   return RAYZ+RAYX*q.x-RAYY*q.y;
}
vec2 projectSea(vec3 r){
   vec3 f=normalize(RAYZ);
   vec3 v=r/max(.01,dot(r,f))-f;
   return PORT.xy+PORT.zw*(.5+.5*vec2(dot(v,RAYX)/dot(RAYX,RAYX),-dot(v,RAYY)/dot(RAYY,RAYY)));
}
// Identical phase warp to ocean.swell_height. Keep capillary normal
// detail out of the signed mask so it cannot make the horizon crawl.
float crest(vec2 p){
   if(water[1].w<0.) return LEVEL;
   float t=CLOCK;
   float u=sin(dot(p,vec2(.043,.029))+t*.073+1.3);
   float v=sin(dot(p,vec2(-.031,.052))-t*.059+4.1);
   vec2 q=p+vec2(3.2*u+1.7*v,2.4*v-1.6*u);
   vec4 phase=vec4(dot(q,vec2(.23,.17)),dot(q,vec2(-.18,.31)),dot(q,vec2(.39,-.12)),dot(q,vec2(-.12,-.49)))
      -t*vec4(.83,1.11,1.31,1.57)+vec4(.4,2.1,4.7,1.2);
   return LEVEL+dot(vec4(.020,.017,.013,.010),sin(phase))*mix(.46,1.35,clamp(.42*water[1].w+.45*water[8].w,0.,1.));
}
vec2 flowMap(vec2 p){
   p-=FLOW*CLOCK;
   return vec2(sin(p.y*2.7+.67*CLOCK+sin(p.x*1.6))+.41*sin(5.3*p.x-CLOCK),
               cos(p.x*2.1+.61*CLOCK+cos(p.y*2.5))+.37*cos(p.y*6.2+CLOCK));
}
float lattice(vec2 q){
   vec2 p=q*.69+.17*flowMap(q*.85);
   vec3 phase=vec3(dot(p,vec2(2.8,1.7)),dot(p,vec2(-1.3,3.8)),dot(p,vec2(4.1,-2.1)))+CLOCK*vec3(.31,-.42,.27);
   vec3 a=sin(phase+sin(phase.yzx*1.4)*.69);
   float k=min(abs(a.x+a.y*.74),abs(a.z+a.x*.77));
   return .36*exp(-k*5.)+.64*exp(-k*24.);
}
vec3 openSky(vec3 r,float day,float storm){
   float mu=max(0.,dot(SUNDIR,r));
   vec3 sky=mix(vec3(.82,.94,.96),vec3(.12,.59,.89),sqrt(max(0.,r.y)));
   return mix(sky,vec3(.42,.54,.64),storm)*(.15+.85*day)+vec3(1.,.89,.65)*pow(mu,55.)*day*(1.-storm);
}
vec3 liquidPixel(vec2 uv){
   bool reduced=h2.y< -1.5;
   if(reduced){
      if(any(greaterThanEqual(uv,vec2(.5)))) discard;
      uv*=2.;
   }
   if(any(lessThan(uv,PORT.xy)) || any(greaterThanEqual(uv,PORT.xy+PORT.zw))){
      if(h2.y>=0.) return S(uv);
      discard;
   }
   vec2 local=(uv-PORT.xy)/PORT.zw;
   float day=smoothstep(-.16,.22,SUNDIR.y),storm=smoothstep(.45,1.,WEATHER);
   vec3 axis=pathRay(uv),ray=normalize(axis);
   float d=rangeSea(uv),dist=d*length(axis);
   bool emptyRay=d>.997*FAR;
   float t=CLOCK;
   vec3 sun=-refract(-SUNDIR,vec3(0.,1.,0.),1./IOR);
   vec2 lane=sun.xz/max(sun.y,.25);
   float eyeDepth=crest(EYE.xz)-EYE.y;
   // Intersect the actual near-plane footprint with the displaced sea.
   // Farther out use a bounded fixed point solve on the same height field.
   float aperture=max(h0.w*h1.y,.02);
   vec3 glass=EYE+axis*aperture;
   float signedMask=crest(glass.xz)-glass.y;
   float pixel=max(.00008,fwidth(signedMask));
   float wet=smoothstep(-pixel,pixel,signedMask);
   float hem=(1.-smoothstep(.45,3.5,abs(signedMask)/pixel));
   float dy=abs(ray.y)<.00001 ? .00001 : ray.y;
   float hit=eyeDepth/dy;
   for(int i=0;i<4;i++){
      float r=clamp(hit,aperture,70.);
      hit=(crest(EYE.xz+ray.xz*r)-EYE.y)/dy;
   }
   if(hit<aperture*length(axis) || (signedMask>0.)!=(ray.y>0.)) hit=1e5;
   vec3 p=EYE+ray*min(dist,100.);
   float bottom=crest(p.xz)-p.y;
   float through=hit<dist ? 1. : 0.;
   float path=mix(through*max(0.,dist-hit),min(dist,hit),wet);
   path=min(path,64.);
   // Dry fragments, including all of a camera just clear of the sea,
   // retain their original scene colour. A crossing may still wet the lens.
   bool dry=path<.0001 && hem<.001 && LENS<=0. && water[8].z<.5 && DEBUG_WATER<.5;
   if(dry && !reduced) return fetchSea(uv);
   // Depth-reproject into the previous camera. Even on a stationary
   // turn, limit the offset at fast-moving silhouettes.
   vec3 turn=vec3(water[2].yz,water[8].y);
   vec3 oldRay=axis*d+vec3(h1.zw,h2.x);
   oldRay+=2.*cross(turn,cross(turn,oldRay)+sqrt(max(0.,1.-dot(turn,turn)))*oldRay);
   vec2 velocity=(projectSea(oldRay)-uv)*SIZE;
   float stability=1.-.72*smoothstep(1.,18.,length(velocity));
   vec2 flow=flowMap((EYE+ray*min(dist,5.)).xz+ray.xy*2.4);
   vec2 offset=flow*.00165*BEND*stability*smoothstep(.1,5.,path);
   bool lensOnly=water[8].z<.5 && EYE.y>LEVEL+.18 && LENS>0.;
   if(lensOnly) offset=vec2(0.);
   vec2 c=local-.5;
   float lensSpark=0.;
   if(LENS>0.){
      vec2 g=local*vec2(14.4,9.)-vec2(0.,(1.-LENS)*1.6);
      float pick=seed(floor(g));
      vec2 ball=fract(g)-.27-.46*vec2(seed(floor(g)+2.),seed(floor(g)+8.));
      ball.y*=.82+.13*pick;
      float radius=length(ball)/(.033+.126*seed(floor(g)+27.));
      float drop=LENS*step(.74,pick)*(1.-smoothstep(.85,1.,radius));
      lensSpark=drop*(.32*exp(-190.*dot(ball+vec2(.036,.054),ball+vec2(.036,.054)))
         +.14*pow(radius,4.)-.065);
      offset+=ball*.137*drop+LENS*.012*c*sin(length(c)*56.+LENS*30.);
   }
   if(lensOnly) return fetchSea(uv+offset)+vec3(.8,.96,1.)*lensSpark;
   vec3 shallow=water[6].rgb,deep=water[5].rgb;
   float direct=day*(1.-.88*storm);
   float ambient=(.14+.86*day)*(1.-.55*storm)+water[8].x;
   // Light leaking through apertures. The composite includes the actual
   // gates and sky here, before HUD, unlike the earlier opaque light pass.
   vec3 incident=vec3(0.);
   if(water[8].z<.5 && h2.y<0. && WATER_MODE>1.5){
      vec2 stepSun=normalize(vec2(dot(sun,RAYX),-dot(sun,RAYY))+vec2(.0001))*.024;
      for(int j=1;j<=4;j++){
         vec2 tap=uv+PORT.zw*stepSun*float(j);
         vec3 lit=fetchSea(tap);
         float sky=step(.994*FAR,rangeSea(tap));
         incident+=max(lit-.52,vec3(0.))*(.11+.12*sky);
      }
   }
   vec3 sigma=water[3].rgb+water[4].rgb;
   vec3 vis=exp(-sigma*path*water[3].w),light=vec3(0.);
#ifndef NY_LIQUID_GL
   // Store mean incident radiance, not integrated fog, so a foreground
   // silhouette uses its own full-resolution transmittance.
   if(h2.y>=0.){
      vec2 atHalf=clamp(uv*.5,PORT.xy*.5+.5/SIZE,(PORT.xy+PORT.zw)*.5-.5/SIZE);
      light=textureLod(texSamplers[nonuniformEXT(int(h2.y))],atHalf,0.).rgb*(1.-vis);
   } else
#endif
   {
      // Front-to-back Beer-Lambert transport. The phase is normalized to
      // isotropic scattering. Sample positions jitter inside their strata.
      float mu=clamp(dot(ray,sun),-1.,1.);
      float g=.58,phase=(1.-g*g)/pow(1.+g*g-2.*g*mu,1.5);
      float n=WATER_MODE<1.5 ? 1. : 6.+5.*WATER_QUALITY;
   #ifdef NY_LIQUID_GL
      n=min(n,8.);
   #endif
      float prev=0.;
      vis=vec3(1.);
      float jitter=.5+.084*(fract(seed(floor(uv*SIZE*.5))+floor(TIME*24.)*.618)-.5);
      float start=wet>.5 ? 0. : min(hit,dist);
      for(int i=0;i<16;i++){
         if(float(i)>=n) break;
         float f=(float(i)+1.)/n,end=path*f*(.36+.64*f);
         float ds=end-prev;
         vec3 tr=exp(-ds*sigma*water[3].w);
         vec3 b=EYE+ray*(start+prev+jitter*ds);
         prev=end;
         float h=max(LEVEL-b.y,0.);
         float fall=exp(-h*.22);
         vec2 beam=(b.xz+lane*h)*.69;
         float shaft=.5+.24*sin(beam.x+sin(beam.y*1.9+t*.24))+.26*sin(beam.x*3.1+beam.y*1.3+t*.34);
         vec3 source=mix(deep,shallow,fall)*ambient*(.84+.37*ray.y);
         source+=incident*vec3(.53,.87,1.)*fall;
         float shafts=pow(max(0.,.5+.5*sin(beam.x*2.7+.51*sin(beam.y*1.6)+t*.19)),4.);
         source+=shallow*fall*direct*(phase*.038+(.22+phase*.47)*shaft*shaft*water[4].w);
         source+=vec3(.22,.62,.65)*direct*fall*shafts*water[4].w*(.23+.6*max(0.,mu));
         // Soft shoulder avoids clipped cyan where shaft and sky overlap.
         vec3 bright=max(source-.69,vec3(0.));
         source=min(source,vec3(.69))+bright/(1.+bright/.31);
         light+=vis*(1.-tr)*source;
         vis*=tr;
      }
      if(reduced) return light/max(1.-vis,vec3(.00001));
   }
   float diff=abs(rangeSea(uv+offset)-d);
   offset*=1.-smoothstep(.03,.21,diff/max(d,.01));
   vec2 at=uv+offset;
   vec3 color=fetchSea(at);
   if(emptyRay && water[8].z>.5) color=openSky(normalize(pathRay(at)),day,storm);
   if(!emptyRay && bottom>0.){
      // Warm transmitting tissue in the reef keeps colour in the tips.
      float rose=smoothstep(.075,.29,color.r-color.g)*smoothstep(.0,.21,color.b-color.g+.12);
      float leaf=smoothstep(.02,.23,color.g-color.r);
      color*=mix(.48+.52*ambient,1.,.22);
      // Subsurface transmission follows the view/light angle on thin
      // blades and coral branches. Cold backlight, warmer shallow tips.
      float back=pow(max(0.,dot(ray,sun)),3.);
      color+=direct*back*vec3(.37,.54,.33)*(rose+leaf)*exp(-bottom*.1);
      color+=direct*(.46+.54*max(0.,dot(ray,sun)))*(rose*vec3(.38,.095,.15)+leaf*vec3(.09,.24,.074));
   }
   if(!emptyRay && path>.01){
      vec2 tap=vec2(1.,.62)*BLUR*smoothstep(3.,25.,path)*2.1/SIZE;
      vec3 sum=color*3.;
      float total=3.;
      for(int i=0;i<4;i++){
         float w=1.-smoothstep(.03,.14,abs(rangeSea(at+tap)-d)/max(d,.01));
         sum+=fetchSea(at+tap)*w;
         total+=w;
         tap=vec2(-tap.y,tap.x);
      }
      color=sum/total;
      vec2 edge=c*min(1.,path*.09)*BEND*stability/SIZE;
      color.rb=mix(color.rb,vec2(fetchSea(at+edge).r,fetchSea(at-edge).b),.35);
   }
   float focus=0.;
   if(!emptyRay && bottom>0.){
      vec2 q=p.xz+lane*bottom;
      // Screen-space blockers along the refracted light ray.
      float visibility=1.;
      for(int i=1;i<=4;i++){
         float step_=float(i)*.33;
         vec3 r=p-EYE+sun*step_;
         vec2 sampleAt=projectSea(r);
         if(any(lessThan(sampleAt,PORT.xy)) || any(greaterThan(sampleAt,PORT.xy+PORT.zw))) break;
         float gap=dot(r,normalize(RAYZ))-rangeSea(sampleAt);
         visibility*=1.-.64*smoothstep(.08,.25,gap)*(1.-smoothstep(.8,2.,gap));
      }
      color*=mix(1.-.15*direct,1.,visibility);
      focus=lattice(q)*visibility*NET*direct*smoothstep(0.,.24,bottom)*exp(-bottom*.095)*(1.-smoothstep(18.,42.,dist));
      color+=focus*(.54*color+vec3(.19,.28,.21))*exp(-water[3].rgb*bottom);
   }
   if(DEBUG_WATER>.5){
      if(DEBUG_WATER<1.5) return vec3(hem,wet*.72,.16+path*.013);
      if(DEBUG_WATER<2.5) return vec3(.38,1.,.82)*focus*2.;
      if(DEBUG_WATER<3.5) return vec3(.5+offset*100.,wet);
      return vec3(path*.033,bottom*.09,through);
   }
   if(through>.5){
      vec2 q=EYE.xz+ray.xz*hit;
      vec2 ripple=flowMap(q)*.052+.022*flowMap(q*2.3);
      vec3 normal=normalize(vec3(-ripple.x,1.,-ripple.y));
      float cosine=clamp(dot(ray,normal),0.,1.);
      float k=1.-IOR*IOR*(1.-cosine*cosine);
      vec3 up=refract(ray,-normal,IOR);
      float ct=sqrt(max(0.,k));
      float rs=(IOR*cosine-ct)/max(.001,IOR*cosine+ct);
      float rp=(cosine-IOR*ct)/max(.001,cosine+IOR*ct);
      float transmit=smoothstep(-.02,.04,k)*(1.-.5*(rs*rs+rp*rp));
      vec3 sky=openSky(up,day,storm);
      vec2 shore=projectSea(ray*hit+up*14.);
      if(transmit>0. && dot(up,RAYZ)>.04 && all(greaterThan(shore,PORT.xy)) && all(lessThan(shore,PORT.xy+PORT.zw))){
         float z=rangeSea(shore);
         if((EYE+pathRay(shore)*z).y>LEVEL && (z<.995*FAR || water[8].z<.5)) sky=fetchSea(shore);
      }
      float pattern=lattice(q*.74)*NET*smoothstep(.2,2.,hit);
      float foam=smoothstep(.08,.114,length(ripple))*(.22+.35*storm);
      vec3 mirror=mix(deep,shallow,.41+.68*ripple.y+.19*pattern)*ambient;
      // Beyond the critical cone, reflect submerged objects only if the
      // reprojected depth is behind the interface.
      vec3 back=reflect(ray,normal);
      vec2 mirrorAt=projectSea(ray*hit+back*5.);
      if(dot(back,RAYZ)>.05 && all(greaterThan(mirrorAt,PORT.xy)) && all(lessThan(mirrorAt,PORT.xy+PORT.zw))){
         float z=rangeSea(mirrorAt);
         if(z<.995*FAR && z>hit*.65 && (EYE+pathRay(mirrorAt)*z).y<LEVEL)
            mirror=mix(mirror,fetchSea(mirrorAt)*vec3(.46,.79,.88),.34);
      }
      vec3 underside=mix(mirror,sky*vec3(.72,1.,1.)+.14*shallow,transmit);
      float rim=1.-smoothstep(.0,.15,abs(k));
      float backlight=pow(max(dot(ray,sun),0.),6.);
      underside+=vec3(.53,.98,.90)*(.15*pattern*direct+foam*(ambient+.45*direct*backlight)+.07*rim*direct);
      underside+=shallow*.09*backlight*direct;
      float fresnel=.022+.88*pow(1.-clamp(-dot(ray,normal),0.,1.),5.);
      vec3 reflected=reflect(ray,normal);
      vec3 surface=mix(color,openSky(reflected,day,storm),fresnel);
      // A broad glint under a tight sun reflection. Fade capillary detail
      // before it becomes subpixel and break the waterline with moving foam.
      float detail=1.-smoothstep(14.,55.,hit);
      float spec=clamp(dot(reflected,sun),0.,1.);
      float spark=pow(spec,94.)*.19+pow(spec,580.)*.63*detail;
      surface+=vec3(1.,.89,.67)*spark*direct*(1.-.75*storm);
      float edgeFoam=(1.-smoothstep(.04,.44,max(0.,bottom)))*detail;
      float lace=smoothstep(.04,.10,length(ripple)+.026*sin(4.2*q.x+2.6*q.y-t*1.7));
      float coverage=clamp(edgeFoam*(.12+.67*lace)+foam*detail*.34,0.,.78);
      surface=mix(surface,vec3(.76,.94,.96)*ambient,coverage);
      surface+=shallow*.11*direct*detail*(1.-fresnel)*exp(-.65*path);
      color=mix(surface,underside,wet);
   }
   // At a grazing angle the neighbouring half-resolution sample can
   // be completely dry. Close the distant surface into the reflected
   // sky where the half-resolution buffer has no in-scatter.
   vec3 interfaceSky=openSky(normalize(vec3(ray.x,abs(ray.y),ray.z)),day,storm);
   color=color*vis+light;
   if(wet<.5 && through>.5){
      color=mix(color,interfaceSky,(1.-smoothstep(.0,.13,abs(ray.y)))*.83);
   }
   if(wet>.5) color+=vec3(.0,.04,.055)*smoothstep(4.,14.,path)*(1.-smoothstep(22.,50.,dist))*ambient;
   if(wet>.01 && dist>.6){
      for(int i=0;i<3;i++){
         float r=1.5+float(i)*1.98;
         if(r>path) break;
         vec3 u=(EYE+ray*r)*1.45-vec3(.052,.073,-.026)*t;
         float f=seed(floor(u.xz)+floor(u.y)*23.);
         vec3 a=fract(u)-.5-.32*sin(vec3(11.,63.,32.)*f);
         color+=vec3(.34,.62,.56)*(1.-smoothstep(.006,.026,length(a)))*ambient;
      }
   }
   color+=vec3(.8,.96,1.)*lensSpark;
   float bead=hem*(.63+.27*sin(local.x*40.+CLOCK));
   vec3 excess=max(color-.84,vec3(0.));
   color=min(color,vec3(.84))+excess/(1.+excess/.16);
   return mix(color,vec3(.80,.98,.94)*ambient,bead);
}
