;;;; Styles: how text looks
;;;
;;; Loaded with line-edit.scm, into the same environment.
;;;
;;; A style is a list of words: attributes (bold), the terminal's own
;;; sixteen colours by name (cyan, bright-cyan, on-cyan), and any colour as
;;; "#ff8800" or "#f80", or "on-#ff8800" behind the text.  A terminal that
;;; has fewer colours is given the nearest that it has.

(declare (usual-integrations))

(define sgr-reset (string #\escape #\[ #\0 #\m))

(define color-names '(black red green yellow blue magenta cyan white))

(define attribute-codes
  '((bold . 1) (dim . 2) (italic . 3) (underline . 4) (reverse . 7)))

;; The escape sequence for WORDS, with colours of DEPTH bits; #f for no
;; words.
(define (style-words->sgr words depth)
  (and (pair? words)
       (string-append
	(string #\escape) "[0"
	(apply string-append
	       (map (lambda (word) (string-append ";" (style-word-code word depth)))
		    words))
	"m")))

;; The SGR parameters for a style word, as a string, or #f if it is not one.
(define (style-word-code word depth)
  (define (color s base)
    (let ((tail (memq (string->symbol s) color-names)))
      (and tail
	   (number->string (+ base (- (length color-names) (length tail)))))))
  (cond ((string? word)
	 (let* ((behind? (string-prefix? "on-" word))
		(rgb (hex-color (if behind? (string-tail word 3) word))))
	   (and rgb (rgb-code rgb behind? depth))))
	((symbol? word)
	 (let ((s (symbol->string word)))
	   (cond ((assq word attribute-codes)
		  => (lambda (entry) (number->string (cdr entry))))
		 ((eq? word 'default) "39")
		 ((string-prefix? "on-bright-" s) (color (string-tail s 10) 100))
		 ((string-prefix? "on-" s) (color (string-tail s 3) 40))
		 ((string-prefix? "bright-" s) (color (string-tail s 7) 90))
		 (else (color s 30)))))
	(else #f)))

;; "#ff8800" or "#f80" as (255 136 0), or #f.
(define (hex-color s)
  (let ((n (string-length s)))
    (and (or (= n 4) (= n 7))
	 (char=? (string-ref s 0) #\#)
	 (let ((digits (map (lambda (c) (char->digit c 16))
			    (cdr (string->list s)))))
	   (and (every (lambda (d) d) digits)
		(if (= n 4)
		    (map (lambda (d) (* d 17)) digits)
		    (let loop ((digits digits))
		      (if (pair? digits)
			  (cons (+ (* 16 (car digits)) (cadr digits))
				(loop (cddr digits)))
			  '()))))))))

(define (rgb-code rgb behind? depth)
  (define (parameters . numbers)
    (decorated-string-append "" ";" "" (map number->string numbers)))
  (cond ((>= depth 24)
	 (apply parameters (if behind? 48 38) 2 rgb))
	((>= depth 8)
	 (parameters (if behind? 48 38) 5 (+ 16 (nearest rgb colors-240))))
	(else
	 (let ((i (nearest rgb colors-16)))
	   (parameters (+ (if (< i 8) (+ 30 i) (+ 82 i)) (if behind? 10 0)))))))

;; The index in COLORS of the one nearest to RGB.
(define (nearest rgb colors)
  (define (distance color)
    (apply + (map (lambda (a b weight) (* weight (square (- a b))))
		  rgb color '(3 6 1))))	;the eye sees green best, blue least
  (let loop ((i 0) (colors colors) (best #f) (best-distance #f))
    (if (pair? colors)
	(let ((d (distance (car colors))))
	  (if (or (not best) (< d best-distance))
	      (loop (+ i 1) (cdr colors) i d)
	      (loop (+ i 1) (cdr colors) best best-distance)))
	best)))

;; The usual look of the sixteen; a terminal's user may have others.
(define colors-16
  '((0 0 0) (205 0 0) (0 205 0) (205 205 0)
    (0 0 238) (205 0 205) (0 205 205) (229 229 229)
    (127 127 127) (255 0 0) (0 255 0) (255 255 0)
    (92 92 255) (255 0 255) (0 255 255) (255 255 255)))

;; Colours 16 to 255 of a terminal with 256: a cube, then greys.
(define colors-240
  (let ((levels '(0 95 135 175 215 255)))
    (append
     (append-map (lambda (r)
		   (append-map (lambda (g) (map (lambda (b) (list r g b)) levels))
			       levels))
		 levels)
     (map (lambda (i) (make-list 3 (+ 8 (* 10 i)))) (iota 24)))))

;; How many bits of colour the terminal takes: 24, 8 (256 colours) or 4.
;; Every console of Windows 10 and later takes 24, whatever TERM says, but
;; someone may be using it from another machine's terminal.
(define (terminal-color-depth)
  (let ((colorterm (env-value "COLORTERM"))
	(term (env-value "TERM")))
    (cond ((and colorterm (member colorterm '("truecolor" "24bit"))) 24)
	  ((and (eq? microcode-id/operating-system 'nt)
		(not (env-value "SSH_CONNECTION")))
	   24)
	  ((and term (string-search-forward "256color" term 0)) 8)
	  ((and term (string-search-forward "direct" term 0)) 24)
	  (else 4))))
