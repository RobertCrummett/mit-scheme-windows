;;; What the line editor takes names for (src/repl/names.scm), without the
;;; editor: names.scm mechanics, or names.scm plain.  Each case is a text as
;;; it should come out, with {k:...} around a keyword, p a procedure, q
;;; quoted, n a number, s a string and c a comment.  The text itself is the
;;; case without the marks.

(define editor
  (access line-editor-environment (->environment '(runtime emacs-interface))))

(define (without-marks case)
  (let loop ((chars (string->list case)) (text '()))
    (cond ((null? chars) (list->string (reverse text)))
	  ((char=? (car chars) #\{) (loop (cdddr chars) text))
	  ((char=? (car chars) #\}) (loop (cdr chars) text))
	  (else (loop (cdr chars) (cons (car chars) text))))))

(define (marked text)
  (let ((styles
	 ((access syntax-styles editor) text (nearest-repl/environment) #f)))
    (call-with-output-string
      (lambda (port)
	(let loop ((i 0) (style #f))
	  (let ((next (and (< i (string-length text)) (vector-ref styles i))))
	    (if (not (eq? next style))
		(begin
		  (if style (write-char #\} port))
		  (if next
		      (begin
			(write-char #\{ port)
			(write-char (string-ref (symbol->string next) 0) port)
			(write-char #\: port)))))
	    (if (< i (string-length text))
		(begin
		  (write-char (string-ref text i) port)
		  (loop (+ i 1) next)))))))))

(define failures 0)

(define (check . cases)
  (for-each
   (lambda (case)
     (let ((result (marked (without-marks case))))
       (if (not (string=? result case))
	   (begin
	     (set! failures (+ failures 1))
	     (write-string (string-append "wanted " case "\ngot    " result "\n"))))))
   cases))

;;; Defined here: macros and procedures as a user has them.
(define-syntax my-let
  (syntax-rules () ((_ x v body ...) (let ((x v)) body ...))))
(define-syntax while
  (syntax-rules () ((_ c b ...) (let again () (when c b ... (again))))))
(define-syntax symbols (syntax-rules () ((_ a ...) '(a ...))))
(define-syntax unsafe
  (er-macro-transformer
   (lambda (form rename compare)
     form rename compare
     (set! failures (+ failures 1))
     (write-string "a user's transformer ran\n")
     1)))
(define ((curried a f) b) (f a b))
(define (twice f) (f (f 1)))
(define five 5)

;; The same where defined and where used, and plain if not defined
(check "({k:define} ({p:cube} x) ({p:*} x x x)) ({p:map} {p:cube} l)"
       "({p:twice} {p:car}) five (nosuch {n:1}) {q:'car} {s:\"car\"} {c:; car}"
       "({k:if} {n:#t} {p:car}) {c:#;(car x)} {q:'}({q:car} ({q:define} {q:x})) [{p:car} x]")
;; Redefined and shadowed
(check "({k:define} car {n:5}) ({p:list} car)"
       "({k:define} {p:f} {p:car}) ({p:f} x) ({k:define} g {n:3}) g"
       "({k:let} ((list {n:3}) ({p:g} {p:car})) ({p:g} list)) {p:list}"
       "({k:lambda} (car) car) {p:car}"
       "({k:define} ({p:a}) ({k:define} ({p:b}) ({p:c})) ({k:define} ({p:c}) {n:1}) ({p:b}))"
       "({k:let*} ((car {n:1}) (y car)) y) ({k:do} ((car {n:0} ({p:+} car {n:1}))) (car))"
       "({k:let} {p:loop} ((i {n:0})) ({p:loop} ({p:+} i {n:1})))")
;; By use: called, or given to what calls it
(check "({k:define} ({p:f} {p:g}) ({p:g} ({p:g} {n:1})))"
       "({k:define} ({p:f} {p:g} l) ({p:map} {p:g} l))"
       "({k:lambda} ({p:h}) ({p:twice} {p:h}))"
       "({k:lambda} (a {p:h}) ({p:curried} a {p:h}))"
       "({k:lambda} ({p:f}) ({k:let} (({p:g} {p:f})) ({p:g} {n:1})))"
       "({k:lambda} ({p:h}) ({k:cond} (x {k:=>} {p:h}) ({k:else} {n:1})))"
       "({k:lambda} (p) ({k:fluid-let} ((p {n:1})) p))")
;; By what a call returns
(check "({k:define} {p:c} ({p:curried} {n:1} {p:car})) ({p:c} {n:2})"
       "({k:define} v (({p:curried} {n:1} {p:car}) {n:2})) v"
       "({k:define} (({p:L} m) x) ({p:*} m x)) ({k:define} {p:l} ({p:L} {n:2})) ({k:define} y ({p:l} {n:3})) y")
;; Macros: what they bind, evaluate and quote; unfinished; in the text
(check "({k:my-let} car {n:3} ({p:list} car)) ({k:my-let} {p:k} {p:car} ({p:k} {n:1}))"
       "({k:while} ({p:<} i {n:3}) ({p:car} x))"
       "({k:symbols} {q:car} {q:x})"
       "({k:and-let*} (({p:g} {p:car}) (({p:g} {n:1}))) ({p:g} {n:2}))"
       "({k:my-let} car {n:3} ({p:list} car"
       "({k:my-let} {p:k} {p:car}"
       "({k:my-let} car"
       "({k:unsafe} {p:car} ({p:car} {n:1}))"
       "({k:define-syntax} {k:lett} ({k:syntax-rules} () ((_ ((n v) ...) b ...) (({k:lambda} (n ...) b ...) v ...)))) ({k:lett} ((car {n:1}) ({p:g} {p:cdr})) ({p:g} car"
       "({k:define-record-type} point ({p:make-point} x) {p:point?} (x {p:point-x})) ({p:point-x} {n:1})"
       "({k:define-structure} pt x) ({p:make-pt} {n:1}) ({p:pt-x} {n:1})")
;; Unfinished or wrong
(check "" "(" ")) (" "({k:define}" "({k:define} (" "({k:let} ((" "({k:let} ((x" "{q:'}" "{q:'}(" "#("
       "({k:quote}" "((({p:car}" "({k:define} . " "{s:\"abc}" "{c:#| abc}" "({p:car} . x) . )")

(if (equal? (command-line-arguments) '("mechanics"))
    (check "({k:define} (({p:L-rect} m {p:U}) local) ({p:U} local)) ({k:define} ({p:L-polar} m {p:U}) ({p:compose} ({p:L-rect} m {p:U}) ({p:F->C} {p:p->r}))) ({k:define} {p:L} ({p:L-polar} {n:1} {p:sin}))"
	   "({k:define} q ({p:up} ({p:literal-function} {q:'x}) {p:sin}))"
	   "({k:define} (({p:energy} {p:L}) s) ({k:let} (({p:P} (({p:partial} {n:2}) {p:L}))) ({p:-} ({p:*} ({p:P} s) ({p:velocity} s)) ({p:L} s))))"
	   "({k:define} {p:total} ({p:+} {p:sin} {p:cos})) ({k:define} {p:Df} ({p:D} {p:cube})) ({p:Df} {n:3})"
	   "({k:define} {p:eqs} ({p:Lagrange-equations} {p:sin})) (({p:eqs} q) {q:'t})"
	   "({k:define-coordinates} ({p:up} x y) {p:R2-rect}) ({p:dx} v)")
    (check "({p:CAR} x) ({k:DEFINE} x {n:1})"))	;case is folded

(if (> failures 0) (exit 1))
(write-string "names ok")
