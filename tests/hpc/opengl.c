// A compute shader without a window, through EGL. The functions of OpenGL are asked for at run time.
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GL/glcorearb.h>
#include <string.h>
#include "check.h"

static const char *SOURCE =
    "#version 430\n"
    "layout(local_size_x = 64) in;\n"
    "layout(std430, binding = 0) readonly buffer X { float x[]; };\n"
    "layout(std430, binding = 1) buffer Y { float y[]; };\n"
    "uniform float a; uniform uint n;\n"
    "void main() { uint i = gl_GlobalInvocationID.x; if (i < n) y[i] = a * x[i] + y[i]; }\n";

#define FUNCTIONS(F) F(PFNGLGETSTRINGPROC, glGetString) F(PFNGLCREATESHADERPROC, glCreateShader) F(PFNGLSHADERSOURCEPROC, glShaderSource) \
    F(PFNGLCOMPILESHADERPROC, glCompileShader) F(PFNGLGETSHADERINFOLOGPROC, glGetShaderInfoLog) F(PFNGLCREATEPROGRAMPROC, glCreateProgram) \
    F(PFNGLATTACHSHADERPROC, glAttachShader) F(PFNGLLINKPROGRAMPROC, glLinkProgram) F(PFNGLGETPROGRAMIVPROC, glGetProgramiv) F(PFNGLUSEPROGRAMPROC, glUseProgram) \
    F(PFNGLGENBUFFERSPROC, glGenBuffers) F(PFNGLBINDBUFFERBASEPROC, glBindBufferBase) F(PFNGLBUFFERDATAPROC, glBufferData) \
    F(PFNGLGETUNIFORMLOCATIONPROC, glGetUniformLocation) F(PFNGLUNIFORM1FPROC, glUniform1f) F(PFNGLUNIFORM1UIPROC, glUniform1ui) \
    F(PFNGLDISPATCHCOMPUTEPROC, glDispatchCompute) F(PFNGLMEMORYBARRIERPROC, glMemoryBarrier) F(PFNGLGETBUFFERSUBDATAPROC, glGetBufferSubData) F(PFNGLGETERRORPROC, glGetError)
#define DECLARE(type, name) static type name;
#define LOAD(type, name) if (!(name = (type)eglGetProcAddress(#name))) { puts("OpenGL: no " #name); return NO_DEVICE; }
FUNCTIONS(DECLARE)

static float x[N], y[N];

int main(void) {
    EGLDisplay display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    EGLint major, minor, configs = 0;
    EGLConfig config;
    if (!eglInitialize(display, &major, &minor) || !eglBindAPI(EGL_OPENGL_API)) { puts("OpenGL: no EGL display"); return NO_DEVICE; }
    static const EGLint want[] = {EGL_RENDERABLE_TYPE, EGL_OPENGL_BIT, EGL_SURFACE_TYPE, 0, EGL_NONE};
    static const EGLint version[] = {EGL_CONTEXT_MAJOR_VERSION, 4, EGL_CONTEXT_MINOR_VERSION, 3, EGL_CONTEXT_OPENGL_PROFILE_MASK, EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT, EGL_NONE};
    eglChooseConfig(display, want, &config, 1, &configs);
    EGLContext context = eglCreateContext(display, configs ? config : EGL_NO_CONFIG_KHR, EGL_NO_CONTEXT, version);
    if (context == EGL_NO_CONTEXT || !eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, context)) { puts("OpenGL: no version 4.3"); return NO_DEVICE; }
    FUNCTIONS(LOAD)

    GLuint shader = glCreateShader(GL_COMPUTE_SHADER), program = glCreateProgram(), buffers[2];
    GLint linked = 0;
    glShaderSource(shader, 1, &SOURCE, NULL);
    glCompileShader(shader);
    glAttachShader(program, shader);
    glLinkProgram(program);
    glGetProgramiv(program, GL_LINK_STATUS, &linked);
    if (!linked) { char log[2000] = ""; glGetShaderInfoLog(shader, sizeof log, NULL, log); fprintf(stderr, "%s\n", log); return 1; }
    for (int i = 0; i < N; i++) { x[i] = x_at(i); y[i] = y_at(i); }
    glGenBuffers(2, buffers);
    glBindBufferBase(GL_SHADER_STORAGE_BUFFER, 0, buffers[0]);
    glBufferData(GL_SHADER_STORAGE_BUFFER, sizeof x, x, GL_STATIC_DRAW);
    glBindBufferBase(GL_SHADER_STORAGE_BUFFER, 1, buffers[1]);
    glBufferData(GL_SHADER_STORAGE_BUFFER, sizeof y, y, GL_DYNAMIC_READ);
    glUseProgram(program);
    glUniform1f(glGetUniformLocation(program, "a"), A);
    glUniform1ui(glGetUniformLocation(program, "n"), N);
    glDispatchCompute((N + 63) / 64, 1, 1);
    glMemoryBarrier(GL_BUFFER_UPDATE_BARRIER_BIT);
    memset(y, 0, sizeof y);
    glGetBufferSubData(GL_SHADER_STORAGE_BUFFER, 0, sizeof y, y);
    DO(glGetError());
    char what[300];
    snprintf(what, sizeof what, "%s (%s)", (const char *)glGetString(GL_RENDERER), (const char *)glGetString(GL_VERSION));
    const int bad = check("OpenGL", what, y);
    eglTerminate(display);
    return bad;
}
