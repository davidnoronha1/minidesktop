#version 300 es
precision highp float;

uniform float time;        // seconds since the start
uniform vec2 resolution;   // of the screen, in pixels
out vec4 color;

void main() {
  vec2 at = gl_FragCoord.xy / resolution;
  float wave = sin(at.x * 6.0 + time * 0.3) * 0.1 + sin(at.x * 11.0 - time * 0.2) * 0.05;
  float hills = smoothstep(-0.3, 0.6, at.y - 0.4 + wave);
  color = vec4(mix(vec3(0.13, 0.12, 0.25), vec3(0.75, 0.45, 0.55), hills), 1.0);
}
