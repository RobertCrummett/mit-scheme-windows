;;; For the smoke target's message checks: a stack overflow on line 3.
(define (f n) (+ 1 (f n)))
(f 0)
(display "not reached")
