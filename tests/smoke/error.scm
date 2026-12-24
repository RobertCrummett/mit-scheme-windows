;;; For the smoke target's message checks: an error on line 4, in f,
;;; which line 6 calls.
(define (f x)
  (car x))

(f 1)
(display "not reached")
