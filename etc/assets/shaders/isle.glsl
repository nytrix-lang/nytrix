// Shape of the island and what stands on it. island.ny repeats this file
// for collision, so the lattice uses integer hashes that agree bit for bit.
float cellHash(ivec2 c,uint salt){
   uint h=uint(c.x)*0x27d4eb2du+uint(c.y)*0x165667b1u+salt*0x9e3779b9u;
   h^=h>>15; h*=0x85ebca6bu; h^=h>>13; h*=0xc2b2ae35u; h^=h>>16;
   return float(h>>8)/16777216.;
}
// Value in x, slope in yz.
vec3 lattice(vec2 p,uint salt){
   vec2 k=floor(p),f=p-k,u=f*f*(3.-2.*f),du=6.*f*(1.-f); ivec2 i=ivec2(k);
   float a=cellHash(i,salt),b=cellHash(i+ivec2(1,0),salt),c=cellHash(i+ivec2(0,1),salt),d=cellHash(i+ivec2(1,1),salt);
   float q=a-b-c+d;
   return vec3(a+(b-a)*u.x+(c-a)*u.y+q*u.x*u.y,du*(vec2(b-a,c-a)+q*u.yx));
}
// What is built on the meadow: the bunker entrance. Offset so the grass
// grows right up to the cut, with no trodden ring.
float box2(vec2 p,vec2 c,vec2 h){ vec2 q=abs(p-c)-h; return length(max(q,vec2(0)))+min(max(q.x,q.y),0.); }
// Only the bare ladder hatch (x -4..-2, z -11.1..-9.1): grass grows to
// 15 cm of its edge.
float plots(vec2 p){ return box2(p,vec2(-3,-10.1),vec2(1.,1.))+.15; }
bool entrancePad(vec2 p){ return p.x>-4.12 && p.x<-1.88 && p.y>-11.22 && p.y<-8.98; }
// The museum and the training halls lie 12.6 m under the meadow
// (design.ny _bury): museum x -44..36, z -15..58; training x 36..82,
// z -37..39. The way in is a ladder hatch in the arrival plaza, open over
// x -4..-2, z -11.1..-9.1. The climbing course has its own hall east of
// the training hall at x 80..102, z -37..34.
bool rampCut(vec2 p){ return p.x>-4. && p.x<-2. && p.y>-11.1 && p.y<-9.1; }
float bunker(vec2 p){
   float course=box2(p,vec2(91,-1.5),vec2(11,35.5));
   return min(min(box2(p,vec2(-4,21.5),vec2(40,36.5)),box2(p,vec2(59,1),vec2(23,38))),course);
}
float outside(vec2 p){ return min(plots(p),bunker(p)); }
const float SEA=-2.35;
// One terrain, island and continents alike (user, 2026-12-24). Both are
// described by the same fields: distance from the built plots, a hill mask
// (massif) and distance inland from the sea (coast). The island's fields
// are drawn by hand; beyond 0.9 km (fully from 1.5 km) a continent field
// supplies them, so beaches, dunes, surf bars, the shelf, grass edges,
// palms, boulders and paint all follow the island's own rules.
float farMask(vec2 p){ return smoothstep(330.,560.,length(p-vec2(-30,10))); }
// Three neighbouring islands within swimming reach, on different bearings
// (user, 2026-12-24: no continents). Their field falls 1 per 300 m from
// a lobed shore, so their beaches, dunes and grass match the island's.
float farInland(vec2 p){
   float best=-9.;
   for(int k=0;k<3;k++){
      vec3 n=k==0 ? vec3(445.,410.,115.) : k==1 ? vec3(-640.,250.,150.) : vec3(-220.,-560.,95.);
      float rr=n.z*(.78+.44*lattice(p*.011+vec2(float(k)*9.1,4.3),95u).x);
      best=max(best,(rr-length(p-n.xy))/300.);
   }
   return best;
}
// The neighbours' coast in island units (grass below 32, sand from 40,
// waterline near 58), with coves some 60 m across.
float farCoast(vec2 p,float t){ return 50.-300.*t+30.*(lattice(p*.017,78u).x-.5); }
// Hills rise well inland, under the mountain chains.
float farHill(float t){ return smoothstep(1.,2.4,t); }
// The hill west of the terrace: 1 at its heart, 0 at its foot.
float massifIsland(vec2 p){
   vec2 q=(p-vec2(-112,24))/vec2(60,78);
   if(dot(q,q)>1.4) return 0.;
   return 1.-smoothstep(.10,1.,length(q)+.34*(lattice(p*.028,11u).x-.5));
}
// Octaves lose strength where the slope is already steep. Ridges keep
// their detail and gullies stay smooth, as if water had cut them.
float ridge(vec2 p,uint octaves){
   float a=0.,b=.55; vec2 d=vec2(0); p*=.0235;
   for(uint i=0u;i<octaves;i++){
      vec3 n=lattice(p,20u+i); d+=n.yz*.72;
      a+=b*n.x/(1.+dot(d,d)); b*=.5; p=vec2(1.6*p.x-1.2*p.y,1.2*p.x+1.6*p.y);
   }
   return a;
}
// Distance inland along an uneven coast: grass below 32, sand from 40, the
// waterline near 58. The hill pushes the sea back.
float coastIsland(vec2 p,float d,float m){
   return max(d,0.)+6.*sin(p.x*.047+.8)*cos(p.y*.039+.3)+3.5*sin(p.x*.093-p.y*.071)-80.*m;
}
float massif(vec2 p){
   float m=massifIsland(p),f=farMask(p);
   return f<=0. ? m : mix(m,farHill(farInland(p)),f);
}
float coast(vec2 p,float d,float m){
   float f=farMask(p);
   if(f<=0.) return coastIsland(p,d,m);
   return mix(coastIsland(p,d,massifIsland(p)),farCoast(p,farInland(p))+6.*sin(p.x*.047+.8)*cos(p.y*.039+.3)+3.5*sin(p.x*.093-p.y*.071),f);
}
float grassHollow(vec2 p){
   float basin=sin(p.y*.099+p.x*.042+.95*sin(p.x*.115-p.y*.036));
   return 1.-smoothstep(0.,.64,abs(basin));
}
float shape(vec2 p,uint octaves){
   float o=outside(p),d=max(o,0.),mi=massifIsland(p),e=coastIsland(p,o,mi);
   float f=farMask(p),t=0.,mf=0.;
   if(f>0.){
      t=farInland(p); mf=f*farHill(t);
      e=mix(e,farCoast(p,t)+6.*sin(p.x*.047+.8)*cos(p.y*.039+.3)+3.5*sin(p.x*.093-p.y*.071),f);
   }
   float swell=.34*sin(p.x*.071+1.3)*cos(p.y*.063)+.16*sin(p.x*.19-p.y*.13);
   float rise=1.5+1.3*sin(p.x*.061+.4)*cos(p.y*.053-1.1);
   float land=-.93+swell*smoothstep(3.,26.,d)+rise*smoothstep(10.,30.,d);
   if(d>9. && e<48.){
      float band=smoothstep(9.,23.,d)*(1.-smoothstep(36.,48.,e));
      float fold=sin(p.x*.17+p.y*.086+1.4*sin(p.y*.13-p.x*.05));
      land+=band*(.36*fold+.20*sin(p.y*.32-p.x*.095)+.55-.44*grassHollow(p));
   }
   if(mi>0.) land+=mi*(5.+66.*mi*ridge(p,octaves));
   if(f>0.){
      // Inland the continents roll in long plains and terraces, then lift
      // into foothills (the island's ridged hill noise) and mountain chains.
      float inland=f*(1.-smoothstep(-130.,25.,e));
      if(inland>0.) land+=inland*(3.+9.*lattice(p*.004,76u).x+4.*lattice(p*.013,77u).x);
      if(mf>0.) land+=mf*(5.+22.*mf*ridge(p,octaves));
      float mount=f*smoothstep(.8,2.4,t);
      if(mount>0.){
         // Ridged chains some 550 m apart, peaks to about 300 m.
         float r=0.,b=1.,s=0.; vec2 m=p*.0018;
         for(uint i=0u;i<octaves;i++){
            float n=1.-abs(lattice(m,80u+i).x*2.-1.);
            r+=b*n*n; s+=b; b*=.5; m=vec2(1.6*m.x-1.2*m.y,1.2*m.x+1.6*m.y);
         }
         land+=mount*mount*(25.+270.*r/s);
      }
   }
   float shelf=smoothstep(52.,85.,e);
   float relief=sin(p.x*.085+p.y*.041)*cos(p.y*.071-p.x*.025);
   float bar=smoothstep(56.,65.,e)*(1.-smoothstep(65.,74.,e));
   float h=mix(land,max(-1.2-.07*(e-44.)-shelf*(6.4-1.6*relief)+bar*(.58+.4*relief),-15.),smoothstep(30.,47.,e));
   // Low, irregular depositional dunes: physical height, so shadows and
   // collision follow the same shapes instead of fake periodic shader bands.
   // Fade out at the grass edge and before the wet surf line.
   float dune=smoothstep(23.,33.,e)*(1.-smoothstep(47.,55.,e));
   h+=dune*(.72*(lattice(p*.095,44u).x-.5)+.22*(lattice(p*.24,45u).x-.5));
   // The climbing course north of the deck (x -1..17, z 55..122) runs out
   // over the beach: the ground under it never rises above the deck floor.
   vec2 cq=abs(p-vec2(8.,88.5))-vec2(9.,33.5);
   float cd=length(max(cq,vec2(0)))+min(max(cq.x,cq.y),0.);
   return mix(h,min(h,-.95),1.-smoothstep(0.,5.,cd));
}
float ground(vec2 p){ return shape(p,6u); }
// The ground with detail faded continuously from 6 octaves down to 2: no
// step in the count, so moving the mesh or the eye never pops a ridge.
float groundDetail(vec2 p,float octaves){
   float o=clamp(octaves,2.,6.),f=floor(o);
   float a=shape(p,uint(f));
   return f>=6. || o-f<.001 ? a : mix(a,shape(p,uint(f)+1u),o-f);
}
float steepness(vec2 p,float e){
   float h=shape(p,3u); return length(vec2(shape(p+vec2(e,0),3u)-h,shape(p+vec2(0,e),3u)-h))/e;
}
// The climbing course keeps its lane clear.
bool lane(vec2 p){ return p.x>-2. && p.x<20. && p.y>55. && p.y<124.; }
// One tree and one boulder per cell of a fixed grid over the island.
const float STEP=8.;
const vec2 ORIGIN=vec2(-184,-84);
const int COLUMNS=34;
bool rockAt(ivec2 cell,out vec2 p,out float size);
// The island's own 34 x 26 cells; the same lattice runs on over the
// continents, where cells are drawn in a window around the eye.
bool homeCell(ivec2 c){ return c.x>=0 && c.y>=0 && c.x<COLUMNS && c.y<26; }
// Open grassland between the continents' woods, some 500 m across.
float farWoods(vec2 p){ return .12+.88*smoothstep(.32,.60,lattice(p*.0021,79u).x); }
// Match the flared stem and longest exposed root in meadow.glsl. Reject a
// site rather than moving its seed: foliage, litter and collision stay put.
float treeFootprint(float tall,int species){
   float width=species==1 ? .016 : species==2 ? .017 : species==3 ? .019 : species==4 ? .024 : .038;
   return tall*width*(species==2 ? 1.7 : species==1 ? 6.25 : 7.5)+.16;
}
bool treeRockClear(ivec2 cell,vec2 p,float tall,int species){
   float foot=treeFootprint(tall,species);
   // The largest rock plus root footprint fits inside the neighbouring
   // cells. Cheap bounds keep the full terrain test off distant candidates.
   for(int y=-1;y<=1;y++) for(int x=-1;x<=1;x++){
      ivec2 c=cell+ivec2(x,y);
      if(cellHash(c,34u)>=.29) continue;
      vec2 at=ORIGIN+(vec2(c)+.1+.8*vec2(cellHash(c,31u),cellHash(c,32u)))*STEP;
      vec2 delta=(p-at)/vec2(1.15,1.);
      float s=cellHash(c,33u),limit=1.35*(.37+1.7*s*s*s+.53*s)+foot;
      if(dot(delta,delta)>=limit*limit) continue;
      vec2 q; float size;
      if(!rockAt(c,q,size)) continue;
      limit=1.35*size+foot;
      if(dot(delta,delta)<limit*limit) return false;
   }
   return true;
}
vec2 treePoint(ivec2 cell){
   return ORIGIN+(vec2(cell)+.12+.76*vec2(cellHash(cell,1u),cellHash(cell,2u)))*STEP;
}
// Static shape parameters are shared with island.ny's trunk collider.
// Integer cell hashes keep lean and attachment frames reproducible on CPU/GPU.
float treeSeed(ivec2 cell){ return cellHash(cell,8u); }
vec2 treeLean(ivec2 cell,float tall,int species){
   float bend=species==2 ? .62 : species==3 ? .05 : species==4 ? .08 : .12;
   return (vec2(cellHash(cell,9u),cellHash(cell,10u))-.5)*bend*tall;
}
bool treeAt(ivec2 cell,vec2 p,out float tall,out int species){
   tall=0.; species=0;
   float f=farMask(p);
   if(homeCell(cell) ? lane(p) : f<=0.) return false;
   // Cheap first: no continent cell keeps a tree above this hash.
   if(f>0. && cellHash(cell,7u)>=.89*mix(1.,farWoods(p),f)) return false;
   float o=outside(p);
   if(o<=5.5) return false;
   float m=massif(p),e=coast(p,o,m),s=cellHash(cell,4u);
   // Conifers hold the hills; palms line the sand. Umbrella pines have
   // tall bare stems and flat crowns between the broadleaf and birch stands.
   float kind=cellHash(cell,3u);
   species=e>35. ? 2 : m>.05 && kind<.70 ? 3 : kind>.74 ? 1 : m<.04 && kind>.55 ? 4 : 0;
   tall=species==2 ? 6.2+3.*s : species==3 ? 6.0+4.2*s : species==4 ? 6.8+3.4*s : 5.4+4.8*s;
   float wood=lattice(p*.031+4.,5u).x*.75+lattice(p*.09,6u).x*.25;
   float want=species==2 ? .22*step(e,47.) : smoothstep(.38,.70,wood)*.75+.14;
   if(f>0. && species!=2) want*=mix(1.,farWoods(p),f);
   if(cellHash(cell,7u)>=want) return false;
   if(m>0. && steepness(p,1.2)>=.62) return false;
   // The continents' treeline.
   if(f>0. && shape(p,3u)-SEA>150.+30.*s) return false;
   return treeRockClear(cell,p,tall,species);
}
bool rockAt(ivec2 cell,out vec2 p,out float size){
   p=ORIGIN+(vec2(cell)+.1+.8*vec2(cellHash(cell,31u),cellHash(cell,32u)))*STEP;
   size=0.;
   // Beyond the island's own grid, boulders lie only on the continents.
   if(!homeCell(cell) && farMask(p)<=0.) return false;
   if(cellHash(cell,34u)>=.29) return false;
   float o=outside(p),m=massif(p),e=coast(p,o,m),s=cellHash(cell,33u);
   size=.37+1.7*s*s*s+(m>.05 ? .53*s : 0.);
   float want=e>46. && e<60. ? .26 : m>.05 ? .29 : .06;
   return o>7. && !lane(p) && e<60. && cellHash(cell,34u)<want;
}
