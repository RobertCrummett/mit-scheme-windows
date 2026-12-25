;;; Graphics windows, loaded by smoke.scm.  smoke.cmake sets
;;; MITSCHEME_GRAPHICS_HIDDEN, so the windows are never made: only their
;;; pictures, which are saved as BMP files and read back here.

;;; A procedure that gives the colour (#xRRGGBB) of the pixel at X, Y of
;;; DEVICE's picture as it is now, or #F outside the picture.
(define (picture-of device)
  (graphics-operation device 'save-image "smoke-picture.bmp")
  (let* ((bytes (call-with-port (open-binary-input-file "smoke-picture.bmp")
		  (lambda (port)
		    (read-bytevector (file-length "smoke-picture.bmp") port))))
	 (u8 (lambda (i) (bytevector-u8-ref bytes i)))
	 (u16 (lambda (i) (+ (u8 i) (* 256 (u8 (+ i 1))))))
	 (u32 (lambda (i) (+ (u16 i) (* 65536 (u16 (+ i 2))))))
	 (s32 (lambda (i)
		(let ((n (u32 i)))
		  (if (>= n #x80000000) (- n #x100000000) n))))
	 (offset (u32 10))
	 (width (s32 18))
	 (height (s32 22))
	 (bytes/pixel (quotient (u16 28) 8))
	 (stride (* 4 (quotient (+ (* width bytes/pixel) 3) 4))))
    (lambda (x y)
      (and (< -1 x width)
	   (< -1 y (abs height))
	   (let ((i (+ offset
		       ;; Rows are bottom up, unless the height is negative.
		       (* stride (if (> height 0) (- height 1 y) y))
		       (* bytes/pixel x))))
	     (+ (* #x10000 (u8 (+ i 2))) (* #x100 (u8 (+ i 1))) (u8 i)))))))

;;; THUNK's value, or its error's message.
(define (attempt thunk)
  (call/cc
   (lambda (k)
     (with-exception-handler
      (lambda (e)
	(k (if (error-object? e) (condition/report-string e) e)))
      thunk))))

;;; A picture of 100 x 80 pixels whose coordinates are its pixels, y down.
(define device (make-graphics-device 'win32 100 80))
(graphics-set-coordinate-limits device 0 79 99 0)

(graphics-operation device 'set-background-color "#FF8040")
(graphics-clear device)
(check "graphics colours" (= ((picture-of device) 0 0) #xFF8040))
(graphics-operation device 'set-background-color "white")
(graphics-clear device)

(graphics-draw-line device 10 20 30 20)
(graphics-draw-point device 50 50)
(graphics-operation device 'set-line-width 3)
(graphics-draw-line device 10 40 30 40)
(graphics-operation device 'set-line-width 1)
(graphics-operation device 'set-line-style 1)	;dashed
(graphics-draw-line device 0 60 99 60)
(graphics-operation device 'set-line-style 0)
(graphics-operation device 'fill-polygon #(60 40 80 40 80 55 60 55))
(let ((pixel (picture-of device)))
  (check "graphics line"
	 (and (= (pixel 20 20) 0) (= (pixel 20 19) #xFFFFFF)
	      (= (pixel 20 21) #xFFFFFF)))
  (check "graphics point"
	 (and (= (pixel 50 50) 0) (= (pixel 51 50) #xFFFFFF)
	      (= (pixel 50 51) #xFFFFFF)))
  (check "graphics line width"
	 (and (= (pixel 20 39) 0) (= (pixel 20 40) 0) (= (pixel 20 41) 0)
	      (= (pixel 20 37) #xFFFFFF) (= (pixel 20 43) #xFFFFFF)))
  (check "graphics dashes"
	 (let ((drawn (count (lambda (x) (= (pixel x 60) 0)) (iota 100))))
	   (< 20 drawn 90)))
  (check "graphics fill" (= (pixel 70 47) 0)))

(graphics-set-clip-rectangle device 60 30 80 10)
(graphics-draw-line device 50 20 95 20)
(graphics-reset-clip-rectangle device)
(let ((pixel (picture-of device)))
  (check "graphics clip"
	 (and (= (pixel 55 20) #xFFFFFF) (= (pixel 70 20) 0)
	      (= (pixel 85 20) #xFFFFFF))))

;;; Complement: drawn twice, the background is back.
(graphics-bind-drawing-mode device 2
  (lambda () (graphics-draw-line device 10 70 30 70)))
(let ((once ((picture-of device) 20 70)))
  (graphics-bind-drawing-mode device 2
    (lambda () (graphics-draw-line device 10 70 30 70)))
  (check "graphics complement"
	 (and (= once 0) (= ((picture-of device) 20 70) #xFFFFFF))))

(graphics-draw-text device 85 75 "θ")
(let ((pixel (picture-of device)))
  (check "graphics text"
	 (any (lambda (x)
		(any (lambda (y) (not (= (pixel x y) #xFFFFFF)))
		     (iota 12 64)))
	      (iota 10 85))))

;;; A larger picture keeps what fits of the old.
(graphics-operation device 'resize-window 120 100)
(let ((pixel (picture-of device)))
  (check "graphics resize"
	 (and (= (pixel 50 50) 0) (= (pixel 110 90) #xFFFFFF))))

;;; On a monitor at 200%, the picture has twice the pixels each way, what
;;; was drawn is enlarged, and what is drawn is twice as wide; device
;;; coordinates are as they were.
(graphics-operation device 'set-dpi 192)
(graphics-set-coordinate-limits device 0 99 119 0)
(graphics-draw-line device 0 30 119 30)
(let ((pixel (picture-of device)))
  (check "graphics at 192 dpi"
	 (and (pixel 239 199) (not (pixel 240 0)) (not (pixel 0 200))
	      ;; The point at 50, 50, a block of 2 x 2.
	      (= (pixel 100 100) (pixel 101 101) 0)
	      (= (pixel 102 101) (pixel 101 102) #xFFFFFF)
	      (= 2 (count (lambda (y) (eqv? (pixel 200 y) 0))
			  (iota 10 55)))
	      ;; Never less sharp, on a less sharp monitor.
	      (begin
		(graphics-operation device 'set-dpi 120)
		((picture-of device) 239 199)))))

(graphics-operation device 'save-image "smoke-picture.png")
(check "graphics save-image"
       (and (file-exists? "smoke-picture.png")
	    (> (file-length "smoke-picture.png") 100)))
(check "graphics save-image error"
       (string? (attempt
		 (lambda () (graphics-operation device 'save-image "smoke.xyz")))))

;;; Presses, read back in the window's coordinates.
(graphics-set-coordinate-limits device 0 -1.5 10 1.5)
(define (pressed? x y button)
  (call-with-values (lambda () (graphics-operation device 'read-button))
    (lambda (x* y* button*)
      (and (< (abs (- x x*)) .1) (< (abs (- y y*)) .1) (= button button*)))))
(graphics-operation device 'press 5 0 2)
(graphics-operation device 'press 1 1 0)
(check "graphics read-button" (pressed? 5 0 2))
(graphics-operation device 'discard-events)
(graphics-operation device 'press 10 -1.5 1)
(check "graphics discard-events" (pressed? 10 -1.5 1))

;;; A size is an integer from 1 to 16384, exact or not, and a place an
;;; integer under a million either way; anything else is an error,
;;; before anything is done.
(define (bad-range? thunk)
  (let ((v (attempt thunk)))
    (and (string? v) (string-search-forward "correct range" v 0) #t)))
(check "graphics sizes and places"
       (and (bad-range? (lambda () (make-graphics-device 'win32 0 10)))
	    (bad-range? (lambda () (make-graphics-device 'win32 10 16385)))
	    (bad-range? (lambda () (make-graphics-device 'win32 10.5 10)))
	    (bad-range?
	     (lambda () (graphics-operation device 'resize-window 120 'a)))
	    (bad-range?
	     (lambda () (graphics-operation device 'move-window 1000000 0)))
	    (eq? #t (attempt
		     (lambda ()
		       (graphics-close (make-graphics-device 'win32 30. 20))
		       (graphics-operation device 'move-window -10. 20)
		       #t)))))

;;; 64 windows can be open: DEVICE and 63 more.
(check "graphics too many windows"
       (let loop ((opened '()))
	 (let ((new (attempt (lambda () (make-graphics-device 'win32 10 10)))))
	   (if (string? new)
	       (begin
		 (for-each graphics-close opened)
		 (and (= (length opened) 63)
		      (string-prefix? "Too many graphics windows" new)))
	       (loop (cons new opened))))))

(graphics-close device)
(check "graphics closed window"
       (string? (attempt (lambda () (graphics-draw-line device 0 0 1 1)))))

(if mechanics?
    (let ((window (frame 0 10 -1.5 1.5)))
      (plot-function window cos 0 10 .01)
      (graphics-draw-text window 1 1.2 "cos t, θ")
      ;; White on black; the curve crosses the middle column.
      (check "graphics frame"
	     (let ((pixel (picture-of window)))
	       (and (= (pixel 390 390) 0)
		    (any (lambda (y) (= (pixel 200 y) #xFFFFFF)) (iota 400)))))
      (graphics-operation window 'press 5 0 2)
      (check "graphics x-graphics/read-button"
	     (call-with-values (lambda () (x-graphics/read-button window))
	       (lambda (x y button)
		 (and (< (abs (- x 5)) .03) (< (abs y) .03) (= button 2)))))
      (graphics-close window)))
