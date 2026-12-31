;; High-precision Vulkan fragment shader. No transform matrix is used by
;; Sets' vertex shader, so the double-double parameters fit in the minimum
;; 128-byte Vulkan push-constant range, including the original width ratio.
module core.os.render.viewer.graphics.sets.deep_shader(fragment,write_params)
use core

fn write_params(ptr pc,list v,list julia,f64 w,f64 h,int formula,int mode,int iterations,int palette,f64 ratio) int {
   memset(pc,0,128)
   store64_f64(pc,float(v[0]),0) store64_f64(pc,float(v.get(3,0.0)),8)
   store64_f64(pc,float(v[1]),16) store64_f64(pc,float(v.get(4,0.0)),24)
   store64_f64(pc,float(julia[0]),32) store64_f64(pc,float(julia.get(2,0.0)),40)
   store64_f64(pc,float(julia[1]),48) store64_f64(pc,float(julia.get(3,0.0)),56)
   store64_f64(pc,float(v[2]),64)
   store32_f32(pc,w,104) store32_f32(pc,h,108)
   store32(pc,formula*2+mode,112) store32(pc,iterations,116)
   store32(pc,palette,120) store32_f32(pc,ratio,124)
   128
}

def fragment="""#version 450
#extension GL_ARB_gpu_shader_fp64 : require
layout(location=0) out vec4 color;
layout(push_constant) uniform Params {
    layout(offset=0) dvec2 cx; layout(offset=16) dvec2 cy;
    layout(offset=32) dvec2 jr; layout(offset=48) dvec2 ji;
    layout(offset=64) double span;
    layout(offset=104) float width; layout(offset=108) float height;
    layout(offset=112) int mode; layout(offset=116) int iterations; layout(offset=120) int palette;
} pc;

// Each pair carries the unevaluated sum hi + lo. NoContraction decorations
// (GLSL precise) prevent algebraic reassociation or loss of the residual.
dvec2 sum(double a, double b) {
    precise double s=a+b;
    precise double v=s-a;
    precise double e=(a-(s-v))+(b-v);
    return dvec2(s,e);
}
dvec2 add(dvec2 a,dvec2 b) {
    precise dvec2 s=sum(a.x,b.x);
    precise double e=(s.y+a.y)+b.y;
    return sum(s.x,e);
}
dvec2 sub(dvec2 a,dvec2 b) { return add(a,-b); }
dvec2 product(double a,double b) {
    precise double p=a*b;
    precise double ca=134217729.0LF*a,cb=134217729.0LF*b;
    precise double ah=ca-(ca-a),bh=cb-(cb-b);
    precise double al=a-ah,bl=b-bh;
    precise double e=((ah*bh-p)+ah*bl+al*bh)+al*bl;
    return dvec2(p,e);
}
dvec2 mul(dvec2 a,dvec2 b) {
    precise dvec2 p=product(a.x,b.x);
    precise double e=((p.y+a.x*b.y)+a.y*b.x)+a.y*b.y;
    return sum(p.x,e);
}
dvec2 scale(dvec2 a,double b) { return mul(a,dvec2(b,0.0LF)); }
dvec2 magnitude(dvec2 a) { return a.x<0.0LF || (a.x==0.0LF && a.y<0.0LF) ? -a:a; }
bool below(dvec2 a,double b) { return a.x<b || (a.x==b && a.y<=0.0LF); }

void main() {
    precise dvec2 unit=product(pc.span,1.0LF/double(pc.height));
    precise dvec2 px=add(pc.cx,scale(unit,double(gl_FragCoord.x)-double(pc.width)*0.5LF));
    precise dvec2 py=add(pc.cy,scale(unit,double(gl_FragCoord.y)-double(pc.height)*0.5LF));
    bool julia=(pc.mode & 1)!=0;
    int formula=pc.mode >> 1;
    dvec2 cx=julia?pc.jr:px,cy=julia?pc.ji:py;
    dvec2 zr=julia?px:dvec2(0.0LF),zi=julia?py:dvec2(0.0LF);
    dvec2 r2=add(mul(zr,zr),mul(zi,zi));
    dvec2 check_r=zr,check_i=zi;
    int block=8,next=8,i=0;
    // At deep zoom the double-only cardioid shortcut could classify pixels
    // incorrectly. Iterate both words, including the periodicity check.
    for(;i<pc.iterations && below(r2,256.0LF);) {
        dvec2 a=formula==2?magnitude(zr):zr;
        dvec2 b=formula==2?magnitude(zi):(formula==3?-zi:zi);
        dvec2 aa=mul(a,a),bb=mul(b,b);
        if(formula==1) {
            zr=add(mul(a,sub(aa,scale(bb,3.0LF))),cx);
            zi=add(mul(b,sub(scale(aa,3.0LF),bb)),cy);
        } else {
            zr=add(sub(aa,bb),cx);
            zi=add(scale(mul(a,b),2.0LF),cy);
        }
        r2=add(mul(zr,zr),mul(zi,zi));
        i++;
        if(!below(r2,256.0LF)) break;
        if(all(equal(zr,check_r)) && all(equal(zi,check_i))){i=pc.iterations;break;}
        if(i==next){check_r=zr;check_i=zi;block*=2;next+=block;}
    }
    if(below(r2,256.0LF)){color=vec4(0.027,0.039,0.075,1.0);return;}
    float degree=formula==1?3.0:2.0;
    float n=max(0.0,float(i)+1.0-log(log(max(float(r2.x),4.0))*0.5)/log(degree));
    float t=log(1.0+n)*2.1;
    vec3 rgb=vec3(130,130,150)+vec3(120,120,105)*cos(t+vec3(2,.2,-.7));
    if(pc.palette==1) rgb=vec3(140,105,80)+vec3(115,100,75)*cos(t+vec3(0,.9,2));
    if(pc.palette==2) rgb=vec3(255.0*n/(n+64.0));
    if(pc.palette==3) rgb=vec3(95,145,175)+vec3(85,105,75)*cos(t+vec3(2,.6,-.5));
    color=vec4(clamp(rgb/255.0,0.0,1.0),1.0);
}
"""
