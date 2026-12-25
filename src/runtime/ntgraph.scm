#| -*-Scheme-*-

Copyright (C) 1986, 1987, 1988, 1989, 1990, 1991, 1992, 1993, 1994,
    1995, 1996, 1997, 1998, 1999, 2000, 2001, 2002, 2003, 2004, 2005,
    2006, 2007, 2008, 2009, 2010, 2011, 2012, 2013, 2014, 2015, 2016,
    2017, 2018, 2019, 2020, 2021, 2022 Massachusetts Institute of
    Technology

This file is part of MIT/GNU Scheme.

MIT/GNU Scheme is free software; you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation; either version 2 of the License, or (at
your option) any later version.

MIT/GNU Scheme is distributed in the hope that it will be useful, but
WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
General Public License for more details.

You should have received a copy of the GNU General Public License
along with MIT/GNU Scheme; if not, write to the Free Software
Foundation, Inc., 51 Franklin St, Fifth Floor, Boston, MA 02110-1301,
USA.

|#

;;;; Graphics windows on native Windows: the 'win32 graphics device
;;; package: (runtime win32-graphics)

;;; The windows are the microcode's (ntgraph.c): each keeps its picture
;;; in a bitmap, which a thread of the microcode keeps on the screen, so
;;; a window redraws itself while Scheme computes.  This file maps
;;; virtual coordinates to pixels and names colours.  The custom
;;; operations are those of the old Win32 device that scmutils uses,
;;; plus a few of the X11 device's, as no-ops, for portable programs.

(declare (usual-integrations))

(define-record-type <window>
    (%make-window index width height)
    window?
  (index window-index set-window-index!)
  (width window-width set-window-width!)
  (height window-height set-window-height!)
  (x-left window-x-left set-window-x-left!)
  (y-bottom window-y-bottom set-window-y-bottom!)
  (x-right window-x-right set-window-x-right!)
  (y-top window-y-top set-window-y-top!)
  (x-scale window-x-scale set-window-x-scale!)
  (y-scale window-y-scale set-window-y-scale!)
  (foreground window-foreground set-window-foreground!)
  (background window-background set-window-background!)
  (line-style window-line-style set-window-line-style!)
  (line-width window-line-width set-window-line-width!)
  (drawing-mode window-drawing-mode set-window-drawing-mode!)
  (cursor-x window-cursor-x set-window-cursor-x!)
  (cursor-y window-cursor-y set-window-cursor-y!))

(define (descriptor device)
  (let ((window (graphics-device/descriptor device)))
    (if (not (window-index window))
	(error "Graphics window is closed:" device))
    window))

(define (index device)
  (window-index (descriptor device)))

(define (utf8 string)
  (string->utf8 (if (string? string) string (write-to-string string))))

;;;; Coordinates

(define (rescale! window)
  (let ((dx (- (window-x-right window) (window-x-left window)))
	(dy (- (window-y-top window) (window-y-bottom window))))
    (set-window-x-scale! window
			 (if (zero? dx) 0. (/ (- (window-width window) 1.) dx)))
    (set-window-y-scale! window
			 (if (zero? dy) 0. (/ (- (window-height window) 1.) dy)))))

;;; A device coordinate: a flonum, not rounded, so that where the picture
;;; has more pixels (on a monitor past 100%) curves are drawn where they
;;; are; within a million either way.  (A scale that is an exact
;;; rational, as (frame -1 1 -1 1) makes, would otherwise be converted at
;;; every point.)
(define (device-coordinate v)
  (if (real? v)
      (let ((v (exact->inexact v)))
	(cond ((flo:nan? v) 0.)
	      ((flo:< v -1e6) -1e6)
	      ((flo:> v 1e6) 1e6)
	      (else v)))
      0.))

;;; The same, rounded to a whole pixel.
(define (pixel v)
  (flo:round->exact (device-coordinate v)))

(define (device-x window x)
  (device-coordinate
   (* (- x (window-x-left window)) (window-x-scale window))))

(define (device-y window y)
  (device-coordinate
   (* (- (window-y-top window) y) (window-y-scale window))))

(define (win32-graphics/coordinate-limits device)
  (let ((window (descriptor device)))
    (values (window-x-left window) (window-y-bottom window)
	    (window-x-right window) (window-y-top window))))

(define (win32-graphics/device-coordinate-limits device)
  (let ((window (descriptor device)))
    (values 0 (- (window-height window) 1) (- (window-width window) 1) 0)))

(define (win32-graphics/set-coordinate-limits device x-left y-bottom
					      x-right y-top)
  (let ((window (descriptor device)))
    (set-window-x-left! window x-left)
    (set-window-y-bottom! window y-bottom)
    (set-window-x-right! window x-right)
    (set-window-y-top! window y-top)
    (rescale! window)))

;;;; Colours

;;; A colour is a name (X11's values), "#rgb" or "#rrggbb", or an
;;; integer #xRRGGBB.

(define color-names
  '(("black" . #x000000) ("white" . #xFFFFFF) ("red" . #xFF0000)
    ("green" . #x00FF00) ("blue" . #x0000FF) ("yellow" . #xFFFF00)
    ("cyan" . #x00FFFF) ("magenta" . #xFF00FF) ("gray" . #xBEBEBE)
    ("grey" . #xBEBEBE) ("dark gray" . #xA9A9A9) ("darkgray" . #xA9A9A9)
    ("light gray" . #xD3D3D3) ("lightgray" . #xD3D3D3)
    ("dim gray" . #x696969) ("orange" . #xFFA500) ("purple" . #xA020F0)
    ("brown" . #xA52A2A) ("pink" . #xFFC0CB) ("navy" . #x000080)
    ("maroon" . #xB03060) ("olive" . #x808000) ("teal" . #x008080)
    ("silver" . #xC0C0C0) ("gold" . #xFFD700) ("violet" . #xEE82EE)
    ("dark green" . #x006400) ("darkgreen" . #x006400)
    ("dark blue" . #x00008B) ("darkblue" . #x00008B)
    ("dark red" . #x8B0000) ("darkred" . #x8B0000)
    ("forest green" . #x228B22) ("sky blue" . #x87CEEB)
    ("steel blue" . #x4682B4) ("salmon" . #xFA8072) ("tan" . #xD2B48C)
    ("khaki" . #xF0E68C) ("turquoise" . #x40E0D0) ("coral" . #xFF7F50)
    ("orchid" . #xDA70D6) ("beige" . #xF5F5DC) ("ivory" . #xFFFFF0)))

(define (color->rgb color)
  (cond ((and (exact-nonnegative-integer? color) (< color #x1000000))
	 color)
	((symbol? color)
	 (color->rgb (symbol->string color)))
	((string? color)
	 (let ((name (string-downcase color)))
	   (cond ((assoc name color-names) => cdr)
		 ((and (fix:> (string-length name) 0)
		       (char=? #\# (string-ref name 0))
		       (string->number (string-tail name 1) 16))
		  => (lambda (n)
		       (case (string-length name)
			 ((7) n)
			 ((4)
			  (let ((r (quotient n #x100))
				(g (remainder (quotient n #x10) #x10))
				(b (remainder n #x10)))
			    (+ (* r #x110000) (* g #x1100) (* b #x11))))
			 (else (error "Unknown colour:" color)))))
		 (else (error "Unknown colour:" color)))))
	(else (error "Unknown colour:" color))))

(define (update-colors! window)
  ((ucode-primitive win32-graphics-set-colors 3)
   (window-index window)
   (window-foreground window)
   (window-background window)))

(define (update-line! window)
  ((ucode-primitive win32-graphics-set-line 4)
   (window-index window)
   (window-line-style window)
   (window-line-width window)
   (window-drawing-mode window)))

;;;; Operations

;;; A window's width or height, in pixels: an integer (exact or not)
;;; from 1 to 16384, as in the macOS port.
(define (window-size size caller)
  (if (and (integer? size) (<= 1 size 16384))
      (exact size)
      (error:bad-range-argument size caller)))

;;; A window's place, in pixels: an integer (exact or not) under a
;;; million either way.
(define (window-place v caller)
  (if (and (integer? v) (< (abs v) 1000000))
      (exact v)
      (error:bad-range-argument v caller)))

(define (win32-graphics/available?)
  ((ucode-primitive win32-graphics-available? 0)))

;;; (make-graphics-device 'win32 [WIDTH [HEIGHT [PALETTE]]]); PALETTE,
;;; which the old device used for 8-bit displays, is ignored.
(define (win32-graphics/open descriptor->device #!optional width height
			     palette)
  (declare (ignore palette))
  (let* ((width
	  (if (default-object? width)
	      512
	      (window-size width 'make-graphics-device)))
	 (height
	  (if (default-object? height)
	      512
	      (window-size height 'make-graphics-device)))
	 (index ((ucode-primitive win32-graphics-open 5)
		 width height (utf8 "Scheme Graphics")
		 -1000000 -1000000))	;the system's choice
	 (window
	  (if index
	      (%make-window index width height)
	      (error "Too many graphics windows are open; close one first."))))
    (set-window-foreground! window #x000000)
    (set-window-background! window #xFFFFFF)
    (set-window-line-style! window 0)
    (set-window-line-width! window 1)
    (set-window-drawing-mode! window 3)
    (set-window-cursor-x! window 0)
    (set-window-cursor-y! window 0)
    (set-window-x-left! window -1)
    (set-window-y-bottom! window -1)
    (set-window-x-right! window 1)
    (set-window-y-top! window 1)
    (rescale! window)
    (descriptor->device window)))

(define (win32-graphics/open? device)
  (if (window-index (graphics-device/descriptor device)) #t #f))

(define (win32-graphics/close device)
  (let ((window (graphics-device/descriptor device)))
    (if (window-index window)
	(begin
	  ((ucode-primitive win32-graphics-close 1) (window-index window))
	  (set-window-index! window #f)))))

(define (win32-graphics/clear device)
  ((ucode-primitive win32-graphics-clear 1) (index device)))

(define (win32-graphics/flush device)
  (descriptor device)
  unspecific)

;;; What the drawing primitives return: false if there was no memory to
;;; draw.
(define (drawn ok)
  (if (not ok)
      (error "There is not enough memory to draw in the graphics window.")))

(define (win32-graphics/draw-point device x y)
  (let ((window (descriptor device)))
    (drawn ((ucode-primitive win32-graphics-draw-point 3)
	    (window-index window) (device-x window x) (device-y window y)))))

(define (win32-graphics/draw-line device x0 y0 x1 y1)
  (let ((window (descriptor device)))
    (drawn ((ucode-primitive win32-graphics-draw-line 5)
	    (window-index window)
	    (device-x window x0) (device-y window y0)
	    (device-x window x1) (device-y window y1)))))

(define (win32-graphics/draw-text device x y text)
  (let ((window (descriptor device)))
    (drawn ((ucode-primitive win32-graphics-draw-text 4)
	    (window-index window) (device-x window x) (device-y window y)
	    (utf8 text)))))

(define (win32-graphics/move-cursor device x y)
  (let ((window (descriptor device)))
    (set-window-cursor-x! window x)
    (set-window-cursor-y! window y)))

(define (win32-graphics/drag-cursor device x y)
  (let ((window (descriptor device)))
    (win32-graphics/draw-line device
			      (window-cursor-x window) (window-cursor-y window)
			      x y)
    (set-window-cursor-x! window x)
    (set-window-cursor-y! window y)))

(define (win32-graphics/set-clip-rectangle device x-left y-bottom
					   x-right y-top)
  (let ((window (descriptor device)))
    (let ((x0 (flo:round->exact (device-x window x-left)))
	  (x1 (flo:round->exact (device-x window x-right)))
	  (y0 (flo:round->exact (device-y window y-top)))
	  (y1 (flo:round->exact (device-y window y-bottom))))
      ((ucode-primitive win32-graphics-set-clip 5)
       (window-index window) (min x0 x1) (min y0 y1) (max x0 x1)
       (max y0 y1)))))

(define (win32-graphics/reset-clip-rectangle device)
  ((ucode-primitive win32-graphics-set-clip 5) (index device) #f 0 0 0))

(define (win32-graphics/set-drawing-mode device mode)
  (let ((window (descriptor device)))
    (set-window-drawing-mode! window mode)
    (update-line! window)))

(define (win32-graphics/set-line-style device style)
  (let ((window (descriptor device)))
    (set-window-line-style! window style)
    (update-line! window)))

(define (win32-graphics/set-line-width device width)
  (let ((window (descriptor device)))
    (set-window-line-width! window (max 1 (pixel width)))
    (update-line! window)))

(define (win32-graphics/set-foreground-color device color)
  (let ((window (descriptor device)))
    (set-window-foreground! window (color->rgb color))
    (update-colors! window)))

(define (win32-graphics/set-background-color device color)
  (let ((window (descriptor device)))
    (set-window-background! window (color->rgb color))
    (update-colors! window)))

(define (win32-graphics/fill-polygon device points)
  ;; POINTS: a vector or list x0 y0 x1 y1 ...
  (let ((window (descriptor device))
	(points (if (vector? points) (vector->list points) points)))
    (let loop ((points points) (pixels '()))
      (if (and (pair? points) (pair? (cdr points)))
	  (loop (cddr points)
		(cons* (device-y window (cadr points))
		       (device-x window (car points))
		       pixels))
	  (drawn ((ucode-primitive win32-graphics-fill-polygon 2)
		  (window-index window)
		  (list->vector (reverse! pixels))))))))

;;; As with X geometry, a negative X or Y counts from the right or bottom
;;; edge of the screen.
(define (win32-graphics/move-window device x y)
  ((ucode-primitive win32-graphics-move 3)
   (index device)
   (window-place x 'move-window)
   (window-place y 'move-window)))

(define (win32-graphics/resize-window device width height)
  (let ((window (descriptor device))
	(width (window-size width 'resize-window))
	(height (window-size height 'resize-window)))
    (if (not ((ucode-primitive win32-graphics-resize 3)
	      (window-index window) width height))
	(error "There is not enough memory for a picture of that size:"
	       width height))
    (set-window-width! window width)
    (set-window-height! window height)
    (rescale! window)))

(define (win32-graphics/set-window-name device name)
  ((ucode-primitive win32-graphics-set-title 2) (index device) (utf8 name)))

;;; Pictures: saved in the format the file name's extension names, or
;;; put on the clipboard.  (A window's menu also has both.)
(define (win32-graphics/save-image device filename)
  (let ((pathname (merge-pathnames filename)))
    (if (not (member (and (pathname-type pathname)
			  (string-downcase (pathname-type pathname)))
		     '("png" "bmp" "jpg" "jpeg" "gif" "tif" "tiff")))
	(error "An image file's name ends in .png, .bmp, .jpg, .gif or .tif:"
	       filename))
    ((ucode-primitive win32-graphics-save-image 2)
     (index device)
     (utf8 (->namestring pathname)))))

(define (win32-graphics/copy-image device)
  ((ucode-primitive win32-graphics-copy-image 1) (index device)))

;;;; Mouse

;;; A button press, as the window's coordinates and the button: 0 (left),
;;; 1 (middle, or Ctrl and left) or 2 (right), as with X.  The microcode
;;; queues the presses; this waits for one.
(define (win32-graphics/read-button device)
  (let ((window (descriptor device)))
    (let loop ()
      (let ((press ((ucode-primitive win32-graphics-read-button 1)
		    (window-index window))))
	(cond ((vector? press)
	       (values (virtual-x window (vector-ref press 0))
		       (virtual-y window (vector-ref press 1))
		       (vector-ref press 2)))
	      (press
	       (error "Window closed while waiting for a button press:"
		      device))
	      (else
	       (sleep-current-thread 20)
	       (loop)))))))

(define (win32-graphics/discard-events device)
  ((ucode-primitive win32-graphics-discard-buttons 1) (index device)))

;;; As if the mouse were pressed at X, Y (the window's coordinates) with
;;; BUTTON: for testing programs that read the mouse.
(define (win32-graphics/press device x y button)
  (let ((window (descriptor device)))
    ((ucode-primitive win32-graphics-press 4)
     (window-index window)
     (flo:round->exact (device-x window x))
     (flo:round->exact (device-y window y))
     button)))

;;; As if the window reached a monitor of DPI dots per inch (96 is 100%):
;;; its picture is made again at that resolution if that is sharper.
;;; For tests.
(define (win32-graphics/set-dpi device dpi)
  ((ucode-primitive win32-graphics-set-dpi 2) (index device) dpi))

(define (virtual-x window x)
  (let ((scale (window-x-scale window)))
    (exact->inexact
     (if (zero? scale)
	 (window-x-left window)
	 (+ (window-x-left window) (/ x scale))))))

(define (virtual-y window y)
  (let ((scale (window-y-scale window)))
    (exact->inexact
     (if (zero? scale)
	 (window-y-top window)
	 (- (window-y-top window) (/ y scale))))))

(define (win32-graphics/ignore device . arguments)
  (declare (ignore arguments))
  (descriptor device)
  unspecific)

(define win32-graphics-device-type)

(add-boot-deps! '(runtime graphics))
(add-boot-init!
 (lambda ()
   (set! win32-graphics-device-type
	 (make-graphics-device-type
	  'win32
	  `((available? ,win32-graphics/available?)
	    (clear ,win32-graphics/clear)
	    (close ,win32-graphics/close)
	    (coordinate-limits ,win32-graphics/coordinate-limits)
	    (copy-image ,win32-graphics/copy-image)
	    (device-coordinate-limits
	     ,win32-graphics/device-coordinate-limits)
	    (discard-events ,win32-graphics/discard-events)
	    (drag-cursor ,win32-graphics/drag-cursor)
	    (draw-line ,win32-graphics/draw-line)
	    (draw-point ,win32-graphics/draw-point)
	    (draw-text ,win32-graphics/draw-text)
	    (fill-polygon ,win32-graphics/fill-polygon)
	    (flush ,win32-graphics/flush)
	    (move-cursor ,win32-graphics/move-cursor)
	    (move-window ,win32-graphics/move-window)
	    (open ,win32-graphics/open)
	    (open? ,win32-graphics/open?)
	    (press ,win32-graphics/press)
	    (read-button ,win32-graphics/read-button)
	    (reset-clip-rectangle ,win32-graphics/reset-clip-rectangle)
	    (resize-window ,win32-graphics/resize-window)
	    (save-bitmap ,win32-graphics/save-image)	;the old device's name
	    (save-image ,win32-graphics/save-image)
	    (set-background-color ,win32-graphics/set-background-color)
	    (set-clip-rectangle ,win32-graphics/set-clip-rectangle)
	    (set-coordinate-limits ,win32-graphics/set-coordinate-limits)
	    (set-dpi ,win32-graphics/set-dpi)
	    (set-drawing-mode ,win32-graphics/set-drawing-mode)
	    (set-foreground-color ,win32-graphics/set-foreground-color)
	    (set-line-style ,win32-graphics/set-line-style)
	    (set-line-width ,win32-graphics/set-line-width)
	    (set-window-name ,win32-graphics/set-window-name)
	    ;; Accepted for programs written for X11.
	    (set-border-color ,win32-graphics/ignore)
	    (set-font ,win32-graphics/ignore)
	    (set-icon-name ,win32-graphics/ignore)
	    (set-mouse-color ,win32-graphics/ignore)
	    (set-mouse-shape ,win32-graphics/ignore))))))
