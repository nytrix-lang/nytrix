// The last look at the finished scene: lens, light, ink, paint, print,
// screens and colour, each a knob of effects/style.ny. The host supplies
// (see there): S(uv) the scene, D(uv) distance in metres (far when none),
// SIZE, TIME, FAR, SUN (uv, 1 when ahead) and one K_name per knob. uv runs
// down from the top left on both renderers. GLSL 1.20 and 4.50 share it.
float hash1(vec2 p){ vec3 q=fract(vec3(p.xyx)*.1031); q+=dot(q,q.yzx+33.33); return fract((q.x+q.y)*q.z); }
vec2 hash2(vec2 p){ return vec2(hash1(p),hash1(p+37.7)); }
float noise1(vec2 p){
  vec2 i=floor(p),f=fract(p); f=f*f*(3.-2.*f);
  return mix(mix(hash1(i),hash1(i+vec2(1,0)),f.x),mix(hash1(i+vec2(0,1)),hash1(i+vec2(1,1)),f.x),f.y);
}
float lum(vec3 c){ return dot(c,vec3(.2126,.7152,.0722)); }
vec3 blend(vec3 a,vec3 b,float k){ return mix(a,b,clamp(k,0.,1.)); }
vec3 toLinear(vec3 c){ return c*c; }
vec3 toScreen(vec3 c){ return sqrt(max(c,vec3(0.))); }

// ---- where to look -------------------------------------------------------
vec3 hexCell(vec2 p){
  // Centre of the hexagon that holds p (unit size), and distance to its rim.
  vec2 s=vec2(1.,1.7320508);
  vec2 a=mod(p,s)-s*.5,b=mod(p-s*.5,s)-s*.5,g=dot(a,a)<dot(b,b)?a:b;
  vec2 q=abs(g);
  return vec3(p-g,.5-max(dot(q,s*.5),q.x));
}
vec2 lensUv(vec2 uv){
  vec2 c=uv-.5; float wide=SIZE.x/SIZE.y;
  if(K_mirror>.5){
    if(K_mirror<1.5) c.x=-abs(c.x);
    else if(K_mirror<2.5) c.y=-abs(c.y);
    else {
      float n=K_mirror<3.5?6.:10.,w=6.2831853/n;
      vec2 q=vec2(c.x*wide,c.y);
      float r=length(q),a=mod(atan(q.y,q.x)+TIME*.03,w); a=abs(a-.5*w);
      c=vec2(cos(a),sin(a))*r; c.x/=wide;
    }
  }
  float r2=dot(c,c);
  // Bulge or pinch, kept inside the frame.
  if(abs(K_distort)>.001) c*=(1.+K_distort*r2)/(1.+max(K_distort,0.)*.25);
  if(K_curve>.001) c*=1.+K_curve*vec2(c.y*c.y,c.x*c.x)*.55;
  if(K_wobble>.001){
    float t=TIME*1.3;
    c+=K_wobble*.0065*vec2(sin(c.y*21.+t)+.6*sin(c.y*47.-t*1.7),cos(c.x*19.+t*1.2)+.6*cos(c.x*41.+t*.8));
  }
  uv=c+.5;
  if(K_glitch>.001){
    float beat=floor(TIME*11.),band=floor(uv.y*28.+hash1(vec2(beat,3.))*9.);
    float on=step(1.-.32*K_glitch,hash1(vec2(band,beat)))*step(.35,hash1(vec2(beat,8.1)));
    uv.x+=on*(hash1(vec2(band,beat+5.))-.5)*.16*K_glitch;
  }
  if(K_vhs>.001){
    // A tracking bar rolls up the tape; every line starts a little off.
    float y=uv.y*SIZE.y*.5,roll=fract(uv.y+TIME*.07);
    float bar=smoothstep(.0,.03,roll)*smoothstep(.10,.05,roll);
    uv.x+=K_vhs*((hash1(vec2(floor(y),floor(TIME*24.)))-.5)*.0022+bar*(noise1(vec2(y*.35,TIME*9.))-.5)*.05+.0012*sin(uv.y*9.+TIME*2.));
  }
  if(K_drops>.001){
    // Drops on the glass: each cell holds one that sits, then runs.
    vec2 sum=vec2(0.);
    for(int i=0;i<2;i++){
      float k=i==0?7.:15.;
      vec2 g=vec2(uv.x*wide,uv.y)*k; g.y-=TIME*(i==0?.22:.05); g.x+=float(i)*3.7;
      vec2 cell=floor(g),h=hash2(cell+float(i)*17.);
      if(h.x>.22+.62*K_drops) continue;
      vec2 at=.25+.5*hash2(cell+9.3); at.y+=.16*sin(TIME*(.6+h.y)+h.x*20.);
      vec2 d=fract(g)-at; d.y*=.82; float r=.09+.13*h.y,l=length(d);
      if(l<r) sum+=d/r*sqrt(max(1.-l*l/(r*r),0.))*(i==0?.055:.028);
    }
    uv-=sum*K_drops;
  }
  if(K_frost>.001){
    float edge=smoothstep(.30,.75,length(c*vec2(1.,.9))+.16*(noise1(uv*SIZE/34.)-.5));
    uv+=edge*K_frost*.018*(vec2(noise1(uv*SIZE/5.),noise1(uv*SIZE/5.+91.))-.5);
  }
  if(K_ripple>.001){
    vec2 q=(uv-.5)*vec2(wide,1.); float r=length(q),front=fract(TIME*.38)*1.5,d=r-front;
    uv-=q/max(r,.001)*sin(clamp(d*26.,-6.2831,6.2831))*exp(-abs(d)*13.)*K_ripple*.045*(1.-front/1.5);
  }
  if(K_blocks>.001){
    vec2 b=floor(uv*SIZE/24.); float beat=floor(TIME*5.),big=noise1(b*.23+beat*3.1);
    if(big>.86-.34*K_blocks) uv+=(hash2(vec2(floor(big*31.),beat))-.5)*vec2(.12,.05)*K_blocks;
  }
  return uv;
}
// Shards of a pane: each looks a little aside. z is the crack.
vec3 shardUv(vec2 uv){
  vec2 p=uv*vec2(SIZE.x/SIZE.y,1.)*4.5+3.; vec2 c=floor(p); float a=9.,b=9.; vec2 id=c;
  for(int j=-1;j<=1;j++) for(int i=-1;i<=1;i++){ vec2 o=c+vec2(i,j),q=o+hash2(o)*.9; float d=length(q-p); if(d<a){b=a;a=d;id=o;} else b=min(b,d); }
  vec2 h=hash2(id+5.1)-.5; return vec3(uv+h*.085*K_shatter,smoothstep(.0,.035,b-a));
}
// The picture as cells: rgb is unused, xy the cell's centre, z the rim mask.
vec3 cellUv(vec2 uv){
  float n=K_pixel;
  vec2 p=uv*SIZE/n;
  if(K_cell<.5) return vec3((floor(p)+.5)*n/SIZE,1.);
  if(K_cell<1.5){ vec3 h=hexCell(p); return vec3(h.xy*n/SIZE,smoothstep(0.,1.4/n,h.z)); }
  if(K_cell<2.5){ vec2 c=floor(p)+.5; return vec3(c*n/SIZE,smoothstep(.5,.5-1.5/n,length(p-c))); }
  if(K_cell>3.5){ vec2 c=floor(p)+.5; return vec3(c*n/SIZE,1.); }
  // Triangles: each square splits along alternating diagonals.
  vec2 i=floor(p),f=p-i; bool odd=mod(i.x+i.y,2.)>.5; if(odd) f.x=1.-f.x;
  vec2 g=f.x+f.y<1.?vec2(.3):vec2(.7); if(odd) g.x=1.-g.x;
  return vec3((i+g)*n/SIZE,1.);
}

// ---- what is there -------------------------------------------------------
vec3 around(vec2 uv,float r){
  // Twelve taps on a disc of r pixels.
  vec3 sum=S(uv);
  for(int i=0;i<12;i++){ float a=float(i)*2.39996,k=r*sqrt((float(i)+.5)/12.); sum+=S(uv+vec2(cos(a),sin(a))*k/SIZE); }
  return sum/13.;
}
vec3 painted(vec2 uv,float r){
  // Kuwahara over eight sectors: the calmest neighbourhood wins, softly.
  vec3 total=vec3(0.); float weight=0.;
  for(int s=0;s<8;s++){
    float base=float(s)*.7853982; vec3 m=vec3(0.),q=vec3(0.);
    for(int i=0;i<6;i++){
      float a=base+(float(i-3*(i/3))-1.)*.26,k=r*(i<3?.42:1.);
      vec3 c=S(uv+vec2(cos(a),sin(a))*k/SIZE); m+=c; q+=c*c;
    }
    m/=6.; q=abs(q/6.-m*m);
    float w=1./(1.+pow(2200.*(q.r+q.g+q.b),4.)); w=max(w,1e-7);
    total+=m*w; weight+=w;
  }
  return total/weight;
}
vec3 swirled(vec2 uv){
  // Average along the direction in which the picture changes least.
  vec3 sum=S(uv); float n=1.;
  for(int side=0;side<2;side++){
    vec2 p=uv; float s=side==0?1.:-1.; vec2 last=vec2(0.);
    for(int i=0;i<7;i++){
      vec2 t=3./SIZE;
      vec2 g=vec2(lum(S(p+vec2(t.x,0.)))-lum(S(p-vec2(t.x,0.))),lum(S(p+vec2(0.,t.y)))-lum(S(p-vec2(0.,t.y))));
      float turn_=6.2831853*noise1(p*SIZE/95.+TIME*.03);
      vec2 dir=normalize(vec2(-g.y,g.x)*14.+vec2(cos(turn_),sin(turn_))*.30);
      if(i==0) dir*=s; else if(dot(dir,last)<0.) dir=-dir;
      last=dir; p+=dir*2.6/SIZE; sum+=S(p); n+=1.;
    }
  }
  vec3 c=sum/n; float bristle=noise1(uv*SIZE*.55+lum(c)*30.)-.5;
  return clamp(c*(1.+.22*bristle),0.,1.);
}
float inkAt(vec2 uv,float w){
  vec2 t=w/SIZE; float edge=0.;
  if(K_inkfrom>.5){
    // Reciprocal distance is flat across any flat face, so only real rims
    // and folds bend it, however steep the view.
    float c=1./D(uv);
    float a=1./D(uv+vec2(t.x,0.))+1./D(uv-vec2(t.x,0.))-2.*c,b=1./D(uv+vec2(0.,t.y))+1./D(uv-vec2(0.,t.y))-2.*c;
    edge=smoothstep(.012,.05,max(abs(a),abs(b))/max(c,1e-5));
  }
  if(K_inkfrom<.5 || K_inkfrom>1.5){
    float a=lum(S(uv+vec2(-t.x,-t.y))),b=lum(S(uv+vec2(t.x,-t.y))),c=lum(S(uv+vec2(-t.x,t.y))),d=lum(S(uv+t));
    float g=length(vec2(a+c-b-d,a+b-c-d));
    edge=max(edge,smoothstep(.16,.42,g/(.35+.5*(a+b+c+d)*.5))*(K_inkfrom>1.5?.8:1.));
  }
  return edge;
}

// ---- the world behind the picture ------------------------------------------
vec3 placeAt(vec2 uv,float d){ return EYE+((uv.x*2.-1.)*RAYX+(1.-uv.y*2.)*RAYY+RAYZ)*d; }
vec3 facingAt(vec2 uv,float d){
  // The nearer neighbour on each side keeps normals clean across rims.
  vec2 t=1./SIZE; vec3 p=placeAt(uv,d);
  float r=D(uv+vec2(t.x,0.)),l=D(uv-vec2(t.x,0.)),b=D(uv+vec2(0.,t.y)),u=D(uv-vec2(0.,t.y));
  vec3 x=abs(r-d)<abs(l-d)?placeAt(uv+vec2(t.x,0.),r)-p:p-placeAt(uv-vec2(t.x,0.),l);
  vec3 y=abs(b-d)<abs(u-d)?placeAt(uv+vec2(0.,t.y),b)-p:p-placeAt(uv-vec2(0.,t.y),u);
  vec3 n=cross(y,x); return n/max(length(n),1e-12);
}
vec3 onScreen(vec3 p){
  // xy: where a point stands in the picture, z: its distance.
  vec3 v=p-EYE; float d=dot(v,RAYZ)/dot(RAYZ,RAYZ);
  return vec3(.5+.5*dot(v,RAYX)/dot(RAYX,RAYX)/d,.5-.5*dot(v,RAYY)/dot(RAYY,RAYY)/d,d);
}
vec3 mirrored(vec3 p,vec3 dir,vec3 miss,float shift){
  float t=.25+.25*shift;
  for(int i=0;i<18;i++){
    vec3 q=onScreen(p+dir*t);
    if(q.z<.05 || q.x<0. || q.x>1. || q.y<0. || q.y>1.) break;
    float d=D(q.xy);
    if(d<q.z && q.z-d<.35+t*.22){ vec2 e=smoothstep(vec2(0.),vec2(.12),min(q.xy,1.-q.xy)); return mix(miss,S(q.xy),e.x*e.y); }
    t*=1.34;
  }
  return miss;
}
float netAt(vec2 p){
  float a=1.; for(int i=0;i<2;i++){ float k=float(i); vec2 q=p*(1.+.6*k)+vec2(TIME*.21,-TIME*.17)*(1.-2.*k); q+=.6*vec2(sin(q.y*1.7+TIME*.7),cos(q.x*1.5-TIME*.6)); a=min(a,abs(sin(q.x)*cos(q.y)+.35*sin(q.x*1.7+q.y*1.3))); }
  return pow(1.-clamp(a,0.,1.),7.);
}
vec3 weathered(vec3 c,vec2 uv){
  float d=D(uv); bool sky=d>=FAR*.9; vec3 ray=(uv.x*2.-1.)*RAYX+(1.-uv.y*2.)*RAYY+RAYZ,p=EYE+ray*d; float far_=length(ray);
  vec3 look=ray/far_;
  if(!sky){
    vec3 n=facingAt(uv,d); if(dot(n,look)>0.) n=-n;
    float px=d*length(RAYY)*2./SIZE.y,calm=1.-smoothstep(.12,.9,px);
    if(K_gooch>.001){ float k=.5+.5*dot(n,SUNDIR); vec3 g=mix(vec3(.20,.28,.62)+c*.22,vec3(.96,.80,.46)*.86+c*.20,k); g+=pow(max(dot(reflect(look,n),SUNDIR),0.),24.)*.4; c=mix(c,g,K_gooch); }
    if(K_wet>.001){
      float flat_=smoothstep(.93,.99,n.y),pool=smoothstep(.62-.38*K_wet,.74-.30*K_wet,noise1(p.xz*.21)*.65+noise1(p.xz*.83+7.)*.35);
      float k=flat_*K_wet*step(d,140.);
      if(k>.001){
        vec3 up=normalize(vec3((noise1(p.xz*3.+TIME*.8)-.5)*.03,1.,(noise1(p.xz*3.+40.-TIME*.7)-.5)*.03));
        vec3 r=reflect(look,up); vec3 back=mirrored(p+vec3(0.,.02,0.),r,mix(vec3(.62,.72,.82),vec3(.36,.52,.74),clamp(r.y*1.6,0.,1.)),hash1(gl_FragCoord.xy));
        float f=.10+.90*pow(1.-clamp(-look.y,0.,1.),3.5);
        c=mix(c,mix(c*.62,mix(c*.42,back,f),pool),k);
      }
    }
    if(K_snow>.001){
      float lie=n.y+.22*(noise1(p.xz*1.3)*.6+noise1(p.xz*5.1)*.4*calm-.5),k=smoothstep(1.02-.62*K_snow,1.12-.62*K_snow,lie+.18);
      float glint=step(.994,hash1(floor(p.xz*26.)))*calm*step(d,18.);
      vec3 white=mix(vec3(.60,.70,.88),vec3(.97,.98,1.),clamp(lum(c)*1.35+.12,0.,1.)); c=mix(c,white+glint*.2,k*min(1.,K_snow*1.6));
    }
    if(K_cloudy>.001){ vec2 q=(p.xz-SUNDIR.xz*p.y/max(SUNDIR.y,.25))*.011+TIME*vec2(.012,.007); float s=noise1(q)*.55+noise1(q*2.3+9.)*.3+noise1(q*5.1)*.15; c*=1.-K_cloudy*.55*smoothstep(.42,.66,s); }
    if(K_caustic>.001) c+=c*netAt(p.xz*.9+p.y*.45)*(.35+.65*max(n.y,0.))*K_caustic*1.7*calm;
    if(K_rim>.001){ float k=pow(1.-clamp(-dot(n,look),0.,1.),3.); float gap=0.; for(int i=0;i<4;i++){ float a=float(i)*1.5708+.785; gap+=step(d*1.18+.5,D(uv+vec2(cos(a),sin(a))*3.2/SIZE)); } c+=vec3(1.,.93,.80)*K_rim*(.55*min(gap*.5,1.)+.25*k*min(gap,1.)); }
    if(K_scanner>.001){
      float r=length(p-EYE),ring=.12+.42*exp(-r*.012);
      vec2 g=abs(fract(p.xz+.5)-.5)/max(px*1.3,.015); float net=(1.-min(min(g.x,g.y),1.))*calm*max(n.y,0.),lay=1.-min(abs(fract(p.y+.5)-.5)/max(px*1.3,.015),1.);
      c+=vec3(.12,.85,1.)*ring*K_scanner*(.38+.9*max(net,lay*calm*(1.-n.y)));
    }
  }
  if(K_mist>.001){
    // Thickness of the layer the ray passes, with a drifting top.
    float top=EYE.y+K_misttop,run=min(d*far_,900.),a=EYE.y,b=EYE.y+look.y*run;
    if(!sky){ top+=1.6*(noise1(p.xz*.06+TIME*.05)-.5)+.8*(noise1(p.xz*.19-TIME*.07)-.5); }
    float lo=min(a,b),hi=max(a,b),in_=hi-lo<.01?step(a,top):clamp((top-lo)/(hi-lo),0.,1.);
    float deep=1.+.10*max(top-max(lo,top-14.),0.);
    float k=1.-exp(-run*in_*deep*.016*K_mist*(1.+1.5*K_mist)); vec3 tone=mix(vec3(.74,.80,.87),vec3(1.,.90,.74),.6*pow(max(dot(look,SUNDIR),0.),4.));
    c=mix(c,tone,clamp(k,0.,.97));
  }
  if(K_rainbow>.001 && SUNDIR.y>0. && SUNDIR.y<.75){
    float deg=degrees(acos(clamp(dot(look,-SUNDIR),-1.,1.))),t=(deg-40.2)/2.4,u=(53.6-deg)/3.4;
    vec3 bow=clamp(vec3(1.5-abs(4.*t-3.4),1.5-abs(4.*t-2.),1.5-abs(4.*t-.7)),0.,1.)*step(-.3,t)*step(t,1.3);
    bow+=.35*clamp(vec3(1.5-abs(4.*u-3.4),1.5-abs(4.*u-2.),1.5-abs(4.*u-.7)),0.,1.)*step(-.3,u)*step(u,1.3);
    c+=bow*.30*K_rainbow*smoothstep(12.,120.,d*far_)*smoothstep(-.12,.05,look.y+.08);
  }
  return c;
}

// ---- light ---------------------------------------------------------------
vec3 bright(vec2 uv){ vec3 c=S(uv); float l=max(c.r,max(c.g,c.b)); return c*smoothstep(K_knee,min(K_knee+.25,1.05),l); }
vec3 lights(vec2 uv){
  vec3 add=vec3(0.);
  float spin=6.2831853*hash1(gl_FragCoord.xy);
  if(K_glow>.001){
    vec3 g=vec3(0.); float w=0.;
    for(int i=0;i<24;i++){
      float k=(float(i)+.5)/24.,a=float(i)*2.39996+spin,f=1.-.85*k;
      g+=bright(uv+vec2(cos(a),sin(a))*k*SIZE.y*.075/SIZE)*f; w+=f;
    }
    add+=g/w*K_glow*1.7;
  }
  if(K_streak>.001){
    vec3 g=vec3(0.); float shift=hash1(gl_FragCoord.xy);
    for(int i=0;i<18;i++){ float k=(float(i)-9.+shift)/9.; g+=bright(uv+vec2(k*.24,0.))*exp(-4.*abs(k)); }
    add+=g*vec3(.35,.62,1.)*K_streak*.42;
  }
  if(K_star>.001){
    vec3 g=vec3(0.); float shift=hash1(gl_FragCoord.xy+9.);
    for(int i=0;i<20;i++){ float k=(float(i-10*(i/10))+shift)/10.*(mod(float(i),2.)<.5?1.:-1.); vec2 q=(i<10?vec2(.707,.707):vec2(.707,-.707))*k*.11*SIZE.y/SIZE; g+=bright(uv+q)*exp(-3.6*abs(k)); }
    add+=g*K_star*.36;
  }
  if(K_dirt>.001){
    vec3 g=vec3(0.); for(int i=0;i<10;i++){ float a=float(i)*2.39996+spin,k=sqrt((float(i)+.5)/10.); g+=bright(uv+vec2(cos(a),sin(a))*k*.22); }
    vec2 q=uv*vec2(SIZE.x/SIZE.y,1.); float s=0.;
    for(int i=0;i<3;i++){ float n=4.+5.*float(i); vec2 z=floor(q*n),h=hash2(z+float(i)*13.); s+=smoothstep(.42*h.x+.05,.30*h.x,length(fract(q*n)-.3-.4*h.yx))*.32*step(.35,h.y); }
    s+=.6*smoothstep(.52,.85,noise1(q*vec2(3.,9.)+4.)); add+=g/10.*s*K_dirt*1.5;
  }
  if(K_flare>.001 && SUN.z>.5){
    // Ghosts on the line through the centre, as long as the sun shows.
    float seen=0.;
    for(int i=0;i<8;i++){ float a=float(i)*.7854; vec2 q=SUN.xy+vec2(cos(a),sin(a))*vec2(SIZE.y/SIZE.x,1.)*.012; seen+=step(FAR*.9,D(q))*step(0.,min(min(q.x,q.y),min(1.-q.x,1.-q.y))); }
    // A sun behind solid cloud throws no star and no ghosts.
    seen*=smoothstep(.86,.99,lum(S(SUN.xy)))/8.;
    if(seen>.001){
      vec2 wide=vec2(SIZE.x/SIZE.y,1.),p=(uv-.5)*wide,s=(SUN.xy-.5)*wide; vec3 f=vec3(0.);
      for(int i=0;i<6;i++){
        float k=float(i),at=-.35-.32*k+.9*step(4.5,k),r=.035+.05*fract(k*.618+.3);
        float d=length(p-s*at)/r,ring=smoothstep(1.,.82,d)*(.25+.75*smoothstep(.2,1.,d));
        f+=ring*(.5+.5*cos(vec3(0.,2.1,4.2)+k*1.9))*.11;
      }
      float ds=length(p-s),an=atan(p.y-s.y,p.x-s.x);
      f+=vec3(1.,.86,.62)*(.035/(ds+.03)*(.65+.35*sin(an*8.)*sin(an*5.+1.))+exp(-abs(p.y-s.y)*85.)*exp(-ds*2.2)*.35)*smoothstep(1.3,.0,ds);
      f+=vec3(.35,.55,1.)*exp(-pow((ds-.42)*7.,2.))*.012;
      add+=f*seen*K_flare;
    }
  }
  if(K_shafts>.001 && SUN.z>.5){
    vec2 to=(SUN.xy-uv); float len=length(to*vec2(SIZE.x/SIZE.y,1.)),g=0.,shift=hash1(gl_FragCoord.xy+3.);
    for(int i=0;i<20;i++){
      vec2 q=uv+to*((float(i)+shift)/20.)*min(1.,.9/max(len,.001));
      if(q.x<0.||q.y<0.||q.x>1.||q.y>1.) continue;
      if(D(q)>FAR*.9) g+=(.25+.75*smoothstep(.10,1.,lum(S(q))))*(1.-float(i)/26.);
    }
    add+=vec3(1.,.87,.66)*pow(g/20.,1.35)*exp(-len*2.1)*K_shafts*(D(uv)>FAR*.9 ? .18 : .62);
  }
  return add;
}

// ---- how it is drawn -----------------------------------------------------
float line(float x,float w){ return smoothstep(w,w*.35,abs(fract(x)-.5)*2.); }
vec3 hatched(vec3 c,vec2 p){
  // Four directions of pen strokes, one more for each darker step.
  float l=lum(c),q=1./(5.5*K_hatchsize),ink=0.;
  p+=1.3*vec2(noise1(p*.09),noise1(p*.09+50.));
  ink=max(ink,line((p.x+p.y)*q,.55)*smoothstep(.72,.52,l));
  ink=max(ink,line((p.x-p.y)*q,.55)*smoothstep(.50,.34,l));
  ink=max(ink,line((p.x*.35+p.y)*q*1.3,.6)*smoothstep(.32,.20,l));
  ink=max(ink,line((p.x+p.y*.3)*q*1.5,.7)*smoothstep(.18,.08,l));
  return mix(vec3(.955,.94,.90),vec3(.10,.10,.13),ink*(.75+.25*noise1(p*.6)));
}
float dots(vec2 p,float a,float v){
  float n=K_dotsize; p=mat2(cos(a),-sin(a),sin(a),cos(a))*p/n;
  float r=sqrt(clamp(v,0.,1.))*.74; return smoothstep(r+.7/n,r-.7/n,length(fract(p)-.5));
}
vec3 printed(vec3 c,vec2 p){
  if(K_dotink<.5) return mix(vec3(.965,.95,.91),vec3(.09,.09,.11),dots(p,.785,1.-lum(c)));
  float k=1.-max(c.r,max(c.g,c.b)); vec3 cmy=(1.-c-k)/max(1.-k,.001);
  vec3 o=vec3(.985,.975,.95);
  o*=mix(vec3(1.),vec3(.02,.66,.92),dots(p,.262,cmy.x));
  o*=mix(vec3(1.),vec3(.92,.08,.52),dots(p,1.309,cmy.y));
  o*=mix(vec3(1.),vec3(1.,.90,.05),dots(p,0.,cmy.z));
  return o*mix(1.,.10,dots(p,.785,k));
}
float glyph(float l,vec2 q){
  // Ten 4x5 letters by ink: space . : - + o x % # @
  float n=0.; l*=9.99;
  if(l>=1.) n=131072.; if(l>=2.) n=8224.; if(l>=3.) n=1792.; if(l>=4.) n=10016.; if(l>=5.) n=26976.;
  if(l>=6.) n=616041.; if(l>=7.) n=894555.; if(l>=8.) n=456438.; if(l>=9.) n=1023967.;
  vec2 g=floor(q*vec2(5.,7.))-vec2(0.,1.);
  if(g.x<0.||g.x>3.||g.y<0.||g.y>4.) return 0.;
  return mod(floor(n/exp2(g.x+4.*g.y)),2.);
}
float bayer(vec2 p){
  p=floor(p); float v=0.,w=.25; 
  for(int i=0;i<3;i++){ vec2 q=mod(floor(p/exp2(float(i))),2.); v+=w*(q.x<.5?(q.y<.5?0.:3.):(q.y<.5?2.:1.)); w*=.25; }
  return v+.0078;
}

// ---- colour --------------------------------------------------------------
vec3 ramp(float t,vec3 a,vec3 b,vec3 c,vec3 d){ t=clamp(t,0.,1.)*3.; return t<1.?mix(a,b,t):t<2.?mix(b,c,t-1.):mix(c,d,t-2.); }
vec3 nearest4(vec3 c,vec3 a,vec3 b,vec3 d,vec3 e){
  vec3 o=a; float m=dot(c-a,c-a),q=dot(c-b,c-b); if(q<m){o=b;m=q;} q=dot(c-d,c-d); if(q<m){o=d;m=q;} q=dot(c-e,c-e); if(q<m) o=e; return o;
}
vec3 palette(vec3 c,vec2 p){
  float l=lum(c),n=K_palette;
  if(n<1.5) return vec3(pow(l,1.15));                                                                 // noir
  if(n<2.5) return ramp(l,vec3(.10,.05,.02),vec3(.42,.26,.14),vec3(.80,.64,.42),vec3(1.,.95,.82));      // sepia
  if(n<3.5){ float q=floor(clamp(l*1.15+(bayer(p/max(K_pixel,1.))-.5)*.22,0.,.999)*4.); return q<.5?vec3(.06,.22,.06):q<1.5?vec3(.19,.38,.19):q<2.5?vec3(.55,.67,.06):vec3(.61,.74,.06); } // pocket console
  if(n<4.5){ vec3 r=ramp(l*1.2,vec3(.02,.0,.14),vec3(.52,.02,.55),vec3(.97,.36,.10),vec3(1.,.95,.45)); return r; } // thermal
  if(n<5.5) return vec3(.10,1.,.28)*(pow(l,.72)*1.15+.02);                                             // night vision
  if(n<6.5) return ramp(l,vec3(.03,.12,.34),vec3(.06,.24,.56),vec3(.36,.60,.88),vec3(.94,.98,1.));      // blueprint
  if(n<7.5) return nearest4(c+(bayer(p/max(K_pixel,1.))-.5)*.4,vec3(0.),vec3(.33,1.,1.),vec3(1.,.33,1.),vec3(1.)); // cyan and magenta
  if(n<8.5) return ramp(l,vec3(.10,.02,.24),vec3(.62,.10,.42),vec3(1.,.46,.24),vec3(1.,.93,.66));       // sunset
  if(n<9.5) return ramp(l,vec3(.01,.05,.13),vec3(.09,.32,.50),vec3(.50,.80,.90),vec3(1.));              // ice
  if(n<10.5) return ramp(l,vec3(.05,.01,.16),vec3(.36,.10,.62),vec3(.95,.34,.76),vec3(.42,.98,.98));    // synthwave
  if(n<11.5) return ramp(l,vec3(.02,.05,.01),vec3(.13,.32,.03),vec3(.55,.86,.10),vec3(.96,1.,.62));     // toxic
  return ramp(l,vec3(.09,.05,.06),vec3(.42,.07,.09),vec3(.93,.90,.82),vec3(1.,.99,.95));                // red ink
}
vec3 kept(vec3 c){
  // One hue stays, the rest turns grey.
  float hi=max(c.r,max(c.g,c.b)),lo=min(c.r,min(c.g,c.b)),w=max(hi-lo,1e-4);
  float h=hi==c.r?mod((c.g-c.b)/w,6.):hi==c.g?(c.b-c.r)/w+2.:(c.r-c.g)/w+4.;
  float at=K_keep<1.5?0.:K_keep<2.5?.45:K_keep<3.5?.95:K_keep<4.5?2.:K_keep<5.5?3.55:4.7,d=abs(h-at); d=min(d,6.-d);
  float k=smoothstep(K_keep>3.5?.85:.42,K_keep>3.5?.55:.22,d)*smoothstep(.10,.24,w/max(hi,.05)); return mix(vec3(lum(c)),c*1.08,k);
}
vec3 turn(vec3 c,float a){
  const vec3 k=vec3(.57735); float s=sin(a),o=cos(a); return c*o+cross(k,c)*s+k*dot(k,c)*(1.-o);
}
vec3 graded(vec3 c){
  c=pow(max(c,vec3(0.)),vec3(1./max(K_gamma,.05)));
  if(abs(K_temp)+abs(K_tint)>.001) c*=vec3(1.+.20*K_temp+.05*K_tint,1.-.11*K_tint,1.-.22*K_temp+.05*K_tint);
  float l=lum(c);
  if(abs(K_lows)>.001) c+=K_lows*.30*(1.-smoothstep(0.,.55,l))*(.12+c);
  if(abs(K_highs)>.001) c+=K_highs*.28*smoothstep(.45,1.,l)*(K_highs>0.?1.15-c:c);
  c=(c-.5)*K_contrast+.5;
  if(abs(K_hue)>.001) c=turn(c,K_hue*.0174533);
  l=lum(c); c=l+(c-l)*K_saturation;
  if(abs(K_vibrance)>.001){ float hi=max(c.r,max(c.g,c.b)),lo=min(c.r,min(c.g,c.b)); c=l+(c-l)*(1.+K_vibrance*(1.-clamp(hi-lo,0.,1.))); }
  l=clamp(lum(c),0.,1.);
  if(abs(K_split)>.001) c+=K_split*(mix(vec3(-.06,.02,.09),vec3(.10,.03,-.09),smoothstep(.15,.75,l)));
  if(K_bleach>.001){ vec3 b=l<.5?2.*c*l:1.-2.*(1.-c)*(1.-l); c=mix(c,mix(vec3(l),b,.65),K_bleach); }
  if(K_fade>.001) c=mix(c,c*.80+vec3(.115,.105,.125),K_fade);
  if(K_invert>.001) c=mix(c,1.-c,K_invert);
  return clamp(c,0.,1.);
}

vec3 styled(vec2 at){
  vec2 px=at*SIZE,uv=lensUv(at); float rim=1.;
  bool tiles=K_pixel>1.5; float crack=1.;
  if(K_shatter>.001){ vec3 k=shardUv(uv); uv=k.xy; crack=k.z; }
  if(tiles){ vec3 k=cellUv(uv); uv=k.xy; rim=k.z; }
  float letters=K_ascii;
  vec2 cell=vec2(K_letter,K_letter*1.4),inside=vec2(0.);
  if(letters>.001){ vec2 q=uv*SIZE/cell; inside=fract(q); if(letters>.6) uv=(floor(q)+.5)*cell/SIZE; }
  float off=step(uv.x,0.)+step(1.,uv.x)+step(uv.y,0.)+step(1.,uv.y);
  uv=clamp(uv,.5/SIZE,1.-.5/SIZE);
  vec2 out_=at-.5;
  vec3 c;
  // One base picture: paint, blur, or the scene with its colours apart.
  if(K_paint>.001) c=mix(S(uv),painted(uv,K_brush),K_paint);
  else if(K_swirl<.999) {
    vec2 split=out_*K_chroma*.022+vec2(K_vhs*.0016+K_glitch*.004*step(.7,hash1(vec2(floor(TIME*9.),2.))),0.);
    c=dot(split,split)>1e-9?vec3(S(uv+split).r,S(uv).g,S(uv-split).b):S(uv);
  }
  if(K_swirl>.001){ vec3 w=swirled(uv); c=K_paint>.001?mix(c,w,K_swirl*.6):K_swirl<.999?mix(c,w,K_swirl):w; }
  if(K_tilt>.001){
    float d=abs(at.y-K_tiltpos),r=smoothstep(.06,.5,d)*K_tilt*SIZE.y*.016;
    if(r>.4) c=mix(c,around(uv,r),smoothstep(.4,1.5,r));
  }
  if(K_zoom>.001){
    vec3 z=c; float shift=hash1(px); for(int i=1;i<12;i++) z+=S(uv-out_*K_zoom*.16*(float(i)-shift)/12.); c=z/12.;
  }
  if(K_soft>.001){ vec3 b=around(uv,SIZE.y*.011); c=mix(c,1.-(1.-c)*(1.-b*.62),K_soft); }
  if(K_sharpen>.001){
    vec2 t=1./SIZE; vec3 a=S(uv+vec2(t.x,0.)),b=S(uv-vec2(t.x,0.)),d=S(uv+vec2(0.,t.y)),e=S(uv-vec2(0.,t.y));
    vec3 lo=min(c,min(min(a,b),min(d,e))),hi=max(c,max(max(a,b),max(d,e)));
    c=clamp(c+(c-.25*(a+b+d+e))*K_sharpen*1.6,lo-.04*K_sharpen,hi+.04*K_sharpen);
  }
  if(K_gooch+K_wet+K_snow+K_cloudy+K_caustic+K_rim+K_scanner+K_mist+K_rainbow>.001) c=clamp(weathered(c,uv),0.,1.);
  if(K_haze>.001){
    float d=D(uv),k=(1.-exp(-d*.022*K_haze*K_haze*4.))*step(d,FAR*.9)*min(1.,K_haze*1.6);
    vec3 tone=K_hazetone<.5?vec3(.72,.80,.88):K_hazetone<1.5?vec3(.95,.66,.42):K_hazetone<2.5?vec3(.42,.30,.58):K_hazetone<3.5?vec3(.20,.36,.30):K_hazetone<4.5?vec3(.03,.04,.06):vec3(.02,.24,.38);
    c=mix(c,tone,k);
  }
  if(K_glow+K_streak+K_star+K_dirt+K_flare+K_shafts>.001) c=toScreen(toLinear(c)+toLinear(max(lights(uv),vec3(0.))));
  float l=lum(c);
  if(K_toon>.001){
    // Few steps of light with a soft riser, the hue kept.
    float n=K_steps,v=pow(max(l,1e-4),.8)*n,s=(floor(v)+smoothstep(.40,.60,fract(v)))/n;
    c=blend(c,c*pow(max(s,.05),1.25)/max(l,.02)*mix(1.,1.06,s),K_toon);
  }
  if(K_poster>.001){ float n=max(K_levels-1.,1.); float v=max(c.r,max(c.g,c.b)),q=v*n+.5; c=mix(c,c/max(v,.004)*min((floor(q)+smoothstep(.46,.54,fract(q)))/n,1.),K_poster); }
  if(K_dither>.001){ float n=max(K_levels-1.,1.); c=mix(c,floor(c*n+bayer(px/max(K_pixel,1.)))/n,K_dither); }
  if(K_emboss>.001){ vec2 t=1.2/SIZE; float e=lum(S(uv-t))-lum(S(uv+t)); c=mix(c,vec3(.52+e*2.4),K_emboss); }
  if(K_sketch>.001){
    // Graphite: how much darker than its surroundings, on toothed paper.
    float a=lum(around(uv,5.)),k=clamp(l/max(a,.02),0.,1.); k=pow(k,3.2);
    float tooth=.80+.34*noise1(px*.75)*noise1(px*.21+7.);
    c=mix(c,vec3(.97,.96,.93)*clamp(k*tooth+.10+l*.20,0.,1.),K_sketch);
  }
  if(K_stipple>.001){ vec2 g=px/2.6,i=floor(g),h=hash2(i); float v=1.-pow(clamp(l,0.,1.),.8),r=.62*smoothstep(h.x*.92,h.x*.92+.35,v); c=mix(c,mix(vec3(.965,.95,.91),vec3(.08,.08,.11),smoothstep(r+.2,r-.2,length(g-i-.5-(h-.5)*.35))*step(.02,r)),K_stipple); }
  if(K_hatch>.001) c=mix(c,hatched(c,px),K_hatch);
  if(K_dots>.001) c=mix(c,printed(c,px),K_dots);
  if(K_ink+K_neon>.001){
    float e=inkAt(uv,K_inkwidth);
    vec3 pen=K_inktone<.5?vec3(.025,.025,.04):K_inktone<1.5?vec3(.22,.11,.05):K_inktone<2.5?vec3(.97):vec3(.10,.16,.45);
    c=mix(c,pen,e*K_ink);
    if(K_neon>.001){ vec3 hue=.55+.45*cos(vec3(0.,2.1,4.2)+uv.x*5.+uv.y*3.+TIME*.7); c=mix(c,c*.10+hue*e*1.25,K_neon); }
  }
  if(tiles){
    vec2 q=fract(lensUv(at)*SIZE/K_pixel);
    if(K_cell>4.5){
      // A stud on every brick, lit from the top left.
      vec2 s=q-.5; float r=length(s),lit=dot(s/max(r,.01),vec2(-.707,-.707)); c*=1.+.45*lit*smoothstep(.10,.03,abs(r-.29))+.05*step(r,.29);
      vec2 e=min(q,1.-q); c*=mix(.62,1.,smoothstep(0.,.07,min(e.x,e.y)));
    } else if(K_cell>3.5){
      // Two threads cross in every hole of the cloth.
      float a=abs(q.x-q.y),b=abs(q.x+q.y-1.),x=smoothstep(.34,.18,min(a,b)),over=b<a?1.:.80;
      c=mix(vec3(.90,.87,.80)*(.82+.18*step(.12,min(min(q.x,q.y),min(1.-q.x,1.-q.y)))),c*over*(.86+.3*noise1(px*.9)),x);
    } else c*=mix(1.,rim,K_cell>1.5&&K_cell<2.5?1.:.45);
  }
  if(letters>.001){
    float g=glyph(clamp(lum(c)*1.12,0.,1.),inside);
    c=mix(c,mix(vec3(.015,.02,.02),c/max(max(c.r,max(c.g,c.b)),.12),g),letters);
  }
  if(K_holo>.001){
    float e=inkAt(uv,1.),band=.5+.5*sin(px.y*1.5),roll=smoothstep(.0,.12,fract(at.y*.8-TIME*.13))*smoothstep(.30,.12,fract(at.y*.8-TIME*.13));
    vec3 h=vec3(.10,.70,1.)*(lum(c)*.95+.05)*(.72+.28*band)+vec3(.25,.85,1.)*(e*.55+roll*.10); h*=.94+.06*sin(TIME*31.); c=mix(c,h,K_holo);
  }
  if(K_speed>.001){
    vec2 q=out_*vec2(SIZE.x/SIZE.y,1.); float a=atan(q.y,q.x)*46.,i=floor(a),h=hash1(vec2(i,floor(TIME*12.))),r=length(q);
    float w=smoothstep(.34+.35*h,.95,r)*step(.45,h); c=mix(c,vec3(.03),smoothstep(w,w*.6,abs(fract(a)-.5)*1.6)*step(.001,w)*K_speed);
  }
  if(K_keep>.5) c=kept(c);
  c=graded(c);
  if(K_palette>.5) c=mix(c,palette(c,px),K_tone);
  if(K_paper>.001){ float f=noise1(px*.9)*.5+noise1(px*vec2(.12,.5))*.3+noise1(px*vec2(.5,.10)+40.)*.3; c=mix(c,clamp(c*(.80+.36*f)+.03,0.,1.),K_paper); }
  if(K_scan>.001) c*=1.-K_scan*.42*(.5+.5*cos(px.y*6.2831853/max(3.,SIZE.y/360.)));
  if(K_mask>.001){
    float q=mod(px.x/max(1.,SIZE.y/1080.),3.); vec3 m=vec3(q<1.?1.:.55,q>=1.&&q<2.?1.:.55,q>=2.?1.:.55);
    c*=mix(vec3(1.),m*1.32,K_mask);
  }
  if(K_vhs>.001){ c=mix(c,vec3(lum(c))*.10+c*.92+vec3(.03,.01,.04),K_vhs*.7); c+=K_vhs*.10*(hash1(floor(px*vec2(.4,1.))+floor(TIME*30.)*7.)-.5); }
  if(K_scratch>.001){
    float beat=floor(TIME*16.); vec2 q=at*vec2(SIZE.x/SIZE.y,1.); float s=0.;
    for(int i=0;i<3;i++){ float k=float(i),x=hash1(vec2(floor(TIME*(1.3+k)),k*7.)),on=step(.45,hash1(vec2(beat,k+2.))); s+=on*smoothstep(1.4,.2,abs(at.x-x-.002*sin(at.y*9.+k))*SIZE.x)*(.4+.6*noise1(vec2(at.y*40.,beat+k))); }
    vec2 z=floor(q*9.),h=hash2(z+beat*1.7); float speck=step(.965,h.x)*smoothstep(.10*h.y+.02,.05*h.y,length(fract(q*9.)-.2-.6*hash2(z+beat*2.9)));
    c=mix(c,vec3(.93,.90,.82),s*.55*K_scratch); c=mix(c,vec3(h.y>.5?.9:.05),speck*K_scratch);
  }
  if(K_shatter>.001) c=mix(c,vec3(.90,.96,1.),(1.-crack)*.75*K_shatter);
  if(K_flicker>.001) c*=1.-K_flicker*.12*(.5+.5*sin(TIME*47.)+hash1(vec2(floor(TIME*18.),1.))*.6);
  if(K_grain>.001){ float g=hash1(px+fract(TIME*7.13)*511.)+hash1(px*1.7+fract(TIME*3.7)*317.)-1.; c+=g*K_grain*.17*(1.-.55*lum(c)); }
  if(K_vignette>.001){ float v=dot(out_*vec2(1.05,1.15),out_*vec2(1.05,1.15)); c*=mix(1.,smoothstep(.62,.05,v),K_vignette); }
  if(K_frost>.001){ float e=smoothstep(.34,.80,length(out_)+.18*(noise1(px/26.)-.5)); c=mix(c,vec3(.86,.93,.98),e*K_frost*(.35+.5*noise1(px/3.))); }
  // Outside a bent screen, and behind the bars, it is dark.
  c*=1.-min(off,1.)*step(.001,K_curve+abs(K_distort)+K_glitch);
  if(K_bars>.001) c*=smoothstep(.5,.5-1.5/SIZE.y,abs(out_.y)+K_bars*.14);
  return clamp(c,0.,1.);
}

// ---- how the engine sees it ----------------------------------------------
vec3 wheel(float t){ return .55+.45*cos(6.2831853*(t+vec3(0.,.33,.67))); }
float mark(float v,float w){ float a=abs(fract(v+.5)-.5); return 1.-smoothstep(w,w*2.,a); }
vec3 exposureOf(vec3 c){
  float l=lum(c);
  return l<.04?vec3(.16,.05,.42):l<.14?vec3(.08,.24,.85):l<.30?vec3(.05,.60,.72):l<.62?vec3(.18,.72,.25):l<.82?vec3(.94,.82,.14):l<.95?vec3(.95,.45,.08):vec3(.92,.08,.10);
}
// Flat faces keep one exact direction, however the depth rounds.
vec3 steadyFacing(vec2 uv,float d){
  vec3 n=facingAt(uv,d),a=abs(n); float m=max(a.x,max(a.y,a.z));
  return m>.985?sign(n)*step(vec3(m-.0001),a):n;
}
// How far the surface under a pixel runs to the next pixel: metres along x,
// y and z, and in distance (w). It follows the plane there, not the
// neighbours, so rims do not widen the lines.
vec4 footprint(vec2 uv,vec3 p,float d,vec3 n){
  float k=dot(n,p-EYE); vec4 most=vec4(0.);
  for(int i=0;i<2;i++){
    vec3 r=placeAt(uv+(i==0?vec2(1./SIZE.x,0.):vec2(0.,1./SIZE.y)),1.)-EYE; float q=dot(n,r),e=abs(q)<1e-5?d:clamp(k/q,d*.5,d*2.);
    most=max(most,vec4(abs(EYE+r*e-p),abs(e-d)));
  }
  return most;
}
// A line at every whole v, `half_` pixels to each side, for v that runs w a pixel.
float ruled(float v,float w,float half_){
  float a=abs(fract(v+.5)-.5)/max(w,1e-5);
  return clamp(half_+.5-a,0.,1.)*smoothstep(.34,.10,w);
}
vec3 seen(vec2 uv,float how){
  vec3 c=S(uv); float d=D(uv),grey=lum(c); bool sky=d>=FAR*.9;
  vec3 dim=vec3(.045,.05,.065);
  if(how<4.5 && sky) return dim;
  if(how<4.5){
    vec3 p=placeAt(uv,d),n=steadyFacing(uv,d); vec4 w=footprint(uv,p,d,n);
    if(how<1.5){
      vec3 base=wheel(.62-.115*log2(1.+d))*(.40+.50*grey);
      base=mix(base,base*.40,ruled(d,w.w,.5));
      return mix(base,vec3(1.),ruled(d*.1,w.w*.1,1.)*.95);
    }
    if(how<2.5) return .5+.5*n;
    // Level ground has no contours, and no face has lines across its own axis.
    vec3 lies=1.-smoothstep(vec3(.95),vec3(.99),abs(n));
    if(how<3.5){
      vec3 base=mix(vec3(.10,.26,.42),wheel(.58-p.y*.004),.65)*(.50+.55*grey);
      base=mix(base,vec3(.02),ruled(p.y,w.y,.5)*.75*lies.y);
      return mix(base,vec3(1.,.95,.75),ruled(p.y*.1,w.y*.1,1.)*lies.y);
    }
    // The box a surface belongs to lies behind it by a clear margin.
    vec3 cell=floor(p-n*(.03+.004*d)); float far_=max(w.x,max(w.y,w.z));
    float net=max(ruled(p.x,w.x,.6)*lies.x,max(ruled(p.y,w.y,.6)*lies.y,ruled(p.z,w.z,.6)*lies.z));
    // Boxes smaller than a few pixels melt into one calm tone.
    vec3 tone=mix(wheel(hash1(cell.xz+cell.y*17.3)),vec3(.55),smoothstep(.12,.45,far_));
    return mix(tone*(.40+.60*grey),vec3(1.),net);
  }
  if(how<5.5){ float e=inkAt(uv,1.); return mix(vec3(grey*.22),vec3(.35,.95,1.),e); }
  if(how<6.5) return exposureOf(c)*(.72+.28*grey);
  if(how<7.5){
    // Fixed stripes: what moves here is the picture, not the marker.
    float hi=max(c.r,max(c.g,c.b)),lo=min(c.r,min(c.g,c.b)),stripe=step(.5,fract((gl_FragCoord.x+gl_FragCoord.y)/8.));
    vec3 out_=mix(vec3(grey*.8),mix(vec3(.1,.2,1.),vec3(0.),stripe),1.-smoothstep(.008,.016,hi));
    return mix(out_,mix(vec3(1.,.12,.1),vec3(1.),stripe),smoothstep(.980,.990,lo));
  }
  // Taps between pixels average four each: single specks stay calm.
  vec2 t=1.5/SIZE; float g=abs(4.*grey-lum(S(uv+t))-lum(S(uv-t))-lum(S(uv+vec2(t.x,-t.y)))-lum(S(uv+vec2(-t.x,t.y))));
  g=smoothstep(.03,.75,g); return ramp(g,vec3(.02,.02,.06),vec3(.40,.05,.50),vec3(.98,.45,.12),vec3(1.,1.,.75));
}
// Half size: four pixels make one, or thin lines would come and go.
vec3 seenSmall(vec2 f,float how){
  vec2 t=.5/SIZE; return .25*(seen(f+t,how)+seen(f-t,how)+seen(f+vec2(t.x,-t.y),how)+seen(f+vec2(-t.x,t.y),how));
}
// The grid of light a change of view leaves on the world until the second
// ring uncovers the new picture. SWEEP runs 0 to 1 and turns over at one half.
vec3 drawnGrid(vec2 uv,float d,bool sky){
  vec3 was=S(uv); float l=lum(was);
  vec3 base=mix(vec3(.006,.020,.036),vec3(.030,.105,.150),l);
  if(sky) return base*.55+vec3(.02,.10,.14)*exp(-abs(uv.y-.5)*5.)*.35;
  vec3 p=placeAt(uv,d),n=abs(facingAt(uv,d));
  float px=d*length(RAYY)*2./SIZE.y,e=log2(max(px*26.,.5)),step_=exp2(floor(e)),mixed=fract(e);
  float net=0.;
  for(int i=0;i<2;i++){
    // Two sizes of cell trade places with distance, so no edge shows.
    float s=step_*(i==0?1.:2.); vec3 g=abs(fract(p/s+.5)-.5)*s/max(px*1.4,.0005);
    g+=smoothstep(.70,.95,n)*1e3;
    net+=(1.-clamp(min(g.x,min(g.y,g.z)),0.,1.))*(i==0?1.-mixed:.35+.65*mixed);
  }
  float rim=pow(1.-clamp(abs(dot(n,normalize(abs(p-EYE)))),0.,1.),2.);
  return base+vec3(.10,.78,1.)*(min(net,1.)*.62+rim*.10);
}
vec3 plainPixel(vec2 uv);
vec3 shownPixel(vec2 uv){
  float s=SWEEP;
  if(s<=.001) return plainPixel(uv);
  float d=D(uv); bool sky=d>FAR*.9;
  // Logarithmic reach: near things take as long to cross as whole valleys.
  float at=sky?.93+.07*clamp(1.-uv.y,0.,1.):.93*log2(1.+d*.6)/log2(1.+FAR*.54);
  float t=s<.5?s*2.:s*2.-1.; t=t*t*(3.-2.*t)*1.10;
  bool grid=s<.5?at<t:at>=t;
  float edge=t-at,glow=exp(-abs(edge)*95.)+.40*exp(-max(edge,0.)*16.)*step(0.,edge)*step(s,.5);
  // The picture bends a little where the ring passes.
  vec2 bent=clamp(uv+(uv-.5)*exp(-abs(edge)*60.)*.022,0.,1.);
  vec3 c=grid?drawnGrid(uv,d,sky):plainPixel(bent);
  return clamp(c+vec3(.30,.88,1.)*glow*.85,0.,1.);
}
vec3 plainPixel(vec2 uv){
  if(VIEW<.5) return styled(uv);
  if(VIEW<8.5) return seen(uv,VIEW);
  if(VIEW>9.5) return S(uv);
  // Four at once: each corner shows the whole frame at half size.
  vec2 q=uv*2.,i=floor(min(q,vec2(1.999)));
  vec2 f=q-i,rim=min(f,1.-f)*SIZE*.5; if(min(rim.x,rim.y)<1.) return vec3(0.);
  return i.y<.5?(i.x<.5?around(f,1.):seenSmall(f,1.)):(i.x<.5?seenSmall(f,2.):seenSmall(f,6.));
}
