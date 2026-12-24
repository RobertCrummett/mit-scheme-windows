;;; For srcpos.txt and the smoke target: where a frame's code came from.
(define (velocities local i)
  (vector-ref local i))

(define ((L-free-rectangular m) local)
  (let ((vx (velocities local 0))
	(vy (velocities local 1)))
    (* 1/2 m (+ (square vx) (square vy)))))
