#version 300 es
precision highp float;

uniform vec2 resolution;   // of the screen, in pixels
uniform sampler2D image;
out vec4 color;

// As large as it takes to fill the screen, like without a shader.
vec2 fill(vec2 at) {
  vec2 size = vec2(textureSize(image, 0));
  vec2 scale = resolution / size;
  return (at - 0.5) * scale / max(scale.x, scale.y) + 0.5;
}

void main() {
  vec3 c = texture(image, fill(gl_FragCoord.xy / resolution)).rgb;
  float gray = dot(c, vec3(0.3, 0.6, 0.1));
  color = vec4(mix(vec3(0.10, 0.09, 0.18), vec3(0.95, 0.85, 0.80), gray), 1.0);
}
