// Rough LP2 look for previewing a part: colour map, normal map, Blinn-Phong specular with the template's
// spec_power (highlight size: higher = smaller, sharper) and spec_colour (strength), masked by one channel of the
// MM texture.
shader_type spatial;
render_mode cull_back;

uniform sampler2D bm : source_color, hint_default_white, filter_linear_mipmap, repeat_enable;
uniform sampler2D nm : hint_normal, filter_linear_mipmap, repeat_enable;
uniform sampler2D mm : hint_default_white, filter_linear_mipmap, repeat_enable;
uniform bool use_nm = false;
uniform bool flip_green = false;
uniform int mm_channel = 0;
uniform bool use_mm = false;
uniform float spec_power = 30.0;
uniform float spec_colour = 0.5;
uniform int show = 0; // 0 lit, 1 mask, 2 specular only
uniform vec4 tint : source_color = vec4(1.0);

varying float mask;

void fragment() {
	vec4 c = texture(bm, UV);
	mask = use_mm ? texture(mm, UV)[mm_channel] : 1.0;
	ALBEDO = show == 1 ? vec3(mask) : (show == 2 ? vec3(0.0) : c.rgb * tint.rgb);
	if (use_nm) {
		vec3 n = texture(nm, UV).rgb;
		if (flip_green) {
			n.g = 1.0 - n.g;
		}
		NORMAL_MAP = n;
	}
	ROUGHNESS = 1.0;
}

void light() {
	float ndl = clamp(dot(NORMAL, LIGHT), 0.0, 1.0);
	DIFFUSE_LIGHT += ndl * ATTENUATION * LIGHT_COLOR / PI;
	vec3 h = normalize(LIGHT + VIEW);
	float s = pow(max(dot(NORMAL, h), 0.0), max(spec_power, 1.0)) * spec_colour * mask * ndl;
	SPECULAR_LIGHT += s * ATTENUATION * LIGHT_COLOR;
}
