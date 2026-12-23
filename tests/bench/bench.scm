;;; Timings for the bench target (../../cmake/bench.cmake):
;;;   mechanics bench.scm
;;; writes bench-results.txt, (("name" . milliseconds) ...), then
;;; BENCH-DONE.  The plot opens a window: run it on a desktop of its own
;;; (ptytest -d).

(define results '())

(define (bench name thunk)
  (gc-flip)
  (let ((t0 (current-jiffy)))
    (thunk)
    (let ((ms (/ (* 1000 (- (current-jiffy) t0)) (jiffies-per-second))))
      (set! results (cons (cons name (round->exact ms)) results)))))

(define ((L-double-pendulum m1 m2 l1 l2 g) local)
  (let ((q (coordinate local))
	(qdot (velocity local)))
    (let ((theta (ref q 0))
	  (phi (ref q 1))
	  (thetadot (ref qdot 0))
	  (phidot (ref qdot 1)))
      (+ (* 1/2 (+ m1 m2) (square (* l1 thetadot)))
	 (* 1/2 m2 (square (* l2 phidot)))
	 (* m2 l1 l2 thetadot phidot (cos (- theta phi)))
	 (* (+ m1 m2) g l1 (cos theta))
	 (* m2 g l2 (cos phi))))))

(define (double-pendulum-sysder m1 m2 l1 l2 g)
  (Lagrangian->state-derivative (L-double-pendulum m1 m2 l1 l2 g)))

(bench "lagrange-double-pendulum-x50"
  (lambda ()
    (do ((i 0 (+ i 1))) ((= i 50))
      (simplify (((Lagrange-equations (L-double-pendulum 'm1 'm2 'l1 'l2 'g))
		  (up (literal-function 'theta) (literal-function 'phi)))
		 't)))))

(bench "hamiltonian-double-pendulum-x10"
  (lambda ()
    (do ((i 0 (+ i 1))) ((= i 10))
      (simplify ((Lagrangian->Hamiltonian (L-double-pendulum 'm1 'm2 'l1 'l2 'g))
		 (up 't (up 'theta 'phi) (down 'p_theta 'p_phi)))))))

(bench "integrate-double-pendulum-x5"
  (lambda ()
    (do ((i 0 (+ i 1))) ((= i 5))
      ((state-advancer double-pendulum-sysder 1. 1. 1. 1. 9.8)
       (up 0. (up 1. .5) (up 0. 0.)) 200. 1e-10))))

(bench "plot-100k-points"
  (lambda ()
    (let ((win (frame -1 1 -1 1)))
      (do ((i 0 (+ i 1))) ((= i 100000))
	(let ((t (* i .001)))
	  (plot-point win (* (sin (* 3 t)) (cos t)) (* (sin (* 3 t)) (sin t)))))
      (graphics-flush win)
      (graphics-operation win 'save-image "bench-plot.png")
      (graphics-close win))))

(call-with-output-file "bench-results.txt"
  (lambda (port)
    (write (reverse results) port)
    (newline port)))
(display "BENCH-DONE")
(newline)
