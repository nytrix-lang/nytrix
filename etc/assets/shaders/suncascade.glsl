// Sun cascades shared by lit.frag (Vulkan) and compat.frag (OpenGL).
// Needs sunfilter.glsl. The backend defines cascadeVisibility after this
// file; light matrices use Vulkan clip space (z 0..1, rows flipped in y).
float cascadeVisibility(int cascade,vec3 world,vec3 geomNormal,vec3 L);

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
  world+=plane*texelWorld*(0.35+1.1*sqrt(1.0-facing*facing));
  q=(lightVP*vec4(world,1.0)).xyz;
  vec2 uv=q.xy*vec2(0.5,-0.5)+0.5;
  center=uv*sz;
  texelDepth=texelWorld*depthScale;
  // Bias must follow the light projection. A constant depth epsilon
  // can represent metres on a large outdoor map.
  bias=max(0.000002,min(0.34/min(sz.x,sz.y),texelDepth*(0.21+0.18*(1.0-facing))));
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
    /max(dot(plane,L),0.12))/vec2(row0Length*row0Length,row1Length*row1Length);
  float spread=tan(radians(0.5*diameter))*0.5*row0Length*sz.x/max(depthScale,1e-6);
  return filteredSun(id,row,sz,center,depth,slope/sz,spread);
}

// Pick and blend the cascade for camera depth `depth`. splits holds the
// two split depths and their blend half widths. -1 when no tile covers it.
float sunCascades(vec3 world,vec3 geomNormal,vec3 L,float depth,vec4 splits){
  int cascade=depth<splits.x?0:depth<splits.y?1:2;
  int neighbor=-1; float blend=0.0;
  if(abs(depth-splits.x)<splits.z){cascade=0;neighbor=1;blend=smoothstep(splits.x-splits.z,splits.x+splits.z,depth);}
  else if(abs(depth-splits.y)<splits.w){cascade=1;neighbor=2;blend=smoothstep(splits.y-splits.w,splits.y+splits.w,depth);}
  float a=cascadeVisibility(cascade,world,geomNormal,L);
  if(neighbor>=0){
    float b=cascadeVisibility(neighbor,world,geomNormal,L);
    if(a>=0.0&&b>=0.0) return mix(a,b,blend);
    if(b>=0.0) return b;
  }
  if(a>=0.0) return a;
  for(int c=cascade+1;c<3;c++){
    a=cascadeVisibility(c,world,geomNormal,L);
    if(a>=0.0) return a;
  }
  return -1.0;
}
