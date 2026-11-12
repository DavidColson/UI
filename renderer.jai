
RendererState :: struct {
	window: Window_Type;
	windowWidth: s32;
	windowHeight: s32;

	instanceVbo: GLuint;
	vao: GLuint;
	standardProgram: GLuint;
	textProgram: GLuint;
	resolutionUniformLocation: [3]GLint;
	whiteDefaultTex: GLuint;

    instances: [..] Instance;
	numInstances: s32;

	meshVbo: GLuint;
	meshVao: GLuint;
	meshProgram: GLuint;
	meshVertices: [..] MeshVertex;
	numMeshVertices: s32;

	MAX_GROUPS :: 1024;
	groups: [MAX_GROUPS]Group;
	numGroups: s32;

	setScissor:bool;
	scissorStack: [16]Rect;
	scissorTop: s32;

	testBitmap: Bitmap;
}
renderState: RendererState;

Shader :: enum {
	RECTS;
	TEXT;
	MESH;
}

GroupKind :: enum {
	INSTANCED;
	MESH;
}

Group :: struct {
	kind: GroupKind;
	instanceStart: s32; // used when kind == .INSTANCED
	instanceEnd: s32;
	vertexStart: s32; // used when kind == .MESH
	vertexEnd: s32;
	texture: *Bitmap;
	shader: GLuint;
	scissorRect: Rect;
}

Instance :: struct {
	dstRect: Rect = .{0.0, 0.0, 1.0, 1.0};
	srcRect: Rect = .{0.0, 0.0, 1.0, 1.0};
	color: Vector4 = .{1.0, 1.0, 1.0, 1.0};
	cornerRadii: Vector4 = .{0.0, 0.0, 0.0, 0.0};
	edgeSoftness: float = 0.0; // negative will result in inverse rounded corners
	borderThickness: float = 0.0;
	angle: float = 0.0;
	texture: *Bitmap = null;
	shader: Shader;
}

// Raw mesh vertex for submit_mesh. Unlike Instance, pos is per-vertex screen
// space (not a per-instance rect+rotation), and uv is normalized [0,1], not
// pixel space.
MeshVertex :: struct {
	pos: Vector2;
	uv: Vector2 = .{0.0, 0.0};
	color: Vector4 = .{1.0, 1.0, 1.0, 1.0};
}

Bitmap :: struct {
	width: s32;
	height: s32;

	dirty: bool;
	data: []u8;
	texHandle: GLuint;
	format: BitmapFormat;
}

BitmapFormat :: enum {
	RGBA8;
	R8;
}

init_renderer :: (_window: Window_Type, width: s32, height: s32) {
	using renderState;
	window = _window;
	windowWidth = width;
	windowHeight = height;

	// all initialization
	gl_create_context(window, 4, 2);

	gl_load(*gl);
	gl_enable_debug_output(break_on_error = true);

	// experimental, want to see if it fixes a perf issue on my work PC
	wglSwapIntervalEXT(0);

	glViewport(0, 0, xx windowWidth, xx windowHeight);

	scissorTop = -1;
	push_scissors(.{0, 0, xx windowWidth, xx windowHeight});
	numInstances = 0;
	numGroups = 0;

	// make shader programs
	{
		standardProgram = get_shader_program(VERTEX_SHADER, FRAGMENT_SHADER, .[]);
		textProgram = get_shader_program(VERTEX_SHADER, FRAGMENT_SHADER_TEXT, .[]);
		meshProgram = get_shader_program(MESH_VERTEX_SHADER, MESH_FRAGMENT_SHADER, .[]);

		resolutionUniformLocation[Shader.RECTS] = glGetUniformLocation(standardProgram, "resolution");
		resolutionUniformLocation[Shader.TEXT] = glGetUniformLocation(textProgram, "resolution");
		resolutionUniformLocation[Shader.MESH] = glGetUniformLocation(meshProgram, "resolution");
	}
	// setup the VAO
	{
		glGenVertexArrays(1, *vao);
		glGenBuffers(1, *instanceVbo);

		glBindVertexArray(vao);
		glBindBuffer(GL_ARRAY_BUFFER, instanceVbo);

		T :: Instance;
		stride : u32 = size_of(T);
		offset: *T: null;

		// dstRect
		glEnableVertexAttribArray(0);
		glVertexAttribPointer(0, 4, GL_FLOAT, xx false, stride, xx *offset.dstRect);
		glVertexAttribDivisor(0, 1); // update the attribute once per instance

		// srcRect
		glEnableVertexAttribArray(1);
		glVertexAttribPointer(1, 4, GL_FLOAT, xx false, stride, xx *offset.srcRect);
		glVertexAttribDivisor(1, 1);

		// color
		glEnableVertexAttribArray(2);
		glVertexAttribPointer(2, 4, GL_FLOAT, xx false, stride, xx *offset.color);
		glVertexAttribDivisor(2, 1);

		// cornerRadii
		glEnableVertexAttribArray(3);
		glVertexAttribPointer(3, 4, GL_FLOAT, xx false, stride, xx *offset.cornerRadii);
		glVertexAttribDivisor(3, 1);

		// edgeSoftness
		glEnableVertexAttribArray(4);
		glVertexAttribPointer(4, 1, GL_FLOAT, xx false, stride, xx *offset.edgeSoftness);
		glVertexAttribDivisor(4, 1);

		// borderThickness
		glEnableVertexAttribArray(5);
		glVertexAttribPointer(5, 1, GL_FLOAT, xx false, stride, xx *offset.borderThickness);
		glVertexAttribDivisor(5, 1);

		// angle
		glEnableVertexAttribArray(6);
		glVertexAttribPointer(6, 1, GL_FLOAT, xx false, stride, xx *offset.angle);
		glVertexAttribDivisor(6, 1);

		DumpGLErrors("vao");
	}

	// setup the mesh VAO (non-instanced, raw vertex stream for submit_mesh)
	{
		glGenVertexArrays(1, *meshVao);
		glGenBuffers(1, *meshVbo);

		glBindVertexArray(meshVao);
		glBindBuffer(GL_ARRAY_BUFFER, meshVbo);

		T :: MeshVertex;
		stride : u32 = size_of(T);
		offset: *T: null;

		// pos
		glEnableVertexAttribArray(0);
		glVertexAttribPointer(0, 2, GL_FLOAT, xx false, stride, xx *offset.pos);

		// uv
		glEnableVertexAttribArray(1);
		glVertexAttribPointer(1, 2, GL_FLOAT, xx false, stride, xx *offset.uv);

		// color
		glEnableVertexAttribArray(2);
		glVertexAttribPointer(2, 4, GL_FLOAT, xx false, stride, xx *offset.color);

		DumpGLErrors("meshVao");
	}

	// create default white texture
	{
		glGenTextures(1, *whiteDefaultTex);
		glBindTexture(GL_TEXTURE_2D, whiteDefaultTex);
		glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S,     GL_REPEAT);
		glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T,     GL_REPEAT);
		glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
		glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
		whiteData: []u8 = .[0xFF, 0xFF, 0xFF, 0xFF];
		glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, whiteData.data);
		glGenerateMipmap(GL_TEXTURE_2D);
		glBindTexture(GL_TEXTURE_2D, 0);
	}

	// blending setup
	{
		glEnable(GL_BLEND);
		glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);  
	}

    glEnable(GL_SCISSOR_TEST);
}

render_frame :: (clearColor: Vector4) {
	using renderState;

	glClearColor(clearColor.x, clearColor.y, clearColor.z, 1.0);
	glClear(GL_COLOR_BUFFER_BIT);

	if numGroups == 0 then return;

	// end the final group
	close_current_group();

	glBindBuffer(GL_ARRAY_BUFFER, instanceVbo);
	glBufferData(GL_ARRAY_BUFFER, size_of(Instance) * numInstances, instances.data, GL_STREAM_DRAW);

	if numMeshVertices > 0 {
		glBindBuffer(GL_ARRAY_BUFFER, meshVbo);
		glBufferData(GL_ARRAY_BUFFER, size_of(MeshVertex) * numMeshVertices, meshVertices.data, GL_STREAM_DRAW);
	}

	for 0..numGroups-1 {
		group := *groups[it];
		glUseProgram(group.shader);

		scissor := groups[it].scissorRect;

		glScissor(xx scissor.x, xx (windowHeight - (scissor.h+scissor.y)), xx scissor.w, xx scissor.h);

		// per component blending for subpixel text rendering
		if group.shader == textProgram {
			glBlendFunc(GL_SRC1_COLOR, GL_ONE_MINUS_SRC1_COLOR);  
			glUniform2f(resolutionUniformLocation[Shader.TEXT], xx windowWidth, xx windowHeight);
		}
		else if group.shader == meshProgram {
			glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
			glUniform2f(resolutionUniformLocation[Shader.MESH], xx windowWidth, xx windowHeight);
		}
		else {
			glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);  
			glUniform2f(resolutionUniformLocation[Shader.RECTS], xx windowWidth, xx windowHeight);
		}


		if group.texture == null {
			glBindTexture(GL_TEXTURE_2D, whiteDefaultTex);
		}
		else {
			if group.texture.dirty {
				load_bitmap_to_gpu(group.texture);
				group.texture.dirty = false;
			}
			glBindTexture(GL_TEXTURE_2D, group.texture.texHandle);
		}

		if group.kind == .INSTANCED {
			glBindVertexArray(vao);
			count := group.instanceEnd - group.instanceStart;
			glDrawArraysInstancedBaseInstance(GL_TRIANGLES, 0, 6, xx count, xx group.instanceStart);
		}
		else {
			glBindVertexArray(meshVao);
			count := group.vertexEnd - group.vertexStart;
			glDrawArrays(GL_TRIANGLES, xx group.vertexStart, xx count);
		}
	}

	swap_buffers(window);

	array_reset_keeping_memory(*instances);
	numInstances = 0;
	array_reset_keeping_memory(*meshVertices);
	numMeshVertices = 0;
	numGroups = 0;
}

push_scissors :: (rect: Rect) {
	using renderState;
	setScissor = true;

	assert(scissorTop < scissorStack.count && scissorTop >= -1);
	scissorTop += 1;
	scissorStack[scissorTop] = rect;
}

pop_scissors :: () {
	using renderState;
	setScissor = true;
	assert(scissorTop > -1);
	scissorTop -= 1;
}

submit_instance :: (instance: Instance) {
	using renderState;

	shaderHandle := standardProgram;
	if instance.shader == .TEXT then shaderHandle = textProgram;

	if needs_new_group(.INSTANCED, instance.texture, shaderHandle) {
		shouldDraw, scissor := calculate_active_scissor();
		if shouldDraw == false return;

		close_current_group();
		assert(numGroups < MAX_GROUPS, "Ran out of render groups");
		groups[numGroups] = .{kind=.INSTANCED, instanceStart=numInstances, texture=instance.texture, shader=shaderHandle, scissorRect=scissor};
		numGroups += 1;
		setScissor = false;
	}
	array_add(*instances, instance);
	numInstances += 1;
}

// Draws an arbitrary triangle list (3 vertices per triangle) in screen space
submit_mesh :: (vertices: []MeshVertex, texture: *Bitmap = null) {
	using renderState;
	if vertices.count == 0 return;

	if needs_new_group(.MESH, texture, meshProgram) {
		shouldDraw, scissor := calculate_active_scissor();
		if shouldDraw == false return;

		close_current_group();
		assert(numGroups < MAX_GROUPS, "Ran out of render groups");
		groups[numGroups] = .{kind=.MESH, vertexStart=numMeshVertices, texture=texture, shader=meshProgram, scissorRect=scissor};
		numGroups += 1;
		setScissor = false;
	}
	for vertices array_add(*meshVertices, it);
	numMeshVertices += cast(s32, vertices.count);
}

// Writes 6 vertices (two triangles) to outVerts, forming a quad of the given thickness from p0 to p1
add_line_segment :: (outVerts: *MeshVertex, p0: Vector2, p1: Vector2, thickness: float, color: Vector4) {
	dx := p1.x - p0.x;
	dy := p1.y - p0.y;
	len := sqrt(dx*dx + dy*dy);
	if len < 0.00001 return;

	nx := -dy / len * (thickness * 0.5);
	ny :=  dx / len * (thickness * 0.5);

	a := Vector2.{p0.x + nx, p0.y + ny};
	b := Vector2.{p1.x + nx, p1.y + ny};
	c := Vector2.{p1.x - nx, p1.y - ny};
	d := Vector2.{p0.x - nx, p0.y - ny};

	outVerts[0] = .{pos=a, color=color};
	outVerts[1] = .{pos=b, color=color};
	outVerts[2] = .{pos=c, color=color};
	outVerts[3] = .{pos=a, color=color};
	outVerts[4] = .{pos=c, color=color};
	outVerts[5] = .{pos=d, color=color};
}

resize_backbuffer :: (width: s32, height: s32) {
	using renderState;
	windowWidth = width;
	windowHeight = height;
	glViewport(0, 0, xx windowWidth, xx windowHeight);
	scissorTop = -1;
	push_scissors(.{0, 0, xx windowWidth, xx windowHeight});
}

make_bitmap_from_file :: (path: string) -> Bitmap {
	bitmap: Bitmap;
	w, h, channels: s32;
	stbi_set_flip_vertically_on_load(1);
	bitmap.data.data = stbi_load(temp_c_string(path), *w, *h, *channels, 0); 
	bitmap.data.count = channels * w * h; 
	bitmap.width = w;
	bitmap.height = h;
	bitmap.format = .RGBA8;

	return bitmap;
}

alloc_bitmap :: (bitmap: *Bitmap, w: s32, h: s32, format: BitmapFormat) {
	bytesPerPixel := 1;
	if format == .RGBA8 {
		bytesPerPixel = 4;
	}
	
	size := bytesPerPixel * w * h;
	bitmap.data = NewArray(size, u8);
	bitmap.format = format;
	bitmap.width = w;
	bitmap.height = h;
}

load_bitmap_to_gpu :: (bitmap: *Bitmap) {
	glGenTextures(1, *bitmap.texHandle);
	glBindTexture(GL_TEXTURE_2D, bitmap.texHandle);
	glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S,     GL_CLAMP_TO_EDGE);
	glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T,     GL_CLAMP_TO_EDGE);
	// @todo: probably want to allow this to be customized?
	glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
	glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);

	glformat := GL_RGBA;
	if bitmap.format == .R8 {
		glformat = GL_RED;
	}
	glTexImage2D(GL_TEXTURE_2D, 0, xx glformat, xx bitmap.width, xx bitmap.height, 0, xx glformat, GL_UNSIGNED_BYTE, bitmap.data.data);
	glBindTexture(GL_TEXTURE_2D, 0);
}

#import "GL"(DUMP_GL_ERRORS=true);
#import "stb_image";

#scope_file

swap_buffers :: (window: Window_Type) {
	#if OS == .WINDOWS {
		dc := GetDC(window);
		SwapBuffers(dc);
		ReleaseDC(window, dc);
	}
}

#if OS == .WINDOWS {
	#import "Windows";
}

needs_new_group :: (kind: GroupKind, texture: *Bitmap, shader: GLuint) -> bool {
	using renderState;
	if numGroups == 0 return true;
	if setScissor return true;

	last := groups[numGroups-1];
	if last.kind != kind return true;
	if last.texture != texture return true;
	if last.shader != shader return true;
	return false;
}

close_current_group :: () {
	using renderState;
	if numGroups == 0 return;

	group := *groups[numGroups-1];
	if group.kind == .INSTANCED then group.instanceEnd = numInstances;
	else group.vertexEnd = numMeshVertices;
}

calculate_active_scissor :: () -> bool, Rect {
	using renderState;
	// you need to start at the top, intersect with the one behind
	// and then take the result and do that again with the one behind
	// until you reach 1
	
	scissorIndex := scissorTop;
	currentScissor := scissorStack[scissorIndex];
	while scissorIndex > 1 {
		overlap, scissor := intersection(scissorStack[scissorIndex], scissorStack[scissorIndex - 1]);
		if !overlap return false, .{};

		currentScissor = scissor;
		scissorIndex -= 1;
	}
	return true, currentScissor;
}

get_shader_program :: (vertShader: string, fragShader: string, defines: []string) -> GLuint {
    LOG_BUFFER_SIZE :: 512;

    make_shader_object :: (shader: string, defines: []string, type : GLenum) -> GLuint {
        shaderHandle := glCreateShader(type);

		builder : String_Builder;
		builder.allocator = temp;
		init_string_builder(*builder);
		append(*builder, "#version 330 core\n");
		for defines {
			print_to_builder(*builder, "#define %\n", it);
		}
		prefix := builder_to_string(*builder,,temp);

        shaders: [2] *u8;
        lengths: [2] s32;
        shaders[0] = prefix.data;
        shaders[1] = shader.data;
        lengths[0] = xx prefix.count;
        lengths[1] = xx shader.count;

        glShaderSource(shaderHandle, 2, shaders.data, lengths.data);

        glCompileShader(shaderHandle);

        success : GLint;
        glGetShaderiv(shaderHandle, GL_COMPILE_STATUS, *success);

        if !success then {
            logData: [LOG_BUFFER_SIZE] u8;
            glGetShaderInfoLog(shaderHandle, logData.count, null, logData.data);
            print("%", to_string(logData.data));
            return 0;
        }

        return shaderHandle;
    }

    vertexShader := make_shader_object(vertShader, defines, GL_VERTEX_SHADER);
    fragmentShader := make_shader_object(fragShader, defines, GL_FRAGMENT_SHADER);
    program := glCreateProgram();

    glAttachShader(program, vertexShader);
    glAttachShader(program, fragmentShader);
    glLinkProgram(program);

    success : GLint = 0;
    glGetProgramiv(program, GL_LINK_STATUS, *success);

    if !success then {
        logData: [LOG_BUFFER_SIZE] u8;
        glGetProgramInfoLog(program, logData.count, null, logData.data);
        print("%", to_string(logData.data));
        return 0;
    }

    glDeleteShader(vertexShader);
    glDeleteShader(fragmentShader);

    return program;
}


VERTEX_SHADER :: #string END
layout (location = 0) in vec4 dstRect;
layout (location = 1) in vec4 srcRect;
layout (location = 2) in vec4 inColor;
layout (location = 3) in vec4 inCornerRadii;
layout (location = 4) in float inEdgeSoftness;
layout (location = 5) in float inBorderThickness;
layout (location = 6) in float angle;

uniform vec2 resolution;
uniform sampler2D bitmap;

out vec2 dstSize;
out vec2 uv;
// centroid: with MSAA a partially covered edge pixel is otherwise shaded at its centre even when that lies
// outside the quad, which extrapolates localQuadUv past the edge so the SDF fades out samples that are covered
centroid out vec2 localQuadUv;
out vec4 color;
out vec4 cornerRadii;
out float edgeSoftness;
out float borderThickness;

void main()
{
	vec2 quadVerts[6] = vec2[](
        vec2( 0.0,  0.0),
        vec2( 1.0,  0.0),
        vec2( 1.0,  1.0),
        vec2( 0.0,  0.0),
        vec2( 1.0,  1.0),
        vec2( 0.0,  1.0)
    );

	// position within the quad, independent of srcRect, used for the SDF in the fragment shader
	// (y flipped to match uv's convention, which keeps per corner radii in the same corners)
	localQuadUv = vec2(quadVerts[gl_VertexID].x, 1.0 - quadVerts[gl_VertexID].y);

	vec2 pivotShift = vec2(0.5, 0.5);
	mat2 rotate = mat2(cos(angle), -sin(angle), sin(angle), cos(angle));
	vec2 vert = rotate * (quadVerts[gl_VertexID] - pivotShift);
	vert = vert + pivotShift;

	vec2 screenPos = dstRect.xy + (vert) * dstRect.zw;

	vec2 pos;
	pos.x = (screenPos.x / resolution.x) * 2.0 - 1.0;
	pos.y = 1.0 - (screenPos.y / resolution.y) * 2.0;

    gl_Position = vec4(pos, 0.0, 1.0);

	vec2 texSize = textureSize(bitmap, 0);
	uv = srcRect.xy + quadVerts[gl_VertexID] * srcRect.zw;
	uv.y = texSize.y - uv.y;

	color = inColor; 
	cornerRadii = inCornerRadii;
	edgeSoftness = inEdgeSoftness;
	borderThickness = inBorderThickness;
	dstSize = dstRect.zw;
}
END

FRAGMENT_SHADER :: #string END
layout(location = 0, index = 0) out vec4 fragmentColor;

uniform sampler2D bitmap;

in vec2 dstSize;
in vec2 uv;
centroid in vec2 localQuadUv;
in vec4 color;
in vec4 cornerRadii;
in float edgeSoftness;
in float borderThickness;

float sdfRoundedBox(vec2 pt, vec2 halfDimensions, vec4 radii)
{
    radii.xy = (pt.x > 0.0) ? radii.zw : radii.yx;
    radii.x = (pt.y > 0.0) ? radii.x : radii.y;
    vec2 q = abs(pt) - halfDimensions + radii.x;
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - radii.x;
}

void main()
{
	// uv is in texel space (srcRect is in pixels), so normalize it before sampling
	vec2 texSize = textureSize(bitmap, 0);
    fragmentColor = color * texture(bitmap, uv / texSize);

	vec2 softnessPadding = vec2(max(0, edgeSoftness-1), max(0, edgeSoftness-1));
	vec2 pt = (localQuadUv - vec2(0.5, 0.5)) * dstSize;
	vec2 halfSize = (dstSize/2) - softnessPadding;

	float borderFactor = 1.0;
	if (borderThickness != 0.0) {

		vec2 interiorHalfSize = (dstSize/2) - softnessPadding - borderThickness;
		float interiorRadiusReduce = min(interiorHalfSize.x/halfSize.x, interiorHalfSize.y/halfSize.y);
		vec4 interiorRadii = cornerRadii * (interiorRadiusReduce*interiorRadiusReduce);
		float dist = sdfRoundedBox(pt, interiorHalfSize, interiorRadii);
		borderFactor = smoothstep(-edgeSoftness, 0, dist);
	}

	float dist = sdfRoundedBox(pt, halfSize, cornerRadii);
	float mainSDFfactor = 1 - smoothstep(-edgeSoftness, 0, dist);

	fragmentColor.a *= mainSDFfactor * borderFactor;
} 
END

FRAGMENT_SHADER_TEXT :: #string END
layout(location = 0, index = 0) out vec4 fragmentColor;
layout(location = 0, index = 1) out vec4 blendWeights;

uniform sampler2D bitmap;

in vec2 dstSize;
in vec2 uv;
in vec4 color;
in vec4 cornerRadii;
in float edgeSoftness;
in float borderThickness;

void main()
{
	ivec2 iuv = ivec2(uv);
	float left   = texelFetchOffset(bitmap, iuv, 0, ivec2(-1, 0)).r;
    float center = texelFetch(bitmap, iuv, 0).r;
    float right  = texelFetchOffset(bitmap, iuv, 0, ivec2( 1, 0)).r;
	vec3 pixelCoverages = vec3(left, center, right);

	// makes the glyphs slightly bolder, might want to make this configurable?
	float coverageAdjustment = +0.2;
	if (coverageAdjustment >= 0) {
		pixelCoverages = min(pixelCoverages * (1 + coverageAdjustment), 1);
	} else {
		pixelCoverages = max((1 - (1 - pixelCoverages) * (1 + -coverageAdjustment)), 0);
	}

	fragmentColor = color;
	blendWeights = vec4(pixelCoverages * color.a, color.a);

} 
END

MESH_VERTEX_SHADER :: #string END
layout (location = 0) in vec2 inPos;
layout (location = 1) in vec2 inUv;
layout (location = 2) in vec4 inColor;

uniform vec2 resolution;

out vec2 uv;
out vec4 color;

void main()
{
	vec2 pos;
	pos.x = (inPos.x / resolution.x) * 2.0 - 1.0;
	pos.y = 1.0 - (inPos.y / resolution.y) * 2.0;

	gl_Position = vec4(pos, 0.0, 1.0);

	uv = inUv;
	color = inColor;
}
END

MESH_FRAGMENT_SHADER :: #string END
layout(location = 0, index = 0) out vec4 fragmentColor;

uniform sampler2D bitmap;

in vec2 uv;
in vec4 color;

void main()
{
	fragmentColor = color * texture(bitmap, uv);
}
END
