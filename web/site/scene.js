// The coil. One turn is one day: noon at the top, midnight at the bottom,
// clockwise like a clock with a single hand. Shifts are solid tubes on it.
//
// Raw WebGL2, no library. Two ideas do most of the work:
//   - every point is described by (day, hour), and one function places it, so
//     the same tubes can be a coil, or lie flat on the rows of the timesheet;
//   - the page decides where the front ring sits. The camera is worked out
//     from that, so the ring always frames the words inside it.

const PITCH = 0.40, D = 3.5, FAR = 40;

const PLACE = `
uniform vec4 uCam;    // eye x, eye y, fx, fy
uniform vec4 uShift;  // ndc x, ndc y, sweep x, sweep y
uniform vec4 uAnim;   // focus day, time, wave age, wave size
uniform vec2 uRes; uniform vec2 uFlatX; uniform float uMorph; uniform float uBend;
const float PITCH=${PITCH.toFixed(3)}, D=${D.toFixed(3)}, TAU=6.2831853;
float sOf(float n,float h){ return uAnim.x-n+1.-h/24.; }
float waveAt(float s){ float d=s-uAnim.z*16.; return uAnim.w*exp(-d*d*.35)*exp(-uAnim.z*.9); }
void frame(float s,out vec3 c,out vec3 a,out vec3 b,out vec3 t){
  float al=max(s,0.)*uBend, R=PITCH/uBend; vec2 d=uShift.zw;
  c = vec3(d*R*(1.-cos(al)), -R*sin(al) - min(s,0.)*PITCH);
  a = vec3(d*cos(al), sin(al)); b = vec3(-d.y,d.x,0.);
  t = vec3(d*sin(al), -cos(al));
}
vec3 place(float n,float h,float lane,float curl,vec2 tube,out vec3 nrm){
  float s=sOf(n,h); vec3 c,a,b,t; frame(s,c,a,b,t);
  float phi=(h-12.)/24.*TAU, k=max(curl,.0015);
  vec2 q=vec2(sin(k*phi)/k,(cos(k*phi)-1.)/k+1.), rn=vec2(sin(k*phi),cos(k*phi));
  float open=1.+max(-s,0.)*.9;
  float R=(1.+lane*.135)*open*(1.+waveAt(s)*.34);
  q*=R; vec2 d=uShift.zw, e=vec2(-d.y,d.x);
  vec3 nr=dot(rn,d)*a+dot(rn,e)*b;
  nrm=normalize(tube.x*nr+tube.y*t+1e-5);
  return c+dot(q,d)*a+dot(q,e)*b+tube.x*nr+tube.y*t;
}
vec4 project(vec3 p){
  vec3 eye=vec3(uCam.xy,D), f=normalize(-eye), r=normalize(cross(f,vec3(0,1,0))), u=cross(r,f);
  vec3 v=p-eye; float w=max(dot(v,f),.05);
  return vec4(vec2(dot(v,r)*uCam.z,dot(v,u)*uCam.w)/w+uShift.xy, w/60., w);
}`;

const TUBE_VS = `#version 300 es
precision highp float; ${PLACE}
layout(location=0) in vec4 aGrid;   // u, cap along, cap scale, angle
layout(location=1) in vec4 aSeg;    // day, from hour, to hour, lane
layout(location=2) in vec4 aLook;   // r, g, b, thickness
layout(location=3) in vec4 aFlat;   // row centre px, row height px, on a row, order
layout(location=4) in vec2 aMore;   // alpha, glow
uniform float uHover; uniform float uFat;
out vec3 vN; out vec3 vV; out vec4 vC; out float vGlow; out vec2 vP; out float vFront;
void main(){
  float s=sOf(aSeg.x,mix(aSeg.y,aSeg.z,aGrid.x));
  float m=clamp(uMorph*1.7-aFlat.w*.05,0.,1.); m=m*m*(3.-2.*m);
  float hot=step(abs(uHover-aSeg.x),.1)*step(.03,aLook.w);
  float r=aLook.w*(1.+waveAt(s)*1.6)*(1.+hot*.45)*uFat;
  float perH=TAU/24., inset=min(r/perH,(aSeg.z-aSeg.y)*.5);
  float h=mix(aSeg.y+inset,aSeg.z-inset,aGrid.x)+aGrid.y*inset;
  float cs=aGrid.z; vec2 tube=vec2(cos(aGrid.w),sin(aGrid.w))*r*cs;
  vec3 n; vec3 p=place(aSeg.x,h,aSeg.w,1.-smoothstep(0.,.8,m),tube,n);
  vec4 c=project(p); vec3 nd=c.xyz;
  // The bar this tube becomes, in the page's own pixels.
  float px=mix(uFlatX.x,uFlatX.y,h/24.), py=aFlat.x-cos(aGrid.w)*cs*aFlat.y*.5;
  vec3 fl=vec3(px/uRes.x*2.-1.,1.-py/uRes.y*2.,.02-sin(aGrid.w)*.002);
  nd=mix(nd,fl,m*aFlat.z);
  gl_Position=vec4(nd,1.);
  vN=mix(n,vec3(0.,cos(aGrid.w),abs(sin(aGrid.w))),m*aFlat.z); vV=normalize(vec3(uCam.xy,D)-p);
  float fade=smoothstep(-1.0,-.05,s)*(1.-smoothstep(${(FAR * .55).toFixed(1)},${(FAR - 2).toFixed(1)},s));
  fade=mix(fade,1.,m*aFlat.z)*(1.-(1.-aFlat.z)*smoothstep(.0,.45,uMorph));
  vC=vec4(mix(aLook.rgb,vec3(1),hot*.35),aMore.x*fade); vGlow=aMore.y+hot*.8+waveAt(s)*2.5;
  vP=nd.xy; vFront=max(smoothstep(1.6,.9,s),m);
}`;
const EYE = `
uniform vec4 uEye;   // centre ndc, radii: the clear space kept behind the words
float clearing(vec2 p,float front){ float d=length((p-uEye.xy)/uEye.zw); return mix(smoothstep(.80,1.0,d),1.,front); }`;
const TUBE_FS = `#version 300 es
precision highp float; in vec3 vN; in vec3 vV; in vec4 vC; in float vGlow; in vec2 vP; in float vFront;
uniform float uGlowPass; uniform float uNight; uniform float uMatte; ${EYE} out vec4 o;
void main(){
  float a=vC.a*clearing(vP,vFront); if(a<.004) discard;
  vec3 n=normalize(vN);
  if(uGlowPass>.5){ o=vec4(vC.rgb*vGlow*a,a); return; }
  vec3 l=normalize(vec3(-.35,.8,.55)); float df=max(dot(n,l),0.), rim=pow(1.-abs(dot(n,vV)),2.5);
  float sp=pow(max(dot(n,normalize(l+vV)),0.),90.);
  vec3 c=vC.rgb*(mix(.86,.56,uNight)+.40*df+min(vGlow,1.6)*.10)+rim*mix(vec3(.75,.88,1.),vC.rgb,.6)*.36+sp*.8;
  o=vec4(mix(c,vC.rgb,uMatte)*a,a);
}`;

const DOT_VS = `#version 300 es
precision highp float; ${PLACE}
layout(location=0) in vec4 aP;  // day, hour, lane, kind: 0 tick, 1 spark, 2 now, 3 burst
layout(location=1) in vec4 aQ;  // seed xyz, size
layout(location=2) in vec3 aC;
uniform float uDpr; uniform float uBurst;
out vec4 vC; out float vK; out vec2 vP; out float vFront;
void main(){
  vec3 n; float s=sOf(aP.x,aP.y); vec3 p=place(aP.x,aP.y,aP.w<.5?-.42:aP.z,1.,vec2(0),n);
  float a=1., size=aQ.w;
  if(aP.w<.5){ a=mix(.5,.12,smoothstep(0.,3.,s)); }
  else if(aP.w<1.5){ float g=fract(uAnim.y*.45+aQ.x*7.3); vec3 v=normalize(aQ.xyz-.5);
    p+=v*g*.42+vec3(0,.12*g*g,0); a=(1.-g)*(1.-g); size*=1.-g*.6; }
  else if(aP.w>2.5){ float g=uBurst; vec3 v=normalize(aQ.xyz-.5)*(1.2+aQ.x*2.4);
    p+=v*(1.-exp(-g*2.2))*.75-vec3(0,g*g*.32,0); a=clamp(1.3-g*.8,0.,1.); size*=clamp(1.5-g*.5,0.,1.5); }
  a*=smoothstep(-.9,-.05,s)*(1.-smoothstep(16.,26.,s))*(1.-smoothstep(0.,.3,uMorph));
  vec4 c=project(p); gl_Position=vec4(c.xyz,1.);
  gl_PointSize=a<.004?0.:max(size*uCam.w*uRes.y*.5/c.w,aP.w<.5?1.6*uDpr:1.);
  vC=vec4(aC,a); vK=aP.w; vP=c.xy; vFront=aP.w<.5?smoothstep(1.6,.9,s):1.;
}`;
const DOT_FS = `#version 300 es
precision highp float; in vec4 vC; in float vK; in vec2 vP; in float vFront;
uniform float uNight,uLight; uniform vec3 uDisc; ${EYE} out vec4 o;
void main(){
  vec2 q=gl_PointCoord*2.-1.; float d=length(q), a=vC.a*clearing(vP,vFront);
  if(vK>1.5&&vK<2.5){
    // Now: a plain dot, the same shape day and night.
    float body=smoothstep(.27,.24,d), disc=body, halo=exp(-d*d*7.)*.45*smoothstep(1.,.6,d);
    vec3 col=mix(uDisc,vec3(1.),uNight);
    float hz=halo*(1.-disc); o=mix(vec4(col*(body+hz),body+hz*.3),vec4(col*(body+hz*.4),body+hz*.4),uLight)*a; return;
  }
  float k=vK<.5?smoothstep(1.,.5,d):exp(-d*d*4.)*smoothstep(1.,.7,d);
  o=vec4(vC.rgb*k*a,vK<.5?k*a:k*a*uLight);
}`;

const QUAD_VS = `#version 300 es
out vec2 v; void main(){ v=vec2((gl_VertexID<<1)&2,gl_VertexID&2); gl_Position=vec4(v*2.-1.,.999,1.); }`;
const SKY_FS = `#version 300 es
precision highp float; in vec2 v; out vec4 o;
uniform vec3 uTop,uMid,uLow; uniform float uStars,uTime,uAspect,uQuiet; uniform vec4 uSun; uniform vec3 uSunC; uniform vec4 uRip; uniform vec3 uRipC; uniform float uDrift,uBand,uLight;
float h2(vec2 p){ p=fract(p*vec2(123.34,456.21)); p+=dot(p,p+45.32); return fract(p.x*p.y); }
float ns(vec2 p){ vec2 i=floor(p),f=fract(p); f=f*f*(3.-2.*f);
  return mix(mix(h2(i),h2(i+vec2(1,0)),f.x),mix(h2(i+vec2(0,1)),h2(i+vec2(1,1)),f.x),f.y); }
float fb(vec2 p){ float a=.5,s=0.; for(int i=0;i<4;i++){ s+=a*ns(p); p=p*2.03+7.1; a*=.5; } return s; }
void main(){
  vec2 p=vec2(v.x*uAspect,v.y), c=vec2(uSun.x*uAspect,uSun.y), rc=vec2(uRip.x*uAspect,uRip.y);
  float rd=length(p-rc), w=uRip.z*1.5, ring=exp(-pow((rd-w)*9.,2.))*uRip.w;
  p+=normalize(p-rc+1e-4)*ring*.03;
  vec3 col=mix(uLow,uMid,smoothstep(0.,.42,p.y)); col=mix(col,uTop,smoothstep(.38,1.,p.y));
  // Long slow bands of light, bent by noise, so the sky is never a flat fill.
  float f=fb(vec2(p.x*1.1+uDrift*.05,p.y*2.6-uTime*.012)), g=fb(vec2(p.x*2.2-uTime*.016,p.y*.9)+f*1.6);
  col+=(uLow*.55+uMid*.6)*pow(g,2.6)*mix(.34,.62,uStars)*(1.-uQuiet*.5)*uBand; col*=mix(1.,.90+.2*f,min(uBand,1.));
  if(uStars>.01) for(int i=0;i<2;i++){ float sc=i==0?46.:92.; vec2 q=p*sc+vec2(uDrift*(i==0?.9:.5),0.), id=floor(q); float r=h2(id+float(i)*17.);
    if(r>.93){ vec2 e=fract(q)-.5-(vec2(h2(id+3.),h2(id+9.))-.5)*.6; float tw=.6+.4*sin(uTime*(1.+r*2.)+r*90.);
      col+=vec3(.86,.92,1.)*smoothstep(.10,.0,length(e))*tw*uStars*(r-.93)*13.*smoothstep(.0,.5,p.y+.15); } }
  float sd=length(p-c); col+=uSunC*(exp(-sd*sd*7.)*.34+exp(-sd*2.6)*.16)*uSun.z;
  col+=mix(uRipC*ring*.42,-(1.-uRipC)*ring*.07,uLight);
  col+=(h2(gl_FragCoord.xy+fract(uTime))-.5)/200.;
  o=vec4(col,1.);
}`;
const BLUR_FS = `#version 300 es
precision mediump float; in vec2 v; out vec4 o; uniform sampler2D uT; uniform vec2 uD;
void main(){ vec4 s=texture(uT,v)*.227; s+=(texture(uT,v+uD*1.385)+texture(uT,v-uD*1.385))*.316; s+=(texture(uT,v+uD*3.231)+texture(uT,v-uD*3.231))*.0703; o=s; }`;
const ADD_FS = `#version 300 es
precision mediump float; in vec2 v; out vec4 o; uniform sampler2D uT; uniform float uK;
void main(){ vec3 c=texture(uT,v).rgb*uK; o=vec4(c/(1.+c*.8),0.); }`;

// The sky, by the hour. The middle of every one is dark enough that white
// words on it pass 4.5:1, which is why there is no second text colour.
const SKY = [
  [0,   "070b2e", "141a56", "2b2f86", 1],
  [4.5, "0a1040", "1f2168", "4a3a90", .9],
  [6.2, "16226a", "4b3480", "a04a72", .35],
  [7.6, "14408f", "35559f", "b9685c", 0],
  [9.5, "0b4a9e", "1762ad", "2f86c4", 0],
  [13,  "0a479f", "1163b4", "2a86c8", 0],
  [16,  "0d4394", "1c5ca8", "3f86b8", 0],
  [17.8,"1c2f7c", "5c3f86", "b85a4c", .1],
  [19.3,"131a5a", "3f2c78", "b4537e", .55],
  [21,  "0b1040", "20205f", "443a90", .95],
  [24,  "070b2e", "141a56", "2b2f86", 1],
];
const hex = (h) => [0, 2, 4].map((i) => parseInt(h.slice(i, i + 2), 16) / 255);
const lerp = (a, b, t) => a + (b - a) * t;
export function skyAt(hour, look) {
  if (look?.sky) { const [t, m, l, stars, night] = look.sky; return { top: hex(t), mid: hex(m), low: hex(l), stars, night }; }
  let i = 0; while (SKY[i + 1][0] < hour) i++;
  const A = SKY[i], B = SKY[i + 1], t = (hour - A[0]) / (B[0] - A[0]);
  const mix = (k) => { const a = hex(A[k]), b = hex(B[k]); return a.map((x, j) => lerp(x, b[j], t)); };
  const up = Math.max(0, Math.min(1, Math.min(hour - 5.6, 19 - hour) / 1.6));
  return { top: mix(1), mid: mix(2), low: mix(3), stars: lerp(A[4], B[4], t), night: 1 - up };
}

export function createScene(canvas) {
  const gl = canvas.getContext("webgl2", { antialias: true, alpha: false, powerPreference: "high-performance" });
  if (!gl) return null;
  const program = (vs, fs) => {
    const p = gl.createProgram();
    for (const [t, src] of [[gl.VERTEX_SHADER, vs], [gl.FRAGMENT_SHADER, fs]]) {
      const s = gl.createShader(t); gl.shaderSource(s, src); gl.compileShader(s); gl.attachShader(p, s);
      if (!gl.getShaderParameter(s, gl.COMPILE_STATUS) && !gl.isContextLost()) throw new Error(gl.getShaderInfoLog(s));
    }
    gl.linkProgram(p);
    const u = {};
    for (let i = gl.getProgramParameter(p, gl.ACTIVE_UNIFORMS) - 1; i >= 0; i--) {
      const { name } = gl.getActiveUniform(p, i); u[name] = gl.getUniformLocation(p, name);
    }
    return { p, u };
  };

  // --- one tube, bent sixty times ---------------------------------------
  const SIDES = 14, LONG = 96, CAP = 7, grid = [], index = [];
  const stations = [];
  for (let i = 0; i <= CAP; i++) { const a = (i / CAP) * Math.PI / 2; stations.push([0, -Math.cos(a), Math.sin(a)]); }
  for (let i = 1; i < LONG; i++) stations.push([i / LONG, 0, 1]);
  for (let i = CAP; i >= 0; i--) { const a = (i / CAP) * Math.PI / 2; stations.push([1, Math.cos(a), Math.sin(a)]); }
  stations.forEach(([u, c, s], i) => {
    for (let j = 0; j <= SIDES; j++) grid.push(u, c, s, (j / SIDES) * Math.PI * 2);
    if (i) for (let j = 0; j < SIDES; j++) {
      const a = (i - 1) * (SIDES + 1) + j, b = a + SIDES + 1; index.push(a, b, a + 1, a + 1, b, b + 1);
    }
  });

  let tube, dot, sky, blur, add, vaoT, vaoD, bufT, bufD, empty, glow = null, lost = false;
  function setup() {
    tube = program(TUBE_VS, TUBE_FS); dot = program(DOT_VS, DOT_FS);
    sky = program(QUAD_VS, SKY_FS); blur = program(QUAD_VS, BLUR_FS); add = program(QUAD_VS, ADD_FS);
    empty = gl.createVertexArray();
    vaoT = gl.createVertexArray(); gl.bindVertexArray(vaoT);
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer()); gl.bufferData(gl.ARRAY_BUFFER, new Float32Array(grid), gl.STATIC_DRAW);
    gl.enableVertexAttribArray(0); gl.vertexAttribPointer(0, 4, gl.FLOAT, false, 0, 0);
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, gl.createBuffer()); gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, new Uint16Array(index), gl.STATIC_DRAW);
    bufT = gl.createBuffer(); gl.bindBuffer(gl.ARRAY_BUFFER, bufT);
    [[1, 4, 0], [2, 4, 16], [3, 4, 32], [4, 2, 48]].forEach(([l, n, o]) => {
      gl.enableVertexAttribArray(l); gl.vertexAttribPointer(l, n, gl.FLOAT, false, 56, o); gl.vertexAttribDivisor(l, 1); });
    vaoD = gl.createVertexArray(); gl.bindVertexArray(vaoD);
    bufD = gl.createBuffer(); gl.bindBuffer(gl.ARRAY_BUFFER, bufD);
    [[0, 4, 0], [1, 4, 16], [2, 3, 32]].forEach(([l, n, o]) => { gl.enableVertexAttribArray(l); gl.vertexAttribPointer(l, n, gl.FLOAT, false, 44, o); });
    gl.bindVertexArray(null); glow = null;
  }
  setup();
  canvas.addEventListener("webglcontextlost", (e) => { e.preventDefault(); lost = true; });
  canvas.addEventListener("webglcontextrestored", () => { setup(); lost = false; });

  // --- state the page sets ----------------------------------------------
  const S = {
    focus: 0, morph: 0, hover: 1e6, hour: 12, now: 0, px: 0, py: 0, sweep: [1, 0], bend: 0.075,
    dial: { x: 400, y: 400, r: 250 }, flat: [0, 1], wave: 1e6, waveSize: 1, waveColor: [1, 1, 1],
    burst: 1e6, burstAt: null, tubes: [], live: [], quiet: 0, look: {},
  };
  const MOST = 9e6;   // pixels
  let W = 0, H = 0, dpr = 1, quality = 1;

  function resize() {
    // Drawn at twice the screen's own detail where that is low, then shrunk by
    // the browser: on an ordinary monitor that is what makes the edges clean.
    // Never below the screen's own detail, however slow the machine.
    const own = Math.min(devicePixelRatio || 1, 2), best = Math.min(2, Math.sqrt(MOST / (innerWidth * innerHeight)));
    dpr = Math.max(Math.min(own, 1.25), Math.max(own, best) * quality);
    const w = Math.round(innerWidth * dpr), h = Math.round(innerHeight * dpr);
    if (canvas.width !== w || canvas.height !== h) { canvas.width = w; canvas.height = h; glow = null; }
    W = innerWidth; H = innerHeight;
  }
  function target(w, h) {
    const t = gl.createTexture(), f = gl.createFramebuffer();
    gl.bindTexture(gl.TEXTURE_2D, t); gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
    for (const [k, v] of [[gl.TEXTURE_MIN_FILTER, gl.LINEAR], [gl.TEXTURE_MAG_FILTER, gl.LINEAR], [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE]]) gl.texParameteri(gl.TEXTURE_2D, k, v);
    gl.bindFramebuffer(gl.FRAMEBUFFER, f); gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, t, 0);
    return { t, f, w, h };
  }

  // --- the same placing, for the pointer ---------------------------------
  const cam = () => ({ ex: S.px * 0.95, ey: 0.16 + S.py * 0.6, fx: D * S.dial.r / (W / 2), fy: D * S.dial.r / (H / 2),
    sx: S.dial.x / W * 2 - 1, sy: 1 - S.dial.y / H * 2 });
  /** Where (day, hour) is on the page, in CSS pixels, or null if out of sight. */
  function locate(n, h, lane = 0, inward = 0) {
    const s = S.focus - n + 1 - h / 24; if (s < -0.6 || s > FAR * 0.8) return null;
    const [dx, dy] = S.sweep, al = Math.max(s, 0) * S.bend, R = PITCH / S.bend, phi = (h - 12) / 24 * Math.PI * 2;
    const q = 1 + lane * 0.135 + inward, x = Math.sin(phi) * q, y = Math.cos(phi) * q, a = x * dx + y * dy, b = -x * dy + y * dx;
    const p = [dx * R * (1 - Math.cos(al)) + a * dx * Math.cos(al) - b * dy, dy * R * (1 - Math.cos(al)) + a * dy * Math.cos(al) + b * dx,
      -R * Math.sin(al) - Math.min(s, 0) * PITCH + a * Math.sin(al)];
    const c = cam(), len = Math.hypot(c.ex, c.ey, D), f = [-c.ex / len, -c.ey / len, -D / len];
    const rl = Math.hypot(f[2], f[0]), r = [-f[2] / rl, 0, f[0] / rl], u = [r[1] * f[2] - r[2] * f[1], r[2] * f[0] - r[0] * f[2], r[0] * f[1] - r[1] * f[0]];
    const v = [p[0] - c.ex, p[1] - c.ey, p[2] - D], dot3 = (m) => m[0] * v[0] + m[1] * v[1] + m[2] * v[2], w = dot3(f);
    if (w < 0.1) return null;
    return { x: (dot3(r) * c.fx / w + c.sx + 1) / 2 * W, y: (1 - (dot3(u) * c.fy / w + c.sy)) / 2 * H, s };
  }

  function instances() {
    const out = [], lo = S.focus - FAR, hi = S.focus + 1.2;
    const push = (n, a, b, lane, col, thick, alpha, glowK, row) => {
      if (b - a > 0.01) out.push(n, a, b, lane, ...col, thick, row?.y ?? 0, row?.h ?? 0, row ? 1 : 0, row?.i ?? 0, alpha, glowK);
    };
    if (S.morph < 0.6) for (let n = Math.ceil(lo); n <= hi; n++) {
      const we = S.weekend?.(n);
      push(n, 0, 24, 0, S.look.line ?? [0.82, 0.9, 1], n === Math.round(S.focus) ? 0.0075 : 0.0055, we ? 0.16 : 0.34, 0.12, null);
    }
    for (const t of S.tubes) {
      if ((t.n < lo || t.n > hi) && !t.row) continue;
      const solid = Math.min(t.b, t.a + t.worked), pad = S.dim != null && t.job !== S.dim ? 0.45 : 1;
      if (t.b - solid > 0.05) push(t.n, t.a, t.b, t.lane, t.color, 0.014, 0.55 * pad, 0.15, t.row && { ...t.row, h: Math.max(3, t.row.h * 0.28) });
      push(t.n, t.a, solid, t.lane, t.color, 0.05, pad, 0.35 + S.night * 0.3, t.row);
    }
    for (const t of S.live) push(t.n, t.a, t.b, t.lane, t.color, 0.06, 1, 1.1 + 0.25 * Math.sin(S.time * 2.4), t.row);
    return new Float32Array(out);
  }
  function dots() {
    const out = [];
    const add_ = (n, h, lane, k, seed, size, c) => out.push(n, h, lane, k, ...seed, size, ...c);
    if (S.morph < 0.3) {
      for (let n = Math.ceil(S.focus - 1); n <= S.focus + 0.9; n++) for (let h = 0; h < 24; h++) if (h % 12 !== 6)
        add_(n, h, 0, 0, [0, 0, 0], h % 6 ? 0.012 : 0.026, S.look.line ?? [0.85, 0.92, 1]);
      for (const t of S.live) if (!t.still) for (let i = 0; i < 46; i++)
        add_(t.n, t.b, t.lane, 1, [rnd(i), rnd(i + 91), rnd(i + 37)], 0.05, S.look.light ? t.color : [t.color[0] + .3, t.color[1] + .3, t.color[2] + .3]);
      add_(S.now, S.hour, 0, 2, [0, 0, 0], 0.62, [1, 1, 1]);
      if (S.burst < 2.2 && S.burstAt) for (let i = 0; i < 260; i++)
        add_(S.burstAt.n, lerp(S.burstAt.a, S.burstAt.b, rnd(i + 5)), S.burstAt.lane, 3, [rnd(i), rnd(i + 91), rnd(i + 37)], 0.035 + 0.06 * rnd(i + 11),
          i % 3 ? S.burstAt.color.map((x) => x * 0.8 + 0.15) : S.look.line ?? [1, 0.95, 0.85]);
    }
    return new Float32Array(out);
  }
  const rnd = (i) => { const x = Math.sin(i * 127.1 + 11.7) * 43758.5453; return x - Math.floor(x); };

  function common(P) {
    const c = cam(), u = P.u;
    gl.uniform4f(u.uCam, c.ex, c.ey, c.fx, c.fy); gl.uniform4f(u.uShift, c.sx, c.sy, S.sweep[0], S.sweep[1]);
    gl.uniform4f(u.uAnim, S.focus, S.time, S.wave, S.wave < 4 ? S.waveSize : 0);
    gl.uniform2f(u.uRes, W, H); gl.uniform2f(u.uFlatX, S.flat[0], S.flat[1]);
    gl.uniform1f(u.uMorph, S.morph); gl.uniform1f(u.uBend, S.bend); gl.uniform1f(u.uNight, S.night);
    gl.uniform4f(u.uEye, c.sx, c.sy, S.dial.r / (W / 2), S.dial.r / (H / 2));
  }

  function draw(time) {
    if (lost) return;
    S.time = time; resize();
    const k = skyAt(S.hour, S.look), light = S.look.light ? 1 : 0; S.night = k.night;
    const inst = instances(), n = inst.length / 14, pts = dots();
    gl.bindBuffer(gl.ARRAY_BUFFER, bufT); gl.bufferData(gl.ARRAY_BUFFER, inst, gl.DYNAMIC_DRAW);
    gl.bindBuffer(gl.ARRAY_BUFFER, bufD); gl.bufferData(gl.ARRAY_BUFFER, pts, gl.DYNAMIC_DRAW);
    const tubes = (pass) => {
      gl.useProgram(tube.p); common(tube); gl.uniform1f(tube.u.uHover, S.hover);
      gl.uniform1f(tube.u.uGlowPass, pass); gl.uniform1f(tube.u.uMatte, S.look.matte ?? 0); gl.uniform1f(tube.u.uFat, pass ? 1.3 : 1);
      gl.bindVertexArray(vaoT); if (n) gl.drawElementsInstanced(gl.TRIANGLES, index.length, gl.UNSIGNED_SHORT, 0, n);
    };
    // 1. What glows, small and blurred.
    if (!glow) { const w = Math.max(2, canvas.width >> 2), h = Math.max(2, canvas.height >> 2); glow = [target(w, h), target(w, h)]; }
    gl.disable(gl.DEPTH_TEST); gl.enable(gl.BLEND); gl.blendFunc(gl.ONE, gl.ONE);
    gl.bindFramebuffer(gl.FRAMEBUFFER, glow[0].f); gl.viewport(0, 0, glow[0].w, glow[0].h);
    gl.clearColor(0, 0, 0, 0); gl.clear(gl.COLOR_BUFFER_BIT); tubes(1);
    gl.disable(gl.BLEND); gl.useProgram(blur.p); gl.bindVertexArray(empty); gl.activeTexture(gl.TEXTURE0);
    for (const spread of [1, 2.6]) for (let i = 0; i < 2; i++) {
      gl.bindFramebuffer(gl.FRAMEBUFFER, glow[1 - i].f); gl.bindTexture(gl.TEXTURE_2D, glow[i].t);
      gl.uniform2f(blur.u.uD, i ? 0 : spread / glow[0].w, i ? spread / glow[0].h : 0); gl.drawArrays(gl.TRIANGLES, 0, 3);
    }
    // 2. The page: sky, coil, light, glow.
    gl.bindFramebuffer(gl.FRAMEBUFFER, null); gl.viewport(0, 0, canvas.width, canvas.height); gl.clear(gl.DEPTH_BUFFER_BIT);
    gl.useProgram(sky.p); const u = sky.u, sun = locate(S.now, S.hour);
    gl.uniform3fv(u.uTop, k.top); gl.uniform3fv(u.uMid, k.mid); gl.uniform3fv(u.uLow, k.low);
    gl.uniform1f(u.uStars, k.stars); gl.uniform1f(u.uTime, time); gl.uniform1f(u.uAspect, W / H); gl.uniform1f(u.uQuiet, S.quiet); gl.uniform1f(u.uBand, S.look.band ?? 1); gl.uniform1f(u.uLight, light);
    gl.uniform1f(u.uDrift, S.focus * 0.35 + S.px * 0.6);
    gl.uniform4f(u.uSun, (sun?.x ?? W * .7) / W, 1 - (sun?.y ?? H * .3) / H, (sun ? 1 : .3) * (1 - S.morph * .7) * (S.look.glare ?? 1), 0);
    gl.uniform3fv(u.uSunC, S.look.sunlight ?? (k.night > .5 ? [.42, .5, .9] : [1, .78, .48]));
    gl.uniform4f(u.uRip, S.dial.x / W, 1 - S.dial.y / H, S.wave, S.wave < 3 ? S.waveSize * Math.exp(-S.wave * 1.3) : 0); gl.uniform3fv(u.uRipC, S.waveColor);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    gl.enable(gl.DEPTH_TEST); gl.depthFunc(gl.LEQUAL); gl.enable(gl.BLEND); gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    tubes(0);
    gl.depthMask(false); gl.disable(gl.DEPTH_TEST);
    if (pts.length) { gl.useProgram(dot.p); common(dot); gl.uniform1f(dot.u.uLight, light); gl.uniform3fv(dot.u.uDisc, S.look.disc ?? [1, .93, .7]); gl.uniform1f(dot.u.uDpr, dpr); gl.uniform1f(dot.u.uBurst, S.burst); gl.bindVertexArray(vaoD); gl.drawArrays(gl.POINTS, 0, pts.length / 11); }
    gl.disable(gl.DEPTH_TEST); gl.blendFunc(gl.ONE, gl.ONE); gl.useProgram(add.p); gl.bindVertexArray(empty);
    gl.bindTexture(gl.TEXTURE_2D, glow[0].t); gl.uniform1f(add.u.uK, (0.3 + S.night * .16) * (S.look.glow ?? 1)); gl.drawArrays(gl.TRIANGLES, 0, 3);
    gl.depthMask(true); gl.bindVertexArray(null);
  }
  return { S, draw, locate, resize, set quality(q) { quality = q; }, get quality() { return quality; } };
}
