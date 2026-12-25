;;;; This port's part of ide.scm: Windows
;;; ide.scm is the same in the macOS port; what differs between the
;;; systems is here, loaded first into the same environment.

(declare (usual-integrations))

;;; The sources the library carries, NAME's ("runtime" or "scmutils"):
;;; ((file-name . text) ...), or () if there are none or they cannot be
;;; read.  Here they are NAME-sources.fasl in the library, which
;;; all-band.scm and the build write.
(define (ide-library-files name)
  (call-with-current-continuation
    (lambda (k)
      (with-exception-handler
	  (lambda (e) e (k '()))
	(lambda ()
	  (let ((pathname
		 (system-library-pathname (string-append name "-sources.fasl"))))
	    (if (file-exists? pathname)
		(fasload pathname #t)
		'())))))))

;;; The folder where ide.scm writes the sources that the library carries
;;; (scmutils' and the runtime's), so that editors can open them as files:
;;; %LOCALAPPDATA%\MIT-Scheme\sources, made here in that case.
(define (ide-cache-directory)
  (let ((base (or (get-environment-variable "LOCALAPPDATA")
		  (get-environment-variable "APPDATA"))))
    (and base
	 (let* ((mit (string-append (if (string-suffix? "\\" base)
					base
					(string-append base "\\"))
				    "MIT-Scheme"))
		(sources (string-append mit "\\sources")))
	   (for-each (lambda (folder)
		       (if (not (file-directory? folder))
			   ((make-primitive-procedure 'directory-make 1)
			    ((environment-lookup (->environment '(runtime))
						 'string-for-primitive)
			     folder))))
		     (list mit sources))
	   (pathname-as-directory (merge-pathnames sources))))))

;;; Those files are read-only: they are copies, and editing one changes
;;; nothing.  (The read-only attribute, which must be cleared before the
;;; file can be deleted.)
(define (ide-file-read-only! pathname)
  (set-file-modes! pathname (fix:or (file-modes pathname) 1)))

(define (ide-file-writable! pathname)
  (set-file-modes! pathname (fix:andc (file-modes pathname) 1)))

;;; Whether two file names, or parts of them, name the same file: ide.scm
;;; compares them with this.  Windows matches names without regard to
;;; case, as the runtime's file-name=? does (pathname.scm).  (On macOS,
;;; string=?.)
(define (ide-file-name=? x y)
  (file-name=? x y))

;;; A file's name as editors know it.  Windows matches names without
;;; regard to case, and a pathname has the case it was typed in: this is
;;; NAMESTRING with each part as its directory lists it, after C: and
;;; with backslashes.  The listings are kept, and read again when a name
;;; is not in one.
(define (ide-true-name namestring)
  (let ((s (string-map (lambda (c) (if (char=? c #\/) #\\ c)) namestring)))
    (receive (root rest)
	(cond ((and (>= (string-length s) 3)
		    (char-ascii? (string-ref s 0))
		    (char-alphabetic? (string-ref s 0))
		    (char=? (string-ref s 1) #\:)
		    (char=? (string-ref s 2) #\\))
	       (values (string (char-upcase (string-ref s 0)) ":\\")
		       (string-tail s 3)))
	      ((string-prefix? "\\\\" s) ;\\server\share\ as it is
	       (let* ((server (string-search-forward "\\" s 2))
		      (share (and server
				  (string-search-forward "\\" s (+ server 1)))))
		 (if share
		     (values (string-head s (+ share 1))
			     (string-tail s (+ share 1)))
		     (values #f s))))
	      (else (values #f s)))
      (if root
	  (let loop ((directory root)
		     (parts (remove string-null? (burst-string rest #\\ #f))))
	    (if (pair? parts)
		(let ((name (listed-name directory (car parts))))
		  (if (pair? (cdr parts))
		      (loop (string-append directory name "\\") (cdr parts))
		      (string-append directory name)))
		directory))
	  s))))

(define directory-listings		;directory -> (folded name -> name)
  (make-equal-hash-table))

(define (listed-name directory name)
  (let ((key (file-name-key name)))
    (define (lookup)
      (let ((listing (hash-table-ref/default directory-listings directory #f)))
	(and listing (hash-table-ref/default listing key #f))))
    (or (lookup)
	(begin
	  (read-listing! directory)
	  (lookup))
	name)))

(define (read-listing! directory)	;safely: ide.scm's, called later
  (let ((listing (make-equal-hash-table)))
    (safely
     (lambda ()
       (let ((channel (directory-channel-open directory)))
	 (let loop ()
	   (let ((name (directory-channel-read channel)))
	     (if name
		 (begin
		   (hash-table-set! listing (file-name-key name) name)
		   (loop)))))
	 (directory-channel-close channel)))
     #f)
    (hash-table-set! directory-listings directory listing)))
