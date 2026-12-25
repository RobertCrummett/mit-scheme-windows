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
(call-with-output-file "smoke-where.scm"
  (lambda (port)
    (write-string ";;; Written by smoke.scm\n" port)
    (write-string "(define (where x)\n  (car x))\n" port)
    (write-string "(define (here)\n  (list (call-with-current-continuation\n" port)
    (write-string "\t (lambda (k) (source-location k)))))\n" port)))
(load "smoke-where")
(check "source locations"
       (let ((file (->namestring (merge-pathnames "smoke-where.scm"))))
	 (and (equal? (source-location where) (list file 1 0))
	      ;; A continuation's: where its first subproblem is.
	      (equal? (here) (list (list file 4 8)))
	      ;; Code not read from a file has none.
	      (not (source-location (eval (list 'lambda '(x) 'x)
					  system-global-environment)))
	      (not (source-location car)))))
;; File names keep the case they are written in, with the drive in
;; capitals, and compare as Windows compares them: without regard to
;; case, by its own table (the dotless i is not I).
(check "file names"
       (and (string=? (->namestring "c:/Users/Me/MyFile.SCM")
		      "C:\\Users\\Me\\MyFile.SCM")
	    (pathname=? "C:/Users/Me/MyFile.SCM" "c:/users/me/myfile.scm")
	    (equal? (->pathname "MyFile.SCM") (->pathname "myfile.scm"))
	    (= (equal-hash (->pathname "MyFile.SCM"))
	       (equal-hash (->pathname "myfile.scm")))
	    (pathname=? "Caf\x00e9;.scm" "CAF\x00c9;.scm")
	    (= (equal-hash (->pathname "Caf\x00e9;.scm"))
	       (equal-hash (->pathname "CAF\x00c9;.scm")))
	    (not (pathname=? "\x0131;.scm" "I.scm"))
	    ;; Outside the working folder, a name keeps its drive.
	    (let ((elsewhere
		   (string-append (pathname-device (pwd))
				  ":\\Elsewhere\\x.scm")))
	      (string=? (enough-namestring elsewhere) elsewhere))))
;; The working folder as Windows shows it: the drive in capitals, and
;; each folder named as its parent lists it.
(check "working folder"
       (let ((device (pathname-device (pwd))))
	 (and (char-upper-case? (string-ref device 0))
	      (let loop ((parts (cdr (pathname-directory (pwd))))
			 (parent '(absolute)))
		(or (null? parts)
		    (and (member (car parts)
				 (map file-namestring
				      (directory-read
				       (make-pathname #f device parent #f #f #f)
				       #f)))
			 (loop (cdr parts)
			       (append parent (list (car parts))))))))))
;; A folder's files, without "." and "..", as named, in order without
;; regard to case; a pattern matches without regard to case.  (The
;; folder is emptied first: mechanics runs this after mit-scheme.)
(if (file-directory? "smoke-folder")
    (for-each delete-file (directory-read "smoke-folder/"))
    (make-directory "smoke-folder"))
(call-with-output-file "smoke-folder/one.scm" (lambda (port) port))
(call-with-output-file "smoke-folder/Loud.SCM"
  (lambda (port)
    (write '(define loud 'loud) port)))
(check "directory listing"
       (and (equal? (map file-namestring (directory-read "smoke-folder/"))
		    '("Loud.SCM" "one.scm"))
	    (equal? (map file-namestring (directory-read "smoke-folder/*.scm"))
		    '("Loud.SCM" "one.scm"))
	    (equal? (sort (directory-file-names "smoke-folder/") string<?)
		    '("Loud.SCM" "one.scm"))))
;; A folder whose name is not ASCII.
(if (not (file-directory? "smoke-é"))
    (make-directory "smoke-é"))
(call-with-output-file "smoke-é/λ.scm" (lambda (port) port))
(check "listing a folder named in Unicode"
       (and (equal? (map file-namestring (directory-read "smoke-é/"))
		    '("λ.scm"))
	    (equal? (directory-file-names "smoke-é/") '("λ.scm"))))
;; SCM is a source file's type, as scm is: loaded as one, and sf names
;; what it writes from it.
(load "smoke-folder/LOUD.SCM")
(sf "smoke-folder/Loud.SCM")
(check "file types in capitals"
       (and (eq? loud 'loud)
	    (member "Loud.bin"
		    (map file-namestring (directory-read "smoke-folder/")))))
;; cf writes beside the source, in its case, and load and pp find what
;; it wrote by another case.
(call-with-output-file "smoke-folder/CaseCube.scm"
  (lambda (port)
    (write '(declare (usual-integrations)) port)
    (write '(define (case-cube x) (* x x x)) port)))
(cf "smoke-folder/CaseCube")
(load "smoke-folder/casecube")
(check "compiled, in its case"
       (and (equal? (map file-namestring
			 (directory-read "smoke-folder/CaseCube.*"))
		    '("CaseCube.bci" "CaseCube.bin"
		      "CaseCube.com" "CaseCube.scm"))
	    (compiled-procedure? case-cube)
	    ;; From the .bci.
	    (string-prefix? "(named-lambda (case-cube x)\n"
			    (call-with-output-string
			      (lambda (port) (pp case-cube port))))))
;; A short sleep is as long as asked, not until the next 50 ms poll.  The
;; median of five: the first may start just before a poll, and a busy
;; machine may wake a thread late.
(check "short sleeps"
       (let ((times
	      (list-tabulate 5
		(lambda (i)
		  (let ((start (real-time-clock)))
		    (sleep-current-thread 10)
		    (- (real-time-clock) start))))))
	 (< (list-ref (sort times <) 2) 30)))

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
      ;; Mathematics in Unicode, and in ASCII when not on a console (as here).
      (let ((picture
	     (lambda (expression)
	       (call-with-output-string
		 (lambda (port)
		   (parameterize ((current-output-port port))
		     (2d-show-expression expression)))))))
	(check "ASCII display"
	       (and (string=? (picture '(* (/ 1 2) (expt phidot 2)))
			      "\n\n1          2\n- (dot phi) \n2           \n\n")
		    (string=? (picture '(expt v_y 2))
			      "\n\n  2\nv  \n y \n\n")))
	(fluid-let ((scmutils/unicode-display? #t))
	  ;; As in conhost: these name a terminal that falls back to other
	  ;; fonts, so lowers more letters.
	  (for-each (lambda (name) (set-environment-variable! name #f))
		    '("WT_SESSION" "WEZTERM_PANE" "TERM_PROGRAM"))
	  (check "Unicode display"
		 (string=? (picture '(+ (* (/ 1 2) m (expt phidot 2))
					(* -1 (Omega x_1))))
			   "\n\n½ m φ\x307;² − Ω(x₁)\n\n"))
	  (check "Unicode fractions"
		 (and (string=? (picture '(+ (* 3/16 x) (/ -2 3) (expt y 1/2)))
				"\n\n              ½\n³/₁₆ x − ⅔ + y \n\n")
		      ;; With a bar beside one, and by element in a tuple
		      (string=? (picture '(+ (* 1/2 x) (/ a b)))
				"\n\n1     a\n─ x + ─\n2     b\n\n")
		      (string=? (picture '(up (* 1/2 x) (/ a b)))
				"\n\n╭ ½ x ╮\n│     │\n│  a  │\n│  ─  │\n╰  b  ╯\n\n")))
	  (check "Unicode tuples"
		 (string=? (picture '(up (sqrt (+ x y)) (down ((partial 0) L) (* -1 a))))
			   "\n\n╭ √(x + y) ╮\n│          │\n│ ┌ ∂₀L ┐  │\n╰ └ −a  ┘  ╯\n\n"))
	  ;; Scripts in raised and lowered letters on the line, or else a
	  ;; line above or below, a subscript and an exponent in one column.
	  (check "Unicode scripts"
		 (and (string=? (picture '(+ (* 1/2 (expt Omega 2) m (expt x_r 2))
					     (* 1/2 (expt Omega 2) m (expt y_r 2))
					     (* Omega m x_r ydot_r)
					     (* -1 Omega m xdot_r y_r)
					     (* 1/2 m (expt xdot_r 2))
					     (* 1/2 m (expt ydot_r 2))))
				"\n\n½ Ω² m xᵣ² + ½ Ω² m yᵣ² + Ω m xᵣ ẏᵣ − Ω m ẋᵣ yᵣ + ½ m ẋᵣ² + ½ m ẏᵣ²\n\n")
		      (string=? (picture '(+ (expt x_10 3) (* m_1 (expt x n))
					     (expt theta_1 2) (expt v_y 2)
					     (expt x_r 2) (expt xdot_r 2)
					     (expt q (+ 1 n))))
				"\n\nx₁₀³ + m₁ xⁿ + θ₁² + v² + xᵣ² + ẋᵣ² + q¹⁺ⁿ\n                      y                   \n\n")
		      (string=? (picture '(+ (expt x_r -1) (expt x (- n 1))
					     (expt x (* 2 n)) (expt x_r (+ 1 n))))
				"\n\nxᵣ⁻¹ + xⁿ⁻¹ + x²ⁿ + xᵣ¹⁺ⁿ\n\n")))
	  (check "Unicode scripts stacked"
		 (and (string=? (picture '(expt v_y 2)) "\n\nv²\n y\n\n")
		      (string=? (picture '(+ (expt v_y omega)
					     (expt omega_cm (/ 3 2))))
				"\n\n ω    ³/₂\nv  + ω   \n y    cm \n\n")
		      (string=? (picture '(* (expt x_r omega) (expt theta_1 Q)))
				"\n\n ω  Q\nxᵣ θ₁\n\n")
		      (string=? (picture '(+ (expt omega_cm 2) (expt p_y n)))
				"\n\nω²  + pⁿ\n cm    y\n\n")))
	  (check "Unicode scripts in fractions and tuples"
		 (and (string=? (picture '(/ (* m (expt xdot_r 2)) (* 2 l_1)))
				"\n\nm ẋᵣ²\n─────\n2 l₁ \n\n")
		      (string=? (picture '(+ (/ (expt v_y 2) (* 2 g))
					     (/ (expt p_y 2) m_1)))
				"\n\nv²    p²\n y     y\n─── + ──\n2 g   m₁\n\n")
		      (string=? (picture '(up (expt xdot_r 2)
					      (down (* 1/2 m (expt xdot_r 2))
						    (expt v_y 2))))
				"\n\n╭     ẋᵣ²     ╮\n│             │\n│ ┌ ½ m ẋᵣ² ┐ │\n│ │         │ │\n│ │   v²    │ │\n╰ └    y    ┘ ╯\n\n")
		      (string=? (picture '(+ (expt (+ x_r y) 2) (expt (* a x_r) n)
					     (expt (/ a b) 2) (expt (/ a b) q)))
				"\n\n                                    q\n                      ╭ a ╮²   ╭ a ╮ \n(xᵣ + y)² + (a xᵣ)ⁿ + │ ─ │  + │ ─ │ \n                      ╰ b ╯    ╰ b ╯ \n\n")))
	  (check "Unicode names"
		 (and (string=? (picture '(+ (* theta_r omega_cm) (expt phi_x 2)
					     (expt omega_r 3)))
				"\n\nθᵣ ω   + φₓ² + ωᵣ³\n    cm            \n\n")
		      (string=? (picture '(+ x_rev q_10 x_r1 x_rot x^n x^2_r))
				"\n\n                                2ᵣ\nxᵣₑᵥ + q₁₀ + xᵣ₁ + x    + xⁿ + x  \n                    rot           \n\n")
		      (string=? (picture '(+ ((D x_r) t) (((expt D 2) theta_1) t)
					     (((partial 0) L) q_r) (((expt D n) f) t)))
				"\n\nDxᵣ(t) + D²θ₁(t) + ∂₀L(qᵣ) + Dⁿf(t)\n\n")))
	  ;; h k l m n p s t are lowered in Windows Terminal (WT_SESSION),
	  ;; which draws them from another font; b never is.
	  (let ((names '(+ x_rot k_b y_s p_n))
		(pendulum '(+ (* 1/2 (expt l_1 2) m_1 (expt thetadot_1 2))
			      (* l_1 m_1 thetadot_1 (sin theta_1) ((D y_s) t))
			      (* g l_1 m_1 (cos theta_1))
			      (* -1 g m_1 (y_s t))
			      (* 1/2 m_1 (expt ((D y_s) t) 2)))))
	    (check "Unicode scripts in conhost"
		   (and (string=? (picture names)
				  "\n\nx    + k  + y  + p \n rot    b    s    n\n\n")
			(string=? (picture pendulum)
				  "\n\n½ l₁² m₁ θ\x307;₁² + l₁ m₁ θ\x307;₁ sin(θ₁) Dy (t) + g l₁ m₁ cos(θ₁) − g m₁ y (t) + ½ m₁ ╭ Dy (t) ╮²\n                                  s                              s           ╰   s    ╯ \n\n")))
	    (set-environment-variable! "WT_SESSION" "1")
	    (check "Unicode scripts in Windows Terminal"
		   (and (string=? (picture names)
				  "\n\nxᵣₒₜ + k  + yₛ + pₙ\n        b          \n\n")
			(string=? (picture pendulum)
				  "\n\n½ l₁² m₁ θ\x307;₁² + l₁ m₁ θ\x307;₁ sin(θ₁) Dyₛ(t) + g l₁ m₁ cos(θ₁) − g m₁ yₛ(t) + ½ m₁ (Dyₛ(t))²\n\n")))
	    (set-environment-variable! "WT_SESSION" #f))))
      (check "source"
	     (string-search-forward
	      "(define ((Lagrange-equations"
	      (call-with-output-string
		(lambda (port)
		  (parameterize ((current-output-port port))
		    (source 'Lagrange-equations))))
	      0))))

;;; A file-exists? parses and merges the name, then asks Windows: 58 us
;;; of processor time here, where it was 364 when each call built its
;;; strings twice, parsed the working directory and opened the file.  The
;;; best of five rounds of 1000, as other work on the machine slows some;
;;; a bound of 200 us a call.
(check "file operations quickly"
       (< (apply min
		 (map (lambda (round)
			round
			(let ((start (process-time-clock)))
			  (do ((i 0 (+ i 1)))
			      ((= i 1000))
			    (file-exists? "smoke-cube.scm"))
			  (- (process-time-clock) start)))
		      (iota 5)))
	  200))
(load (merge-pathnames "graphics.scm" (directory-pathname (current-load-pathname))))
(exit 0)
