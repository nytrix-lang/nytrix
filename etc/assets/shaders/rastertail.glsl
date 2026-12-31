#undef main
#undef texture
#undef dFdx
#undef dFdy
#undef discard
#undef gl_FragCoord
#undef gl_FrontFacing

vec3 rasterVec3(uint word) {
    return uintBitsToFloat(uvec3(rasterVertex[word],rasterVertex[word+1],rasterVertex[word+2]));
}
float rasterCross(vec2 a,vec2 b) { return a.x*b.y-a.y*b.x; }
vec3 rasterWeights(vec2 a,vec2 b,vec2 c,vec2 p,vec3 inverseW) {
    float area=rasterCross(b-a,c-a);
    vec3 screen=vec3(rasterCross(b-p,c-p),rasterCross(c-p,a-p),rasterCross(a-p,b-p))/area;
    vec3 perspective=screen*inverseW;
    return perspective/(perspective.x+perspective.y+perspective.z);
}
vec3 rasterInterpolate(vec3 a,vec3 b,vec3 c,vec3 weights) {
    return a+(b-a)*weights.y+(c-a)*weights.z;
}
vec4 rasterInterpolate(vec4 a,vec4 b,vec4 c,vec3 weights) {
    return a+(b-a)*weights.y+(c-a)*weights.z;
}

void main() {
    uint id=gl_GlobalInvocationID.x, width=rasterHeader.x, height=rasterHeader.y;
    uint n=width*height;
    if(id>=n || rasterData[2*n+id]==0xffffffffu) return;
    uint owner=0xfffffffeu-rasterData[2*n+id], base=owner*48u;
    RasterTriangle tri=rasterTri[owner];
    vec4 world[3], clip[3];
    vec3 normal[3]; vec4 color[3]; vec2 uv[3], uv2[3];
    vec2 screen[3];
    bool identity=(pc.isMask&2)!=0;
    mat3 normalMat=identity ? mat3(1) : transpose(inverse(mat3(pc.model)));
    for(uint i=0u;i<3u;++i){
        uint word=base+i*16u;
        world[i]=pc.model*vec4(rasterVec3(word),1);
        clip[i]=pc.vp*world[i];
        normal[i]=normalMat*rasterVec3(word+6u);
        color[i]=unpackUnorm4x8(rasterVertex[word+5u]);
        uv[i]=uintBitsToFloat(uvec2(rasterVertex[word+3u],rasterVertex[word+4u]));
        uv2[i]=uintBitsToFloat(uvec2(rasterVertex[word+13u],rasterVertex[word+14u]));
        vec2 halfExtent=vec2(width,height)*0.5;
        screen[i]=fma(clip[i].xy/clip[i].w,vec2(halfExtent.x,-halfExtent.y),halfExtent);
    }
    vec2 a=screen[0], b=screen[1], c=screen[2];
    vec3 iw=1.0/vec3(clip[0].w,clip[1].w,clip[2].w);
    vec2 p=vec2(id%width,id/width)+0.5;
    float area=rasterCross(b-a,c-a);
    // Classification excludes degenerate triangles in the snapped grid;
    // guard the unsnapped interpolation too.
    if(abs(area)<1e-12) return;
    // Window depth is affine in screen coordinates. Solve for dz/dx, dz/dy
    // on the same triangle used to reconstruct the material inputs.
    vec2 dz=vec2(clip[1].z,clip[2].z)*iw.yz-clip[0].z*iw.x;
    rasterDepthSlope=(dz.x*vec2(c.y-a.y,a.x-c.x)+dz.y*vec2(a.y-b.y,b.x-a.x))/area;
    vec3 weights=rasterWeights(a,b,c,p,iw);
    vWorldPos=rasterInterpolate(world[0].xyz,world[1].xyz,world[2].xyz,weights);
    vNormal=rasterInterpolate(normal[0],normal[1],normal[2],weights);
    vColor=rasterInterpolate(color[0],color[1],color[2],weights);
    vUV=uv[0]+(uv[1]-uv[0])*weights.y+(uv[2]-uv[0])*weights.z;
    vUV2=uv2[0]+(uv2[1]-uv2[0])*weights.y+(uv2[2]-uv2[0])*weights.z;
    vTangent=vec4(0); vTexIndex=rasterVertex[base+15u];
    rasterFrontFacing=area<0.0;
    rasterFragCoord=vec4(p,uintBitsToFloat(rasterData[n+id]),1.0/dot(weights,vec3(clip[0].w,clip[1].w,clip[2].w)));
    vec2 left=vec2(float((id%width)&~1u)+0.5,p.y);
    vec2 top=vec2(p.x,float((id/width)&~1u)+0.5);
    vec3 wl=rasterWeights(a,b,c,left,iw), wr=rasterWeights(a,b,c,left+vec2(1,0),iw);
    vec3 wt=rasterWeights(a,b,c,top,iw), wb=rasterWeights(a,b,c,top+vec2(0,1),iw);
    rasterWorldDx=rasterInterpolate(world[0].xyz,world[1].xyz,world[2].xyz,wr)-rasterInterpolate(world[0].xyz,world[1].xyz,world[2].xyz,wl);
    rasterWorldDy=rasterInterpolate(world[0].xyz,world[1].xyz,world[2].xyz,wb)-rasterInterpolate(world[0].xyz,world[1].xyz,world[2].xyz,wt);
    vec3 nl=rasterInterpolate(normal[0],normal[1],normal[2],wl), nr=rasterInterpolate(normal[0],normal[1],normal[2],wr);
    vec3 nt=rasterInterpolate(normal[0],normal[1],normal[2],wt), nb=rasterInterpolate(normal[0],normal[1],normal[2],wb);
    rasterNormalDx=(dot(nl,nl)>1e-10 && dot(nr,nr)>1e-10) ? normalize(nr)-normalize(nl) : vec3(0);
    rasterNormalDy=(dot(nt,nt)>1e-10 && dot(nb,nb)>1e-10) ? normalize(nb)-normalize(nt) : vec3(0);
    if(!rasterFrontFacing && (pc.normalTexIndex&0x20000u)==0u){rasterNormalDx=-rasterNormalDx;rasterNormalDy=-rasterNormalDy;}
    rasterDiscard=false;
    rasterShadeMaterial();
    // The host excludes any draw that can discard before depth ownership.
    if(!rasterDiscard){
        if(rasterHeader.z!=0u) outColor=outColor.bgra;
        rasterData[3*n+id]=packUnorm4x8(outColor);
    }
}
