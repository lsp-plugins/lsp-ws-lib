/*
 * Copyright (C) 2026 Linux Studio Plugins Project <https://lsp-plug.in/>
 *           (C) 2026 Vladimir Sadovnikov <sadko4u@gmail.com>
 *           (C) 2025 Marvin Edeler <marvin.edeler@gmail.com>
 *
 * This file is part of lsp-ws-lib
 * Created on: 9 June 2025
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

#ifndef PRIVATE_COCOA_COCOADISPLAY_H_
#define PRIVATE_COCOA_COCOADISPLAY_H_

#include <lsp-plug.in/ws/version.h>

#include <lsp-plug.in/common/types.h>

#ifdef PLATFORM_MACOSX

#include <lsp-plug.in/ws/IDisplay.h>
#include <lsp-plug.in/ws/IWindow.h>
#include <private/cocoa/fwd_defs.h>
#include <private/freetype/FontManager.h>

namespace lsp
{
    namespace ws
    {
        namespace ft
        {
            class FontManager;
        }
        namespace cocoa
        {
            class CocoaWindow;
            
            struct event_ptr;
            struct window_ptr;

            class LSP_HIDDEN_MODIFIER CocoaDisplay: public IDisplay
            {
                private:
                    friend class CocoaWindow;
                    size_t                      titleHeight;
                    size_t                      borderWidth;
                    bool                        standaloneApp;
                    volatile bool               bExit;                      // Indicator that forces to leave the main loop
                    volatile timestamp_t        nLastIdleCall;              // The time of last idle call
                    lltl::parray<CocoaWindow>   sTargets;                   // Targets for event delivery
                    lltl::parray<CocoaWindow>   vWindows;                   // All registered windows
                    lltl::parray<CocoaWindow>   vGrab[__GRAB_TOTAL];        // Windows currently grabbing events, per group
                    void                       *pGrabMonitor;               // NSEvent local monitor token (id), nil when no grabs
                    void                       *pIterationTimer;            // NSTimer * driving redraws from the run loop (see init())
                    void                       *pIterationTimerProxy;       // LSPDisplayTimerProxy * (target proxy with raw back-pointer)
                    size_t                      lastMouseButton;
                    CocoaWindow                *pDragTarget;     // window that received mouseDown until matching mouseUp
                
                #ifdef USE_LIBFREETYPE
                    ft::FontManager             sFontManager;
                #endif /* USE_LIBFREETYPE */
                    ISurface                   *pEstimation;        // Estimation surface

                protected:
                    virtual bool                r3d_backend_supported(const r3d::backend_metadata_t *meta) override;
                    void                        get_enviroment_frame_sizes();
                    status_t                    do_main_iteration(timestamp_t ts);
                    status_t                    process_iteration(timestamp_t ts);
                    CocoaWindow                *find_window(const nswindow_t & wnd);
                    void                        install_grab_monitor();
                    void                        uninstall_grab_monitor();
                    // event is an NSEvent*; void* keeps the header
                    // includable from C++ translation units.
                    bool                        dispatch_grabbed_event(void *event);
                    CocoaWindow                *find_topmost_grab_window();

                public:
                    // Called from the NSRunLoop-scheduled 60 Hz iteration timer.
                    // Public so the Objective-C proxy can invoke it.
                    void                        tick_redraw();
                
                public:
                    // Main loop management
                    virtual status_t            main() override;
                    virtual status_t            process_pending_events() override;
                    virtual status_t            main_iteration() override;
                    virtual void                quit_main() override;
                    virtual status_t            wait_events(wssize_t millis) override;

                    explicit CocoaDisplay();
                    virtual ~CocoaDisplay() override;

                    virtual status_t            init(int argc, const char **argv) override;
                    virtual void                destroy() override;

                    // Window management
                    virtual IWindow            *create_window() override;
                    virtual IWindow            *create_window(size_t screen) override;
                    virtual IWindow            *create_window(void *handle) override;

                    // Grab management (used by popup widgets to close on outside-click)
                    status_t                    grab_events(CocoaWindow *wnd, grab_t group);
                    status_t                    ungrab_events(CocoaWindow *wnd);
                    bool                        is_grabbing_events(const CocoaWindow *wnd) const;

                    // Monitor management
                    virtual const MonitorInfo  *enum_monitors(size_t *count) override;
                    virtual status_t            work_area_geometry(ws::rectangle_t *r) override;

                    // Screen and monitor management
                    //virtual size_t              screens() override;
                    //virtual size_t              default_screen() override;
                    virtual status_t            screen_size(size_t screen, ssize_t *w, ssize_t *h) override;

                    virtual status_t            add_font(const char *name, io::IInStream *is) override;
                    virtual status_t            add_font_alias(const char *name, const char *alias) override;
                    virtual status_t            remove_font(const char *name) override;
                    virtual void                remove_all_fonts() override;

                    virtual bool                get_font_parameters(const Font &f, font_parameters_t *fp) override;
                    virtual bool                get_text_parameters(const Font &f, text_parameters_t *tp, const char *text) override;
                    virtual bool                get_text_parameters(const Font &f, text_parameters_t *tp, const LSPString *text, ssize_t first, ssize_t last) override;

                    bool                        add_window(CocoaWindow *wnd);
                    bool                        remove_window(CocoaWindow *wnd);

                    status_t                    get_pointer_location(size_t *screen, ssize_t *left, ssize_t *top) override;
                    ft::FontManager            *font_manager();

                    size_t                      get_window_title_height();
                    size_t                      get_window_border_width();
                    void                        handle_event(const nsevent_t & event);
                    
            };
        } /* namespace cocoa */
    } /* namespace ws */
} /* namespace lsp */


#endif /* PLATFORM_MACOSX */

#endif /* COCOAWINDOW_H */
