/* Stand-in libEGL.so.1 for Godot 4.7.x on Quest (see ~/bin/godot-gpu).
 * Mesa 26.3 (Termux) has no GLES1 configs. EGL's default EGL_RENDERABLE_TYPE is
 * EGL_OPENGL_ES_BIT (GLES1), and Godot 4.7.2 doesn't set it, so eglChooseConfig
 * returned 0 configs. Here, if the caller leaves it out, we add ES2|ES3.
 * Every other EGL symbol resolves to the dependency libEGL_real.so (-> real libEGL). */
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <dlfcn.h>
typedef EGLBoolean (*choose_fn)(EGLDisplay, const EGLint *, EGLConfig *, EGLint, EGLint *);
EGLAPI EGLBoolean EGLAPIENTRY eglChooseConfig(EGLDisplay dpy, const EGLint *attr, EGLConfig *configs, EGLint size, EGLint *num) {
    static choose_fn real;
    if (!real) real = (choose_fn)dlsym(dlopen("libEGL_real.so", RTLD_NOW), "eglChooseConfig");
    EGLint a[256]; int n = 0, has = 0;
    for (; attr && attr[n] != EGL_NONE && n < 250; n += 2) {
        a[n] = attr[n]; a[n + 1] = attr[n + 1];
        if (attr[n] == EGL_RENDERABLE_TYPE) has = 1;
    }
    if (!has) { a[n++] = EGL_RENDERABLE_TYPE; a[n++] = EGL_OPENGL_ES2_BIT | EGL_OPENGL_ES3_BIT; }
    a[n] = EGL_NONE;
    return real(dpy, a, configs, size, num);
}
