;;; Settings for scmutils in the native Windows build, loaded into the
;;; band after scmutils itself.

;;; Frames as on Unix (display/open.scm picks 100x100 at 532,0 for any
;;; other system, sizes from the days of 640x480 screens): 400x400, at
;;; the top right of the screen.  The Windows graphics device takes
;;; negative positions as X geometry does.
(set! *frame-width* 400)
(set! *frame-height* 400)
(set! *frame-x-position* -10)
(set! *frame-y-position* 0)

;;; Mouse input (explore-map in mechanics/sections.scm, plot.scm): the
;;; X11 device's procedures that display/open.scm calls, on the Windows
;;; device's operations.  Defined globally, where scmutils' code finds
;;; them.
(environment-define system-global-environment 'x-graphics/read-button
  (lambda (window) (graphics-operation window 'read-button)))
(environment-define system-global-environment 'x-graphics/discard-events
  (lambda (window) (graphics-operation window 'discard-events)))
