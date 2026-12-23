;;; Typed into all.com in lib/scmutils: mechanics.com, the scmutils band.
;;; scmutils is loaded as its load.scm does, but without Edwin and X11,
;;; then windows.scm (its settings for Windows).
(let ((load-option*
       (let ((load-option load-option))
	 (lambda (name #!optional no-error?)
	   (if (not (memq name '(edwin x11 x11-screen)))
	       (load-option name no-error?))))))
  (fluid-let ((load-option load-option*))
    (load "load")))
(load "windows" user-generic-environment)

;;; scmutils-sources.fasl, for (source 'name): ((file-name . text) ...)
;;; for scmutils' source files, sorted by name.
(let ((root (pwd)))
  (define (scheme-files dir)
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
  (define (file-text pathname)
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
  (fasdump (map (lambda (pathname)
		  (cons (enough-namestring pathname root) (file-text pathname)))
		(scheme-files root))
	   "../scmutils-sources.fasl"))

(disk-save "../mechanics.com")
