;;; For the smoke target's message checks: an error on line 5.
(define (f x)
  (car x))

(f 1)
(display "not reached")
