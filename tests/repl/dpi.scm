;;; For dpi.txt: a graphics window, drawn in, and a check of what it
;;; shows at a monitor's resolution.

;;; The pixels of a BMP file: its width, its height, and a procedure
;;; that gives the colour (#xRRGGBB) at X, Y.
(define (bmp-pixels file)
  (let* ((bytes (call-with-port (open-binary-input-file file)
		  (lambda (port)
		    (read-bytevector (file-length file) port))))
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
    (values width
	    (abs height)
	    (lambda (x y)
	      (let ((i (+ offset
			  ;; Rows are bottom up, unless the height is negative.
			  (* stride (if (> height 0) (- height 1 y) y))
			  (* bytes/pixel x))))
		(+ (* #x10000 (u8 (+ i 2))) (* #x100 (u8 (+ i 1))) (u8 i)))))))

;;; Whether colours A and B are within 16 in each of red, green and blue.
(define (near? a b)
  (let loop ((a a) (b b) (n 3))
    (or (= n 0)
	(and (<= (abs (- (remainder a 256) (remainder b 256))) 16)
	     (loop (quotient a 256) (quotient b 256) (- n 1))))))

;;; Whether SHOWN, WIDTH x HEIGHT, is PICTURE, PICTURE-WIDTH x
;;; PICTURE-HEIGHT, scaled to its size: pixel for pixel if the sizes are
;;; the same, else wherever the part of the picture a pixel shows is all
;;; one colour (with a pixel's margin, for the averaging), most of the
;;; picture here.  Every third pixel each way, to be quick.
(define (shows? width height shown picture-width picture-height picture)
  (define (same-colour? x0 y0 x1 y1 colour)
    (let loop ((x x0) (y y0))
      (cond ((>= y y1) #t)
	    ((>= x x1) (loop x0 (+ y 1)))
	    ((= (picture x y) colour) (loop (+ x 1) y))
	    (else #f))))
  (let loop ((x 0) (y 0) (checked 0) (pixels 0))
    (cond ((>= y height) (> (* 2 checked) pixels))
	  ((>= x width) (loop 0 (+ y 3) checked pixels))
	  ((and (= width picture-width) (= height picture-height))
	   (and (= (shown x y) (picture x y))
		(loop (+ x 3) y (+ checked 1) (+ pixels 1))))
	  (else
	   (let ((x0 (max 0 (- (quotient (* x picture-width) width) 1)))
		 (y0 (max 0 (- (quotient (* y picture-height) height) 1)))
		 (x1 (min picture-width
			  (+ (quotient (* (+ x 1) picture-width) width) 2)))
		 (y1 (min picture-height
			  (+ (quotient (* (+ y 1) picture-height) height) 2))))
	     (if (same-colour? x0 y0 x1 y1 (picture x0 y0))
		 (and (near? (shown x y) (picture x0 y0))
		      (loop (+ x 3) y (+ checked 1) (+ pixels 1)))
		 (loop (+ x 3) y checked (+ pixels 1))))))))

;;; 240 x 120 in device coordinates, which are pixels at 96 dpi, y down
;;; (wider than Windows lets a window's frame be narrow, at 200%).
(define w (make-graphics-device 'win32 240 120))
(graphics-set-coordinate-limits w 0 119 239 0)
(graphics-draw-line w 0 0 239 119)
(graphics-draw-line w 10 110 230 10)
(graphics-operation w 'fill-polygon #(150 70 210 70 210 100 150 100))
(graphics-operation w 'set-line-width 3)
(graphics-draw-line w 20 60 80 60)
(graphics-draw-text w 10 20 "sin 5x, θ = 0.5")
(display "window open")
(newline)

;;; After ptytest's dpi DPI, capture dpi.bmp and click: whether the
;;; window shows its picture, the picture's size, and where the click
;;; was, in device coordinates.
(define (dpi-check dpi)
  (graphics-operation w 'save-image "dpi-picture.bmp")
  (call-with-values (lambda () (bmp-pixels "dpi.bmp"))
    (lambda (width height shown)
      (call-with-values (lambda () (bmp-pixels "dpi-picture.bmp"))
	(lambda (picture-width picture-height picture)
	  (call-with-values (lambda () (graphics-operation w 'read-button))
	    (lambda (x y button)
	      (display
	       (string-append
		"dpi " (number->string dpi) ": "
		(if (shows? width height shown
			    picture-width picture-height picture)
		    "shows"
		    "does not show")
		" its picture of " (number->string picture-width) " x "
		(number->string picture-height) " at "
		(number->string width) " x " (number->string height)
		", pressed at " (number->string (round->exact x)) " "
		(number->string (round->exact y)) " "
		(number->string button)))
	      (newline))))))))
