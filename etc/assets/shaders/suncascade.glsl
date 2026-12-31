// Sun cascades shared by lit.frag (Vulkan) and compat.frag (OpenGL).
// Needs sunfilter.glsl. The backend defines cascadeVisibility after this
// file; light matrices use Vulkan clip space (z 0..1, rows flipped in y).
float cascadeVisibility(int cascade,vec3 world,vec3 plane,vec3 L);

// Short rays toward the sun recover contacts smaller than an atlas texel.
// Project each point separately (perspective W is the prepass distance).
// The backend supplies the depth fetch and framebuffer row convention.
float rayDepth(int depth,vec2 uv,ivec2 extent);
float traceSunContact(mat4 vp,vec3 world,vec3 N,vec3 L,float unit,int steps,
                      int depth,ivec2 extent,float rowSign){
  vec4 origin=vp*vec4(world,1.0);
  float facing=dot(N,L);
  if(facing<=0.03 || origin.w<=0.0 || origin.w>unit*24.0 ||
     dot(transpose(vp)[3].xyz,transpose(vp)[3].xyz)<1e-8) return 1.0;
  // Offset by a pixel and the error of the packed 16-bit view distance.
  float pixel=2.0*origin.w/max(length(transpose(vp)[1].xyz)*float(extent.y),1.0);
  float bias=max(0.002*unit,0.8*pixel+0.00002*(1.0+origin.w)*(1.0+origin.w));
  float reach=0.32*unit;
  if(bias>0.16*reach) return 1.0;
  origin+=vp*vec4(N*bias,0.0);
  vec4 delta=vp*vec4(L*reach,0.0);
  for(int i=1;i<=16;i++){
    if(i>steps) break;
    // Spend more samples at the foot of the caster, while keeping the
    // last interval inside the thickness test even at the 8-step preset.
    float t=float(i)/float(steps);
    t*=0.66+0.34*t;
    vec4 p=origin+delta*t;
    if(p.w<=0.0) break;
    vec2 uv=0.5+vec2(0.5,0.5*rowSign)*p.xy/p.w;
    if(any(lessThanEqual(uv,vec2(0))) || any(greaterThanEqual(uv,vec2(1)))) break;
    float z=rayDepth(depth,uv,extent);
    float gap=p.w-z;
    // Reject unrelated foreground silhouettes. Fade before the screen
    // boundary and the end of the ray, where coverage becomes incomplete.
    if(z>0.0 && gap>bias && gap<bias+0.055*unit){
      vec2 edge=min(uv,1.0-uv)*vec2(extent);
      float support=smoothstep(0.0,6.0,min(edge.x,edge.y))*
                    (1.0-smoothstep(0.55,1.0,t))*(1.0-smoothstep(14.0,24.0,origin.w/unit));
      float thickness=smoothstep(0.0,0.006*unit,gap-bias)*
                      (1.0-smoothstep(0.038*unit,0.055*unit,gap-bias));
      return 1.0-0.8*support*thickness;
    }
  }
  return 1.0;
}

// Receiver plane from screen derivatives, turned toward the light.
vec3 sunPlane(vec3 world,vec3 geomNormal,vec3 L){
  vec3 plane=cross(dFdx(world),dFdy(world));
  plane=dot(plane,plane)>1e-14?normalize(plane):geomNormal;
  if(dot(plane,L)<0.0) plane=-plane;
  return plane;
}

// Light-space position, tile pixel center, depth texel and bias for one
// tile of size sz. False outside the tile.
bool sunTileSetup(mat4 lightVP,vec2 sz,vec3 world,vec3 plane,vec3 L,
                  out vec3 q,out vec2 center,out float texelDepth,out float bias){
  mat3 rows=transpose(mat3(lightVP));
  float depthScale=length(rows[2]), row0Length=length(rows[0]), row1Length=length(rows[1]);
  // Normal offset: look the receiver up a texel or two off its surface,
  // more as the light grazes it. A depth bias alone left acne bands on
  // curved receivers (the bowl) and dotted lines along slab faces.
  float texelWorld=2.0/max(min(row0Length*sz.x,row1Length*sz.y),1e-6);
  float facing=clamp(dot(plane,L),0.0,1.0);
  // Keep the lift small where the light is steep: a larger one lifted
  // receivers off the floor under leaning slabs and lit their contact.
  // The plane gradient already follows the receiver across the kernel.
  // Reserve the large offset for grazing surfaces. Lifting a sun-facing
  // floor a whole mid-cascade texel breaks contact under small props.
  world+=plane*texelWorld*(0.14+1.25*(1.0-facing*facing));
  q=(lightVP*vec4(world,1.0)).xyz;
  vec2 uv=q.xy*vec2(0.5,-0.5)+0.5;
  center=uv*sz;
  texelDepth=texelWorld*depthScale;
  // Bias must follow the light projection. A constant depth epsilon
  // can represent metres on a large outdoor map.
  bias=max(0.000002,min(0.34/min(sz.x,sz.y),texelDepth*(0.12+0.27*(1.0-facing))));
  return !(any(lessThanEqual(uv,vec2(0.0)))||any(greaterThanEqual(uv,vec2(1.0)))||q.z<0.0||q.z>1.0);
}

// Percentage-closer filter of one tile (sunfilter.glsl).
float sunTileFilter(int id,int row,vec2 sz,mat4 lightVP,vec3 plane,vec3 L,
                    vec2 center,float depth,float diameter){
  mat3 rows=transpose(mat3(lightVP));
  float depthScale=length(rows[2]), row0Length=length(rows[0]), row1Length=length(rows[1]);
  vec3 n=mat3(lightVP)*plane;
  // The cascades share the far depth range, but a near texel
  // covers much less ground. Scale the offset in light-space units
  // so the feet stay connected to their shadows. A cascade crop
  // scales x and y apart (square texels on a wide tile).
  vec2 slope=n.xy*vec2(1.0,-1.0)*(2.0*depthScale
    /max(dot(plane,L),0.004))/vec2(row0Length*row0Length,row1Length*row1Length);
  float spread=tan(radians(0.5*diameter))*0.5*row0Length*sz.x/max(depthScale,1e-6);
  // At grazing incidence a single depth texel can span metres of
  // floor. Preserve its true uphill gradient and fade the unresolved
  // sliver below the angular width of the source.
  float visibility=filteredSun(id,row,sz,center,depth,slope/sz,spread);
  return mix(1.0,visibility,smoothstep(.004,.035,dot(plane,L)));
}

// Pick and blend the cascade for camera depth `depth`. splits holds the
// two split depths and their blend half widths, `reach` the depth where the
// far tile ends (0: never). -1 when no tile covers it.
float sunCascades(vec3 world,vec3 geomNormal,vec3 L,float depth,vec4 splits,float reach){
  int cascade=depth<splits.x?0:depth<splits.y?1:2;
  int neighbor=-1; float blend=0.0;
  if(abs(depth-splits.x)<splits.z){cascade=0;neighbor=1;blend=smoothstep(splits.x-splits.z,splits.x+splits.z,depth);}
  else if(abs(depth-splits.y)<splits.w){cascade=1;neighbor=2;blend=smoothstep(splits.y-splits.w,splits.y+splits.w,depth);}
  // Derivatives must be taken before adjacent pixels can choose different
  // tiles. Keep one filter call site, including the out-of-tile fallback.
  vec3 plane=sunPlane(world,geomNormal,L);
  float primary=-1.0;
  for(int c=cascade;c<3;c++){
    float v=cascadeVisibility(c,world,plane,L);
    if(c==cascade && neighbor>=0){primary=v;continue;}
    if(primary>=0.0) return v>=0.0 ? mix(primary,v,blend) : primary;
    // Shadows thin out before the far tile ends instead of stopping on a line.
    if(v>=0.0) return reach>0.0 ? mix(v,1.0,smoothstep(0.72*reach,0.97*reach,depth)) : v;
  }
  return primary;
}
// The soft rim of a shadow, a touch warmer than its core: red light carries
// further into the half shade than blue. No change in full light or shade.
vec3 sunRim(float v){ return vec3(pow(v,0.86),v,pow(v,1.16)); }
