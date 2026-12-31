// The captured scene already has the destination projection and display
// transfer. Fetch exactly the corresponding fragment of the clipped view.
vec4 portalPixel(int imageIndex) {
    return vec4(texelFetch(texSamplers[nonuniformEXT(uint(imageIndex))],
                           ivec2(gl_FragCoord.xy), 0).rgb, 1.0);
}

// The surface of a gate while its world is not shown yet. vUV holds metres in
// the opening, vUV2 the clock and how far it has opened. Flat tones and one
// slow motion each; the view behind opens like an iris from the middle.
vec3 veilBands(vec2 p,float t,float soft){
  // Rolling hills of water: five flat tones, each crest on its own wave.
  vec3 col=vec3(.62,.93,.84);
  for(int i=0;i<4;i++){
    float k=float(i);
    float crest=.98-.56*k+.13*sin(p.x*(2.1+.35*k)+t*(.55+.12*k)+k*1.9)+.05*sin(t*.8+k*2.4);
    float d=crest-p.y;
    vec3 tone=mix(vec3(.23,.74,.70),vec3(.015,.17,.27),k/3.);
    col=mix(col,tone,smoothstep(-soft,soft,d));
    // One clean light line along the crest.
    col=mix(col,vec3(.80,1.,.93),smoothstep(-soft,soft,d)*(1.-smoothstep(.028-soft,.028+soft,d))*.75);
  }
  return col;
}
vec3 veilRings(vec2 p,float t){
  // Square rings on the block grid, drifting in towards a dark middle.
  vec2 cell=floor(p*8.)+.5,q=abs(cell/8.);
  float r=max(q.x*1.45,q.y),wave=fract(r*1.35+t*.22);
  float step_=floor(wave*4.)/4.;
  vec3 col=mix(vec3(.012,.010,.040),vec3(.035,.20,.24),step_*smoothstep(.05,1.35,r));
  // A few pixels blink on and off, one at a time.
  float h=fxHash(vec3(cell,3.7)),blink=max(0.,sin(t*.9+h*251.));
  col+=mix(vec3(.10,.75,.58),vec3(.42,.32,.95),step(.5,fract(h*37.)))*step(.90,h)*floor(blink*blink*4.)/4.;
  return col;
}
vec4 portalVeil(bool toPark){
  vec2 p=vec2(vUV.x-(toPark ? 64. : 72.),vUV.y-1.5);
  float t=vUV2.x,fade=vUV2.y,soft=max(fwidth(p.y),.002);
  vec2 g=toPark ? p : (floor(p*8.)+.5)/8.;
  float r=toPark ? length(g*vec2(1.,.72)) : max(abs(g.x),abs(g.y)*.70);
  float iris=fade*fade*(3.-2.*fade)*1.45;
  if(fade>0. && r<iris) discard;
  vec3 col=toPark ? veilBands(p,t,soft) : veilRings(p,t);
  if(fade>0.) col=mix(col,vec3(.72,1.,.90),1.-smoothstep(.0,.13,r-iris));
  return vec4(col,1.);
}
