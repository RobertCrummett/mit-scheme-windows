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

;;; (source 'name) shows the definitions of NAME, each as written, with
;;; its file and line: those that ide.scm finds (ide-definition-texts),
;;; in the files loaded and in scmutils' and the runtime's sources, which
;;; the library carries.  For a compiled procedure, that is the file its
;;; code was compiled from.
(define (source name)
  (let ((definitions (ide-definition-texts name)))
    (for-each (lambda (definition)
		(fresh-line)
		(newline)
		(write-string (string-append ";; " (car definition) ", line "
					     (number->string (+ (cadr definition) 1))))
		(newline)
		(write-string (cadddr definition))
		(newline))
	      definitions)
    (if (null? definitions)
	(begin
	  (fresh-line)
	  (write-string (string-append ";No definition of "
				       (if (symbol? name) (symbol->string name) name)
				       " found"))))))
