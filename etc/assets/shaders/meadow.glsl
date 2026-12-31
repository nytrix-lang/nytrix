#version 450
#extension GL_GOOGLE_include_directive : require
// An island in an endless sea without a single vertex buffer. gl_VertexIndex picks a
// cell around the eye; the cell picks its own blade, flower, trunk or leaf.
// One height function shapes the ground, the blades and the trees, and
// engine/world/ground/island.ny repeats it for the collision mesh.
// The model matrix carries the frame: eye.xyz time | wind mode reach cells/table
// | forward.xyz storm.
#extension GL_EXT_buffer_reference : require
#extension GL_EXT_buffer_reference_uvec2 : require
// Bytes 240..247 carry the blade record address, pushed only for the
// compacted grass draws (modes 11 and 12) and the blade cull compute pass.
// Meadow draws push bytes 224..255 themselves: the scene's sun key (as
// scene.sun), then the blade records and the probe GI addresses.
#ifdef NY_BLOCK_WORLD
// The same grass on the streamed land: the frame comes from the words that
// lit.frag.glsl reads, the ground from the heights of voxel/terrain.ny.
layout(push_constant, std430) uniform RawPC { mat4 vp; mat4 model; uint w[32]; } raw;
struct FramePC { mat4 vp; mat4 field; ivec4 giFrame; uvec2 relief; vec4 sunKey; uvec2 blades; uvec2 probes; };
FramePC pc;
#extension GL_EXT_nonuniform_qualifier : enable
layout(set=0, binding=0) uniform sampler2D landTextures[1024];
#else
layout(push_constant, std430) uniform PC { mat4 vp; mat4 field; layout(offset=128) ivec4 giFrame; layout(offset=144) uvec2 relief; layout(offset=224) vec4 sunKey; uvec2 blades; uvec2 probes; } pc;
#endif
// Culled blade records: two non-indexed indirect draws (near, mid), then
// four vec4 per surviving blade, the near band first.
layout(buffer_reference,std430,buffer_reference_align=16) buffer BladeRecords { uint args[8]; vec4 rec[]; };
const uint NEAR_CAP=62500u;
const uint MID_CAP=379456u;
const uint CULL_INST_OFF=32u+(NEAR_CAP+MID_CAP)*64u;
const uint TREE_CAP=2180u;
const uint ROCK_CAP=2484u;
const uint VOX_TREE_CAP=2180u;
const uint VOX_ROCK_CAP=2484u;
const uint ROCK_V=576u;
layout(buffer_reference,std430,buffer_reference_align=16) buffer CullDraws { uint treeArgs[4]; uint rockArgs[4]; uint voxTreeArgs[4]; uint voxRockArgs[4]; vec4 recs[]; };
CullDraws cullDraws(){
   uint lo=pc.blades.x+CULL_INST_OFF;
   return CullDraws(uvec2(lo,pc.blades.y+(lo<pc.blades.x ? 1u : 0u)));
}
#define EYE pc.field[0].xyz
#define TIME pc.field[0].w
#define WIND pc.field[1].x
#define MODE int(pc.field[1].y)
#define REACH pc.field[1].z
#define CELLS (int(pc.field[1].w)&1023)
#define TREE_TABLE (int(pc.field[1].w)>>10) // texture slot + 1; zero keeps the procedural fallback
#define FORWARD pc.field[2].xyz
// meadow.ny keeps swell independent of sky cover, including on calm water.
#define WEATHER_BITS max(0.,-pc.field[2].w-1.)
#define STORM (pc.field[2].w>=0. ? pc.field[2].w : mod(floor(WEATHER_BITS/256.),256.)/255.)
#define SWELL_STORM (pc.field[2].w>=0. ? pc.field[2].w : mod(floor(WEATHER_BITS/65536.),128.)/127.)
#define SNOW_COVER (mod(WEATHER_BITS,256.)/255.)

// Four quiet crossing swells in a slowly warped phase field. No single
// straight crest dominates the ocean; the phases have no shared tile.
// Height stays within 0.060*1.35 m, below the existing sea-life clearance.
// Keep the height expression matched by meadow.ny::swell_height.
vec3 swellField(vec2 p){
   const vec2 j=vec2(.043,.029),l=vec2(-.031,.052);
   float u=dot(j,p)+TIME*.073+1.3,v=dot(l,p)-TIME*.059+4.1;
   float su=sin(u),sv=sin(v),cu=cos(u),cv=cos(v);
   vec2 q=p+vec2(3.2*su+1.7*sv,2.4*sv-1.6*su);
   const vec2 k0=vec2(.23,.17),k1=vec2(-.18,.31);
   const vec2 k2=vec2(.39,-.12),k3=vec2(-.12,-.49);
   vec4 phase=vec4(dot(k0,q),dot(k1,q),dot(k2,q),dot(k3,q))
      -TIME*vec4(.83,1.11,1.31,1.57)+vec4(.4,2.1,4.7,1.2);
   const vec4 amplitude=vec4(.020,.017,.013,.010);
   vec4 d=amplitude*cos(phase);
   vec2 slope=d.x*k0+d.y*k1+d.z*k2+d.w*k3;
   // Chain rule through the phase warp: these are the derivatives of the
   // displaced surface, rather than a separate decorative normal field.
   slope+=j*cu*(3.2*slope.x-1.6*slope.y)+l*cv*(1.7*slope.x+2.4*slope.y);
   float energy=mix(.46,1.35,clamp(.42*WIND+.45*SWELL_STORM,0.,1.));
   return energy*vec3(dot(amplitude,sin(phase)),slope);
}
float hash(vec2 p){ vec3 q=fract(p.xyx*.1031); q+=dot(q,q.yzx+33.33); return fract((q.x+q.y)*q.z); }
vec2 hash2(vec2 p){ vec3 q=fract(p.xyx*vec3(.1031,.1030,.0973)); q+=dot(q,q.yzx+33.33); return fract((q.xx+q.yz)*q.zy); }
float value(vec2 p){
   vec2 i=floor(p),f=p-i; f=f*f*(3.-2.*f);
   return mix(mix(hash(i),hash(i+vec2(1,0)),f.x),mix(hash(i+vec2(0,1)),hash(i+vec2(1,1)),f.x),f.y);
}
// Wildflowers gather in meadows tens of metres across instead of being
// sprinkled evenly. 0 outside a meadow, up to 1 in its heart.
float flowerField(vec2 p){
   return smoothstep(.60,.82,value(p*.045+vec2(11.3,4.7))*.75+value(p*.16+vec2(2.9,7.1))*.25);
}
// Each meadow leans to one petal colour (the wildflower's seed bands:
// cream, orange, purple, pink), so neighbouring meadows differ.
float flowerHue(vec2 p){
   float h=hash(floor(p*.045+vec2(11.3,4.7)));
   return h<.34 ? .25 : h<.56 ? .60 : h<.74 ? .76 : h<.88 ? .84 : .95;
}
// The wildflower petal colours by seed band, for distant meadow paint.
vec3 petalColor(float hue){
   return hue<.46 ? vec3(.62,.57,.45) : hue<.72 ? vec3(.63,.36,.065) : hue<.795 ? vec3(.105,.185,.56)
      : hue<.90 ? vec3(.29,.22,.46) : vec3(.53,.20,.27);
}
// Autumn turns whole stands, not single trees: a slow field picks the
// turning patches (about 50 m across) and each patch leans to one hue,
// with a little per-tree spread into its neighbour. Trees at a patch's
// edge are caught half-way, green inside with coloured tips. Conifers,
// palms and umbrella pines stay green; birches turn gold.
// 0 green, 1 gold, 2 orange, 3 crimson; +4 two-toned.
int autumnCode(vec2 p,int species){
   if(species!=0 && species!=1) return 0;
   float turn=value(p*.021+vec2(17.3,-8.9))*.72+value(p*.083+vec2(3.7,11.2))*.28+.16*(hash(p*.731+3.1)-.5);
   if(turn<.50) return 0;
   float hue=hash(floor(p*.021+vec2(-4.1,9.7))),j=hash(p*1.913+7.7);
   int c=hue<.36 ? 1 : hue<.70 ? 2 : 3;
   if(j<.18) c=max(1,c-1); else if(j>.88) c=min(3,c+1);
   if(species==1) c=1;
   return c+(turn<.565 ? 4 : 0);
}
// Shade, mid and sunlit stops per autumn hue (the greens' counterparts).
void autumnStops(int hue,out vec3 s,out vec3 m,out vec3 u){
   if(hue==1){ s=vec3(.068,.046,.024); m=vec3(.320,.175,.018); u=vec3(.660,.410,.045); }
   else if(hue==2){ s=vec3(.075,.032,.020); m=vec3(.380,.110,.014); u=vec3(.740,.300,.034); }
   else { s=vec3(.058,.016,.020); m=vec3(.270,.034,.022); u=vec3(.560,.095,.040); }
}
// Same signed tile keys, byte offsets and interpolation as relief.ny.
layout(buffer_reference,std430,buffer_reference_align=16) readonly buffer Sculpt { uint words[]; };
float liftAt(ivec2 cell,bool foliage){
   ivec2 tile=cell>>4;
   uint slot=(uint(tile.x)*73u+uint(tile.y)*151u)&255u;
   Sculpt field=Sculpt(pc.relief);
   for(int i=0;i<129;i++){
      uint k=slot*4u,base=field.words[k+2u];
      if(base==0u || base>134144u) break;
      if(field.words[k]==uint(tile.x) && field.words[k+1u]==uint(tile.y))
      {
         uint at=base/4u+uint((cell.x&15)+16*(cell.y&15));
         if(foliage) return uintBitsToFloat(field.words[at+65536u]);
         return clamp(uintBitsToFloat(field.words[at])+uintBitsToFloat(field.words[at+32768u]),-8.,8.);
      }
      slot=(slot+1u)&255u;
   }
   return 0.;
}
float painted(vec2 p,bool foliage){
   if(pc.relief==uvec2(0)) return 0.;
   vec2 q=(p+vec2(0.,1.))*.5,f=fract(q);
   ivec2 a=ivec2(floor(q));
   float b=liftAt(a+ivec2(1,0),foliage),c=liftAt(a+ivec2(0,1),foliage);
   if(f.x+f.y<=1.) return (1.-f.x-f.y)*liftAt(a,foliage)+f.x*b+f.y*c;
   return (f.x+f.y-1.)*liftAt(a+1,foliage)+(1.-f.x)*c+(1.-f.y)*b;
}
float sculpt(vec2 p){ return painted(p,false); }
#include "isle.glsl"
// A fixed island mesh: 192 by 140 quads, with a 2 m interior aligned to
// island.ny and eight widening shelf rows on each side. Its positions and
// heights never depend on the camera. The outer row lies on the deep bed.
// One-metre interior cells (island.ny's collision mesh uses the same).
const vec2 LAND_MIN=vec2(-172.,-109.);
const float LAND_PACE=1.;
const ivec2 LAND_INTERIOR=ivec2(352,248),LAND_GRID=LAND_INTERIOR+ivec2(16);
// Match the mesh's diagonal and interpolation, rather than putting foliage
// on an analytic peak up to 26 cm above a triangle. This is stable in flight
// and when moving between near and distant terrain.
// The terrain's finest ring (terrain() below) is this same 1 m lattice.
float meshGround(vec2 p){
   vec2 a=floor(p),b=a+1.,f=p-a;
   if(f.x+f.y<=1.){
      float h=ground(a);
      return h+f.x*(ground(vec2(b.x,a.y))-h)+f.y*(ground(vec2(a.x,b.y))-h);
   }
   float h=ground(b);
   return h+(1.-f.x)*(ground(vec2(a.x,b.y))-h)+(1.-f.y)*(ground(vec2(b.x,a.y))-h);
}
float gust(vec2 p);
const int STEPS=8;
// A broadleaf or birch trunk is not straight: it wanders sideways over its
// curved length (height 0 to 0.72 of the tree), more towards the crown. Limbs and
// leaves ride the same offset at their height, so the crown stays on it.
vec2 meander(float up,float tall,float seed){
   float a=seed*18.85;
   float t=clamp(up/.72,0.,1.);
   // The collision mesh samples this same rest curve at the nine rings;
   // animation adds a separate wind displacement.
   return (vec2(cos(a),sin(a))*.07*sin(t*3.6+seed*2.+1.)+vec2(-sin(a),cos(a))*.04*sin(t*2.4+.6))*tall*t*t;
}
// Turn d by tilt radians toward the side at angle az around it.
vec3 bend(vec3 d,float tilt,float az){
   vec3 u=normalize(cross(d,abs(d.y)<.95 ? vec3(0,1,0) : vec3(1,0,0))),v=cross(d,u);
   return normalize(d*cos(tilt)+(u*cos(az)+v*sin(az))*sin(tilt));
}
float stemSpan(int species){ return species==2 ? .92 : species==3 ? .98 : species==4 ? .84 : .72; }
float stemWidth(int species){ return species==1 ? .016 : species==2 ? .017 : species==3 ? .019 : species==4 ? .024 : .038; }
float stemRadius(float t,float tall,int species){
   float r=tall*stemWidth(species)*(1.-(species==2 ? .45 : species==3 ? .85 : .70)*t+(species==2 ? .7 : 1.1)*exp(-t*14.));
   if(species!=2) r*=1.-smoothstep(species==3 ? .62 : .78,1.,t);
   return r;
}
vec2 stemCurve(float t,float tall,float seed,int species,vec2 lean,vec2 wind){
   float up=stemSpan(species)*t;
   if(species==2) return lean*t*(2.-t)*.8+wind*.10*t*t;
   if(species==3) return lean*up+wind*.193*up*up;
   return (lean+wind*.10)*t*t+meander(up,tall,seed);
}
// Attach to the actual sampled trunk, not an analytic curve that can pass
// outside its triangles. The last chord continues naturally into the crown.
vec2 stemOffset(float up,float tall,float seed,int species,vec2 lean,vec2 wind){
   float t=up/stemSpan(species),row=clamp(floor(t*float(STEPS)),0.,float(STEPS-1));
   float lo=row/float(STEPS),hi=(row+1.)/float(STEPS);
   return mix(stemCurve(lo,tall,seed,species,lean,wind),stemCurve(hi,tall,seed,species,lean,wind),(t-lo)/(hi-lo));
}
// A smooth quadratic through s (t=0), m (t=.5) and e (t=1): limbs bend in
// one flowing arc instead of a kink at their middle ring.
vec3 limbPoint(vec3 s,vec3 m,vec3 e,float t){
   vec3 c=2.*m-.5*(s+e);
   return (1.-t)*(1.-t)*s+2.*t*(1.-t)*c+t*t*e;
}
vec3 limbTangent(vec3 s,vec3 m,vec3 e,float t){
   vec3 c=2.*m-.5*(s+e);
   return normalize(2.*(1.-t)*(c-s)+2.*t*(e-c)+1e-5);
}
// Smooth tapers through the same three girths as before.
float limbRadius(float t){ return max(0.,1.-.92*t-.08*t*t); }
// Broadleaf limbs end inside a leaf clump, so they keep some girth to the tip.
float limbTaper(float t){ return 1.-.50*t-.36*t*t; }
// Broadleaf silhouettes: 0 round, 1 spreading (low, wide, near-level
// limbs under a flat crown), 2 tall oval (upright limbs, stacked lobes).
// Only limbs and crown volumes change; the trunk keeps its shape, which
// island.ny mirrors for collision.
int crownShape(int species,float seed){ return species==0 ? int(fract(seed*7.31)*3.) : 0; }
float crownMiddle(int species,float seed){
   int shape=crownShape(species,seed);
   return species==1 ? .66 : species==4 ? .78 : shape==1 ? .58 : shape==2 ? .70 : .64;
}
// Four primary limbs and up to six boughs. Boughs rotate across all four
// parents, attach inside their sampled radius and end at a canopy volume.
void branch(int b,float tall,float seed,vec2 cell,int species,vec2 lean,vec2 wind,out vec3 s,out vec3 m,out vec3 e,out float r){
   bool birch=species==1,umbrella=species==4;
   int shape=crownShape(species,seed);
   int parent=b<4 ? b : (b-4)%4;
   vec2 h=hash2(cell*1.3+float(parent)*5.7);
   // Limbs climb the stem in a golden-angle spiral, not a four-way cross.
   float a=float(parent)*2.3999632+seed*6.2832+(h.x-.5)*.45;
   float tilt=birch ? .42+.12*h.y : umbrella ? .62+.15*h.y : shape==1 ? 1.02+.20*h.y : shape==2 ? .46+.16*h.y : .78+.22*h.y;
   vec3 d=bend(vec3(0,1,0),tilt,a);
   float len=tall*(birch ? .27 : umbrella ? .32 : shape==1 ? .33 : shape==2 ? .25 : .26)*(.85+.3*h.y);
   float start=birch ? .40+.085*float(parent) : umbrella ? .54+.04*float(parent)
      : shape==1 ? .32+.055*float(parent) : shape==2 ? .38+.080*float(parent) : .34+.075*float(parent);
   start+=(hash(cell*4.7+float(parent)*2.3)-.5)*.035;
   // Forked broadleaves: the first two limbs leave together as steep,
   // stout codominant leaders, so the crown splits into two masses.
   bool fork=species==0 && parent<2 && fract(seed*11.3)<.38;
   if(fork){
      a=seed*6.2832+float(parent)*3.14159+(h.x-.5)*.30;
      tilt=.30+.10*h.y; len=tall*(.34+.05*h.y); start=.36+.02*float(parent);
      d=bend(vec3(0,1,0),tilt,a);
   }
   s=vec3(0,tall*start,0);
   // A gentle upward sweep: limbs leave the stem flatter and turn up into
   // their clumps, instead of running out as straight poles.
   e=s+d*len+vec3(0,len*(birch ? .04 : .12),0);
   m=mix(s,e,.5)+vec3(0,len*(birch ? .06 : .15),0)-vec3(d.x,0,d.z)*len*.04;
   float st=s.y/(tall*stemSpan(species)),row=floor(st*float(STEPS));
   r=(fork ? .80 : .68)*mix(stemRadius(row/float(STEPS),tall,species),stemRadius((row+1.)/float(STEPS),tall,species),fract(st*float(STEPS)));
   s.xz+=stemOffset(s.y/tall,tall,seed,species,lean,wind);
   m.xz+=stemOffset(m.y/tall,tall,seed,species,lean,wind);
   e.xz+=stemOffset(e.y/tall,tall,seed,species,lean,wind);
   if(b<4) return;
   vec2 g=hash2(cell*2.9+float(b)*3.1);
   float t=b<8 ? .70 : .48;
   vec3 at=limbPoint(s,m,e,t);
   d=normalize(bend(normalize(e-s),.30+.20*g.x,a+float(b)*2.094+g.y)+vec3(0,birch ? -.08 : .12,0));
   if(d.y<.20){ d.y=.20; d=normalize(d); }
   r*=limbRadius(t)*.62;
   s=at-d*r*.35;
   e=at+d*len*(birch ? .43 : .53+.08*g.y);
   m=mix(s,e,.5);
}
int crownSats(int species,float seed){ return species==1 ? 4 : species==4 ? 5 : fract(seed*3.7)<.40 ? 6 : 4; }
int crownLobes(int species){ return species==1 ? 0 : species==4 ? 7 : 6; }
int crownBushes(int species){ return species==1 || species==4 ? 0 : 3; }
// The leaf cards and their shadow use one unchanged set of crown volumes,
// including the lobes attached to the sampled curved boughs.
void crownVolume(int vol,float tall,float seed,vec2 cell,int species,vec2 lean,vec2 wind,
   out vec3 at,out float rad,out vec3 squash,out bool bush){
   bool birch=species==1,umbrella=species==4,cluster=fract(seed*3.7)<.40,attached=false;
   int sats=crownSats(species,seed),lobes=crownLobes(species),shape=crownShape(species,seed);
   vec3 middle=vec3(0,tall*crownMiddle(species,seed),0);
   vec2 hv=hash2(cell*2.9+float(vol)*4.3);
   squash=vec3(1); bush=false;
   if(vol==0){
      at=middle+vec3(0,tall*(birch ? .10 : .06),0);
      // A modest core: the silhouette comes from the clumps around it.
      rad=tall*(birch ? .19 : umbrella ? .30 : cluster ? .19 : .21);
      squash=birch ? vec3(1.,1.45,1.) : umbrella ? vec3(1.40,.45,1.30)
         : shape==1 ? vec3(1.50,.68,1.50) : shape==2 ? vec3(.95,1.40,.95) : vec3(1.15,.92,1.15);
   } else if(vol<=sats){
      vec3 bs,bm,be; float br;
      branch(4+vol-1,tall,seed,cell,species,lean,wind,bs,bm,be,br);
      at=be; attached=true;
      rad=tall*(birch ? .145 : umbrella ? .18 : cluster ? .17 : .19)*(.85+.30*hv.x);
      squash=umbrella ? vec3(1.1,.48,1.1) : vec3(1.,.85,1.);
   } else if(vol<=sats+lobes && !umbrella && vol-sats-1<4){
      // As in hand-made stylised trees, every main limb ends in its own
      // leaf clump, so no bare limb tip leaves the crown.
      vec3 bs,bm,be; float br;
      branch(vol-sats-1,tall,seed,cell,species,lean,wind,bs,bm,be,br);
      rad=tall*(cluster ? .15 : .17)*(.85+.30*hv.y);
      at=be+vec3(0,rad*.30,0)+normalize(vec3(be.x-bs.x,0,be.z-bs.z)+1e-4)*rad*.15;
      attached=true;
      squash=shape==1 ? vec3(1.25,.70,1.25) : shape==2 ? vec3(.95,1.15,.95) : vec3(1.08,.84,1.08);
   } else if(vol<=sats+lobes){
      float la=float(vol-sats-1)*(umbrella ? .8975979 : 1.0472)+seed*6.2832+(hv.x-.5)*.8;
      // Stylised crowns read as separate leaf clumps with dark gaps between
      // them, stacked a little higher on the far side of the core.
      float ringR=umbrella ? .23 : (shape==1 ? .30 : shape==2 ? .13 : .20)+.08*hv.y;
      float lift=umbrella ? .04+.04*hv.x : shape==2 ? -.10+.40*hv.x : -.04+.22*hv.x;
      at=middle+vec3(cos(la)*tall*ringR,tall*lift,sin(la)*tall*ringR);
      rad=tall*(umbrella ? .18 : cluster ? .14 : .16)*(.80+.35*hv.y);
      squash=umbrella ? vec3(1.15,.50,1.15) : vec3(1.05,.85,1.05);
   } else {
      bush=true;
      float ba=hv.x*6.2831853+float(vol)*2.1,brr=tall*(.10+.08*hv.y);
      rad=.45+.30*hv.y; squash=vec3(1.1,.80,1.1);
      at=vec3(cos(ba)*brr,rad*.50,sin(ba)*brr);
   }
   if(!bush && !attached) at.xz+=stemOffset(at.y/tall,tall,seed,species,lean,wind);
}
// One wind transform for the trunk, attachments, canopy and cast shadow.
vec2 treeWind(float tall,float seed,int species,float sway){
   float rockA=sin(TIME*(.95+.30*seed)+seed*6.2832),rockB=sin(TIME*(.67+.20*seed)+seed*11.);
   return (vec2(.80,.42)*(1.+.45*rockA)+vec2(-.42,.80)*.28*rockB)*sway*tall*(species==3 ? .6 : 1.);
}
// Eighteen staggered fir boughs spiral up the stem, all round it, from 30%
// of the height. Wood (the lower twelve), needle sprays and shadows share
// these sampled spans, including the trunk's wind offset.
const int FIR_BOUGHS=18;
void firBough(int b,float tall,float seed,vec2 cell,vec2 lean,vec2 wind,
   out vec3 s,out vec3 m,out vec3 e,out float reach,out float angle){
   vec2 h=hash2(cell*4.7+float(b)*1.91);
   float rank=float(b)/float(FIR_BOUGHS-1);
   reach=tall*mix(.320,.140,rank)*(.88+.22*h.y);
   angle=float(b)*2.39996323+seed*6.2831853+.32*(h.x-.5);
   // Boughs gather into loose tiers, and each arches out from the stem
   // and hangs down at its tip: the lower the bough, the deeper the droop.
   float tier=floor(rank*5.+.5)/5.;
   float start=.300+.425*mix(rank,tier,.55)+.020*(h.x-.5),fall=reach*(.40+.18*h.x)*(1.25-.45*rank);
   vec3 outward=vec3(cos(angle),0,sin(angle)),side=vec3(-sin(angle),0,cos(angle));
   s=vec3(0,tall*start,0);
   m=outward*reach*.55+side*reach*.045*(h.y-.5)+vec3(0,s.y-fall*.18,0);
   e=outward*reach*.90+side*reach*.07*(h.y-.5)+vec3(0,max(s.y-fall*1.30,tall*.10),0);
   s.xz+=stemOffset(s.y/tall,tall,seed,3,lean,wind);
   m.xz+=stemOffset(m.y/tall,tall,seed,3,lean,wind);
   e.xz+=stemOffset(e.y/tall,tall,seed,3,lean,wind);
}
// One frond description drives the visible ribbon and its cast shadow.
// x reach, y lift, z azimuth, w wind beat; the vertex mesh samples seven spans.
// Palms after the stylised tropical packs: more, broader fronds whose
// blades are cut deeply into raking segments toward the edge.
const int PALM_FRONDS=18,PALM_JOINTS=6;
const float PALM_SEG=20.,PALM_SLANT=2.0;
vec4 palmFrondShape(int f,float tall,float seed,vec2 h,float sway){
   return vec4(tall*(.34+.08*h.y),mix(1.05,-.25,float(f)/float(PALM_FRONDS-1)),
      (float(f)+.5*h.x)*2.399+seed*6.,sin(TIME*(1.5+h.x)+float(f)*1.9)*sway);
}
vec3 palmFrondAxis(vec4 shape,float t){
   float a=shape.z+shape.w*.10*t;
   vec3 out_=vec3(cos(a),0,sin(a));
   return out_*shape.x*(t-.16*t*t)+vec3(0,shape.x*(shape.y*t-(1.05+.18*shape.w)*t*t),0);
}
void palmFrondSection(vec4 shape,float t,out vec3 at,out vec3 left,out vec3 right,out vec3 up){
   float a=shape.z+shape.w*.10*t;
   vec3 out_=vec3(cos(a),0,sin(a)),side=vec3(-out_.z,0,out_.x);
   at=out_*shape.x*(t-.16*t*t)+vec3(0,shape.x*(shape.y*t-(1.05+.18*shape.w)*t*t),0);
   vec3 along=normalize(out_*(1.-.32*t)+vec3(0,shape.y-2.1*t,0));
   up=normalize(cross(side,along)); if(up.y<0.) up=-up;
   // Broad through the middle, drawn to a point at the tip.
   float wide=shape.x*.34*pow(max(sin(3.0*(t*.93+.05)),0.),.6)*(1.-.45*t*t);
   left=normalize(-side-up*.55)*wide; right=normalize(side-up*.55)*wide;
}
float palmLeaflet(vec2 uv){
   // Separate raking leaflets, cut down to the midrib: each is narrow
   // where it leaves the rib, widest a third of the way out, and drawn to
   // a point at its tip, with a clean gap to the next.
   float seg=abs(fract(uv.y*PALM_SEG-uv.x*PALM_SLANT)-.5)*2.;
   float x=clamp((uv.x-.04)/.94,0.,1.);
   float w=.86*pow(max(sin(3.1415927*pow(x,.62)),0.),.85)+.10*(1.-x);
   return min(w-seg,.97-.72*uv.x*uv.x+.25);
}
#if !defined(NY_FRAGMENT) || (NY_PASS!=1 && NY_PASS!=8 && NY_PASS!=10)
#ifdef NY_FRAGMENT
vec4 shadowTreeRecord(int slot,ivec2 cell);
float cross2(vec2 a,vec2 b){ return a.x*b.y-a.y*b.x; }
// Projected triangle coverage interpolates the same UVs as the visible ribbon,
// including its raked leaflet gaps. Pixel-sized filtering preserves their mean
// coverage once a gap becomes smaller than a pixel.
float palmShadowTriangle(vec2 p,vec2 a,vec2 b,vec2 c,vec2 ta,vec2 tb,vec2 tc,float blur){
   vec2 ab=b-a,ac=c-a; float det=cross2(ab,ac);
   if(abs(det)<1e-6) return 0.;
   vec2 q=p-a,bc=vec2(cross2(q,ac),cross2(ab,q))/det;
   vec3 weights=vec3(1.-bc.x-bc.y,bc);
   vec3 heights=abs(det)/max(vec3(length(b-c),length(ac),length(ab)),vec3(.001));
   float edge=min(weights.x*heights.x,min(weights.y*heights.y,weights.z*heights.z));
   if(edge< -blur) return 0.;
   vec2 uv=ta+(tb-ta)*bc.x+(tc-ta)*bc.y;
   vec2 db=vec2(ac.y,-ac.x)/det,dc=vec2(-ab.y,ab.x)/det;
   vec2 du=(tb.x-ta.x)*db+(tc.x-ta.x)*dc,dv=(tb.y-ta.y)*db+(tc.y-ta.y)*dc;
   float cutWidth=max(.002,blur*length(PALM_SEG*dv-PALM_SLANT*du));
   float cut=uv.x<=.08 ? 1. : smoothstep(-cutWidth,cutWidth,palmLeaflet(uv));
   float average=uv.x<=.08 ? 1. : clamp(.97-.72*uv.x*uv.x,0.,1.);
   cut=mix(cut,average,smoothstep(.3,.8,cutWidth));
   float sideWidth=max(.002,blur*length(du));
   cut*=1.-smoothstep(.98-sideWidth,.98+sideWidth,uv.x);
   return smoothstep(-blur,blur,edge)*cut;
}
float palmShadow(vec3 receiver,vec2 at,vec2 cell,float rootY,float tall,vec2 slope,float pixel){
   float seed=treeSeed(ivec2(cell)),sway=WIND*(.08+.26*gust(at));
   vec2 lean=treeLean(ivec2(cell),tall,2),wind=treeWind(tall,seed,2,sway);
   float baseY=rootY-receiver.y;
   vec2 crown=at+lean*.8+wind*.10+slope*(baseY+tall*.92),q=receiver.xz-crown;
   float blur=.018+tall*.0045+pixel*.60;
   // Reject the whole swept crown before evaluating its individual fronds.
   float bound=tall*.45*(1.+length(slope))+.4;
   float cover=0.;
   if(dot(q,q)<bound*bound){
      for(int f=0;f<PALM_FRONDS;f++){
         vec2 h=hash2(cell*2.3+float(f)*3.1);
         vec4 shape=palmFrondShape(f,tall,seed,h,sway*3.);
         vec3 end=palmFrondAxis(shape,1.),mid=palmFrondAxis(shape,.5);
         vec2 finish=end.xz+slope*end.y,control=2.*(mid.xz+slope*mid.y)-.5*finish;
         float pad=shape.x*(.30*sqrt(1.+dot(slope,slope))+.12*abs(shape.w))+blur;
         vec2 lo=min(vec2(0),min(finish,control))-pad,hi=max(vec2(0),max(finish,control))+pad;
         if(any(lessThan(q,lo)) || any(greaterThan(q,hi))) continue;
         vec3 a0,l0,r0,up;
         palmFrondSection(shape,0.,a0,l0,r0,up);
         vec2 c0=a0.xz+slope*a0.y,fl0=(a0+l0).xz+slope*(a0+l0).y,fr0=(a0+r0).xz+slope*(a0+r0).y;
         float frondCover=0.;
         for(int j=0;j<PALM_JOINTS;j++){
            float t0=float(j)/float(PALM_JOINTS),t1=float(j+1)/float(PALM_JOINTS);
            vec3 a1,l1,r1;
            palmFrondSection(shape,t1,a1,l1,r1,up);
            vec2 c1=a1.xz+slope*a1.y,fl1=(a1+l1).xz+slope*(a1+l1).y,fr1=(a1+r1).xz+slope*(a1+r1).y;
            vec2 low_=min(min(c0,c1),min(min(fl0,fl1),min(fr0,fr1)))-blur;
            vec2 high_=max(max(c0,c1),max(max(fl0,fl1),max(fr0,fr1)))+blur;
            if(all(greaterThanEqual(q,low_)) && all(lessThanEqual(q,high_)) && baseY+tall*.92+max(a0.y,a1.y)>0.){
               float wing=palmShadowTriangle(q,c0,fl0,fl1,vec2(0,t0),vec2(1,t0),vec2(1,t1),blur);
               wing+=palmShadowTriangle(q,c0,fl1,c1,vec2(0,t0),vec2(1,t1),vec2(0,t1),blur);
               wing+=palmShadowTriangle(q,c0,fr0,fr1,vec2(0,t0),vec2(1,t0),vec2(1,t1),blur);
               wing+=palmShadowTriangle(q,c0,fr1,c1,vec2(0,t0),vec2(1,t1),vec2(0,t1),blur);
               // Add adjoining triangle edges: taking their maximum would
               // draw false half-lit seams down the middle of the shadow.
               frondCover+=wing;
               if(frondCover>=.999) return 1.;
            }
            c0=c1; fl0=fl1; fr0=fr1; a0=a1;
         }
         cover=max(cover,min(frondCover,1.));
      }
   }
   // The stem follows the same eight bent segments, not a straight strip
   // between the foot and crown. Its endpoint stays on the moving fronds.
   vec2 s0=at+slope*baseY;
   for(int j=0;j<8;j++){
      float t0=float(j)/8.,t1=float(j+1)/8.;
      vec2 s1=at+lean*t1*(2.-t1)*.8+wind*.10*t1*t1+slope*(baseY+tall*.92*t1);
      vec2 line=s1-s0; float along=clamp(dot(receiver.xz-s0,line)/max(dot(line,line),.0001),0.,1.);
      float t=mix(t0,t1,along),radius=tall*.017*(1.-.45*t+.7*exp(-t*14.));
      if(baseY+tall*.92*t>0.) cover=max(cover,1.-smoothstep(radius-blur,radius+blur,length(receiver.xz-mix(s0,s1,along))));
      s0=s1;
   }
   return cover;
}
#endif
float treePenumbra(float height,vec2 slope,float pixel){
   // The solar disc opens a penumbra as the caster leaves the receiver.
   // Its ground footprint stretches at low elevation; pixels only filter it.
   return .015+.00465*max(height,0.)*(1.+dot(slope,slope))+.65*pixel;
}
// Test the forward light ray against an ellipsoid. This projects the actual
// height and squash of each crown lobe, and never shades a receiver above it.
float crownShadowVolume(vec3 receiver,vec3 centre,vec3 radii,vec2 slope,float pixel){
   if(centre.y+radii.y<=receiver.y) return 0.;
   vec3 q=(receiver-centre)/radii,ray=vec3(-slope.x,1.,-slope.y)/radii;
   float along=max(-dot(q,ray)/dot(ray,ray),0.);
   vec3 near_=q+ray*along;
   float radius=length(near_);
   float edge=(1.-radius)*max(radius,.001)/max(length((near_/radii).xz),.0001);
   float blur=treePenumbra(along,slope,pixel);
   return smoothstep(-blur,blur,edge);
}
// The projection of a tapered skirt is the union of its horizontal discs.
// Minimise distance to those linearly changing radii analytically, rather
// than replacing all fir tiers with one ground-flat triangular wedge.
float firShadowSkirt(vec3 receiver,vec3 low,vec3 high,float r0,float r1,vec2 slope,float pixel){
   if(high.y<=receiver.y) return 0.;
   float clip=clamp((receiver.y-low.y)/max(high.y-low.y,.001),0.,1.);
   low=mix(low,high,clip); r0=mix(r0,r1,clip);
   vec2 a=low.xz+slope*(low.y-receiver.y),b=high.xz+slope*(high.y-receiver.y);
   vec2 span=b-a,q=receiver.xz-a;
   float len=length(span),dr=r1-r0,t;
   if(len<=abs(dr)+.0001) t=r1>r0 ? 1. : 0.;
   else {
      vec2 axis=span/len; float along=dot(q,axis),side=length(q-axis*along),rate=dr/len;
      t=clamp((along+side*rate/sqrt(max(1.-rate*rate,.0001)))/len,0.,1.);
   }
   float edge=mix(r0,r1,t)-length(q-span*t);
   float blur=treePenumbra(mix(low.y,high.y,t)-receiver.y,slope,pixel);
   return smoothstep(-blur,blur,edge);
}
// One elongated envelope per lower bough, in that bough's own frame. This
// retains the open gaps between sprays without tracing individual leaf cards.
float firBoughShadow(vec3 receiver,vec3 centre,vec3 axis,float reach,float span,float tall,vec2 slope,float pixel){
   vec3 side=normalize(vec3(-axis.z,0,axis.x)),up=cross(side,axis);
   vec3 radii=vec3(reach*.39+tall*.010,reach*.34+tall*.008,span*.68);
   if(centre.y+abs(up.y)*radii.y+abs(axis.y)*radii.z<=receiver.y) return 0.;
   vec3 delta=receiver-centre,direction=vec3(-slope.x,1.,-slope.y);
   vec3 q=vec3(dot(delta,side),dot(delta,up),dot(delta,axis))/radii;
   vec3 ray=vec3(dot(direction,side),dot(direction,up),dot(direction,axis))/radii;
   float along=max(-dot(q,ray)/dot(ray,ray),0.);
   vec3 nearest=q+ray*along;
   float radius=length(nearest);
   vec3 gradient=side*(nearest.x/radii.x)+up*(nearest.y/radii.y)+axis*(nearest.z/radii.z);
   float edge=(1.-radius)*max(radius,.001)/max(length(gradient.xz),.0001);
   float blur=treePenumbra(along,slope,pixel);
   return smoothstep(-blur,blur,edge);
}
float bentStemShadow(vec3 receiver,vec3 root,float tall,float seed,int species,vec2 lean,vec2 wind,vec2 slope,float pixel){
   vec3 a=root; float cover=0.;
   for(int j=0;j<STEPS;j++){
      float t0=float(j)/float(STEPS),t1=float(j+1)/float(STEPS);
      vec2 offset=stemCurve(t1,tall,seed,species,lean,wind);
      vec3 b=root+vec3(offset.x,tall*stemSpan(species)*t1,offset.y);
      vec2 p0=a.xz+slope*(a.y-receiver.y),p1=b.xz+slope*(b.y-receiver.y),line=p1-p0;
      float along=clamp(dot(receiver.xz-p0,line)/max(dot(line,line),.0001),0.,1.);
      float height=mix(a.y,b.y,along)-receiver.y;
      if(height>=0.){
         float t=mix(t0,t1,along),radius=stemRadius(t,tall,species);
         float blur=treePenumbra(height,slope,pixel);
         cover=max(cover,1.-smoothstep(radius-blur,radius+blur,length(receiver.xz-mix(p0,p1,along))));
      }
      a=b;
   }
   return cover;
}
float treeShadow(vec3 receiver,vec2 at,ivec2 cell,float rootY,float tall,int species,vec2 slope,float pixel){
   vec3 root=vec3(at.x,rootY,at.y);
   // Reject the whole swept tree before sampling its curved attachments.
   if(crownShadowVolume(receiver,root+vec3(0,tall*.50,0),vec3(tall*.68,tall*.70,tall*.68),slope,pixel)<=0.) return 0.;
   float seed=treeSeed(cell),sway=WIND*(.08+.26*gust(at));
   vec2 lean=treeLean(cell,tall,species),wind=treeWind(tall,seed,species,sway);
   float cover=0.;
   if(species==3){
      // The whole-tree ray rejection above stays ahead of these twelve
      // shared bough envelopes. Upper whorls and the leader keep their form.
      for(int b=0;b<FIR_BOUGHS && cover<.995;b++){
         vec3 s,m,e; float reach,angle;
         firBough(b,tall,seed,vec2(cell),lean,wind,s,m,e,reach,angle);
         vec3 axis=e-s;
         cover=max(cover,firBoughShadow(receiver,root+m,normalize(axis),reach,length(axis),tall,slope,pixel));
      }
      for(int level=0;level<5 && cover<.995;level++){
         float reach=tall*(.135-.027*float(level));
         float base=.682+.060*float(level)-.10*reach/tall,top=level==4 ? .959 : .744+.060*float(level);
         vec3 low=vec3(0,tall*base,0),high=vec3(0,tall*top,0);
         low.xz+=stemOffset(base,tall,seed,3,lean,wind);
         high.xz+=stemOffset(top,tall,seed,3,lean,wind);
         cover=max(cover,.78*firShadowSkirt(receiver,root+low,root+high,reach*1.10+tall*.012,tall*.012,slope,pixel));
      }
      vec3 tip=vec3(0,tall*.968,0); tip.xz+=stemOffset(.968,tall,seed,3,lean,wind);
      cover=max(cover,.65*crownShadowVolume(receiver,root+tip,vec3(tall*.025,tall*.042,tall*.025),slope,pixel));
   } else {
      int count=1+crownSats(species,seed)+crownLobes(species)+crownBushes(species);
      for(int vol=0;vol<count && cover<.995;vol++){
         vec3 centre,squash; float rad; bool bush;
         crownVolume(vol,tall,seed,vec2(cell),species,lean,wind,centre,rad,squash,bush);
         if(bush) continue;
         // Leaf centres occupy .86 to 1.02 of each ellipsoid. A thin skin
         // accounts for the small folded leaves around that common volume.
         centre.xz+=wind*.035*.95;
         cover=max(cover,crownShadowVolume(receiver,root+centre,rad*(squash+vec3(.08)),slope,pixel));
      }
   }
   if(cover>0.){
      vec2 crown=at+stemOffset(.72,tall,seed,species,lean,wind)+slope*(root.y+tall*.72-receiver.y);
      float gaps=smoothstep(.64,.84,value((receiver.xz-crown)*2.15+seed*27.));
      cover*=1.-.14*gaps*(1.-smoothstep(.10,.38,pixel*2.15));
   }
   // The trunk may extend beyond the canopy. Only nearby rays need all eight
   // actual bent segments; opaque wood does not inherit foliage light gaps.
   // A trunk does not shadow itself by its own segments: projected per
   // segment, that drew a hard step round the stem at every ring. Its own
   // shading already darkens the side turned from the sun.
   float ownT=clamp((receiver.y-root.y)/(tall*stemSpan(species)),0.,1.);
   if(length(receiver.xz-root.xz-stemCurve(ownT,tall,seed,species,lean,wind))<stemRadius(ownT,tall,species)*2.2+.08) return cover;
   vec2 bottom=root.xz+slope*(root.y-receiver.y);
   vec2 end=root.xz+stemCurve(1.,tall,seed,species,lean,wind)+slope*(root.y+tall*stemSpan(species)-receiver.y);
   vec2 span=end-bottom;
   float along=clamp(dot(receiver.xz-bottom,span)/max(dot(span,span),.0001),0.,1.);
   if(length(receiver.xz-mix(bottom,end,along))<tall*.28+pixel)
      cover=max(cover,bentStemShadow(receiver,root,tall,seed,species,lean,wind,slope,pixel));
   return cover;
}
bool shadowHeightInterval(vec2 p,vec2 slope,vec2 low,vec2 high,out float first,out float last){
   first=0.; last=10000.;
   for(int axis=0;axis<2;axis++){
      float d=-slope[axis];
      if(abs(d)<.00001){ if(p[axis]<low[axis] || p[axis]>high[axis]) return false; }
      else {
         float a=(low[axis]-p[axis])/d,b=(high[axis]-p[axis])/d;
         first=max(first,min(a,b)); last=min(last,max(a,b));
      }
   }
   return last>=first;
}
bool cellRecord(ivec2 cell,out vec4 tree_,out vec4 rock_);
// Walk the finite forest along the light ray. Overhead light needs one
// neighbourhood; low light visits only new leading cells of overlapping
// windows. Terrain-height bounds extend the walk where the hill can cast.
float shade(vec3 receiver,vec3 sun){
   vec2 p=receiver.xz;
   vec2 slope=-sun.xz/max(sun.y,.35);
   float ss=max(dot(slope,slope),.0001);
   float pixel=.01,heightSlack=8.5/max(length(slope),.02);
   int table=0;
   #ifdef NY_FRAGMENT
   vec2 projected=p+slope*receiver.y;
   pixel=max(length(dFdx(projected)),length(dFdy(projected)));
   if(TREE_TABLE>0 && TREE_TABLE<=1024) table=TREE_TABLE;
   #endif
   float first,last;
   // On the continents, the drawn window's trees shade receivers near the eye.
   bool farLand=farMask(p)>0.;
   if(farLand){
      if(distance(p,EYE.xz)>110.) return 1.;
      first=0.; last=30.;
   } else if(!shadowHeightInterval(p,slope,ORIGIN-vec2(9.),ORIGIN+vec2(float(COLUMNS),26.)*STEP+9.,first,last)) return 1.;
   // Flat terrain is below 4 m; its tallest crown remains below 18 m.
   // The hill's conservative analytic envelope is below 94 m including trees.
   float limit=max(18.-receiver.y,0.),hillFirst,hillLast;
   if(shadowHeightInterval(p,slope,vec2(-112,24)-vec2(80,102),vec2(-112,24)+vec2(80,102),hillFirst,hillLast)){
      float hillLimit=min(hillLast,94.-receiver.y);
      if(hillLimit>=hillFirst) limit=max(limit,hillLimit);
   }
   if(!farLand) last=min(last,limit);
   if(last<first) return 1.;
   int bands=int(ceil(max(abs(slope.x),abs(slope.y))*(last-first)/6.));
   float lit=1.; ivec2 previous=ivec2(100000);
   // The finite 34 by 26 forest spans fewer than 52 six-metre advances.
   for(int band=0;band<=64;band++){
      if(band>bands) break;
      float height=mix(first,last,bands==0 ? 0. : float(band)/float(bands));
      ivec2 base=ivec2(floor((p-slope*height-ORIGIN)/STEP));
      if(all(equal(base,previous))) continue;
      for(int y=-1;y<2;y++) for(int x=-1;x<2;x++){
         ivec2 id=base+ivec2(x,y);
         if(all(lessThanEqual(abs(id-previous),ivec2(1)))) continue;
         bool home=homeCell(id);
         if(!home && !farLand) continue;
         // Placement and the exact triangle attachment height are immutable.
         // A tiny shared table rejects empty cells before any terrain noise.
         vec4 record=vec4(0);
         #ifdef NY_FRAGMENT
         if(table>0 && home){
            record=shadowTreeRecord(table-1,id);
            if(record.x<.5) continue;
         }
         #endif
         vec2 at=treePoint(id),delta=p-at;
         float along=clamp(dot(delta,slope)/ss,first,last);
         vec2 gap=delta-slope*along;
         if(dot(gap,gap)>72.25) continue;
         float rootY,tall; int species;
         if(table>0 && home){
            rootY=record.y; tall=record.z; species=int(record.w+.5);
            if(receiver.y+along-heightSlack>rootY+1.25*tall) continue;
         } else if(!home){
            vec4 rt,rr;
            if(cellRecord(id,rt,rr)){
               if(rt.z<.5) continue;
               rootY=rt.x; tall=rt.y; species=int(rt.z+.5)-1;
            } else {
               if(!treeAt(id,at,tall,species)) continue;
               rootY=shape(at,3u)-.12;
            }
            if(receiver.y+along-heightSlack>rootY+1.25*tall) continue;
         } else {
            // Preserve procedural rendering when no native table is available.
            float hill=massif(at),ceiling=18.+hill*(5.+72.*hill);
            if(receiver.y+along-heightSlack>ceiling) continue;
            if(!treeAt(id,at,tall,species)) continue;
            rootY=meshGround(at)-.12;
         }
         float cover=0.;
         if(species==2){
            #ifdef NY_FRAGMENT
            cover=palmShadow(receiver,at,vec2(id),rootY,tall,slope,pixel);
            #endif
         } else cover=treeShadow(receiver,at,id,rootY,tall,species,slope,pixel);
         lit*=1.-.70*cover;
      }
      previous=base;
   }
   return lit;
}
#endif

// Ground and grass darken in a soft ring where a boulder meets them.
#if !defined(NY_FRAGMENT) || NY_PASS==0 || NY_PASS==2 || NY_PASS==3
float rockShade(vec2 p){
   ivec2 base=ivec2(floor((p-ORIGIN)/STEP)); float lit=1.;
   for(int y=-1;y<2;y++) for(int x=-1;x<2;x++){
      ivec2 cell=base+ivec2(x,y);
      if(cellHash(cell,34u)>=.29) continue;
      vec2 at=ORIGIN+(vec2(cell)+.1+.8*vec2(cellHash(cell,31u),cellHash(cell,32u)))*STEP;
      float reach=(.37+2.23*cellHash(cell,33u))*1.9;
      if(dot(p-at,p-at)>reach*reach) continue;
      vec2 q; float size;
      if(!rockAt(cell,q,size)) continue;
      float d=length((p-q)/vec2(1.15,1.))/size;
      lit*=1.-.55*(1.-smoothstep(.72,1.55,d));
   }
   return lit;
}
#endif
// Shadows of clouds drift over land and water.
float overcast(vec2 p){ return 1.-.42*smoothstep(.50,.72,value(p*.0125-vec2(.80,.42)*TIME*.022)*.7+value(p*.034-vec2(.80,.42)*TIME*.04)*.3); }
// Gusts cross the field as long soft fronts with ripples inside them.
float weatherGust(vec2 p,float seconds);
float gust(vec2 p){ return weatherGust(p,TIME); }

// Bare earth reaches out from the footings in uneven bites: the extra
// distance, never negative, so blades never move onto a deck.
float trodden(vec2 p){
   return .95*max(0.,value(p*.55+4.)-.32)+.30*value(p*2.3+1.7);
}

// Bare clearings in the meadow: trodden earth and gravel in soft patches
// some 30 m across, kept off the built plots, the hills and the beach.
// Blades thin out over them, the ground shows gravel and the props pass
// strews them with sticks and stones.
float clearing(vec2 p,float o,float m,float e){
   if(o<10. || m>.02 || e>=28.) return 0.;
   float n=value(p*.031+vec2(17.,5.))*.75+value(p*.11+3.)*.25;
   return smoothstep(.62,.72,n)*smoothstep(10.,16.,o)*(1.-smoothstep(20.,28.,e));
}
// ---- Island probe GI ------------------------------------------------------
// A terrain-following grid of irradiance probes around the eye: 40 x 40
// columns 3 m apart, five heights above the ground. A compute pass traces
// rays from each probe through the foliage (one crown ellipsoid per tree,
// treated as a participating medium), the terrain and the sky; light
// arriving at foliage and ground is the sun through the crowns plus the
// previous probe irradiance, so bounces accumulate over frames. Each probe
// stores L1 spherical harmonics of incoming radiance per colour channel.
// Layout (vec4): probes x4 [R, G, B, (column x, column z, valid, ground)],
// then two per tree cell: (centre, present), (radii, species).
layout(buffer_reference,std430,buffer_reference_align=16) buffer ProbeGrid { vec4 v[]; };
const int GI_N=40,GI_L=5,GI_PROBES=GI_N*GI_N*GI_L,GI_TREES=GI_PROBES*4;
const float GI_SPACE=3.;
// The template capture (mode 95) paints its trees without probe GI, so a
// template carries the painted crown occlusion, not one place's sunlight.
bool NO_GI=false;
bool giReady();
// Placement records for the open world's cells (compute mode 96, filled
// once a frame): a 112 x 112 window of the 8 m lattice around the eye, two
// vec4 a cell: (foot height, tree height, species + 1 or 0, -) and
// (boulder size or 0, -, -, -). Draws read these instead of repeating the
// placement tests per vertex. The island's own cells are never recorded.
const int CELL_WINDOW=112,CELL_RECS=GI_TREES+884*2;
ivec2 cellBase(){ return ivec2(floor((EYE.xz-ORIGIN)/STEP))-CELL_WINDOW/2; }
bool cellRecord(ivec2 cell,out vec4 tree_,out vec4 rock_){
   tree_=vec4(0); rock_=vec4(0);
   if(!giReady()) return false;
   ivec2 r=cell-cellBase();
   if(any(lessThan(r,ivec2(0))) || any(greaterThanEqual(r,ivec2(CELL_WINDOW)))) return false;
   ProbeGrid G=ProbeGrid(pc.probes);
   int at=CELL_RECS+(r.y*CELL_WINDOW+r.x)*2;
   tree_=G.v[at]; rock_=G.v[at+1];
   return rock_.z>.5 && int(tree_.w)==cell.x && int(rock_.y)==cell.y;
}
// Far-tree LOD from the mesh optimizer (compute/tree_lod.ny). Mode 95
// captures every species' real tree (TPL_VARIANTS each, 10 m tall, no wind)
// into TPL_RAW; the CPU simplifies them once (meshopt simplify_sloppy for
// bark and palm fronds, fewer and larger leaf cards) into two levels at
// TPL_VERTS, with one indirect draw command per template level at TPL_CMDS
// (vertexCount, instanceCount, firstVertex, firstInstance). Mode 96 then
// appends each visible far tree to its command's instances (two vec4:
// root and height, cell and yaw) and pass 17 draws them.
const int TPL_SPECIES=5,TPL_VARIANTS=3,TPL_LODS=2,TPL_DRAWS=TPL_SPECIES*TPL_VARIANTS*TPL_LODS;
const int TPL_INST_CAP=1024;
const float TPL_TALL=10.;
const int TPL_FLAG=CELL_RECS+CELL_WINDOW*CELL_WINDOW*2,TPL_CMDS=TPL_FLAG+1,
   TPL_INST=TPL_CMDS+32,TPL_VERTS=TPL_INST+32*TPL_INST_CAP*2,TPL_VERT_CAP=98304,
   TPL_RAW=TPL_VERTS+TPL_VERT_CAP*3,
   FRAME_SKY=TPL_RAW+TPL_SPECIES*TPL_VARIANTS*4152*3;
// Chlorophyll-style 3-tier voxel forest: 15 templates (5 species x 3 variants)
// of 32 x 40 x 32 2-bit voxels (0=empty, 1=bark, 2=inner leaf, 3=outer leaf),
// about 0.39 m cells on a 10 m tree. Each template is 2560 uint32 = 640 vec4
// (150 KB for all 15). VOX_VEC4 must match compute/blades.ny.
const int VOX_W=32,VOX_H=40,VOX_VEC4=VOX_W*VOX_H*VOX_W/64,VOX_FAR_CAP=2048,VOX_MERGED_CAP=16384;
const int VOX_FLAG=FRAME_SKY+6,
   VOX_TEMPLATES=VOX_FLAG+1,
   VOX_FAR_CMDS=VOX_TEMPLATES+TPL_SPECIES*TPL_VARIANTS*VOX_VEC4,
   VOX_MERGED_CMDS=VOX_FAR_CMDS+1,
   VOX_FAR_INST=VOX_MERGED_CMDS+1,
   VOX_MERGED_INST=VOX_FAR_INST+VOX_FAR_CAP*2,
   GI_VOX_TREES=VOX_MERGED_INST+VOX_MERGED_CAP*2;
bool giReady(){ return !NO_GI && pc.probes!=uvec2(0) && ProbeGrid(pc.probes).v[FRAME_SKY+2].w<1.5; }
layout(buffer_reference,std430,buffer_reference_align=16) buffer TreeDraws { uint d[]; };
TreeDraws treeDraws(){
   uint off=uint(TPL_CMDS)*16u,lo=pc.probes.x+off;
   return TreeDraws(uvec2(lo,pc.probes.y+(lo<pc.probes.x ? 1u : 0u)));
}
TreeDraws voxFarDraw(){
   uint off=uint(VOX_FAR_CMDS)*16u,lo=pc.probes.x+off;
   return TreeDraws(uvec2(lo,pc.probes.y+(lo<pc.probes.x ? 1u : 0u)));
}
TreeDraws voxMergedDraw(){
   uint off=uint(VOX_MERGED_CMDS)*16u,lo=pc.probes.x+off;
   return TreeDraws(uvec2(lo,pc.probes.y+(lo<pc.probes.x ? 1u : 0u)));
}
bool treeTemplates(){ return giReady() && ProbeGrid(pc.probes).v[TPL_FLAG].x>.5; }
bool voxelTreesReady(){ return giReady() && ProbeGrid(pc.probes).v[VOX_FLAG].x>.5; }
uint sampleTreeVoxel(int tplIdx,ivec3 p){
   if(tplIdx<0 || tplIdx>=TPL_SPECIES*TPL_VARIANTS || p.x<0 || p.y<0 || p.z<0 || p.x>=VOX_W || p.y>=VOX_H || p.z>=VOX_W) return 0u;
   int bitIdx=((p.y*VOX_W+p.z)*VOX_W+p.x)*2;
   int wordIdx=bitIdx>>5,shift=bitIdx&31;
   vec4 pack=ProbeGrid(pc.probes).v[VOX_TEMPLATES+tplIdx*VOX_VEC4+(wordIdx>>2)];
   int comp=wordIdx&3;
   uint w=comp==0 ? floatBitsToUint(pack.x) : comp==1 ? floatBitsToUint(pack.y) : comp==2 ? floatBitsToUint(pack.z) : floatBitsToUint(pack.w);
   return (w>>uint(shift))&3u;
}
vec3 voxWorldToLocal(vec3 rel,float yaw){
   float c=cos(yaw),s=sin(yaw);
   return vec3(c*rel.x-s*rel.z,rel.y,s*rel.x+c*rel.z);
}
vec3 voxLocalToWorld(vec3 q,float yaw){
   float c=cos(yaw),s=sin(yaw);
   return vec3(c*q.x+s*q.z,q.y,-s*q.x+c*q.z);
}
float giHeight(int l){ return l==0 ? .4 : l==1 ? 2.2 : l==2 ? 4.8 : l==3 ? 8.5 : 14.; }
// Continuous layer coordinate for a height above the ground.
float giLayerAt(float lift){
   if(lift<2.2) return clamp((lift-.4)/1.8,0.,1.);
   if(lift<4.8) return 1.+(lift-2.2)/2.6;
   if(lift<8.5) return 2.+(lift-4.8)/3.7;
   return min(3.+(lift-8.5)/5.5,4.);
}
// Column to ring slot. GLSL leaves % undefined below zero (some GL drivers
// take it as unsigned), so the floor is taken by hand.
ivec2 giWrap(ivec2 c){ return c-ivec2(floor((vec2(c)+.5)/float(GI_N)))*GI_N; }
int giSlot(ivec2 column,int layer){
   int l=clamp(layer,0,4);
   ivec2 m=giWrap(column);
   return ((l*GI_N+m.y)*GI_N+m.x)*4;
}
// Irradiance over pi (what multiplies albedo) for a normal, from the
// probes around p. weight is zero outside the grid or before it fills.
#if !defined(NY_FRAGMENT) || NY_PASS!=1
vec3 giIrradiance(vec3 p,float lift,vec3 n,out float weight){
   ProbeGrid G=ProbeGrid(pc.probes);
   vec2 g=p.xz/GI_SPACE-.5,f=fract(g); ivec2 b=ivec2(floor(g));
   float lc=giLayerAt(lift); int l0=int(min(floor(lc),3.)); float fl=clamp(lc-float(l0),0.,1.);
   vec4 sr=vec4(0),sg=vec4(0),sb=vec4(0); weight=0.;
   for(int i=0;i<8;i++){
      ivec2 c=b+ivec2(i&1,(i>>1)&1); int l=l0+(i>>2);
      float w=((i&1)==1 ? f.x : 1.-f.x)*(((i>>1)&1)==1 ? f.y : 1.-f.y)*((i>>2)==1 ? fl : 1.-fl);
      if(w<=0.) continue;
      int at=giSlot(c,l);
      vec4 meta=G.v[at+3];
      if(meta.z<.5 || ivec2(meta.xy)!=c) continue;
      sr+=G.v[at]*w; sg+=G.v[at+1]*w; sb+=G.v[at+2]*w; weight+=w;
   }
   if(weight<=0.) return vec3(0);
   sr/=weight; sg/=weight; sb/=weight;
   // Cosine-lobe convolution of L1 harmonics: pi*Y00 and 2pi/3*Y1, over pi.
   vec4 k=vec4(.886227,1.023328*n.x,1.023328*n.y,1.023328*n.z)/3.14159265;
   return max(vec3(dot(sr,k),dot(sg,k),dot(sb,k)),vec3(0));
}
void giIrradianceDual(vec3 p,float lift,vec3 n,out vec3 front,out vec3 back,out float weight){
   ProbeGrid G=ProbeGrid(pc.probes);
   vec2 g=p.xz/GI_SPACE-.5,f=fract(g); ivec2 b=ivec2(floor(g));
   float lc=giLayerAt(lift); int l0=int(min(floor(lc),3.)); float fl=clamp(lc-float(l0),0.,1.);
   vec4 sr=vec4(0),sg=vec4(0),sb=vec4(0); weight=0.;
   for(int i=0;i<8;i++){
      ivec2 c=b+ivec2(i&1,(i>>1)&1); int l=l0+(i>>2);
      float w=((i&1)==1 ? f.x : 1.-f.x)*(((i>>1)&1)==1 ? f.y : 1.-f.y)*((i>>2)==1 ? fl : 1.-fl);
      if(w<=0.) continue;
      int at=giSlot(c,l);
      vec4 meta=G.v[at+3];
      if(meta.z<.5 || ivec2(meta.xy)!=c) continue;
      sr+=G.v[at]*w; sg+=G.v[at+1]*w; sb+=G.v[at+2]*w; weight+=w;
   }
   if(weight<=0.){ front=vec3(0); back=vec3(0); return; }
   float invW=1./weight; sr*=invW; sg*=invW; sb*=invW;
   vec4 k0=vec4(.886227,0.,0.,0.)/3.14159265;
   vec4 k1=vec4(0.,1.023328*n.x,1.023328*n.y,1.023328*n.z)/3.14159265;
   vec3 c0=vec3(dot(sr,k0),dot(sg,k0),dot(sb,k0));
   vec3 c1=vec3(dot(sr,k1),dot(sg,k1),dot(sb,k1));
   front=max(c0+c1,vec3(0));
   back=max(c0-c1,vec3(0));
}
#endif
// Foliage density at x from the 3 x 3 tree cells: uses the exact baked
// voxel canopy grid when Chlorophyll voxel trees are active, else ellipsoids.
#if !defined(NY_FRAGMENT) || NY_PASS==0 || NY_PASS==4
float giFoliage(vec3 x){
   vec2 q=(x.xz-ORIGIN)/STEP; ivec2 c0=ivec2(floor(q));
   if(c0.x < -1 || c0.y < -1 || c0.x > COLUMNS || c0.y > 26) return 0.;
   ProbeGrid G=ProbeGrid(pc.probes);
   bool useVox=G.v[VOX_FLAG].x>.5;
   float sigma=0.;
   for(int j=-1;j<=1;j++) for(int i=-1;i<=1;i++){
      ivec2 c=c0+ivec2(i,j);
      if(c.x<0 || c.y<0 || c.x>=COLUMNS || c.y>=26) continue;
      if(useVox){
         int va=GI_VOX_TREES+(c.y*COLUMNS+c.x)*2;
         vec4 v0=G.v[va],v1=G.v[va+1];
         if(v1.w<.5 || v0.w<=.1) continue;
         vec3 lp=voxWorldToLocal(x-v0.xyz,v1.y)/v0.w;
         if(abs(lp.x)>.62 || abs(lp.z)>.62 || lp.y<-.06 || lp.y>1.08) continue;
         ivec3 gc=ivec3(
            int(clamp((lp.x/1.24+.5)*float(VOX_W),0.,float(VOX_W-1))),
            int(clamp(((lp.y+.06)/1.14)*float(VOX_H),0.,float(VOX_H-1))),
            int(clamp((lp.z/1.24+.5)*float(VOX_W),0.,float(VOX_W-1)))
         );
         uint mat=sampleTreeVoxel(int(v1.x+.5),gc);
         if(mat==1u) sigma+=1.25;
         else if(mat>=2u) sigma+=0.72;
      } else {
         int at=GI_TREES+(c.y*COLUMNS+c.x)*2;
         vec4 centre=G.v[at];
         if(centre.w<.5) continue;
         float r=length((x-centre.xyz)/G.v[at+1].xyz);
         sigma+=1.-smoothstep(.80,1.,r);
      }
   }
   return useVox ? sigma : sigma*.55;
}
// Sun transmittance through the crowns above x (Beer-Lambert along the ray).
float giSunThrough(vec3 x,vec3 sun){
   float up=max(sun.y,.18),reach=min(22./up,60.),depth=0.;
   for(int i=0;i<6;i++){
      float t=reach*(float(i)+.5)/6.;
      depth+=giFoliage(x+sun*t)*reach/6.;
   }
   return exp(-depth);
}
#endif
float snowCover(vec2 p,float y){
   if(y<158.) return 0.;
   // A broad snow line with smaller pockets where wind piles up drifts.
   float drift=value(p*.008)*32.+value(p*.043+4.)*9.-20.5;
   return smoothstep(183.,236.,y-SEA+drift);
}
vec3 turf(vec2 p){
   // Share the same pigment under the blades and across the far rings.
   // Cool clover in the hollows, sage on the open slopes, dry seed heads.
   float patchA=value(p*.135),field=value(p*.027+3.),leaf=value(p*.58+7.);
   float hollow=grassHollow(p);
   float green=smoothstep(.15,.88,.62*patchA+.26*field+.12*leaf);
   vec3 col=mix(vec3(.034,.091,.050),vec3(.129,.204,.062),green);
   col=mix(col,vec3(.030,.088,.054),hollow*.46);
   float straw=smoothstep(.49,.86,field*.78+leaf*.22)*(1.-.78*hollow);
   float seedHeads=smoothstep(.55,.93,leaf)*smoothstep(.42,.79,patchA);
   return mix(col,vec3(.246,.194,.079),straw*.55+seedHeads*.19);
}
#ifdef NY_VERTEX
// display.glsl's constant, which the vertex and compute stages do not
// include, for air.glsl's sun orbit and sky radiance.
const vec3 OVERCAST_RADIANCE=vec3(.49,.57,.60);
#include "air.glsl"
#ifdef NY_BLADES
// The blade cull compute pass reuses the vertex code: outputs become
// private globals and the invocation stands in for the vertex number.
vec3 vPos; vec3 vNormal; vec4 vTint; vec2 vCard; vec4 vBlade; vec3 vGrassTurf; vec4 vGrassGI; vec4 nyPosition;
#define gl_Position nyPosition
#define gl_VertexIndex int(gl_GlobalInvocationID.x)
#define gl_InstanceIndex 0
#elif defined(NY_BLOCK_WORLD)
vec3 vPos; vec3 vNormal; vec4 vTint; vec2 vCard; vec4 vBlade; vec3 vGrassTurf; vec4 vGrassGI;
layout(location=0) out vec4 landColor;
layout(location=1) out vec2 landUV;
layout(location=2) out vec3 landNormal;
layout(location=3) flat out uint landTex;
layout(location=4) out vec3 landPos;
layout(location=5) out vec4 landTangent;
layout(location=6) out vec2 landUV2;
layout(location=7) flat out int landPart;
// The turf at a point: the ground, or the island over it when the eye is up
// there. False on rock, sand, snow and water. The streamed column carries
// what grows on it in the tenths of its window number.
bool landTurf(vec2 p,out float y){
   y=0.;
   int id=int((raw.w[16]>>17)&4095u)-1;
   if(id<0) return false;
   int wide=textureSize(landTextures[nonuniformEXT(uint(id))],0).x;
   ivec2 c=ivec2(floor(p*2.)),turn=ivec2(floor(vec2(c)/float(wide))),q=c-turn*wide;
   vec4 column=texelFetch(landTextures[nonuniformEXT(uint(id))],q,0);
   int copy=int(column.a+.5),grows=int((column.a-float(copy))*10.+.5);
   if(copy!=((turn.x&15)|((turn.y&15)<<4))) return false;
   bool above=(grows&2)!=0 && ((grows&1)==0 || abs(column.b-8.-EYE.y)<abs(column.r-8.-EYE.y));
   float h=above ? column.b : column.r;
   if(fract((column.a-float(copy))*10.+.05)>.25){
      // Smooth land: between the middles of the four nearest columns.
      vec2 u=p*2.-.5,f=fract(u); ivec2 b=ivec2(floor(u)); vec4 k;
      for(int i=0;i<4;i++){
         ivec2 e=b+ivec2(i&1,i>>1); e-=ivec2(floor(vec2(e)/float(wide)))*wide;
         vec4 t=texelFetch(landTextures[nonuniformEXT(uint(id))],e,0);
         k[i]=above ? t.b : t.r; if(abs(k[i]-h)>6.) k[i]=h;
      }
      h=mix(mix(k.x,k.y,f.x),mix(k.z,k.w,f.x),f.y)-.02;
   }
   y=h-8.;
   return above || (grows&1)!=0;
}
#else
layout(location=0) out vec3 vPos;
layout(location=1) out vec3 vNormal;
layout(location=2) out vec4 vTint;      // hue seed, height along, occlusion, kind
layout(location=3) out vec2 vCard;
layout(location=4) flat out vec4 vBlade;
layout(location=5) flat out vec3 vGrassTurf;
layout(location=6) out vec4 vGrassGI;
#endif
const vec2 CORNER[6]=vec2[6](vec2(-1,-1),vec2(1,-1),vec2(1,1),vec2(-1,-1),vec2(1,1),vec2(-1,1));
// Key light direction for vertex-side GI terms (the moon at night).
vec3 giSunDir(){ vec3 d=skySun(pc.sunKey); return d.y< -.10 ? skyMoon(pc.sunKey) : d; }
// Real sun transmittance through the crowns for foliage vertices, or the
// painted occlusion when probe GI is off.
float foliageLight(vec3 q,float painted){ return giReady() ? giSunThrough(q,giSunDir()) : painted; }
// Cells of the 8 m lattice in a square window around the eye.
const int TREE_WINDOW=36,ROCK_WINDOW=40;
ivec2 windowCell(int id,int w){ return ivec2(floor((EYE.xz-ORIGIN)/STEP))-w/2+ivec2(id%w,id/w); }
void drop(){ gl_Position=vec4(2,2,2,1); vPos=vec3(0); vNormal=vec3(0,1,0); vTint=vec4(0); vCard=vec2(0); vBlade=vec4(-1.,1.,1.,0.); vGrassTurf=vec3(0); vGrassGI=vec4(0); }
void emit(vec3 p){
   vPos=p; gl_Position=pc.vp*vec4(p,1);
}
bool hidden(vec3 p,float r){
   vec3 d=p-EYE; float along=dot(d,FORWARD);
   return along<-r || dot(d,d)-along*along>pow(max(along,0.)*1.75+r*2.,2.);
}
// Reject a vertical column by projecting its two ends. With no camera roll a
// vertical world segment projects monotonically in x and y, so both ends
// outside the same edge is a conservative off-screen test that needs no
// terrain height sample. `margin` covers the plant width/lean.
bool columnHidden(vec2 p,float lo,float hi,float margin){
   vec4 a=pc.vp*vec4(p.x,lo,p.y,1.),b=pc.vp*vec4(p.x,hi,p.y,1.);
   if(a.w<=0. && b.w<=0.) return true;
   if(a.w>0. && b.w>0.){
      vec2 na=a.xy/a.w,nb=b.xy/b.w;
      if((na.x < -margin && nb.x < -margin) || (na.x > margin && nb.x > margin)) return true;
      if((na.y < -margin && nb.y < -margin) || (na.y > margin && nb.y > margin)) return true;
   }
   return false;
}
// A boulder's footprint (rock() below): blades stay off its faces. The
// cheap hash test rejects 71% of cells before the full placement check.
bool onRock(vec2 p){
   ivec2 base=ivec2(floor((p-ORIGIN)/STEP));
   for(int y=-1;y<2;y++) for(int x=-1;x<2;x++){
      ivec2 cell=base+ivec2(x,y);
      if(cellHash(cell,34u)>=.29) continue;
      vec2 at=ORIGIN+(vec2(cell)+.1+.8*vec2(cellHash(cell,31u),cellHash(cell,32u)))*STEP;
      float s=cellHash(cell,33u),reach=(.37+2.23*s)*1.1;
      if(dot(p-at,p-at)>reach*reach) continue;
      vec2 q; float size;
      if(!rockAt(cell,q,size)) continue;
      // Rocks sit .21 of their size deep: the footprint is a bit narrower
      // than their widest girth, and a few blades crowd the edge.
      if(length((p-q)/vec2(1.15,1.))<size*(.80+.14*hash(p*3.1))) return true;
   }
   return false;
}
void water(){
   // The water keeps its radial mesh and animated swells. Its last row
   // encloses the fixed bed even from an offset or elevated camera.
   const int SECTORS=224;
   int quad=gl_VertexIndex/6,ring=quad/SECTORS,sector=quad%SECTORS;
   vec2 c=CORNER[gl_VertexIndex%6]*.5+.5;
   float r=.9*(exp((float(ring)+c.y)/float(CELLS)*9.2)-1.);
   float a=(float(sector)+c.x)/float(SECTORS)*6.2831853;
   vec2 centre=floor(EYE.xz/4.)*4.;
   if(float(ring)+c.y>=float(CELLS)){
      float bedReach=length(vec2(LAND_INTERIOR)+vec2(9000.));
      r=max(16000.,(length(centre-LAND_MIN-vec2(LAND_INTERIOR))+bedReach+16.)/cos(3.14159265/float(SECTORS)));
   }
   vec2 p=centre+r*vec2(sin(a),cos(a));
   vNormal=vec3(0,1,0); vTint=vec4(0,0,1,5); vCard=vec2(0);
   emit(vec3(p.x,SEA+swellField(p).x,p.y));
}
// The one terrain, island and continents alike: camera-centred rings of
// 96 or 192 cells per side, 1 m around the eye (the lattice meshGround follows, and
// the collision mesh's diagonal), doubling per ring out to 6.14 km. The outer
// fifth of each ring eases to the next ring's surface, so rings meet with
// no cracks and nothing pops as the eye moves.
// Gather the footprint once for both the silhouette and its normal.
// Sample the parent with the identical filter during a transition.
vec3 terrainPatch(vec2 p,int level){
   float h=shape(p,uint(clamp(7-level,3,6)));
   if(level<3 || h<=4.) return vec3(h,0,0);
   float radius=max(12.,exp2(float(level))*.75);
   vec2 slope=vec2(0);
   float mean=0.;
   for(int i=0;i<4;i++){
      vec2 d=vec2(i<2 ? .8 : -.8,(i==0 || i==3) ? .6 : -.6);
      float sampleY=shape(p+d*radius,3u);
      mean+=.25*sampleY;
      slope+=d*(sampleY-h);
   }
   // Ignore sub-cell ridges at long range, retain the exact near
   // collision heights and the existing shoreline.
   float weight=smoothstep(8.,32.,h)*smoothstep(3.,6.,float(level));
   return vec3(mix(h,mean,.65*weight),slope*smoothstep(4.,16.,h)/(radius*vec2(2.56,1.44)));
}
void terrain(){
   const int LEVELS=7;
#ifdef NY_TERRAIN_INDEXED
   const int INNER_VERTS=3*97*97;
   int level,vi,G;
   if(gl_VertexIndex<INNER_VERTS){
      G=96;
      level=gl_VertexIndex/(97*97);
      vi=gl_VertexIndex%(97*97);
   } else {
      int rel=gl_VertexIndex-INNER_VERTS;
      G=192;
      level=3+rel/(193*193);
      vi=rel%(193*193);
   }
   if(level>=LEVELS){ drop(); return; }
   int V=G+1,vx=vi%V,vz=vi/V;
   float s=exp2(float(level)),half_=float(G/2)*s;
   vec2 centre=floor(EYE.xz/(2.*s)+.5)*2.*s;
   vec2 p=centre+vec2(vx-G/2,vz-G/2)*s;
#else
   const vec2 TRI[6]=vec2[6](vec2(0,0),vec2(1,0),vec2(0,1),vec2(1,0),vec2(1,1),vec2(0,1));
   const int INNER=3*96*96;
   int quad=gl_VertexIndex/6;
   int G=quad<INNER ? 96 : 192;
   int indexInBand=quad<INNER ? quad : quad-INNER;
   int level=indexInBand/(G*G)+(quad<INNER ? 0 : 3),q=indexInBand%(G*G);
   if(level>=LEVELS){ drop(); return; }
   float s=exp2(float(level)),half_=float(G/2)*s;
   vec2 centre=floor(EYE.xz/(2.*s)+.5)*2.*s;
   vec2 lo=centre+vec2(q%G-G/2,q/G-G/2)*s,hi=lo+s;
   if(level>0){
      float si=s*.5; vec2 ci=floor(EYE.xz/(2.*si)+.5)*2.*si,r=vec2(float(level==3 ? 48 : G/2)*si);
      if(all(greaterThanEqual(lo,ci-r)) && all(lessThanEqual(hi,ci+r))){ drop(); return; }
   }
   // Bound the entire cell against each homogeneous side plane.
   // A pitch-down view can include ground behind the horizontal eye.
   vec2 mid=(lo+hi)*.5;
   float ceiling=length(mid)+s<950. ? 96. : 322.;
   vec3 ext=vec3(.5*s,.5*ceiling+17.,.5*s);
   vec4 clip=pc.vp*vec4(mid.x,.5*ceiling-1.,mid.y,1.);
   vec4 radius=abs(pc.vp[0])*ext.x+abs(pc.vp[1])*ext.y+abs(pc.vp[2])*ext.z;
   if(clip.w+radius.w<=0. || any(greaterThan(abs(clip.xy)-radius.xy,vec2(clip.w+radius.w)))){ drop(); return; }
   vec2 p=mix(lo,hi,TRI[gl_VertexIndex%6]);
#endif
   vec3 surface=terrainPatch(p,level);
   vec2 a=abs(p-EYE.xz)/half_;
   float morph=level<LEVELS-1 ? smoothstep(.67,.95,max(a.x,a.y)) : 0.;
   if(morph>0.){
      // A child is a parent corner or an edge midpoint. For a diagonal
      // use the actual B-C pair. Blend the normal with the same weights.
      float S=2.*s;
      vec2 b=floor(p/S)*S,w=p-b;
      vec3 parent=terrainPatch(b+vec2(2.*w.x,0),level+1);
      if(any(notEqual(w,vec2(0)))){
         parent=.5*(parent+terrainPatch(b+vec2(0,2.*w.y),level+1));
      }
      surface=mix(surface,parent,morph);
   }
   float h=surface.x;
   // Sky visibility of the terrain itself: the mean elevation angle of
   // the surrounding ground over two radii and six directions. Hollows
   // and valley floors lose sky light; ridges and crests keep all of it.
   // Only the near rings carry it; the third fades it out before the fourth.
   float visible=1.;
   vec2 slope=vec2(0.);
   if(level<3){
      float rise=0.;
      for(int i=0;i<3;i++){
         float t=float(i)*2.0943951+.35;
         vec2 d=vec2(cos(t),sin(t));
         float pitch=(shape(p+d*7.,3u)-h)/7.;
         // Three directions 120 degrees apart recover the broad gradient
         // from the visibility taps without extra height queries.
         slope+=d*pitch*(2./3.);
         rise+=max(0.,pitch)*.6+max(0.,(shape(p+d*22.,3u)-h)/22.)*.4;
      }
      visible=mix(1.-clamp(rise/3.*1.6,0.,.70),1.,level==2 ? morph : 0.);
      if(level==2) slope=mix(slope,surface.yz,morph);
   } else slope=surface.yz;
   vNormal=normalize(vec3(-slope.x,1.,-slope.y)); vTint=vec4(0,visible,1,0); vCard=vec2(0);
   emit(vec3(p.x,h,p.y));
}
// A small plant in 72 vertices: triangular stem, five folded petals,
// raised pollen cone and three alternating leaves. Its frame follows the
// stem and seed, never the camera, so the flower has depth from every view.
void wildflower(int k,vec3 root,float tall,float radius,float seed,vec2 sway,float lod){
   if(k>=72){ drop(); return; }
   vec3 top=vec3(sway.x*tall,tall*(1.-.16*dot(sway,sway)),sway.y*tall);
   vec3 axis=normalize(top),u=normalize(vec3(axis.y,-axis.x,0)),v=cross(u,axis);
   float turn=seed*6.2831853;
   vec3 q,n; vec2 uv=vec2(0); float kind=16.,part=0.;
   if(k<18){
      vec2 c=CORNER[k%6]*.5+.5;
      float a=(float(k/6)+c.x)*2.0943951+turn;
      n=u*cos(a)+v*sin(a);
      q=top*c.y+n*(.0028+.0012*seed)*(1.-.28*c.y);
      uv=vec2(a,c.y);
   } else if(k<48){
      int petal=(k-18)/6,corner=(k-18)%6;
      float a=turn+float(petal)*1.25663706;
      vec3 radial=u*cos(a)+v*sin(a),side=-u*sin(a)+v*cos(a);
      float r=radius*(.94+.10*sin(seed*31.+float(petal)*2.3));
      vec3 A=top+radial*r*.14-axis*r*.05;
      vec3 B=top+radial*r*.56-side*r*.34+axis*r*.16;
      vec3 C=top+radial*r+axis*r*.29;
      vec3 D=top+radial*r*.56+side*r*.34+axis*r*.16;
      if(corner==0 || corner==3){ q=A; uv=vec2(0,0); }
      else if(corner==1){ q=B; uv=vec2(-1,.55); }
      else if(corner==2 || corner==4){ q=C; uv=vec2(0,1); }
      else { q=D; uv=vec2(1,.55); }
      n=normalize(corner<3 ? cross(B-A,C-A) : cross(C-A,D-A));
      if(dot(n,axis)<0.) n=-n;
      n=normalize(n+axis*.35);
      kind=15.; part=float(petal)/5.;
   } else if(k<63){
      int petal=(k-48)/3,corner=(k-48)%3;
      float a=turn+float(petal)*1.25663706,b=a+1.25663706;
      vec3 A=top+axis*radius*.24;
      vec3 B=top+(u*cos(a)+v*sin(a))*radius*.23;
      vec3 C=top+(u*cos(b)+v*sin(b))*radius*.23;
      if(corner==0){ q=A; uv=vec2(0); }
      else if(corner==1){ q=B; uv=vec2(cos(a),sin(a)); }
      else { q=C; uv=vec2(cos(b),sin(b)); }
      n=normalize(cross(B-A,C-A)); if(dot(n,axis)<0.) n=-n;
      kind=17.;
   } else {
      int leaf=(k-63)/3,corner=(k-63)%3;
      float a=turn+float(leaf)*2.3999632,len=tall*(.24-.035*float(leaf));
      vec3 radial=u*cos(a)+v*sin(a),side=-u*sin(a)+v*cos(a);
      vec3 A=top*(.28+.17*float(leaf));
      vec3 B=A+radial*len+axis*len*.34;
      vec3 C=A+radial*len*.48+side*len*.30+axis*len*.04;
      q=corner==0 ? A : corner==1 ? B : C;
      uv=corner==0 ? vec2(0,0) : corner==1 ? vec2(0,1) : vec2(1,.48);
      n=normalize(cross(B-A,C-A)); if(dot(n,axis)<0.) n=-n;
      part=1.;
   }
   vNormal=n; vTint=vec4(seed,part,.92,kind); vCard=uv;
   emit(root+q*lod);
}
// Everything about a blade that does not depend on which of its vertices
// is being built: placement, every rejection test, height, lean and wind.
bool bladeSetup(int joints,float inner,float size,int id,out vec4 r0,out vec4 r1,out vec4 r2,out vec4 r3){
   // The distant field covers the finite island once, at its original cell
   // spacing. Extending its reach therefore keeps every plant's world seed
   // and density without paying for a larger eye-centred square over the sea.
   bool farGrass=joints==1;
   float pace=farGrass ? 17./22. : REACH*2./float(CELLS);
   vec2 cell=vec2(id%CELLS,id/CELLS);
   cell+=farGrass ? floor(LAND_MIN/pace) : -float(CELLS)*.5+floor(EYE.xz/pace);
   // Before hashes and terrain sampling, reject a cell whose entire seed
   // envelope is beyond the fade radius. A near/mid flower can move to any
   // of five adjacent x cells, so include five paces on both axes; the far
   // grass has no flowers and stays inside its own unit cell. Neither test
   // alters the world-space seed or clips a blade that can pass `farEdge`.
   vec2 halfEnvelope=vec2(farGrass ? .5*pace : 5.*pace);
   vec2 outside=max(abs((cell+vec2(.5))*pace-EYE.xz)-halfEnvelope,vec2(0.));
   if(dot(outside,outside)>REACH*REACH) return false;
   // Five neighbouring world cells supply one complete flower mesh. All
   // parts share its anchor and culling tests as the grass window moves.
   vec2 flowerCell=vec2(floor(cell.x/5.),cell.y);
   float flowerSeed=hash(flowerCell*1.73+vec2(17.2,38.6));
   vec2 flowerAt=(flowerCell*vec2(5.,1.)+vec2(2.5,.5))*pace;
   float meadow=joints>2 ? flowerField(flowerAt) : 0.;
#ifndef NY_BLOCK_WORLD
   if(joints>2) meadow=max(meadow,painted(flowerAt,true));
#endif
   bool flower=joints>2 && flowerSeed>mix(.983,.80,meadow);
   float flowerPart=mod(cell.x,5.);
   vec2 rnd=hash2(cell+pace*71.3);
   vec2 p=(cell+rnd)*pace;
   float seed=hash(cell+3.7);
   if(flower){
      rnd=hash2(flowerCell*2.37+vec2(5.1,73.4));
      p=vec2(flowerCell.x*5.+.6+3.8*rnd.x,flowerCell.y+.15+.70*rnd.y)*pace;
      seed=hash(flowerCell+91.4);
      // In a meadow most flowers take its colour (seed picks the petal band).
      if(meadow>0. && fract(seed*13.7)<.80*meadow) seed=flowerHue(flowerAt)+.03*(fract(seed*7.1)-.5);
   }
   float dist=distance(p,EYE.xz);
   // The near grids fade before recycling a plant. The fixed distant field
   // keeps full cover to 260--272 m and settles into turf over the final 48 m;
   // world-seeded endpoints avoid a common circular boundary at the horizon.
   float farEdge=farGrass ? REACH-12.*(1.-seed)
      : min(REACH*(.92+.08*seed),REACH-(flower ? 5. : 1.)*pace);
   if(dist>=farEdge) return false;
   // On the continents the column follows the ground, up to the peaks.
   float lowY=-5.,highY=90.,farLand=0.;
#ifndef NY_BLOCK_WORLD
   farLand=farMask(p);
#else
   lowY=EYE.y-70.; highY=EYE.y+70.;
#endif
   if(farLand>0.){ float g=shape(p,3u); lowY=g-5.; highY=g+6.; }
   if(columnHidden(p,lowY,highY,1.15)) return false;
   // The meadow over the bunker grows grass; its ramp cut does not.
#ifdef NY_BLOCK_WORLD
   float edge=100.,landEdge=100.,hill=0.;
   vec3 root=vec3(p.x,0.,p.y);
   if(!landTurf(p,root.y)) return false;
   // Tall and sparse along the water, as on the island's shore.
   float sandy=root.y<-5. ? 31.-2.6*max(root.y+7.6,0.) : 0.;
   if(root.y>-7.9 && seed>1.-.6*smoothstep(25.5,33.0,sandy)) return false;
   // Drifts: meadows stand thick here and thin out there.
   if(seed>.45+.75*value(p*.052+vec2(3.1,8.4))) return false;
#else
   float edge=plots(p);
   if((edge<1.10 && edge<.12+trodden(p)) || entrancePad(p)) return false;
   // Grass gives way to lone tufts on the dunes, then to bare sand.
   float landEdge=min(edge,bunker(p)),hill=massif(p),shore=coast(p,landEdge,hill);
   // A conservative height envelope rejects off-screen cells without the old
   // pitch thresholds that made whole strips appear while looking downward.
#ifndef NY_BLOCK_WORLD
   float ceiling=5.+hill*(5.+72.*hill);
   if(farLand>0.){ if(hidden(vec3(p.x,(lowY+highY)*.5,p.y),(highY-lowY)*.5+1.)) return false; }
   else if(hidden(vec3(p.x,(ceiling-4.)*.5,p.y),(ceiling+4.)*.5+1.)) return false;
#endif
   // Allow a sparse reed/dune-grass fringe near the shoreline while keeping plants dry.
   float sandy=shore+5.*value(p*.35)-2.;
   if(sandy>33.0 || seed>1.-smoothstep(25.5,33.0,sandy)) return false;
   float brush=painted(p,true);
   if(brush<0. && seed<=-brush) return false;
   if(clearing(p,landEdge,hill,shore)>.12+.75*seed+max(0.,brush)) return false;
   // Every blade and flower meets the same fixed terrain triangle. Its
   // anchor stays unchanged as the camera moves through the LOD bands.
   vec3 root=vec3(p.x,meshGround(p),p.y);
   if(root.y<SEA+.10) return false;
#endif
   if(hidden(root,1.)) return false;
   float viewDist=distance(root,EYE);
   float fadeWidth=farGrass ? 48. : max(1.,REACH*.20);
   float lod=(1.-smoothstep(farEdge-fadeWidth,farEdge,viewDist))
      *(inner>0. ? smoothstep(inner*.68,inner,viewDist) : 1.);
   if(lod<=0.) return false;
#ifndef NY_BLOCK_WORLD
   if((hill>.02 || root.y>18.) && steepness(p,.9)>.62+.25*seed) return false;
   if(flower && snowCover(p,root.y)>.12) return false;
   if(onRock(p)) return false;
#endif
   // Neighbours form tufts that share a lean, a height and a hue.
   vec2 tuft=floor((p+.30*sin(p.yx*2.7+1.))/.78);
   vec2 kin=hash2(tuft+19.); vec2 out_=p-(tuft+.5)*.78;
   // Shared wind-combed drifts, broken into smaller clumps at their edges.
   vec2 drift=vec2(dot(p,vec2(.86,.51)),dot(p,vec2(-.51,.86)));
   float patchy=value(drift*vec2(.095,.28)+.32*sin(p.yx*.37))*.64+value(p*.9)*.36;
   float tall=size*(.19+.40*patchy+.14*rnd.x)*smoothstep(-.1,1.4,edge+.35)*(.72+.56*kin.x);
   float reed=smoothstep(22.5,29.5,sandy)*smoothstep(.38,.72,patchy);
   tall*=mix(1.,1.42,reed);
   float turn=mix(kin.y*6.2831853,rnd.y*6.2831853+seed*5.,.35);
   vec2 face=vec2(cos(turn),sin(turn));
   float g=gust(p);
   vec2 push=vec2(.80,.42)*WIND*(.12+1.18*g*g)+.052*WIND*vec2(sin(TIME*3.1+seed*40.),cos(TIME*2.7+rnd.x*40.));
   vec2 bend=face.yx*vec2(-1,1)*(.16+.30*rnd.x)+out_*.55+push*(.65+.5*rnd.y);
   // Blades part around whoever walks through them.
   vec2 away=p-EYE.xz; float close=1.-smoothstep(.15,.75,dist);
   bend+=away/max(dist,.05)*close*step(EYE.y-root.y,2.6)*.9;
   float lean=length(bend); bend*=min(1.,.95/max(lean,.001));
   float bPack=0.;
   float bladeFlag=flower ? 1. : 0.;
#ifdef NY_BLADES
   if(!flower && pc.probes!=uvec2(0) && ProbeGrid(pc.probes).v[FRAME_SKY+2].w>.5){
      ProbeGrid _SG=ProbeGrid(pc.probes);
      vec4 _s0=_SG.v[FRAME_SKY],_s1=_SG.v[FRAME_SKY+1];
      float _day=_s0.w,_storm=_s1.w;
      vec3 _sun=_s1.xyz;
      float bShade=(_day>0. && viewDist<170.) ? mix(giSunThrough(root+vec3(0,.25,0),_sun),1.,smoothstep(110.,170.,viewDist)) : 1.;
      float bRock=viewDist<70. ? mix(rockShade(p),1.,smoothstep(45.,70.,viewDist)) : 1.;
      float bOver=mix(overcast(p),1.,_storm);
      bPack=uintBitsToFloat(packUnorm4x8(vec4(clamp(bShade,0.,1.),clamp(bRock,0.,1.),clamp(bOver,0.,1.),clamp(g,0.,1.))));
      bladeFlag=.5;
   }
#endif
   r0=vec4(root,lod); r1=vec4(tall,turn,bend); r2=vec4(seed,rnd,patchy); r3=vec4(kin.x,bladeFlag,flowerPart,bPack);
   return true;
}
void bladeShape(int joints,float size,int k,vec4 r0,vec4 r1,vec4 r2,vec4 r3,bool culled){
   vec3 root=r0.xyz; float lod=r0.w,tall=r1.x,turn=r1.y; vec2 bend=r1.zw;
   float seed=r2.x; vec2 rnd=r2.yz; float patchy=r2.w; vec2 kin=vec2(r3.x,0.);
   bool flower=r3.y>.75; int flowerK=int(r3.z+.5)*15+k;
   vec2 face=vec2(cos(turn),sin(turn));
   if(flower){
      wildflower(flowerK,root,size*(.40+.20*rnd.y),size*(.055+.018*rnd.x),seed,bend*.35,lod);
      return;
   }
   // The middle band spends its existing nine vertices on a small fan of
   // three stems. They share a planted root but have different heights,
   // directions and lean, so the slope keeps its cover from every view.
   int stalk=joints==2 ? k/3 : 0;
   int rows=joints==2 ? 1 : joints,slot=joints==2 ? k%3 : k,row=slot/6;
   vec2 c=CORNER[slot%6]*.5+.5;
   if(row==rows-1) c=slot%6==0 ? vec2(0) : slot%6==1 ? vec2(1,0) : vec2(.5,1);
   if(joints==2){
      float fan=float(stalk)*2.3999632,variation=fract(seed*7.1+float(stalk)*.381966);
      face=vec2(cos(turn+fan),sin(turn+fan));
      tall*=.70+.34*variation;
      bend=bend*.74+vec2(-face.y,face.x)*(.18+.16*variation);
   }
   float t=(float(row)+c.y)/float(rows);
   vec3 q=root;
   q.xz+=bend*tall*t*t+face*(.055*tall*t*(1.-t));
   q.y+=tall*(t-.36*dot(bend,bend)*t*t);
   // Distant blades stand for a whole tuft, so they are broad enough to
   // read as cover rather than as thin dark spikes.
   float width=(joints==1 ? .085+.045*rnd.y : joints==2 ? .021+.011*rnd.y : .014+.010*rnd.y)*size;
   width*=(1.-t)*(1.+.55*t);
   // Width and orientation are properties of the plant, never its distance
   // or angle to the eye. A gentle twist gives the close ribbon a soft fold.
   float twist=.18*sin(seed*19.+float(stalk))*t*t;
   vec3 side=vec3(face.x*cos(twist)-face.y*sin(twist),0,face.y*cos(twist)+face.x*sin(twist));
   q+=side*(c.x*2.-1.)*width;
   vec3 n=normalize(cross(side,vec3(bend.x*2.*t,1.,bend.y*2.*t)));
   vNormal=normalize(vec3(0,1,0)*.82+n*.62+side*(c.x*2.-1.)*.24);
   vTint=vec4(patchy*.45+rnd.x*.20+kin.x*.35,t,.54+.46*smoothstep(.0,.65,t),1.);
   if(culled && r3.y>.25){
      vec4 u=unpackUnorm4x8(floatBitsToUint(r3.w));
      vBlade=vec4(u.x,u.y,u.z,root.y);
      vCard=vec2(c.x*2.-1.,u.w);
   } else {
      vBlade=vec4(-1.,1.,1.,root.y);
      vCard=vec2(c.x*2.-1.,t);
   }
   vec3 _wp=root+(q-root)*lod;
#ifndef NY_BLADES
   float frost=snowCover(root.xz,root.y);
   vGrassTurf=mix(turf(root.xz),vec3(.84,.89,.97),frost);
   vGrassGI=vec4(0);
   float _giReach=GI_SPACE*float(GI_N)*.5-4.;
   if(giReady() && distance(_wp.xz,EYE.xz)<_giReach){
      float _giW;
      vec3 _gi=giIrradiance(_wp,max(0.,_wp.y-root.y),vNormal,_giW);
      vGrassGI=vec4(_gi,_giW);
   }
#endif
   emit(_wp);
}
void blade(int joints,float inner,float size){
   int verts=joints*6-3,id=gl_VertexIndex/verts,k=gl_VertexIndex%verts;
   vec4 r0,r1,r2,r3;
   if(!bladeSetup(joints,inner,size,id,r0,r1,r2,r3)){ drop(); return; }
   bladeShape(joints,size,k,r0,r1,r2,r3,false);
}
// A compacted band: one record per surviving blade, written by the cull.
void bladeRecord(int band){
   int joints=band==0 ? 3 : 2,verts=joints*6-3,k=gl_VertexIndex%verts;
   BladeRecords R=BladeRecords(pc.blades);
   // Never read past the band's capacity, whatever the indirect count says.
   uint slot=uint(gl_VertexIndex/verts);
   if(slot>=(band==0 ? NEAR_CAP : MID_CAP)){ drop(); return; }
   uint at=(band==0 ? 0u : NEAR_CAP*4u)+slot*4u;
   bladeShape(joints,band==0 ? 1. : 1.12,k,R.rec[at],R.rec[at+1u],R.rec[at+2u],R.rec[at+3u],true);
}
// Reuse the same 1104 bark vertices: eight trunk segments, four curved
// limbs, six crown boughs and six roots. Every visible limb carries leaves.
const int LEAVES=460,TRUNK=STEPS*8*6,LIMBV=4*6*6;
const int BOUGHS=TRUNK+4*LIMBV,ROOTS=BOUGHS+6*36,BARK=ROOTS+6*36;
// Fronds arch out of the crown; the fragment stage cuts their leaflets.
void palm(int k,vec3 root,float tall,float seed,vec2 cell,float sway){
   const int FRONDS=PALM_FRONDS,JOINTS=PALM_JOINTS;
   int f=k/(JOINTS*12),j=(k/12)%JOINTS,wing=(k/6)%2;
   if(f>=FRONDS) { drop(); return; }
   vec2 c=CORNER[k%6]*.5+.5,h=hash2(cell*2.3+float(f)*3.1);
   float t=(float(j)+c.y)/float(JOINTS);
   vec4 shape=palmFrondShape(f,tall,seed,h,sway);
   vec3 at,left,right,up; palmFrondSection(shape,t,at,left,right,up);
   float a=shape.z+shape.w*.10*t,s=wing==0 ? -1. : 1.;
   vec3 side=vec3(-sin(a),0,cos(a)),blade_=wing==0 ? left : right;
   vNormal=normalize(up+side*s*.45); vTint=vec4(seed,h.y,.55+.45*t,6.); vCard=vec2(c.x,t);
   emit(root+at+blade_*c.x);
}
// Upper fir boughs and their needle sprays share the same five diminishing
// whorls. Ten fixed azimuths fill each level without changing with leaf LOD.
void firSpray(int shoot,float tall,float seed,vec2 cell,vec2 lean,vec2 wind,
   out vec3 s,out vec3 e,out float reach,out float angle){
   int level=shoot%6-1,ring=shoot/6;
   vec2 h=hash2(cell*4.7+float(shoot)*1.91);
   reach=tall*(.135-.027*float(level))*(.90+.18*h.y);
   angle=float(ring)*2.399963+seed*6.2831853+float(level+1)*.61+.12*(h.x-.5);
   float start=.744+.060*float(level)+.002*(h.x-.5);
   float finish=.682+.060*float(level)-.10*reach/tall+.002*(h.y-.5);
   // Keep the last radial whorl below the terminal shoot, including the
   // needle tuft's inner extension. Otherwise its corners become rival tips.
   if(level==4) start=.956+.006*h.x;
   s=vec3(0,tall*start,0);
   e=vec3(cos(angle)*reach,tall*finish,sin(angle)*reach);
   s.xz+=stemOffset(start,tall,seed,3,lean,wind);
   e.xz+=stemOffset(finish,tall,seed,3,lean,wind);
}
vec3 firLeaderPoint(float up,float tall,float seed,vec2 lean,vec2 wind){
   vec2 offset=stemOffset(up,tall,seed,3,lean,wind);
   offset+=vec2(cos(seed*6.2832+1.4),sin(seed*6.2832+1.4))*tall*.006*smoothstep(.916,1.009,up);
   return vec3(offset.x,tall*up,offset.y);
}
const int TREE_V=LEAVES*6+BARK;
// Template capture (mode 95): one species at TPL_TALL on a fixed far cell,
// no wind, no culling. tplRoot receives the tree's root.
bool TPL_CAPTURE=false; int tplSpecies=0; ivec2 tplCell=ivec2(0); vec3 tplRoot=vec3(0);
void treeVertex(int id,int k);
void treeVertexBody(ivec2 where_,vec2 p,float footY,float tall,int species,float seed,vec2 lean,float sway,vec2 wind,int k);
void tree(){ treeVertex(gl_VertexIndex/TREE_V,gl_VertexIndex%TREE_V); }
void treeCulled(){
   if(uint(gl_InstanceIndex)>=TREE_CAP){ drop(); return; }
   CullDraws C=cullDraws();
   uint at=uint(gl_InstanceIndex)*3u;
   vec4 a=C.recs[at],b=C.recs[at+1u],w=C.recs[at+2u];
   ivec2 where_=ivec2(floatBitsToInt(a.x),floatBitsToInt(a.y));
   int species=floatBitsToInt(b.w);
   treeVertexBody(where_,treePoint(where_),a.z,a.w,species,b.x,b.yz,w.z,w.xy,gl_VertexIndex);
}
void treeVertex(int id,int k){
   int verts=TREE_V;
   // Pass 4 draws the island's own cells; pass 15 the continents' cells in
   // a window around the eye, the same trees by the same rules.
   bool window=MODE==15 && !TPL_CAPTURE;
   ivec2 where_=TPL_CAPTURE ? tplCell : window ? windowCell(id,TREE_WINDOW) : ivec2(id%COLUMNS,id/COLUMNS);
   vec2 p; float tall; int species;
   p=treePoint(where_);
   if(window && (id>=TREE_WINDOW*TREE_WINDOW || homeCell(where_) || farMask(p)<=0.)) { drop(); return; }
   // A whole tree behind the camera plane by more than its maximum crown
   // reach cannot contribute; skip the metadata fetch and all branch math.
   if(!window && !TPL_CAPTURE){
      vec4 a=pc.vp*vec4(p.x,0.,p.y,1.),b=pc.vp*vec4(p.x,110.,p.y,1.);
      if(a.w < -16. && b.w < -16.) { drop(); return; }
   }
   // This finite island keeps its complete crown at every visible distance.
   // Removing cards and enlarging their survivors changed the tree in flight;
   // the fixed submitted budget can retain all 300 cards at their real size.
   float footY=0.;
   if(TPL_CAPTURE){
      tall=TPL_TALL; species=tplSpecies; footY=meshGround(p)-.12;
   } else if(window){
      vec4 rt,rr;
      if(cellRecord(where_,rt,rr)){
         if(rt.z<.5) { drop(); return; }
         footY=rt.x; tall=rt.y; species=int(rt.z+.5)-1;
      } else {
         if(!treeAt(where_,p,tall,species)) { drop(); return; }
         footY=meshGround(p)-.12;
      }
   } else {
      if(!treeAt(where_,p,tall,species)) { drop(); return; }
      footY=meshGround(p)-.12;
   }
   float seed=treeSeed(where_);
   vec3 root=vec3(p.x,footY,p.y);
   tplRoot=root;
   if(!TPL_CAPTURE && hidden(root+vec3(0,tall*.6,0),tall)) { drop(); return; }
   float sway=TPL_CAPTURE ? 0. : WIND*(.08+.26*gust(p));
   vec2 lean=treeLean(where_,tall,species);
   vec2 wind=treeWind(tall,seed,species,sway);
   treeVertexBody(where_,p,footY,tall,species,seed,lean,sway,wind,k);
}
// On the streamed land a tree spends fewer, larger leaves with distance: the
// cards come in a shuffled order, and the last ones in the count shrink away,
// so none ever appears or goes at once.
float leafGrow=1.;
#ifdef NY_BLOCK_TREE
float leafCount=460.; int landHue=0; vec2 landCorner=vec2(0); float landFoot=0.;
int leafNumber(int n){
   leafGrow*=clamp((leafCount-float(n))/(leafCount*.18),0.,1.);
   if(leafCount>=459.5) leafGrow=1.;
   return (n*189)%460;
}
float treeSoil(vec2 p){
   float y; landTurf(p+landCorner,y);
   return abs(y-landFoot)>2.5 ? landFoot : y;
}
int treeHue(vec2 p,int species){ return landHue; }
#else
int leafNumber(int n){ return n; }
float treeSoil(vec2 p){ return meshGround(p); }
int treeHue(vec2 p,int species){ return autumnCode(p,species); }
#endif
void treeVertexBody(ivec2 where_,vec2 p,float footY,float tall,int species,float seed,vec2 lean,float sway,vec2 wind,int k){
   vec2 cell=vec2(where_);
   vec3 root=vec3(p.x,footY,p.y);
   tplRoot=root;
   if(species==2 && k>=BARK+PALM_FRONDS*PALM_JOINTS*12) { drop(); return; }
   bool birch=species==1,coco=species==2,fir=species==3,umbrella=species==4;
   float wide=tall*(birch ? .21 : .33);
   // The whole tree rocks: a slow swing along the wind and a weaker one
   // across it, each tree on its own phase. Trunk, limbs, leaves and roots
   // all ride this one offset with the same height profile, so the crown
   // stays on its limbs while it moves (still at the root, most at the top).
   if(k<TRUNK || (coco && k<TRUNK+48)){
      // Eight sides and nine shared rings. Radius, centre and tangent are
      // evaluated identically on both sides of every ring.
      int seg=k/48,s=(k%48)/6; vec2 c=CORNER[k%6]*.5+.5;
      float t=(float(seg)+c.y)/float(STEPS),a=(float(s)+c.x)*.78539816;
      // The second triangle of each pointed top quad has zero area. Reuse
      // those eight triangles to close the finite bottom ring. Palms keep
      // their finite top quads and use 48 otherwise unused bark vertices.
      bool cap=coco ? k>=TRUNK : seg==STEPS-1 && k%6>=3;
      bool capTop=coco && k>=TRUNK+24,capCentre=false;
      if(cap){
         int point=coco ? (k-TRUNK)%3 : k%6-3;
         if(coco) s=((k-TRUNK)%24)/3;
         capCentre=point==0; t=capTop ? 1. : 0.;
         // Oppose the side's boundary edge on each end. Positions below
         // still use the same frame and flared radius as the side ring.
         float rim=capTop ? (point==1 ? 0. : 1.) : (point==1 ? 1. : 0.);
         a=(float(s)+rim)*.78539816;
      }
      float r=stemRadius(t,tall,species),span=stemSpan(species);
      // Four buttress ridges at the foot, where the surface roots leave.
      // The flare decays over about three rings; a faster decay bent the
      // stem sharply at the first ring, which read as a seam round it.
      if(!coco) r*=1.+(fir ? .40 : birch ? .32 : .55)*exp(-t*5.)*pow(abs(cos(2.*a+seed*6.2832)),3.);
      if(capCentre) r=0.;
      float lo=max(0.,t-1./float(STEPS)),hi=min(1.,t+1./float(STEPS));
      vec2 offset=stemCurve(t,tall,seed,species,lean,wind);
      vec2 delta=stemCurve(hi,tall,seed,species,lean,wind)-stemCurve(lo,tall,seed,species,lean,wind);
      vec3 along=vec3(delta.x,tall*span*(hi-lo),delta.y),axis=normalize(along);
      vec3 u=normalize(vec3(axis.y,-axis.x,0)),v=cross(u,axis),radial=u*cos(a)+v*sin(a);
      float taper=(stemRadius(hi,tall,species)-stemRadius(lo,tall,species))/max(length(along),.001);
      vec3 q=root+vec3(offset.x,tall*span*t,offset.y)+radial*r;
#ifdef NY_BLOCK_TREE
      if(t<=0.) q.y-=1.5; // steep ground falls away under the foot
#endif
      vNormal=cap ? (capTop ? axis : -axis) : normalize(radial-axis*taper);
      vTint=vec4(birch ? 1. : coco ? .3 : fir ? .15 : umbrella ? .07 : 0.,t,.50+.45*smoothstep(.0,.25,t)*(1.-.35*t),4.); vCard=vec2(cap ? 0. : a,t*tall*span);
      emit(q); return;
   }
   // Roots occupy their own slots. Their tips enter the local slope and
   // their broad bases stay inside the flare, rather than forming elbows.
   if(!coco && k<BARK){
      int begin=fir ? TRUNK+16*36 : ROOTS,nroots=(birch || fir) ? 2 : 3;
      if(k>=begin){
         int ri=(k-begin)/72,kk=(k-begin)%72;
         if(ri>=nroots) { drop(); return; }
         vec2 hr=hash2(cell*5.3+float(ri)*2.7);
         float ra=(float(ri)+.40*hr.x)*6.2831853/float(nroots)+seed*6.2832;
         vec3 out_=vec3(cos(ra),0,sin(ra));
         float br=tall*stemWidth(species),len=br*(birch ? 5. : 6.0)*(.75+.5*hr.y);
         vec3 s0=out_*br*.35+vec3(0,br*.55,0);
         vec3 m0=out_*len*.46+vec3(0,treeSoil(p+out_.xz*len*.46)-root.y+br*.06,0);
         vec3 e0=out_*len+vec3(0,treeSoil(p+out_.xz*len)-root.y-.12,0);
         vec2 c=CORNER[kk%6]*.5+.5;
         float a=(float((kk%36)/6)+c.x)*1.04719755,t=(float(kk/36)+c.y)*.5;
         vec3 axis=normalize(t<.25 ? m0-s0 : t>.75 ? e0-m0 : e0-s0);
         vec3 u=normalize(cross(axis,vec3(0,1,0))),v=cross(u,axis);
         vec3 n=normalize(u*cos(a)/1.45+v*sin(a)/.60);
         float radius=t<=.5 ? mix(.58,.20,t*2.) : mix(.20,0.,t*2.-1.);
         vec3 q=limbPoint(s0,m0,e0,t)+(u*cos(a)*1.45+v*sin(a)*.60)*br*radius;
         vNormal=n; vTint=vec4(birch ? 1. : fir ? .15 : umbrella ? .07 : 0.,.02,.55+.25*n.y,4.); vCard=vec2(a,t*len);
         emit(root+q); return;
      }
   }
   if(coco){
      if(k<BARK) { drop(); return; }
      vec3 crown=root+vec3(0,tall*.92,0); crown.xz+=lean*.8+wind*.10;
      palm(k-BARK,crown,tall,seed,cell,sway*3.); return;
   }
   if(fir){
      // Staggered slanted boughs carry the lower crown; the small upper
      // whorls and pointed leader retain their fixed frames and dimensions.
      if(k<BARK){
         // Twelve lower boughs and four slender supports for the upper crown.
         int w=(k-TRUNK)/36,kk=(k-TRUNK)%36,tier=w/4;
         if(w>=16) { drop(); return; }
         vec3 s0,m0,e0; float reach,ba;
         if(tier==3){
            firSpray(w-11,tall,seed,cell,lean,wind,s0,e0,reach,ba);
            m0=mix(s0,e0,.5);
         } else {
            firBough(w,tall,seed,cell,lean,wind,s0,m0,e0,reach,ba);
         }
         vec2 c=CORNER[kk%6]*.5+.5;
         float a=(float(kk/6)+c.x)*1.04719755,t=c.y;
         // The same 36 vertices give lower limbs two three-sided spans.
         // Their shared middle ring follows the foliage's curved attachment.
         if(tier<3){ a=float(((kk%18)/6+int(c.x))%3)*2.0943951; t=(float(kk/18)+c.y)*.5; }
         vec3 mid=tier<3 ? limbPoint(s0,m0,e0,t) : mix(s0,e0,t);
         vec3 axis=normalize(tier==3 ? e0-s0 : t<.25 ? m0-s0 : t>.75 ? e0-m0 : e0-s0);
         vec3 guide=vec3(-sin(ba),0,cos(ba));
         vec3 u=normalize(guide-axis*dot(guide,axis)),v=cross(u,axis),n=u*cos(a)+v*sin(a);
         float rb=tall*.0075*(1.-.25*float(tier))*(1.-t);
         if(tier==3) rb=min(tall*.003,stemRadius(s0.y/(tall*stemSpan(3)),tall,3)*.65)*(1.-t);
         else {
            float st=s0.y/(tall*stemSpan(3))*float(STEPS),row=floor(st);
            float foot=.62*mix(stemRadius(row/float(STEPS),tall,3),stemRadius((row+1.)/float(STEPS),tall,3),fract(st));
            rb=min(tall*(.008-.003*float(w)/float(FIR_BOUGHS-1)),foot)*limbRadius(t);
         }
         vec3 q=mid+n*rb;
         float up=q.y/tall;
         vNormal=n; vTint=vec4(.15,up,.42+.10*n.y,4.); vCard=vec2(a,t*reach*3.);
         emit(root+q); return;
      }
      int leaf=leafNumber((k-BARK)/6);
      float grow=leafGrow;
      vec2 h=hash2(cell*3.1+float(leaf)*1.37),h2=hash2(cell*1.7+float(leaf)*2.11+50.);
      if(leaf%5==0){
         if(leaf/5>=60){ drop(); return; }
         // Sixty existing cards form ten sprays per level. The first six
         // are the leader and all five whorls, so distant crowns stay joined.
         int shoot=leaf/5,level=shoot%6;
         if(level==0){
            vec2 c=CORNER[k%6]; float t=c.y*.5+.5;
            int tuft=shoot/6;
            // Two fixed planes share one terminal shoot. Their frames are
            // perpendicular around the same bent centreline, so turning the
            // camera cannot rotate it or lose it edge-on from the side.
            bool terminal=tuft<2;
            float tip=terminal ? 1.005+.004*seed : .955+.030*fract(float(tuft)*.618034+seed*.17);
            // Bury each needle tuft into the last whorl. The visible point
            // emerges from its needles rather than sitting on a bare neck.
            float base=.916+.012*(terminal ? hash2(cell*1.7+50.).x : h2.x);
            float width=terminal ? .009 : .027*(tip-base)/.084;
            float up=mix(base,tip,t),radius=tall*width*min(grow,1.30);
            float angle=(terminal ? float(tuft)*1.57079632679 : float(tuft)*2.399963)+seed*6.2831853;
            vec3 outward=vec3(cos(angle),0,sin(angle)),side=vec3(-sin(angle),0,cos(angle));
            vec3 centre=root+firLeaderPoint(up,tall,seed,lean,wind),ax=side;
            if(terminal){
               vec3 axis=normalize(firLeaderPoint(tip,tall,seed,lean,wind)-firLeaderPoint(base,tall,seed,lean,wind));
               vec3 guide=vec3(-sin(seed*6.2831853),0,cos(seed*6.2831853));
               vec3 first=normalize(guide-axis*dot(guide,axis));
               ax=tuft==0 ? first : cross(first,axis);
               outward=cross(axis,ax);
            }
            vNormal=normalize(outward+vec3(0,.26,0));
            vTint=vec4(seed,h2.y,foliageLight(centre,.78+.06*t),8.5);
            // Rectangular local coordinates let the persistent twig mask
            // shape the tip; interpolating a zero-width UV kept solid edges.
            vCard=vec2(c.x,t);
            emit(centre+ax*c.x*radius); return;
         }
         vec3 s0,e0; float reach,angle;
         firSpray(shoot,tall,seed,cell,lean,wind,s0,e0,reach,angle);
         vec3 axis=normalize(e0-s0),guide=vec3(-sin(angle),0,cos(angle));
         vec3 side=normalize(guide-axis*dot(guide,axis)),up=cross(side,axis);
         float roll=.45+.45*h2.x;
         vec3 spread=side*cos(roll)+up*sin(roll);
         // A branch-sized rectangle contains several narrow, alternating
         // needle sprigs. Its mask, not the two triangle edges, forms the
         // silhouette. The inner end still crosses the trunk attachment.
         vec2 c=CORNER[k%6]; float t=c.y*.5+.5;
         float width=(reach*.38+tall*.010)*min(grow,level==4 ? 1.6 : 2.2);
         if(level==5) width=(reach*.30+tall*.006)*min(grow,1.2);
         vec3 q=root+mix(s0,e0,mix(-.16,1.,t))+spread*c.x*width;
         vNormal=normalize(vec3(cos(angle),.42,sin(angle)));
         vTint=vec4(seed,h2.y,foliageLight(q,.70+.12*h2.x),8.5);
         vCard=vec2(c.x,t);
         emit(q); return;
      }
      // Twenty elongated sprays per bough: five overlapping stations, each
      // with four fixed rolled frames. Every inner endpoint lies on the same
      // sampled wood curve, and the last sprays taper beyond its pointed tip.
      int card=leaf-leaf/5-1,b=card/20,sprig=card%20,station=sprig/4,wing=sprig%4;
      if(b>=FIR_BOUGHS){ drop(); return; }
      vec3 s0,m0,e0; float reach,angle;
      firBough(b,tall,seed,cell,lean,wind,s0,m0,e0,reach,angle);
      vec2 hs=hash2(cell*6.7+float(b*5+station)*3.17);
      float begin=.01+.18*float(station)+.016*(hs.x-.5),end=min(1.09,begin+.47+.07*h.x);
      vec3 start=limbPoint(s0,m0,e0,begin),finish=limbPoint(s0,m0,e0,end);
      vec3 axis=normalize(e0-s0),guide=vec3(-sin(angle),0,cos(angle));
      vec3 side=normalize(guide-axis*dot(guide,axis)),up=cross(side,axis);
      float roll=float(wing)*1.5707963+seed*3.1+.36*(hs.y-.5);
      vec3 spread=side*cos(roll)+up*sin(roll);
      finish+=spread*reach*(.08+.05*h.y)*(1.-.55*max(begin,0.));
      axis=normalize(finish-start);
      spread=normalize(spread-axis*dot(spread,axis));
      vec2 c=CORNER[k%6]; float t=c.y*.5+.5;
      // Fill the inner and middle boughs, while the last station retains
      // its narrow uneven tips and the open gaps between neighbouring limbs.
      float fullness=1.-smoothstep(.36,.72,begin);
      float width=grow*(reach*mix(.23,.315,fullness)*(1.-.62*max(begin,0.))+tall*.008)*(.88+.22*h2.x);
      vec3 q=root+mix(start,finish,t)+spread*c.x*width,nv3=normalize(cross(spread,axis));
      vNormal=normalize(nv3+vec3(0,.35,0));
      float shade_=.56+.22*max(nv3.y,0.)+.10*max(begin,0.)+.06*h2.y;
      // Keep rectangular (across,t) coordinates: the branching needle mask
      // supplies uneven pointed edges and cannot expose a solid card corner.
      vTint=vec4(seed,h2.y,foliageLight(q,shade_),8.5); vCard=vec2(c.x,t);
      emit(q); return;
   }
   vec3 middle=vec3(0,tall*crownMiddle(species,seed),0);
   int sats=crownSats(species,seed);
   if(k<BARK){
      bool primary=k<BOUGHS;
      int b=primary ? (k-TRUNK)/LIMBV : 4+(k-BOUGHS)/36;
      int kk=primary ? (k-TRUNK)%LIMBV : (k-BOUGHS)%36;
      if(!primary && b-4>=sats) { drop(); return; }
      vec3 s,m,e; float r;
      branch(b,tall,seed,cell,species,lean,wind,s,m,e,r);
      vec2 c=CORNER[kk%6]*.5+.5;
      float a=(float((kk%36)/6)+c.x)*1.04719755;
      // Main limbs: four segments along the arc, each ring square to it.
      float t=primary ? (float(kk/36)+c.y)*.25 : c.y;
      vec3 axis=primary ? limbTangent(s,m,e,t) : normalize(t<.25 ? m-s : t>.75 ? e-m : e-s);
      // One fixed horizontal guide for all rings: switching the reference
      // axis near a vertical limb can flip a whole ring as the wind moves.
      float az=seed*6.2832+float(b)*2.399;
      vec3 guide=vec3(cos(az),0,sin(az));
      vec3 u=normalize(guide-axis*dot(guide,axis)),v=cross(u,axis),n=u*cos(a)+v*sin(a);
      // Only broadleaf limbs end inside a clump; birch and umbrella tips stay pointed.
      bool clumped=!birch && !umbrella;
      // Limbs have only three rings (base, middle, tip). The base ring sits
      // on the trunk axis; keep it narrow so the slanted cone it starts
      // stays inside the trunk instead of showing as a block on its side.
      float collar=primary && t<.01 ? .80 : 1.;
      vec3 q=limbPoint(s,m,e,t)+n*r*collar*(primary ? (clumped ? limbTaper(t) : limbRadius(t)) : 1.-(clumped ? .72 : 1.)*t);
      float up=q.y/tall;
      vNormal=normalize(n+axis*r/max(length(e-s),.01));
      // Where a limb leaves the trunk it shades like the trunk's side, so the
      // junction does not read as a separate dark block.
      if(primary && t<.01 && length(n.xz)>.05) vNormal=normalize(vec3(n.x,.15,n.z));
      // Broadleaf limbs carry x=.02 (still the broadleaf bark) so the bark
      // can use fewer, wider plates around their thinner girth.
      vTint=vec4(birch ? 1. : umbrella ? .07 : .02,up,primary ? .64 : .70,4.); vCard=vec2(a,t*length(e-s)+s.y);
      emit(root+q); return;
   }
   // Crowns are volumes (a main mass, lobes around it, masses at the bough
   // ends, bushes at the foot) covered in small leaf cards. Every card keeps
   // its world-space frame and size. Layered crown surfaces provide coverage
   // from other angles without rotating or enlarging leaves toward the eye.
   int leaf=leafNumber((k-BARK)/6);
   float grow=leafGrow;
   vec2 h=hash2(cell*3.1+float(leaf)*1.37),h2=hash2(cell*1.7+float(leaf)*2.11+50.);
   // Removing bushes must not change leaf % nv and reshuffle the whole crown.
   int lobes=crownLobes(species),bushes=crownBushes(species);
   int nv=1+sats+lobes+bushes,vol=leaf%nv;
   vec3 at,squash; float rad; bool bush;
   crownVolume(vol,tall,seed,cell,species,lean,wind,at,rad,squash,bush);
   // No bushes at the foot (the user removed them, 2026-12-24). Their cards
   // now grow one undergrowth plant a couple of metres out from about a
   // third of the broadleaves: a low round shrub (one in four dried tan) or
   // a fern of eighteen fronds. The cards stay in this pass, which keeps
   // its discards (the forest-prop pass is depth-tested as opaque cards).
   if(bush){
      float ug=cellHash(where_,44u);
      if(TPL_CAPTURE || ug<.38 || ug>=.72){ drop(); return; }
      int bi=vol-(nv-bushes),j=leaf/nv;
      vec2 hs=hash2(cell*3.71+9.2);
      float sa=hs.x*6.2831853,sd=1.6+1.1*hs.y;
      vec2 sxz=vec2(cos(sa),sin(sa))*sd;
      float gy=treeSoil(p+sxz)-root.y;
      if(cellHash(where_,49u)>=.62){
         // Fern: fronds rise from one crown and lean out, drooping at the tip.
         if(j>=6){ drop(); return; }
         int f=j*3+bi;
         float L=(.70+.45*cellHash(where_,51u))*(.80+.35*h.x);
         float fa=float(f)*2.3999632+seed*6.2832;
         float rise=.95-.55*fract(float(f)*.618034+h.y);
         vec3 out_=vec3(cos(fa),0,sin(fa)),side=vec3(-out_.z,0,out_.x);
         vec3 along=normalize(out_*cos(rise)+vec3(0,sin(rise),0));
         vec2 c=CORNER[k%6]; float t=c.y*.5+.5;
         vec3 q=root+vec3(sxz.x,gy+.02,sxz.y)+along*L*t-vec3(0,.22*L*t*t,0)+side*c.x*L*.24*(1.-.25*t);
         q.xz+=wind*.02*t;
         vNormal=normalize(cross(side,along)+vec3(0,.35,0));
         vTint=vec4(1.+fract(seed+h2.y*.3),h2.y,foliageLight(q,.58+.30*t),8.5); vCard=vec2(c.x,t);
         emit(q); return;
      }
      float R=.55+.40*cellHash(where_,50u);
      float ba=float(bi)*2.0943951+seed*6.2832;
      rad=R*(.62+.12*float(bi==0));
      at=vec3(sxz.x+cos(ba)*R*.38,gy+rad*.62,sxz.y+sin(ba)*R*.38);
      squash=vec3(1.15,.82,1.15);
   }
   // A point on the volume, flattened underneath like a real crown.
   float z=1.-1.80*h.x,ang=h.y*6.2831853,ring=sqrt(max(0.,1.-z*z));
   vec3 dir=vec3(cos(ang)*ring,max(z,-.50-.28*h2.y),sin(ang)*ring);
   vec3 nv3=normalize(dir/squash);
   vec3 local=at+dir*squash*rad*(.86+.16*h2.x);
   vec3 centre=root+local;
   float up=local.y/tall;
   float flutter=sin(TIME*(1.7+h2.y)+h.x*30.+p.x)*.5+.5;
   centre.xz+=wind*.035*(.6+.7*flutter);
   centre.y+=.025*sway*sin(TIME*2.3+h.y*30.);
   // A shallow fold gives the patch depth while its frame follows the crown.
   // The azimuth tangent is defined even at the top of a crown volume; it
   // matches the old side tangent without swapping reference axes near a pole.
   vec3 tA=normalize(vec3(-sin(ang)*squash.x,0,cos(ang)*squash.z)),tB=cross(nv3,tA);
   float spin=h2.y*6.2831853+.12*sway*sin(TIME*2.1+h.x*40.),cs=cos(spin),sn=sin(spin);
   vec3 ax=tA*cs+tB*sn,ay=tB*cs-tA*sn;
   vec2 c=CORNER[k%6];
   // Clump cards, not single leaves: each card carries a whole spray.
   // More, smaller sprays: the same cover in finer leaves.
   float size=rad*(bush ? .48 : .42)*(.80+.40*h2.x)*grow;
   vec3 q=centre+(ax*c.x+ay*c.y-nv3*abs(c.x-c.y)*.055)*size;
   // Light: the volume's normal; occlusion darkens the underside and the
   // faces of lobes that turn in toward the main mass.
   vNormal=normalize(nv3+vec3(0,.12,0));
   float under=.42+.58*smoothstep(-.75,.85,nv3.y);
   float inward=vol==0 ? 1. : .70+.30*smoothstep(-.5,.6,dot(nv3,normalize(at-middle+vec3(0,.001,0))));
   float rim=.75+.25*h2.x;
   // Painted gradient: the sunward top of each clump and of the whole crown
   // is bright yellow-green, the underside and the core cool blue-teal.
   // It rides in fract(w); the card's own top is a touch brighter.
   float lit=.5+.5*dot(nv3,normalize(vec3(.30,1.,.20)));
   float high=smoothstep(.40,.98,up);
   // Per corner, so the gradient also runs across every card.
   // Measured in the crown, not the card: overlapping cards then share
   // their tone where they meet instead of stacking as separate blobs.
   float within=clamp((q.y-root.y)/tall*2.-1.,-1.,1.);
   // With probe GI the crown's light and shade come from real transport;
   // the ramp then only varies the painted albedo (younger tips higher up).
   float ramp=giReady() ? clamp(.42+.18*high+.12*within+.10*lit+.03*(h2.x-.5),0.,1.)
      : clamp(.55*lit+.28*high+.16*within-.08*(1.-inward)+.06*(h2.x-.5),0.,1.);
   // With probe GI, z carries the real sun transmittance through the crowns
   // at this corner (Beer-Lambert through every nearby crown envelope).
   float occl=under*inward*rim;
   occl=foliageLight(q+nv3*.15,occl);
   if(bush) ramp=clamp(.18+.46*smoothstep(-.5,.9,nv3.y)+.06*(h2.x-.5),0.,1.);
   int fallCode=bush ? (cellHash(where_,52u)<.25 ? 8 : 0) : treeHue(p,species);
   vTint=vec4(seed+(umbrella ? 2. : birch ? 1. : 0.)+4.*float(fallCode),h2.x,occl,2.+.97*ramp); vCard=c;
   emit(q);
}
// Far trees from the simplified templates: gl_InstanceIndex (which counts
// from the command's firstInstance) picks the placement, gl_VertexIndex
// (from its firstVertex) the template vertex.
void treeTemplate(){
   if(gl_InstanceIndex<0 || gl_InstanceIndex>=32*TPL_INST_CAP || gl_VertexIndex<0 || gl_VertexIndex>=TPL_VERT_CAP){ drop(); return; }
   ProbeGrid G=ProbeGrid(pc.probes);
   int i=TPL_INST+gl_InstanceIndex*2,v=TPL_VERTS+gl_VertexIndex*3;
   vec4 a=G.v[i],b=G.v[i+1],v0=G.v[v],v1=G.v[v+1],v2=G.v[v+2];
   if(v2.w<.5){ drop(); return; }
   float s=a.w/TPL_TALL,c=cos(b.z),n=sin(b.z);
   mat2 turn=mat2(c,n,-n,c);
   vec3 q=v0.xyz*s; q.xz=turn*q.xz;
   vec3 nn=v1.xyz; nn.xz=turn*nn.xz;
   vNormal=nn; vTint=v2; vCard=vec2(v0.w,v1.w);
   // Bark texture runs in metres along the wood; leaf seeds follow the cell.
   if(abs(v2.w-4.)<.01) vCard.y*=s;
   else {
      // The capture tree's autumn code is replaced by this placement's.
      float sp=mod(floor(v2.x),4.);
      int code=v2.w>=2. && v2.w<3. ? autumnCode(treePoint(ivec2(b.xy)),sp>.5 && sp<1.5 ? 1 : sp>1.5 ? 4 : 0) : 0;
      vTint.x=sp+4.*float(code)+fract(treeSeed(ivec2(b.xy)));
   }
   emit(a.xyz+q);
}
// Beyond the real trees' window, every continent tree stands in as a
// low-poly model at the same place, size and species, out to +-448 m: a
// three-sided trunk under an eight-faced crown, two four-sided cones for a
// fir, or a fan of five fronds for a palm.
const int LOD_WINDOW=112,LOD_V=42;
void treeStandIn(){
   int id=gl_VertexIndex/LOD_V,k=gl_VertexIndex%LOD_V;
   if(id>=LOD_WINDOW*LOD_WINDOW){ drop(); return; }
   ivec2 cell=windowCell(id,LOD_WINDOW);
   ivec2 rel=cell-(ivec2(floor((EYE.xz-ORIGIN)/STEP))-TREE_WINDOW/2);
   if(all(greaterThanEqual(rel,ivec2(0))) && all(lessThan(rel,ivec2(TREE_WINDOW)))){ drop(); return; }
   if(homeCell(cell)){ drop(); return; }
   vec2 p=treePoint(cell);
   if(farMask(p)<=0.){ drop(); return; }
   float tall,g; int species;
   vec4 rt,rr;
   if(cellRecord(cell,rt,rr)){
      if(rt.z<.5){ drop(); return; }
      tall=rt.y; species=int(rt.z+.5)-1; g=rt.x+.12;
   } else {
      if(!treeAt(cell,p,tall,species)){ drop(); return; }
      g=shape(p,4u);
   }
   if(hidden(vec3(p.x,g+tall*.5,p.y),tall*.75)){ drop(); return; }
   float seed=treeSeed(cell),turn=seed*6.2831853;
   vec2 lean=treeLean(cell,tall,species);
   int tri=k/3,cn=k%3;
   vec3 A,B,C; float part=1.;
   float trunkTop=species==3 ? tall*.30 : species==2 ? tall : species==4 ? tall*.78 : tall*.52;
   vec3 top=vec3(lean.x*(species==2 ? 1. : .5),trunkTop,lean.y*(species==2 ? 1. : .5));
   if(tri<6){
      int side=tri/2; float a0=float(side)*2.0943951+turn,a1=a0+2.0943951;
      float w=tall*(species==2 ? .022 : species==1 ? .020 : .030);
      vec3 b0=vec3(cos(a0),0,sin(a0))*w,b1=vec3(cos(a1),0,sin(a1))*w;
      vec3 t0=top+b0*.55,t1=top+b1*.55; b0.y-=.3; b1.y-=.3;
      if(tri%2==0){ A=b0; B=t0; C=b1; } else { A=b1; B=t0; C=t1; }
      part=0.;
   } else if(species==3){
      int f=tri-6; bool up=f>=4;
      float a0=float(f%4)*1.5707963+turn,a1=a0+1.5707963;
      float y0=up ? tall*.58 : tall*.18,y1=up ? tall : tall*.74,r=tall*(up ? .15 : .24);
      vec3 o=vec3(lean.x,0,lean.y)*(up ? .9 : .5);
      A=o+vec3(cos(a0)*r,y0,sin(a0)*r); B=o+vec3(0,y1,0); C=o+vec3(cos(a1)*r,y0,sin(a1)*r);
   } else if(species==2){
      int f=tri-6;
      if(f>=5){ drop(); return; }
      float a=float(f)*1.2566371+turn,len=tall*.42;
      vec3 d=vec3(cos(a),0,sin(a)),side=vec3(-d.z,0,d.x);
      A=top+side*len*.12; B=top+d*len+vec3(0,-len*.45,0); C=top-side*len*.12;
      A.y+=len*.08; C.y+=len*.08;
   } else {
      int f=tri-6; bool up=f<4;
      float a0=float(f%4)*1.5707963+turn+.785,a1=a0+1.5707963;
      float r=tall*(species==1 ? .21 : species==4 ? .36 : .31),sq=species==4 ? .42 : species==1 ? 1.25 : .85;
      vec3 mid=top+vec3(0,r*sq*(species==4 ? .55 : .70),0);
      A=mid+vec3(cos(a0)*r,0,sin(a0)*r); C=mid+vec3(cos(a1)*r,0,sin(a1)*r);
      B=mid+vec3(0,(up ? 1. : -.75)*r*sq,0);
      if(!up){ vec3 t_=A; A=C; C=t_; }
   }
   vec3 n=normalize(cross(B-A,C-A));
   vec3 mid3=(A+B+C)/3.,axis=vec3(top.x,mid3.y,top.z);
   if(dot(n,mid3-axis)<0. && part>0. && species!=2) n=-n;
   if(part==0. && dot(n,mid3-vec3(0,mid3.y,0))<0.) n=-n;
   if(species==2 && n.y<0.) n=-n;
   vNormal=n; vTint=vec4(float(species)+8.*float(autumnCode(p,species)),part,.62+.38*max(n.y,0.),18.); vCard=vec2(0);
   vec3 q=cn==0 ? A : cn==1 ? B : C;
   emit(vec3(p.x,g-.12,p.y)+q);
}
void rockVertexBody(ivec2 cell,vec3 root,float size,float tint,int k){
   const int N=4;
   int face=k/(N*N*6),q=(k/6)%(N*N);
   vec2 c=(vec2(q%N,q/N)+CORNER[k%6]*.5+.5)/float(N)*2.-1.;
   vec3 d=face<2 ? vec3(face==0 ? 1. : -1.,c) : face<4 ? vec3(c.y,face==2 ? 1. : -1.,c.x) : vec3(c,face==4 ? 1. : -1.);
   d=normalize(d); float r=1.35;
   for(uint i=0u;i<11u;i++){
      vec3 n=normalize(vec3(cellHash(cell,40u+i),cellHash(cell,60u+i),cellHash(cell,80u+i))*2.-1.);
      float a=dot(d,n); if(a>.05) r=min(r,(.72+.22*cellHash(cell,100u+i))/a);
   }
   vNormal=d; vTint=vec4(tint,0,smoothstep(-.7,.5,d.y)*.7+.3,7.); vCard=vec2(0);
   emit(root+d*r*size*vec3(1.15,.80,1));
}
void rockCulled(){
   if(uint(gl_InstanceIndex)>=ROCK_CAP){ drop(); return; }
   CullDraws C=cullDraws();
   uint at=TREE_CAP*3u+uint(gl_InstanceIndex)*2u;
   vec4 a=C.recs[at],b=C.recs[at+1u];
   ivec2 cell=ivec2(floatBitsToInt(a.x),floatBitsToInt(a.y));
   rockVertexBody(cell,vec3(b.x,a.z,b.y),a.w,b.z,gl_VertexIndex);
}
void rock(){
   const int N=4; int per=N*N*36,id=gl_VertexIndex/per,k=gl_VertexIndex%per;
   bool window=MODE==16;
   ivec2 cell=window ? windowCell(id,ROCK_WINDOW) : ivec2(id%COLUMNS,id/COLUMNS); vec2 p; float size;
   if(window && (id>=ROCK_WINDOW*ROCK_WINDOW || homeCell(cell))) { drop(); return; }
   vec4 rt,rr;
   if(window && cellRecord(cell,rt,rr)){
      if(rr.x<=0.) { drop(); return; }
      size=rr.x; p=ORIGIN+(vec2(cell)+.1+.8*vec2(cellHash(cell,31u),cellHash(cell,32u)))*STEP;
   } else if(!rockAt(cell,p,size)) { drop(); return; }
   if(!window && columnHidden(p,-5.,90.,1.25)) { drop(); return; }
   // Sunk deeper on a slope so the uphill side never shows a gap.
   float tilt_=min(steepness(p,max(size,.5)),1.2);
   vec3 root=vec3(p.x,meshGround(p)-size*(.21+.38*tilt_),p.y);
   if(hidden(root,size*1.5)) { drop(); return; }
   rockVertexBody(cell,root,size,cellHash(cell,35u),k);
}
// Sea life is drawn before the transmitting surface, visible both through
// shallow water and while diving: clustered two-blade seagrass beds near
// shore, deeper kelp, and up to 16 schools of 20 fish over the bed.
const int KELP_N=64,KELP_BLADES=2,KELP_SEG=4,KELP_V=KELP_SEG*6,KELP_ALL=KELP_N*KELP_N*KELP_BLADES*KELP_V;
const int SCHOOLS=16,FISH=20,FISH_V=12;
void sealife(){
   int k=gl_VertexIndex;
   if(k<KELP_ALL){
      int plant=k/KELP_V,v=k%KELP_V,seg=v/6;
      int id=plant/KELP_BLADES,bladeIdx=plant%KELP_BLADES;
      ivec2 cell=ivec2(floor(EYE.xz/1.45))-KELP_N/2+ivec2(id%KELP_N,id/KELP_N);
      vec2 h=hash2(vec2(cell)*1.37+4.1+float(bladeIdx)*13.7);
      float bedPatch=value(vec2(cell)*.19+2.7);
      float cellChance=mix(.36,.84,smoothstep(.28,.72,bedPatch));
      if(h.x>cellChance) { drop(); return; }
      vec2 p=(vec2(cell)+.12+.76*hash2(vec2(cell)*2.3+9.+float(bladeIdx)*5.3))*1.45;
      if(distance(p,EYE.xz)>=48. || distance(p,vec2(-80.,-94.))<13. || columnHidden(p,-26.,SEA+.5,1.5)) { drop(); return; }
      float bed=meshGround(p),depth=SEA-bed;
      // Keep plants submerged below the conservative swell trough bound.
      float lowSurface=SEA-(.049+.022)*1.35-.14;
      float wet=smoothstep(.14,.55,depth)*(1.-smoothstep(24.,30.,depth));
      float lod=1.-smoothstep(36.,48.,distance(vec3(p.x,bed,p.y),EYE));
      float grow=wet*lod;
      if(grow<=0.) { drop(); return; }
      float deep=smoothstep(2.4,5.5,depth);
      if(deep>.45 && h.x>mix(cellChance,.42,deep)) { drop(); return; }
      float tall=min(mix(.22+.68*h.y,1.2+3.6*h.y,deep),max(0.,lowSurface-bed))*grow;
      if(tall<=.02) { drop(); return; }
      vec2 c=CORNER[v%6]*.5+.5;
      float t=(float(seg)+c.y)/float(KELP_SEG);
      float surge=mix(1.05,.68,deep);
      vec2 sway=vec2(sin(TIME*surge+h.x*30.+t*2.4+p.x*.25),cos(TIME*(surge*.78)+h.y*20.+t*1.9+p.y*.25))*.38*t*t;
      // Near the surface, follow the same wind fronts as the grass.
      sway+=vec2(.80,.42)*WIND*(.04+.12*gust(p))*(1.-.85*deep)*t*t;
      vec2 lean=vec2(cos(h.x*6.2831853+float(bladeIdx)*2.1),sin(h.x*6.2831853+float(bladeIdx)*2.1))*(.26-.12*deep)*t*t;
      vec3 q=vec3(p.x,bed-.04+tall*(t-.11*t*t),p.y); q.xz+=(lean+sway*.36)*tall;
      vec3 view=normalize(EYE-q),right=normalize(cross(vec3(0,1,0),view));
      float w=mix(.055+.035*h.y,.08+.05*h.y,deep)*(1.-.65*t)*(.85+.30*sin(t*8.+h.x*6.))*grow;
      q+=right*(c.x*2.-1.)*w;
      vNormal=normalize(vec3(view.x,.28*(1.-deep),view.z));
      vTint=vec4(h.x*2.6,t,deep,10.); vCard=vec2(c.x,t);
      emit(q); return;
   }
   k-=KELP_ALL;
   int f=k/FISH_V,v=k%FISH_V,school=f/FISH;
   if(school>=SCHOOLS) { drop(); return; }
   ivec2 home=ivec2(floor(EYE.xz/24.))+ivec2(school%4-2,school/4-2);
   vec2 hs=hash2(vec2(home)*1.7+3.3);
   if(hs.x>.7) { drop(); return; }
   vec2 centre=(vec2(home)+.5)*24.;
   float spin=(hs.y>.5 ? 1. : -1.)*(.16+.10*hs.x),a=TIME*spin+hs.y*6.2832;
   vec2 at=centre+vec2(cos(a),sin(a))*(5.+4.*hs.y);
   if(hidden(vec3(at.x,SEA-2.,at.y),14.)) { drop(); return; }
   float bed=ground(at);
   if(SEA-bed<1.6 || distance(at,vec2(-80.,-94.))<15.) { drop(); return; }
   vec3 hf=vec3(hash2(vec2(float(f))*3.1+hs*7.),hash(vec2(float(f))*1.9+hs.yx*5.));
   vec3 off=(hf-.5)*vec3(2.6,1.0,2.6);
   off.xz+=.18*vec2(sin(TIME*1.3+hf.x*9.),cos(TIME*1.1+hf.z*9.));
   vec3 pos=vec3(at.x+off.x,mix(bed+.8,SEA-.7,.35+.3*hs.x)+off.y,at.y+off.z);
   vec3 dir=normalize(vec3(-sin(a),0.,cos(a))*sign(spin)),side=vec3(-dir.z,0.,dir.x),up=vec3(0,1,0);
   float len=.24+.20*hf.x,high_=.32*len,flap=sin(TIME*(8.+3.*hf.y)+hf.x*20.)*len*.16;
   vec2 c=CORNER[v%6];
   vec3 q;
   if(v<6){
      // The body: a side-on card, its rear half bending with the tail.
      q=pos+dir*c.x*len*.5+up*c.y*high_*.5+side*flap*.35*max(-c.x,0.);
      vCard=c;
   } else {
      // The tail fin flaps behind it.
      float u=c.x*.5+.5;
      q=pos-dir*len*(.45+.30*u)+up*c.y*high_*(.25+.45*u)+side*flap*(.35+.65*u);
      vCard=vec2(2.+c.x,c.y);
   }
   vNormal=side; vTint=vec4(hs.y,hf.y,.9,11.);
   emit(q);
}
// Closed fallen wood: four shared hexagonal rings and two convex end caps.
// Every wall/cap seam uses the same integer ring/point address, including the
// angular wrap, so neither curved joints nor the cut ends expose a hole.
const int WOOD_SIDES=6,WOOD_SECTIONS=3;
const int WOOD_BODY=WOOD_SECTIONS*WOOD_SIDES*6,WOOD_VERTS=WOOD_BODY+2*(WOOD_SIDES-2)*3;
vec3 deadwoodBase(vec2 origin,vec2 dir,float len,float curve,int ring){
   float t=float(ring)/float(WOOD_SECTIONS);
   vec2 perp=vec2(-dir.y,dir.x);
   vec2 p=origin+dir*(t-.5)*len+perp*curve*4.*t*(1.-t);
   return vec3(p.x,meshGround(p),p.y);
}
void deadwood(int k,vec3 anchor,vec2 origin,float heading,float len,float curve,float radius,float taper,float seed,float lod){
   if(k>=WOOD_VERTS){ drop(); return; }
   bool cap=k>=WOOD_BODY;
   int ring,point;
   float grainAngle=0.;
   if(!cap){
      int face=k/6;
      vec2 c=CORNER[k%6]*.5+.5;
      ring=face/WOOD_SIDES+int(c.y);
      point=(face%WOOD_SIDES+int(c.x))%WOOD_SIDES;
      grainAngle=(float(face%WOOD_SIDES)+c.x)*6.2831853/float(WOOD_SIDES);
   } else {
      int face=(k-WOOD_BODY)/3,end=face/(WOOD_SIDES-2),tri=face%(WOOD_SIDES-2),corner=k%3;
      ring=end*WOOD_SECTIONS;
      // Start cap reverses the end fan's winding. Ring zero stays a real
      // perimeter vertex; the hexagon needs only four triangles per end.
      point=corner==0 ? 0 : tri+(corner==(end==0 ? 1 : 2) ? 2 : 1);
   }
   vec2 dir=vec2(cos(heading),sin(heading));
   vec3 base=deadwoodBase(origin,dir,len,curve,ring);
   vec3 before=ring==0 ? base : deadwoodBase(origin,dir,len,curve,ring-1);
   vec3 after=ring==WOOD_SECTIONS ? base : deadwoodBase(origin,dir,len,curve,ring+1);
   vec3 axis=normalize(after-before);
   vec3 u=normalize(cross(vec3(0,1,0),axis)),v=cross(axis,u);
   float t=float(ring)/float(WOOD_SECTIONS),a=float(point)*6.2831853/float(WOOD_SIDES);
   float r=radius*(1.-taper*t);
   float shape=1.+.035*cos(float(point)*2.1+seed*11.)+.025*sin(float(point)*3.1+seed*21.);
   vec2 section=vec2(cos(a),sin(a))*shape;
   vec3 radial=u*cos(a)+v*sin(a);
   // Follow the rendered terrain and settle the underside slightly into it.
   // Account for the ring's tilt so wood does not float on a sloping bank.
   base.y+=r*(.68*v.y-.08);
   vec3 q=base+radial*r*shape;
   vec3 n=cap ? axis*(ring==0 ? -1. : 1.) : normalize(radial+axis*(radius*taper/max(len,.01)));
   vNormal=n; vTint=vec4(seed,cap ? 2.+t : t,.60+.35*max(n.y,0.),13.);
   vCard=cap ? section : vec2(t*len,grainAngle);
   emit(anchor+(q-anchor)*lod);
}
// Each actual tree owns one compact floor patch. This follows the fixed tree
// lattice exactly (including CPU collisions), and avoids searching for nearby
// trees in every vertex of the eye-relative ground-prop pass.
void forestProps(){
   const int PER=WOOD_VERTS;
   int id=gl_VertexIndex/PER,k=gl_VertexIndex%PER;
   ivec2 where_=ivec2(id%COLUMNS,id/COLUMNS);
   float kind=cellHash(where_,44u);
   if(kind>=.19 && k>=72){ drop(); return; }
   vec2 treePos=treePoint(where_); float tall; int species;
   if(!treeAt(where_,treePos,tall,species)) { drop(); return; }
   // Palm sand should remain open; fallen forest logs and leaf clumps belong
   // on the inland floor, not around every palm along the beach.
   if(species==2) { drop(); return; }
   if(distance(treePos,EYE.xz)>=42.) { drop(); return; }
   if(kind<.19 && distance(treePos,EYE.xz)>=34.) { drop(); return; }
   if(columnHidden(treePos,-5.,100.,1.35)) { drop(); return; }
   vec3 patchRoot=vec3(treePos.x,meshGround(treePos),treePos.y);
   float dist=distance(patchRoot,EYE),lod=1.-smoothstep(78.,100.,dist);
   if(lod<=0. || hidden(patchRoot+vec3(0,.25,0),2.6)) { drop(); return; }
   vec2 cell=vec2(where_);
   // Fallen logs belong among inland trees. Keep the sandy grass transition
   // clear too: otherwise several nearby trees each contribute a large log.
   if(kind<.19 && coast(treePos,min(plots(treePos),bunker(treePos)),massif(treePos))>23.) { drop(); return; }
   if(kind<.19){
      float angle=cellHash(where_,45u)*6.2831853;
      float len=1.1+1.3*cellHash(where_,46u),r=.09+.08*cellHash(where_,47u);
      deadwood(k,patchRoot,treePos,angle,len,.18,r,.40,cellHash(where_,48u),lod);
   } else if(kind<.72 || species==2){
      // Twelve dry leaves with independent rotations and positions on the
      // ground. Card edges are cut into pointed, lobed outlines in fragment.
      int leaf=k/6;
      vec2 c=CORNER[k%6],h=hash2(cell*1.77+float(leaf)*3.11);
      float a=hash(cell*2.7+float(leaf)*4.37)*6.2831853;
      float cs=cos(a),sn=sin(a);
      float radius=(.48+1.55*h.x),dir=h.y*6.2831853;
      vec2 at=treePos+vec2(cos(dir),sin(dir))*radius;
      float size=.08+.09*hash(cell*3.5+float(leaf)*5.17);
      vec2 offset=mat2(cs,-sn,sn,cs)*c*size;
      vNormal=vec3(0,1,0); vTint=vec4(h.x,species==4 ? .22 : species==3 ? .68 : .42,10.+float(autumnCode(treePos,species)&3),14.);
      vCard=c;
      emit(vec3(at.x+offset.x*lod,meshGround(at)+.018+float(leaf%3)*.004,at.y+offset.y*lod));
   } else {
      // Spend the same 72 vertices on one complete plant with a cupped
      // corolla, a raised centre and leaves attached along its stem.
      vec2 h=hash2(cell*2.11);
      float dir=h.x*6.2831853,rad=.75+1.10*h.y;
      vec2 at=treePos+vec2(cos(dir),sin(dir))*rad;
      float high_=.28+.22*hash(cell*1.9);
      vec3 foot=vec3(at.x,meshGround(at),at.y);
      float wind=gust(at);
      vec2 sway=vec2(cos(dir),sin(dir))*.10+vec2(.80,.42)*WIND*(.035+.16*wind*wind);
      sway+=.025*WIND*vec2(sin(TIME*2.1+h.x*23.),cos(TIME*1.9+h.y*29.));
      wildflower(k,foot,high_,.065+.025*h.y,h.y,sway,lod);
   }
}
// Ground props in cells round the eye: fallen wood and stones in clearings,
// with rare isolated driftwood on sand. Eye-relative cells also cover the east
// beach beyond the fixed tree/rock lattice.
void props(){
   const int PER=WOOD_VERTS;
   int id=gl_VertexIndex/PER,k=gl_VertexIndex%PER;
   float pace=REACH*2./float(CELLS);
   vec2 cell=vec2(id%CELLS,id/CELLS)-float(CELLS)*.5+floor(EYE.xz/pace);
   float seed=hash(cell+11.3);
   if(seed>.62) { drop(); return; }
   float pick=fract(seed*53.1+hash(cell+2.9));
   if(pick>=.78 && k>=24){ drop(); return; }
   vec2 p=(cell+.15+.7*hash2(cell+5.1))*pace;
   float dist=distance(p,EYE.xz);
   float farEdge=min(REACH*(.8+.2*seed),pick<.78 ? 34. : 42.);
   if(dist>=farEdge) { drop(); return; }
   if(farMask(p)<=0. && columnHidden(p,-5.,90.,1.2)) { drop(); return; }
   float edge=plots(p);
   if((edge<2. && edge<1.+trodden(p)) || entrancePad(p) || lane(p) || onRock(p)) { drop(); return; }
   float landEdge=min(edge,bunker(p)),m=massif(p),e=coast(p,landEdge,m);
   float ceiling=5.+m*(5.+72.*m);
   if(hidden(vec3(p.x,(ceiling-4.)*.5,p.y),(ceiling+4.)*.5+1.6)) { drop(); return; }
   // Match the sand transition used in the ground fragment. A nearly bare
   // shore reads better than a scatter of long sticks even at the grass edge.
   float sandZone=smoothstep(23.,31.,e+5.*value(p*.35)-2.);
   if(sandZone>.025 && hash(cell+83.7)>.008) { drop(); return; }
   float beach=smoothstep(25.,36.,e)*(1.-smoothstep(49.,55.,e));
   float clr=clearing(p,landEdge,m,e);
   if(seed>.05+.57*clr+.29*beach || e>55. || (m>.02 && steepness(p,1.)>.5)) { drop(); return; }
   float groundY=meshGround(p);
   if(beach>.01 && groundY<SEA+.20) { drop(); return; }
   vec3 propRoot=vec3(p.x,groundY,p.y);
   float lod=1.-smoothstep(farEdge-max(3.,REACH*.20),farEdge,distance(propRoot,EYE));
   if(lod<=0. || hidden(propRoot,1.6)) { drop(); return; }
   if(pick<.78){
      float th=hash(cell+7.7)*6.2831853,len=(.45+.85*hash(cell+8.1))*(1.+.35*beach);
      float bend=(hash(cell+9.4)-.5)*.30*len;
      float r=(.022+.03*hash(cell+6.6))*(1.+.65*beach);
      deadwood(k,propRoot,p,th,len,bend,r,.45,hash(cell+4.4),lod);
   } else {
      // One occasional substantial stone instead of a trio of tiny
      // pebbles in every gap. The other slots are discarded.
      int st=k/24,f=(k%24)/3,v=k%3;
      if(st>0) { drop(); return; }
      vec3 sg=vec3((f&1)==0 ? 1. : -1.,(f&2)==0 ? 1. : -1.,(f&4)==0 ? 1. : -1.);
      vec3 d=v==0 ? vec3(sg.x,0,0) : v==1 ? vec3(0,sg.y,0) : vec3(0,0,sg.z);
      vec2 sc=cell+float(st)*3.1;
      float size=.12+.19*pow(hash(sc+1.3),2.);
      float jit=.78+.40*hash(sc+d.xz*1.7+d.y*3.3);
      float ro=hash(sc+2.2)*6.2831853;
      vec3 q=d*jit*vec3(1.2,.62,1.)*size;
      q.xz=mat2(cos(ro),-sin(ro),sin(ro),cos(ro))*q.xz;
      vec2 at=p+(hash2(sc+5.5)-.5)*(st==0 ? 0. : .9);
      vec3 root=vec3(at.x,meshGround(at)-.18*size,at.y);
      vNormal=normalize(sg); vTint=vec4(.30*hash(sc+3.3),1.,.55+.35*max(sg.y,0.),7.); vCard=vec2(0);
      emit(root+q*lod);
   }
}
// Emits the 3 camera-facing faces (18 vertices) of an axis-aligned box.
void emitCameraBoxFaces(vec3 bMin,vec3 bMax,vec3 eyeLocal,int k,out vec3 localP){
   int face=k/6,v=k%6;
   vec2 c=CORNER[v]*.5+.5;
   vec3 mid=(bMin+bMax)*.5;
   if(face==0){
      float x=eyeLocal.x>=mid.x ? bMax.x : bMin.x;
      localP=vec3(x,mix(bMin.y,bMax.y,c.y),mix(bMin.z,bMax.z,c.x));
   } else if(face==1){
      float y=eyeLocal.y>=mid.y ? bMax.y : bMin.y;
      localP=vec3(mix(bMin.x,bMax.x,c.x),y,mix(bMin.z,bMax.z,c.y));
   } else {
      float z=eyeLocal.z>=mid.z ? bMax.z : bMin.z;
      localP=vec3(mix(bMin.x,bMax.x,c.x),mix(bMin.y,bMax.y,c.y),z);
   }
}
void voxTreeVertex(vec4 rec0,vec4 rec1,int k){
   if(k>=18 || rec0.w<=.1){ drop(); return; }
   vec3 root=rec0.xyz; float tall=rec0.w;
   float yaw=rec1.y;
   vec3 bMin=vec3(-.62*tall,-.06*tall,-.62*tall),bMax=vec3(.62*tall,1.08*tall,.62*tall);
   vec3 eyeLocal=voxWorldToLocal(EYE-root,yaw);
   vec3 lp; emitCameraBoxFaces(bMin,bMax,eyeLocal,k,lp);
   vec3 wp=root+voxLocalToWorld(lp,yaw);
   vNormal=vec3(0,1,0); vBlade=rec0; vGrassTurf=vec3(0); vGrassGI=vec4(0);
   vTint=vec4(float(floatBitsToInt(rec1.x)),yaw,rec1.z,20.); vCard=vec2(0);
   emit(wp);
}
void voxTreeCulled(){
   if(uint(gl_InstanceIndex)>=VOX_TREE_CAP){ drop(); return; }
   CullDraws C=cullDraws();
   uint at=TREE_CAP*3u+ROCK_CAP*2u+uint(gl_InstanceIndex)*2u;
   voxTreeVertex(C.recs[at],C.recs[at+1u],gl_VertexIndex);
}
void voxTreeFar(){
   if(gl_InstanceIndex<0 || gl_InstanceIndex>=VOX_FAR_CAP){ drop(); return; }
   ProbeGrid G=ProbeGrid(pc.probes);
   int at=VOX_FAR_INST+gl_InstanceIndex*2;
   voxTreeVertex(G.v[at],G.v[at+1],gl_VertexIndex);
}
void voxMergedCluster(){
   int k=gl_VertexIndex;
   if(k>=18 || gl_InstanceIndex<0 || gl_InstanceIndex>=VOX_MERGED_CAP){ drop(); return; }
   ProbeGrid G=ProbeGrid(pc.probes);
   int at=VOX_MERGED_INST+gl_InstanceIndex*2;
   vec4 r0=G.v[at],r1=G.v[at+1];
   vec3 bMin=vec3(r0.x-r0.w,r0.y,r0.z-r0.w);
   vec3 bMax=vec3(r0.x+r0.w,r1.x,r0.z+r0.w);
   vec3 lp; emitCameraBoxFaces(bMin,bMax,EYE,k,lp);
   vNormal=vec3(0,1,0); vBlade=r0; vGrassTurf=r1.xyz; vGrassGI=vec4(0);
   vTint=vec4(r1.w,0.,0.,21.); vCard=vec2(0);
   emit(lp);
}
void voxRockCulled(){
   int k=gl_VertexIndex;
   if(k>=18 || uint(gl_InstanceIndex)>=VOX_ROCK_CAP){ drop(); return; }
   CullDraws C=cullDraws();
   uint at=TREE_CAP*3u+ROCK_CAP*2u+VOX_TREE_CAP*2u+uint(gl_InstanceIndex)*2u;
   vec4 r0=C.recs[at],r1=C.recs[at+1u];
   float s=max(r0.w,.2);
   vec3 ext=vec3(s*1.20,s*.86,s*1.08);
   vec3 bMin=r0.xyz-ext,bMax=r0.xyz+ext;
   vec3 lp; emitCameraBoxFaces(bMin,bMax,EYE,k,lp);
   vNormal=vec3(0,1,0); vBlade=r0; vGrassTurf=r1.xyz; vGrassGI=vec4(0);
   vTint=vec4(r1.x,r1.y,r1.z,22.); vCard=vec2(0);
   emit(lp);
}
#ifdef NY_BLADES
layout(local_size_x=64) in;
// Evaluate one voxel inside a normalized tree template (tall=10 m, no wind).
uint evalTreeVoxel(int tplIdx,ivec3 p,int species,float seed,ivec2 tplCell){
   const float tall=10.;
   vec3 q=vec3(
      ((float(p.x)+.5)/float(VOX_W)-.5)*1.24*tall,
      (((float(p.y)+.5)/float(VOX_H))*1.14-.06)*tall,
      ((float(p.z)+.5)/float(VOX_W)-.5)*1.24*tall
   );
   float jitter=hash(vec3(p).xz+float(p.y)*1.73+seed*19.1);
   // Trunk along stemOffset curve (extends slightly below ground for hillsides).
   float up=q.y/tall,span=stemSpan(species);
   if(up>=-.06 && up<=span){
      float t=clamp(up/span,0.,1.);
      vec2 sc=stemOffset(max(up,0.),tall,seed,species,vec2(0),vec2(0));
      // At least half a voxel, so the trunk never breaks up.
      float r=max(stemRadius(t,tall,species)*1.55,.62*tall*1.24/float(VOX_W));
      if(length(q.xz-sc)<=r) return 1u;
   }
   // Conifer (fir): tiered conical whorls.
   if(species==3){
      float u=(up-.16)/.88;
      if(u>=0. && u<=1.){
         float tier=.70+.36*fract(u*5.2+seed);
         float r=tall*(.30-.25*u)*tier;
         float d=length(q.xz);
         if(d<=r*(.92+.18*jitter)) return (d>r*.62 || u>.72) ? 3u : 2u;
      }
      return 0u;
   }
   // Palm: radiating arching frond blades near crown top.
   if(species==2){
      vec2 top=stemOffset(span,tall,seed,2,vec2(0),vec2(0));
      vec3 rel=q-vec3(top.x,tall*span,top.y);
      float r=length(rel.xz);
      if(r>.25 && r<tall*.50){
         float ang=atan(rel.z,rel.x)+seed*6.2831853;
         float frond=abs(fract(ang*1.1140846)-.5); // ~7 fronds
         float archY=rel.y+r*.36-r*r*.045;
         if(frond<.26 && abs(archY)<.85) return (rel.y>-.3 || r>tall*.28) ? 3u : 2u;
      }
      return 0u;
   }
   // Broadleaf (oak, birch, umbrella): exact crownVolume ellipsoid union.
   int sats=crownSats(species,seed),lobes=crownLobes(species);
   int count=1+sats+lobes;
   float best=9.;
   for(int vol=0;vol<count;vol++){
      vec3 c,sq; float rad; bool bush;
      crownVolume(vol,tall,seed,vec2(tplCell),species,vec2(0),vec2(0),c,rad,sq,bush);
      if(bush) continue;
      vec3 er=max(rad*sq*1.18,vec3(.55));
      float d=length((q-c)/er);
      best=min(best,d);
   }
   if(best<1.00+.16*(jitter-.5)){
      return (up>.54 || best>.74) ? 3u : 2u;
   }
   return 0u;
}
// Mode 92: bake 15 x 32x40x32 2-bit voxel templates on GPU once at startup.
void bakeTreeVoxels(int id){
   const int TOTAL=TPL_SPECIES*TPL_VARIANTS*VOX_VEC4;
   if(id>=TOTAL) return;
   ProbeGrid G=ProbeGrid(pc.probes);
   int tplIdx=id/VOX_VEC4,v4Idx=id%VOX_VEC4;
   int species=tplIdx/TPL_VARIANTS,variant=tplIdx%TPL_VARIANTS;
   ivec2 tplCell=ivec2(9000+variant*37+species*5,9000+species*11);
   float seed=treeSeed(tplCell);
   vec4 outW=vec4(0);
   for(int c=0;c<4;c++){
      int wordIdx=v4Idx*4+c;
      uint packed=0u;
      for(int b=0;b<16;b++){
         int lin=wordIdx*16+b;
         int px=lin%VOX_W,pz=(lin/VOX_W)%VOX_W,py=lin/(VOX_W*VOX_W);
         uint m=evalTreeVoxel(tplIdx,ivec3(px,py,pz),species,seed,tplCell);
         packed|=(m<<uint(b*2));
      }
      if(c==0) outW.x=uintBitsToFloat(packed);
      else if(c==1) outW.y=uintBitsToFloat(packed);
      else if(c==2) outW.z=uintBitsToFloat(packed);
      else outW.w=uintBitsToFloat(packed);
   }
   G.v[VOX_TEMPLATES+id]=outW;
   if(id==0) G.v[VOX_FLAG]=vec4(1.,0.,0.,0.);
}
// Keep each distant crown on its own planting cell. The 4x4 outer
// grid selects the same representative as each inner group of four.
// A world-seeded taper removes the others gradually before the handoff.
void mergeForest(int id){
   const int GRID=72,CELLS_R=GRID*GRID;
   if(id>=CELLS_R*2 || pc.giFrame.w==0 || !voxelTreesReady()) return;
   int ring=id/CELLS_R,bi=id%CELLS_R,span=ring==0 ? 2 : 4;
   float stepM=STEP*float(span);
   ivec2 bc=ivec2(floor((EYE.xz-ORIGIN)/stepM))-GRID/2+ivec2(bi%GRID,bi/GRID);
   vec2 centre=ORIGIN+(vec2(bc)+.5)*stepM;
   float d=distance(centre,EYE.xz);
   if(ring==0 ? (d<265. || d>559.) : (d<511. || d>1130.)) return;
   if(length(centre-vec2(-30,10))<305.) return;
   for(int i=0;i<4;i++){
      ivec2 off=ivec2(i&1,i>>1),cell=bc*span+off*(span/2);
      ivec2 pair=cell>>1;
      int pick=int(cellHash(pair,197u)*4.);
      if(ring==1) cell+=ivec2(pick&1,pick>>1);
      vec2 p=treePoint(cell);
      float dist=distance(p,EYE.xz);
      if(ring==0 ? (dist<280. || dist>=540.) : (dist<540. || dist>=1100.)) continue;
      if(farMask(p)<=0. || homeCell(cell)) continue;
      float seed=treeSeed(cell);
      bool keeper=((cell.x&1)+2*(cell.y&1))==pick;
      float end=keeper ? 955.+145.*seed : 412.+125.*seed;
      float fade=1.-smoothstep(end-95.,end,dist);
      if(fade<=0.) continue;
      float tall; int sp;
      if(!treeAt(cell,p,tall,sp)) continue;
      float gy=meshGround(p)-.12;
      if(hidden(vec3(p.x,gy+.5*tall,p.y),tall)) continue;
      float width=tall*(sp==3 ? .28 : .41)*fade*(1.+.38*smoothstep(360.,575.,dist));
      TreeDraws D=voxMergedDraw();
      uint slot=atomicAdd(D.d[1],1u);
      if(slot>=uint(VOX_MERGED_CAP)){ atomicMin(D.d[1],uint(VOX_MERGED_CAP)); return; }
      ProbeGrid G=ProbeGrid(pc.probes);
      int at=VOX_MERGED_INST+int(slot)*2;
      G.v[at]=vec4(p.x,gy,p.y,max(.02,width));
      G.v[at+1]=vec4(gy+tall*fade,float(sp),seed,float(ring));
   }
}
// A far tree past the real trees' window joins its voxel tier (when active)
// or its mesh-optimizer template. Off-screen trees and hero cells are skipped.
void treeInstance(ivec2 cell,vec2 p,float foot,float tall,int species){
   if(pc.giFrame.w!=0 && voxelTreesReady()){
      ivec2 rel=cell-(ivec2(floor((EYE.xz-ORIGIN)/STEP))-TREE_WINDOW/2);
      if(all(greaterThanEqual(rel,ivec2(0))) && all(lessThan(rel,ivec2(TREE_WINDOW)))) return;
      float dist=length(p-EYE.xz);
      if(dist>=280.) return;
      vec3 root=vec3(p.x,foot,p.y);
      if(hidden(root+vec3(0,tall*.5,0),tall*.8)) return;
      float seed=treeSeed(cell);
      int variant=int(fract(seed*7.31)*float(TPL_VARIANTS))%TPL_VARIANTS;
      int tplIdx=species*TPL_VARIANTS+variant;
      TreeDraws D=voxFarDraw();
      uint slot=atomicAdd(D.d[1],1u);
      if(slot>=uint(VOX_FAR_CAP)){ atomicMin(D.d[1],uint(VOX_FAR_CAP)); return; }
      ProbeGrid G=ProbeGrid(pc.probes);
      int at=VOX_FAR_INST+int(slot)*2;
      G.v[at]=vec4(root,tall);
      G.v[at+1]=vec4(intBitsToFloat(tplIdx),seed*6.2831853,seed,dist);
      return;
   }
   if(!treeTemplates()) return;
   ivec2 rel=cell-(ivec2(floor((EYE.xz-ORIGIN)/STEP))-TREE_WINDOW/2);
   if(all(greaterThanEqual(rel,ivec2(0))) && all(lessThan(rel,ivec2(TREE_WINDOW)))) return;
   vec3 root=vec3(p.x,foot,p.y);
   if(hidden(root+vec3(0,tall*.5,0),tall*.8)) return;
   float seed=treeSeed(cell);
   int variant=int(fract(seed*7.31)*float(TPL_VARIANTS))%TPL_VARIANTS;
   int lod=length(p-EYE.xz)<260. ? 0 : 1;
   int draw=(species*TPL_VARIANTS+variant)*TPL_LODS+lod;
   TreeDraws D=treeDraws();
   uint slot=atomicAdd(D.d[draw*4+1],1u);
   if(slot>=uint(TPL_INST_CAP)){ atomicMin(D.d[draw*4+1],uint(TPL_INST_CAP)); return; }
   ProbeGrid G=ProbeGrid(pc.probes);
   int at=TPL_INST+(draw*TPL_INST_CAP+int(slot))*2;
   G.v[at]=vec4(root,tall);
   G.v[at+1]=vec4(vec2(cell),seed*6.2831853,0.);
}
// Mode 95: one invocation per template vertex, TPL_VARIANTS cells per
// species. Each vertex is stored relative to its root as three vec4:
// (position, card u), (normal, card v), tint; a dropped vertex keeps tint 0.
void treeCapture(int id){
   if(id>=TPL_SPECIES*TPL_VARIANTS*TREE_V) return;
   int t=id/TREE_V,k=id%TREE_V;
   TPL_CAPTURE=true; NO_GI=true;
   tplSpecies=t/TPL_VARIANTS;
   // Far out at sea, where nothing else grows; each variant its own cell.
   tplCell=ivec2(9000+(t%TPL_VARIANTS)*37+tplSpecies*5,9000+tplSpecies*11);
   treeVertex(0,k);
   ProbeGrid G=ProbeGrid(pc.probes);
   int at=TPL_RAW+id*3;
   G.v[at]=vec4(vPos-tplRoot,vCard.x); G.v[at+1]=vec4(vNormal,vCard.y); G.v[at+2]=vTint;
}
void cellRecords(int id){
   if(id>=CELL_WINDOW*CELL_WINDOW) return;
   ProbeGrid G=ProbeGrid(pc.probes);
   ivec2 cell=cellBase()+ivec2(id%CELL_WINDOW,id/CELL_WINDOW);
   int at=CELL_RECS+id*2;
   // Each record names its cell: a frame that skipped this pass leaves
   // records the readers then reject.
   vec4 t=vec4(0,0,0,float(cell.x)),r=vec4(0,float(cell.y),1,0);
   vec2 p=treePoint(cell);
   if(!homeCell(cell) && farMask(p)>0.){
      float tall; int species;
      if(treeAt(cell,p,tall,species)){
         t.xyz=vec3(meshGround(p)-.12,tall,float(species+1));
         treeInstance(cell,p,t.x,tall,species);
      }
      vec2 q; float size;
      if(rockAt(cell,q,size)) r.x=size;
   }
   G.v[at]=t; G.v[at+1]=r;
}
// One crown envelope + voxel record per tree cell (wind ignored): unified GI medium.
void giProxy(int id){
   if(id>=COLUMNS*26) return;
   ProbeGrid G=ProbeGrid(pc.probes);
   ivec2 cell=ivec2(id%COLUMNS,id/COLUMNS);
   int at=GI_TREES+id*2,vat=GI_VOX_TREES+id*2;
   vec2 p=treePoint(cell); float tall; int species;
   if(!treeAt(cell,p,tall,species)){
      G.v[at]=vec4(0); G.v[at+1]=vec4(1);
      G.v[vat]=vec4(0); G.v[vat+1]=vec4(0);
      return;
   }
   vec3 root=vec3(p.x,meshGround(p)-.12,p.y);
   float seed=treeSeed(cell);
   int variant=int(fract(seed*7.31)*float(TPL_VARIANTS))%TPL_VARIANTS;
   G.v[vat]=vec4(root,tall);
   G.v[vat+1]=vec4(float(species*TPL_VARIANTS+variant),seed*6.2831853,float(species),1.);
   vec2 lean=treeLean(cell,tall,species);
   vec3 centre,radii;
   if(species==3){
      vec2 o=stemOffset(.58,tall,seed,3,lean,vec2(0));
      centre=root+vec3(o.x,tall*.58,o.y); radii=vec3(tall*.20,tall*.40,tall*.20);
   } else if(species==2){
      vec2 o=stemCurve(1.,tall,seed,2,lean,vec2(0));
      centre=root+vec3(o.x,tall*stemSpan(2),o.y); radii=vec3(tall*.34,tall*.11,tall*.34);
   } else {
      vec3 c,squash; float rad; bool bush;
      crownVolume(0,tall,seed,vec2(cell),species,lean,vec2(0),c,rad,squash,bush);
      centre=root+c; radii=rad*squash*vec3(1.55,1.35,1.55);
   }
   G.v[at]=vec4(centre,1.); G.v[at+1]=vec4(radii,float(species));
}
vec3 giSunLight(vec3 sky_,out vec3 sun){
   sun=sky_;
   vec3 light=sunlight(sky_)*3.5;
   if(sky_.y< -.10){ sun=skyMoon(pc.sunKey); light=moonlight(sky_,sun); }
   return light*(1.-.86*smoothstep(.55,1.,STORM));
}
// Incoming radiance along one ray from a probe.
vec3 giTrace(vec3 o,vec3 d,vec3 sky_,vec3 sun,vec3 light){
   vec3 L=vec3(0); float T=1.,t=.20;
   vec3 leaf=vec3(.060,.150,.045);
   for(int s=0;s<30;s++){
      float dt=.40+.12*t; vec3 x=o+d*(t+dt*.5);
      float g=shape(x.xz,3u);
      if(x.y<g){
         vec3 nrm=normalize(vec3(g-shape(x.xz+vec2(.6,0),3u),.6,g-shape(x.xz+vec2(0,.6),3u)));
         vec3 alb=g<SEA+1.2 ? vec3(.42,.36,.26) : vec3(.085,.150,.045);
         float wgt; vec3 amb=giIrradiance(x,.3,nrm,wgt);
         if(wgt<=0.) amb=skyRadiance(normalize(vec3(.2,1.,-.1)),sky_,STORM)*1.25*(.62+.38*nrm.y);
         L+=T*alb*(light*max(0.,dot(nrm,sun))*giSunThrough(x+nrm*.2,sun)+amb);
         return L;
      }
      float sigma=giFoliage(x);
      if(sigma>0.){
         float a=1.-exp(-sigma*dt);
         float wgt; vec3 amb=giIrradiance(x,x.y-g,-d,wgt);
         if(wgt<=0.) amb=skyRadiance(normalize(vec3(.2,1.,-.1)),sky_,STORM)*.6;
         // Randomly oriented leaves: half face the sun on average, and
         // thin leaves pass a little light through.
         L+=T*a*leaf*(light*giSunThrough(x,sun)*.62+amb);
         T*=1.-a;
         if(T<.02) return L;
      }
      t+=dt; if(t>48.) break;
   }
   return L+T*skyRadiance(d,sky_,STORM)*1.25;
}
void giUpdate(int id){
   // giFrame: x = rotating slice, z = stride (4 warming/moving, 16 steady).
   int stride=pc.giFrame.z>0 ? pc.giFrame.z : 4;
   int probe=id*stride+(pc.giFrame.x&(stride-1));
   if(probe>=GI_PROBES) return;
   ProbeGrid G=ProbeGrid(pc.probes);
   int layer=probe/(GI_N*GI_N),iz=(probe/GI_N)%GI_N,ix=probe%GI_N;
   ivec2 o=ivec2(floor(EYE.xz/GI_SPACE))-GI_N/2;
   ivec2 c=o+giWrap(ivec2(ix,iz)-o);
   vec2 xz=(vec2(c)+.5)*GI_SPACE;
   float g=ground(xz);
   vec3 pos=vec3(xz.x,max(g,SEA)+giHeight(layer),xz.y);
   vec3 sky_=skySun(pc.sunKey),sun; vec3 light=giSunLight(sky_,sun);
   vec4 sr=vec4(0),sg=vec4(0),sb=vec4(0);
   const int RAYS=16;
   float spin=hash(vec2(float(probe),float(pc.giFrame.x%4096)*.61803))*6.2831853;
   for(int r=0;r<RAYS;r++){
      // Spherical Fibonacci directions, rotated each update.
      float z=1.-(float(r)+.5)*2./float(RAYS),ring=sqrt(max(0.,1.-z*z));
      float a=float(r)*2.3999632+spin;
      vec3 d=vec3(cos(a)*ring,z,sin(a)*ring);
      vec3 L=giTrace(pos,d,sky_,sun,light);
      vec4 y=vec4(.282095,.488603*d.x,.488603*d.y,.488603*d.z);
      sr+=L.r*y; sg+=L.g*y; sb+=L.b*y;
   }
   float norm=12.5663706/float(RAYS);
   sr*=norm; sg*=norm; sb*=norm;
   int at=giSlot(c,layer);
   vec4 meta=G.v[at+3];
   bool fresh=meta.z<.5 || ivec2(meta.xy)!=c;
   float keep=fresh ? 0. : .82;
   G.v[at]=mix(sr,G.v[at],keep); G.v[at+1]=mix(sg,G.v[at+1],keep); G.v[at+2]=mix(sb,G.v[at+2],keep);
   G.v[at+3]=vec4(vec2(c),1.,g);
}
void cullTrees(int id){
   const int ISLAND=COLUMNS*26,WIN=TREE_WINDOW*TREE_WINDOW;
   if(id>=ISLAND+WIN) return;
   bool window=id>=ISLAND;
   ivec2 where_=window ? windowCell(id-ISLAND,TREE_WINDOW) : ivec2(id%COLUMNS,id/COLUMNS);
   vec2 p=treePoint(where_);
   if(window && (homeCell(where_) || farMask(p)<=0.)) return;
   if(!window){
      vec4 a=pc.vp*vec4(p.x,0.,p.y,1.),b=pc.vp*vec4(p.x,110.,p.y,1.);
      if(a.w < -16. && b.w < -16.) return;
   }
   float footY=0.,tall=0.; int species=0;
   if(window){
      vec4 rt,rr;
      if(cellRecord(where_,rt,rr)){
         if(rt.z<.5) return;
         footY=rt.x; tall=rt.y; species=int(rt.z+.5)-1;
      } else {
         if(!treeAt(where_,p,tall,species)) return;
         footY=meshGround(p)-.12;
      }
   } else {
      if(!treeAt(where_,p,tall,species)) return;
      footY=meshGround(p)-.12;
   }
   vec3 root=vec3(p.x,footY,p.y);
   if(hidden(root+vec3(0,tall*.6,0),tall)) return;
   float seed=treeSeed(where_);
   float dist=length(p-EYE.xz);
   if(pc.giFrame.w!=0 && voxelTreesReady() && dist>=130.){
      if(dist>=280.) return;
      int variant=int(fract(seed*7.31)*float(TPL_VARIANTS))%TPL_VARIANTS;
      int tplIdx=species*TPL_VARIANTS+variant;
      CullDraws C=cullDraws();
      uint slot=atomicAdd(C.voxTreeArgs[1],1u);
      if(slot>=VOX_TREE_CAP){ atomicMin(C.voxTreeArgs[1],VOX_TREE_CAP); return; }
      uint at=TREE_CAP*3u+ROCK_CAP*2u+slot*2u;
      C.recs[at]=vec4(root,tall);
      C.recs[at+1u]=vec4(intBitsToFloat(tplIdx),seed*6.2831853,seed,dist);
      return;
   }
   float sway=WIND*(.08+.26*gust(p));
   vec2 lean=treeLean(where_,tall,species);
   vec2 wind=treeWind(tall,seed,species,sway);
   CullDraws C=cullDraws();
   uint slot=atomicAdd(C.treeArgs[1],1u);
   if(slot>=TREE_CAP){ atomicMin(C.treeArgs[1],TREE_CAP); return; }
   uint at=slot*3u;
   C.recs[at]=vec4(intBitsToFloat(where_.x),intBitsToFloat(where_.y),footY,tall);
   C.recs[at+1u]=vec4(seed,lean.x,lean.y,intBitsToFloat(species));
   C.recs[at+2u]=vec4(wind.x,wind.y,sway,0.);
}
void cullRocks(int id){
   const int ISLAND=COLUMNS*26,WIN=ROCK_WINDOW*ROCK_WINDOW;
   if(id>=ISLAND+WIN) return;
   bool window=id>=ISLAND;
   ivec2 cell=window ? windowCell(id-ISLAND,ROCK_WINDOW) : ivec2(id%COLUMNS,id/COLUMNS);
   if(window && homeCell(cell)) return;
   vec2 p; float size;
   vec4 rt,rr;
   if(window && cellRecord(cell,rt,rr)){
      if(rr.x<=0.) return;
      size=rr.x; p=ORIGIN+(vec2(cell)+.1+.8*vec2(cellHash(cell,31u),cellHash(cell,32u)))*STEP;
   } else if(!rockAt(cell,p,size)) return;
   if(!window && columnHidden(p,-5.,90.,1.25)) return;
   float tilt_=min(steepness(p,max(size,.5)),1.2);
   vec3 root=vec3(p.x,meshGround(p)-size*(.21+.38*tilt_),p.y);
   if(hidden(root,size*1.5)) return;
   CullDraws C=cullDraws();
   float dist=length(p-EYE.xz);
   if(pc.giFrame.w!=0 && voxelTreesReady() && dist>=max(size,.5)*42.){
      uint slot=atomicAdd(C.voxRockArgs[1],1u);
      if(slot>=VOX_ROCK_CAP){ atomicMin(C.voxRockArgs[1],VOX_ROCK_CAP); return; }
      uint at=TREE_CAP*3u+ROCK_CAP*2u+VOX_TREE_CAP*2u+slot*2u;
      C.recs[at]=vec4(root,size);
      C.recs[at+1u]=vec4(cellHash(cell,35u),tilt_,dist,0.);
      return;
   }
   uint slot=atomicAdd(C.rockArgs[1],1u);
   if(slot>=ROCK_CAP){ atomicMin(C.rockArgs[1],ROCK_CAP); return; }
   uint at=TREE_CAP*3u+slot*2u;
   C.recs[at]=vec4(intBitsToFloat(cell.x),intBitsToFloat(cell.y),root.y,size);
   C.recs[at+1u]=vec4(p.x,p.y,cellHash(cell,35u),0.);
}
void main(){
   BladeRecords R=BladeRecords(pc.blades);
   // Mode 99 resets both draws before the bands are culled.
   if(MODE==99){
      if(gl_GlobalInvocationID.x==0u){
         if(pc.giFrame.z!=0){
            for(int i=0;i<2;i++){ R.args[i*4]=0u; R.args[i*4+1]=1u; R.args[i*4+2]=0u; R.args[i*4+3]=0u; }
            CullDraws C=cullDraws();
            C.treeArgs[0]=uint(TREE_V); C.treeArgs[1]=0u; C.treeArgs[2]=0u; C.treeArgs[3]=0u;
            C.rockArgs[0]=ROCK_V; C.rockArgs[1]=0u; C.rockArgs[2]=0u; C.rockArgs[3]=0u;
            C.voxTreeArgs[0]=18u; C.voxTreeArgs[1]=0u; C.voxTreeArgs[2]=0u; C.voxTreeArgs[3]=0u;
            C.voxRockArgs[0]=18u; C.voxRockArgs[1]=0u; C.voxRockArgs[2]=0u; C.voxRockArgs[3]=0u;
            if(pc.giFrame.w==0){ ProbeGrid(pc.probes).v[VOX_FLAG]=vec4(0.); }
            else if(pc.giFrame.y!=0){
               TreeDraws FD=voxFarDraw(); FD.d[0]=18u; FD.d[1]=0u; FD.d[2]=0u; FD.d[3]=0u;
               TreeDraws MD=voxMergedDraw(); MD.d[0]=18u; MD.d[1]=0u; MD.d[2]=0u; MD.d[3]=0u;
            }
         }
         // Compute frame-constant sky/sun/light values once instead of 4x per fragment.
         ProbeGrid G=ProbeGrid(pc.probes);
         vec3 sky_=skySun(pc.sunKey),sun=sky_;
         float day=smoothstep(-.15,.17,sky_.y),storm=smoothstep(.55,1.,STORM);
         vec3 lightBase=sunlight(sky_)*3.5;
         if(sky_.y< -.10){ sun=skyMoon(pc.sunKey); lightBase=moonlight(sky_,sun); }
         lightBase*=(1.-.86*storm);
         vec3 heaven=skyRadiance(normalize(vec3(.2,1.,-.1)),sky_,STORM)*1.25+vec3(.05,.045,.03)*day+vec3(.026,.034,.058)*(1.-day);
         vec2 sxz=normalize(sky_.xz+vec2(1e-4));
         vec3 toSun=skyRadiance(normalize(vec3(sxz.x,.10,sxz.y)),sky_,STORM)*1.10;
         vec3 away=skyRadiance(normalize(vec3(-sxz.x,.10,-sxz.y)),sky_,STORM)*1.10;
         G.v[FRAME_SKY]=vec4(sky_,day);
         G.v[FRAME_SKY+1]=vec4(sun,storm);
         G.v[FRAME_SKY+2]=vec4(heaven,pc.giFrame.z==0 ? 2. : 1.);
         G.v[FRAME_SKY+3]=vec4(toSun,0.);
         G.v[FRAME_SKY+4]=vec4(away,0.);
         G.v[FRAME_SKY+5]=vec4(lightBase,0.);
      }
      // The far trees' instance counts restart only when placement rebuilds.
      if(pc.giFrame.z!=0 && gl_GlobalInvocationID.x<uint(TPL_DRAWS) && pc.giFrame.y!=0 && treeTemplates()) treeDraws().d[gl_GlobalInvocationID.x*4u+1u]=0u;
      return;
   }
   if(MODE==97){ giProxy(int(gl_GlobalInvocationID.x)); return; }
   if(MODE==96){ cellRecords(int(gl_GlobalInvocationID.x)); return; }
   if(MODE==95){ treeCapture(int(gl_GlobalInvocationID.x)); return; }
   if(MODE==94){ cullTrees(int(gl_GlobalInvocationID.x)); return; }
   if(MODE==93){ cullRocks(int(gl_GlobalInvocationID.x)); return; }
   if(MODE==92){ bakeTreeVoxels(int(gl_GlobalInvocationID.x)); return; }
   if(MODE==91){ mergeForest(int(gl_GlobalInvocationID.x)); return; }
   if(MODE==98){ giUpdate(int(gl_GlobalInvocationID.x)); return; }
   if(MODE==1 || MODE==2){
      int band=MODE==1 ? 0 : 1,joints=band==0 ? 3 : 2;
      int id=int(gl_GlobalInvocationID.x);
      if(id>=CELLS*CELLS) return;
      vec4 r0,r1,r2,r3;
      if(!bladeSetup(joints,band==0 ? 0. : 11.,band==0 ? 1. : 1.12,id,r0,r1,r2,r3)) return;
      uint verts=uint(joints*6-3);
      uint slot=atomicAdd(R.args[band*4],verts)/verts;
      uint cap=(band==0 ? NEAR_CAP : MID_CAP);
      if(slot>=cap){ atomicMin(R.args[band*4],cap*verts); return; }
      uint at=(band==0 ? 0u : NEAR_CAP*4u)+slot*4u;
      R.rec[at]=r0; R.rec[at+1u]=r1; R.rec[at+2u]=r2; R.rec[at+3u]=r3;
   }
}
#else
// NY_PASS picks one group of passes per pipeline (meadow_pass in
// pipeline/mod.ny): 1 water, 2 terrain, 3 grass, 4 trees, 5 boulders and
// sea life, 6 ground props, 7 tree stand-ins. Each variant carries only
// its own code, so the driver compiles small shaders, not one holding all.
// Without NY_PASS every mode is present (glslc checks).
#ifndef NY_PASS
#define NY_PASS 0
#endif
#ifdef NY_BLOCK_TREE
// The painted trees on the streamed land: a list of a chunk's trees in a row
// of a texture (_grows in voxel/terrain.ny), one instance each.
void main(){
   float unit=max(length(raw.model[0].xyz),1e-6);
   vec3 eye=(vec3(uintBitsToFloat(raw.w[8]),uintBitsToFloat(raw.w[9])-raw.model[3].y,uintBitsToFloat(raw.w[10])))/unit;
   landCorner=raw.model[3].xz/unit;
   int code=gl_InstanceIndex;
   vec4 rec=texelFetch(landTextures[nonuniformEXT(uint(code>>18))],ivec2(code&255,(code>>8)&1023),0);
   int bits=int(rec.w+.5),species=(bits>>7)&7,mark=(bits>>14)&1023;
   float cover=float((raw.w[14]>>3u)&31u)/31.,tall=float(bits&127)*.25;
   landHue=(bits>>10)&7; landFoot=rec.y;
   pc.vp=raw.vp*raw.model;
   pc.field[0]=vec4(eye-vec3(landCorner.x,0.,landCorner.y),float((raw.w[14]>>8u)&65535u)/64.);
   pc.field[1]=vec4(.55+.75*smoothstep(.45,.95,cover),4.,0.,0.);
   pc.field[2]=vec4(normalize(vec3(raw.vp[0].w,raw.vp[1].w,raw.vp[2].w)),cover);
   pc.relief=uvec2(0); pc.blades=uvec2(0); pc.probes=uvec2(0); pc.sunKey=vec4(0.,1.,0.,0.);
   vec3 root=vec3(rec.x,rec.y-.12,rec.z);
   if(tall<=0. || hidden(root+vec3(0.,tall*.6,0.),tall)) drop();
   else {
      // Same rule as block_tree_vertices in render/mod.ny.
      float away=distance(root.xz,EYE.xz),share=clamp(5.*tall/max(away,1.),.16,1.);
      leafCount=max(460.*share,1.); leafGrow=pow(1./share,.42);
      // Trunk, then leaves, then limbs and roots: far trees stop at the leaves.
      int k=gl_VertexIndex;
      if(k>=TRUNK) k=k<TRUNK+LEAVES*6 ? k-TRUNK+BARK : k-LEAVES*6;
      ivec2 cell=ivec2(mark&31,mark>>5)*3+7;
      float seed=treeSeed(cell),sway=WIND*(.08+.26*gust(root.xz+landCorner));
      treeVertexBody(cell,root.xz,root.y,tall,species,seed,treeLean(cell,tall,species),sway,treeWind(tall,seed,species,sway),k);
   }
   bool wood=abs(vTint.w-4.)<.01;
   landColor=vec4(float((bits>>13)&1),vPos.y-landFoot,tall,1.); landUV=vec2(wood ? 30. : 29.,120.); landTex=0u; landPart=0;
   landNormal=vNormal/unit; landPos=(raw.model*vec4(vPos,1.)).xyz;
   landTangent=vTint; landUV2=vCard;
   float nearPlane=uintBitsToFloat(raw.w[17]),farPlane=uintBitsToFloat(raw.w[18]);
   if(nearPlane>0.) gl_Position.z=nearPlane*(farPlane-gl_Position.w)/(farPlane-nearPlane);
}
#elif defined(NY_BLOCK_WORLD)
void main(){
   float unit=max(length(raw.model[0].xyz),1e-6);
   vec3 eye=(vec3(uintBitsToFloat(raw.w[8]),uintBitsToFloat(raw.w[9])-raw.model[3].y,uintBitsToFloat(raw.w[10])))/unit;
   bool near_=gl_InstanceIndex==0;
   float cover=float((raw.w[14]>>3u)&31u)/31.;
   pc.vp=raw.vp*raw.model;
   pc.field[0]=vec4(eye,float((raw.w[14]>>8u)&65535u)/64.);
   pc.field[1]=vec4(.55+.75*smoothstep(.45,.95,cover),near_ ? 1. : 2.,near_ ? 17. : 72.,near_ ? 220. : 420.);
   pc.field[2]=vec4(normalize(vec3(raw.vp[0].w,raw.vp[1].w,raw.vp[2].w)),cover);
   pc.relief=uvec2(0); pc.blades=uvec2(0); pc.probes=uvec2(0); pc.sunKey=vec4(0.,1.,0.,0.);
   if(near_) blade(3,0.,1.12); else blade(2,11.5,1.30);
   landColor=vec4(.424,.635,.341,1.); landUV=vec2(28.,0.); landTex=0u; landPart=0;
   landNormal=vNormal/unit; landPos=(raw.model*vec4(vPos,1.)).xyz;
   landTangent=vTint; landUV2=vec2(vTint.y,vCard.x);
   float nearPlane=uintBitsToFloat(raw.w[17]),farPlane=uintBitsToFloat(raw.w[18]);
   if(nearPlane>0.) gl_Position.z=nearPlane*(farPlane-gl_Position.w)/(farPlane-nearPlane);
}
#else
void main(){
   #if NY_PASS==0 || NY_PASS==3
   if(MODE==11 || MODE==12) { bladeRecord(MODE-11); return; }
   if(MODE==1) { blade(3,0.,1.); return; }
   if(MODE==2) { blade(2,11.,1.12); return; }
   if(MODE==3) { blade(1,32.,1.35); return; }
   #endif
   #if NY_PASS==0 || NY_PASS==1
   if(MODE==5) { water(); return; }
   #endif
   #if NY_PASS==0 || NY_PASS==2
   if(MODE==13) { terrain(); return; }
   #endif
   #if NY_PASS==0 || NY_PASS==5
   if(MODE==7) { sealife(); return; }
   if(MODE==6 || MODE==16) { rock(); return; }
   if(MODE==20) { rockCulled(); return; }
   #endif
   #if NY_PASS==0 || NY_PASS==6
   if(MODE==8) { props(); return; }
   #endif
   #if NY_PASS==0 || NY_PASS==9
   if(MODE==10) { forestProps(); return; }
   #endif
   #if NY_PASS==0 || NY_PASS==7
   if(MODE==17) { treeStandIn(); return; }
   if(MODE==18) { treeTemplate(); return; }
   #endif
   #if NY_PASS==0 || NY_PASS==4
   if(MODE==19) { treeCulled(); return; }
   if(MODE==4 || MODE==15) { tree(); return; }
   #endif
   #if NY_PASS==0 || NY_PASS==10
   if(MODE==21) { voxTreeCulled(); return; }
   if(MODE==22) { voxTreeFar(); return; }
   if(MODE==23) { voxMergedCluster(); return; }
   if(MODE==24) { voxRockCulled(); return; }
   #endif
   drop();
}
#endif
#endif
#endif

#ifdef NY_FRAGMENT
#include "display.glsl"
#if NY_PASS==0 || NY_PASS==2
// Low-poly ground (user, 2026-12-24): the terrain lights as flat facets on
// a jittered triangle lattice, s metres across, while its true surface
// (collision, feet, roots) stays smooth. Each facet's plane passes through
// the ground at its three corners.
vec2 facetCorner(ivec2 c,float s){ return (vec2(c)+.42*(vec2(cellHash(c,120u),cellHash(c,121u))-.5))*s; }
bool facetHas(vec2 p,vec2 a,vec2 b,vec2 c){
   float d1=(p.x-b.x)*(a.y-b.y)-(a.x-b.x)*(p.y-b.y);
   float d2=(p.x-c.x)*(b.y-c.y)-(b.x-c.x)*(p.y-c.y);
   float d3=(p.x-a.x)*(c.y-a.y)-(c.x-a.x)*(p.y-a.y);
   return !((d1<0. || d2<0. || d3<0.) && (d1>0. || d2>0. || d3>0.));
}
vec3 facetPlane(vec2 a,vec2 b,vec2 c){
   vec3 A=vec3(a.x,shape(a,4u),a.y),B=vec3(b.x,shape(b,4u),b.y),C=vec3(c.x,shape(c,4u),c.y);
   vec3 n=normalize(cross(B-A,C-A));
   return n.y<0. ? -n : n;
}
vec3 facetNormal(vec2 p,float s){
   ivec2 i0=ivec2(floor(p/s));
   // Corner displacement is bounded by 0.21 cell. Only one neighbour
   // along each axis can cover this pixel, even at a negative coordinate.
   vec2 f=fract(p/s);
   ivec2 side=ivec2(sign(f-.5));
   bvec2 rim=greaterThanEqual(abs(f-.5),vec2(.289));
   for(int j=0;j<4;j++){
      if(((j&1)!=0 && !rim.x) || ((j&2)!=0 && !rim.y)) continue;
      ivec2 c=i0+side*ivec2(j&1,j>>1);
      vec2 A=facetCorner(c,s),B=facetCorner(c+ivec2(1,0),s),C=facetCorner(c+ivec2(0,1),s),D=facetCorner(c+ivec2(1,1),s);
      if(facetHas(p,A,B,C)) return facetPlane(A,B,C);
      if(facetHas(p,B,D,C)) return facetPlane(B,D,C);
   }
   return vec3(0,1,0);
}
#endif
#include "air.glsl"
layout(location=0) in vec3 vPos;
layout(location=1) in vec3 vNormal;
layout(location=2) in vec4 vTint;
layout(location=3) in vec2 vCard;
layout(location=4) flat in vec4 vBlade;
layout(location=5) flat in vec3 vGrassTurf;
layout(location=6) in vec4 vGrassGI;
layout(location=0) out vec4 outColor;
#extension GL_EXT_nonuniform_qualifier : enable
layout(set=0, binding=0) uniform sampler2D texSamplers[1024];
// RGBA32F: presence, exact rootY, height, species. Integer fetches preserve
// metadata without interpolation, mip selection or colour conversion.
vec4 shadowTreeRecord(int slot,ivec2 cell){
   return texelFetch(texSamplers[nonuniformEXT(uint(slot))],cell,0);
}
// The engine's sun shadow map: the player, buildings and rocks shade the
// meadow like any lit surface.
// field[3]: the editor's fit, scene metres to world (tx, ty, tz, scale).
#define vWorldPos (vPos*(pc.field[3].w>0. ? pc.field[3].w : 1.)+pc.field[3].xyz)
// A copy of lit.frag.glsl's sun shadow lookups; the shader loader only
// expands display, air, clouds and isle includes.
// Sun shadow lookups shared by lit surfaces and the meadow: one orthographic
// map, or three cascades in one atlas. The includer provides scene, pc.vp,
// texSamplers and vWorldPos (the receiver's world position).
float depthAt(int id, ivec2 pixel){
  vec3 b = texelFetch(texSamplers[nonuniformEXT(uint(id))], pixel, 0).rgb ;
  return dot(b, vec3(65536.0,256.0,1.0)) * (255.0 / 16777215.0) ;
}
// Blocker search followed by a distance-dependent filter for an orthographic
// directional shadow map. Disk offsets are fixed across frames.
const vec2 SUN_DISK[12] = vec2[12](
  vec2(-0.174,-0.239), vec2(0.188,0.009), vec2(-0.254,0.394), vec2(0.341,-0.412),
  vec2(0.508,0.264), vec2(-0.536,0.036), vec2(-0.567,-0.491), vec2(0.069,-0.809),
  vec2(0.184,0.709), vec2(-0.317,0.830), vec2(0.851,-0.144), vec2(0.702,0.661)
) ;
float softSunVisibility(int id, vec3 q, vec2 center, ivec2 sz, vec2 slope, float angularDiameter,
                        float depthScale, float row0Length){
  // d(depth)/d(world) and d(U)/d(world) convert blocker separation into texels.
  float invDepthScale = 1.0/max(depthScale,1e-6) ;
  float uvScale = 0.5*row0Length ;
  float spread = tan(radians(0.5*angularDiameter))*invDepthScale*uvScale*float(sz.x) ;
  float searchRadius = clamp(q.z*spread, 2.0, 16.0) ;
  float bias = 0.34/float(min(sz.x,sz.y)) ;
  float gap = 0.0, blockers = 0.0 ;
  for(int i=0;i<12;i++){
    ivec2 px=clamp(ivec2(center+searchRadius*SUN_DISK[i]),ivec2(0),sz-1) ;
    float receiver=q.z+dot(slope,(vec2(px)+0.5-center)/vec2(sz)) ;
    float separation=receiver-depthAt(id,px)-bias ;
    if(separation>0.0){gap+=separation; blockers+=1.0;}
  }
  float radius=clamp(gap/max(blockers,1.0)*spread,1.0,8.0) ;
  float visibility=0.0 ;
  for(int i=0;i<12;i++){
    ivec2 px=clamp(ivec2(center+radius*SUN_DISK[i]),ivec2(0),sz-1) ;
    float receiver=q.z+dot(slope,(vec2(px)+0.5-center)/vec2(sz)) ;
    visibility+=step(receiver-bias,depthAt(id,px)) ;
  }
  return visibility/12.0 ;
}
// Cascades share one atlas: three full resolution depth tiles
// followed by matching second-moment tiles. No filter can cross tile edges.
float atlasDepth(int id,ivec2 pixel,ivec2 extent,int row){
  return texelFetch(texSamplers[nonuniformEXT(uint(id))],clamp(pixel,ivec2(0),extent-1)+ivec2(0,row),0).r;
}
vec2 atlasMoments(int id,vec2 center,ivec2 extent,int row,int planeHeight){
  vec2 p=center-0.5; ivec2 a=ivec2(floor(p)); vec2 f=fract(p);
  vec2 m=vec2(0);
  for(int y=0;y<2;y++) for(int x=0;x<2;x++){
    ivec2 q=a+ivec2(x,y);
    float weight=(x==0?1.0-f.x:f.x)*(y==0?1.0-f.y:f.y);
    m+=weight*vec2(atlasDepth(id,q,extent,row),atlasDepth(id,q,extent,row+planeHeight));
  }
  return m;
}
float cascadeVisibility(int cascade,vec3 world,vec3 geomNormal,vec3 L,bool fastGrass){
  int id=int(scene.shadowAtlas.x)-1;
  ivec2 full=ivec2(scene.shadowAtlas.yz);
  // Six rows of tiles: all three cascades at full size. A binary built
  // before that keeps a quarter size far tile (2*(2h+(h+3)/4) rows).
  // Without the variance method only its first three rows exist.
  int atlasHeight=textureSize(texSamplers[nonuniformEXT(uint(id))],0).y, planeHeight=atlasHeight/2;
  bool quarter=planeHeight!=3*full.y;
  if(atlasHeight==3*full.y) quarter=false;
  ivec2 sz=cascade==2&&quarter?(full+3)/4:full;
  int row=cascade==0?0:cascade==1?full.y:2*full.y;
  mat4 lightVP=cascade==0?scene.shadowNearVP:cascade==1?scene.shadowMidVP:scene.sunVP;
  vec3 plane=cross(dFdx(world),dFdy(world));
  plane=dot(plane,plane)>1e-14?normalize(plane):geomNormal;
  if(dot(plane,L)<0.0) plane=-plane;
  mat3 rows=transpose(mat3(lightVP));
  float depthScale=length(rows[2]), row0Length=length(rows[0]), row1Length=length(rows[1]);
  // Normal offset: look the receiver up a texel or two off its surface,
  // more as the light grazes it. A depth bias alone left acne bands on
  // curved receivers (the bowl) and dotted lines along slab faces.
  float texelWorld=2.0/max(min(row0Length*float(sz.x),row1Length*float(sz.y)),1e-6);
  float facing=clamp(dot(plane,L),0.0,1.0);
  world+=plane*texelWorld*(0.35+1.1*sqrt(1.0-facing*facing));
  vec3 q=(lightVP*vec4(world,1)).xyz;
  vec2 uv=q.xy*vec2(0.5,-0.5)+0.5;
  if(any(lessThanEqual(uv,vec2(0)))||any(greaterThanEqual(uv,vec2(1)))||q.z<0.0||q.z>1.0) return -1.0;
  vec2 center=uv*vec2(sz);
  float bias=0.34/float(min(sz.x,sz.y));
  if(abs(scene.shadowAtlas.w)>1.5){
    vec2 moment=atlasMoments(id,center,sz,row,planeHeight);
    float delta=q.z-bias-moment.x;
    if(delta<=0.0) return 1.0;
    float variance=max(moment.y-moment.x*moment.x,0.000002);
    float bound=variance/(variance+delta*delta);
    return clamp((bound-0.2)/0.8,0.0,1.0);
  }
  vec3 n=mat3(lightVP)*plane;
  // The cascades share the far depth range, but a near texel
  // covers much less ground. Scale the offset in light-space units
  // so the feet stay connected to their shadows. A cascade crop
  // scales x and y apart (square texels on a wide tile).
  float texelDepth=2.0*depthScale/max(min(row0Length*float(sz.x),row1Length*float(sz.y)),1e-6);
  bias=max(0.000002,min(bias,texelDepth*(0.21+0.18*(1.0-abs(dot(plane,L))))));
  vec2 slope=n.xy*vec2(1.0,-1.0)*(2.0*depthScale
    /max(dot(plane,L),0.12))/vec2(row0Length*row0Length,row1Length*row1Length);
  // Round kernels whose weights follow the exact distance, so an edge slides
  // across the texels as a smooth ramp. Fixed taps drew it in steps.
  float extent=2.2; int arm=1;
  if(!fastGrass && scene.shadowOptions.x>0.0){
    float spread=tan(radians(0.5*scene.shadowOptions.x))*0.5*row0Length*float(sz.x)/max(depthScale,1e-6);
    float searchRadius=clamp(q.z*spread,2.0,16.0),gap=0.0,blockers=0.0;
    for(int i=0;i<12;i++){
      ivec2 px=clamp(ivec2(center+searchRadius*SUN_DISK[i]),ivec2(0),sz-1);
      float receiver=q.z+dot(slope,(vec2(px)+0.5-center)/vec2(sz));
      float sep=receiver-atlasDepth(id,px,sz,row)-bias;
      if(sep>0.0){gap+=sep;blockers+=1.0;}
    }
    extent=2.0+0.7*clamp(gap/max(blockers,1.0)*spread,0.0,16.0); arm=2;
  }
  if(fastGrass || scene.shadowOptions.x>0.0){
    float hop=max(1.0,extent/float(arm+1)),vis=0.0,total=0.0;
    for(int j=-arm;j<=arm;j++) for(int i=-arm;i<=arm;i++){
      vec2 at=floor(center+vec2(float(i),float(j))*hop),d=at+0.5-center;
      float w=1.0-dot(d,d)/((extent+0.5)*(extent+0.5));
      if(w<=0.0) continue;
      w*=w;
      ivec2 px=clamp(ivec2(at),ivec2(0),sz-1);
      vis+=w*step(q.z+dot(slope,(vec2(px)+0.5-center)/vec2(sz))-bias,atlasDepth(id,px,sz,row));
      total+=w;
    }
    return vis/max(total,1e-6);
  }
  // Separable cubic B-spline over 4x4 texels: weights, slopes and
  // curvature all meet at texel boundaries, so an edge across a texel
  // grid reads as a smooth ramp instead of the quadratic 3x3's steps.
  // Separable Gaussian (sigma 0.85 texel) over 6x6 texels, as lit.frag.
  vec2 p=center-0.5, t=fract(p);
  ivec2 base=ivec2(floor(p))-2;
  vec2 w[6];
  vec2 wsum=vec2(0.0);
  for(int k=0;k<6;k++){ vec2 d=vec2(float(k-2))-t; w[k]=exp(-d*d*0.692); wsum+=w[k]; }
  for(int k=0;k<6;k++) w[k]/=wsum;
  float visibility=0.0;
  for(int y=0;y<6;y++) for(int x=0;x<6;x++){
    ivec2 px=clamp(base+ivec2(x,y),ivec2(0),sz-1);
    vec2 offset=vec2(px)+0.5-center;
    float receiver=q.z+dot(slope,offset/vec2(sz));
    visibility+=w[x].x*w[y].y*step(receiver-bias,atlasDepth(id,px,sz,row));
  }
  return visibility;
}
float cascadedSunVisibility(vec3 geomNormal,vec3 L,bool fastGrass){
  vec4 cam=pc.vp*vec4(vPos,1);
  float depth=scene.shadowAtlas.w>0.0?cam.w:cam.z/max(cam.w,1e-8);
  vec4 splits=scene.shadowSplits;
  int cascade=depth<splits.x?0:depth<splits.y?1:2;
  int neighbor=-1; float blend=0.0;
  if(abs(depth-splits.x)<splits.z){cascade=0;neighbor=1;blend=smoothstep(splits.x-splits.z,splits.x+splits.z,depth);}
  else if(abs(depth-splits.y)<splits.w){cascade=1;neighbor=2;blend=smoothstep(splits.y-splits.w,splits.y+splits.w,depth);}
  float a=cascadeVisibility(cascade,vWorldPos,geomNormal,L,fastGrass);
  if(neighbor>=0){
    float b=cascadeVisibility(neighbor,vWorldPos,geomNormal,L,fastGrass);
    if(a>=0.0&&b>=0.0) return mix(a,b,blend);
    if(b>=0.0) return b;
  }
  // Thin out before the far tile ends, as sunCascades (suncascade.glsl).
  float reach=scene.shadowAtlas.w>0.0?160.0*scene.params.x:0.0;
  float thin=reach>0.0?smoothstep(0.72*reach,0.97*reach,depth):0.0;
  if(a>=0.0) return mix(a,1.0,thin);
  for(int c=cascade+1;c<3;c++){
    a=cascadeVisibility(c,vWorldPos,geomNormal,L,fastGrass);
    if(a>=0.0) return mix(a,1.0,thin);
  }
  return -1.0;
}
float sunVisibility(vec3 geomNormal, vec3 L, bool fastGrass){
  if(scene.shadowAtlas.x>0.5 && scene.shadowAtlas.x<=1024.0 && abs(scene.shadowAtlas.w)>0.5){
    float visibility=cascadedSunVisibility(geomNormal,L,fastGrass);
    if(visibility>=0.0) return visibility;
  }
  int id = int(scene.targets.x)-1 ;
  if(id < 0 || id >= 1024){ return 1.0 ; }
  vec3 q = (scene.sunVP * vec4(vWorldPos,1.0)).xyz ;
  vec2 uv = q.xy * vec2(0.5,-0.5) + 0.5 ;
  if(any(lessThanEqual(uv,vec2(0))) || any(greaterThanEqual(uv,vec2(1))) || q.z<0.0 || q.z>1.0){return 1.0;}
  ivec2 sz = textureSize(texSamplers[nonuniformEXT(uint(id))], 0) ;
  // Extrapolate the receiver plane to each tap before comparison. The
  // slope in UV follows from the three rows of the orthographic light basis.
  vec3 plane = cross(dFdx(vWorldPos),dFdy(vWorldPos)) ;
  plane = dot(plane,plane)>1e-14 ? normalize(plane) : geomNormal ;
  if(dot(plane,L)<0.0){plane = -plane;}
  vec3 n = mat3(scene.sunVP)*plane ;
  mat3 rows=transpose(mat3(scene.sunVP));
  float depthScale=length(rows[2]), row0Length=length(rows[0]);
  vec2 slope = n.xy*vec2(1.0,-1.0)*(2.0*depthScale
                / max(dot(plane,L),0.12)) / pow(row0Length,2.0) ;
  vec2 center = uv*vec2(sz) ;
  if(scene.shadowOptions.x>0.0){return softSunVisibility(id,q,center,sz,slope,scene.shadowOptions.x,depthScale,row0Length);}
  float visibility = 0.0, sum = 0.0 ;
  for(int j=-1;j<=1;j++){
    for(int i=-1;i<=1;i++){
      ivec2 px = clamp(ivec2(center) + ivec2(i,j), ivec2(0), sz-1) ;
      vec2 offset = vec2(px) + 0.5 - center ;
      vec2 tent = max(vec2(1.5)-abs(offset),vec2(0)) ;
      float receiver = q.z + dot(slope,offset/vec2(sz)) ;
      visibility += tent.x*tent.y*step(receiver-0.34/float(min(sz.x,sz.y)),depthAt(id,px)) ;
      sum += tent.x*tent.y ;
    }
  }
  return visibility / sum ;
}
// Metres from p out to the nearest boulder's waterline outline (the 3 x 3
// cells round p); 9 when none is near.
float rockGap(vec2 p){
   ivec2 base=ivec2(floor((p-ORIGIN)/STEP)); float best=9.;
   for(int y=-1;y<2;y++) for(int x=-1;x<2;x++){
      vec2 q; float size;
      if(!rockAt(base+ivec2(x,y),q,size)) continue;
      best=min(best,length((p-q)/vec2(1.15,1.))-size*.92);
   }
   return best;
}
// Ground and grass darken in a soft ring where a boulder meets them (defined above for vertex/compute).
// Analytic value and derivative for very shallow material relief. No cell
// outlines, dots or periodic wave phase: these are grains, not stones.
vec3 soilField(vec2 p){
   vec2 i=floor(p),f=fract(p),u=f*f*(3.-2.*f),du=6.*f*(1.-f);
   float a=hash(i),b=hash(i+vec2(1,0)),c=hash(i+vec2(0,1)),d=hash(i+vec2(1,1));
   return vec3(mix(mix(a,b,u.x),mix(c,d,u.x),u.y),
      mix(b-a,d-c,u.y)*du.x,mix(c-a,d-b,u.x)*du.y);
}
// Let physical dunes and shadows carry the form. Broad warm deposits
// organize the sand; restrained resolved grain gives only its close texture.
vec3 dune(vec2 p,float h,float dist,float grass,float footprint,out vec2 tilt){
   mat2 turn=mat2(.80,.60,-.60,.80);
   vec2 q=turn*p;
   float deposit=smoothstep(.24,.76,value(q*.24+vec2(3.2,8.1))*.80+value((turn*q)*.65+vec2(9.4,1.7))*.20);
   vec3 col=mix(vec3(.263,.200,.129),vec3(.307,.238,.154),deposit);
   vec3 coarse=soilField(q*7.+vec2(4.1,7.3)),fine=soilField(q*47.+vec2(7.7,1.3));
   float cw=1.-smoothstep(.18,.75,footprint*7.),fw=1.-smoothstep(.18,.75,footprint*47.);
   col*=1.+.065*(coarse.x-.5)*cw+.045*(fine.x-.5)*fw;
   // Keep small crisp grains, with little normal contrast. Each octave
   // still fades by pixel footprint before it can sparkle or alias.
   tilt=-transpose(turn)*(coarse.yz*.006*cw+fine.yz*.008*fw);
   // Litter and darker loam where the grass ends.
   vec3 litter=mix(vec3(.17,.15,.095),vec3(.25,.22,.13),value(p*.85));
   col=mix(col,litter,grass*.75);
   col=mix(col,col*vec3(.92,1.,.86),grass*smoothstep(.5,.9,value(p*.85+5.))*.35);
   float swash=SEA+.10+.07*sin(TIME*.62+value(p*.10)*7.);
   return col*mix(.50,1.,smoothstep(swash,swash+.20,h));
}
// Trodden earth: broad patches of warm loam with restrained worn streaks.
// Scatter actual stones as meshes; tiny shader bumps made a field of dark
// round holes that read like gravel even where there was no stone.
vec3 dirt(vec2 p,float footprint,out vec2 tilt){
   float a=value(p*.26),b=value(p*1.05+5.),c=value(p*2.7+11.);
   vec3 col=mix(vec3(.098,.068,.043),vec3(.182,.134,.086),smoothstep(.2,.85,a*.65+b*.35));
   col=mix(col,vec3(.060,.046,.034),smoothstep(.62,.84,value(p*.21+2.))*.55);
   vec3 grain=soilField(p*12.+vec2(9.,2.));
   float detail=1.-smoothstep(.20,.80,footprint*12.);
   float marks=smoothstep(.28,.70,c);
   col*=.94+.10*(marks-.5)+.08*(grain.x-.5)*detail;
   tilt=-grain.yz*.008*detail;
   return col;
}
// Clearings and hill scree: broad compacted earth, dry mineral patches and
// faint colour mottling. Large occasional stones come from the prop pass.
vec3 gravel(vec2 p,float dist,float footprint,out vec2 tilt){
   vec3 col=dirt(p,footprint,tilt);
   float mineral=smoothstep(.35,.76,value(p*.36+vec2(5.,2.))*.7+value(p*1.1+9.)*.3);
   vec3 dry=col*vec3(1.15,1.11,1.02);
   return mix(col,dry,mineral*.48)*(1.+.035*(value(p*3.4)-.5)*exp(-dist*.05));
}
// Bedded limestone: warm and grey layers, dark seams, moss on ledges.
vec3 stone(vec3 p,vec3 n){
   // Metre-wide strata alias to alternating rows along distant slopes.
   // Keep the formation-scale variation, with no horizontal scan lines.
   float range_=length(p-EYE);
   vec3 massifStone=vec3(.218,.214,.210);
   if(range_>155.){
      float g=value(p.xz*.014+p.y*vec2(.007,-.009));
      massifStone=mix(vec3(.132,.149,.174),vec3(.272,.254,.222),g);
      if(range_>=330.) return massifStone;
   }
   float bend=value(p.xz*.09)*3.+p.y*1.15+value(p.xz*.6)*.5,layer=value(vec2(bend,3.));
   // Filter the two mineral scales independently. Distant outcrops
   // converge to their average tone without paying for the fine noise.
   float coarse=1.-smoothstep(42.,135.,range_),detail=1.-smoothstep(12.,42.,range_);
   float grain=.5,fine=.5;
   if(coarse>0.) fine+=coarse*(value(vec2(bend*4.3,9.))-.5);
   if(coarse>0.) grain+=.6*coarse*(value(p.xz*3.1+p.y*2.3)-.5);
   if(detail>0.) grain+=.4*detail*(value(p.xz*9.+p.y*7.)-.5);
   vec3 col=mix(vec3(.145,.141,.135),vec3(.32,.288,.243),layer)*(.74+.22*fine+.26*grain);
   float broken=smoothstep(.35,.68,value(p.xz*.37+p.y*.23));
   float seam=abs(fract(bend*.5)-.5);
   col*=1.-.24*broken*mix(.09,1.-smoothstep(.0,.09,seam),coarse);
   // Iron-rich strata catch warm light above damp, mossy ledges.
   col=mix(col,col*vec3(1.26,.94,.76),broken*smoothstep(.54,.87,layer));
   if(detail>0.) col+=vec3(.044,.037,.026)*detail*broken*(1.-smoothstep(.0,.038,abs(seam-.104)));
   if(n.y>.55){
      float damp=smoothstep(.35,.6,value(p.xz*.7));
      float ledge=smoothstep(.55,.9,n.y)*damp;
      col=mix(col,vec3(.064,.118,.043),ledge*(.64+.24*broken));
      col+=vec3(.035,.045,.009)*detail*ledge*smoothstep(.53,.79,grain);
   }
   return mix(col,massifStone,smoothstep(155.,330.,range_))*mix(.42,1.,smoothstep(SEA+.1,SEA+.9,p.y));
}
// Integrate a thin, smooth waterline along the eye-to-receiver ray. The
// same submerged path tints the bed from above and below, so crossing the
// surface does not suddenly apply a full-screen blue filter.
// Integrate from the lower endpoint. Descending rays used to multiply
// exp(-height) by exp(+height), producing 0 * infinity above 3.55 km.
float airColumn(float a,float b){
   vec2 h=max(vec2(a,b)-SEA,vec2(0.))*.025;
   float dy=abs(h.y-h.x);
   return exp(-min(h.x,h.y))*(dy>.00125 ? (1.-exp(-dy))/dy : 1.);
}
float waterDepth(vec3 p){ return SEA+swellField(p.xz).x-p.y; }
float waterPrimitive(float depth){
   const float width=.06;
   float t=clamp((depth+width)/(2.*width),0.,1.);
   return max(depth-width,0.)+2.*width*t*t*t*(1.-.5*t);
}
float waterLength(float eyeDepth,float receiverDepth,float distance_){
   float delta=receiverDepth-eyeDepth;
   float fraction=abs(delta)<.001 ? smoothstep(-.06,.06,(eyeDepth+receiverDepth)*.5)
      : (waterPrimitive(receiverDepth)-waterPrimitive(eyeDepth))/delta;
   return distance_*clamp(fraction,0.,1.);
}
vec3 waterTransmittance(float path,float storm){
   return exp(-path*vec3(.135,.038,.033)*mix(1.,1.35,storm));
}
float waterScatterDepth(float eyeDepth,float receiverDepth,float path){
   // Distant in-scattering comes mainly from water close to the eye. Both
   // the bed and surface therefore approach the same colour at the horizon.
   float nearDepth=max(eyeDepth,0.);
   return mix((nearDepth+max(receiverDepth,0.))*.5,nearDepth,1.-exp(-path*.16));
}
float net(vec2 p,float t){
   float a=value(p+vec2(t,.6*t)),b=value(p*1.31+vec2(-.8*t,t)+17.);
   return 1.-clamp(abs(a-b)*5.,0.,1.);
}
// Soft stairs: x in n flat bands joined by short ramps (painted water).
float bands(float x,float n){ float f=x*n,i=floor(f); return (i+smoothstep(.38,.62,fract(f)))/n; }
vec2 ripples(vec2 p,float t){
   const float e=.22;
   #define SWELL(q) (value((q)*.42+t*vec2(.24,.13))*.78+value((q)*1.10-t*vec2(.20,-.29))*.24)
   float o=SWELL(p); return vec2(o-SWELL(p+vec2(e,0)),o-SWELL(p+vec2(0,e)))/e;
}
// A periodic lattice follows each trunk and branch all the way around.
// Integer column counts share both value and slope at the closing seam;
// filtering removes only scales smaller than the current pixel footprint.
// Every crown on the island paints from one three-stop ramp: cool teal
// shade, a saturated mid green and a sunlit yellow-green. Species pass
// their own stops so firs stay darker and palms brighter, but all read as
// one painted set.
vec3 crownPaint(float r,vec3 shadeC,vec3 midC,vec3 sunC){
   r=clamp(r,0.,1.);
   return r<.5 ? mix(shadeC,midC,smoothstep(0.,.5,r)) : mix(midC,sunC,smoothstep(.5,1.,r));
}
float barkField(float angle,float height,float columns,float rate){
   vec2 p=vec2(angle*(columns/6.2831853),height*rate),i=floor(p),f=fract(p);
   vec2 a=vec2(mod(i.x,columns),i.y),b=vec2(mod(i.x+1.,columns),i.y);
   f=f*f*(3.-2.*f);
   float field=mix(mix(hash(a),hash(b),f.x),mix(hash(a+vec2(0,1)),hash(b+vec2(0,1)),f.x),f.y);
   float footprint=max(length(dFdx(p)),length(dFdy(p)));
   return mix(.5,field,1.-smoothstep(.35,1.10,footprint));
}
#ifndef NY_PASS
#define NY_PASS 0
#endif
#if NY_PASS==10
#ifdef NY_VK_REVERSE_Z
layout(depth_less) out float gl_FragDepth;
#else
layout(depth_greater) out float gl_FragDepth;
#endif
#endif
void main(){
   // The kind is a constant that arrives interpolated: 1. can come back as
   // .9999999. Truncated to 0 it matched no branch of the blade pass and left
   // black specks on the grass.
   int kind=int(vTint.w+.01);
   // `sky_` is the sun the air scatters; `sun` is the key light, which is
   // the moon once the sun is down. Reuse the frame-constant table written
   // once in compute mode 99 whenever the probe buffer is live.
   vec3 sky_,sun,lightBase,heaven,toSun,away;
   float day,storm;
   if(pc.probes!=uvec2(0) && ProbeGrid(pc.probes).v[FRAME_SKY+2].w>.5){
      ProbeGrid _SG=ProbeGrid(pc.probes);
      vec4 _s0=_SG.v[FRAME_SKY],_s1=_SG.v[FRAME_SKY+1],_s2=_SG.v[FRAME_SKY+2];
      sky_=_s0.xyz; day=_s0.w; sun=_s1.xyz; storm=_s1.w; heaven=_s2.xyz;
      toSun=_SG.v[FRAME_SKY+3].xyz; away=_SG.v[FRAME_SKY+4].xyz; lightBase=_SG.v[FRAME_SKY+5].xyz;
   } else {
      sky_=skySun(scene.sun); sun=sky_;
      day=smoothstep(-.15,.17,sky_.y); storm=smoothstep(.55,1.,STORM);
      lightBase=sunlight(sky_)*3.5;
      if(sky_.y< -.10){ sun=skyMoon(scene.sun); lightBase=moonlight(sky_,sun); }
      lightBase*=(1.-.86*storm);
      heaven=skyRadiance(normalize(vec3(.2,1.,-.1)),sky_,STORM)*1.25+vec3(.05,.045,.03)*day+vec3(.026,.034,.058)*(1.-day);
      vec2 sxz=normalize(sky_.xz+vec2(1e-4));
      toSun=skyRadiance(normalize(vec3(sxz.x,.10,sxz.y)),sky_,STORM)*1.10;
      away=skyRadiance(normalize(vec3(-sxz.x,.10,-sxz.y)),sky_,STORM)*1.10;
   }
   bool _bHoist=(kind==1 && vBlade.x>=0.);
   vec3 light=lightBase*(_bHoist ? vBlade.z : mix(overcast(vPos.xz),1.,storm));
   vec3 view=EYE-vPos; float dist=length(view); view/=dist;
   vec3 n=normalize(vNormal),base=vec3(0.); float open=vTint.z,thin=0.,sheen=0.,autumnK=0.;
#if NY_PASS==0 || NY_PASS==10
   if(kind==20 || kind==21 || kind==22){
      vec3 rd=normalize(vPos-EYE);
      vec3 hitPos=vPos; vec3 hitN=vec3(0,1,0); vec3 macroN=vec3(0,1,0);
      vec3 voxBase=vec3(0); float thinV=.32; float openV=1.; float voxSun=1.;
      bool hit=false;
      if(kind==22){
         // Generalized boulder voxel/faceted proxy (32x fewer verts than hero rock).
         vec3 root=vBlade.xyz; float s=max(vBlade.w,.2);
         float tintR=vTint.x;
         vec3 ext=vec3(s*1.20,s*.86,s*1.08);
         vec3 bMin=root-ext,bMax=root+ext,bSize=bMax-bMin;
         const int RW=6,RH=5;
         vec3 gRo=(EYE-bMin)/bSize*vec3(float(RW),float(RH),float(RW));
         vec3 gRd=rd/bSize*vec3(float(RW),float(RH),float(RW));
         vec3 invR=1./mix(gRd,vec3(1e-6),lessThan(abs(gRd),vec3(1e-6)));
         vec3 tA=(vec3(0)-gRo)*invR,tB=(vec3(float(RW),float(RH),float(RW))-gRo)*invR;
         vec3 tN=min(tA,tB),tF=max(tA,tB);
         float t0=max(max(max(tN.x,tN.y),tN.z),0.);
         float t1=min(min(tF.x,tF.y),tF.z);
         if(t1<=t0) discard;
         vec3 ep=gRo+gRd*(t0+1e-4);
         ivec3 cell=clamp(ivec3(floor(ep)),ivec3(0),ivec3(RW-1,RH-1,RW-1));
         ivec3 stp=ivec3(gRd.x>=0. ? 1 : -1,gRd.y>=0. ? 1 : -1,gRd.z>=0. ? 1 : -1);
         vec3 tDelta=abs(invR);
         vec3 nextB=vec3(cell)+vec3(stp.x>0 ? 1. : 0.,stp.y>0 ? 1. : 0.,stp.z>0 ? 1. : 0.);
         vec3 tMax=(nextB-gRo)*invR;
         float tHit=t0; int axis=-1;
         for(int i=0;i<12;i++){
            if(cell.x<0 || cell.y<0 || cell.z<0 || cell.x>=RW || cell.y>=RH || cell.z>=RW) break;
            vec3 lp=(vec3(cell)+.5)/vec3(float(RW),float(RH),float(RW))*2.-1.;
            float rad=length(lp*vec3(1.0,1.08,1.0));
            float cut=.86+.20*(hash(vec2(cell.xz)+float(cell.y)*3.7+tintR*17.)-.5);
            if(rad<=cut){ hit=true; break; }
            if(tMax.x<tMax.y && tMax.x<tMax.z){ tHit=tMax.x; tMax.x+=tDelta.x; cell.x+=stp.x; axis=0; }
            else if(tMax.y<tMax.z){ tHit=tMax.y; tMax.y+=tDelta.y; cell.y+=stp.y; axis=1; }
            else { tHit=tMax.z; tMax.z+=tDelta.z; cell.z+=stp.z; axis=2; }
            if(tHit>t1) break;
         }
         if(!hit) discard;
         hitPos=EYE+rd*tHit;
         if(axis==0) hitN=vec3(-float(stp.x),0,0);
         else if(axis==1) hitN=vec3(0,-float(stp.y),0);
         else if(axis==2) hitN=vec3(0,0,-float(stp.z));
         else if(tN.x>=tN.y && tN.x>=tN.z) hitN=vec3(-float(stp.x),0,0);
         else if(tN.y>=tN.z) hitN=vec3(0,-float(stp.y),0);
         else hitN=vec3(0,0,-float(stp.z));
         macroN=normalize((hitPos-root)/max(ext,vec3(.1))+1e-4);
         vec3 rn=normalize(mix(hitN,macroN,.42));
         voxBase=stone(hitPos+vec3(tintR*20.,0.,tintR*8.),rn)*mix(.76,1.08,tintR);
         float moss=smoothstep(.32,.70,value((hitPos.xz+vec2(tintR*20.,tintR*8.))*.73))*smoothstep(.24,.91,rn.y);
         voxBase=mix(voxBase,vec3(.075,.104,.035),moss*.62);
         thinV=0.; openV=smoothstep(-.7,.5,macroN.y)*.7+.3;
      } else if(kind==20){
         vec3 root=vBlade.xyz; float tall=vBlade.w;
         int tplIdx=int(vTint.x+.5); float yaw=vTint.y,seed=vTint.z;
         int species=tplIdx/TPL_VARIANTS;
         float cy_=cos(yaw),sy_=sin(yaw);
         vec3 er=EYE-root;
         vec3 lro=vec3(cy_*er.x-sy_*er.z,er.y,sy_*er.x+cy_*er.z)/tall;
         vec3 lrd=normalize(vec3(cy_*rd.x-sy_*rd.z,rd.y,sy_*rd.x+cy_*rd.z));
         vec3 gMin=vec3(-.62,-.06,-.62),gMax=vec3(.62,1.08,.62),gSize=gMax-gMin;
         vec3 gRo=(lro-gMin)/gSize*vec3(float(VOX_W),float(VOX_H),float(VOX_W));
         vec3 gRd=lrd/gSize*vec3(float(VOX_W),float(VOX_H),float(VOX_W));
         vec3 invR=1./mix(gRd,vec3(1e-6),lessThan(abs(gRd),vec3(1e-6)));
         vec3 tA=(vec3(0)-gRo)*invR,tB=(vec3(float(VOX_W),float(VOX_H),float(VOX_W))-gRo)*invR;
         vec3 tN=min(tA,tB),tF=max(tA,tB);
         float t0=max(max(max(tN.x,tN.y),tN.z),0.);
         float t1=min(min(tF.x,tF.y),tF.z);
         if(t1<=t0) discard;
         vec3 ep=gRo+gRd*(t0+1e-4);
         ivec3 cell=clamp(ivec3(floor(ep)),ivec3(0),ivec3(VOX_W-1,VOX_H-1,VOX_W-1));
         ivec3 stp=ivec3(gRd.x>=0. ? 1 : -1,gRd.y>=0. ? 1 : -1,gRd.z>=0. ? 1 : -1);
         vec3 tDelta=abs(invR);
         vec3 nextB=vec3(cell)+vec3(stp.x>0 ? 1. : 0.,stp.y>0 ? 1. : 0.,stp.z>0 ? 1. : 0.);
         vec3 tMax=(nextB-gRo)*invR;
         float tHit=t0; int axis=-1; uint mat=0u;
         bool tplValid=(tplIdx>=0 && tplIdx<TPL_SPECIES*TPL_VARIANTS);
         int tplBase=VOX_TEMPLATES+tplIdx*VOX_VEC4;
         int cachedSlot=-1; vec4 cachedPack=vec4(0);
         ProbeGrid _VG=ProbeGrid(pc.probes);
         for(int i=0;i<VOX_W*2+VOX_H;i++){
            if(cell.x<0 || cell.y<0 || cell.z<0 || cell.x>=VOX_W || cell.y>=VOX_H || cell.z>=VOX_W) break;
            if(tplValid){
               int bitIdx=((cell.y*VOX_W+cell.z)*VOX_W+cell.x)*2;
               int wordIdx=bitIdx>>5;
               int slot=wordIdx>>2;
               if(slot!=cachedSlot){ cachedSlot=slot; cachedPack=_VG.v[tplBase+slot]; }
               int comp=wordIdx&3;
               uint w=comp==0 ? floatBitsToUint(cachedPack.x) : comp==1 ? floatBitsToUint(cachedPack.y) : comp==2 ? floatBitsToUint(cachedPack.z) : floatBitsToUint(cachedPack.w);
               mat=(w>>uint(bitIdx&31))&3u;
            }
            if(mat!=0u){ hit=true; break; }
            if(tMax.x<tMax.y && tMax.x<tMax.z){ tHit=tMax.x; tMax.x+=tDelta.x; cell.x+=stp.x; axis=0; }
            else if(tMax.y<tMax.z){ tHit=tMax.y; tMax.y+=tDelta.y; cell.y+=stp.y; axis=1; }
            else { tHit=tMax.z; tMax.z+=tDelta.z; cell.z+=stp.z; axis=2; }
            if(tHit>t1) break;
         }
         if(!hit) discard;
         vec3 hitLocal=(lro+lrd*tHit)*tall;
         hitPos=root+vec3(cy_*hitLocal.x+sy_*hitLocal.z,hitLocal.y,-sy_*hitLocal.x+cy_*hitLocal.z);
         if(axis==0) hitN=vec3(-float(stp.x),0,0);
         else if(axis==1) hitN=vec3(0,-float(stp.y),0);
         else if(axis==2) hitN=vec3(0,0,-float(stp.z));
         else if(tN.x>=tN.y && tN.x>=tN.z) hitN=vec3(-float(stp.x),0,0);
         else if(tN.y>=tN.z) hitN=vec3(0,-float(stp.y),0);
         else hitN=vec3(0,0,-float(stp.z));
         hitN=normalize(vec3(cy_*hitN.x+sy_*hitN.z,hitN.y,-sy_*hitN.x+cy_*hitN.z));
         macroN=normalize((hitPos-(root+vec3(0,tall*.55,0)))+vec3(0,tall*.15,0)+1e-4);
         float vNoise=hash(vec2(cell.xz)+float(cell.y)*3.1+seed*17.);
         if(mat==1u){
            voxBase=species==1 ? vec3(.40,.38,.34) : species==3 ? vec3(.14,.09,.06) : vec3(.20,.13,.08);
            voxBase*=.82+.32*vNoise; thinV=0.; openV=.50;
         } else {
            vec3 lSun=normalize(vec3(cy_*sun.x-sy_*sun.z,sun.y,sy_*sun.x+cy_*sun.z));
            bool occUp=sampleTreeVoxel(tplIdx,cell+ivec3(0,1,0))!=0u;
            bool occS1=sampleTreeVoxel(tplIdx,cell+ivec3(round(lSun*1.5)))!=0u;
            bool occS2=sampleTreeVoxel(tplIdx,cell+ivec3(round(lSun*3.0)))!=0u;
            voxSun=1.-(occS1 ? .35 : 0.)-(occS2 ? .25 : 0.);
            float voxAO=occUp ? .72 : 1.;
            vec3 shadeC=vec3(.026,.072,.092),midC=vec3(.058,.185,.060),sunC=vec3(.300,.480,.065);
            if(species==1){ midC=vec3(.090,.215,.045); sunC=vec3(.360,.500,.070); }
            else if(species==2){ midC=vec3(.072,.205,.048); sunC=vec3(.280,.460,.062); }
            else if(species==3){ shadeC=vec3(.018,.048,.062); midC=vec3(.036,.115,.052); sunC=vec3(.120,.240,.065); }
            else if(species==4){ shadeC=vec3(.024,.060,.080); midC=vec3(.045,.150,.060); sunC=vec3(.200,.360,.080); }
            float ramp=clamp((mat==3u ? .42 : .16)+.22*(float(cell.y)/float(VOX_H))+.18*max(dot(macroN,sun),0.)+.10*(vNoise-.5)+(seed-.5)*.08,0.,.86);
            int fall=autumnCode(root.xz,species==1 ? 1 : species==0 ? 0 : 3);
            if((fall&3)!=0){ autumnStops(fall&3,shadeC,midC,sunC); if(fall>=4 && ramp<.45) midC=mix(midC,vec3(.058,.185,.060),.5); }
            voxBase=crownPaint(ramp,shadeC,midC,sunC);
            openV=(mat==3u ? .85 : .50)*voxAO;
         }
      } else {
         // Small projected crowns have smooth silhouettes. Solve two
         // ellipsoids on the camera ray, keeping real depth for occlusion.
         int species=int(vGrassTurf.y+.5);
         float seed=vGrassTurf.z,h=max(.01,vGrassTurf.x-vBlade.y),w=vBlade.w;
         bool fir=species==3;
         float nearest=1e9;
         for(int k=0;k<2;k++){
            float lift=fir ? (k==0 ? .43 : .72) : (k==0 ? .66 : .76);
            float rad=w*(fir ? (k==0 ? 1. : .64) : (k==0 ? .87 : .70));
            vec3 c=vBlade.xyz+vec3(0,h*lift,0);
            if(!fir) c.xz+=vec2(seed-.5,.34)*(k==0 ? -.25 : .55)*w;
            vec3 inv=1./vec3(rad,h*(fir ? .28 : (k==0 ? .32 : .24)),rad);
            vec3 o=(EYE-c)*inv,d=rd*inv;
            float a=dot(d,d),t=-dot(o,d)/a;
            vec3 closest=o+t*d;
            float delta=1.-dot(closest,closest);
            if(delta<0.) continue;
            t-=sqrt(delta/a);
            if(t<=0. || t>=nearest) continue;
            nearest=t; hitPos=EYE+rd*t;
            hitN=normalize((o+t*d)*inv*inv);
         }
         if(nearest==1e9) discard;
         macroN=normalize(hitN+vec3(0,.35,0));
         float lift=clamp((hitPos.y-vBlade.y)/h,0.,1.);
         vec3 shadeC=vec3(.024,.068,.088),midC=vec3(.052,.168,.058),sunC=vec3(.240,.410,.065);
         if(fir){ shadeC=vec3(.018,.048,.062); midC=vec3(.036,.115,.052); sunC=vec3(.120,.240,.065); }
         int fall=autumnCode(vBlade.xz,species==1 ? 1 : species==0 ? 0 : 3);
         if((fall&3)!=0) autumnStops(fall&3,shadeC,midC,sunC);
         voxBase=crownPaint(clamp(.08+lift*.52+.12*hitN.y+.18*seed,0.,.86),shadeC,midC,sunC);
         openV=mix(.36,.88,lift);
      }
      #if NY_PASS==10
      vec4 clip=pc.vp*vec4(hitPos,1.);
      float z=clamp(clip.z/max(clip.w,1e-6),0.,1.);
#ifdef NY_VK_REVERSE_Z
      gl_FragDepth=min(1.-z,gl_FragCoord.z);
#else
      gl_FragDepth=max(z,gl_FragCoord.z);
#endif
      #endif
      vec3 nV=normalize(mix(hitN,macroN,.30));
      vec3 viewV=normalize(EYE-hitPos);
      float distV=length(EYE-hitPos);
      vec3 lightV=lightBase*mix(overcast(hitPos.xz),1.,storm);
      float facingV=dot(nV,sun);
      float directV=max(0.,(facingV+.34)/1.34);
      vec3 skyV=mix(heaven,mix(toSun,away,.5-.5*dot(nV,sun)),.30);
      vec3 ambV=skyV*openV*(.62+.38*nV.y)+vec3(.05,.09,.03)*lightV*openV*(1.-.5*nV.y);
      float litV=mix(.55,1.,openV);
      float giReachV=GI_SPACE*float(GI_N)*.5-4.;
      if(giReady() && distance(hitPos.xz,EYE.xz)<giReachV){
         float giW; vec3 gi=giIrradiance(hitPos,max(0.,hitPos.y-shape(hitPos.xz,3u)),nV,giW);
         float fade=giW*(1.-smoothstep(giReachV-14.,giReachV,distance(hitPos.xz,EYE.xz)));
         ambV=mix(ambV,gi,fade);
      }
      vec3 rad=voxBase*(lightV*(directV*litV*voxSun+thinV*.22*max(0.,dot(-viewV,sun))*voxSun)+ambV);
      float runV=max(0.,distV-25.);
      float airV=1.-exp(-runV*mix(.0016,.0045,storm)*airColumn(EYE.y,hitPos.y));
      airV=max(airV,smoothstep(3800.,5800.,distV));
      if(airV>1e-5){
         vec3 haze=skyRadiance(normalize(vec3(-viewV.x,.03,-viewV.z)),sky_,STORM);
         float fwd=pow(max(0.,dot(-viewV,sun)),6.)*day*(1.-storm);
         haze*=1.+fwd*vec3(.30,.18,.04);
         rad=mix(rad,haze,airV);
      }
      outColor=vec4(displayEncode(rad,gl_FragCoord.xy),1.);
      return;
   }
#if NY_PASS==10
   else {
      discard;
   }
#endif
#endif
#if NY_PASS==0 || NY_PASS==1
   if(kind==5){
      vec2 p=vPos.xz; float t=TIME*.9;
      float floorLevel=meshGround(p);
      float calm=exp(-dist*.011),depth=max(SEA-floorLevel,0.);
      if(vPos.y<floorLevel-.012) discard;
      // Remove only detail smaller than a screen pixel. The former distant
      // ripple floor and unfiltered slopes left regular bands at grazing angles.
      float footprint=max(length(dFdx(p)),length(dFdy(p)));
      float rippleFilter=1.-smoothstep(.20,1.20,footprint);
      float swellFilter=1.-smoothstep(3.,14.,footprint);
      vec2 r=rippleFilter>0. ? ripples(p,t)*mix(.008,.055,calm)*(.55+.45*WIND)*rippleFilter : vec2(0);
      vec3 wave=swellField(p);
      vec2 slope=wave.yz*swellFilter;
      n=normalize(vec3(r.x-slope.x,1.,r.y-slope.y));
      float eyeDepth=waterDepth(EYE),under=smoothstep(-.08,.08,eyeDepth);
      // The moving eye band alone cannot decide which face is visible: just
      // above the surface it otherwise adds total internal reflection to the
      // upper face. Use the actual triangle, not the perturbed ripple normal.
      vec3 surfaceNormal=cross(dFdx(vPos),dFdy(vPos));
      if(surfaceNormal.y<0.) surfaceNormal=-surfaceNormal;
      float below=dot(surfaceNormal,view)<0. ? under : 0.;
      // Receivers own volume absorption. This interface contributes only
      // Fresnel reflection and foam, preserving the already-rendered bed.
      vec3 nf=normalize(mix(n,vec3(0,1,0),.65));
      float nv=clamp(dot(nf,view),0.,1.);
      float fresnel=.0204+.9796*pow(1.-nv,5.);
      float opacity=fresnel;
      vec3 ray=reflect(-view,nf); ray.y=abs(ray.y);
      // Broaden the horizon reflection with roughness, retaining the
      // zenith at normal incidence. One atmosphere evaluation per pixel.
      vec3 mirror=skyRadiance(normalize(ray+vec3(0.,.12+.09*storm,0.)),sky_,STORM);
      vec3 color=mirror+vec3(.70,.80,1.)*lightning(TIME,STORM).x*.85;
      // Quiet open water: broad reflections and a few glints. Dense white
      // noise covered the transmitted bed and made every calm wave foam.
      float path_=pow(max(dot(ray,sun),0.),mix(28.,90.,calm));
      float glitter=smoothstep(.93,.975,value(p*2.2+r*4.+t*vec2(.28,-.19)))*smoothstep(.35,.65,path_);
      color+=light*(glitter*.65+path_*.16)*mix(.5,1.1,calm);
      // A single shaped wash follows the actual shoreline. A few detached
      // curls and rock collars carry its shape; no tiled foam web or stacked
      // depth contours. Pixel filtering keeps these painted edges clean.
      float swash=max(vPos.y-floorLevel,0.);
      float wash=value(p*.24+vec2(t*.035,-t*.023));
      float feather=max(fwidth(swash)*1.25,.006);
      float width=.032+.055*wash;
      float edge=1.-smoothstep(width-feather,width+.018+feather,swash);
      float surge=.5+.5*sin(TIME*.95-value(p*.08)*6.2832);
      float curlDepth=.12+.13*surge+.04*wash;
      float curls=(1.-smoothstep(.008,.026+feather,abs(swash-curlDepth)))
         *smoothstep(.52,.76,value(p*.32+vec2(t*.035,3.)))
         *(1.-smoothstep(55.,110.,dist));
      float rim=0.;
      // Boulders that break the surface wear a lace collar of foam.
      if(depth<4. && dist<120.){
         float gap=rockGap(p)+.04*(wash-.5);
         rim=(1.-smoothstep(.03,.17,gap))*smoothstep(-.09,.015,gap)*(.68+.32*wash);
      }
      float cap=storm*.32*smoothstep(.025,.065,wave.x)
         *smoothstep(.78,.93,value(p*.22-t*.04))*smoothstep(1.,4.,depth)*calm;
      float foam=clamp(max(max(edge*.92,curls*.62),rim*.82)+cap,0.,.96)*step(.001,depth);
      color=mix(color,vec3(.93,.97,.96)*(light*max(sun.y,0.)*.38+heaven*.56),foam*.88);
      opacity=mix(opacity,.94,foam);
      vec3 haze=skyRadiance(normalize(vec3(-view.x,.012,-view.z)),sky_,STORM);
      color=mix(color,haze,1.-exp(-max(0.,dist-60.)*mix(.00085,.004,storm)));
      if(below>0.){
         // The same moving surface controls the transition and Snell window.
         // Blend premultiplied contributions so a nearly transparent upper
         // face does not flash bright as it becomes the submerged interface.
         float wetPath=waterLength(eyeDepth,0.,dist);
         vec3 water=waterVolume(-view,sky_,day,storm,waterScatterDepth(eyeDepth,0.,wetPath),TIME);
         // From below the lens of every ripple counts: the rim of the sky
         // window wavers and breaks into bright flakes.
         vec3 lens=normalize(vec3(n.x*2.4,n.y,n.z*2.4));
         float cosine=clamp(-dot(view,lens),0.,1.);
         float sinT2=1.333*1.333*(1.-cosine*cosine);
         float reflected=1.;
         if(sinT2<1.){
            // Exact water-to-air Fresnel shapes the clear sky window.
            float cost=sqrt(max(1.-sinT2,0.));
            float rs=(1.333*cosine-cost)/max(1.333*cosine+cost,.0001);
            float rp=(cosine-1.333*cost)/max(cosine+1.333*cost,.0001);
            reflected=clamp((rs*rs+rp*rp)*.5,0.,1.);
         }
         // Transmit the actual rendered sky/clouds and above-water objects.
         // A synthetic skyRadiance replacement lost all cloud silhouettes.
         // One scalar transmittance lets the existing framebuffer show through;
         // submerged receivers retain their full RGB volume attenuation.
         float transmission=dot(waterTransmittance(wetPath,storm),vec3(.2126,.7152,.0722));
         float glimmer=causticNet(p*.42+slope*3.,TIME)*exp(-dist*.045);
         vec3 reflectedWater=water*(.80+.34*smoothstep(-.035,.035,slope.x*.7+slope.y))
            +vec3(.10,.42,.38)*glimmer*(.05+.95*day)*(1.-.7*storm)*exp(-eyeDepth*.06);
         float belowOpacity=1.-(1.-reflected)*transmission;
         vec3 belowPremultiplied=reflectedWater*reflected*transmission+water*(1.-transmission);
         color=mix(color*opacity,belowPremultiplied,below);
         opacity=mix(opacity,belowOpacity,below);
         color/=max(opacity,.0001);
      }
      outColor=vec4(displayEncode(color,gl_FragCoord.xy),clamp(opacity,0.,1.));
      return;
   }
#endif
#if NY_PASS!=1 && NY_PASS!=10
if(false){}
#if NY_PASS==0 || NY_PASS==2
   else if(kind==0){
      float wave=gust(vPos.xz);
      vec2 p=vPos.xz;
      // Take derivatives before any per-pixel discard or material branch.
      vec3 dx=dFdx(vPos),dy=dFdy(vPos);
      float footprint=max(length(dx),length(dy));
      vec3 face=cross(dx,dy);
      vec3 geometric=face*inversesqrt(max(dot(face,face),1e-18));
      if(geometric.y<0.) geometric=-geometric;
      if(rampCut(p)) discard;
      // Large stylised facets follow the surface. The actual triangle
      // supplies close relief, saving three six-octave samples per pixel.
      vec3 broad=n;
      // Resolve one stable facet lattice up close. The mesh already
      // supplies large facets in the distance, including sculpted ridges.
      float farWeight=smoothstep(68.,132.,dist);
      n=dist>=132. ? geometric : normalize(mix(facetNormal(p,4.),geometric,.19+.81*farWeight));
      float continent=smoothstep(140.,360.,dist)*smoothstep(6.,24.,vPos.y);
      n=normalize(mix(n,broad,.87*continent));
      float relief=mix(broad.y,n.y,smoothstep(54.,88.,dist));
      float grade=mix(n.y,relief,.30);
      float o=plots(p),landEdge=min(o,bunker(p)),hill=massif(p),shore=coast(p,landEdge,hill);
      float beach=smoothstep(23.,31.,shore+5.*value(p*.35)-2.);
      base=turf(p);
      // Under standing blades the soil is dark; far away blades and soil
      // average out, with the wind still running over them.
      float cover=smoothstep(45.,120.,dist);
      base*=mix(.54,.90,cover)*(1.+.14*(wave-.5)*cover*WIND);
      // Far meadows keep the blades' wind-combed patches: the same drift
      // field that sets blade height paints long lighter and darker swathes.
      {
         vec2 drift=vec2(dot(p,vec2(.86,.51)),dot(p,vec2(-.51,.86)));
         float combed=value(drift*vec2(.072,.19)+.28*sin(p.yx*.29));
         base*=1.+.23*(combed-.5)*smoothstep(25.,90.,dist)*(1.-smoothstep(.7,3.,footprint));
      }
      float fleck=.5;
      if(dist<115.){
         fleck+=.6*(value(p*vec2(2.1,1.3))-.5)*(1.-smoothstep(.12,.44,footprint));
         fleck+=.4*(value(p*6.3)-.5)*(1.-smoothstep(.04,.15,footprint));
         base*=1.+(fleck-.5)*.18*exp(-dist*.024);
      }
      // Beyond the flower meshes, a meadow keeps its colour as painted
      // dabs in the turf, broken up so it never reads as a flat decal.
      if(dist>9. && dist<135.){
         float meadow=flowerField(p)*smoothstep(9.,16.,dist)*(1.-smoothstep(105.,135.,dist))*(1.-beach);
         if(meadow>.001){
            float hue=flowerHue(p);
            vec3 petal=petalColor(hue);
            float dab=smoothstep(.50,.78,value(p*2.3+7.)*.65+value(p*7.7)*.35);
            base=mix(base,petal*.75,meadow*dab*.55);
         }
      }
      // Broken earth around footings, fading to grass beyond the paths
      // through a ragged edge of turf.
      float bite=o<1.5 ? trodden(p) : 0.;
      // Only the hatch is a plot: a thin worn lip of earth, 0.4 m or so.
      float edge=(1.-smoothstep(.02,.30+.25*bite,o+(.5-fleck)*.15))*(1.-beach);
      if(edge>.003){
         vec2 tilt; vec3 earth=dirt(p,footprint,tilt);
         base=mix(base,earth,edge*.92);
         n=normalize(n+vec3(tilt.x,0,tilt.y)*edge);
      }
      open=mix(smoothstep(-.4,1.6,o),1.,cover);
      thin=.30*cover*(1.-beach);
      {
         float clr=clearing(p,landEdge,hill,shore)*(1.-beach);
         if(clr>.003){
            vec2 tilt; vec3 bed=gravel(p,dist,footprint,tilt);
            float w=smoothstep(.10,.55,clr+(fleck-.5)*.25);
            base=mix(base,bed,w); n=normalize(n+vec3(tilt.x,0,tilt.y)*w);
            open=mix(open,1.,w); thin*=1.-w;
         }
         // Scree on the hills: where the blades thin on the massif's
         // foot, stony soil shows in patches instead of flat turf.
         if(hill>.05){
            float scree=smoothstep(.45,.72,value(p*.09+9.)*.7+value(p*.6)*.3)*smoothstep(.05,.25,hill)*(1.-beach);
            if(scree>.01){
               vec2 tilt; vec3 bed=gravel(p,dist,footprint,tilt)*vec3(.92,.95,1.);
               base=mix(base,bed,scree*.85); n=normalize(n+vec3(tilt.x,0,tilt.y)*scree);
               open=mix(open,1.,scree);
            }
         }
      }
      {
         float bw=beach*(1.-smoothstep(1.4,3.6,vPos.y));
         if(bw>0.){
            vec2 tilt; vec3 shore_=dune(p,vPos.y,dist,1.-smoothstep(.0,.55,beach),footprint,tilt);
            base=mix(base,shore_,bw);
            n=normalize(n+vec3(tilt.x,0,tilt.y)*bw);
         }
      }
      open=mix(open,1.,beach);
      // Bare rock wherever soil cannot hold.
      float bare=0.;
      if(hill>0. || vPos.y>18.){
         // Resolve outcrops over metres. Lichen gives way to bare stone
         // before the faces become too steep for turf or loose scree.
         float seam=mix(value(p*.14+vPos.y*.07),value(p*.021+vPos.y*.013),continent)-.5;
         base=mix(base,vec3(.113,.133,.154)*(.92+.26*seam),continent*smoothstep(42.,130.,vPos.y));
         bare=1.-smoothstep(.64,.83,grade+.115*seam);
         float ledge=1.-smoothstep(.76,.92,grade+.08*seam);
         base=mix(base,vec3(.132,.137,.081),.58*ledge);
      }
      if(bare>0.){
         if(dist<150.){
            // Cut facets, like the boulders: each cell of the cliff, some
            // 2.4 m across, turns its own flat plane and tone.
            vec2 g=vPos.xz/2.4+vec2(vPos.y*.35,-vPos.y*.2),k=floor(g),id0=k; float best=9.;
            for(int y=-1;y<2;y++) for(int x=-1;x<2;x++){
               vec2 id=k+vec2(x,y),at=id+hash2(id+13.)-g; float d=dot(at,at);
               if(d<best){ best=d; id0=id; }
            }
            vec2 tilt=(hash2(id0*1.7+5.)-.5)*.9;
            float vw=1.-smoothstep(120.,150.,dist);
            n=normalize(mix(n,normalize(n+vec3(tilt.x,0,tilt.y)),bare*.8*vw));
            base=mix(base,stone(vPos,n)*mix(.82,.62+.40*hash(id0+2.),vw),bare);
         } else {
            base=mix(base,stone(vPos,n)*.82,bare);
         }
         thin*=1.-bare;
      }
      // Snow on the continents' peaks, on ground flat enough to hold it.
      if(vPos.y>140.){
         float snow=snowCover(p,vPos.y)*smoothstep(.51,.77,grade);
         vec3 ice=mix(vec3(.52,.68,.82),vec3(.89,.93,.97),smoothstep(.44,.90,n.y));
         base=mix(base,ice,snow); thin*=1.-snow;
      }
   }
#endif
#if NY_PASS==0 || NY_PASS==3
   else if(kind==1){
      float wave=_bHoist ? vCard.y : gust(vPos.xz);
      // Softly folded leaf faces retain their green body. A narrow central
      // rib resolves only nearby; bases and tips do not turn black or white.
      base=vGrassTurf*mix(vec3(.84,.94,1.04),vec3(1.24,1.13,.91),vTint.x);
      float lift=smoothstep(.0,.92,vTint.y),fold=1.-abs(vCard.x);
      float rib=(1.-smoothstep(.035,.18,abs(vCard.x)))*(1.-smoothstep(.28,.80,fwidth(vCard.x)));
      base*=mix(vec3(.64,.72,.63),vec3(1.09,1.06,.91),lift)*(.92+.11*fold+.055*rib);
      base+=vec3(.033,.023,.005)*smoothstep(.68,1.,vTint.y)*smoothstep(.54,.91,vTint.x);
      float shoreWarm=(1.-smoothstep(.2,2.2,vPos.y-SEA))*smoothstep(.25,.95,vTint.y);
      base=mix(base,base*vec3(1.18,1.05,.74),shoreWarm*.55);
      thin=.40*lift; sheen=.24*lift;
      base*=1.+.065*(wave-.5)*WIND*vTint.y;
      // Past the flower meshes, blade tips in a meadow carry its petal
      // colour in scattered dabs, so the meadow still reads far away.
      if(dist>9. && vTint.y>.55 && vBlade.w<165.){
         float meadow=flowerField(vPos.xz)*smoothstep(9.,16.,dist)*smoothstep(.55,.95,vTint.y);
         if(meadow>.001){
            float dab=smoothstep(.55,.80,value(vPos.xz*2.3+7.)*.65+value(vPos.xz*7.7)*.35);
            base=mix(base,petalColor(flowerHue(vPos.xz)),meadow*dab*.85);
         }
      }
   }
#endif
#if NY_PASS==0 || NY_PASS==4
   else if(kind==4){
      // Colour and shallow relief share the same bark structure. Broken
      // furrows, thin scars and small plates keep the species recognisable
      // without painting long black stripes onto the trunk's facets.
      float A=vCard.x,Y=vCard.y,relief=0.,seed=hash(floor((vPos.xz-ORIGIN)/STEP)+.5); // the tree cell this wood stands in
      // dR/dA and dR/dY when a bark knows them analytically.
      vec2 barkSlope=vec2(0); bool analytic=false;
      #define RING(f,g) barkField(A,Y,f,g)
      if(vTint.x>.5){
         float paper=RING(11.,1.4),grain=RING(34.,7.);
         // Quiet ivory paper, interrupted by separate dark lenticels. Broad
         // bright/grey peel clouds looked like chalk painted behind the marks.
         base=mix(vec3(.36,.35,.305),vec3(.43,.42,.365),paper);
         float dash=smoothstep(.64,.79,RING(7.,15.))*smoothstep(.30,.65,RING(18.,1.1));
         base=mix(base,vec3(.045,.043,.036),dash*.92);
         base*=1.+.025*(grain-.5);
         base=mix(vec3(.16,.145,.115),base,smoothstep(.04,.90,Y+.22*RING(12.,3.)));
         relief=.0008*(paper-.5)+.0003*(grain-.5)-.0006*dash;
      } else if(vTint.x>.05 && vTint.x<.10){
         float plate=RING(14.,2.7),grain=RING(38.,8.);
         float ph=A*(12./6.2831853)+.48*RING(5.,.85)+.18*sin(Y*1.4),fw=fwidth(ph);
         float fissure=(1.-smoothstep(.025,.11+fw,abs(fract(ph)-.5)))*smoothstep(.42,.72,RING(17.,3.3));
         fissure*=1.-smoothstep(.18,.50,fw);
         base=mix(vec3(.095,.074,.050),vec3(.170,.134,.090),plate*.70+RING(5.,.7)*.30);
         base*=(1.-.16*fissure)*(1.+.055*(grain-.5));
         relief=.0022*(plate-.5)-.0018*fissure+.0005*(grain-.5);
      } else if(vTint.x>.1 && vTint.x<.2){
         // Rounded red-brown scales overlap in staggered, irregular rows.
         float col=A*(10./6.2831853)+.38*RING(4.,.7)+.13*sin(Y*1.3);
         float row=Y*2.6+mod(floor(col),10.)*.37+.26*RING(8.,1.3);
         vec2 cellF=vec2(mod(floor(col),10.),floor(row));
         vec2 f=fract(vec2(col,row));
         float seam=min(min(f.x,1.-f.x),min(f.y,1.-f.y)*.8);
         float fw=max(fwidth(col),fwidth(row));
         float detail=1.-smoothstep(.20,.65,fw);
         float plate=mix(.75,smoothstep(.02,.12+fw,seam),detail);
         float tone=mix(.5,hash(cellF*1.7+.5),detail),grain=RING(40.,7.);
         base=mix(vec3(.095,.061,.035),vec3(.165,.113,.067),tone)*(1.-.15*(1.-plate));
         base*=1.+.045*(grain-.5);
         base=mix(base,vec3(.075,.066,.044),(1.-smoothstep(.1,1.1,Y))*.32);
         relief=.0024*(plate-.75)+.0007*(tone-.5)+.0004*(grain-.5);
      } else if(vTint.x>.1){
         // Palm leaf scars soften into the dry, fibrous grey-brown stem.
         float ry=Y*1.8+.08*sin(A*2.+Y*.7)+.20*RING(5.,.4);
         float fw=fwidth(ry);
         float scar=1.-smoothstep(.0,.16+fw,abs(fract(ry+.38)-.5));
         scar*=1.-smoothstep(.25,.5,fw);
         float tone=RING(6.,.40),grain=RING(44.,2.7);
         vec3 stem=mix(vec3(.150,.112,.072),vec3(.255,.195,.128),tone);
         stem*=1.+.035*(grain-.5);
         base=stem*(1.-.14*scar);
         relief=.0005*(tone-.5)+.0005*(grain-.5)-.0012*scar;
      } else {
         if(vTint.x>.01){
            // The painted bark the user picked (2026-12-24): broad wandering
            // plates, soft dark valleys, long brush streaks. Colour only: its
            // screen-space relief drew seams at the mesh's facets and rings.
            // Dark at the root and warmer up the stem; detail fades before it
            // can alias.
            float wob=.70*RING(3.,.35)+.22*sin(Y*.6+A*2.)+.15*RING(8.,.9);
            float ph=A*((vTint.x>.01 ? 4. : 7.)/6.2831853)+wob+Y*.04,fw=fwidth(ph);
            float near=1.-smoothstep(.15,.45,fw);
            float f=fract(ph),across=abs(f-.5)*2.;
            float gw=.30+.22*RING(6.,.7);
            float valley=(1.-smoothstep(0.,gw+fw*1.5,1.-across))*mix(.45,1.,near);
            float crest=sin(3.1416*f);
            float brush=RING(23.,.22),streak=RING(41.,.30),grain=RING(52.,5.);
            float rise=smoothstep(-.2,3.5,Y);
            vec3 dark=vec3(.115,.076,.052),warm=vec3(.285,.188,.118),lift=vec3(.430,.310,.200);
            base=mix(dark,warm,.42+.42*rise+.20*(brush-.5));
            base*=1.+near*(.18*(streak-.5)+.06*(grain-.5));
            base=mix(base,lift,.50*near*smoothstep(.40,1.,crest)*(.4+.6*streak));
            base=mix(base,vec3(.045,.029,.022),valley*.82);
            relief=.0014*(crest-.5)*(1.-valley)-.0014*valley;
         } else {
            // Broadleaf trunk: overlapping painted plates, after a
            // hand-painted oak. Long lens-shaped plates taper to a point at
            // both ends (no horizontal cuts); a second layer, staggered half
            // a plate across and along, fills between them over the dark
            // bark beneath. Each plate catches light on its left edge and
            // falls softly into shade; edges stay soft, like brush strokes.
            // Detail fades to the mid tone before it can alias.
            const float N=7.;
            float warp=.38*sin(Y*.45+seed*6.2832)+.20*sin(Y*1.1+A+seed*3.)+.14*RING(5.,.6);
            float x0=A*(N/6.2831853)+warp,fw=fwidth(x0)+fwidth(Y)*.25;
            float near=1.-smoothstep(.18,.50,fw);
            float brush=RING(23.,.25),streak=RING(37.,.35);
            vec3 recess=vec3(.066,.045,.032),body=vec3(.212,.143,.093),litC=vec3(.390,.275,.175);
            float hatch=RING(61.,.45);
            vec3 painted=recess*(1.+.20*brush);
            float cover=0.,crest=0.;
            for(int layer=1;layer>=0;layer--){
               float x=x0+.5*float(layer);
               float col=mod(floor(x),N),f=fract(x);
               float hc=hash(vec2(col,seed*13.+1.+float(layer)*7.));
               float len=2.2+2.2*hc,yy=Y/len+hc*3.7+.5*float(layer),s=fract(yy);
               float hs=hash(vec2(col+floor(yy)*7.,seed*5.+2.+float(layer)*3.));
               float cx=.5+.14*(hs-.5);
               // Lens: full through the middle, a rounded point at each end.
               float halfw=(layer==0 ? .56 : .40)*pow(max(sin(3.1415927*s),0.),.45)*(.85+.15*hs);
               float dx=abs(f-cx);
               float soft=.06+fw;
               float m=1.-smoothstep(halfw-soft,halfw,dx);
               float across=clamp((f-(cx-halfw))/max(2.*halfw,.04),0.,1.);
               vec3 c=mix(body*1.06,body*.78,smoothstep(.10,1.,across));
               c=mix(c,litC,(1.-smoothstep(.0,.20,across))*(.55+.45*streak)*smoothstep(.10,.35,halfw));
               c*=1.+.10*(brush-.5)+.07*(streak-.5)+.06*(hs-.5)+.07*near*(hatch-.5);
               // A soft dark seam where a plate's edge sits over another.
               c*=1.-.30*smoothstep(halfw-soft*1.6,halfw-soft*.3,dx);
               painted=mix(painted,c,m);
               cover=max(cover,m); crest=mix(crest,1.-across,m);
            }
            vec3 mid=mix(body*.88,body,.5+.3*(brush-.5));
            base=mix(mid,painted,near)*(.88+.18*smoothstep(-.2,3.5,Y));
            relief=near*(.0014*cover*crest-.0010*(1.-cover));
         }
         // Darker foot with a trace of moss on its shaded side.
         float foot=1.-smoothstep(0.,.9,Y+.35*RING(9.,1.));
         base*=1.-.22*foot;
         base=mix(base,vec3(.055,.075,.040),foot*.30*smoothstep(-.2,.7,cos(A-.6)));
         // Each broadleaf stand mixes barks: dark umber, warm red-brown
         // and the painted mid brown, one per tree.
         if(vTint.x<.05){ float bt=fract(seed*5.13); base*=bt<.33 ? vec3(.72,.68,.66) : bt<.66 ? vec3(1.18,.86,.70) : vec3(1.); }
      }
      #undef RING
      // Relief is a function of the bark's own coordinates (A around, Y
      // up), so take its gradient there: solve the screen derivatives for
      // dR/dA and dR/dY, and the surface tangents dP/dA, dP/dY likewise.
      // Unlike a screen-space bump against per-triangle position slopes,
      // this is continuous across facets and rings, which showed as seams.
      {
         vec2 dA=vec2(dFdx(vCard.x),dFdy(vCard.x)),dY=vec2(dFdx(vCard.y),dFdy(vCard.y));
         float det=dA.x*dY.y-dA.y*dY.x;
         if(abs(det)>1e-10 && dist<28.){
            vec2 dR=vec2(dFdx(relief),dFdy(relief));
            float rA=(dR.x*dY.y-dR.y*dY.x)/det,rY=(dA.x*dR.y-dA.y*dR.x)/det;
            if(analytic){ rA=barkSlope.x; rY=barkSlope.y; }
            vec3 pA=(dFdx(vPos)*dY.y-dFdy(vPos)*dY.x)/det,pY=(dA.x*dFdy(vPos)-dA.y*dFdx(vPos))/det;
            vec3 bump=rA*pA/max(dot(pA,pA),1e-6)+rY*pY/max(dot(pY,pY),1e-6);
            bump-=n*dot(bump,n);
            bump*=min(1.,.60/max(length(bump),.0001));
            n=normalize(n-bump);
         }
      }
      sheen=.018;
   }
#endif
#if NY_PASS==0 || NY_PASS==5 || NY_PASS==6
   else if(kind==7){
      vec3 face=normalize(cross(dFdx(vPos),dFdy(vPos)));
      if(dot(face,n)<0.) face=-face;
      n=normalize(mix(face,n,.52));
      vec3 patchPos=vPos+vec3(vTint.x*20.,0.,vTint.x*8.);
      base=stone(patchPos,n)*mix(.76,1.08,vTint.x);
      float moss=smoothstep(.32,.70,value(patchPos.xz*.73))*smoothstep(.24,.91,n.y);
      base=mix(base,vec3(.075,.104,.035),moss*.68);
      // Ground pebbles (props) are darker, weathered and earthy.
      if(vTint.y>.5) base*=vec3(.55,.52,.48);
      // Subtle wet-algal patina near the waterline before wet darkening.
      float tideMoss=smoothstep(SEA+.38,SEA-.15,vPos.y)*smoothstep(.15,.75,n.y);
      base=mix(base,vec3(.048,.092,.042),tideMoss*.35);
      // Wet stone darkens and gains sheen; water along the viewing ray
      // supplies its tint once, below, instead of painting the rock teal.
      float wet=1.-smoothstep(SEA+.05,SEA+.45+.10*sin(TIME*.62+vPos.x*.3),vPos.y);
      base*=1.-.42*wet; sheen=max(sheen,.9*wet);
   }
#endif
#if NY_PASS==0 || NY_PASS==6 || NY_PASS==9
   else if(kind==13){
      if(vTint.y>1.5){
         // Solid cut ends carry radial grain, with a darker weathered rim.
         // Filter rings and checking before they turn into distant stripes.
         float radius=length(vCard),phase=radius*11.+value(vCard*3.+vTint.x*9.)*.45;
         float detail=1.-smoothstep(.22,.80,fwidth(phase));
         float ring=(1.-smoothstep(.07,.20,abs(fract(phase)-.5)))*detail;
         float angle=atan(vCard.y,vCard.x)-vTint.x*6.2831853;
         float split=(1.-smoothstep(.015,.055,abs(sin(angle))))*smoothstep(.30,.85,radius);
         split*=1.-smoothstep(.04,.18,fwidth(angle));
         base=mix(vec3(.085,.052,.027),vec3(.155,.103,.057),vTint.x);
         base*=1.-.16*ring-.38*split;
         base=mix(base,base*vec3(.53,.57,.60),smoothstep(.78,1.03,radius));
      } else {
         vec2 grain=vec2(vCard.x*1.6,vCard.y*7.+vTint.x*40.);
         float streak=mix(value(grain),value(grain-vec2(0,6.2831853*7.)),smoothstep(5.,6.2831853,vCard.y));
         streak=mix(.5,streak,1.-smoothstep(.20,.75,length(fwidth(grain))));
         // Weathered wood stays a deep warm brown in the sun. Keep the fine
         // grain readable without bleaching every upward-facing log surface.
         base=mix(vec3(.042,.030,.020),vec3(.095,.067,.041),vTint.x)*(.87+.22*streak);
      }
   }
#endif
#if NY_PASS==0 || NY_PASS==9
   else if(kind==14){
      // Fallen oak, birch and pine leaves: serrated tips with a fine vein,
      // ochre and olive tones. Each leaf is a single horizontal card.
      vec2 c=vCard;
      int fall=int(vTint.z+.5)-10;
      float edge=(1.-pow(abs(c.y),1.8))*(.78+.12*cos(5.*atan(c.x,c.y)+vTint.x*8.));
      if(abs(c.x)>max(0.,edge)) discard;
      float vein=1.-smoothstep(.02,.13,abs(c.x));
      base=mix(vec3(.19,.110,.038),vec3(.10,.145,.045),vTint.x*.5+vTint.y*.5);
      if(fall>=1 && fall<=3){ vec3 aS,aM,aU; autumnStops(fall,aS,aM,aU); base=mix(base,mix(aM,aU,.25),.70*step(.25,vTint.x)); }
      base*=.75+.30*value(vPos.xz*12.);
      base+=vec3(.032,.026,.004)*vein;
      thin=.25; open=1.;
   }
#endif
#if NY_PASS==0 || NY_PASS==3 || NY_PASS==9
   else if(kind==15){
      // Petal UVs follow the actual folded mesh, with a warm throat and
      // faint longitudinal veins that disappear before they alias.
      float tip=clamp(vCard.y,0.,1.);
      base=petalColor(vTint.x);
      base=mix(base*.60+vec3(.018,.012,.003),base,smoothstep(.06,.68,tip));
      float phase=vCard.x*14.+sin(tip*7.+vTint.x*9.)*.4;
      float vein=(1.-smoothstep(.10,.30,abs(sin(phase))))*(1.-smoothstep(.4,1.2,fwidth(phase)));
      base*=1.-.065*vein*smoothstep(.08,.30,tip)+.035*vTint.y;
      thin=.34+.18*tip; open=.94;
   }
   else if(kind==16){
      base=mix(vec3(.045,.100,.027),vec3(.09,.15,.033),vTint.x);
      if(vTint.y>.5){
         float rib=1.-smoothstep(.02,.12,abs(vCard.x));
         base*=.80+.20*vCard.y;
         base+=vec3(.014,.019,.004)*rib;
      }
      thin=.34; open=.85;
   }
#endif
#if NY_PASS==0 || NY_PASS==4
   else if(kind==18){
      // The stand-in trees: flat facets in the real trees' painted greens
      // and barks, lit like the crowns (the sunward top brighter).
      int code=int(vTint.x+.5),sp=code&7,fall=(code>>3)&3;
      if(vTint.y<.5) base=sp==1 ? vec3(.62,.60,.55) : vec3(.20,.135,.085);
      else {
         vec3 mid_=sp==1 ? vec3(.090,.215,.045) : sp==4 ? vec3(.045,.150,.060) : sp==3 ? vec3(.030,.095,.055) : sp==2 ? vec3(.070,.180,.050) : vec3(.058,.185,.060);
         vec3 sun_=sp==1 ? vec3(.360,.500,.070) : sp==4 ? vec3(.200,.360,.080) : sp==3 ? vec3(.090,.200,.080) : sp==2 ? vec3(.240,.400,.080) : vec3(.300,.480,.065);
         if(fall!=0){ vec3 aS; autumnStops(fall,aS,mid_,sun_); }
         base=mix(mid_,sun_,.30*smoothstep(.62,1.,vTint.z))*(.80+.25*vTint.z);
      }
      thin=vTint.y<.5 ? 0. : .25; open=1.;
   }
#endif
#if NY_PASS==0 || NY_PASS==3 || NY_PASS==9
   else if(kind==17){
      float detail=1.-smoothstep(.25,.9,length(fwidth(vCard*15.)));
      float pollen=value(vCard*15.+vTint.x*40.);
      base=mix(vec3(.37,.17,.025),vec3(.59,.34,.055),.5+(pollen-.5)*detail);
      thin=.10; open=.96;
   }
#endif
#if NY_PASS==0
   else if(kind==12){
      // A low-poly foliage face in natural leaf greens (darker than the
      // grass), cool or warm per tree, birches lighter and yellower. Each
      // face takes its own small tone step: the facets read, not toy-like.
      float seed=fract(vTint.x);
      base=mix(vec3(.050,.094,.031),vec3(.100,.152,.043),vTint.y);
      base=mix(base,seed<.5 ? vec3(.040,.090,.052) : vec3(.122,.136,.040),abs(seed-.5)*1.0);
      if(vTint.x>=.5) base=base*1.15+vec3(.012,.010,0.);
      thin=.45; sheen=.25;
   }
#endif
#if NY_PASS==0 || NY_PASS==4
   else if(kind==8){
      // Fir foliage follows individual boughs as tapered needle sprays.
      // The same branching outline serves the lower crown and upper leader.
      vec2 c=vCard; float hit=-1.,tone=0.,tipU=0.;
      {
         // Persistent branch structure: one tapered twig and seven short,
         // staggered lateral sprigs. Filtering only fills needles inside
         // these narrow outlines; it can never reveal the rectangular card.
         if(c.y<0. || c.y>1. || abs(c.x)>1.) discard;
         float spine=.026*(1.-.55*c.y)*(1.-smoothstep(.84,1.,c.y));
         if(abs(c.x)<spine){ hit=.45; tone=fract(vTint.y*5.7); }
         for(int twig=0;twig<7;twig++){
            float h=fract(vTint.y*13.7+float(twig)*.618034);
            float g=fract(vTint.y*7.9+float(twig)*.414214);
            float side=(twig%2==0 ? 1. : -1.)*(vTint.y<.5 ? 1. : -1.);
            float at=.09+.115*float(twig)+.024*(h-.5);
            vec2 s=vec2(0,at);
            vec2 e=vec2(side*.82*(1.-.68*at)*(.83+.17*g),at+(.13+.04*h)*(1.-.3*at));
            vec2 d=e-s,q=c-s;
            float u=dot(q,d)/dot(d,d);
            float across=dot(q,vec2(-d.y,d.x))/length(d);
            float phase=u*(7.+2.*h)+abs(across)*24.+g*3.;
            float distant=smoothstep(.20,.75,fwidth(phase));
            if(u<=0. || u>=1.) continue;
            float radius=(.055+.020*g)*(1.-.18*at)*sqrt(max(0.,sin(u*3.14159265)));
            // Four offset needle tufts keep a serrated brush outline even
            // when individual needle gaps are smaller than a pixel.
            // Fine, fern-like sprigs (the user's pick, 2026-12-24).
            radius*=.28+.72*smoothstep(.10,.75,abs(sin(u*12.56637+g*1.3+(across<0. ? .9 : 0.))));
            if(abs(across)>=radius) continue;
            if(abs(across)>.012 && abs(fract(phase)-.5)>mix(.34,.5,distant)) continue;

            float needle=1.-abs(across)/max(radius,.00001);
            if(needle>hit){ hit=needle; tone=fract(h*5.7); tipU=u; }
         }
      }
      if(hit<0.) discard;
      // Painted like the broadleaf crowns: each spray darkens toward the
      // bough and brightens to yellow-green tips; upward-facing sprays and
      // the upper crown sit higher on the ramp.
      float seed=fract(vTint.x);
      float r=.10+.55*(giReady() ? .45 : smoothstep(.45,.95,open))+.28*c.y+.10*(tone-.5)+.06*(seed-.5);
      base=vTint.x>=1. ? crownPaint(r,vec3(.020,.060,.050),vec3(.055,.160,.045),vec3(.230,.400,.065))
         : crownPaint(r,vec3(.016,.046,.058),vec3(.036,.112,.060),vec3(.165,.300,.080));
      base*=1.+(seed-.5)*vec3(.08,-.02,-.10);
      // A darker needle base and fresh light-green growth at sprig tips.
      base*=.80+.20*hit;
      base=mix(base,vec3(.150,.300,.085),.45*smoothstep(.70,1.,tipU)*hit);
      if(!giReady()) base*=.62+.38*open;
      thin=.40; sheen=.12;
   }
   else if(kind==6){
      // Leaflets rake toward the tip of the frond.
      // Each is a narrow blade off the midrib with a clean gap to the
      // next, tapering to a point at the frond's edge.
      float row=vCard.y*PALM_SEG-vCard.x*PALM_SLANT;
      if(vCard.x>.98 || (vCard.x>.08 && palmLeaflet(vCard)<0.)) discard;
      // The shared crown ramp along the frond: shaded where it leaves the
      // crown, sunlit toward the tips and leaflet edges. Leaflets vary only
      // softly so the frond reads as one painted shape.
      float r=.12+.50*smoothstep(.0,.85,vCard.y)+.22*vCard.x+.12*(vTint.y-.5);
      base=crownPaint(r,vec3(.022,.066,.060),vec3(.062,.180,.052),vec3(.300,.450,.075));
      base*=.93+.14*fract(sin(floor(row)*12.9898+vTint.x*7.)*43758.545);
      // A pale straw midrib.
      base=mix(vec3(.21,.20,.08),base,smoothstep(.02,.09,vCard.x)); thin=.7; sheen=.35;
   }
#endif
#if NY_PASS==0 || NY_PASS==8
   else if(kind==10){
      // Shallow seagrass tapers to pointed backlit tips; deeper kelp stays a fuller olive-amber ribbon.
      float deep=clamp(vTint.z,0.,1.);
      float edgeLim=mix(mix(.94,.10,smoothstep(.65,1.,vTint.y)),.96,deep);
      if(abs(vCard.x*2.-1.)>edgeLim) discard;
      vec3 grassBase=vec3(.026,.115,.054),grassTip=vec3(.255,.485,.078);
      vec3 kelpBase=vec3(.036,.080,.026),kelpTip=vec3(.195,.175,.040);
      vec3 shallowCol=mix(grassBase,grassTip,smoothstep(.0,.92,vTint.y));
      vec3 deepCol=mix(kelpBase,kelpTip,vTint.y);
      base=mix(shallowCol,deepCol,deep)*(.82+.32*fract(vTint.x));
      float midrib=1.-smoothstep(.0,.16,abs(vCard.x-.5));
      base*=.88+.24*midrib;
      thin=mix(.85,.60,deep); sheen=mix(.22,.10,deep); open=mix(.88,.75,deep);
   }
   else if(kind==11){
      // A fish, side on: a silver belly under a dark back, a black eye and
      // a forked tail.
      vec2 c=vCard;
      if(c.x>1.){
         float u=(c.x-2.)*.5+.5;
         if(abs(c.y)>.30+.70*u || (u>.65 && abs(c.y)<.9*(u-.65))) discard;
         base=vec3(.06,.09,.12);
      } else {
         if(c.x*c.x+c.y*c.y*(c.x>0. ? 1. : 1.15)>1.) discard;
         base=mix(vec3(.62,.66,.68),vec3(.04,.09,.15),smoothstep(-.25,.55,c.y))*(.85+.3*fract(vTint.x*5.));
         if(distance(c,vec2(.62,.14))<.09) base=vec3(.01);
      }
      sheen=.9; open=.9;
   }
#endif
#if NY_PASS==0 || NY_PASS==4
   else if(kind==2){
      // A painted leaf clump, after stylised tree cards: many small pointed
      // leaves on a 10x10 grid, each turned outward from the clump centre
      // with a little jitter, the topmost (highest hash) winning. Leaves
      // near the rim poke past it, so the outline is a ragged run of tips.
      // Colour comes from the crown gradient (fract(w)), interpolated
      // across the card; a leaf only adds a soft dark rim and a faint rib.
      vec2 c=vCard; float hit=-1.,edge=0.,rib=0.,tone=0.,best=-1.,side=.5;
      int fall=int(vTint.x*.25);
      float sx=vTint.x-4.*float(fall);
      bool birchLeaf=sx>=1. && sx<2.,umbrellaLeaf=sx>=2.;
      float rr=dot(c,c);
      if(rr>1.30) discard;
      float rnd=vTint.y*37.3;
      // 14 x 14: small, distinct leaves (was 10 x 10).
      const float GRID=14.;
      vec2 g=(c*.5+.5)*GRID,gi=floor(g);
      for(int dy=-1;dy<=1;dy++) for(int dx=-1;dx<=1;dx++){
         vec2 id=gi+vec2(dx,dy);
         float hl=hash(id*1.31+rnd);
         vec2 ctr=id+.5+(hash2(id*1.7+rnd)-.5)*.5;
         vec2 fromC=(ctr/GRID)*2.-1.;
         float fr=length(fromC);
         // The clump is round-ish: no leaf roots outside its lobed rim.
         float rim=.80+.12*sin(atan(fromC.y,fromC.x)*3.+rnd)+.06*sin(atan(fromC.y,fromC.x)*5.+rnd*1.7);
         // About a quarter of the cells stay empty: open, airy sprays.
         if(fr>rim || hl<.24 || hl<best) continue;
         float a=atan(fromC.y,fromC.x)+(hl-.5)*1.3;
         if(fr<.12) a=hl*6.2831853;
         vec2 dir=vec2(cos(a),sin(a));
         float L=(birchLeaf ? 1.25 : umbrellaLeaf ? 1.55 : 1.40)*(.80+.45*fract(hl*13.1))*(.75+.35*fr);
         vec2 q=g-ctr+dir*L*.18;
         float u=dot(q,dir)/L,v=dot(q,vec2(-dir.y,dir.x));
         if(u<0. || u>1.) continue;
         // A pointed blade: widest a third of the way up, drawn out to a
         // sharp tip, and bent a little to one side along its length.
         float bendV=v-(hl-.5)*.35*L*u*u;
         // Ovate: a rounded base, widest a third up, a clean pointed tip.
         float w=L*(birchLeaf ? .26 : umbrellaLeaf ? .18 : .28)*pow(max(sin(3.1416*pow(u,.62)),0.),1.10)*(1.-.25*u);
         float d=abs(bendV)/max(w,1e-4);
         if(d<1.){
            hit=1.-d; tone=fract(hl*7.3); best=hl;
            float px=fwidth(d);
            edge=smoothstep(.70,1.,d)*(1.-smoothstep(.20,.55,px));
            rib=(1.-smoothstep(.04,.10,d))*smoothstep(.05,.80,u)*(1.-smoothstep(.15,.50,px));
            // Painted fold: one half of the blade catches more light.
            side=bendV>0. ? 1. : 0.;
         }
      }
      // The clump's body is one painted mass; leaves only shape its rim.
      if(hit<0.){
         float th=atan(c.y,c.x);
         float body=.34+.08*sin(th*3.+rnd)+.05*sin(th*5.+rnd*1.7);
         if(sqrt(rr)>body) discard;
         hit=.55; edge=0.; rib=0.; tone=.5;
      }
      float ramp=max(vTint.w-float(kind),0.)/.97,seed=fract(vTint.x);
      // Three painted stops: blue-teal shade, saturated mid green, sunlit
      // yellow-green. Seeds shift a crown a little warmer or cooler.
      vec3 shadeC=vec3(.026,.072,.092),midC=vec3(.058,.185,.060),sunC=vec3(.300,.480,.065);
      if(birchLeaf){ midC=vec3(.090,.215,.045); sunC=vec3(.360,.500,.070); }
      if(umbrellaLeaf){ shadeC=vec3(.024,.060,.080); midC=vec3(.045,.150,.060); sunC=vec3(.200,.360,.080); }
      float r=clamp(ramp+.06*(tone-.5)+.08*(seed-.5),0.,1.);
      base=crownPaint(r,shadeC,midC,sunC);
      base*=1.+(seed-.5)*vec3(.10,-.02,-.12);
      if(fall>=8){
         // A dried shrub: tan and straw, darker in its core.
         base=crownPaint(r,vec3(.055,.042,.026),vec3(.180,.125,.060),vec3(.400,.300,.140))*(1.+(tone-.5)*vec3(.10,.06,0.));
         autumnK=.6;
      } else if((fall&3)!=0){
         // Autumn: the crown's own ramp in its turned hue. Half-turned trees
         // keep green in the shaded core and colour the sunlit tips; single
         // leaves stray a step warmer or cooler.
         vec3 aS,aM,aU; autumnStops(fall&3,aS,aM,aU);
         vec3 turned=crownPaint(r,aS,aM,aU)*(1.+(tone-.5)*vec3(.16,-.10,-.20));
         autumnK=fall>=4 ? smoothstep(.40,.78,r+.30*(tone-.5)) : .94+.06*tone;
         base=mix(base,turned,autumnK);
      }
      // A darker rim separates overlapping leaves, as the painted masks do.
      base*=(1.-.22*edge)*(1.-.16*rib)*(.92+.14*side)*(.95+.05*hit);
      // Baked crown occlusion only without probe GI.
      if(!giReady()) base*=.62+.38*open;
      thin=.48; sheen=.12;
   }
#endif
   if(kind!=0 && kind!=7 && dot(n,view)<-.2) n=-n;
   // Wood sits in its own crown's shade too; lit trunks under a canopy
   // read as glowing pipes.
   if(_bHoist){ light*=vBlade.x; }
#if NY_PASS!=8
   else if(day>0. && (kind<2 || kind==4 || kind==7 || (kind>=13 && kind<=17)) && dist<170.) { float sh=shade(vPos,sun); light*=mix(kind==4 && !giReady() ? .50+.50*sh : sh,1.,smoothstep(110.,170.,dist)); }
#endif
#if NY_PASS!=4 && NY_PASS!=8
   if(dist<70. && (kind<2 || kind==5 || kind==7 || (kind>=13 && kind<=17))){
      // Cast shadows take the same strength as the painted tree shade, so
      // the sky rocks' shadows read as shade and not as dark blots, and
      // the sky fill still lights what lies in them.
      float sv=mix(1.,sunVisibility(n,sun,kind==1 || (kind==0 && dist>25.)),.70);
      light*=mix(sv,1.,smoothstep(50.,70.,dist));
   }
#endif
   if(_bHoist){ base*=vBlade.y; }
#if NY_PASS==0 || NY_PASS==2 || NY_PASS==3
   else if(kind<2 && dist<70.) base*=mix(rockShade(vPos.xz),1.,smoothstep(45.,70.,dist));
#endif
   float facing=dot(n,sun);
   // Leaves wrap the light further round and glow warm with the sun
   // behind them; the crowns read soft instead of hard-edged.
#if NY_PASS==2 || NY_PASS==3 || NY_PASS==5 || NY_PASS==6 || NY_PASS==8 || NY_PASS==9
   bool leaf=false;
#else
   bool leaf=kind==2 || kind==6 || kind==8 || kind==12;
#endif
   float wrap=leaf ? .40 : .18;
   float direct=max(0.,(facing+wrap)/(1.+wrap));
   // Painted crowns: leaf light falls in soft steps, as the water does,
   // warm where the sun strikes and cooler in the turned-away leaves.
   vec3 tone=vec3(1);
#if NY_PASS==0 || NY_PASS==4
   if(kind==4){
      // Painted wood: soft light steps, warm in the sun, cool in the shade.
      // Broadleaf stems keep a smooth fall-off: the steps cut hard bright
      // diagonals across the buttresses of the root flare.
      direct=mix(direct,bands(direct,3.),vTint.x<.05 ? .12 : .45);
      // Painted cool shade, kept faint under probe GI, whose sky light is
      // already blue; both together turned the bark grey.
      tone=mix(giReady() ? vec3(.96,.97,1.02) : vec3(.82,.90,1.12),vec3(1.06,1.,.90),direct);
      if(giReady()) base*=1.18;
   }
   if(leaf){
      direct=mix(direct,bands(direct,3.),.70);
      // Shade leans blue, light leans warm: the anime-crown palette.
      tone=mix(vec3(.78,.92,1.22),vec3(1.08,1.02,.86),direct);
   }
#endif
   float back=max(0.,dot(-view,sun));
   float through=leaf ? thin*(pow(back,3.)*1.9+.42*max(0.,-facing)+.10)
                      : thin*pow(back,4.)*1.3+thin*.22*max(0.,-facing);
   vec3 glow=leaf ? mix(vec3(.66,.94,.40),vec3(1.10,.60,.18),autumnK) : vec3(1.05,1.02,.50);
   // Stone takes a greyer sky and a warm bounce off the sand and grass
   // on its flanks, so the shaded side is not navy.
   // Directional sky light: faces turned to the sun's horizon take its warm
   // glow, faces turned away the cooler opposite sky, upward faces the
   // zenith. This is the island's large-scale GI from the sky dome.
   vec3 sky=heaven;
   {
      vec2 sxz=normalize(sky_.xz+vec2(1e-4)),nxz=n.xz+vec2(1e-4);
      vec3 horizon=mix(away,toSun,.5+.5*dot(normalize(nxz),sxz)*min(1.,length(nxz)*2.));
      sky=mix(horizon,heaven,smoothstep(-.35,.95,n.y));
   }
   // Light bounced off the sunlit meadow: green, strongest on faces that
   // look down at it (leaf undersides, trunks, the lower sides of blades).
   vec3 bounce=vec3(.10,.13,.04)*.25+vec3(.050,.085,.022)*.60*max(sky_.y,0.)*(1.-storm);
   if(kind==7){
      sky=mix(sky,vec3(dot(sky,vec3(.30,.50,.20)))*vec3(1.06,1.,.90),.55);
      bounce=vec3(.16,.13,.07)*.55;
   }
   // Wood takes a restrained neutral sky fill and warm ground bounce. Keep
   // the mesh's own occlusion: an openness floor bleached branch undersides
   // and the broad faces of pale bark even where the crown should shade them.
   if(kind==4 || kind==13){
      sky=mix(sky,vec3(dot(sky,vec3(.30,.50,.20)))*vec3(1.08,1.,.88),.50);
      bounce=vec3(.15,.13,.07)*.30;
   }
   float skyVis=kind==0 ? vTint.y : 1.;
   vec3 ambient=sky*open*skyVis*(.62+.38*n.y)+bounce*light*open*(1.-.5*n.y);
   float lit_=mix(.55,1.,open);
   // Probe GI: real sky light, occlusion and bounce from the crowns and the
   // ground replace the painted fill, baked occlusion and fake bounce.
   // Foliage also takes the sun through the crowns rather than a baked mask.
   float giReach=GI_SPACE*float(GI_N)*.5-4.;
   if(giReady() && kind!=5 && kind!=9 && distance(vPos.xz,EYE.xz)<giReach){
      float giW; vec3 gi; vec3 giBack=vec3(0); bool haveBack=false;
      float giLift=0.;
      if(kind==1){
         gi=vGrassGI.xyz; giW=vGrassGI.w;
      } else {
         if(kind!=0) giLift=vPos.y-shape(vPos.xz,3u);
#if NY_PASS==0 || NY_PASS==4
         if(leaf && dist<35.){
            giIrradianceDual(vPos,giLift,n,gi,giBack,giW);
            haveBack=true;
         } else {
            gi=giIrradiance(vPos,giLift,n,giW);
         }
#else
         gi=giIrradiance(vPos,giLift,n,giW);
#endif
      }
      float fade=giW*(1.-smoothstep(giReach-14.,giReach,distance(vPos.xz,EYE.xz)));
      // Grass keeps its blade-base occlusion: it is below the probe scale.
      ambient=mix(ambient,gi*(kind==1 ? open : 1.),fade);
#if NY_PASS==0 || NY_PASS==4
      bool tree=leaf || kind==4 || kind==13;
      // Bark under a canopy: the grass bounce stays, but at half its green
      // so shaded trunks keep their brown instead of turning olive.
      if(kind==4){ float l=dot(ambient,vec3(.30,.55,.15)); ambient=mix(ambient,vec3(l)*vec3(1.04,.99,.94),.5); }
      if(haveBack && fade>0.){
         // Thin leaves also pass the bounce arriving at their back faces.
         ambient=mix(ambient,mix(ambient,giBack,.45*thin),fade);
      }
      if(tree){
         // Broadleaf cards (kind 2) bring their transmittance from the vertex.
         float through_=kind==2 || kind==8 ? open : leaf ? giSunThrough(vPos+n*.15,sun) : 1.;
         lit_=mix(lit_,through_,fade);
         through*=mix(1.,through_,fade);
      }
#endif
   }
   float exposed=clamp(skyVis,0.,1.)*smoothstep(SEA,SEA+.16,vPos.y);
   float blanket=settledSnow(SNOW_COVER,vPos.xz,n.y,exposed);
   float wetGround=WEATHER_BITS>=8388608. ? 0. : rainAmount(STORM)*exposed*(1.-blanket);
   vec3 surface=mix(base*tone*(1.-.33*wetGround),vec3(.76,.83,.92),blanket);
   vec3 radiance=surface*(light*(direct*lit_+through*glow)+ambient);
   radiance+=surface*vec3(.70,.80,1.)*lightning(TIME,STORM).x*exposed*(.8+.8*n.y);
   if(kind==0 && wetGround>.0 && n.y>.90){
      float pools=smoothstep(.15,.80,sin(vPos.x*.83+sin(vPos.z*.61))*sin(vPos.z*.71));
      float fresnel=pow(1.-clamp(dot(view,n),0.,1.),4.);
      radiance+=wetGround*pools*smoothstep(.90,.99,n.y)*(.05+.55*fresnel)*ambient;
   }
   if(sheen>0.){
      vec3 mid=normalize(sun+view);
      radiance+=light*sheen*.045*pow(max(0.,dot(n,mid)),22.);
   }
   float eyeDepth=SEA-EYE.y,receiverDepth=SEA-vPos.y,wetPath=0.;
   // Maximum swell plus the transition band is under 16 cm. Fully dry
   // rays avoid the extra wave samples throughout the land/foliage passes.
   if(min(EYE.y,vPos.y)<SEA+.16){
      eyeDepth=waterDepth(EYE); receiverDepth=waterDepth(vPos);
      wetPath=waterLength(eyeDepth,receiverDepth,dist);
   }
   // Caustics belong to submerged surfaces, including when seen from dry
   // land. Gentle moving light replaces the old camera-triggered 150% boost.
   // Fractional mode flags the depth composite. Do not apply the
   // underwater segment twice to opaque surfaces in the main view.
   bool resolved=fract(pc.field[1].y)>.2;
   if(!resolved && receiverDepth>-.06){
      // Follow the sun down from the ripple that focused it.
      vec3 bent=-refract(-sun,vec3(0.,1.,0.),.7502);
      vec2 lane=bent.xz/max(bent.y,.35)*max(receiverDepth,0.);
      float pattern=causticNet((vPos.xz+lane)*.5,TIME)*(1.-smoothstep(30.,75.,dist));
      radiance*=1.+pattern*.95*lit_*day*(1.-storm)*exp(-max(receiverDepth,0.)*.14)
         *smoothstep(-.06,.16,receiverDepth)*max(n.y,0.);
   }
   // Aerial perspective: haze thins with height (40 m scale), so valleys
   // and the far shore soften while hill and mountain tops stay crisp; it
   // warms toward the sun where the air scatters it forward.
   float run=max(0.,dist-wetPath-25.);
   float column=airColumn(EYE.y,vPos.y);
   float air=1.-exp(-run*(mix(.00012,.00043,storm)+mix(.00056,.0038,storm)*column));
   // The terrain's rings end near 6 km: everything is in the haze by then.
   // Even high ridges have intervening air. Separate consecutive
   // silhouettes before the last ring disappears into the sky.
   air=max(air,.46*smoothstep(420.,3100.,dist)+.54*smoothstep(3100.,5800.,dist));
   if(air>1e-5){
      vec3 haze=skyRadiance(normalize(vec3(-view.x,.03,-view.z)),sky_,STORM);
      float forward=pow(max(0.,dot(-view,sun)),6.)*day*(1.-storm);
      haze*=1.+forward*vec3(.30,.18,.04);
      radiance=mix(radiance,haze,air);
   }
   float mediumDepth=waterScatterDepth(eyeDepth,receiverDepth,wetPath);
   // Looking out through the surface: the interface applies the submerged
   // segment once to the complete above-water scene, including the sky.
   float interfaceOwns=smoothstep(-.08,.08,eyeDepth)*(1.-smoothstep(-.06,.06,receiverDepth));
   if(!resolved) radiance=mix(waterVolume(-view,sky_,day,storm,mediumDepth,TIME),radiance,waterTransmittance(wetPath*(1.-interfaceOwns),storm));
   // At altitude the square edge of the underwater bed was visible
   // through the Fresnel surface. Fade the complete receiver, including
   // its in-water scattering, to the actual sky ray before the last ring.
   float rim=smoothstep(300.,1400.,EYE.y-SEA)*smoothstep(3200.,5750.,length(vPos.xz-EYE.xz));
   if(rim>0.) radiance=mix(radiance,skyRadiance(-view,sky_,STORM),rim);
   outColor=vec4(displayEncode(radiance,gl_FragCoord.xy),1.);
#endif
}
#endif
