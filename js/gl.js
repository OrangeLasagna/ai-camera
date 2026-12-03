// WebGL renderer: one pass does orientation fix, crop/zoom and the full filter.
// Coordinates: "frame" = the 3:4 region of the rotated camera image (normalised 0..1, y down).

const VS = `attribute vec2 p; varying vec2 vUv;
void main(){ vUv = p*0.5+0.5; gl_Position = vec4(p,0.,1.); }`;

const FS = `precision highp float;
varying vec2 vUv;
uniform sampler2D uTex;
uniform mat3 uXf;          // output uv (y down) -> source texture uv
uniform vec2 uAspect;      // output aspect correction for glow/vignette
uniform float uAmt, uExp, uCon, uSat, uVib, uTemp, uTint, uFade, uHi, uSh, uCurve;
uniform float uMono, uGrain, uChroma, uVig, uGlow, uGlowTh, uHal, uSplit, uSeed;
uniform vec3 uMonoW, uShCol, uHiCol;
uniform mat3 uMix;

vec3 src(vec2 o){ vec2 s = (uXf*vec3(o,1.)).xy; return texture2D(uTex, clamp(s,0.,1.)).rgb; }
float hash(vec2 p){ p = fract(p*vec2(123.34,456.21)); p += dot(p,p+45.32); return fract(p.x*p.y); }
float luma(vec3 c){ return dot(c, vec3(.2126,.7152,.0722)); }

void main(){
  vec2 o = vec2(vUv.x, 1.0 - vUv.y);
  vec3 orig = src(o);
  vec3 c = orig;

  vec3 g = vec3(0.);
  if (uGlow > 0.001) {
    float r = 0.022;
    for (int i = 0; i < 12; i++) {
      float a = float(i) * 0.5236;
      vec2 d = vec2(cos(a), sin(a)) * r / uAspect;
      vec3 t = src(o + d);
      vec3 t2 = src(o + d*0.45);
      g += max(t - uGlowTh, 0.) + max(t2 - uGlowTh, 0.);
    }
    g = g / (24.0 * (1.0 - uGlowTh));
    g = mix(g, g * vec3(1.25, 0.55, 0.35), uHal);
  }

  c = uMix * c;
  c *= exp2(uExp);
  c.r *= 1.0 + uTemp*0.12; c.b *= 1.0 - uTemp*0.12; c.g *= 1.0 - uTint*0.07;
  float L = luma(c);
  c += vec3(uSh*0.22*(1.0 - smoothstep(0.0, 0.55, L)));
  c -= vec3(uHi*0.22*smoothstep(0.45, 1.0, L));
  c = clamp(c, 0., 1.);
  vec3 sc = c*c*(3.0 - 2.0*c);
  c = mix(c, sc, uCurve);
  c = (c - 0.5)*uCon + 0.5;
  L = luma(c);
  float mx = max(c.r, max(c.g, c.b)), mn = min(c.r, min(c.g, c.b));
  float s = mx - mn;
  c = mix(vec3(L), c, uSat*(1.0 + uVib*(1.0 - s)));
  L = clamp(luma(c), 0., 1.);
  c += uSplit*(uShCol*(1.0-L)*(1.0-L) + uHiCol*L*L);
  c = mix(c, vec3(dot(c, uMonoW)), uMono);
  c = uFade + c*(1.0 - uFade*1.15);
  c = 1.0 - (1.0 - c)*(1.0 - clamp(g*uGlow, 0., 1.));
  vec2 vd = (o - 0.5) * uAspect / max(uAspect.x, uAspect.y);
  c *= 1.0 - uVig*smoothstep(0.32, 0.82, length(vd)*1.25);
  vec2 gp = floor(o * vec2(1100., 1466.));
  float n = hash(gp + uSeed) - 0.5;
  c += n*uGrain*(1.15 - L*0.6);
  if (uChroma > 0.0) c += (vec3(hash(gp+uSeed+1.7), hash(gp+uSeed+3.1), hash(gp+uSeed+5.3)) - 0.5)*uChroma;
  gl_FragColor = vec4(clamp(mix(orig, c, uAmt), 0., 1.), 1.);
}`;

export class Renderer {
  constructor(canvas, opts = {}) {
    this.canvas = canvas;
    const gl = canvas.getContext('webgl', { premultipliedAlpha: false, antialias: false, preserveDrawingBuffer: !!opts.preserve });
    if (!gl) throw new Error('WebGL unavailable');
    this.gl = gl;
    const sh = (type, srcTxt) => {
      const s = gl.createShader(type); gl.shaderSource(s, srcTxt); gl.compileShader(s);
      if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s));
      return s;
    };
    const pr = gl.createProgram();
    gl.attachShader(pr, sh(gl.VERTEX_SHADER, VS));
    gl.attachShader(pr, sh(gl.FRAGMENT_SHADER, FS));
    gl.linkProgram(pr);
    if (!gl.getProgramParameter(pr, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(pr));
    gl.useProgram(pr);
    this.pr = pr;
    const buf = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, buf);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 1, -1, -1, 1, 1, 1]), gl.STATIC_DRAW);
    const loc = gl.getAttribLocation(pr, 'p');
    gl.enableVertexAttribArray(loc);
    gl.vertexAttribPointer(loc, 2, gl.FLOAT, false, 0, 0);
    this.tex = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, this.tex);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
    this.u = {};
    const n = gl.getProgramParameter(pr, gl.ACTIVE_UNIFORMS);
    for (let i = 0; i < n; i++) {
      const info = gl.getActiveUniform(pr, i);
      this.u[info.name] = gl.getUniformLocation(pr, info.name);
    }
    this.maxTex = gl.getParameter(gl.MAX_TEXTURE_SIZE);
  }

  // geom: { rot, mirror, frame:{x,y,w,h} (rotated-normalised), crop:{x,y,w,h} (frame-normalised) }
  draw(source, srcW, srcH, geom, params, amount = 1, seed = 0) {
    const gl = this.gl, u = this.u;
    gl.viewport(0, 0, this.canvas.width, this.canvas.height);
    gl.bindTexture(gl.TEXTURE_2D, this.tex);
    // static sources (photos) are uploaded once; video and work canvases every draw
    if (!(source._static && source === this._src)) {
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGB, gl.RGB, gl.UNSIGNED_BYTE, source);
      this._src = source;
      if (source._static && gl.getError() === gl.OUT_OF_MEMORY) { this._src = null; throw new Error('texture too large'); }
    }
    gl.uniformMatrix3fv(u.uXf, false, xfMatrix(geom));
    const ow = this.canvas.width, oh = this.canvas.height;
    gl.uniform2f(u.uAspect, ow / Math.max(ow, oh), oh / Math.max(ow, oh));
    const p = params;
    gl.uniform1f(u.uAmt, amount);
    gl.uniform1f(u.uExp, p.exp); gl.uniform1f(u.uCon, p.con); gl.uniform1f(u.uSat, p.sat);
    gl.uniform1f(u.uVib, p.vib); gl.uniform1f(u.uTemp, p.temp); gl.uniform1f(u.uTint, p.tint);
    gl.uniform1f(u.uFade, p.fade); gl.uniform1f(u.uHi, p.hi); gl.uniform1f(u.uSh, p.sh);
    gl.uniform1f(u.uCurve, p.curve); gl.uniform1f(u.uMono, p.mono); gl.uniform1f(u.uGrain, p.grain);
    gl.uniform1f(u.uChroma, p.chroma); gl.uniform1f(u.uVig, p.vig); gl.uniform1f(u.uGlow, p.glow);
    gl.uniform1f(u.uGlowTh, p.glowTh); gl.uniform1f(u.uHal, p.hal); gl.uniform1f(u.uSplit, p.split);
    gl.uniform1f(u.uSeed, seed);
    gl.uniform3fv(u.uMonoW, p.monoW); gl.uniform3fv(u.uShCol, p.shCol); gl.uniform3fv(u.uHiCol, p.hiCol);
    gl.uniformMatrix3fv(u.uMix, false, transpose3(p.mix));
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
  }
}

Renderer.prototype.release = function () {
  const gl = this.gl;
  gl.bindTexture(gl.TEXTURE_2D, this.tex);
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGB, 1, 1, 0, gl.RGB, gl.UNSIGNED_BYTE, new Uint8Array(3));
  this._src = null;
};

function transpose3(m) { return [m[0], m[3], m[6], m[1], m[4], m[7], m[2], m[5], m[8]]; }

// Affine map: output uv o (y down) -> source texture uv, column-major mat3.
export function xfMatrix({ rot, mirror, frame, crop }) {
  // o -> frame p: p = crop.xy + o*crop.wh
  // p -> rotated q: q = frame.xy + p*frame.wh
  // mirror: q.x = 1 - q.x
  // rotated q -> source s (rotation r clockwise for display)
  let A = [[crop.w * frame.w, 0, frame.x + crop.x * frame.w], [0, crop.h * frame.h, frame.y + crop.y * frame.h]];
  if (mirror) A = [[-A[0][0], -A[0][1], 1 - A[0][2]], A[1]];
  let R;
  switch (rot) {
    case 90: R = [[0, 1, 0], [-1, 0, 1]]; break;   // s = (qy, 1-qx)
    case 270: R = [[0, -1, 1], [1, 0, 0]]; break;  // s = (1-qy, qx)
    case 180: R = [[-1, 0, 1], [0, -1, 1]]; break;
    default: R = [[1, 0, 0], [0, 1, 0]];
  }
  const M = [0, 1].map((i) => [
    R[i][0] * A[0][0] + R[i][1] * A[1][0],
    R[i][0] * A[0][1] + R[i][1] * A[1][1],
    R[i][0] * A[0][2] + R[i][1] * A[1][2] + R[i][2],
  ]);
  return new Float32Array([M[0][0], M[1][0], 0, M[0][1], M[1][1], 0, M[0][2], M[1][2], 1]);
}

// Rotated frame size and the centred 3:4 frame within it.
export function frameGeom(vw, vh, rot) {
  const rw = rot % 180 ? vh : vw, rh = rot % 180 ? vw : vh;
  const target = 3 / 4;
  let fw = rw, fh = rh;
  if (rw / rh > target) fw = rh * target; else fh = rw / target;
  return { rw, rh, frame: { x: (rw - fw) / 2 / rw, y: (rh - fh) / 2 / rh, w: fw / rw, h: fh / rh }, fw, fh };
}
