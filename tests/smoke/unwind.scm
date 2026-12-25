;;; For the smoke target's message checks: a stack overflow on line 4, in
;;; code that blocks interrupts as it runs and as it unwinds.
(define (f n) (+ 1 (f n)))
(dynamic-wind (lambda () #f)
	      (lambda () (without-interruption (lambda () (f 0))))
	      (lambda () (without-interruption (lambda () (open-input-string "")))))
