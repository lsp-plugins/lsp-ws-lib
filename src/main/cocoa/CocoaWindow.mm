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


#include <lsp-plug.in/common/types.h>

#ifdef PLATFORM_MACOSX

#import <Cocoa/Cocoa.h>

#include <lsp-plug.in/common/alloc.h>
#include <lsp-plug.in/common/debug.h>
#include <lsp-plug.in/common/new.h>
#include <lsp-plug.in/io/charset.h>
#include <lsp-plug.in/io/OutMemoryStream.h>
#include <lsp-plug.in/stdlib/math.h>
#include <lsp-plug.in/stdlib/string.h>
#include <lsp-plug.in/runtime/system.h>

#include <lsp-plug.in/ws/IDisplay.h>
#include <lsp-plug.in/ws/IWindow.h>

#include <private/cocoa/CocoaDisplay.h>
#include <private/cocoa/CocoaWindow.h>
#include <private/cocoa/CocoaCairoSurface.h>
#include <private/cocoa/CocoaCairoView.h>

#include <cairo.h>
#include <cairo-quartz.h>

#include <thread>
#include <chrono>

namespace lsp
{
    namespace ws
    {
        namespace cocoa
        {
            
            CocoaWindow::CocoaWindow(CocoaDisplay *dpy, NSView *view, IEventHandler *handler, bool wrapper): ws::IWindow(dpy, handler)
            {
                lsp_trace("%zu", wrapper);

                pCocoaDisplay = dpy;
               
                nActions                = WA_SINGLE;
                enPointer               = MP_DEFAULT;
                enState                 = WS_NORMAL;

                bWrapper                = wrapper;
                pCocoaParentView        = NULL;

                if (bWrapper) {
                    pCocoaParentView = view;
                    pCocoaWindow = [view window];
                }

                sSize.nLeft             = 0;
                sSize.nTop              = 0;
                sSize.nWidth            = 320;
                sSize.nHeight           = 320;

                sConstraints.nMinWidth  = -1;
                sConstraints.nMinHeight = -1;
                sConstraints.nMaxWidth  = -1;
                sConstraints.nMaxHeight = -1;
                sConstraints.nPreWidth  = -1;
                sConstraints.nPreHeight = -1;

                windowObserverTokens = [[NSMutableArray alloc] init];
                viewObserverTokens = [[NSMutableArray alloc] init];
                pParentFrameToken = nil;
            }

            CocoaWindow::~CocoaWindow()
            {
                pCocoaDisplay   = NULL;
                pCocoaWindow    = NULL;
            }

            status_t CocoaWindow::init()
            {
                // Initialize parent class
                status_t res = IWindow::init();
                if (res != STATUS_OK)
                    return res;

                if (!bWrapper)
                {
                    ssize_t screenWidth, screenHeight;
                    pCocoaDisplay->screen_size(0, &screenWidth, &screenHeight);
                    // Content rect only — initWithContentRect derives the frame from
                    // the style mask. Inflating the height by the title height here
                    // made the content taller than requested by exactly the title bar.
                    NSRect frame = NSMakeRect(sSize.nLeft, screenHeight - sSize.nTop - sSize.nHeight, sSize.nWidth, sSize.nHeight);

                    // Create a window
                    NSWindow *window = [[NSWindow alloc]
                                                initWithContentRect:frame
                                                styleMask:(NSWindowStyleMaskTitled |
                                                            NSWindowStyleMaskClosable |
                                                            NSWindowStyleMaskResizable)
                                                backing:NSBackingStoreBuffered
                                                defer:NO];

                    pCocoaWindow = window;
                    [pCocoaWindow setBackgroundColor:[NSColor blackColor]];
                    [pCocoaWindow setIsVisible:NO];

                    // Create a cocoa view and set it to window
                    CocoaCairoView *view = [[CocoaCairoView alloc] initWithFrame:frame];
                    view.display = pCocoaDisplay;
                    pCocoaView = view;
                    [pCocoaWindow setContentView:pCocoaView];
                    [pCocoaWindow setReleasedWhenClosed:NO];
                    [pCocoaView setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
                    [pCocoaView registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
                    [pCocoaWindow makeFirstResponder:pCocoaView];
                    
                    set_border_style(BS_SIZEABLE);
                    set_window_actions(WA_ALL);
                    init_notification_center(pCocoaWindow);
                    init_notification_center(pCocoaView);
                }
                else
                {
                    NSView *host = (pCocoaParentView != NULL) ? pCocoaParentView : [pCocoaWindow contentView];
                    CocoaCairoView *wrapperView = [[CocoaCairoView alloc] initWithFrame:[host bounds]];
                    [host addSubview:wrapperView positioned:NSWindowAbove relativeTo:nil];
                    wrapperView.display = pCocoaDisplay;
                    pCocoaView = wrapperView;
                    [pCocoaView setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
                    [pCocoaWindow makeFirstResponder:pCocoaView];
                    
                    init_notification_center(pCocoaView);
                }

                
                set_mouse_pointer(MP_DEFAULT);
                bInvalidate = true;

                return STATUS_OK;
            }

            void CocoaWindow::init_notification_center(NSWindow *window)
            {
                NSNotificationCenter* center = [NSNotificationCenter defaultCenter];

                id didBecomeKeyNotificationToken = [center addObserverForName:NSWindowDidBecomeKeyNotification
                                    object:window
                                    queue:[NSOperationQueue mainQueue]
                                    usingBlock:^(NSNotification *note) {
                                        lsp_trace("UIE_FOCUS_IN");
                                        event_t ue;
                                        init_event(&ue);
                                        ue.nType       = UIE_FOCUS_IN;
                                        handle_event(&ue);
                                    }];
                [windowObserverTokens addObject:didBecomeKeyNotificationToken];

                id didResignKeyNotificationToken = [center addObserverForName:NSWindowDidResignKeyNotification
                                    object:window
                                    queue:[NSOperationQueue mainQueue]
                                    usingBlock:^(NSNotification *note) {
                                        lsp_trace("UIE_FOCUS_OUT");
                                        event_t ue;
                                        init_event(&ue);
                                        ue.nType       = UIE_FOCUS_OUT;
                                        handle_event(&ue);
                                    }];
                [windowObserverTokens addObject:didResignKeyNotificationToken];

                id didMiniaturizeNotificationToken = [center addObserverForName:NSWindowDidMiniaturizeNotification
                                    object:window
                                    queue:[NSOperationQueue mainQueue]
                                    usingBlock:^(NSNotification *note) {
                                        lsp_trace("UIE_HIDE");
                                        event_t ue;
                                        init_event(&ue);
                                        ue.nType       = UIE_HIDE;
                                        handle_event(&ue);
                                    }];
                [windowObserverTokens addObject:didMiniaturizeNotificationToken];

                id didDeminiaturizeNotificationToken = [center addObserverForName:NSWindowDidDeminiaturizeNotification
                                    object:window
                                    queue:[NSOperationQueue mainQueue]
                                    usingBlock:^(NSNotification *note) {
                                        lsp_trace("UIE_SHOW");
                                        event_t ue;
                                        init_event(&ue);
                                        ue.nType       = UIE_SHOW;
                                        handle_event(&ue);
                                    }];
                [windowObserverTokens addObject:didDeminiaturizeNotificationToken];

                id willCloseNotificationToken = [center addObserverForName:NSWindowWillCloseNotification
                                    object:window
                                    queue:[NSOperationQueue mainQueue]
                                    usingBlock:^(NSNotification *note) {
                                        lsp_trace("UIE_CLOSE");
                                        event_t ue;
                                        init_event(&ue);
                                        ue.nType       = UIE_CLOSE;
                                        handle_event(&ue);
                                    }];
                [windowObserverTokens addObject:willCloseNotificationToken];

                id dragEnterToken = [center addObserverForName:@"DragEnter"
                                    object:window
                                    queue:[NSOperationQueue mainQueue]
                                    usingBlock:^(NSNotification *note) {
                                        lsp_trace("UIE_DRAG_ENTER");
                                        event_t ue;
                                        init_event(&ue);
                                        ue.nType       = UIE_DRAG_ENTER;
                                        handle_event(&ue);
                                    }];
                [windowObserverTokens addObject:dragEnterToken];

                id dragExitToken = [center addObserverForName:@"DragExit"
                                    object:window
                                    queue:[NSOperationQueue mainQueue]
                                    usingBlock:^(NSNotification *note) {
                                        lsp_trace("UIE_DRAG_LEAVE");
                                        event_t ue;
                                        init_event(&ue);
                                        ue.nType       = UIE_DRAG_LEAVE;
                                        handle_event(&ue);
                                    }];
                [windowObserverTokens addObject:dragExitToken];

                //TODO: implement all notification events
                
                id didResizeNotificationToken = [center addObserverForName:NSWindowDidResizeNotification
                                    object:window
                                    queue:[NSOperationQueue mainQueue]
                                    usingBlock:^(NSNotification *note) {
                                        ssize_t screenWidth, screenHeight;
                                        pCocoaDisplay->screen_size(0, &screenWidth, &screenHeight);
                                        NSWindow *nsWindow = note.object;
                                        NSRect wFrame = [nsWindow frame];
                                        NSRect cFrame = [[nsWindow contentView] frame];
                                        event_t ue;
                                        init_event(&ue);
                                        ue.nType       = UIE_RESIZE;
                                        ue.nTop        = screenHeight - wFrame.origin.y - cFrame.size.height;
                                        ue.nLeft       = wFrame.origin.x;
                                        ue.nWidth      = cFrame.size.width;
                                        ue.nHeight     = cFrame.size.height;
                                        lsp_trace("UIE_RESIZE: {l=%d, t=%d, w=%d, h=%d}", int(ue.nLeft), int(ue.nTop), int(ue.nWidth), int(ue.nHeight));
                                        handle_event(&ue);
                                    }];
                [windowObserverTokens addObject:didResizeNotificationToken];
            }

            void CocoaWindow::init_notification_center(CocoaCairoView *view)
            {
                NSNotificationCenter* center = [NSNotificationCenter defaultCenter];

                id redrawRequestToken = [center addObserverForName:@"RedrawRequest"
                                    object:view
                                    queue:[NSOperationQueue mainQueue]
                                    usingBlock:^(NSNotification *note) {
                                        if (bInvalidate) {
                                            event_t ue;
                                            init_event(&ue);
                                            ue.nType       = UIE_REDRAW;
                                            handle_event(&ue);
                                            bInvalidate = false;
                                        }
                                    }];
                [viewObserverTokens addObject:redrawRequestToken];

            }

            void CocoaWindow::destroy()
            {
                if (pParentFrameToken != nil)
                {
                    [[NSNotificationCenter defaultCenter] removeObserver:pParentFrameToken];
                    [pParentFrameToken release];
                    pParentFrameToken = nil;
                }

                if (bWrapper)
                {
                    for (id token in viewObserverTokens)
                    {
                        [[NSNotificationCenter defaultCenter] removeObserver:token];
                    }
                    [[NSNotificationCenter defaultCenter] removeObserver:pCocoaView];
                    [viewObserverTokens removeAllObjects];
                }
                else
                {
                    for (id token in windowObserverTokens)
                    {
                        [[NSNotificationCenter defaultCenter] removeObserver:token];
                    }
                    [[NSNotificationCenter defaultCenter] removeObserver:pCocoaWindow];
                    [windowObserverTokens removeAllObjects];
                }

                if ([pCocoaView superview])
                {
                    [pCocoaView removeFromSuperview];
                    [pCocoaView release];
                    pCocoaView = NULL;
                }
                    
                hide();
                drop_surface();

                // Surface related
                if (pSurface != NULL)
                {
                    pSurface->destroy();
                    delete pSurface;
                    pSurface = NULL;
                }

                if (pCocoaDisplay != NULL)  
                    pCocoaDisplay->vWindows.qpremove(this);
                
                if (!bWrapper && pCocoaWindow != NULL) {
                    [pCocoaWindow close];
                    [pCocoaWindow release];
                    pCocoaWindow = NULL;
                }
                
                pCocoaDisplay = NULL;
                IWindow::destroy();
            }

            NSWindow *CocoaWindow::nswindow() const
            {
                return pCocoaWindow;
            }

            ISurface *CocoaWindow::create_surface(CocoaDisplay *display, CocoaCairoView *view, size_t width, size_t height)
            {
                ISurface *result = NULL;

                if (result == NULL)
                {
                    
                    result = new CocoaCairoSurface(display, view, width, height);
                    if (result != NULL)
                        lsp_trace("Using CocoaCairoSurface ptr=%p", result);
                }
                return result;
            }

            // Triggers redraw from app and tests
            status_t CocoaWindow::invalidate()
            {
                if (pSurface == NULL)
                    return STATUS_BAD_STATE;

                bInvalidate = true;

                return STATUS_OK;
            }

            status_t CocoaWindow::set_parent(void *parent)
            {
                NSView *hostView = (__bridge NSView *)parent;
                if (pCocoaView == nil)
                    return STATUS_BAD_STATE;

                // Drop the frame observer of the previous host slot view (if any)
                if (pParentFrameToken != nil)
                {
                    [[NSNotificationCenter defaultCenter] removeObserver:pParentFrameToken];
                    [pParentFrameToken release];
                    pParentFrameToken = nil;
                }

                if (hostView != nil)
                {
                    if (pCocoaWindow != nil)
                        [pCocoaWindow orderOut:nil];

                    if ([pCocoaView superview] != hostView)
                    {
                        [pCocoaView retain];
                        [pCocoaView removeFromSuperview];
                        [pCocoaView setFrame:[hostView bounds]];
                        [pCocoaView setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
                        [hostView addSubview:pCocoaView positioned:NSWindowAbove relativeTo:nil];
                        [[hostView window] makeFirstResponder:pCocoaView];
                        [pCocoaView release];
                    }
                    pCocoaParentView = hostView;

                    // Follow host-driven resizes of the slot view. Some hosts (REAPER)
                    // resize the parent NSView directly during a live window drag in
                    // addition to / instead of calling IPlugView::onSize, so a frame
                    // observer is the only reliable signal. set_geometry() is a no-op
                    // when the size did not change, so this can not loop.
                    [hostView setPostsFrameChangedNotifications:YES];
                    id token = [[NSNotificationCenter defaultCenter]
                                    addObserverForName:NSViewFrameDidChangeNotification
                                    object:hostView
                                    queue:[NSOperationQueue mainQueue]
                                    usingBlock:^(NSNotification *note) {
                                        NSView *slot = (NSView *)note.object;
                                        NSRect b = [slot bounds];
                                        lsp_trace("host slot frame changed -> %dx%d", int(b.size.width), int(b.size.height));
                                        if ((b.size.width < 2.0) || (b.size.height < 2.0))
                                            return;
                                        rectangle_t r;
                                        r.nLeft   = sSize.nLeft;
                                        r.nTop    = sSize.nTop;
                                        r.nWidth  = b.size.width;
                                        r.nHeight = b.size.height;
                                        // Some hosts (REAPER) shrink the slot below the
                                        // widget layout's minimum without consulting
                                        // checkSizeConstraint. Clamp to the constraints
                                        // the toolkit registered via set_size_constraints
                                        // so widgets keep their minimum layout; the host
                                        // window then simply clips the view, like any
                                        // fixed-minimum plug-in.
                                        if (sConstraints.nMinWidth > 0)
                                            r.nWidth  = lsp_max(r.nWidth,  sConstraints.nMinWidth);
                                        if (sConstraints.nMinHeight > 0)
                                            r.nHeight = lsp_max(r.nHeight, sConstraints.nMinHeight);
                                        if (sConstraints.nMaxWidth > 0)
                                            r.nWidth  = lsp_min(r.nWidth,  sConstraints.nMaxWidth);
                                        if (sConstraints.nMaxHeight > 0)
                                            r.nHeight = lsp_min(r.nHeight, sConstraints.nMaxHeight);
                                        set_geometry(&r);
                                    }];
                    pParentFrameToken = [token retain];
                }
                else if (pCocoaParentView != nil)
                {
                    [pCocoaView removeFromSuperview];
                    if (pCocoaWindow != nil)
                        [pCocoaWindow setContentView:pCocoaView];
                    pCocoaParentView = nil;
                }

                return STATUS_OK;
            }

            void CocoaWindow::redraw()
            {
                if (!bInvalidate)
                    return;
                
                bInvalidate = false;
                event_t ue;
                init_event(&ue);

                ue.nType       = UIE_REDRAW;
                ue.nLeft       = sSize.nLeft;
                ue.nTop        = sSize.nHeight;
                ue.nWidth      = sSize.nWidth;
                ue.nHeight     = sSize.nHeight;

                handle_event(&ue);
            }

            ISurface *CocoaWindow::get_surface()
            {
                /*
                if(bWrapper)
                    return NULL;
                */
                if (pSurface != NULL)
                    return pSurface;

                return NULL;
            }

            cairo_surface_t *CocoaWindow::get_image_surface()
            {
                if (pSurface != NULL)
                {
                    return reinterpret_cast<CocoaCairoSurface *>(pSurface)->get_image_surface();
                }

                return NULL;
            }

            void CocoaWindow::drop_surface()
            {
                if (pSurface != NULL)
                {
                    pSurface->destroy();
                    delete pSurface;
                    pSurface = NULL;
                }
            }

            //TODO: Translate all Cursors!
            static NSCursor* translate_cursor(mouse_pointer_t pointer)
            {
                using namespace lsp::ws;
                switch (pointer)
                {
                    case MP_ARROW:        return [NSCursor arrowCursor];
                    /* TODO: implement custom cursor?
                    MP_ARROW_LEFT,      // Arrow left
                    MP_ARROW_RIGHT,     // Arrow right
                    MP_ARROW_UP,        // Arrow up
                    MP_ARROW_DOWN,      // Arrow down
                    MP_DRAW,            // Drawing tool (pencil)
                    MP_PLUS,            // Plus
                    MP_SIZE,            // Size
                    MP_SIZE_NESW,       // Sizing cursor oriented diagonally from northeast to southwest
                    MP_SIZE_NWSE,       // Sizing cursor oriented diagonally from northwest to southeast
                    MP_UP_ARROW,        // Arrow pointing up
                    MP_HOURGLASS,       // Hourglass
                    MP_DRAG,            // Arrow with a blank page in the lower-right corner
                    MP_HSPLIT,          // Black double-vertical bar with arrows pointing right and left
                    MP_VSPLIT,          // Black double-horizontal bar with arrows pointing up and down
                    MP_MULTIDRAG,       // Arrow with three blank pages in the lower-right corner
                    MP_APP_START,       // Arrow combined with an hourglass
                    MP_HELP,            // Arrow next to a black question mark
                    */
                    case MP_DRAG:         return [NSCursor closedHandCursor];
                    case MP_DANGER:
                    case MP_NO_DROP:      return [NSCursor operationNotAllowedCursor];
                    case MP_IBEAM:        return [NSCursor IBeamCursor];
                    case MP_PLUS:
                    case MP_CROSS:        return [NSCursor crosshairCursor];
                    case MP_HAND:         return [NSCursor pointingHandCursor];
                    case MP_SIZE_NS:      return [NSCursor resizeUpDownCursor];
                    case MP_SIZE_WE:      return [NSCursor resizeLeftRightCursor];
                    default:              return [NSCursor arrowCursor]; // Fallback to default cursor
                }
            }

            status_t CocoaWindow::set_mouse_pointer(mouse_pointer_t pointer)
            {
                if (pCocoaWindow == nullptr)  // NSWindow*
                    return STATUS_BAD_STATE;
                if (enPointer == pointer)
                    return STATUS_OK;

                NSCursor* cursor = translate_cursor(pointer);
                if (!cursor)
                    return STATUS_UNKNOWN_ERR;

                pCocoaCursor = cursor;
                enPointer = pointer;

                [pCocoaView setCursor: pCocoaCursor];

                return STATUS_OK;
            }

            mouse_pointer_t CocoaWindow::get_mouse_pointer()
            {
                return enPointer;
            } 

            status_t CocoaWindow::set_caption(const LSPString *caption)
            {
                if (caption == nullptr)
                    return STATUS_BAD_ARGUMENTS;
                if (pCocoaWindow == nullptr)
                    return STATUS_BAD_STATE;

                NSString *title = [NSString stringWithCharacters:reinterpret_cast<const unichar *>(caption->get_utf16())
                                            length: caption->length()];
                if (!title)
                    return STATUS_NO_MEM;

                lsp_trace("%s, %p", caption->get_utf8(), pCocoaWindow);
                [pCocoaWindow setTitle:title];
                return STATUS_OK;
            }

            status_t CocoaWindow::set_caption(const char *caption)
            {
                if (caption == nullptr)
                    return STATUS_BAD_ARGUMENTS;

                LSPString tmp;
                return (tmp.set_utf8(caption)) ? set_caption(&tmp) : STATUS_NO_MEM;
            }

            status_t CocoaWindow::get_caption(LSPString *text)
            {
                if (text == nullptr)
                    return STATUS_BAD_ARGUMENTS;
                if (pCocoaWindow == nullptr)
                    return STATUS_BAD_STATE;

                NSString *title = [pCocoaWindow title];
                const char *utf8 = [title UTF8String];
                return (text->set_utf8(utf8)) ? STATUS_OK : STATUS_NO_MEM;
            }

            status_t CocoaWindow::get_caption(char *text, size_t len)
            {
                if (text == nullptr)
                    return STATUS_BAD_ARGUMENTS;
                if (len < 1)
                    return STATUS_TOO_BIG;

                LSPString tmp;
                status_t res = get_caption(&tmp);
                if (res != STATUS_OK)
                    return res;

                const char *utf8 = tmp.get_utf8();
                size_t count = strlen(utf8) + 1;
                if (len < count)
                    return STATUS_TOO_BIG;

                memcpy(text, utf8, count);
                return STATUS_OK;
            }

            //TODO: Translate all Window Border Styles!
            NSWindowStyleMask CocoaWindow::get_ns_style(border_style_t style, size_t wa)
            {
                NSUInteger styleMask = NSWindowStyleMaskTitled;

                if (has_parent())
                {
                    // Child windows typically don't need special style on macOS
                    // Possibly NSBorderlessWindowMask if it's not intended to be interactive
                    styleMask = NSWindowStyleMaskBorderless;
                }
                else
                {
                    switch (style)
                    {
                        case BS_DIALOG:
                            styleMask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable;
                            break;

                        case BS_SINGLE:
                            styleMask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable;
                            if (wa & WA_MINIMIZE)
                                styleMask |= NSWindowStyleMaskMiniaturizable;
                            if (wa & WA_MAXIMIZE)
                                styleMask |= NSWindowStyleMaskResizable;
                            break;

                        case BS_SIZEABLE:
                            styleMask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable;
                            if (wa & WA_MINIMIZE)
                                styleMask |= NSWindowStyleMaskMiniaturizable;
                            if (wa & WA_MAXIMIZE)
                                styleMask |= NSWindowStyleMaskResizable;
                            break;

                        case BS_POPUP:
                        case BS_COMBO:
                        case BS_DROPDOWN:
                            styleMask = NSWindowStyleMaskBorderless;
                            [pCocoaWindow setLevel:NSFloatingWindowLevel];
                            break;

                        case BS_NONE:
                        default:
                            styleMask = NSWindowStyleMaskBorderless;
                            break;
                    }
                }

                return styleMask;
            }

            status_t CocoaWindow::get_border_style(border_style_t *style)
            {
                using namespace lsp::ws;

                if (style == NULL)
                    return STATUS_BAD_ARGUMENTS;
                if (pCocoaWindow == NULL)
                    return STATUS_BAD_STATE;

                *style    = enBorderStyle;
                return STATUS_OK;
            }

            status_t CocoaWindow::set_border_style(border_style_t style)
            {
                if (!pCocoaWindow)
                    return STATUS_BAD_STATE;

                enBorderStyle = style;
                commit_border_style(enBorderStyle, nActions);

                return STATUS_OK;
            }

            status_t CocoaWindow::set_window_actions(size_t actions)
            {
                if (nActions == actions)
                    return STATUS_OK;
                
                if (pCocoaWindow == NULL)
                    return STATUS_OK;

                nActions = actions;
                return commit_border_style(enBorderStyle, actions);
            }

            status_t CocoaWindow::get_window_actions(size_t *actions)
            {
                if (actions == NULL)
                    return STATUS_BAD_ARGUMENTS;
                if (pCocoaWindow == NULL)
                    return STATUS_BAD_STATE;

                *actions    = nActions;
                return STATUS_OK;
            }

            NSWindow* CocoaWindow::get_window_handler() 
            {
                return pCocoaWindow;
            }

            status_t CocoaWindow::resize(ssize_t width, ssize_t height)
            {
                rectangle_t rect;
                rect.nLeft = sSize.nLeft;
                rect.nTop = sSize.nTop;
                rect.nWidth = width;
                rect.nHeight = height;
                return set_geometry(&rect);
            }

            status_t CocoaWindow::set_size_constraints(const size_limit_t *c)
            {
                if (!verify_size_constraints(c))
                    return STATUS_INVALID_VALUE;

                sConstraints    = *c;
//                lsp_trace("constrained: l=%d, t=%d, w=%d, h=%d", int(sSize.nLeft), int(sSize.nTop), int(sSize.nWidth), int(sSize.nHeight));

                return update_window_hints();
            }
        
            status_t CocoaWindow::update_window_hints()
            {
                // Embedded mode: [pCocoaView window] is the HOST's window. Setting
                // contentMin/MaxSize on it fights the host's own layout (its window
                // content = our view + host chrome, so clamping the content to our
                // view size ratchets the window by exactly the chrome size on every
                // resize round-trip — observed in REAPER as +392x+284 per step).
                if ((bWrapper) || (pCocoaParentView != nil))
                    return STATUS_OK;

                NSWindow * const window = [pCocoaView window];
                if (window == NULL)
                    return STATUS_BAD_STATE;

                ws::size_limit_t c;
                status_t res = get_actual_size_constraints(&c);
                if (res != STATUS_OK)
                    return res;
                
                // Apply constrains to Cocoa Window. Negative value means 'no limit':
                // passed as-is, a negative maximum makes AppKit collapse the window
                // to zero size as soon as the user starts resizing it.
                [window setContentMinSize:NSMakeSize(
                    (c.nMinWidth > 0) ? c.nMinWidth : 1,
                    (c.nMinHeight > 0) ? c.nMinHeight : 1)];
                [window setContentMaxSize:NSMakeSize(
                    (c.nMaxWidth > 0) ? c.nMaxWidth : FLT_MAX,
                    (c.nMaxHeight > 0) ? c.nMaxHeight : FLT_MAX)];
                lsp_trace("window hints: min=%dx%d max=%dx%d",
                    int(c.nMinWidth), int(c.nMinHeight), int(c.nMaxWidth), int(c.nMaxHeight));

                return STATUS_OK;
            }

            status_t CocoaWindow::get_size_constraints(size_limit_t *c)
            {
                *c = sConstraints;
                return STATUS_OK;
            }
        
            status_t CocoaWindow::get_actual_size_constraints(size_limit_t *c)
            {
                const ssize_t width     = lsp_max(sSize.nWidth, 1);
                const ssize_t height    = lsp_max(sSize.nHeight, 1);

                if (nActions & WA_RESIZE)
                {
                    c->nMinWidth    = (sConstraints.nMinWidth >= 0) ? lsp_min(sConstraints.nMinWidth, width) : -1;
                    c->nMinHeight   = (sConstraints.nMinHeight >= 0) ? lsp_min(sConstraints.nMinHeight, height) : -1;
                    c->nMaxWidth    = (sConstraints.nMaxWidth >= 0) ? lsp_max(sConstraints.nMaxWidth, width) : -1;
                    c->nMaxHeight   = (sConstraints.nMaxHeight >= 0) ? lsp_max(sConstraints.nMaxHeight, height) : -1;
                }
                else
                {
                    c->nMinWidth    = width;
                    c->nMinHeight   = height;
                    c->nMaxWidth    = width;
                    c->nMaxHeight   = height;
                }

                c->nPreWidth    = sSize.nWidth;
                c->nPreHeight   = sSize.nHeight;

                return STATUS_OK;
            }

            status_t CocoaWindow::set_geometry(const rectangle_t *realize)
            {
                if (pCocoaView == nil)
                    return STATUS_BAD_STATE;

                rectangle_t old = sSize;

                sSize.nLeft = realize->nLeft;
                sSize.nTop = realize->nTop;
                sSize.nWidth = lsp_max(realize->nWidth, 1);
                sSize.nHeight= lsp_max(realize->nHeight, 1);

                if ((old.nLeft == sSize.nLeft) &&
                    (old.nTop == sSize.nTop) &&
                    (old.nWidth == sSize.nWidth) &&
                    (old.nHeight == sSize.nHeight))
                    return STATUS_OK;

                lsp_trace("Resize / move window {left=%d, top=%d, width=%d, height=%d}\n", int(sSize.nLeft), int(sSize.nTop), int(sSize.nWidth), int(sSize.nHeight));

                // Embedded == our view lives in a host-owned NSView slot. NOTE: in VST3
                // hosted mode the window is created via create_window() (bWrapper is
                // false!) and only becomes embedded when IPlugView::attached() calls
                // set_parent() — so the discriminator is pCocoaParentView, not bWrapper.
                if ((bWrapper) || (pCocoaParentView != nil))
                {
                    // Embedded in a host-owned NSView. The outer NSWindow belongs to the
                    // host, so we must NOT resize it from here. In hosted VST3 mode the
                    // host owns the outer geometry and drives it through
                    // IPlugView::onSize (host-initiated, e.g. an FX-window frame drag)
                    // and IPlugFrame::resizeView (plug-in-initiated, e.g. MENU->Scaling).
                    // Resizing [pCocoaView window] (== the host window) here produces a
                    // host<->plug-in resize ping-pong, observed in REAPER as
                    // 951x551 -> 944x548 -> 951x551. Only size our own embedded view and
                    // its backing surface, then let the widget framework re-layout.
                    lsp_trace("set_geometry(embedded): %dx%d -> %dx%d (surface=%p)",
                        int(old.nWidth), int(old.nHeight), int(sSize.nWidth), int(sSize.nHeight), pSurface);
                    NSRect vf = [pCocoaView frame];
                    [pCocoaView updateFrame:NSMakeRect(vf.origin.x, vf.origin.y, sSize.nWidth, sSize.nHeight)];

                    if (pSurface != nullptr)
                        pSurface->resize(sSize.nWidth, sSize.nHeight);

                    // Tell the widget framework about the new size so it re-lays-out its
                    // widgets. handle_event() forwards UIE_RESIZE to the tk handler even
                    // in wrapper mode (the `if (bWrapper) break;` there only skips the
                    // native surface bookkeeping we already did just above). This drives
                    // the host-initiated (onSize) path; for the plug-in-initiated path
                    // tk already holds this size, so the re-entrant set_geometry() it
                    // triggers returns early at the old==new check above and no ping-pong
                    // can build up.
                    event_t ue;
                    init_event(&ue);
                    ue.nType   = UIE_RESIZE;
                    ue.nLeft   = 0;
                    ue.nTop    = 0;
                    ue.nWidth  = sSize.nWidth;
                    ue.nHeight = sSize.nHeight;
                    handle_event(&ue);

                    invalidate();
                    return STATUS_OK;
                }

                // Standalone: we own the NSWindow, so drive the real window geometry.
                NSWindow * const window = [pCocoaView window];
                if (!window)
                    return STATUS_BAD_STATE;

                ssize_t screenWidth, screenHeight;
                pCocoaDisplay->screen_size(0, &screenWidth, &screenHeight);

                // sSize positions the CONTENT (client area) in top-origin screen
                // coordinates; frameRectForContentRect adds whatever chrome the window
                // style actually has. Do NOT add the display's global title-height
                // fudge here: for borderless windows (menus, combo popups) there is no
                // chrome to compensate, and the fudge made every popup appear one
                // title-bar height ABOVE the requested point.
                NSRect contentRect = NSMakeRect(sSize.nLeft, screenHeight - sSize.nTop - sSize.nHeight, sSize.nWidth, sSize.nHeight);
                NSRect frameRect = [window frameRectForContentRect:contentRect];

                [window setFrame:frameRect display:YES animate:NO];
                NSRect newContentBounds = [window contentView].bounds;
                [pCocoaView updateFrame:newContentBounds];

                status_t res = update_window_hints();
                if (res != STATUS_OK)
                    return res;

                if (pSurface != nullptr)
                {
                    pSurface->resize(sSize.nWidth, sSize.nHeight);
                }

                return res;
            }

            status_t CocoaWindow::show()
            {
                return show(nullptr);
            }

            status_t CocoaWindow::show(IWindow *over)
            {
                lsp_trace("Show window this=%p, window=%p, position={l=%d, t=%d, w=%d, h=%d}, over=%p \n",
                    this, pCocoaWindow,
                    int(sSize.nLeft), int(sSize.nTop), int(sSize.nWidth), int(sSize.nHeight),
                    over);

                if (pCocoaWindow == nil)
                    return STATUS_BAD_STATE;

                transientParent = nil;
                commit_border_style(enBorderStyle, nActions);

                if (!has_parent())
                {
                    if (over != nullptr)
                    {
                        NSView *view = (__bridge NSView *)(over->handle());
                        transientParent = [view window];
                        [pCocoaWindow setLevel:NSFloatingWindowLevel];
                        [pCocoaWindow setParentWindow:transientParent];
                    }
                    if (transientParent)
                        place_above(transientParent);
                }

                //[pCocoaWindow orderFrontRegardless];
                if (pCocoaParentView == nil)
                    [pCocoaWindow makeKeyAndOrderFront:nil];

                // Simulate missing show event
                lsp_trace("Emitting UIE_SHOW event");
                event_t ue;
                init_event(&ue);
                ue.nType       = UIE_SHOW;
                handle_event(&ue);

                // Embedded mode needs no size handshake here: the host prepares the
                // wrapping window from getSize() before attaching, host-initiated
                // resizes arrive via IPlugView::onSize() -> set_geometry(), and the
                // slot-view frame observer installed in set_parent() catches hosts
                // that resize the slot without calling onSize().

                // Invalidate window contents for redraw
                invalidate();

                return STATUS_OK;
            }

            void CocoaWindow::place_above(NSWindow *parent)
            {
                if (!pCocoaWindow || !parent)
                    return;

                [parent addChildWindow:pCocoaWindow ordered:NSWindowAbove];
            }

            status_t CocoaWindow::hide()
            {
                bVisible        = false;
                if (pCocoaWindow != NULL) {
                    [pCocoaWindow orderOut:nil];
                }
                
                // Simulate missing hide event
                lsp_trace("Emitting UIE_HIDE event");
                event_t ue;
                init_event(&ue);
                ue.nType       = UIE_HIDE;
                handle_event(&ue);

                return STATUS_OK;
            }

            bool CocoaWindow::is_visible()
            {
                return bVisible;
            }

            status_t CocoaWindow::commit_border_style(border_style_t bs, size_t wa)
            {
                if (pCocoaWindow == nil)
                    return STATUS_BAD_STATE;

                NSWindowStyleMask desiredStyle = get_ns_style(bs, wa);
                [pCocoaWindow setStyleMask:desiredStyle];

                return STATUS_OK;
            }

            status_t CocoaWindow::get_geometry(rectangle_t *realize)
            {
                if (realize == NULL)
                    return STATUS_BAD_ARGUMENTS;

                *realize            = sSize;

                return STATUS_OK;
            }

            status_t CocoaWindow::get_absolute_geometry(rectangle_t *realize)
            {
                if (realize == nullptr)
                    return STATUS_BAD_ARGUMENTS;

                if (pCocoaParentView != nil)
                {
                    NSWindow *hostWnd = [pCocoaParentView window];
                    if (hostWnd == nil)
                        return STATUS_BAD_STATE;
                    NSRect b = [pCocoaParentView convertRect:[pCocoaParentView bounds] toView:nil];
                    NSRect s = [hostWnd convertRectToScreen:b];
                    ssize_t screenW = 0, screenH = 0;
                    pCocoaDisplay->screen_size(0, &screenW, &screenH);
                    // Origin comes from the host slot view, but the SIZE is our logical
                    // size (sSize). The slot lags behind: when tk resizes (e.g.
                    // MENU->Scaling), slot_ui_resize in the VST3 wrapper reads this
                    // rectangle and passes it to IPlugFrame::resizeView — reporting the
                    // slot size here would ask the host for the size it already has,
                    // so the FX window would never follow tk resizes.
                    realize->nLeft   = static_cast<ssize_t>(s.origin.x);
                    realize->nTop    = static_cast<ssize_t>(screenH - s.origin.y - s.size.height);
                    realize->nWidth  = sSize.nWidth;
                    realize->nHeight = sSize.nHeight;
                    return STATUS_OK;
                }

                if (pCocoaWindow == nil)
                    return STATUS_BAD_STATE;

                NSRect frame = [pCocoaWindow frame]; // Frame in screen coordinates
                NSRect cFrame = [pCocoaView frame];

                ssize_t screenWidth, screenHeight;
                pCocoaDisplay->screen_size(0, &screenWidth, &screenHeight);

                // Content occupies the bottom part of the frame (title chrome, if
                // any, sits above it), so the content's top-origin Y is simply
                // screenH - (frame bottom + content height). Mirrors set_geometry(),
                // which positions the content rect without a title-height fudge.
                realize->nLeft   = static_cast<ssize_t>(frame.origin.x);
                realize->nTop    = static_cast<ssize_t>(screenHeight - frame.origin.y - cFrame.size.height);
                realize->nWidth  = static_cast<ssize_t>(cFrame.size.width);
                realize->nHeight = static_cast<ssize_t>(cFrame.size.height);

                return STATUS_OK;
            }

            void *CocoaWindow::handle()
            {
                return (__bridge void*)pCocoaView;
            }

            status_t CocoaWindow::grab_events(grab_t group)
            {
                if (pCocoaDisplay == NULL)
                    return STATUS_BAD_STATE;
                return pCocoaDisplay->grab_events(this, group);
            }

            status_t CocoaWindow::ungrab_events()
            {
                if (pCocoaDisplay == NULL)
                    return STATUS_BAD_STATE;
                return pCocoaDisplay->ungrab_events(this);
            }

            bool CocoaWindow::is_grabbing_events() const
            {
                if (pCocoaDisplay == NULL)
                    return false;
                return pCocoaDisplay->is_grabbing_events(this);
            }

            //TODO: we need to map all events, and handle create_surface
            status_t CocoaWindow::handle_event(const event_t *ev)
            {
                // Additionally generated event
                event_t gen;
                init_event(&gen);
                gen.nType = UIE_UNKNOWN;

                IEventHandler *handler = pHandler;

                switch (ev->nType)
                {
                    case UIE_SHOW:
                    {
                        bVisible = true;
                        //if (bWrapper) break;

                        if (pCocoaView == nullptr) break;

                        drop_surface();
                        pSurface = create_surface(pCocoaDisplay, pCocoaView, sSize.nWidth, sSize.nHeight);
                        break;
                    }

                    case UIE_HIDE:
                    {
                        bVisible = false;
                        //if (bWrapper) break;

                        drop_surface();
                        break;
                    }

                    case UIE_REDRAW:
                    {
                        break;
                    }

                    case UIE_SIZE_REQUEST:
                    {
                        //TODO: Resize logic
                        break;
                    }

                    case UIE_RESIZE:
                    {
                        lsp_trace("Resize event: {l=%d, t=%d, w=%d, h=%d}", int(ev->nLeft), int(ev->nTop), int(ev->nWidth), int(ev->nHeight));
                        // Embedded: set_geometry() already did the native bookkeeping
                        // (view frame, surface) before emitting this event; only the
                        // tk handler below needs to see it.
                        if ((bWrapper) || (pCocoaParentView != nil)) break;

                        sSize.nLeft = ev->nLeft;
                        sSize.nTop = ev->nTop;
                        sSize.nWidth = ev->nWidth;
                        sSize.nHeight = ev->nHeight;

                        if (pSurface != nullptr)
                            pSurface->resize(sSize.nWidth, sSize.nHeight);
                        invalidate();
                        break;
                    }

                    case UIE_MOUSE_MOVE:
                    {
                        break;
                    }

                    case UIE_MOUSE_DOWN:
                    {
                        vBtnEvent[0] = vBtnEvent[1];
                        vBtnEvent[1] = vBtnEvent[2];
                        vBtnEvent[2].sDown = *ev;
                        init_event(&vBtnEvent[2].sUp);
                        break;
                    }

                    case UIE_MOUSE_UP:
                    {
                        vBtnEvent[2].sUp = *ev;

                        if (check_click(&vBtnEvent[2]))
                        {
                            gen = *ev;
                            gen.nType = UIE_MOUSE_CLICK;
                            gen.nLeft = ev->nLeft;
                            gen.nTop =  ev->nTop;

                            if (check_double_click(&vBtnEvent[1], &vBtnEvent[2]))
                            {
                                gen.nType = UIE_MOUSE_DBL_CLICK;

                                if (check_double_click(&vBtnEvent[0], &vBtnEvent[1]))
                                    gen.nType = UIE_MOUSE_TRI_CLICK;
                            }
                        }
                        break;
                    }

                    case UIE_STATE:
                    {
                        if (ev->nCode == enState)
                            return STATUS_OK;

                        enState = static_cast<window_state_t>(ev->nCode);
                        lsp_trace("Window state changed to: %d", int(ev->nCode));
                        break;
                    }

                    case UIE_CLOSE:
                    {
                        if (handler == nullptr)
                        {
                            this->destroy();
                            delete this;
                        }
                        break;
                    }

                    default:
                        break;
                }

                // Pass event to handler
                if (handler != nullptr)
                {
                    handler->handle_event(ev);
                    if (gen.nType != UIE_UNKNOWN)
                        handler->handle_event(&gen);
                }

                return STATUS_OK;
            }

            bool CocoaWindow::check_click(const btn_event_t *ev)
            {
                if ((ev->sDown.nType != UIE_MOUSE_DOWN) || (ev->sUp.nType != UIE_MOUSE_UP))
                    return false;
                if (ev->sDown.nCode != ev->sUp.nCode)
                    return false;
                if ((ev->sUp.nTime < ev->sDown.nTime) || ((ev->sUp.nTime - ev->sDown.nTime) > 400))
                    return false;

                return (ev->sDown.nLeft == ev->sUp.nLeft) && (ev->sDown.nTop == ev->sUp.nTop);
            }

            bool CocoaWindow::check_double_click(const btn_event_t *pe, const btn_event_t *ev)
            {
                if (!check_click(pe))
                    return false;

                if (pe->sDown.nCode != ev->sDown.nCode)
                    return false;
                if ((ev->sUp.nTime < pe->sUp.nTime) || ((ev->sUp.nTime - pe->sUp.nTime) > 400))
                    return false;

                return (pe->sUp.nLeft == ev->sUp.nLeft) && (pe->sUp.nTop == ev->sUp.nTop);
            }

            ssize_t CocoaWindow::left()
            {
                if (pCocoaParentView != nil)
                {
                    NSWindow *hostWnd = [pCocoaParentView window];
                    if (hostWnd != nil)
                    {
                        NSRect b = [pCocoaParentView convertRect:[pCocoaParentView bounds] toView:nil];
                        NSRect s = [hostWnd convertRectToScreen:b];
                        return static_cast<ssize_t>(s.origin.x);
                    }
                }
                return sSize.nLeft;
            }

            ssize_t CocoaWindow::top()
            {
                if (pCocoaParentView != nil)
                {
                    NSWindow *hostWnd = [pCocoaParentView window];
                    if (hostWnd != nil)
                    {
                        NSRect b = [pCocoaParentView convertRect:[pCocoaParentView bounds] toView:nil];
                        NSRect s = [hostWnd convertRectToScreen:b];
                        ssize_t screenH = 0, screenW = 0;
                        pCocoaDisplay->screen_size(0, &screenW, &screenH);
                        return static_cast<ssize_t>(screenH - s.origin.y - s.size.height);
                    }
                }
                return sSize.nTop;
            }

            ssize_t CocoaWindow::width()
            {
                return sSize.nWidth;
            }

            ssize_t CocoaWindow::height()
            {
                return sSize.nHeight;
            }

        } /* namespace cocoa */
    } /* namespace ws */
} /* namespace lsp */

#endif /* PLATFORM_MACOSX */


