;;; Settings for scmutils in the native Windows build, loaded into the
;;; band after scmutils itself.

;;; Frames as on Unix (display/open.scm picks 100x100 at 532,0 for any
;;; other system, sizes from the days of 640x480 screens): 400x400, at
;;; the top right of the screen.  The Windows graphics device takes
;;; negative positions as X geometry does.
(set! *frame-width* 400)
(set! *frame-height* 400)
(set! *frame-x-position* -10)
(set! *frame-y-position* 0)

;;; Mouse input (explore-map in mechanics/sections.scm, plot.scm): the
;;; X11 device's procedures that display/open.scm calls, on the Windows
;;; device's operations.  Defined globally, where scmutils' code finds
;;; them.
(environment-define system-global-environment 'x-graphics/read-button
  (lambda (window) (graphics-operation window 'read-button)))
(environment-define system-global-environment 'x-graphics/discard-events
  (lambda (window) (graphics-operation window 'discard-events)))

;;; (source 'name) shows the definitions of NAME in scmutils' sources,
;;; which the package has in lib\scmutils: each as written, with its file
;;; and line.  Code commented out with #| ... |# is passed over.  The
;;; files are read once, at the first use.
(define source
  (let ((texts #f))			;((file-name . text) ...)
    (define (scmutils-sources)
      (if (not texts)
	  (let ((root (merge-pathnames "scmutils/" (system-library-directory-pathname))))
	    (set! texts
		  (map (lambda (pathname)
			 (cons (enough-namestring pathname root) (file-text pathname)))
		       (scheme-files root)))))
      texts)

    (define (scheme-files dir)              ;names, sorted, in subfolders too
      (sort (append-map
	     (lambda (pathname)
	       (cond ((member (file-namestring pathname) '("." "..")) '())
		     ((equal? (pathname-type pathname) "scm")
		      (list (->namestring pathname)))
		     ((file-directory? pathname)
		      (scheme-files (pathname-as-directory pathname)))
		     (else '())))
	     (directory-read dir #f))
	    string<?))

    (define (file-text pathname)            ;read as bytes, decoded at once
      (let ((bytes (call-with-port (open-binary-input-file pathname)
		     (lambda (port) (read-bytevector (file-length pathname) port)))))
	(cond ((not (bytevector? bytes)) "")
	      ;; Two files of scmutils' server are in Latin-1.
	      ((call-with-current-continuation
		(lambda (k)
		  (bind-condition-handler (list condition-type:error)
		      (lambda (condition) condition (k #f))
		    (lambda () (utf8->string bytes))))))
	      (else (iso8859-1->string bytes)))))

    ;; Where a line of TEXT starts "(define NAME", "(define (NAME", "(define
    ;; ((NAME" and so on (or define-integrable), outside #| ... |#: found
    ;; from NAME's occurrences, by the compiled string search.
    (define (definition-starts text name)
      (let ((n (string-length text))
	    (m (string-length name)))
	(define (start-of-definition j)     ;NAME is at J
	  (and (or (= (+ j m) n)
		   (memv (string-ref text (+ j m)) '(#\space #\tab #\newline #\return #\))))
	       (let back ((i j))            ;over the spaces and parentheses
		 (if (and (> i 0) (memv (string-ref text (- i 1)) '(#\space #\tab #\()))
		     (back (- i 1))
		     (let ((line (line-start text i)))
		       (and (< i j)
			    (member (substring text line i) '("(define" "(define-integrable"))
			    (not (in-block-comment? text line))
			    line))))))
	(let loop ((i 0) (found '()))
	  (let ((j (string-search-forward name text i n)))
	    (if j
		(loop (+ j m)
		      (let ((start (start-of-definition j)))
			(if start (cons start found) found)))
		(reverse found))))))

    (define (line-start text i)
      (if (or (= i 0) (char=? (string-ref text (- i 1)) #\newline))
	  i
	  (line-start text (- i 1))))

    (define (in-block-comment? text i)      ;the last #| before I is not closed
      (let loop ((j 0) (open? #f))
	(let ((next (string-search-forward (if open? "|#" "#|") text j i)))
	  (if next
	      (loop (+ next 2) (not open?))
	      open?))))

    (define (line-number text i)
      (let loop ((j 0) (line 1))
	(let ((nl (string-search-forward "\n" text j i)))
	  (if nl (loop (+ nl 1) (+ line 1)) line))))

    ;; Just after the form that starts at START (strings, characters and
    ;; ; comments skipped).
    (define (form-end text start)
      (let ((n (string-length text)))
	(let loop ((i start) (depth 0))
	  (if (>= i n)
	      n
	      (let ((c (string-ref text i)))
		(cond ((char=? c #\;)
		       (loop (let ((nl (string-search-forward "\n" text i n)))
			       (if nl (+ nl 1) n))
			     depth))
		      ((char=? c #\")
		       (loop (let skip ((j (+ i 1)))
			       (cond ((>= j n) n)
				     ((char=? (string-ref text j) #\\) (skip (+ j 2)))
				     ((char=? (string-ref text j) #\") (+ j 1))
				     (else (skip (+ j 1)))))
			     depth))
		      ((and (char=? c #\#) (< (+ i 1) n)
			    (char=? (string-ref text (+ i 1)) #\\))
		       (loop (+ i 3) depth))
		      ((char=? c #\() (loop (+ i 1) (+ depth 1)))
		      ((char=? c #\))
		       (if (= depth 1) (+ i 1) (loop (+ i 1) (- depth 1))))
		      (else (loop (+ i 1) depth))))))))

    (lambda (name)
      (let ((target (if (symbol? name) (symbol->string name) name))
	    (found 0))
	(for-each
	 (lambda (file)
	   (let ((text (cdr file)))
	     (for-each (lambda (start)
			 (set! found (+ found 1))
			 (fresh-line)
			 (newline)
			 (write-string (string-append ";; " (car file) ", line "
						      (number->string (line-number text start))))
			 (newline)
			 (write-string (substring text start (form-end text start)))
			 (newline))
		       (definition-starts text target))))
	 (scmutils-sources))
	(if (= found 0)
	    (begin
	      (fresh-line)
	      (write-string (string-append ";No definition of " target
					   " in scmutils' sources"))))))))
