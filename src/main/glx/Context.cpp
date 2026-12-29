/*
 * Copyright (C) 2026 Linux Studio Plugins Project <https://lsp-plug.in/>
 *           (C) 2026 Vladimir Sadovnikov <sadko4u@gmail.com>
 *
 * This file is part of lsp-ws-lib
 * Created on: 16 янв. 2025 г.
 *
 * lsp-ws-lib is free software: you can redistribute it and/or modify
 * it under the terms of the GNU Lesser General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * any later version.
 *
 * lsp-ws-lib is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU Lesser General Public License for more details.
 *
 * You should have received a copy of the GNU Lesser General Public License
 * along with lsp-ws-lib. If not, see <https://www.gnu.org/licenses/>.
 */

#include <private/glx/defs.h>

#ifdef LSP_PLUGINS_USE_OPENGL_GLX

#include <lsp-plug.in/common/debug.h>
#include <lsp-plug.in/runtime/LSPString.h>
#include <lsp-plug.in/stdlib/string.h>

#include <private/gl/Data.h>
#include <private/glx/Context.h>
#include <private/glx/shaders.h>
#include <private/glx/vtbl.h>
#include <private/x11/X11Drawable.h>

namespace lsp
{
    namespace ws
    {
        namespace glx
        {
            static const int fb_rgba24x32[]   = { GLX_RENDER_TYPE, GLX_RGBA_BIT, GLX_DRAWABLE_TYPE, GLX_WINDOW_BIT, GLX_X_VISUAL_TYPE, GLX_TRUE_COLOR, GLX_X_RENDERABLE, True, GLX_RED_SIZE, 8, GLX_GREEN_SIZE, 8, GLX_BLUE_SIZE, 8, GLX_ALPHA_SIZE, 8, GLX_DEPTH_SIZE, 32, GLX_STENCIL_SIZE, 8, GLX_DOUBLEBUFFER, True, None };
            static const int fb_rgba24x24[]   = { GLX_RENDER_TYPE, GLX_RGBA_BIT, GLX_DRAWABLE_TYPE, GLX_WINDOW_BIT, GLX_X_VISUAL_TYPE, GLX_TRUE_COLOR, GLX_X_RENDERABLE, True, GLX_RED_SIZE, 8, GLX_GREEN_SIZE, 8, GLX_BLUE_SIZE, 8, GLX_ALPHA_SIZE, 8, GLX_DEPTH_SIZE, 24, GLX_STENCIL_SIZE, 8, GLX_DOUBLEBUFFER, True, None };
            static const int fb_rgba24x16[]   = { GLX_RENDER_TYPE, GLX_RGBA_BIT, GLX_DRAWABLE_TYPE, GLX_WINDOW_BIT, GLX_X_VISUAL_TYPE, GLX_TRUE_COLOR, GLX_X_RENDERABLE, True, GLX_RED_SIZE, 8, GLX_GREEN_SIZE, 8, GLX_BLUE_SIZE, 8, GLX_ALPHA_SIZE, 8, GLX_DEPTH_SIZE, 16, GLX_STENCIL_SIZE, 8, GLX_DOUBLEBUFFER, True, None };
            static const int fb_rgb16x24[]   = { GLX_RENDER_TYPE, GLX_RGBA_BIT, GLX_DRAWABLE_TYPE, GLX_WINDOW_BIT, GLX_X_VISUAL_TYPE, GLX_TRUE_COLOR, GLX_X_RENDERABLE, True, GLX_RED_SIZE, 5, GLX_GREEN_SIZE, 6, GLX_BLUE_SIZE, 5, GLX_DEPTH_SIZE, 24, GLX_STENCIL_SIZE, 8, GLX_DOUBLEBUFFER, True, None };
            static const int fb_rgb16x16[]   = { GLX_RENDER_TYPE, GLX_RGBA_BIT, GLX_DRAWABLE_TYPE, GLX_WINDOW_BIT, GLX_X_VISUAL_TYPE, GLX_TRUE_COLOR, GLX_X_RENDERABLE, True, GLX_RED_SIZE, 5, GLX_GREEN_SIZE, 6, GLX_BLUE_SIZE, 5, GLX_DEPTH_SIZE, 16, GLX_STENCIL_SIZE, 8, GLX_DOUBLEBUFFER, True, None };
            static const int fb_rgb15x24[]   = { GLX_RENDER_TYPE, GLX_RGBA_BIT, GLX_DRAWABLE_TYPE, GLX_WINDOW_BIT, GLX_X_VISUAL_TYPE, GLX_TRUE_COLOR, GLX_X_RENDERABLE, True, GLX_RED_SIZE, 5, GLX_GREEN_SIZE, 5, GLX_BLUE_SIZE, 5, GLX_DEPTH_SIZE, 24, GLX_STENCIL_SIZE, 8, GLX_DOUBLEBUFFER, True, None };
            static const int fb_rgb15x16[]   = { GLX_RENDER_TYPE, GLX_RGBA_BIT, GLX_DRAWABLE_TYPE, GLX_WINDOW_BIT, GLX_X_VISUAL_TYPE, GLX_TRUE_COLOR, GLX_X_RENDERABLE, True, GLX_RED_SIZE, 5, GLX_GREEN_SIZE, 5, GLX_BLUE_SIZE, 5, GLX_DEPTH_SIZE, 16, GLX_STENCIL_SIZE, 8, GLX_DOUBLEBUFFER, True, None };

            static const int * const fb_params[] =
            {
                fb_rgba24x32,
                fb_rgba24x24,
                fb_rgba24x16,
                fb_rgb16x24,
                fb_rgb16x16,
                fb_rgb15x24,
                fb_rgb15x16,
                NULL
            };

            typedef struct glx_context_version_t
            {
                uint8_t major;
                uint8_t minor;
                uint32_t features;
            } glx_context_version_t;

            static const glx_context_version_t glx_context_versions[] =
            {
                { 3, 3, Context::LAYOUT_SUPPORT | Context::OPENGL_3_3_OR_ABOVE  },
                { 3, 0, Context::NO_FEATURES                                    },
            };

            typedef GLXContext (*glXCreateContextAttribsARBProc)(
                Display *dpy,
                GLXFBConfig config,
                GLXContext share_context,
                Bool direct,
                const int *attrib_list);

            static bool check_gl_extension(const char *list, const char *check)
            {
                if (list == NULL)
                    return false;

                const size_t len = strlen(check);

                while (true)
                {
                    const char *item = strstr(list, check);
                    if (item == NULL)
                        return false;
                    if ((item == list) || (item[-1] == ' '))
                    {
                        if ((item[len] == ' ') || (item[len] == '\0'))
                            return true;
                    }
                    list = &item[len];
                }
            }

            static GLXFBConfig choose_fb_config(Display *dpy, int screen)
            {
                GLXFBConfig result = NULL;
                int max_sample_buffers = -1;
                int max_samples = -1;
                const int max_multisampling = 8;

                for (const int * const *atts = fb_params; *atts != NULL; ++atts)
                {
                    // Get framebuffer configurations
                    int fbcount = 0;
                    GLXFBConfig* fb_list = glXChooseFBConfig(dpy, screen, *atts, &fbcount);
                    if ((fb_list == NULL) || (fbcount < 0))
                        continue;
                    lsp_finally { XFree(fb_list); };

                    // Scan for the best result
                    for (int i=0; i<fbcount; ++i)
                    {
                        GLXFBConfig fbc = fb_list[i];
                        int sample_buffers = 0;
                        int samples = 0;
                        ::glXGetFBConfigAttrib(dpy, fbc, GLX_SAMPLE_BUFFERS, &sample_buffers);
                        ::glXGetFBConfigAttrib(dpy, fbc, GLX_SAMPLES, &samples);
                        if (samples > max_multisampling)
                            continue;

                        if ((max_sample_buffers < 0) || ((sample_buffers >= max_sample_buffers) && (samples >= max_samples)))
                        {
                            result              = fbc;
                            max_sample_buffers  = sample_buffers;
                            max_samples         = samples;
                        }
                    }

                    // Check if we reached the desired result
                    if ((max_sample_buffers > 0) && (max_samples > 0))
                    {
                    #ifdef LSP_TRACE
                        int fbconfig_id = 0;
                        int red_size = 0;
                        int green_size = 0;
                        int blue_size = 0;
                        int alpha_size = 0;
                        int depth_size = 0;
                        int stencil_size = 0;

                        ::glXGetFBConfigAttrib(dpy, result, GLX_FBCONFIG_ID, &fbconfig_id);
                        ::glXGetFBConfigAttrib(dpy, result, GLX_RED_SIZE, &red_size);
                        ::glXGetFBConfigAttrib(dpy, result, GLX_GREEN_SIZE, &green_size);
                        ::glXGetFBConfigAttrib(dpy, result, GLX_BLUE_SIZE, &blue_size);
                        ::glXGetFBConfigAttrib(dpy, result, GLX_ALPHA_SIZE, &alpha_size);
                        ::glXGetFBConfigAttrib(dpy, result, GLX_DEPTH_SIZE, &depth_size);
                        ::glXGetFBConfigAttrib(dpy, result, GLX_STENCIL_SIZE, &stencil_size);

                        lsp_trace("Selected fb_config: id=0x%x, rgba={%d, %d, %d, %d}, depth=%d, stencil=%d, multisampling={%d, %d}",
                            fbconfig_id, red_size, green_size, blue_size, alpha_size, depth_size, stencil_size, max_sample_buffers, max_samples);
                    #endif /* LSP_TRACE */

                        return result;
                    }
                }

                return NULL;
            }

            static int stub_context_error_handler(Display *dpy, XErrorEvent *ev)
            {
                return 0;
            }

            static uint32_t test_features(const char *str)
            {
                uint32_t features   = Context::NO_FEATURES;
                if (check_gl_extension(str, "GL_ARB_texture_multisample"))
                    features               |= Context::TEXTURE_MULTISAMPLE;

                return features;
            }

            static uint32_t detect_features(const glx::vtbl_t *vtbl)
            {
                uint32_t features   = Context::NO_FEATURES;

                const char *extensions = reinterpret_cast<const char *>(vtbl->glGetString(GL_EXTENSIONS));
                lsp_gl_trace("OpenGL extensions: %s", extensions);
                features               |= test_features(extensions);

                GLint num_extensions = 0;
                vtbl->glGetIntegerv(GL_NUM_EXTENSIONS, &num_extensions);
                for (GLint i = 0; i<num_extensions; ++i)
                {
                    extensions              = reinterpret_cast<const char *>(vtbl->glGetStringi(GL_EXTENSIONS, i));
                    features               |= test_features(extensions);

                    lsp_gl_trace("%s", extensions);
                }

                return features;
            }

            void Context::destroy(program_t *prg)
            {
                if (prg == NULL)
                    return;

                if (prg->nFlags & PF_PROGRAM)
                {
                    pVtbl->glDeleteProgram(prg->nProgramId);
                    lsp_gl_trace("glDeleteProgram(%d)", prg->nProgramId);
                }
                if (prg->nFlags & PF_VERTEX)
                {
                    pVtbl->glDeleteShader(prg->nVertexId);
                    lsp_gl_trace("glDeleteShader(%d)", prg->nVertexId);
                }
                if (prg->nFlags & PF_FRAGMENT)
                {
                    pVtbl->glDeleteShader(prg->nFragmentId);
                    lsp_gl_trace("glDeleteShader(%d)", prg->nFragmentId);
                }

                free(prg);
            }

            uint32_t Context::multisample() const
            {
                return ((nFeatures & (FEATURES_INITIALIZED | TEXTURE_MULTISAMPLE)) == (FEATURES_INITIALIZED | TEXTURE_MULTISAMPLE)) ? nMaxMultisample : 0;
            }

            Context::Context(::Display *dpy, ::GLXContext ctx, vtbl_t *vtbl, uint32_t features, int max_multisample)
                : IContext(vtbl)
            {
                pDisplay        = dpy;
                hContext        = ctx;
                pDrawable       = NULL;
                nFeatures       = features & ~FEATURES_INITIALIZED;
                nMaxMultisample = lsp_max(max_multisample, 0);

                lsp_gl_trace("Created GLX context ptr=%p", this);
            }

            Context::~Context()
            {
                if (pDrawable != NULL)
                    lsp_error("Non-NULL drawable, need to explicitly call deactivate() before destructing context");
                if (hContext != NULL)
                    lsp_error("Non-NULL context, need to explicitly call destroy() before destructing context");

                lsp_gl_trace("Destroyed GLX context ptr=%p", this);
            }

            void Context::destroy()
            {
                // Ensure that context is present, the drawable is already unbound after the rendering
                if (hContext != NULL)
                {
                    // Call parent class for destroy
                    IContext::destroy();

                    // Destroy shaders and programs
                    for (size_t i=0, n=vPrograms.size(); i<n; ++i)
                        destroy(vPrograms.uget(i));
                    vPrograms.flush();
                }

                // Release drawable
                gl::safe_release(pDrawable);

                // Destroy display and GLX context
                if (pDisplay != NULL)
                {
                    if (hContext != NULL)
                    {
                        lsp_gl_trace("glXDestroyContext(%p)", hContext);
                        ::glXDestroyContext(pDisplay, hContext);
                        hContext        = NULL;
                    }

                    lsp_gl_trace("XCloseDisplay(%p)", pDisplay);
                    ::XCloseDisplay(pDisplay);
                    pDisplay        = NULL;
                }
            }

            status_t Context::activate(ws::IDrawable * drawable)
            {
                if (hContext == NULL)
                    return STATUS_BAD_STATE;

                // Check if we need to re-bind context
                x11::X11Drawable * const x11drawable = static_cast<x11::X11Drawable *>(drawable);
                const ::Window window = x11drawable->x11window();
                if (window == None)
                    return STATUS_INVALID_UID;

                // Update context binding if Drawable has changed
                if (pDrawable == x11drawable)
                    return STATUS_OK;

                gl::safe_release(pDrawable);
                if (!::glXMakeContextCurrent(pDisplay, window, window, hContext))
                    return STATUS_UNKNOWN_ERR;

                pDrawable   = gl::safe_acquire(x11drawable);

                // Check if we need to detect features
                if (!(nFeatures & FEATURES_INITIALIZED))
                {
                    const glx::vtbl_t *vtbl = static_cast<const glx::vtbl_t *>(pVtbl);
                    nFeatures              |= detect_features(vtbl) | FEATURES_INITIALIZED;
                }

                return STATUS_OK;
            }

            void Context::deactivate()
            {
                gl::IContext::deactivate();

                // Unbind the drawable: the window can be destroyed at any moment after the rendering
                // is complete, the context should not stay bound to the destroyed window
                if (pDrawable == NULL)
                    return;

                ::glXMakeContextCurrent(pDisplay, None, None, NULL);
                ::XSync(pDisplay, False);
                gl::safe_release(pDrawable);
            }

            size_t Context::width() const
            {
                unsigned int width = 0;
                if (pDrawable != NULL)
                    ::glXQueryDrawable(pDisplay, pDrawable->x11window(), GLX_WIDTH, &width);
                return width;
            }

            size_t Context::height() const
            {
                unsigned int height = 0;
                if (pDrawable != NULL)
                    ::glXQueryDrawable(pDisplay, pDrawable->x11window(), GLX_HEIGHT, &height);
                return height;
            }

            void Context::swap_buffers(size_t width, size_t height)
            {
                if (pDrawable == NULL)
                    return;

//                pVtbl->glReadBuffer(GL_BACK);
//                pVtbl->glDrawBuffer(GL_FRONT);
//                pVtbl->glBlitFramebuffer(
//                    0, 0, width, height,
//                    0, 0, width, height,
//                    GL_COLOR_BUFFER_BIT, GL_NEAREST);
                pVtbl->glFlush();

                // Swap buffers using GLX context
                XErrorHandler old = ::XSetErrorHandler(stub_context_error_handler);
                lsp_finally { ::XSetErrorHandler(old); };

                ::glXSwapBuffers(pDisplay, pDrawable->x11window());
            }

            const char *Context::vertex_shader(gl::program_t program_id)
            {
                switch (program_id)
                {
                    case gl::GEOMETRY: return glx::geometry_vertex_shader;
                    case gl::STENCIL: return glx::stencil_vertex_shader;
                    default: break;
                }
                return NULL;
            }

            const char *Context::fragment_shader(gl::program_t program_id)
            {
                switch (program_id)
                {
                    case gl::GEOMETRY: return glx::geometry_fragment_shader;
                    case gl::STENCIL: return glx::stencil_fragment_shader;
                    default: break;
                }
                return NULL;
            }

            GLint Context::attribute_location(gl::program_t program, gl::attribute_t attribute)
            {
                // If we support layouts, then just return index of the binding
                if (nFeatures & LAYOUT_SUPPORT)
                {
                    switch (program)
                    {
                        case gl::GEOMETRY:
                        {
                            switch (attribute)
                            {
                                case gl::VERTEX_COORDS: return 0;
                                case gl::TEXTURE_COORDS: return 1;
                                case gl::COMMAND_BUFFER: return 2;
                                default: break;
                            }
                        }
                        break;

                        case gl::STENCIL:
                        {
                            switch (attribute)
                            {
                                case gl::VERTEX_COORDS: return 0;
                                default: break;
                            }
                        }
                        break;

                        default: break;
                    }

                    return -STATUS_NOT_FOUND;
                }

                // Otherwise resolve shader parameter by name
                const size_t index = size_t(program);
                program_t * const prog = vPrograms.get(index);
                if (prog == NULL)
                    return -STATUS_BAD_STATE;

                const char *name = NULL;
                switch (attribute)
                {
                    case gl::VERTEX_COORDS:     name = "a_vertex"; break;
                    case gl::TEXTURE_COORDS:    name = "a_texcoord"; break;
                    case gl::COMMAND_BUFFER:    name = "a_command"; break;
                    default: return -STATUS_INVALID_VALUE;
                }

                const GLint result = pVtbl->glGetAttribLocation(prog->nProgramId, name);
                return (result >= 0) ? result : -STATUS_NOT_FOUND;
            }

            bool Context::check_gl_error(const char *context)
            {
                size_t count = 0;
                while (true)
                {
                    const GLenum error = pVtbl->glGetError();
                    if (error == GL_NO_ERROR)
                        return count > 0;

                    lsp_error("OpenGL error while performing operation '%s': code=0x%x", context, int(error));
                    ++count;
                }
            }

            bool Context::check_compile_status(const char *context, GLenum id, compile_status_t type)
            {
                int success;
                constexpr size_t MESSAGE_SIZE = 8192;

                if (type == SHADER)
                {
                    pVtbl->glGetShaderiv(id, GL_COMPILE_STATUS, &success);
                    if (success)
                        return false;

                    char * const log = new char[MESSAGE_SIZE];
                    if (log == NULL)
                    {
                        lsp_error("Not enough memory to display OpenGL error");
                        return true;
                    }
                    lsp_finally { delete[] log; };

                    pVtbl->glGetShaderInfoLog(id, MESSAGE_SIZE, NULL, log);
                    lsp_error("OpenGL error while performing operation '%s':\n%s", context, log);
                    return true;
                }
                else if (type == PROGRAM)
                {
                    pVtbl->glGetProgramiv(id, GL_LINK_STATUS, &success);
                    if (success)
                        return false;

                    char * const log = new char[MESSAGE_SIZE];
                    if (log == NULL)
                    {
                        lsp_error("Not enough memory to display OpenGL error");
                        return true;
                    }
                    lsp_finally { delete[] log; };

                    pVtbl->glGetProgramInfoLog(id, MESSAGE_SIZE, NULL, log);
                    lsp_error("OpenGL error while performing operation '%s':\n%s", context, log);
                    return true;
                }

                return false;
            }

            bool Context::make_shader(LSPString &dst, const char *text) const
            {
                const char *version = (nFeatures & OPENGL_3_3_OR_ABOVE) ? "#version 330 core\n\n" : "#version 140\n\n";
                if (!dst.append_ascii(version))
                    return false;

                if (nFeatures & LAYOUT_SUPPORT)
                {
                    if (!dst.append_ascii("#define USE_LAYOUTS\n"))
                        return false;
                }
                if (nFeatures & TEXTURE_MULTISAMPLE)
                {
                    if (!dst.append_ascii("#define USE_TEXTURE_MULTISAMPLE\n"))
                        return false;
                    if (!dst.append_ascii("#extension GL_ARB_texture_multisample : enable\n"))
                        return false;
                }

                if (!dst.append('\n'))
                    return false;

                return dst.append_ascii(text);
            }

            status_t Context::program(size_t *id, gl::program_t program)
            {
                // Check that program has successfully been compiled
                const size_t index = size_t(program);
                program_t *prog = vPrograms.get(index);
                if (prog != NULL)
                {
                    *id = prog->nProgramId;
                    return STATUS_OK;
                }

                // Obtain source code for shaders
                const char * const vertex  = vertex_shader(program);
                if (vertex == NULL)
                {
                    lsp_error("Vertex shader not defined for program id=%d", int(index));
                    return STATUS_BAD_STATE;
                }
                LSPString vertex_code;
                if (!make_shader(vertex_code, vertex))
                    return STATUS_NO_MEM;

                const char * const fragment= fragment_shader(program);
                if (fragment == NULL)
                {
                    lsp_error("Fragment shader not defined for program id=%d", int(index));
                    return STATUS_BAD_STATE;
                }
                LSPString fragment_code;
                if (!make_shader(fragment_code, fragment))
                    return STATUS_NO_MEM;

                // Create new program
                program_t *prg  = static_cast<program_t *>(malloc(sizeof(program_t)));
                if (prg == NULL)
                    return STATUS_NO_MEM;

                prg->nVertexId  = 0;
                prg->nFragmentId= 0;
                prg->nProgramId = 0;
                prg->nFlags     = 0;
                lsp_finally { destroy(prg); };

                // Compile vertex shader
                if ((prg->nVertexId = pVtbl->glCreateShader(GL_VERTEX_SHADER)) == GL_NONE)
                {
                    check_gl_error("create vertex shader");
                    return STATUS_UNKNOWN_ERR;
                }
                lsp_gl_trace("glCreateShader(%d)", int(prg->nVertexId));
                prg->nFlags    |= PF_VERTEX;

                const char *vertex_source = vertex_code.get_ascii();
                pVtbl->glShaderSource(prg->nVertexId, 1, &vertex_source, NULL);
                pVtbl->glCompileShader(prg->nVertexId);
                if (check_compile_status("compile vertex shader", prg->nVertexId, SHADER))
                {
                    lsp_trace("Vertex shader:\n%s", vertex_source);
                    check_gl_error("compile vertex shader");
                    return STATUS_UNKNOWN_ERR;
                }

                // Compile fragment shader
                if ((prg->nFragmentId = pVtbl->glCreateShader(GL_FRAGMENT_SHADER)) == GL_NONE)
                {
                    check_gl_error("create fragment shader");
                    return STATUS_UNKNOWN_ERR;
                }
                lsp_gl_trace("glCreateShader(%d)", int(prg->nFragmentId));
                prg->nFlags    |= PF_FRAGMENT;

                const char *fragment_source = fragment_code.get_ascii();
                pVtbl->glShaderSource(prg->nFragmentId, 1, &fragment_source, NULL);
                pVtbl->glCompileShader(prg->nFragmentId);
                if (check_compile_status("compile fragment shader", prg->nFragmentId, SHADER))
                {
                    lsp_trace("Fragment shader:\n%s", fragment_source);
                    check_gl_error("compile fragment shader");
                    return STATUS_UNKNOWN_ERR;
                }

                // Link program
                if ((prg->nProgramId = pVtbl->glCreateProgram()) == GL_NONE)
                {
                    check_gl_error("create program");
                    return STATUS_UNKNOWN_ERR;
                }
                lsp_gl_trace("glCreateProgram(%d)", int(prg->nFragmentId));
                prg->nFlags    |= PF_PROGRAM;
                pVtbl->glAttachShader(prg->nProgramId, prg->nVertexId);
                pVtbl->glAttachShader(prg->nProgramId, prg->nFragmentId);
                pVtbl->glLinkProgram(prg->nProgramId);
                if (check_compile_status("link program", prg->nProgramId, PROGRAM))
                {
                    lsp_trace("Vertex shader:\n%s", vertex_source);
                    lsp_trace("Fragment shader:\n%s", fragment_source);
                    check_gl_error("link program");
                    return STATUS_UNKNOWN_ERR;
                }

                // Now we can delete compiled shaders
                pVtbl->glDeleteShader(prg->nVertexId);
                lsp_gl_trace("glDeleteShader(%d)", int(prg->nVertexId));
                prg->nFlags    &= ~PF_VERTEX;

                pVtbl->glDeleteShader(prg->nFragmentId);
                lsp_gl_trace("glDeleteShader(%d)", int(prg->nFragmentId));
                prg->nFlags    &= ~PF_FRAGMENT;

                // Add program to list
                const ssize_t count  = index + 1 - vPrograms.size();
                if (count > 0)
                {
                    program_t **ptr     = vPrograms.append_n(count);
                    if (ptr == NULL)
                        return STATUS_NO_MEM;
                    for (size_t i=0; i<size_t(count); ++i)
                        ptr[i]              = NULL;
                }
                if (!vPrograms.set(index, prg))
                    return STATUS_UNKNOWN_ERR;

                prog            = release_ptr(prg);
                *id             = prog->nProgramId;

                return STATUS_OK;
            }

            gl::IContext *create_context(const char *display_name)
            {
                // Init threads
                ::XInitThreads();

                // Open display
                ::Display *dpy = ::XOpenDisplay(display_name);
                if (dpy == NULL)
                {
                    lsp_warn("Could not connect to display '%s'", (display_name != NULL) ? display_name : "");
                    return NULL;
                }
                lsp_finally {
                    if (dpy != NULL)
                        ::XCloseDisplay(dpy);
                };

                // Query extensions
                const int screen = DefaultScreen(dpy);
                const char * const extensions = glXQueryExtensionsString(dpy, screen);
                lsp_trace("GLX extensions: %s", extensions);
                if (!check_gl_extension(extensions, "GLX_ARB_create_context"))
                    lsp_warn("GLX_ARB_create_context not supported");

                // Create virtual table
                glx::vtbl_t *vtbl       = glx::create_vtbl();
                if (vtbl == NULL)
                {
                    lsp_trace("Could not obtain vtbl for OpenGL calls");
                    return NULL;
                }
                lsp_finally {
                    if (vtbl != NULL)
                        free(vtbl);
                };
                if (vtbl->glXCreateContextAttribsARB == NULL)
                {
                    lsp_trace("No glXCreateContextAttribsARB implementation");
                    return NULL;
                }

                // Choose FBConfig
                GLXFBConfig fb_config = choose_fb_config(dpy, screen);
                if (fb_config == NULL)
                {
                    lsp_trace("Could not select matching FB config");
                    return NULL;
                }

                // Try to create OpenGL 3.0+ context
                GLXContext ctx = NULL;
                int glx_context_attribs[] =
                {
                    GLX_CONTEXT_MAJOR_VERSION_ARB, 0,
                    GLX_CONTEXT_MINOR_VERSION_ARB, 0,
                    None
                };

                const glx_context_version_t *version = NULL;
                int max_multisampling = 0;
                for (size_t direct=0; (ctx == NULL) && (direct < 2); ++direct)
                {
                    for (size_t i=0; (ctx == NULL) && (i < sizeof(glx_context_versions) / sizeof(glx_context_version_t)); ++i)
                    {
                        version                 = &glx_context_versions[i];
                        glx_context_attribs[1]  = version->major;
                        glx_context_attribs[3]  = version->minor;

                        XErrorHandler old = ::XSetErrorHandler(stub_context_error_handler);
                        lsp_finally { ::XSetErrorHandler(old); };

                        ctx = vtbl->glXCreateContextAttribsARB(dpy, fb_config, 0, (direct == 0) ? GL_TRUE : GL_FALSE, glx_context_attribs);
                    }
                }

                // If we could not create OpenGL context, return NULL
                if (ctx == NULL)
                {
                    lsp_trace("Could not create OpenGL context");
                    return NULL;
                }
                lsp_finally {
                    if (ctx != NULL)
                        ::glXDestroyContext(dpy, ctx);
                };

                lsp_gl_trace("glXCreateContext(%p)", ctx);

                // Wrap the created context with context wrapper
                glXGetFBConfigAttrib(dpy, fb_config, GLX_SAMPLES, &max_multisampling);
                glx::Context *glx_ctx = new glx::Context(dpy, ctx, vtbl, version->features, max_multisampling);
                if (glx_ctx == NULL)
                {
                    lsp_trace("Could not allocate glx::Context");
                    return NULL;
                }

                // Release tracked pointers
                ctx             = NULL;
                vtbl            = NULL;
                dpy             = NULL;

                return glx_ctx;
            }
        } /* namespace glx */
    } /* namespace ws */
} /* namespace lsp */

#endif /* LSP_PLUGINS_USE_OPENGL_GLX */


