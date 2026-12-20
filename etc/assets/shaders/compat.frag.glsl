#version 120
uniform sampler2D imageMap, reliefMap, aoMap;
uniform vec4 params, maps, eye, emission, tint;
uniform vec4 source[16], energy[16], cone[16];
uniform int count, shadowLight;
uniform sampler2DShadow sunMap;
uniform mat4 sunProjection;
varying vec3 n, world;
varying vec2 uv, reliefUV, aoUV;

vec3 encode(vec3 x) {
    x = max(x, vec3(0.0));
    return mix(12.92*x, 1.055*pow(x,vec3(1.0/2.4))-0.055, step(vec3(0.0031308),x));
}

vec3 response(vec3 N, vec3 V, vec3 L, vec3 base, vec3 f0, float rough) {
    float nl = max(dot(N,L),0.0);
    float nh = max(dot(N,normalize(L+V)),0.0);
    float gloss = clamp(2.0/(rough*rough+0.002)-2.0,1.0,350.0);
    return nl*(base*(1.0-params.z)+f0*((gloss+2.0)*0.125)*pow(nh,gloss));
}

vec3 surfaceNormal() {
    vec3 N = normalize(gl_FrontFacing ? n : -n);
    if (maps.x <= 0.0) return N;
    // Derivative cotangent frame supports mirrored and rotated UVs.
    vec3 dx = dFdx(world), dy = dFdy(world);
    vec2 du = dFdx(reliefUV), dv = dFdy(reliefUV);
    vec3 T = cross(dy,N)*du.x+cross(N,dx)*dv.x;
    vec3 B = cross(dy,N)*du.y+cross(N,dx)*dv.y;
    float len = max(dot(T,T),dot(B,B));
    vec3 m = texture2D(reliefMap,reliefUV).xyz*2.0-1.0;
    if (len <= 1e-20) return N;
    return normalize(N*m.z+(T*m.x+B*m.y)*maps.x*inversesqrt(len));
}

float sunlight() {
    vec3 p = (sunProjection*vec4(world,1.0)).xyz;
    float edge = max(max(abs(p.x),abs(p.y)),abs(p.z));
    if (edge >= 1.0) return 1.0;
    p = p*0.5+0.5;
    p.z -= 0.000025;
    vec2 h = vec2(0.55,-0.55)/2048.0;
    float vis = shadow2D(sunMap,p+vec3(h.xx,0.0)).r
              + shadow2D(sunMap,p+vec3(h.xy,0.0)).r
              + shadow2D(sunMap,p+vec3(h.yx,0.0)).r
              + shadow2D(sunMap,p+vec3(h.yy,0.0)).r;
    return mix(0.25*vis,1.0,smoothstep(0.91,1.0,edge));
}

void main() {
    vec4 texel = params.w>0.0 ? texture2D(imageMap,uv) : vec4(1.0);
    vec3 N = surfaceNormal();
    if (maps.y<0.5 && params.w>0.0) texel.rgb = mix(texel.rgb/12.92,pow((texel.rgb+0.055)/1.055,vec3(2.4)),step(vec3(0.04045),texel.rgb));
    vec3 base = gl_Color.rgb*tint.rgb*texel.rgb;
    float alpha = texel.a*gl_Color.a*tint.a;
    float ao = maps.w>=0.0 ? texture2D(aoMap,aoUV).r : 1.0;
    vec3 channel;
    if (params.x<1.5) channel = 0.5+0.5*N;
    else if (params.x<2.5) channel = vec3(0.0,params.y,params.z);
    else if (params.x<3.5) channel = vec3(ao);
    else if (emission.w<0.0) channel = encode(base);
    else {
        vec3 V = normalize(eye.xyz-world);
        vec3 R = reflect(-V,N);
        vec3 f0 = mix(vec3(0.04*maps.z),base,params.z);
        vec3 sky = mix(vec3(0.16,0.14,0.11),vec3(0.39,0.46,0.55),0.5+0.5*N.y);
        float horizon = smoothstep(-0.15-params.y,0.1+params.y,R.y);
        vec3 env = mix(vec3(0.18,0.15,0.12),vec3(0.74,0.85,1.0),horizon);
        float rim = pow(1.0-clamp(dot(N,V),0.0,1.0),5.0);
        vec3 lit = sky*base*(1.0-params.z)+mix(f0,vec3(1.0),rim)*env*(1.0-0.58*params.y);
        lit *= mix(1.0,ao,max(maps.w,0.0));
        if (params.x>4.5) {
            if (count==0) lit += response(N,V,normalize(vec3(0.5,0.8,0.35)),base,f0,params.y);
            for (int i=0; i<16; i++) {
                if (i>=count) break;
                vec3 L = -cone[i].xyz;
                float gain = 0.31831;
                if (source[i].w>0.5) {
                    L = source[i].xyz-world;
                    float d2 = max(dot(L,L),1e-10);
                    float radius = energy[i].w;
                    if (radius>0.0 && d2>=radius*radius) continue;
                    L *= inversesqrt(d2);
                    gain *= 0.5/d2;
                    if (radius>0.0) gain *= clamp(1.0-pow(d2/(radius*radius),2.0),0.0,1.0);
                    if (source[i].w>1.5) gain *= smoothstep(cone[i].w,min(1.0,cone[i].w+0.08),dot(-L,cone[i].xyz));
                }
                if (i==shadowLight) gain *= sunlight();
                lit += response(N,V,L,base,f0,params.y)*energy[i].rgb*gain;
            }
            lit += emission.rgb;
            alpha *= 1.0-emission.w*(0.74-0.6*rim);
        }
        lit *= eye.w;
        // Soft highlight shoulder above diffuse white.
        vec3 h = max(lit-0.68,vec3(0.0));
        channel = encode(min(lit,vec3(0.68))+h/(1.0+h/0.32));
    }
    gl_FragColor = vec4(channel,alpha);
}
