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
  ;; Both end points, wholly.
  (check "graphics line"
	 (and (= (pixel 20 20) (pixel 10 20) (pixel 30 20) 0)
	      (= (pixel 20 19) (pixel 20 21) (pixel 9 20) (pixel 31 20)
		 #xFFFFFF)))
  (check "graphics point"
	 (and (= (pixel 50 50) 0) (= (pixel 51 50) #xFFFFFF)
	      (= (pixel 50 51) #xFFFFFF)))
  ;; The pen's square at each end point, its top left there.
  (check "graphics line width"
	 (and (= (pixel 20 40) (pixel 20 41) (pixel 20 42) (pixel 32 42) 0)
	      (= (pixel 20 39) (pixel 20 43) (pixel 33 40) #xFFFFFF)))
  ;; 6 on, 3 off, from the first end point.
  (check "graphics dashes"
	 (string=? (list->string
		    (map (lambda (x) (if (= (pixel x 60) 0) #\# #\.))
			 (iota 20)))
		   "######...######...##"))
  (check "graphics fill" (= (pixel 70 47) 0)))

(graphics-set-clip-rectangle device 60 30 80 10)
(graphics-draw-line device 50 20 95 20)
(graphics-reset-clip-rectangle device)
(let ((pixel (picture-of device)))
  (check "graphics clip"
	 (and (= (pixel 55 20) #xFFFFFF) (= (pixel 70 20) 0)
	      (= (pixel 85 20) #xFFFFFF))))

;;; Complement (mode 10, NOT destination): drawn twice, the background
;;; is back.
(graphics-bind-drawing-mode device 10
  (lambda () (graphics-draw-line device 10 70 30 70)))
(let ((once ((picture-of device) 20 70)))
  (graphics-bind-drawing-mode device 10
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

;;; Whether colour A is within 2 of B in each of red, green and blue.
(define (near? a b)
  (let loop ((a a) (b b) (n 3))
    (or (= n 0)
	(and (<= (abs (- (remainder a 256) (remainder b 256))) 2)
	     (loop (quotient a 256) (quotient b 256) (- n 1))))))

;;; Anti-aliasing: at 45 degrees, a line a pixel wide covers 0.914 of
;;; each pixel its middle crosses, and 0.25 of those beside them, and
;;; is mixed with the picture in sRGB values.
(define small (make-graphics-device 'win32 40 40))
(graphics-set-coordinate-limits small 0 39 39 0)
(graphics-operation small 'set-background-color "white")
(graphics-clear small)
(graphics-draw-line small 10 10 30 30)
(let ((pixel (picture-of small)))
  (check "graphics anti-aliasing"
	 (and (near? (pixel 20 20) #x161616) (near? (pixel 21 20) #xBFBFBF)
	      (near? (pixel 19 20) #xBFBFBF) (= (pixel 22 20) #xFFFFFF))))

;;; Drawing modes, as X11 has them: a bitwise operation on each channel
;;; of the foreground and the picture, mixed in by coverage.
(graphics-operation small 'set-background-color "#FF8040")
(graphics-clear small)
(graphics-operation small 'set-foreground-color "#0F0FF0")
(define (in-mode mode thunk)
  (graphics-bind-drawing-mode small mode thunk))
(in-mode 1 (lambda () (graphics-draw-point small 1 1)))	;and
(in-mode 6 (lambda () (graphics-draw-point small 3 1)))	;xor
(in-mode 7 (lambda () (graphics-draw-point small 5 1)))	;or
(in-mode 7 (lambda () (graphics-draw-point small 7 1)))
(in-mode 0 (lambda () (graphics-draw-point small 7 1)))	;erase
(graphics-operation small 'set-foreground-color "white")
(in-mode 2 (lambda () (graphics-draw-point small 9 1)))	;and not
(in-mode 10 (lambda () (graphics-draw-line small 10 10 30 30)))
(let ((pixel (picture-of small)))
  (check "graphics drawing modes"
	 (and (= (pixel 1 1) #x0F0040) (= (pixel 3 1) #xF08FB0)
	      (= (pixel 5 1) #xFF8FF0) (= (pixel 7 1) #xFF8040)
	      (= (pixel 9 1) #x007FBF)
	      (near? (pixel 20 20) #x167FB4) (near? (pixel 21 20) #xBF8060))))

;;; At 192 dpi a curve is drawn where it is, not on the pixels of 96 dpi:
;;; the line through (x, 20 + x/10), drawn as 100 pieces, rises smoothly
;;; from column to column of the picture, with no steps of 2 pixels.  A
;;; column's middle is its rows weighted by how dark they are.
(let ((smooth (make-graphics-device 'win32 120 60)))
  (graphics-operation smooth 'set-dpi 192)
  (graphics-set-coordinate-limits smooth 0 59 119 0)
  (do ((x 0 (+ x 1))) ((= x 100))
    (graphics-draw-line smooth
			x (+ 20 (/ x 10.))
			(+ x 1) (+ 20 (/ (+ x 1) 10.))))
  (let* ((pixel (picture-of smooth))
	 (middle
	  (lambda (c)
	    (let loop ((y 30) (sum 0) (weight 0))
	      (if (= y 70)
		  (/ sum weight)
		  (let ((dark (- 255 (remainder (pixel c y) 256))))
		    (loop (+ y 1) (+ sum (* (+ y .5) dark)) (+ weight dark))))))))
    ;; A line's middle is half a pen (1 pixel) right of and below its
    ;; place, so the middle of column C, C + 1/2 across, is at
    ;; x = (C - 1/2)/2, where the line's middle is 2 (20 + x/10) + 1
    ;; down.
    (check "graphics smooth at 192 dpi"
	   (every (lambda (c)
		    (and (< (abs (- (middle c) (+ 41 (/ (- c .5) 10)))) .2)
			 (< (abs (- (middle (+ c 1)) (middle c))) .3)))
		  (iota 160 20))))
  (graphics-close smooth))

;;; Text is drawn as everything is: smoothed in grays, within the clip.
(graphics-operation small 'set-background-color "white")
(graphics-operation small 'set-foreground-color "black")
(graphics-clear small)
(graphics-set-clip-rectangle small 0 39 9 0)
(graphics-draw-text small 2 30 "MMMM")
(graphics-reset-clip-rectangle small)
(let* ((pixel (picture-of small))
       (anywhere?
	(lambda (x0 x1 good?)
	  (any (lambda (y)
		 (any (lambda (x) (good? (pixel x y))) (iota (- x1 x0) x0)))
	       (iota 40)))))
  (check "graphics text clipped"
	 (and (anywhere? 2 10 (lambda (c) (= c 0)))
	      (anywhere? 2 10
			 (lambda (c)
			   (and (< 0 c #xFFFFFF)
				(= c (* (remainder c 256) #x10101)))))
	      (not (anywhere? 10 40 (lambda (c) (not (= c #xFFFFFF))))))))
(graphics-close small)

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

;;; With no memory for a picture, a clear error, and the window as it
;;; was: at 960 dpi, 16384 pixels square would be 107 GB.
(let ((big (make-graphics-device 'win32 40 30)))
  (graphics-operation big 'set-dpi 960)
  (let ((message
	 (attempt
	  (lambda () (graphics-operation big 'resize-window 16384 16384)))))
    (check "graphics no memory"
	   (and (string? message)
		(string-search-forward "not enough memory" message 0)
		(call-with-values
		    (lambda () (graphics-device-coordinate-limits big))
		  (lambda (x-left y-bottom x-right y-top)
		    (and (= x-left y-top 0) (= x-right 39) (= y-bottom 29))))
		(begin
		  (graphics-draw-point big 0 0)
		  #t))))
  (graphics-close big))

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
      ;; White on black; the curve crosses the middle column, steeply,
      ;; so smoothed.
      (check "graphics frame"
	     (let ((pixel (picture-of window)))
	       (and (= (pixel 390 390) 0)
		    (any (lambda (y) (> (remainder (pixel 200 y) 256) #xC0))
			 (iota 400)))))
      (graphics-operation window 'press 5 0 2)
      (check "graphics x-graphics/read-button"
	     (call-with-values (lambda () (x-graphics/read-button window))
	       (lambda (x y button)
		 (and (< (abs (- x 5)) .03) (< (abs y) .03) (= button 2)))))
      (graphics-close window)))
