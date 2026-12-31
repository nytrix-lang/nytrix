#version 330
// Film titles and the folded-space interlude. Render offscreen in linear light.
uniform float time;
uniform int scene;
uniform vec2 size;
out vec4 frag;
mat2 turn(float a){float c=cos(a),s=sin(a);return mat2(c,s,-s,c);}
float hash(vec2 p){
    vec3 a=fract(p.xyx*vec3(.1031,.103,.0973));
    a+=dot(a,a.yzx+33.33);
    return fract((a.x+a.y)*a.z);
}
float noise(vec2 p){
    vec2 i=floor(p),u=fract(p);u*=u*(3.-2.*u);
    return mix(mix(hash(i),hash(i+vec2(1,0)),u.x),mix(hash(i+vec2(0,1)),hash(i+1.),u.x),u.y);
}
float clouds(vec2 p){
    float f=0.,w=.50;
    for(int i=0;i<5;i++){f+=w*noise(p);p=turn(.78)*p*2.12+3.17;w*=.49;}
    return f;
}
vec3 sky(vec2 p,float t){
    // Clean architectural obsidian-indigo canvas with a restrained silk aurora veil.
    vec2 q=turn(-.20)*p;
    float f1=clouds(q*vec2(1.05,1.85)+vec2(t*.018,-t*.008));
    float f2=clouds(q*vec2(1.9,3.1)+vec2(f1-.5,-t*.014));
    float h=q.y+.24*(f1-.5)+.05*sin(q.x*2.4+t*.22);
    float veil=exp(-3.8*abs(h))*(.38+.62*smoothstep(.25,.85,f2));
    vec3 indigo=vec3(.13,.045,.48),cyan=vec3(.028,.20,.52);
    vec3 tint=mix(indigo,cyan,smoothstep(-.55,.75,q.x+.12*sin(t*.45)));
    vec3 c=vec3(.0018,.0018,.0055)+tint*veil*.24;
    // Soft restrained halo behind the logo in scene 0.
    if(scene==0){
        float r2=dot(p*vec2(.92,1.15),p*vec2(.92,1.15));
        float pulse=.32+.22*smoothstep(.8,2.1,t);
        c+=vec3(.14,.055,.42)*exp(-r2*6.8)*pulse;
    }
    // Clean, sparse, razor-sharp pinpoint stars (zero cluttered noise).
    for(int i=1;i<=4;i++){
        float l=float(i);
        vec2 st=(p+vec2(.0035*t*l,.0006*t*l))*(155./(0.70+0.42*l));
        vec2 id=floor(st),fr=fract(st)-.5;
        float b=hash(id);
        fr-=vec2(hash(id+13.7)-.5,hash(id+41.3)-.5)*.54;
        float d=length(fr);
        float twinkle=.84+.16*sin(340.*b+t*(1.1+.25*l)+l*1.7);
        float sp=hash(id+73.1);
        vec3 starCol=sp<.40 ? vec3(.78,.87,1.) : (sp<.82 ? vec3(.97,.97,1.) : vec3(.86,.78,1.));
        float core=exp(-d*44.)+.18*exp(-d*14.);
        float bright=pow(b,64.);
        float spike=pow(b,92.)*(exp(-abs(fr.x)*52.-abs(fr.y)*9.)+exp(-abs(fr.y)*52.-abs(fr.x)*9.))*.75;
        c+=(bright*core+spike)*twinkle*starCol*1.25;
    }
    return c;
}
float box(vec3 p,vec3 r){
    vec3 d=abs(p)-r;
    return min(max(d.x,max(d.y,d.z)),0.)+length(max(d,0.));
}
float slashSlide, slashPull;
// Extrude logo.svg in coordinates centred on (50,50), 30 SVG units per unit.
// Composed as a unified white N first, then the raised violet slash/stick slices diagonally into place.
float slashDistance(vec3 p){
    p.xy-=vec2(1.,1.)*slashSlide;
    p.z-=.055+slashPull;
    return max(box(p,vec3(.454,1.,.165)),(abs(p.y-p.x)-.515)*.7071068);
}
float field(vec3 p){
    if(scene==0){
        vec3 q=p;
        q.x=abs(q.x)-.733333;
        float post=max(box(q,vec3(.256,.989,.17)),
                       (abs(q.y)+.5*q.x-.855)*.8944272);
        float diagonal=max(box(p,vec3(.46667,.989,.17)),
                           (abs(p.y+8./7.*p.x)-.45)*.658505);
        return min(min(post,diagonal),slashDistance(p))-.0085;
    }
    if(scene==3){
        float a=atan(p.y,p.x);
        vec2 q=vec2(length(p.xy)-1.12-.2*sin(a*3.+time),p.z-.42*cos(3.*a+time));
        q=turn(a*2.5+time*.65)*q;
        float width=.32+.09*sin(time+5.*a);
        float plate=box(vec3(q,0.),vec3(width,width,.5))-.035;
        return .36*(plate+.046*smoothstep(-.4,.4,cos(a*96.)));
    }
    // A mirrored, rotated lattice. Every iteration adds a smaller copy.
    float scale=1.;
    for(int i=0;i<4;i++){
        p=abs(p);
        if(p.x<p.y)p.xy=p.yx;
        if(p.x<p.z)p.xz=p.zx;
        if(p.y<p.z)p.yz=p.zy;
        p=p*2.41-vec3(1.62,.92,.44);
        p.xy=turn(.29+.27*sin(time*.45))*p.xy;
        p.yz=turn(.52+.3*cos(time*.36))*p.yz;
        scale*=2.41;
    }
    return (box(p,vec3(.87,.86,.84))-.11)/scale;
}
vec3 normal(vec3 p,float eps){
    vec2 e=vec2(eps,0.);
    return normalize(vec3(field(p+e.xyy)-field(p-e.xyy),field(p+e.yxy)-field(p-e.yxy),field(p+e.yyx)-field(p-e.yyx)));
}
vec3 light(vec3 p,vec3 v,float t){
    vec3 n=normal(p,scene==0?.002:.00035);
    vec3 r=reflect(v,n);
    float edge=pow(1.-clamp(dot(-v,n),0.,1.),3.);
    vec3 c=vec3(.02,.026,.065);
    float stripe=.54*r.x+.36*r.y+r.z*.26+.39*sin(t*1.52);
    c+=vec3(.68,.77,1.)*exp(-abs(stripe)*6.)*.56;
    c+=vec3(.75,.82,1.)*smoothstep(.2,.8,r.y)*1.6;
    c+=vec3(.36,.09,1.)*smoothstep(.45,.87,-r.x)*2.8;
    c+=vec3(.22,.7,1.)*smoothstep(.52,.96,r.x)*2.;
    c+=vec3(.32,.08,1.)*exp(-abs(r.y+.65)*12.)*1.7;
    c+=vec3(.94,.88,1.)*exp(-abs(stripe-.145)*115.)*2.;
    if(scene==0){
        if(slashDistance(p)<.0105){
            vec3 violet=mix(vec3(.44,.11,1.38),vec3(.14,.19,1.65),smoothstep(-1.,1.,p.y));
            // Precision specular lock flash when the slash ticks into the N, then softbox sweep.
            float lockFlash=exp(-pow((t-1.88)*4.8,2.))*.42;
            float sweep=dot(p.xy,vec2(.78,.32)) - mix(-1.7,1.7,smoothstep(1.85,4.2,t));
            float key=exp(-sweep*sweep*36.)+.30*exp(-(sweep+.32)*(sweep+.32)*16.);
            c=violet*(.30+.78*max(0.,n.z))+.18*c+(key+lockFlash)*vec3(.24,.18,.38);
        }else{
            float keyL=max(0.,dot(n,normalize(vec3(-.28,.34,1.))));
            float rimL=pow(1.-clamp(dot(-v,n),0.,1.),4.2);
            c=.22*c+vec3(1.56,1.64,2.08)*(.20+.84*keyL)+vec3(.52,.58,1.)*rimL*.28;
        }
    }else{
        float ao=clamp(field(p+n*.025)/.025,.035,1.);
        c=mix(.59*c,vec3(1.,.38,.092),smoothstep(.66,.95,p.y+.54*p.x)*.8)*ao*ao;
    }
    return c+edge*(scene==0?.85:.19)*vec3(.56,.44,1.);
}
void main(){
    vec2 uv=vec2(gl_FragCoord.x,size.y-gl_FragCoord.y)/size-.5;
    uv.x*=size.x/size.y;
    float t=time;
    vec3 col=sky(uv,t);
    if(scene!=2){
        // Precision ease-out with subtle mechanical tick settle for the N, then the slash slices in and locks.
        float u=clamp((t+.72)/2.35,0.,1.);
        float intro=1.-pow(1.-u,3.4);
        float s=clamp((t-.45)/1.42,0.,1.);
        float lock=1.-pow(1.-s,4.2);
        // Tiny damped micro-overshoot tick when the violet slash seats into the N.
        float tick=s>.82 ? sin((s-.82)*18.)*exp(-(s-.82)*12.)*.018 : 0.;
        slashSlide=scene==0?(1.55*(1.-lock)-tick):0.;
        slashPull=scene==0?(.48*(1.-lock)):0.;
        vec2 q=uv;
        float dist=scene==0?mix(6.45,5.38,intro)+.22*smoothstep(2.0,6.6,t):4.15+1.55*cos(t*.62);
        vec3 eye=vec3(0,0,dist),dir=normalize(vec3(q,-1.12));
        float a=scene==0?0.92*(1.-intro)+.042*sin(1.08*t):(scene==3?.61*sin(t*.71):t*.29);
        float b=scene==0?-.18*(1.-intro)-.024*cos(t):(scene==3?.46*cos(t*.71):t*.135);
        eye.yz=turn(b)*eye.yz;dir.yz=turn(b)*dir.yz;
        eye.xz=turn(a)*eye.xz;dir.xz=turn(a)*dir.xz;
        float d=max(.0,dist-2.7), glow=0.;
        for(int i=0;i<112;i++){
            vec3 p=eye+dir*d;
            float h=field(p);
            if(h<(scene==0?.000045:.0004)*d){col=light(p,dir,t);break;}
            glow+=.006/(.03+h*4.);
            d+=h*.87;
            if(d>dist+3.)break;
        }
        col+=vec3(.09,.025,.34)*glow*(scene==0?.068:.043);
    }
    col*=smoothstep(1.18,.22,length(uv*vec2(.84,1.08)));
    frag=vec4(pow(1.-exp(-col*1.42),vec3(.4545)),1.);
}
