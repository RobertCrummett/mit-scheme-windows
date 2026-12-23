;;; A quick test of the programs (the smoke target, ../../cmake/smoke.cmake):
;;;   mit-scheme smoke.scm plain
;;;   mechanics smoke.scm mechanics
;;; It stops at the first failure, with exit code 1.

(define (check name ok?)
  (if (not ok?)
      (error "Failed:" name))
  (write-string (string-append "ok " name))
  (newline))

(define mechanics? (equal? (command-line-arguments) '("mechanics")))

(check "arguments"
       (member (command-line-arguments) '(("plain") ("mechanics"))))
(check "bignums" (= (expt 2 100) 1267650600228229401496703205376))
(check "flonums" (= (sqrt 2.25) 1.5))
(check "unicode" (= (string-length (symbol->string 'θλ)) 2))
(check "errors"
       (call/cc
	(lambda (k)
	  (with-exception-handler (lambda (e) (k (error-object? e)))
	    (lambda () (car '()))))))
(check "debugging information"
       (string=? (call-with-output-string (lambda (port) (pp car port)))
		 "(named-lambda (car a1)\n  (car a1))\n"))
(check "format" (string=? (format #f "~a and ~s" 'x "y") "x and \"y\""))
(check "subprocess" (= 0 (run-shell-command "exit 0")))
(call-with-output-file "smoke-cube.scm"
  (lambda (port)
    (write '(declare (usual-integrations)) port)
    (write '(define (cube x) (* x x x)) port)))
(cf "smoke-cube")
(load "smoke-cube")
(check "compiler"
       (and (compiled-procedure? cube) (= (cube 7) 343)))
(check "load option" (eq? (load-option 'sos) 'sos))

(if mechanics?
    (let ()
      (check "derivative"
	     (equal? (simplify ((D (lambda (x) (* x x x))) 'a))
		     '(* 3 (expt a 2))))
      (define ((L-harmonic m k) local)
	(let ((q (coordinate local))
	      (v (velocity local)))
	  (- (* 1/2 m (square v)) (* 1/2 k (square q)))))
      (check "Lagrange equations"
	     (equal? (simplify
		      (((Lagrange-equations (L-harmonic 'm 'k))
			(literal-function 'x))
		       't))
		     '(+ (* k (x t)) (* m (((expt D 2) x) t)))))
      ;; An up of functions applied: scmutils' default handler for an
      ;; inapplicable object does it, so a script must leave such errors
      ;; to it.
      (check "applicable structures"
	     (equal? (simplify ((up (literal-function 'x) (literal-function 'y))
				't))
		     '(up (x t) (y t))))
      (check "source"
	     (string-search-forward
	      "(define ((Lagrange-equations"
	      (call-with-output-string
		(lambda (port)
		  (parameterize ((current-output-port port))
		    (source 'Lagrange-equations))))
	      0))))
(exit 0)
